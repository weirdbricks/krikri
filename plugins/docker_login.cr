#!/usr/bin/env crystal
# community.docker.docker_login - registry authentication, storing
# credentials in the docker CLI config file or a configured credential
# helper. Behavior matched to community.docker 5.2.1's docker_login.py
# (round 300108: oasis_roles.molecule_docker_ci uses it; previously
# unavailable -> rc=4 "unavailable modules").
#
# The module never runs `docker login` and never talks to the registry
# itself: it validates the credentials with the DAEMON's POST /auth and
# writes the config file (DockerFileStore) or invokes the configured
# docker-credential-<name> helper (issue #2569 - the old CLI shell-out
# needed a docker binary, a reachable registry, and ignored check mode).
#
# Matching surface:
# - the full AnsibleModule validation of the merged spec (registry_url
#   aliases, username/password required_if for state=present, state
#   choices, client_cert/client_key, unsupported params, no_log)
#   BEFORE the client is constructed.
# - the client construction real does in main() before LoginManager: the
#   SDK import gate, TLS checks, docker_host parsing, and the GET /version
#   round trip (plus its 1.25 minimum), all of which also gate a
#   state=absent logout.
# - state=present: _login's stored-auth short circuit (username match and
#   no reauthorize, then the password compare that forces a re-login),
#   POST /auth, and update_credentials' store comparison. login_result is
#   the daemon's /auth response (or the stored authcfg, password
#   stripped) - NOT a synthesized address/username pair.
# - state=absent: DockerFileStore.erase (exact registry key), changed
#   when an entry was present, login_result stays {}.
# - check mode: authentication still runs, but no config/helper write
#   happens and changed reports what a real run would have done.
require "json"
require "base64"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_common_args"
require "../src/krikri/plugin_helpers/docker_login"

