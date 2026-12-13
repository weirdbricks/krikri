require "json"
require "./docker_client"

module Krikri
  module PluginHelpers
    # DockerCliProbe - real community.docker's CLI-client modules
    # (docker_image_build, docker_compose_v2) construct a DockerCLIClient
    # BEFORE any module logic runs, and that constructor's first act is
    # `docker version --format '{{ json . }}'` through
    # run_command(check_rc=True) (module_utils/common_cli.py). A daemon
    # that cannot be reached therefore fails those modules at this probe
    # with the CLI's own stderr as the message - NOT the Python SDK's
    # "Error connecting: ..." wording the API-client modules use - plus
    # the run_command failure shape (cmd/rc/stdout/stderr + _lines).
    #
    # Reproduced here so both plugins run the same probe first: resolve
    # the docker CLI (get_bin_path('docker') - the CLI-process PATH, not
    # the controller's), then the probe through call_cli_json (real's
    # constructor parses the version output as JSON - a CLI answering
    # rc=0 with garbage, /bin/true being the corpus case, fails there
    # with the "Error while parsing JSON output of ..." shape, not on
    # the rc at all).
    module DockerCliProbe
      record Failure,
        # nil when the CLI itself was missing (real's
        # 'Cannot find docker CLI in path...' fail_json has no cmd/rc)
        cmd : String?,
        msg : String,
        rc : Int32,
        stdout : String,
        stderr : String

      alias Runner = String -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)

      # The daemon URL common_cli.py falls back to when neither a
      # docker_host nor a cli_context is in play (DEFAULT_DOCKER_HOST).
      DEFAULT_HOST = "unix:///var/run/docker.sock"

      # The argv prefix real's DockerCLIClient builds once in
      # common_cli.py (self._cli_base) and prepends to EVERY CLI call it
      # makes, in this exact order (AnsibleDockerClientBase.__init__):
      # the docker_cli param (or the plain `docker` name - #probe has
      # already proved it resolves when it runs first), then
      # `--host <docker_host>` unless a cli_context: is in play (real's
      # own rule: no docker_host and no cli_context means the default
      # daemon URL, still passed explicitly), then `--tlsverify` when
      # validate_certs: is set else `--tls` when tls: is set, then
      # `--tlscacert/--tlscert/--tlskey <ca_path/client_cert/client_key>`
      # for whichever cert paths are present (no DOCKER_CERT_PATH
      # fallback on this path - AnsibleModule's params already carry
      # the alias spellings verbatim and real copies those keys only),
      # and finally `--context <cli_context>` when one is in play. The
      # TLS flags matter beyond cosmetics: they decide which daemon
      # (and over which transport) the CLI talks to. Shim-recorded
      # against ansible-playbook 2.21.6 + community.docker 5.2.1.
      #
      # *params* is the plugin's raw param hash, read through the same
      # precedence DockerClient uses for the API-client modules
      # (canonical name, task environment: overlay, process env) for
      # the bool/DOCKER_HOST fallbacks - but docker_host/cli_context
      # values themselves only ever come from the task params (after
      # alias resolution where the plugin does it), matching what the
      # probe previously took; the env fallbacks only decide the
      # --tls/--tlsverify booleans and, via DOCKER_HOST, whether a
      # --host is emitted at all when cli_context: suppresses it.
      def self.base_args(docker_cli : String?, docker_host : String?, cli_context : String?, params : Hash(String, String) = {} of String => String) : Array(String)
        args = [docker_cli.presence || "docker"]
        host = docker_host.presence || DockerClient.resolved_docker_host(params).presence
        context = cli_context.presence
        # No --host under a cli_context - even when a docker_host:
        # param or DOCKER_HOST is set (param-level mutual exclusion
        # already rejected a task giving both, but the env fallback
        # alone must not resurrect the flag).
        unless context
          args << "--host" << (host || DEFAULT_HOST)
        end
        if DockerClient.cli_tls_verify?(params)
          args << "--tlsverify"
        elsif DockerClient.cli_tls?(params)
          args << "--tls"
        end
        if (ca = first_param(params, "ca_path", "ca_cert", "cacert_path", "tls_ca_cert"))
          args << "--tlscacert" << ca
        end
        if (cert = first_param(params, "client_cert", "cert_path", "tls_client_cert"))
          args << "--tlscert" << cert
        end
        if (key = first_param(params, "client_key", "key_path", "tls_client_key"))
          args << "--tlskey" << key
        end
        args << "--context" << context if context
        args
      end

      # #base_args rendered for embedding in a shell command string
      # (shlex.quote semantics - bare when safe, matching how real's
      # _compose_cmd_str/_clean_args render the same argv).
      def self.base_command(docker_cli : String?, docker_host : String?, cli_context : String?, params : Hash(String, String) = {} of String => String) : String
        base_args(docker_cli, docker_host, cli_context, params).map { |arg| shlex_quote(arg) }.join(" ")
      end

      # The value under the first of *names* the task actually carries
      # (canonical name or any alias spelling - AnsibleModule validates
      # the merged spec but keeps whichever spelling the task used).
      # An explicitly-empty value counts as present-but-empty and so
      # stops the search, matching real's truthiness checks below
      # (an empty alias value still suppresses a later spelling's flag
      # because `if common_args["ca_path"]:` only ever reads the one
      # canonical key AnsibleModule resolved).
      private def self.first_param(params : Hash(String, String), *names : String) : String?
        names.each do |name|
          return params[name] if params.has_key?(name)
        end
        nil
      end

      # The resolved docker CLI path (the docker_cli param, else the
      # `command -v docker` resolution) alongside the probe outcome - the
      # buildx gate needs the same path real's get_cli() renders into its
      # failure message.
      record Result, failure : Failure?, cli : String

      # Runs the probe through *run* (the plugin's remote_exec). Returns
      # a Result whose #failure is nil when the daemon answered, otherwise
      # the Failure to fail the task with.
      def self.probe(run : Runner, docker_cli : String?, docker_host : String?, cli_context : String? = nil, params : Hash(String, String) = {} of String => String) : Result
        cli = docker_cli.presence
        if cli.nil?
          resolved = run.call("command -v docker")
          if resolved[:exit_code] != 0 || resolved[:stdout].strip.empty?
            return Result.new(failure: missing_cli_failure, cli: "")
          end
          cli = resolved[:stdout].strip
        end

        # common_cli.py: no docker_host and no cli_context => the default
        # daemon URL, passed explicitly (the CLI would otherwise consult
        # its own context configuration).
        args = base_args(cli, docker_host, cli_context, params)
        args += ["version", "--format", "{{ json . }}"]

        cmd = args.map { |arg| shlex_quote(arg) }.join(" ")
        result = run.call(cmd)
        # call_cli_json(check_rc=True): a non-zero rc fails first with
        # run_command's shape (msg = stderr rstrip), and only a
        # successful rc reaches the JSON parse - rc=0 with unparseable
        # stdout (/bin/true) fails with call_cli_json's own
        # "Error while parsing JSON output of ..." shape instead.
        failure = unless result[:exit_code] == 0
          Failure.new(
            cmd: cmd,
            msg: result[:stderr].rstrip,
            rc: result[:exit_code],
            stdout: result[:stdout],
            stderr: result[:stderr])
        else
          begin
            JSON.parse(result[:stdout])
            nil
          rescue ex : JSON::ParseException
            Failure.new(
              cmd: cmd,
              msg: json_parse_message(cmd, result[:stdout], result[:stderr], ex.message.to_s),
              rc: result[:exit_code],
              stdout: result[:stdout],
              stderr: result[:stderr])
          end
        end
        Result.new(failure: failure, cli: cli)
      end

      # call_cli_json's fail_json message (common_cli.py): the Python
      # simplejson decoder's error text, the full stdout, a blank line,
      # then stderr - the cmd/rc/stdout/stderr kwargs ride along on the
      # Failure so the plugin renders the same keys. The exception text
      # is translated to CPython's json wording (see #python_json_error)
      # because that is what real prints; Crystal's own differs.
      def self.json_parse_message(cmd : String, stdout : String, stderr : String, crystal_ex : String) : String
        "Error while parsing JSON output of #{cmd}: #{python_json_error(stdout, crystal_ex)}\nJSON output: #{stdout}\n\nError output:\n#{stderr}"
      end

      # CPython json.loads' error text for *stdout* ("Expecting value:
      # line 1 column 1 (char 0)" and friends) - the corpus case is the
      # empty output, but any garbage the CLI prints on rc=0 lands here,
      # so the common decoder states are mapped rather than hard-coding
      # the empty case. *crystal_ex* is only the fallback for shapes
      # this mapping does not recognise.
      def self.python_json_error(stdout : String, crystal_ex : String) : String
        error = PythonJsonErrorScanner.new(stdout).scan
        return error if error
        crystal_ex
      end

      # A tiny scanner mirroring CPython's JSONDecodeError positions for
      # the shapes a CLI actually emits in place of JSON: empty/blank
      # output, a bare word, truncated containers and trailing data.
      # Positions are character-based (CPython counts str indices); the
      # CLI output here is ASCII in practice.
      private class PythonJsonErrorScanner
        @string_start = 0
        @string_error : String? = nil

        def initialize(@text : String)
          @pos = 0
        end

        def scan : String?
          skip_ws
          return expecting_value if at_end?
          case peek
          when '{'
            scan_object
          when '['
            scan_array
          when '"'
            scan_string ? trailing_data : (@string_error || unterminated_string(@string_start))
          when 't', 'f', 'n'
            scan_literal ? trailing_data : expecting_value_at(@pos)
          when '-', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'
            scan_number || trailing_data
          else
            expecting_value
          end
        end

        private def scan_object : String?
          advance # '{'
          skip_ws
          return expecting_property if at_end?
          if peek == '}'
            advance
            return trailing_data
          end
          loop do
            skip_ws
            return expecting_property if at_end?
            return expecting_property unless peek == '"'
            return string_failure unless scan_string
            skip_ws
            return expecting_colon if at_end?
            unless peek == ':'
              return expecting_colon
            end
            advance
            error = scan_value
            return error if error
            tail = object_tail
            return tail if tail.is_a?(String)
            break if tail == :closed
          end
          trailing_data
        end

        # After one object member: :closed when '}' ended the object,
        # :continue past a ',' (next member), or the error string.
        private def object_tail : Symbol | String
          skip_ws
          return expecting_delimiter_comma if at_end?
          if peek == '}'
            advance
            :closed
          elsif peek == ','
            comma = @pos
            advance
            skip_ws
            if !at_end? && peek == '}'
              "Illegal trailing comma before end of object: line #{line_of(comma)} column #{column_of(comma)} (char #{comma})"
            else
              :continue
            end
          else
            expecting_delimiter_comma
          end
        end

        private def scan_array : String?
          advance # '['
          skip_ws
          if !at_end? && peek == ']'
            advance
            return trailing_data
          end
          loop do
            error = scan_value
            return error if error
            skip_ws
            return expecting_delimiter_comma if at_end?
            if peek == ']'
              advance
              return trailing_data
            elsif peek == ','
              comma = @pos
              advance
              skip_ws
              if !at_end? && peek == ']'
                return "Illegal trailing comma before end of array: line #{line_of(comma)} column #{column_of(comma)} (char #{comma})"
              end
              next
            else
              return expecting_delimiter_comma
            end
          end
        end

        # Returns an error string, or nil when a value parsed cleanly.
        private def scan_value : String?
          skip_ws
          return expecting_value if at_end?
          case peek
          when '{' then scan_object
          when '[' then scan_array
          when '"'
            scan_string ? nil : string_failure
          when 't', 'f', 'n' then scan_literal ? nil : expecting_value_at(@pos)
          when '-', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'
            scan_number
          else
            expecting_value
          end
        end

        # @string_error carries the Invalid-\escape wording when the
        # failure is an escape (CPython reports that, not
        # "Unterminated string"); nil means the string simply ran out.
        private def scan_string : Bool
          @string_start = @pos
          @string_error = nil
          advance # '"'
          until at_end?
            char = peek!
            if char == '"'
              advance
              return true
            elsif char == '\\'
              escape_pos = @pos
              advance
              unless at_end?
                esc = peek!
                if esc == 'u'
                  advance
                  valid = true
                  4.times do
                    if at_end? || !hex?(peek!)
                      valid = false
                      break
                    end
                    advance
                  end
                  unless valid
                    @string_error = "Invalid \\uXXXX escape: line #{line_of(escape_pos + 1)} column #{column_of(escape_pos + 1)} (char #{escape_pos + 1})"
                    return false
                  end
                elsif "nt\"\\/bfru".includes?(esc)
                  advance
                else
                  @string_error = invalid_escape(escape_pos)
                  return false
                end
              end
            else
              advance
            end
          end
          false
        end

        private def string_failure : String
          @string_error || unterminated_string(@string_start)
        end

        private def scan_literal : Bool
          case peek
          when 't' then scan_literal_word("true")
          when 'f' then scan_literal_word("false")
          when 'n' then scan_literal_word("null")
          else          false
          end
        end

        private def scan_literal_word(word : String) : Bool
          return false unless @text[@pos, word.size]? == word
          @pos += word.size
          true
        end

        # Mirrors CPython's number grammar loosely: the full token is
        # consumed, then Python's float()/int() reparse decides; a
        # malformed token reports "Expecting value" at its start on
        # some shapes and "Extra data" after the valid prefix on
        # others - either is close enough for garbage CLI output,
        # which in practice is empty or prose.
        private def advance_digits : Nil
          until at_end? || !digit?(peek!)
            advance
          end
        end

        private def scan_number : String?
          start = @pos
          advance if !at_end? && peek == '-'
          return expecting_value_at(start) if at_end? || !digit?(peek!)
          if peek == '0'
            advance
          else
            advance_digits
          end
          scan_fraction
          scan_exponent
          nil
        end

        # CPython only consumes '.' when a digit follows; '1.' is the
        # valid number '1' plus Extra data at the '.'.
        private def scan_fraction : Nil
          return if at_end? || peek != '.'
          save = @pos
          advance
          if !at_end? && digit?(peek!)
            advance_digits
          else
            @pos = save
          end
        end

        private def scan_exponent : Nil
          return if at_end? || (peek != 'e' && peek != 'E')
          save = @pos
          advance
          advance if !at_end? && (peek == '+' || peek == '-')
          if !at_end? && digit?(peek!)
            advance_digits
          else
            @pos = save
          end
        end

        private def trailing_data : String?
          skip_ws
          return nil if at_end?
          "Extra data: line #{line_of(@pos)} column #{column_of(@pos)} (char #{@pos})"
        end

        private def expecting(msg : String) : String
          "#{msg}: line #{line_of(@pos)} column #{column_of(@pos)} (char #{@pos})"
        end

        private def expecting_value : String
          expecting_value_at(@pos)
        end

        private def expecting_value_at(pos : Int32) : String
          "Expecting value: line #{line_of(pos)} column #{column_of(pos)} (char #{pos})"
        end

        private def expecting_property : String
          "Expecting property name enclosed in double quotes: line #{line_of(@pos)} column #{column_of(@pos)} (char #{@pos})"
        end

        private def expecting_colon : String
          "Expecting ':' delimiter: line #{line_of(@pos)} column #{column_of(@pos)} (char #{@pos})"
        end

        private def expecting_delimiter_comma : String
          "Expecting ',' delimiter: line #{line_of(@pos)} column #{column_of(@pos)} (char #{@pos})"
        end

        private def unterminated_string(start : Int32) : String
          "Unterminated string starting at: line #{line_of(start)} column #{column_of(start)} (char #{start})"
        end

        private def invalid_escape(pos : Int32) : String
          "Invalid \\escape: line #{line_of(pos)} column #{column_of(pos)} (char #{pos})"
        end

        private def line_of(pos : Int32) : Int32
          @text[0...Math.min(pos, @text.size)].count('\n') + 1
        end

        private def column_of(pos : Int32) : Int32
          return pos + 1 if pos <= 0
          last_nl = @text.rindex('\n', Math.min(pos, @text.size) - 1)
          last_nl ? pos - last_nl : pos + 1
        end

        private def skip_ws : Nil
          until at_end? || !(peek == ' ' || peek == '\t' || peek == '\n' || peek == '\r')
            advance
          end
        end

        private def peek : Char?
          at_end? ? nil : @text[@pos]
        end

        # peek! without the lint offence: every caller has
        # just established !at_end?, so the raise is unreachable.
        private def peek! : Char
          peek || raise "peek past end of JSON output"
        end

        private def at_end? : Bool
          @pos >= @text.size
        end

        private def advance : Nil
          @pos += 1
        end

        private def digit?(char : Char) : Bool
          char.ascii_number?
        end

        private def hex?(char : Char) : Bool
          char.ascii_number? || ('a' <= char <= 'f') || ('A' <= char <= 'F')
        end
      end

      # Real's buildx-plugin gate (docker_image_build.py's
      # ImageBuilder.__init__) and compose-plugin fallback
      # (_compose_v2.py's get_compose_version_from_api) share one
      # mechanism, get_client_plugin_info(name): `docker info
      # --format '{{ json . }}'` (call_cli_json, check_rc=True), then a
      # scan of ClientInfo.Plugins for Name == <name>. #plugin_check
      # below is that mechanism parameterised; #buildx_check keeps its
      # name for the image-build caller.
      # The other failure arms real can reach first, same mechanisms as
      # the version probe:
      # - non-zero rc: run_command(check_rc=True)'s shape (msg = stderr);
      # - unparseable stdout: call_cli_json's own fail_json("Error while
      #   parsing JSON output of <cmd>: <exc>\nJSON output: ...\n\nError
      #   output:\n<stderr>", cmd=..., rc=..., stdout=..., stderr=...) -
      #   kwargs lead, so the same key shape as the run_command failure
      #   (the exception text is Python simplejson's, not Crystal's);
      # - ClientInfo absent/not a dict: "Cannot determine Docker client
      #   information. Are you maybe using podman instead of docker?".
      # The plugin-version comparisons real does next (LooseVersion vs
      # 0.6.0 for secrets of type=env/value, vs 0.13.0 for more than one
      # output) fire in docker_image_build's own #buildx_version caller
      # (issue #2597: secrets/outputs are implemented there now, so the
      # version gates are live).
      def self.buildx_check(run : Runner, cli : String, docker_host : String?, cli_context : String?, params : Hash(String, String) = {} of String => String) : Failure?
        check = plugin_check(run, cli, docker_host, cli_context, "buildx", params)
        return check if check
        nil
      end

      # buildx's result record for docker_image_build: the Failure the
      # plugin gate produces (nil when buildx is present) plus the
      # plugin's Version with leading "v"s stripped (real's
      # `buildx["Version"].lstrip("v")`). `buildx["Version"]` on a plugin
      # dict without the key raises KeyError, and a non-string Version
      # raises AttributeError on .lstrip; both escape the module's
      # DockerException catch as a module_crash, so the record carries
      # that exception's own text (verified vs a stub CLI: the shapes are
      # `'Version'` and `'NoneType' object has no attribute 'lstrip'`).
      record BuildxResult, failure : Failure?, version : String?, crash : String?

      def self.buildx_version(run : Runner, cli : String, docker_host : String?, cli_context : String?, params : Hash(String, String) = {} of String => String) : BuildxResult
        payload = plugin_info(run, cli, docker_host, cli_context, params)
        return BuildxResult.new(payload, nil, nil) if payload.is_a?(Failure)
        _info, client_info = payload

        plugins = client_info.as_h["Plugins"]?
        plugins = nil unless plugins && plugins.raw.is_a?(Array)
        found = plugins.try(&.as_a.find do |plugin|
          next false unless plugin.raw.is_a?(Hash)
          plugin.as_h["Name"]?.try(&.as_s?) == "buildx"
        end)
        return BuildxResult.new(plain_failure("Docker CLI #{cli} does not have the buildx plugin installed"), nil, nil) unless found

        plugin = found.as_h
        return BuildxResult.new(nil, nil, "'Version'") unless plugin.has_key?("Version")
        version = plugin["Version"].as_s?
        return BuildxResult.new(nil, version.lstrip('v'), nil) if version
        BuildxResult.new(nil, nil, lstrip_crash_detail(plugin["Version"]))
      end

      # `buildx["Version"].lstrip("v")`'s AttributeError text, per the JSON
      # value's Python type.
      private def self.lstrip_crash_detail(raw : JSON::Any) : String
        kind = case raw.raw
               when Nil     then "NoneType"
               when Bool    then "bool"
               when Int64   then "int"
               when Float64 then "float"
               when Array   then "list"
               else              "dict"
               end
        "'#{kind}' object has no attribute 'lstrip'"
      end

      # The `docker info` payload behind #plugin_check, or the Failure
      # that call produces (rc / JSON / ClientInfo arms) - split out so
      # the compose fallback can read the plugin's Version from the
      # SAME info call real's get_client_plugin_info makes, instead of
      # re-running info a second time. A non-dict top level is real's
      # ClientInfo check failing (cli_info.get on a non-dict would
      # AttributeError in real; the podman wording is the closest
      # reachable shape - see #plugin_check).
      def self.plugin_info(run : Runner, cli : String, docker_host : String?, cli_context : String?, params : Hash(String, String) = {} of String => String) : {JSON::Any, JSON::Any} | Failure
        args = base_args(cli, docker_host, cli_context, params) + ["info", "--format", "{{ json . }}"]
        cmd = args.map { |arg| shlex_quote(arg) }.join(" ")

        result = run.call(cmd)
        unless result[:exit_code] == 0
          return Failure.new(
            cmd: cmd,
            msg: result[:stderr].rstrip,
            rc: result[:exit_code],
            stdout: result[:stdout],
            stderr: result[:stderr])
        end

        begin
          info = JSON.parse(result[:stdout])
        rescue ex : JSON::ParseException
          return Failure.new(
            cmd: cmd,
            msg: json_parse_message(cmd, result[:stdout], result[:stderr], ex.message.to_s),
            rc: result[:exit_code],
            stdout: result[:stdout],
            stderr: result[:stderr])
        end

        client_info = info.as_h?.try(&.["ClientInfo"]?)
        unless client_info && client_info.raw.is_a?(Hash)
          return plain_failure("Cannot determine Docker client information. Are you maybe using podman instead of docker?")
        end

        {info, client_info}
      end

      # get_client_plugin_info(tool): runs `docker info --format
      # '{{ json . }}'` through the full _cli_base prefix, then scans
      # ClientInfo.Plugins for Name == *tool*. Returns nil when the
      # plugin is present, otherwise the Failure real's caller fails
      # with - the run_command / call_cli_json shapes for a failing or
      # unparseable info call, the podman-suspicion wording when
      # ClientInfo is absent/not a dict, and a plain fail_json
      # "Docker CLI <cli> does not have the <tool> plugin installed"
      # when the scan finds nothing (cli = get_cli(): the docker_cli
      # param, else the resolved PATH entry).
      def self.plugin_check(run : Runner, cli : String, docker_host : String?, cli_context : String?, tool : String, params : Hash(String, String) = {} of String => String) : Failure?
        payload = plugin_info(run, cli, docker_host, cli_context, params)
        return payload if payload.is_a?(Failure)
        _info, client_info = payload

        plugins = client_info.as_h["Plugins"]?
        plugins = nil unless plugins && plugins.raw.is_a?(Array)
        has_plugin = plugins.try(&.as_a.any? do |plugin|
          next false unless plugin.raw.is_a?(Hash)
          name = plugin.as_h["Name"]?
          name.try(&.as_s?) == tool
        end)
        return nil if has_plugin

        plain_failure("Docker CLI #{cli} does not have the #{tool} plugin installed")
      end

      private def self.plain_failure(msg : String) : Failure
        Failure.new(cmd: nil, msg: msg, rc: 0, stdout: "", stderr: "")
      end

      private def self.missing_cli_failure : Failure
        # common_cli.py's get_bin_path failure - a plain fail_json(msg=...),
        # no cmd/rc/stdout/stderr.
        Failure.new(cmd: nil, msg: "Cannot find docker CLI in path. Please provide it explicitly with the docker_cli parameter", rc: 0, stdout: "", stderr: "")
      end

      # Python shlex.quote's split-quoting: bare when the value only
      # contains shlex's safe characters, single-quoted otherwise - the
      # same quoting real's _clean_args applies when it renders the cmd
      # string into the failure result (observed: '{{ json . }}' quoted,
      # paths and --host values bare).
      def self.shlex_quote(value : String) : String
        return "''" if value.empty?
        return value unless value.matches?(/[^\w@%+=:,.\/-]/)

        "'#{value.gsub("'", "'\\''")}'"
      end
    end
  end
end
