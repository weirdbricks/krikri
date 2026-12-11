#!/usr/bin/env crystal

require "json"
require "krikri-docker"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_common_args"
require "../src/krikri/python_literal"

module Krikri
  # Docker volume plugin - creates/removes a Docker volume. Compatible
  # with Ansible's community.docker.docker_volume module.
  #
  # See plugins/docker_network.cr's module comment for the shared
  # architecture note (talks to the Docker Engine API directly, local
  # UNIX socket by default or a remote daemon over TCP(+TLS) via
  # docker_host:/TLS params, via the krikri-docker shard - connection
  # param parsing shared through PluginHelpers::DockerClient).
  #
  # Supported parameters (real's own argument_spec):
  # - volume_name (required, alias `name`): the volume to manage.
  # - driver: volume driver (default "local").
  # - driver_options: dict of driver-specific options (default {}).
  # - labels: dict of labels.
  # - recreate: always / never (default) / options-changed - controls
  #   when an existing volume whose driver/driver_options/labels differ
  #   from the request is deleted and recreated (losing its data).
  # - state: present (default) / absent.
  # - debug: keep `actions`/`diff` in the result outside check mode.
  # - docker_host: / tls: / validate_certs: (alias tls_verify:) /
  #   ca_path: / client_cert: / client_key: / tls_hostname: /
  #   api_version: / timeout: / use_ssh_client: - the common connection
  #   surface real merges into every API module's argument_spec (see
  #   PluginHelpers::DockerClient.COMMON_SPEC).
  # - check_mode / diff_mode: fully supported, including the same action
  #   and difference records real emits.
  #
  # An unreachable Docker daemon FAILS the task with real's connection
  # error ("Error connecting: Error while fetching server API
  # version: ...") - these modules never silently skip, and the
  # connection is attempted before the module body (real's client
  # construction negotiates the API version first), so it wins over an
  # invalid labels: value exactly like real.
  class DockerVolumePlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real merged argument_spec (community.docker docker_volume.py +
    # _util.py's DOCKER_COMMON_ARGS), name => aliases.
    SPEC = PluginHelpers::DockerClient::COMMON_SPEC.merge({
      "volume_name"    => %w[name],
      "state"          => [] of String,
      "driver"         => [] of String,
      "driver_options" => [] of String,
      "labels"         => [] of String,
      "recreate"       => [] of String,
    })
    # Real merged-spec order for type conversion (common args first;
    # debug is in both, the module's own entry wins by key).
    INT_PARAMS    = %w[timeout]
    BOOL_PARAMS   = %w[tls use_ssh_client validate_certs debug]
    DICT_PARAMS   = %w[driver_options labels]
    CHOICE_PARAMS = {
      "state"    => %w[present absent],
      "recreate" => %w[always never options-changed],
    }

    # Key order of Ansible's registered result: the module seeds
    # `{"changed": ..., "actions": [...]}`, present() drops `actions`
    # again on a real (non-check, non-debug) run and adds `volume`,
    # then __init__ adds `diff` in check_mode/debug/--diff, and the
    # module protocol appends `failed` last.
    KEY_ORDER = %w[changed actions volume diff failed]

    # Ansible's own wrapper for a DockerException escaping the module body;
    # the wrapped text is the Python SDK's own APIError rendering, which
    # PluginHelpers::DockerSdkError reproduces.
    API_ERROR_PREFIX = "An unexpected Docker error occurred: "

    # The task's parameters after Ansible's own defaulting
    # (TaskParameters.__init__ copies the argspec defaults over the
    # module params).
    record VolumeSettings,
      name : String,
      driver : String,
      driver_options : Hash(String, JSON::Any),
      labels_given : Bool,
      recreate : String,
      state : String,
      check_mode : Bool,
      debug_mode : Bool,
      diff_mode : Bool

    def execute : PluginResult
      resolve_aliases

      if err = validate_arguments
        return err
      end

      settings = volume_settings
      client = connect_volume_client
      labels = sanitized_labels
      return labels if labels.is_a?(PluginResult)

      existing = find_volume(client, settings.name)
      if settings.state == "present"
        ensure_present(client, settings, labels, existing)
      else
        ensure_absent(client, settings, existing)
      end
    rescue ex : VolumeApiFailure
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : KrikriDocker::Errors::DockerAPIError
      PluginResult.new(changed: false, failed: true, msg: "#{API_ERROR_PREFIX}#{PluginHelpers::DockerSdkError.api_error_text(client, @params, ex)}")
    rescue ex : PluginHelpers::DockerClient::InvalidDockerHostError | Socket::ConnectError | Socket::Addrinfo::Error
      PluginResult.new(changed: false, failed: true, msg: PluginHelpers::DockerClient.connect_failure_text(ex, @params))
    end

    private def volume_settings : VolumeSettings
      VolumeSettings.new(
        name: @params["volume_name"]?.to_s,
        driver: @params["driver"]? || "local",
        driver_options: parse_dict_param("driver_options") || {} of String => JSON::Any,
        labels_given: !@params["labels"]?.nil? && !explicit_null_param?("labels"),
        recreate: @params["recreate"]? || "never",
        state: @params["state"]? || "present",
        check_mode: true?(@params["_ansible_check_mode"]?),
        debug_mode: true?(@params["debug"]?),
        diff_mode: true?(@params["_ansible_diff"]?),
      )
    end

    # Real's AnsibleDockerClientBase.__init__ asks the daemon for its API
    # version before DockerVolumeManager (and its get_existing_volume /
    # sanitize_labels calls) run, so an unreachable daemon fails here with
    # the connect wording, not with a label error.
    private def connect_volume_client : KrikriDocker::Client
      client, _ = PluginHelpers::DockerClient.build(@params)
      client.api_version
      client
    end

    # Real's argspec canonicalizes the `name` alias onto volume_name
    # before any validation or lookup; every other consumer in this
    # engine hands the plugin the spelling the playbook used.
    private def resolve_aliases : Nil
      return unless @params.has_key?("name")
      return if @params.has_key?("volume_name")
      @params["volume_name"] = @params["name"]
    end

    private def ensure_present(
      client : KrikriDocker::Client,
      settings : VolumeSettings,
      labels : Hash(String, JSON::Any),
      existing : JSON::Any?,
    ) : PluginResult
      actions = [] of String
      drift = existing ? has_different_config(existing, settings.driver, settings.driver_options, labels) : Drift.new
      before, after = drift_maps(drift, !existing.nil?)

      if existing && recreate_now?(drift, settings.recreate)
        remove_volume!(client, settings.name, settings.check_mode, actions)
        existing = nil
      end

      create_volume!(client, settings, labels, actions) unless existing

      result = PluginResult.new(changed: !actions.empty?, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      # real pops `actions` again once a real (non-check, non-debug) run
      # finishes.
      result.extra["actions"] = json_string_array(actions) if settings.check_mode || settings.debug_mode
      result.extra["volume"] = find_volume(client, settings.name) || JSON::Any.new(nil)
      attach_present_diff(result, drift, before, after, settings)
      result
    end

    private def ensure_absent(client : KrikriDocker::Client, settings : VolumeSettings, existing : JSON::Any?) : PluginResult
      actions = [] of String
      existed_before = !existing.nil?

      if existing
        remove_volume!(client, settings.name, settings.check_mode, actions)
      end

      # absent() never records a `differences` key, and (unlike present)
      # keeps `actions` in the result outside check mode too.
      result = PluginResult.new(changed: !actions.empty?, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      result.extra["actions"] = json_string_array(actions)
      if settings.diff_mode || settings.check_mode || settings.debug_mode
        diff = {} of String => JSON::Any
        if settings.diff_mode
          diff["before"] = JSON::Any.new({"exists" => JSON::Any.new(existed_before)} of String => JSON::Any)
          diff["after"] = JSON::Any.new({"exists" => JSON::Any.new(false)} of String => JSON::Any)
        end
        result.diff = JSON::Any.new(diff)
      end
      result
    end

    # Real opts into the delete-and-recreate path when the option to do so
    # is set and either the config drifted or `recreate: always` asks for
    # it unconditionally.
    private def recreate_now?(drift : Drift, recreate : String) : Bool
      return true if recreate == "always"
      !drift.empty? && recreate == "options-changed"
    end

    # present() records `exists` in the difference tracker first, so it
    # leads both the before/after maps, followed by the drift entries.
    private def drift_maps(drift : Drift, existed_before : Bool) : {Hash(String, JSON::Any), Hash(String, JSON::Any)}
      before = {"exists" => JSON::Any.new(existed_before)} of String => JSON::Any
      after = {"exists" => JSON::Any.new(true)} of String => JSON::Any
      drift.entries.each do |entry|
        before[entry.name] = entry.active || JSON::Any.new(nil)
        after[entry.name] = entry.parameter || JSON::Any.new(nil)
      end
      {before, after}
    end

    private def attach_present_diff(
      result : PluginResult,
      drift : Drift,
      before : Hash(String, JSON::Any),
      after : Hash(String, JSON::Any),
      settings : VolumeSettings,
    ) : Nil
      return unless settings.diff_mode || settings.check_mode || settings.debug_mode
      diff = {"differences" => json_string_array(drift.names)} of String => JSON::Any
      if settings.diff_mode
        diff["before"] = JSON::Any.new(before)
        diff["after"] = JSON::Any.new(after)
      end
      result.diff = JSON::Any.new(diff)
    end

    # Ansible's has_different_config(): only the fields real compares -
    # driver, driver_options (whole dict when the volume has none, per
    # key otherwise) and requested labels.
    private def has_different_config(
      existing : JSON::Any,
      driver : String,
      driver_options : Hash(String, JSON::Any),
      labels : Hash(String, JSON::Any),
    ) : Drift
      drift = Drift.new

      active_driver = existing["Driver"]?.try(&.as_s?)
      if !driver.empty? && active_driver != driver
        drift.add("driver", JSON::Any.new(driver), active_driver.try { |value| JSON::Any.new(value) })
      end

      unless driver_options.empty?
        active_options = existing["Options"]?.try(&.as_h?)
        if active_options.nil? || active_options.empty?
          drift.add("driver_options", JSON::Any.new(driver_options), nil)
        else
          driver_options.each do |key, value|
            active = active_options[key]?
            if active.nil? || falsey_json?(active) || active != value
              drift.add("driver_options.#{key}", value, active)
            end
          end
        end
      end

      unless labels.empty?
        active_labels = existing["Labels"]?.try(&.as_h?) || {} of String => JSON::Any
        labels.each do |key, value|
          active = active_labels[key]?
          next if active == value
          drift.add("labels.#{key}", value, active)
        end
      end

      drift
    end

    # Python truthiness of a JSON value, for real's `not
    # existing["Options"].get(key)` test.
    private def falsey_json?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil         then true
      when Bool        then !raw
      when Int64       then raw == 0
      when Float64     then raw == 0.0
      when String      then raw.empty?
      when Array, Hash then raw.empty?
      else                  true
      end
    end

    # Ansible's create_volume: the daemon payload always carries Name,
    # Driver and DriverOpts, and `Labels` only when the task gave the
    # option at all (an explicit null is real's None, not `{}`).
    private def create_volume!(
      client : KrikriDocker::Client,
      settings : VolumeSettings,
      labels : Hash(String, JSON::Any),
      actions : Array(String),
    ) : Nil
      unless settings.check_mode
        api = KrikriDocker::API.new(client)
        created = with_volume_api_failure(client) do
          api.volumes.create(settings.name, settings.driver, settings.driver_options, settings.labels_given ? labels : nil)
        end
        created_name = created["Name"]?.try(&.as_s?) || settings.name
        with_volume_api_failure(client) { api.volumes.get_json(created_name) }
      end
      actions << "Created volume #{settings.name} with driver #{settings.driver}"
    end

    private def remove_volume!(client : KrikriDocker::Client, name : String, check_mode : Bool, actions : Array(String)) : Nil
      with_volume_api_failure(client) { KrikriDocker::API.new(client).volumes.remove(name) } unless check_mode
      actions << "Removed volume #{name}"
    end

    # The volume entry from the daemon's own `GET /volumes` listing, the
    # same payload real registers as `volume` (an exact Name match; a
    # null/absent Volumes list means no volume exists).
    private def find_volume(client : KrikriDocker::Client, name : String) : JSON::Any?
      response = with_volume_api_failure(client) { KrikriDocker::API.new(client).volumes.list_json }
      volumes = response["Volumes"]?
      return nil if volumes.nil? || volumes.raw.nil?
      volumes.as_a.find { |volume| volume["Name"]?.try(&.as_s?) == name }
    end

    # Raised when a Docker API call answers with an error status: real's
    # get_existing_volume/create_volume/remove_volume all catch APIError
    # and call client.fail(to_text(e)), so the failure msg is the SDK's
    # own text with no "unexpected Docker error" prefix.
    class VolumeApiFailure < Exception
    end

    private def with_volume_api_failure(client : KrikriDocker::Client, &)
      yield
    rescue ex : KrikriDocker::Errors::DockerAPIError
      raise VolumeApiFailure.new(PluginHelpers::DockerSdkError.api_error_text(client, @params, ex))
    end

    # sanitize_labels(labels, "labels", client): real fails a bool/float
    # label value (Python bools and floats are not safely stringifiable
    # for the daemon) and stringifies everything else.
    private def sanitized_labels : Hash(String, JSON::Any) | PluginResult
      raw = @params["labels"]?
      return {} of String => JSON::Any unless raw

      parsed = parse_dict_values(raw)
      return {} of String => JSON::Any if parsed.nil?

      sanitized = {} of String => JSON::Any
      parsed.each do |key, value|
        case value.raw
        when Bool, Float64
          return PluginResult.new(changed: false, failed: true,
            msg: "The value #{python_repr(value)} for '#{key}' of labels is not a string or something than can be safely converted to a string!")
        when Nil
          sanitized[key] = JSON::Any.new("None")
        when Int64
          sanitized[key] = JSON::Any.new(value.as_i64.to_s)
        when Array, Hash
          # to_text() of a container is Python's str() of it - one
          # quote-and-brace string ("[1, 2]", "{'b': 'c'}") - and that is
          # what real hands the daemon and reports in the diff. Sending the
          # container itself makes the daemon reject the create with a 500
          # (issue #2638: a nested label value diverged exactly there).
          sanitized[key] = JSON::Any.new(python_str(value))
        else
          sanitized[key] = value
        end
      end
      sanitized
    end

    # Python repr() of a JSON value - the spelling parameters.py's own
    # conversion errors embed: strings single-quoted, bools True/False,
    # null None, containers element by element.
    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil                     then "None"
      when Bool                    then raw ? "True" : "False"
      when String                  then "'#{raw}'"
      when Array(JSON::Any)        then "[#{raw.map { |item| python_repr(item) }.join(", ")}]"
      when Hash(String, JSON::Any) then "{#{raw.map { |key, item| "'#{key}': #{python_repr(item)}" }.join(", ")}}"
      else                              raw.to_s
      end
    end

    # Python str() of a JSON value, which is to_text()'s spelling for
    # everything Ansible's argspec checks and sanitize_labels see: a string
    # is itself, anything else its repr.
    private def python_str(value : JSON::Any) : String
      if raw = value.as_s?
        raw
      else
        python_repr(value)
      end
    end

    # A dict-typed param as Ansible's check_type_dict leaves it: a brace
    # string as JSON (then as a Python literal), or a KEY=VALUE string
    # through validation.py's own field splitter - the same parse the type
    # check accepted, so the values the daemon receives are real's.
    private def parse_dict_param(param : String) : Hash(String, JSON::Any)?
      raw = @params[param]?
      raw.try { |value| parse_dict_values(value) }
    end

    private def parse_dict_values(raw : String) : Hash(String, JSON::Any)?
      stripped = raw.strip
      if stripped.starts_with?("{")
        if object = (JSON.parse(stripped) rescue nil).try(&.as_h?)
          return object
        end
        return Krikri::PythonLiteral.dict_json(stripped).try(&.as_h?)
      end
      return nil unless raw.includes?("=")
      fields = kv_fields(raw)
      return nil unless fields.all? { |field| field.includes?("=") }
      fields.each_with_object({} of String => JSON::Any) do |field, parsed|
        key, _, value = field.partition('=')
        parsed[key] = JSON::Any.new(value)
      end
    end

    private def json_string_array(values : Array(String)) : JSON::Any
      JSON::Any.new(values.map { |value| JSON::Any.new(value) })
    end

    # AnsibleModule validation over the merged spec, in
    # arg_spec.ArgumentSpecValidator.validate order: required -> types ->
    # choices -> required_together -> unsupported. The daemon connection
    # only happens after all of it.
    private def validate_arguments : PluginResult?
      if err = validate_required
        return err
      end

      if err = validate_types
        return err
      end

      if err = validate_choices
        return err
      end

      if err = validate_required_together
        return err
      end

      validate_unsupported
    end

    private def validate_required : PluginResult?
      return nil if @params["volume_name"]?
      missing_required_error(["volume_name"])
    end

    # Ansible's argument-spec validator checks the value the MODULE
    # process received, so its error wrapper names that value's Python type
    # (native_type_name: "int", "bool", "float", "NoneType", "list") and
    # each checker's own detail follows the value's shape. @params holds the
    # demoted TEXT of every param, so a native YAML scalar used to reach
    # these checks as a string and fail with "is of type str" - issue
    # #2638's docker_volume A/B sweep against ansible-core 2.21.6
    # (`labels: 5`, `driver_options: ~`, `timeout: true`) found the three
    # shapes this engine got wrong.
    #
    # The option order is the merged spec's own: _common_api.py builds it as
    # DOCKER_COMMON_ARGS first, then the module's own dict (an existing key
    # keeps the common block's position), and _validate_argument_types walks
    # the spec, so the FIRST bad option is the one Ansible reports.
    private def validate_types : PluginResult?
      INT_PARAMS.each do |param|
        next unless @params.has_key?(param)
        if err = check_int_type(param)
          return err
        end
      end
      BOOL_PARAMS.each do |param|
        next unless @params.has_key?(param)
        if err = check_bool_type(param)
          return err
        end
      end
      DICT_PARAMS.each do |param|
        next unless @params.has_key?(param)
        if err = check_dict_type(param)
          return err
        end
      end
      nil
    end

    # parameters.py skips a None outright when the option is not required
    # and its own spec default is None ("if value is None and not
    # spec.get('required') and spec.get('default') is None: continue"), so
    # `labels:` with no value is ABSENT to real, never a dict conversion
    # failure. Every other option's explicit null fails its type checker
    # with a NoneType wrapper.
    NULL_DEFAULTED_PARAMS = %w[labels tls_hostname ca_path client_cert client_key]

    # parameters.py's wrapper, its type slot filled with native_type_name().
    private def type_error(param : String, type_name : String, wanted : String, detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument '#{param}' is of type #{type_name} and we were unable to convert to #{wanted}: #{detail}")
    end

    # parameters.py's native_type_name(): the Python class __name__ of the
    # value the module received, not the class repr an older core printed.
    private def native_type_name(value : JSON::Any) : String
      case value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      else              "dict"
      end
    end

    # The param's native YAML value as the module process received it, or
    # nil when the task gave plain text. Non-string scalars ride
    # BasePlugin#non_string_param's markers and whole-span templated
    # containers ride the wire as real JSON; a plain string is
    # indistinguishable from the demoted text, so it stays nil and the
    # caller falls back to the string-shaped message.
    private def native_param_value(param : String) : JSON::Any?
      if marked = non_string_param(param)
        return marked
      end
      raw = @config["params"]?.try(&.as_h?).try(&.[param]?)
      return nil unless raw
      raw.as_s? ? nil : raw
    end

    # check_type_int: a Python bool IS an int, an integral float converts,
    # and everything else fails with f'"{value!r}" cannot be converted to an
    # int'.
    private def check_int_type(param : String) : PluginResult?
      if explicit_null_param?(param)
        return nil if NULL_DEFAULTED_PARAMS.includes?(param)
        return type_error(param, "NoneType", "int", "\"None\" cannot be converted to an int")
      end
      if native = native_param_value(param)
        return nil if native.raw.is_a?(Bool) || native.raw.is_a?(Int64)
        if raw = native.raw.as?(Float64)
          return nil if raw.finite? && raw == raw.trunc
        end
        return int_conversion_error(param, native)
      end
      raw = @params[param]
      return nil if int_convertible?(raw)
      int_type_error(param, raw)
    end

    private def int_conversion_error(param : String, value : JSON::Any) : PluginResult
      type_error(param, native_type_name(value), "int",
        "\"#{python_repr(value)}\" cannot be converted to an int")
    end

    # check_type_bool: bools pass, 0/1 ints and floats convert through
    # boolean(), any other scalar fails with convert_bool's own message
    # (whose BOOLEANS listing is a frozenset, so its member ORDER differs
    # between module processes - BoolConversion's fixed order is one of
    # real's), and a container never reaches boolean() at all.
    private def check_bool_type(param : String) : PluginResult?
      if explicit_null_param?(param)
        return nil if NULL_DEFAULTED_PARAMS.includes?(param)
        return type_error(param, "NoneType", "bool", "<class 'NoneType'> cannot be converted to a bool")
      end
      if native = native_param_value(param)
        case raw = native.raw
        when Bool
          nil
        when Int64
          raw == 0 || raw == 1 ? nil : bool_conversion_error(param, native)
        when Float64
          raw == 0.0 || raw == 1.0 ? nil : bool_conversion_error(param, native)
        else
          type_error(param, native_type_name(native), "bool",
            "<class '#{native_type_name(native)}'> cannot be converted to a bool")
        end
      else
        raw = @params[param]
        return nil if bool_convertible?(raw)
        bool_type_error(param, raw)
      end
    end

    private def bool_conversion_error(param : String, value : JSON::Any) : PluginResult
      type_error(param, native_type_name(value), "bool", PluginHelpers::BoolConversion.detail(python_str(value)))
    end

    # check_type_dict over the value the module received: a dict passes, a
    # native scalar or list fails with the class-repr TypeError
    # (check_type_dict never converts those), and a string goes through
    # check_type_dict's own parse rules.
    private def check_dict_type(param : String) : PluginResult?
      if explicit_null_param?(param)
        return nil if NULL_DEFAULTED_PARAMS.includes?(param)
        return type_error(param, "NoneType", "dict", "<class 'NoneType'> cannot be converted to a dict")
      end
      if native = native_param_value(param)
        return nil if native.as_h?
        return type_error(param, native_type_name(native), "dict",
          "<class '#{native_type_name(native)}'> cannot be converted to a dict")
      end
      check_dict_type_string(param, @params[param])
    end

    # Bare check_type_dict on a string: only a "{"-leading string is tried
    # as JSON and then as a Python literal (real's literal_eval fallback, so
    # "{'a': 'b'}" IS a dict), a string with "=" goes through the
    # quote/escape-aware key=value splitter whose fields must ALL carry
    # their own "=", and anything else is the bare TypeError. A JSON array
    # on the wire is a YAML list the module received as a list, which
    # check_type_dict rejects outright.
    private def check_dict_type_string(param : String, raw : String) : PluginResult?
      stripped = raw.strip
      if stripped.starts_with?("{")
        return nil if dict_from_braced_string(stripped)
        return type_error(param, "str", "dict", "unable to evaluate string as dictionary")
      end
      if (JSON.parse(stripped) rescue nil).try(&.as_a?)
        return type_error(param, "list", "dict", "<class 'list'> cannot be converted to a dict")
      end
      unless raw.includes?("=")
        return type_error(param, "str", "dict", "dictionary requested, could not parse JSON or key=value")
      end
      return nil if kv_fields(raw).all? { |field| field.includes?("=") }
      type_error(param, "str", "dict", "unable to evaluate string in the \"key=value\" format as dictionary")
    end

    # real's check_type_dict brace branch: json.loads first, then
    # literal_eval; either may produce the dict.
    private def dict_from_braced_string(value : String) : Bool
      return true if (JSON.parse(value) rescue nil).try(&.as_h?)
      !Krikri::PythonLiteral.dict_json(value).try(&.as_h?).nil?
    end

    # validation.py's key=value field splitter: fields are separated by a
    # comma OR a space outside quotes, and a backslash escapes the next
    # character. The quote characters themselves are dropped, which is why
    # real reads `a="b c"` as {a: "b c"}.
    private def kv_fields(raw : String) : Array(String)
      fields = [] of String
      buffer = String::Builder.new
      in_quote = nil
      in_escape = false
      raw.strip.each_char do |char|
        if in_escape
          buffer << char
          in_escape = false
        elsif char == '\\'
          in_escape = true
        elsif in_quote.nil? && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote == char
          in_quote = nil
        elsif in_quote.nil? && (char == ',' || char == ' ')
          field = buffer.to_s
          fields << field unless field.empty?
          buffer = String::Builder.new
        else
          buffer << char
        end
      end
      field = buffer.to_s
      fields << field unless field.empty?
      fields
    end

    # parameters.py's choices check runs on the CONVERTED value, so the
    # native YAML literal is compared as check_type_str's own spelling of
    # it: Python str() ("True", "5") for a scalar, its repr for a container
    # ("['present']", which real rejects), and "" for an explicit null.
    private def validate_choices : PluginResult?
      CHOICE_PARAMS.each do |param, allowed|
        next unless @params.has_key?(param)
        value = converted_str_param(param)
        next if allowed.includes?(value)
        return choices_error(param, allowed, value)
      end
      nil
    end

    # check_type_str's conversion of the value Ansible's choices check sees:
    # None becomes "" (the 2.19+ backwards-compatibility branch), a string
    # stays as-is, anything else Python str().
    private def converted_str_param(param : String) : String
      return "" if explicit_null_param?(param)
      if native = native_param_value(param)
        return python_str(native)
      end
      @params[param]? || ""
    end

    # _util.py's DOCKER_REQUIRED_TOGETHER, shared by every API module.
    private def validate_required_together : PluginResult?
      PluginHelpers::DockerCommonArgs.required_together_failure(@params)
    end

    private def validate_unsupported : PluginResult?
      unsupported = unsupported_param_keys(@params, SPEC)
      return nil if unsupported.empty?
      unsupported_params_error("community.docker.docker_volume", unsupported, SPEC)
    end

    # One has_different_config() entry: the option name, the requested
    # (`parameter`) and the volume's current (`active`) value.
    record DriftEntry, name : String, parameter : JSON::Any?, active : JSON::Any?

    class Drift
      getter entries = [] of DriftEntry

      def add(name : String, parameter : JSON::Any?, active : JSON::Any?) : Nil
        @entries << DriftEntry.new(name, parameter, active)
      end

      def empty? : Bool
        @entries.empty?
      end

      def names : Array(String)
        @entries.map(&.name)
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::DockerVolumePlugin.new(config)
plugin.run
