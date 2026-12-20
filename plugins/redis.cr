#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/docker_resources"
require "../src/krikri/plugin_helpers/redis_client"

module Krikri
  # redis plugin (community.general.redis) - sets configuration values,
  # turns an instance into a replica (or back into a master) and flushes
  # databases over the redis wire protocol.
  #
  # Before this port krikri dropped every such task as "uses unimplemented
  # plugin: community.general.redis" and exited 4, which is exactly what
  # claranet.redis hit (issue #2229): real Ansible ran the role's
  # "ensure redis conf is set without password" loop, answered `ok` for
  # each already-converged key under --check, while krikri reported the
  # whole loop `skipping:` and then failed the run.
  #
  # The Ansible module's flow is reproduced branch for branch
  # (community.general/plugins/modules/redis.py 13.2.0):
  # - `command` has no default, and anything but config/flush/replica
  #   (slave) fails with "A valid command must be provided";
  # - command=config normalizes the requested value through
  #   human_to_bytes when it looks like a size (so `4GB` compares equal to
  #   the 4294967296 the server reports), reads CONFIG GET and only writes
  #   when the stored text differs - and never writes under --check;
  # - command=flush and command=replica connect with the same auth
  #   parameters and report changed=true without touching the server under
  #   --check;
  # - the result carries the module's own keys (changed/name/value for
  #   config, changed/mode for replica, changed/flushed[db] for flush).
  class RedisPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # The module's argument_spec in its declaration order (redis.py's own
    # main() args first, then the shared redis_auth_argument_spec) - the
    # order AnsibleModule validates types, then choices, then the
    # unsupported-parameter list in.
    SPEC = {
      "command"          => %w[],
      "master_host"      => %w[],
      "master_port"      => %w[],
      "replica_mode"     => %w[slave_mode],
      "db"               => %w[],
      "flush_mode"       => %w[],
      "name"             => %w[],
      "value"            => %w[],
      "login_host"       => %w[],
      "login_user"       => %w[],
      "login_password"   => %w[],
      "login_port"       => %w[],
      "tls"              => %w[],
      "validate_certs"   => %w[],
      "ca_certs"         => %w[],
      "client_cert_file" => %w[],
      "client_key_file"  => %w[],
    }

    # AnsibleModule.check_type_int order in the merged spec; the bool
    # options follow in their own spec positions.
    INT_PARAMS  = %w[master_port db login_port]
    BOOL_PARAMS = %w[tls validate_certs]

    # community.general's module_utils import gate (fail_imports() in
    # plugins/module_utils/redis.py 12.5.0 - the release this port models):
    # the module_utils' own `from redis import Redis` / `import certifi`
    # imports run at payload import time, and a target whose Python cannot
    # import them fails the task with missing_required_lib's message and
    # the captured import traceback under the result's `traceback` key,
    # before the module validates its command or opens a connection. This
    # engine needs neither library (its RESP client and TLS are native),
    # which is why it used to carry on past the point where Ansible stops -
    # under --check, where a playbook's own `apt: name=python3-redis`
    # cannot install the library, real failed every such task while this
    # port talked to the server (issue #3120).
    #
    # The traceback frame real prints is the module_utils file inside the
    # ansiballz payload zip, at the import statement that failed - the
    # exact file name and line number are that release's (a later
    # community.general renamed the file to `_redis.py`).
    MODULE_UTIL_PATH = "ansible_collections/community/general/plugins/module_utils/redis.py"
    REDIS_IMPORT     = {18, "from redis import Redis"}
    CERTIFI_IMPORT   = {29, "import certifi"}

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      if gate = fail_imports_gate
        return gate
      end

      command = @params["command"]?
      command = "replica" if command == "slave"

      case command
      when "config"  then config_result
      when "flush"   then flush_result
      when "replica" then replica_result
      else                failed_result("A valid command must be provided")
      end
    end

    private def validate_arguments : PluginResult?
      INT_PARAMS.each do |param|
        raw = @params[param]?
        next if raw.nil?
        return int_type_error(param, raw) unless int_convertible?(raw)
      end

      BOOL_PARAMS.each do |param|
        raw = @params[param]?
        next if raw.nil?
        return bool_type_error(param, raw) unless bool_convertible?(raw)
      end

      command = @params["command"]?
      if command && !%w[config flush replica slave].includes?(command)
        return choices_error("command", %w[config flush replica slave], command)
      end

      replica_mode = replica_mode_param
      if replica_mode && !%w[master replica slave].includes?(replica_mode)
        return choices_error("replica_mode", %w[master replica slave], replica_mode)
      end

      flush_mode = @params["flush_mode"]? || "all"
      unless %w[all db].includes?(flush_mode)
        return choices_error("flush_mode", %w[all db], flush_mode)
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      return unsupported_params_error("community.general.redis", unsupported, SPEC) unless unsupported.empty?

      nil
    end

    # module_utils/redis.py's fail_imports(module, module.params["tls"]),
    # called right after AnsibleModule() in main(): anything the import
    # gate refuses is a failure before the command dispatch, the
    # redis_auth_params call or any connection attempt - a task with no
    # `command:` at all still reports the missing library rather than "A
    # valid command must be provided", and --check does not change it. The
    # certifi half is gated on the task's own `tls` value (`needs_certifi`):
    # a non-TLS run never imports certifi, so its absence is not a failure
    # there. Two missing libraries join their messages (and their captured
    # tracebacks) with "\n", redis's first - live-verified vs 2.21.6 +
    # community.general 12.5.0 in a bare venv with neither package.
    #
    # The probe imports exactly what module_utils imports (so its own error
    # line is the line real's captured traceback ends on), and the
    # traceback under the result's `traceback` key is the counterfeited
    # payload render of that failure - the message, the frame and the
    # result keys are byte-exact, and the payload directory is the one
    # random part real itself redraws per run (issue #3120).
    private def fail_imports_gate : PluginResult?
      interpreter = Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python
      return nil unless interpreter

      redis_tail = Krikri.import_error_line(REDIS_IMPORT[1], interpreter)
      certifi_tail = tls_enabled? ? Krikri.import_error_line(CERTIFI_IMPORT[1], interpreter) : nil
      return nil unless redis_tail || certifi_tail

      payload_dir = Krikri.ansiballz_payload_dir("community.general.redis")
      errors = [] of String
      tracebacks = [] of String
      if redis_tail
        errors << Krikri.missing_required_lib_message("redis", Krikri.python_executable(interpreter))
        tracebacks << Krikri.payload_import_traceback(payload_dir, "community.general.redis",
          MODULE_UTIL_PATH, REDIS_IMPORT[0], REDIS_IMPORT[1], redis_tail)
      end
      if certifi_tail
        errors << Krikri.missing_required_lib_message("certifi", Krikri.python_executable(interpreter))
        tracebacks << Krikri.payload_import_traceback(payload_dir, "community.general.redis",
          MODULE_UTIL_PATH, CERTIFI_IMPORT[0], CERTIFI_IMPORT[1], certifi_tail)
      end

      PluginResult.new(changed: false, failed: true, msg: errors.join("\n"), traceback: tracebacks.join("\n"))
    end

    # command=config -----------
    private def config_result : PluginResult
      value_param = @params["value"]?
      unless value_param
        # redis.py calls module.params["value"].upper() with no None
        # guard, so a task that omits `value:` dies of an AttributeError
        # before anything reaches the server.
        return crash_result("'NoneType' object has no attribute 'upper'")
      end

      value = normalized_value(value_param)
      client = build_client

      if error = connect_with_ping(client)
        return error
      end

      name = @params["name"]?
      unless name
        client.close
        # redis-py refuses to encode a None argument at all.
        return failed_result("unable to read config: Invalid input of type: 'NoneType'. " \
                             "Convert to a bytes, string, int or float first.")
      end

      begin
        old_value = config_get_value(client, name)
      rescue ex
        client.close
        return failed_result("unable to read config: #{message_of(ex)}")
      end
      changed = old_value != value

      if changed && !check_mode?
        begin
          client.config_set(name, value)
        rescue ex
          client.close
          return failed_result("unable to write config: #{message_of(ex)}")
        end
      end

      client.close
      PluginResult.new(changed: changed, failed: false,
        name: JSON::Any.new(name), value: JSON::Any.new(value),
        key_order: ["changed", "name", "value"])
    end

    # `r.config_get(name)[name]` - redis-py raises KeyError(name) for a
    # parameter the server does not know, and the module's own try/except
    # turns it into the Python repr of the missing key.
    private def config_get_value(client : PluginHelpers::RedisClient, name : String) : String
      config = client.config_get(name)
      config[name]? || raise PluginHelpers::RedisClient::ResponseError.new("'#{name}'")
    end

    # command=flush -----------
    private def flush_result : PluginResult
      flush_mode = @params["flush_mode"]? || "all"
      db = int_param("db")
      return flush_all_result(db) unless flush_mode == "db"

      db || return failed_result("In db mode the db number must be provided")
      flush_db_result(db)
    end

    private def flush_all_result(db : Int32?) : PluginResult
      client = build_client(db)
      if error = connect_with_ping(client)
        return error
      end

      # `if module.check_mode or flush(r)` short-circuits, so --check
      # answers changed without ever issuing the flush.
      unless check_mode?
        begin
          client.flushall
        rescue
          client.close
          # flush() in redis.py returns False on any exception, and the
          # module then fails with its own wording.
          return failed_result("Unable to flush all databases")
        end
      end
      client.close

      PluginResult.new(changed: true, failed: false, flushed: JSON::Any.new(true),
        key_order: ["changed", "flushed"])
    end

    private def flush_db_result(db : Int32) : PluginResult
      client = build_client(db)
      if error = connect_with_ping(client)
        return error
      end

      unless check_mode?
        begin
          client.flushdb
        rescue
          client.close
          return failed_result("Unable to flush '#{db}' database")
        end
      end
      client.close

      PluginResult.new(changed: true, failed: false, flushed: JSON::Any.new(true),
        db: JSON::Any.new(db.to_i64), key_order: ["changed", "flushed", "db"])
    end

    # command=replica -----------
    private def replica_result : PluginResult
      mode = replica_mode_param || "replica"
      mode = "replica" if mode == "slave"
      mode == "master" ? master_mode_result : replica_mode_result
    end

    private def replica_mode_result : PluginResult
      master_host = @params["master_host"]?
      return failed_result("In replica mode master host must be provided") unless master_host
      master_port = int_param("master_port")
      # `if not master_port` in redis.py treats a 0 port as missing too.
      return failed_result("In replica mode master port must be provided") if master_port.nil? || master_port == 0

      client = build_client
      if error = connect_with_ping(client)
        return error
      end

      info = client.info
      if info["role"]? == "slave" && info["master_host"]? == master_host &&
         info["master_port"]?.try(&.to_i?) == master_port
        client.close
        return PluginResult.new(changed: false, failed: false,
          mode: replica_status(master_host, master_port), key_order: ["changed", "mode"])
      end

      unless check_mode?
        begin
          client.slaveof(master_host, master_port)
        rescue
          client.close
          return failed_result("Unable to set replica mode")
        end
      end
      client.close

      PluginResult.new(changed: true, failed: false,
        mode: replica_status(master_host, master_port), key_order: ["changed", "mode"])
    end

    private def master_mode_result : PluginResult
      client = build_client
      if error = connect_with_ping(client)
        return error
      end

      if client.info["role"]? == "master"
        client.close
        return PluginResult.new(changed: false, failed: false,
          mode: JSON::Any.new("master"), key_order: ["changed", "mode"])
      end

      unless check_mode?
        begin
          client.slaveof_master
        rescue
          client.close
          return failed_result("Unable to set master mode")
        end
      end
      client.close

      PluginResult.new(changed: true, failed: false,
        mode: JSON::Any.new("master"), key_order: ["changed", "mode"])
    end

    private def replica_status(master_host : String, master_port : Int32) : JSON::Any
      JSON.parse({
        "status"      => "replica",
        "master_host" => master_host,
        "master_port" => master_port,
      }.to_json)
    end

    # The client the module's redis.StrictRedis would have built from
    # redis_auth_params; login_host's own default is "localhost".
    private def build_client(db : Int32? = nil) : PluginHelpers::RedisClient
      PluginHelpers::RedisClient.new(
        host: @params["login_host"]? || "localhost",
        port: int_param("login_port") || 6379,
        username: @params["login_user"]?,
        password: @params["login_password"]?,
        db: db,
        tls: bool_param("tls", false),
        validate_certs: bool_param("validate_certs", true),
        ca_certs: @params["ca_certs"]?,
        client_cert_file: @params["client_cert_file"]?,
        client_key_file: @params["client_key_file"]?,
      )
    end

    # Connects and pings, returning the module's own failure text when
    # either step fails: redis.py wraps both in "unable to connect to
    # database: <error>".
    private def connect_with_ping(client : PluginHelpers::RedisClient) : PluginResult?
      begin
        client.connect
        client.ping
        nil
      rescue ex
        client.close
        failed_result("unable to connect to database: #{message_of(ex)}")
      end
    end

    # Python's str() of the exception redis-py raises, which is what the
    # module interpolates into its messages.
    private def message_of(ex : Exception) : String
      ex.message || ""
    end

    # redis.py's config branch: the value goes through human_to_bytes only
    # when it fully matches ^\s*(\d*\.?\d*)\s*([A-Za-z]+)?\s*$ after
    # uppercasing, and any ValueError there leaves the raw text in place.
    private def normalized_value(raw : String) : String
      upper = raw.upcase
      return raw unless upper.matches?(/\A\s*\d*\.?\d*\s*[A-Za-z]*\s*\z/)
      PluginHelpers::DockerResources.human_to_bytes(upper).to_s
    rescue
      raw
    end

    private def replica_mode_param : String?
      @params["replica_mode"]? || @params["slave_mode"]?
    end

    private def int_param(key : String) : Int32?
      raw = @params[key]?
      return nil if raw.nil?
      text = raw.strip
      if parsed = text.to_i?
        return parsed
      end
      # AnsibleModule.check_type_int accepts any decimal that equals its
      # own truncation, so "1.0" is the int 1.
      BigDecimal.new(text).to_big_i.to_i32
    rescue
      nil
    end

    private def bool_param(key : String, default : Bool) : Bool
      raw = @params[key]?
      return default if raw.nil?
      normalized = raw.downcase.strip
      return true if REAL_TRUE.includes?(normalized)
      return false if REAL_FALSE.includes?(normalized)
      default
    end

    # The converted `tls` param value - redis_auth_argument_spec's own
    # default for it is false (the module passes tls_default=False).
    private def tls_enabled? : Bool
      bool_param("tls", false)
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    private def failed_result(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # The module crash skeleton module_fails_on_exception produces: the
    # exception text in msg, empty output/vars dicts (redis.py sets no
    # output variables before that point) and the traceback under
    # exception. The traceback itself is the crashed module's own process
    # detail and is left empty.
    private def crash_result(msg : String) : PluginResult
      empty = JSON::Any.new({} of String => JSON::Any)
      PluginResult.new(changed: false, failed: true, msg: "Module failed with exception: #{msg}",
        output: empty, vars: empty, exception: JSON::Any.new(""),
        key_order: ["output", "vars", "failed", "msg", "changed", "exception"])
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::RedisPlugin.new(config)
plugin.run