module Krikri
  class DockerLoginPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real merged argument_spec (community.docker docker_login.py +
    # _util.py's DOCKER_COMMON_ARGS), name => aliases. The API client
    # (not the CLI client) is used here, so timeout/use_ssh_client/
    # debug ARE in the spec and there is no cli_context.
    SPEC = PluginHelpers::DockerClient::COMMON_SPEC.merge({
      "registry_url" => %w[registry url],
      "username"     => %w[],
      "password"     => %w[],
      "reauthorize"  => %w[reauth],
      "state"        => %w[],
      "config_path"  => %w[dockercfg_path],
    })

    # Real seeds its result dict as `{"changed": False, "actions": [],
    # "login_result": {}}` and then DELETES `actions` again before
    # exit_json (docker_login.py's main) - so a successful register
    # carries exactly changed + login_result, with the module protocol's
    # `failed` last. Live-verified against ansible-core 2.21.6 +
    # community.docker 5.2.1 (a state=absent logout registers
    # {"changed": false, "login_result": {}, "failed": false}, no msg).
    KEY_ORDER = %w[changed login_result failed]

    # docker_login.py's main() wrapper for a DockerException escaping the
    # module body (e.g. an InvalidConfigFile raised while a logout loads
    # the credential store) - fail_json with no exception argument.
    DOCKER_ERROR_PREFIX = "An unexpected Docker error occurred: "

    def execute : PluginResult
      # Ansible's _handle_aliases runs before every check and every
      # param read, so `url:`/`docker_url:`/`reauth:` behave exactly
      # like their canonical spellings (and the LAST alias listed wins
      # when two are given).
      resolve_param_aliases!(SPEC)

      if err = validate_arguments
        return err
      end

      registry_url = parameter("registry_url", PluginHelpers::DockerLogin::DEFAULT_REGISTRY_URL)
      username = nullable_parameter("username")
      password = nullable_parameter("password")
      reauthorize = true?(@params["reauthorize"]?)
      state = parameter("state", "present")
      config_path = expand_dollar_vars(parameter("config_path", PluginHelpers::DockerLogin::DEFAULT_CONFIG_PATH) || "")
      config_path = expand_tilde(config_path)
      home = ENV["HOME"]? || expand_tilde("~")

      # AnsibleDockerClientBase.get_connect_params builds its TLS config,
      # then APIClient.__init__ runs the SDK import gate, loads and PARSES
      # the default docker config (DOCKER_CONFIG / ~/.docker/config.json /
      # ~/.dockercfg), and only then parses docker_host. A malformed
      # default config therefore fails "Error connecting: ..." even when
      # the task points config_path somewhere else, and before a bad
      # docker_host is reported - so both steps run explicitly here
      # (build repeats them, its gate memoized).
      PluginHelpers::DockerClient.validate_tls_params!(@params)
      PluginHelpers::DockerClient.sdk_import_gate
      begin
        PluginHelpers::DockerLogin.load_config(nil, home)
      rescue ex : PluginHelpers::DockerLogin::InvalidConfigFile | PluginHelpers::DockerLogin::AuthDecodeError
        raise DockerClientConfigError.new("Error connecting: #{ex.message}")
      end

      client, _ = PluginHelpers::DockerClient.build(@params)
      # docker_login.py's main constructs its AnsibleDockerClient BEFORE
      # LoginManager.run() looks at state:, and that construction's first
      # round trip is GET /version - so an unusable daemon fails a
      # state=absent logout too, and the 1.25 minimum applies to the
      # version the daemon actually reports. A PINNED api_version skips
      # the fetch (the SDK reuses the given string), which is also the
      # version its APIError URLs then quote.
      pinned_version = PluginHelpers::DockerClient.resolved_api_version(@params)
      api_version = if pinned_version.downcase == "auto"
                      fetched = PluginHelpers::DockerClient.daemon_version(client, @params)
                      PluginHelpers::DockerClient.require_daemon_api_version!(fetched)
                      fetched
                    else
                      pinned_version
                    end

      if state == "absent"
        return logout(registry_url, config_path, home)
      end

      login(client, api_version, registry_url, username, password, reauthorize, config_path, home)
    rescue ex : PluginHelpers::DockerClient::InvalidDockerHostError | Socket::ConnectError | Socket::Addrinfo::Error
      PluginResult.new(changed: false, failed: true, msg: PluginHelpers::DockerClient.connect_failure_text(ex, @params))
    rescue ex : PluginHelpers::DockerLogin::InvalidConfigFile | PluginHelpers::DockerLogin::CredentialsStoreError
      # A DockerException escaping LoginManager.run (logout's config load,
      # a credential-store error wrapped by resolve_authconfig, or
      # update_credentials' InvalidConfigFile) takes main()'s own
      # fail_json wrapper.
      PluginResult.new(changed: false, failed: true, msg: "#{DOCKER_ERROR_PREFIX}#{ex.message}")
    rescue ex : PluginHelpers::DockerLogin::StoreError | PluginHelpers::DockerLogin::AuthDecodeError
      # An exception escaping LoginManager.run (a config/Legacy file
      # write failure, a malformed entry decoded during logout, a
      # helper's non-not-found error during update_credentials) is an
      # uncaught module exception in real: AnsibleModule's crash brief,
      # no fail_json msg. CredentialsNotFound is a StoreError subclass.
      PluginResult.module_crash(ex.message || "")
    end

    # LoginManager's login() + _login() + update_credentials().
    private def login(client : KrikriDocker::Client, api_version : String, registry_url : String?, username : String?,
                      password : String?, reauthorize : Bool, config_path : String, home : String) : PluginResult
      response = begin
        login_attempt(client, api_version, registry_url, username, password, reauthorize, config_path, home)
      rescue ex
        # login() catches EVERY exception from _login (the broad
        # `except Exception`) and reports it under this prefix; no_log
        # censoring then applies to the finished message.
        return censor(PluginResult.new(changed: false, failed: true,
          msg: "Logging into #{display(registry_url)} for user #{display(username)} failed - #{ex.message}"), password)
      end

      # update_credentials asserts both credentials are present: a task
      # with `username: ~` passes required_if (key presence) but crashes
      # the module here, after the /auth round trip.
      raise PluginHelpers::DockerLogin::StoreError.new("") if username.nil? || password.nil?

      updated = update_credentials(registry_url, username, password, reauthorize, config_path, home)
      censor(success_result(changed: updated, login_result: response), password)
    end

    # _login(reauth): short-circuit on the stored username, then the
    # password comparison in login() forces a real authorization when the
    # stored secret differs.
    private def login_attempt(client : KrikriDocker::Client, api_version : String, registry_url : String?, username : String?,
                              password : String?, reauthorize : Bool, config_path : String, home : String) : JSON::Any
      config = PluginHelpers::DockerLogin.load_config(config_path, home)
      authcfg = config.resolve_authconfig(registry_url)
      stored_username = authcfg.try &.["username"]?
      response : JSON::Any
      if authcfg && stored_username.try(&.as_s?) == username && !reauthorize
        response = JSON::Any.new(authcfg.not_nil!)
      else
        response = post_auth(client, api_version, registry_url, username, password)
        add_auth(config, registry_url, username, password)
      end

      # The short-circuit answer carries the stored password; if it is
      # not the one the task supplied, the registry is the only reliable
      # source (and the subsequent store comparison then writes it).
      if response.as_h?.try(&.has_key?("password"))
        stored_password = response["password"]?.try(&.as_s?)
        if !reauthorize && stored_password != password
          response = post_auth(client, api_version, registry_url, username, password)
          add_auth(config, registry_url, username, password)
        end
        response.as_h?.try &.delete("password")
      end
      response
    end

    # The POST /auth body: the SDK's _post_json drops None values, so an
    # explicit null username/password/serveraddress never reaches the
    # wire. The response is the daemon's own JSON, which becomes
    # login_result verbatim.
    private def post_auth(client : KrikriDocker::Client, api_version : String, registry_url : String?, username : String?, password : String?) : JSON::Any
      fields = {} of String => JSON::Any
      fields["username"] = JSON::Any.new(username) if username
      fields["password"] = JSON::Any.new(password) if password
      fields["serveraddress"] = JSON::Any.new(registry_url) if registry_url
      headers = HTTP::Headers{"Content-Type" => "application/json"}
      response = client.request("POST", "/auth", headers, JSON::Any.new(fields).to_json)
      unless response.success?
        raise LoginError.new(PluginHelpers::DockerSdkError.api_error_text(
          client, @params, KrikriDocker::Errors::DockerAPIError.new(response), api_version))
      end
      JSON.parse(response.body)
    rescue JSON::ParseException
      raise LoginError.new("Expecting value: line 1 column 1 (char 0)")
    end

    # add_auth's in-memory update (registry_url or INDEX_NAME, Python's
    # `or` making the empty string fall back too).
    private def add_auth(config, registry_url : String?, username : String?, password : String?) : Nil
      key = registry_url && !registry_url.empty? ? registry_url : PluginHelpers::DockerLogin::INDEX_NAME
      data = {} of String => JSON::Any
      data["username"] = JSON::Any.new(username) if username
      data["password"] = JSON::Any.new(password) if password
      data["email"] = JSON::Any.new(nil)
      data["serveraddress"] = JSON::Any.new(registry_url) if registry_url
      config.add_auth(key, data)
    end

    # update_credentials: a fresh credential store over config_path (the
    # SDK's get_credential_store_instance reloads the config there), then
    # the store comparison. check_mode skips the write but still reports
    # the change a real run would make.
    private def update_credentials(registry_url : String?, username : String, password : String,
                                   reauthorize : Bool, config_path : String, home : String) : Bool
      store = credential_store(registry_url, config_path, home)
      current = begin
        store.get(registry_url)
      rescue PluginHelpers::DockerLogin::CredentialsNotFound
        # update_credentials seeds a not-found current as {"", ""}, so an
        # empty username+password compares equal and stores nothing.
        PluginHelpers::DockerLogin::Credentials.new("", "")
      end
      return false unless current.username != username || current.secret != password || reauthorize
      store.store(registry_url, username, password) unless check_mode?
      true
    end

    # LoginManager.logout(): the registry's exact entry is erased from
    # the credential store; nothing else in the result changes.
    private def logout(registry_url : String?, config_path : String, home : String) : PluginResult
      store = credential_store(registry_url, config_path, home)
      begin
        store.get(registry_url)
      rescue PluginHelpers::DockerLogin::CredentialsNotFound
        return success_result(changed: false, login_result: JSON.parse("{}"))
      end
      store.erase(registry_url) unless check_mode?
      success_result(changed: true, login_result: JSON.parse("{}"))
    end

    # get_credential_store_instance: a helper (credHelpers[registry] or
    # credsStore) wins over DockerFileStore.
    private def credential_store(registry_url : String?, config_path : String, home : String) : PluginHelpers::DockerLogin::DockerFileStore | PluginHelpers::DockerLogin::CredentialStore
      config = PluginHelpers::DockerLogin.load_config(config_path, home)
      if name = PluginHelpers::DockerLogin.credential_store_name(config, registry_url)
        PluginHelpers::DockerLogin::CredentialStore.new(name)
      else
        PluginHelpers::DockerLogin::DockerFileStore.new(config_path)
      end
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    # A successful login/logout carries no msg: Ansible's `actions` list
    # (which held every human-readable line) is deleted before exit_json,
    # so nothing survives it but changed and login_result.
    private def success_result(changed : Bool, login_result : JSON::Any) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false,
        login_result: login_result)
      result.key_order = KEY_ORDER
      result
    end

    # Real remove_values(): password is no_log, so its value never
    # appears anywhere in the result - messages AND the daemon's
    # login_result payload (whole-value equality becomes
    # VALUE_SPECIFIED_IN_NO_LOG_PARAMETER, occurrences become 8 stars,
    # mapping keys included).
    private def censor(result : PluginResult, password : String?) : PluginResult
      secret = password.presence
      return result unless secret
      result.msg = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if result.msg == secret
      result.msg = result.msg.gsub(secret, "*" * 8)
      if login_result = result.extra["login_result"]?
        result.extra["login_result"] = censor_json(login_result, secret)
      end
      result
    end

    private def censor_json(value : JSON::Any, secret : String) : JSON::Any
      case raw = value.raw
      when String
        raw == secret ? JSON::Any.new("VALUE_SPECIFIED_IN_NO_LOG_PARAMETER") : JSON::Any.new(raw.gsub(secret, "*" * 8))
      when Array
        JSON::Any.new(raw.map { |item| censor_json(item, secret) })
      when Hash
        censored = {} of String => JSON::Any
        raw.each do |key, item|
          new_key = key == secret ? "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" : key.gsub(secret, "*" * 8)
          censored[new_key] = censor_json(item, secret)
        end
        JSON::Any.new(censored)
      else
        value
      end
    end

    # AnsibleModule validation over the merged spec, in
    # arg_spec.ArgumentSpecValidator.validate order: required ->
    # types (merged-spec order: common args first) -> choices ->
    # required_together -> required_if -> unsupported (deferred last).
    # The daemon connection only happens after all of it.
    private def validate_arguments : PluginResult?
      if err = validate_types
        return err
      end

      if err = validate_choices
        return err
      end

      if err = validate_required_together
        return err
      end

      if err = validate_required_if
        return err
      end

      validate_unsupported
    end

    private def validate_types : PluginResult?
      {"timeout" => "int", "tls" => "bool", "use_ssh_client" => "bool", "validate_certs" => "bool", "debug" => "bool", "reauthorize" => "bool"}.each do |param, type|
        next unless @params.has_key?(param)
        # An explicit null on an option WITH a default still goes through
        # the type validator (parameters.py only skips default-less
        # Nones), so these options report the NoneType wording.
        if explicit_null_param?(param)
          return type == "int" ? int_none_type_error(param) : bool_none_type_error(param)
        end
        raw = @params[param]
        if type == "int"
          next if raw.to_i32?
          return int_type_error(param, raw)
        else
          next if bool_convertible?(raw)
          return bool_type_error(param, raw)
        end
      end
      nil
    end

    private def validate_choices : PluginResult?
      state = parameter("state", "present")
      return nil if state.nil?
      return nil if %w[present absent].includes?(state)
      choices_error("state", %w[present absent], state)
    end

    private def validate_required_together : PluginResult?
      PluginHelpers::DockerCommonArgs.required_together_failure(@params)
    end

    private def validate_required_if : PluginResult?
      return nil if parameter("state", "present") != "present"
      missing = %w[username password].select { |param| @params[param]?.nil? }
      return nil if missing.empty?
      PluginResult.new(changed: false, failed: true,
        msg: "state is present but all of the following are missing: #{missing.join(", ")}")
    end

    private def validate_unsupported : PluginResult?
      unsupported = unsupported_param_keys(@params, SPEC)
      return nil if unsupported.empty?
      unsupported_params_error("community.docker.docker_login", unsupported, SPEC)
    end

    # A canonical param's value: nil when absent, and nil when the task
    # passed an explicit null (Python's None) - Ansible keeps that key
    # absent from the defaults pass.
    private def nullable_parameter(key : String) : String?
      return nil unless @params.has_key?(key)
      return nil if explicit_null_param?(key)
      @params[key]
    end

    # A param with a declared default. AnsibleModule's type validation
    # only skips a None value when the option has NO default; with one
    # (registry_url, state, config_path, ...) check_type_str turns the
    # explicit null into "", which is why `registry_url: ~` stores under
    # the empty key and `state: ~` fails the choices check with an empty
    # "got:".
    private def parameter(key : String, default : String) : String?
      return default unless @params.has_key?(key)
      return "" if explicit_null_param?(key)
      @params[key]
    end

    # Python's str() slot in the module's f-strings (None renders as
    # "None").
    private def display(value : String?) : String
      value.nil? ? "None" : value
    end

    # Raised where real's own exceptions would be - only to carry the
    # already-rendered message out of the helper calls.
    class LoginError < Exception
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DockerLoginPlugin.new(config)
plugin.run
