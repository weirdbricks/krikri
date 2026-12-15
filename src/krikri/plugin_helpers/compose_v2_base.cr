require "json"
require "../base_plugin"
require "./ansible_arg_validation"
require "./docker_client"
require "./docker_cli_probe"
require "./docker_common_args"

module Krikri
  module PluginHelpers
    # ComposeV2BasePlugin - everything community.docker's compose-v2 modules
    # share: the CLI/daemon probe, the compose-version and
    # project-dir/files gates, `docker compose` argv wiring, the stderr
    # event parser the Ansible modules decide changed/failed/actions from,
    # and the failure message builder. docker_compose_v2 and
    # docker_compose_v2_pull are two Ansible modules over the SAME
    # BaseComposeManager (module_utils/_compose_v2.py), so their argv,
    # events and result keys must not drift apart: the shared machinery
    # lives here once and each plugin adds only its own argspec and
    # command.
    abstract class ComposeV2BasePlugin < BasePlugin
      include PluginHelpers::AnsibleArgValidation
      # Resolved in the plugin's execute: the project dir (given, or the
      # temp dir a definition: was written to) - the argv builders and
      # capture_cmd need it after the definition/proj_src logic ran.
      @project_src = ""
      # The probed Compose version, kept for the places real gates
      # behavior on it (list_containers_raw's --no-trunc on >= 2.23, the
      # pull policy and --ignore-buildable minimums).
      @compose_version = ""
      # Compose >= 2.29 reports its progress as JSON events, which real
      # parses with parse_json_events instead of the text output.
      @use_json_events = false
      # The CLI path the probe resolved (docker_cli:, else the PATH
      # lookup) - real's get_cli(), which update_failed renders into the
      # `cmd` of a failed run.
      @resolved_cli = ""

      # The Ansible module's DOCKER_STATUS_WORKING - the only statuses that
      # ever flip changed to true (plus image-layer pull progress below).
      WORKING_STATUSES = %w[Creating Starting Restarting Stopping Killing Removing Recreate Pulling Building]
      # The Ansible module's DOCKER_STATUS (done + working + pull + error +
      # waiting) - needed to distinguish `Container x <status>` from
      # `Container x <msg>` (the real parser swaps them when the third
      # token isn't a known status).
      KNOWN_STATUSES = WORKING_STATUSES + %w[Started Healthy Exited Restarted Running Created Stopped Killed Removed Recreated Pulled Built Error Waiting]
      # Ansible's own registered key order for a successful run
      # (ComposeManager#run: cmd_up/down/restart/stop fills changed,
      # actions, stdout, stderr; run then adds containers and images;
      # cleanup_result drops an empty stdout/stderr). Live-verified
      # against 2.19.11 + community.docker 5.2.1.
      SUCCESS_KEY_ORDER = %w[changed actions stdout stderr containers images failed]
      # update_failed adds these on top of the update_result keys.
      FAILED_KEY_ORDER       = %w[changed actions stdout stderr failed msg cmd rc]
      PROBE_FAILED_KEY_ORDER = %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines]

      # The Ansible module's DOCKER_PULL_PROGRESS_WORKING - image-layer
      # progress lines that count as changes.
      PULL_PROGRESS_WORKING = %w[Pulling fs layer Waiting Downloading Verifying Checksum Extracting Working]

      # One parsed stderr event - the Ansible module's Event namedtuple.
      record Event, type : String, id : String, status : String?, msg : String? = nil

      # Real's merged mutually_exclusive list is _common_cli.py's
      # docker_host|cli_context followed by _compose_v2.py's own pairs -
      # key-presence based (count_terms intersects parameter names, not
      # values), and all failing groups reported in that order.
      private def validate_mutually_exclusive : PluginResult?
        PluginHelpers::DockerCommonArgs.mutually_exclusive_failure(@params,
          [%w[definition project_src], %w[definition files]])
      end

      # _util.py's DOCKER_REQUIRED_TOGETHER, which real checks after the
      # type/choices passes but BEFORE required_one_of - so a compose task
      # with only one of the cert/key pair reports that pair rather than the
      # definition/project_src gate.
      private def validate_required_together : PluginResult?
        PluginHelpers::DockerCommonArgs.required_together_failure(@params)
      end

      # Incoming YAML type of a param value as it arrives on the wire (a
      # JSON string) - the real error messages embed Python's type(value).
      private def json_type_name(raw : String) : String
        parsed = JSON.parse(raw) rescue return "<class 'str'>"
        case parsed.raw
        when Hash    then "<class 'dict'>"
        when Array   then "<class 'list'>"
        when Int64   then "<class 'int'>"
        when Float64 then "<class 'float'>"
        when Bool    then "<class 'bool'>"
        else              "<class 'str'>"
        end
      end

      private def type_error(param : String, type_name : String, wanted : String, detail : String) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{param}' is of type #{type_name} and we were unable to convert to #{wanted}: #{detail}")
      end

      # Real check_type_dict: dict passes; list (and other non-dict
      # containers/scalars) fail with "<class X> cannot be converted to a
      # dict"; strings try JSON then key=value pairs.
      private def convert_dict(param : String, raw : String) : PluginResult?
        parsed = JSON.parse(raw) rescue nil
        type_name = json_type_name(raw)
        case parsed.try(&.raw)
        when Hash
          nil
        when Array
          type_error(param, type_name, "dict", "#{type_name} cannot be converted to a dict")
        when String
          convert_dict_string(param, type_name, raw)
        when Nil
          # Not valid JSON at all - a plain (unquoted-on-the-wire) string.
          convert_dict_string(param, type_name, raw)
        else
          type_error(param, type_name, "dict", "#{type_name} cannot be converted to a dict")
        end
      end

      private def convert_dict_string(param : String, type_name : String, value : String) : PluginResult?
        stripped = value.strip
        if stripped.starts_with?("{")
          begin
            return nil if JSON.parse(stripped).as_h?
          rescue
          end
          return type_error(param, type_name, "dict", "unable to evaluate string as dictionary")
        end
        return nil if value.includes?("=")
        type_error(param, type_name, "dict", "dictionary requested, could not parse JSON or key=value")
      end

      private def resolve_project : PluginResult?
        definition = parse_definition_param
        project_name = @params["project_name"]?
        if definition
          # A definition: without a project_name: is the module's own
          # required_by (definition -> project_name); the trigger is the
          # parsed definition here, not a spec presence test, so only the
          # wording comes from the shared emitter.
          unless project_name
            return PluginResult.new(changed: false, failed: true,
              msg: Krikri.required_by_message("definition", ["project_name"]))
          end
          @project_src = write_definition(definition)
        else
          # required_one_of counts a parameter NAME present in the call, so
          # `project_src:` (an explicit null) or a null `definition:` on its
          # own satisfies it - real's count_terms intersects the parameter
          # names and never looks at their values.
          unless @params.has_key?("definition") || @params.has_key?("project_src")
            return required_one_of_error(["definition", "project_src"])
          end
          # BaseComposeManager.__init__ then falls through to
          # os.path.abspath(parameters["project_src"]) with that None and
          # crashes.
          unless project_src = (param_given?("project_src") ? @params["project_src"]? : nil)
            return PluginResult.module_crash("expected str, bytes or os.PathLike object, not NoneType")
          end
          @project_src = absolute_project_src(project_src)
        end
        nil
      end

      # BaseComposeManager.__init__'s os.path.abspath(parameters
      # ["project_src"]): a relative project_src - and the empty string an
      # empty variable leaves behind - resolves against the MODULE's working
      # directory (the playbook dir of a local run), which is why real's
      # "is not a directory"/"does not contain" wording and its
      # --project-directory argv carry an absolute path where krikri used to
      # repeat the relative one.
      private def absolute_project_src(path : String) : String
        expanded = expand_tilde(path)
        return normalize_posix_path(expanded) if expanded.starts_with?('/')
        cwd = remote_exec("pwd")[:stdout].strip
        normalize_posix_path(cwd.empty? ? expanded : File.join(cwd, expanded))
      end

      # Python's posixpath.normpath, which abspath() applies to whatever it
      # returns: duplicate slashes collapse, "." segments drop and an "x/.."
      # pair folds away (a leading ".." of a relative path is kept).
      private def normalize_posix_path(path : String) : String
        absolute = path.starts_with?('/')
        parts = [] of String
        path.split('/').each do |part|
          next if part.empty? || part == "."
          if part != ".."
            parts << part
          elsif !parts.empty? && parts.last != ".."
            parts.pop
          elsif !absolute
            parts << part
          end
        end
        joined = parts.join('/')
        return absolute ? "/" : "." if joined.empty?
        absolute ? "/#{joined}" : joined
      end

      # os.path.join(project_src, path) as BaseComposeManager uses it for a
      # `files:` entry: an ABSOLUTE entry wins outright, which plain string
      # concatenation under the project dir broke (a playbook pointing at a
      # compose file outside project_src failed with "Cannot find Compose
      # file ...").
      private def join_project_path(path : String) : String
        return path if path.starts_with?('/')
        "#{@project_src.rstrip('/')}/#{path}"
      end

      # definition: arrives on the wire as the stringified JSON of the
      # YAML dict (BasePlugin flattens every param to a String) - parse it
      # back out. A JSON null means the param was YAML null, i.e. the real
      # module's None (treated as not provided).
      private def parse_definition_param : JSON::Any?
        raw = @params["definition"]?
        return nil if raw.nil?
        parsed = JSON.parse(raw) rescue return nil
        parsed.as_h? ? parsed : nil
      end

      # The run_command(check_rc=True) failure shape real's CLI probe fails
      # with - see DockerCliProbe and docker_image_build.cr's
      # probe_failure_result for the shape rationale.
      private def probe_failure_result(failure : PluginHelpers::DockerCliProbe::Failure) : PluginResult
        cmd = failure.cmd
        unless cmd
          return PluginResult.new(changed: false, failed: true, msg: failure.msg)
        end

        result = PluginResult.new(changed: false, failed: true, msg: failure.msg,
          cmd: JSON::Any.new(cmd),
          rc: JSON::Any.new(failure.rc.to_i64),
          stdout: JSON::Any.new(failure.stdout),
          stderr: JSON::Any.new(failure.stderr),
          stdout_lines: PluginHelpers::AnsibleSplitlines.split(failure.stdout),
          stderr_lines: PluginHelpers::AnsibleSplitlines.split(failure.stderr))
        result.key_order = PROBE_FAILED_KEY_ORDER
        result
      end

      # Ansible module's minimum Compose version gate (same failure message).
      # get_compose_version: `docker compose version --format json`
      # first - any failure there (rc != 0, unparseable output, a missing
      # "version" key, or version == "dev") falls through to
      # get_compose_version_from_api, the docker info plugin scan, which
      # fails the task when the info call carries no compose plugin (or
      # reports it as "dev") - never a bare pass-through to the real
      # command, whose own failure would read differently.
      private def validate_compose_version : PluginResult?
        cli = resolved_cli_name
        version = compose_version_from_cli
        version = nil if version == "dev"
        if version.nil?
          api_result = compose_version_from_api(cli)
          if api_result.is_a?(PluginHelpers::DockerCliProbe::Failure)
            return probe_failure_result(api_result)
          end
          version = api_result
        end
        @compose_version = version.to_s.lstrip('v')
        # BaseComposeManager.__init__'s last step: on Compose >= 2.29 the
        # module asks for JSON events (docker/compose#11478) and parses
        # those instead of the text progress output.
        @use_json_events = !@compose_version.empty? && @compose_version != "dev" && !compose_version_lt(@compose_version, "2.29.0")
        return nil unless !@compose_version.empty? && @compose_version != "dev" && compose_version_lt(@compose_version, "2.18.0")
        PluginResult.new(changed: false, failed: true,
          msg: "Docker CLI #{cli} has the compose plugin with version #{@compose_version}; need version 2.18.0 or later")
      end

      # get_compose_version_from_cli: call_cli("compose", "version",
      # "--format", "json") - rc, a missing/non-string "version", or
      # unparseable stdout all count as "no version from the CLI"
      # (None), handing off to the info fallback. Returns the raw
      # version string (still "v"-prefixed/"dev") or nil.
      private def compose_version_from_cli : String?
        result = remote_exec("#{cli_prefix} compose version --format json")
        return nil if result[:exit_code] != 0
        parsed = JSON.parse(result[:stdout]) rescue nil
        return nil unless parsed && parsed.as_h?
        parsed["version"]?.try(&.as_s?)
      end

      # get_compose_version_from_api: get_client_plugin_info("compose")
      # through the same info machinery as the buildx gate
      # (DockerCliProbe.plugin_info owns the rc/JSON/ClientInfo
      # failure shapes). A present plugin yields its Version; "dev"
      # and a missing Version key fail with real's own wording - the
      # missing key crashes real with a KeyError before any version
      # comparison, which this renders as the same plain fail shape.
      private def compose_version_from_api(cli : String) : String | PluginHelpers::DockerCliProbe::Failure
        payload = PluginHelpers::DockerCliProbe.plugin_info(
          ->(cmd : String) { remote_exec(cmd) }, cli,
          PluginHelpers::DockerClient.resolved_docker_host(@params), @params["cli_context"]?, @params)
        return payload if payload.is_a?(PluginHelpers::DockerCliProbe::Failure)
        _info, client_info = payload
        plugins = client_info.as_h["Plugins"]?
        entry = nil
        if plugins && plugins.raw.is_a?(Array)
          entry = plugins.as_a.find do |plugin|
            plugin.raw.is_a?(Hash) && plugin.as_h["Name"]?.try(&.as_s?) == "compose"
          end
        end
        unless entry
          return PluginHelpers::DockerCliProbe::Failure.new(
            cmd: nil,
            msg: "Docker CLI #{cli} does not have the compose plugin installed",
            rc: 0, stdout: "", stderr: "")
        end
        version = entry.as_h["Version"]?.try(&.as_s?)
        # A missing/non-string Version crashes real with a KeyError
        # (`compose["Version"]`) before any version comparison; the
        # missing-plugin wording is the closest reachable shape (the
        # corpus shape is a plugin list without compose at all).
        unless version
          return PluginHelpers::DockerCliProbe::Failure.new(
            cmd: nil,
            msg: "Docker CLI #{cli} does not have the compose plugin installed",
            rc: 0, stdout: "", stderr: "")
        end
        if version == "dev"
          # Real's dev wording, verbatim - a plain fail_json.
          return PluginHelpers::DockerCliProbe::Failure.new(
            cmd: nil,
            msg: "Docker CLI #{cli} has a compose plugin installed, but it reports version \"dev\". Please use a version of the plugin that returns a proper version.",
            rc: 0, stdout: "", stderr: "")
        end
        version
      end

      private def validate_project_files : PluginResult?
        return PluginResult.new(changed: false, failed: true, msg: "\"#{@project_src}\" is not a directory") if remote_dir_exists?(@project_src) == false

        files = split_list(@params["files"]?)
        files.each do |file|
          if remote_file_exists?(join_project_path(file)) == false
            return PluginResult.new(changed: false, failed: true,
              msg: "Cannot find Compose file \"#{file}\" relative to project directory \"#{@project_src}\"")
          end
        end
        if files.empty? && false?(@params["check_files_existing"]?) == false
          default_files = %w[compose.yaml compose.yml docker-compose.yaml docker-compose.yml]
          if default_files.all? { |fname| remote_file_exists?(join_project_path(fname)) == false }
            return PluginResult.new(changed: false, failed: true,
              msg: "\"#{@project_src}\" does not contain compose.yaml, compose.yml, docker-compose.yaml, or docker-compose.yml")
          end
        end
        nil
      end

      # Runs `<docker> compose <base args> <cmd args>` on the target and
      # turns the parsed stderr events into changed/failed - the match of
      # the Ansible module's run-and-then-update_result/emit_warnings/
      # update_failed flow.
      private def run_command(cmd_args : Array(String), ignore_pulls : Bool, ignore_builds : Bool, check_mode : Bool) : PluginResult
        result = remote_exec(capture_cmd(cmd_args))
        parsed = if @use_json_events
                   parse_json_events(result[:stderr])
                 else
                   parse_events(result[:stderr], dry_run: check_mode, nonzero_rc: result[:exit_code] != 0)
                 end
        events = parsed.events

        # Ansible's update_result sets changed/actions/stdout/stderr on the
        # result dict (that insertion order is what real registers), and
        # update_failed then adds failed/msg/cmd/rc on top of it.
        final = PluginResult.new(changed: has_changes?(events, ignore_pulls, ignore_builds), failed: false, failed_flag: false)
        final.key_order = SUCCESS_KEY_ORDER
        final.extra["actions"] = extract_actions(events)
        final.extra["stdout"] = JSON::Any.new(result[:stdout])
        final.extra["stderr"] = JSON::Any.new(result[:stderr])

        if result[:exit_code] != 0
          msg = failure_msg(events, result[:exit_code])
          failed = PluginResult.new(changed: final.changed?, failed: true, msg: msg)
          failed.key_order = FAILED_KEY_ORDER
          failed.extra["actions"] = final.extra["actions"]
          failed.extra["cmd"] = JSON::Any.new(failure_cmd(cmd_args))
          failed.extra["stdout"] = JSON::Any.new(result[:stdout])
          failed.extra["stderr"] = JSON::Any.new(result[:stderr])
          failed.extra["rc"] = JSON::Any.new(result[:exit_code])
          add_output_lines(failed)
          attach_warnings(failed, parsed)
          return failed
        end

        # Ansible's cleanup_result: a successful run drops an empty
        # stdout/stderr (and the derived *_lines with them, since Ansible
        # only derives lines for a stream it is returning).
        final.extra.delete("stdout") if final.extra["stdout"]?.try(&.as_s) == ""
        final.extra.delete("stderr") if final.extra["stderr"]?.try(&.as_s) == ""
        add_output_lines(final)
        attach_warnings(final, parsed)
        final
      end

      # Ansible's controller-side backfill (2.21's _task.py as_result_dict):
      # any result carrying stdout/stderr also carries the split lines.
      private def add_output_lines(result : PluginResult) : Nil
        if stdout = result.extra["stdout"]?.try(&.as_s?)
          result.extra["stdout_lines"] = json_lines(stdout)
        end
        if stderr = result.extra["stderr"]?.try(&.as_s?)
          result.extra["stderr_lines"] = json_lines(stderr)
        end
      end

      private def json_lines(text : String) : JSON::Any
        JSON::Any.new(PluginHelpers::AnsibleSplitlines.split(text).map { |line| JSON::Any.new(line) })
      end

      # Ansible's emit_warnings: every event carrying a message (status
      # None) or a Warning status becomes a module warning, printed as
      # "[WARNING]: Docker compose: <type> <id>: <msg>" - the per-image
      # "Interrupted"/"context canceled" lines a failed pull emits, for
      # instance. The parser's own warnings (a warning event) are already
      # in the list, in parse order, which is the order real emits both.
      private def attach_warnings(result : PluginResult, parsed : ParsedEvents) : Nil
        texts = parsed.warnings.dup
        parsed.events.each do |event|
          next unless event.status.nil? ? !event.msg.nil? : event.status == "Warning"
          texts << "Docker compose: #{resource_type_name(event)} #{event.id}: #{event.msg}"
        end
        return if texts.empty?
        result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
      end

      # Ansible's ResourceType values are lowercase ("container", "network",
      # "image-layer", ...) whatever the text event line capitalized.
      private def resource_type_name(event : Event) : String
        event.type.downcase.gsub("imagelayer", "image-layer")
      end

      # Ansible's update_failed msg: one "Error when processing <type> <id>: "
      # line per error event, "General error: " for an unknown event with no
      # id, or the bare non-zero return code when no error event parsed.
      private def failure_msg(events : Array(Event), rc : Int32) : String
        errors = events.select { |e| e.status == "Error" }.map do |event|
          prefix = if event.type == "Unknown"
                     event.id.empty? ? "General error: " : "Error when processing #{event.id}: "
                   else
                     "Error when processing #{event.type.downcase} #{event.id}: "
                   end
          prefix + (event.msg || event.status.to_s)
        end
        errors.empty? ? "Return code #{rc} is non-zero" : errors.join("\n")
      end

      # Ansible's extract_actions: every event whose status is a WORKING one
      # (plus deduplicated image-layer pull progress) as
      # {what, id, status}.
      private def extract_actions(events : Array(Event)) : JSON::Any
        actions = [] of JSON::Any
        pull_actions = Set({String, String}).new
        events.each do |event|
          if event.type == "ImageLayer" && PULL_PROGRESS_WORKING.includes?(event.status.to_s)
            key = {event.id, event.status.to_s}
            unless pull_actions.includes?(key)
              pull_actions.add(key)
              actions << action_json(event)
            end
          end
          if event.type != "ImageLayer" && WORKING_STATUSES.includes?(event.status.to_s)
            actions << action_json(event)
          end
        end
        JSON::Any.new(actions)
      end

      # Ansible's ResourceType is lowercase ("container", "network",
      # "image-layer", ...) whatever the text event line capitalized.
      private def action_json(event : Event) : JSON::Any
        JSON::Any.new({"what" => JSON::Any.new(event.type.downcase.gsub("imagelayer", "image-layer")), "id" => JSON::Any.new(event.id),
                       "status" => JSON::Any.new(event.status.to_s)})
      end

      private def project_label : String
        @params["project_name"]? || @params["project_src"]? || ""
      end

      private def base_cli : String
        "docker"
      end

      # Real's messages quote get_cli() - the resolved binary, i.e. the
      # docker_cli: param when the task set one - which the Compose version
      # gate used to print as a bare "docker".
      private def resolved_cli_name : String
        @resolved_cli.empty? ? base_cli : @resolved_cli
      end

      # Real's DockerCLIClient._cli_base - the CLI binary plus `--host
      # <docker_host>` (unless a cli_context: is in play) - prepended to
      # EVERY CLI call (call_cli = self._cli_base + args), compose
      # invocations included. Shlex-joined for the shell command string;
      # #base_cli above stays the bare binary for the module's own
      # messages, which quote get_cli() alone.
      private def cli_prefix : String
        PluginHelpers::DockerCliProbe.base_command(@params["docker_cli"]?, PluginHelpers::DockerClient.resolved_docker_host(@params), @params["cli_context"]?, @params)
      end

      # Ansible module's get_base_args: --ansi never always, then the
      # progress mode (JSON events on Compose >= 2.29, plain text on
      # >= 2.19), then the project/file/env/profile wiring, as the raw
      # argv real keeps in a list.
      private def compose_base_argv : Array(String)
        args = ["compose", "--ansi", "never"]
        if @use_json_events
          args.concat(["--progress", "json"])
        elsif compose_version_at_least?("2.19.0")
          args.concat(["--progress", "plain"])
        end
        args.concat(["--project-directory", project_src!])
        # `if self.project_name:` in real's get_base_args - an empty
        # project_name: is falsy there, so the flag is omitted rather than
        # passed an empty value (real's argv had no --project-name at all).
        if (project_name = @params["project_name"]?) && !project_name.empty?
          args.concat(["--project-name", project_name])
        end
        split_list(@params["files"]?).each { |file| args.concat(["--file", file]) }
        split_list(@params["env_files"]?).each { |env_file| args.concat(["--env-file", env_file]) }
        split_list(@params["profiles"]?).each { |profile| args.concat(["--profile", profile]) }
        args
      end

      # The same argv rendered for a shell command string - every argument
      # single-quoted, since paths and service names can contain spaces.
      private def compose_base_args : Array(String)
        compose_base_argv.map { |arg| q(arg) }
      end

      # Real's update_failed `cmd`: shlex-quoted join of get_cli() and the
      # COMPOSE argv alone - get_cli() is the resolved binary (not the
      # `--host`-carrying _cli_base the actual exec uses), and the `cd` a
      # local run needs is krikri's own, never part of the recorded argv.
      private def failure_cmd(cmd_args : Array(String)) : String
        cli = @resolved_cli.empty? ? base_cli : @resolved_cli
        ([cli] + compose_base_argv + cmd_args).map { |arg| PluginHelpers::DockerCliProbe.shlex_quote(arg) }.join(" ")
      end

      # Runs with cwd=project_src (the Ansible module passes cwd= to every
      # call, so relative --file/--env-file paths resolve the same way).
      private def capture_cmd(cmd_args : Array(String)) : String
        "cd #{q(project_src!)} && #{cli_prefix} #{compose_base_args.join(" ")} #{cmd_args.map { |arg| q(arg) }.join(" ")}"
      end

      private def project_src! : String
        @project_src
      end

      private def q(s : String) : String
        shell_single_quote(s)
      end

      # Ansible module's version gate (Docker CLI ... has the compose plugin
      # with version X; need version 2.18.0 or later). Skipped (nil error)
      # when the probe itself fails - the real command will surface its own
      # error in that case.
      private def compose_version_at_least?(other : String) : Bool
        return false if @compose_version.empty?
        !compose_version_lt(@compose_version, other)
      end

      private def compose_version_lt(a : String, b : String) : Bool
        a_parts = parse_version(a)
        b_parts = parse_version(b)
        return false if a_parts.nil? || b_parts.nil?
        {a_parts.size, b_parts.size}.max.times do |i|
          x = a_parts[i]? || 0
          y = b_parts[i]? || 0
          return true if x < y
          return false if x > y
        end
        false
      end

      # Real compares versions with LooseVersion, whose components are
      # split on dots and only their leading digits compared as numbers -
      # a packaging suffix ("2.26.1-4", the distro build this was checked
      # against) therefore still sorts as 2.26.1 rather than making the
      # whole comparison unparsable.
      private def parse_version(s : String) : Array(Int32)?
        parts = s.split(".").map { |part| part[/\A\d+/]?.try(&.to_i) }
        return nil if parts.any?(Nil)
        parts.compact
      end

      # Writes definition: to a temp compose.yaml the way the Ansible module
      # does (mkdtemp + compose.yaml). JSON flow syntax IS valid YAML, so
      # Compose parses this identically to the Ansible module's safe_dump.
      private def write_definition(definition : JSON::Any) : String
        dir = remote_exec("mktemp -d -t ansible.XXXXXX")[:stdout].strip
        File.write(File.join(dir, "compose.yaml"), definition.to_json)
        dir
      end

      private def split_list(value : String?) : Array(String)
        value.try(&.split(',').map(&.strip).reject(&.empty?)) || [] of String
      end

      # The parser's result: the events real's update_result/update_failed
      # decide from, plus the warnings it emits while parsing (a Warning
      # event is a warning, not an event, in real).
      record ParsedEvents, events : Array(Event), warnings : Array(String)

      # Text-mode event parser - a port of the Ansible module's
      # parse_events/_extract_event text path (its --progress json branch
      # is deliberately not ported, see the module comment), including its
      # quirks: a continuation line (`<id>  - <text>`) appends to the last
      # event with that id, every unparsable line while an error event is
      # live REPLACES that event's msg with the concatenation of the
      # pre-merge event and the line (so an earlier continuation can be
      # lost), and the single/last line of a non-zero-rc run becomes an
      # error event of its own.
      #
      # Real's two parser warnings are part of the transcript and are
      # emitted here too: a check-mode line without the DRY-RUN marker,
      # and a line no pattern matched. Both warn with the line's PYTHON
      # repr (see python_repr), which is how a colour-coded line surfaces:
      # real never strips ANSI escapes before matching, so a `docker` shim
      # that colours its own output (podman's does, even under
      # `--ansi never`) makes such a line unparsable for real - it warns
      # and contributes no event. krikri used to strip the escapes, parse
      # the line into an event real never saw, and print no warning.
      private def parse_events(stderr : String, dry_run : Bool, nonzero_rc : Bool) : ParsedEvents
        events = [] of Event
        warnings = [] of String
        lines = stderr.lines
        error_event : Event? = nil
        lines.each_with_index do |raw, index|
          line = raw.strip
          next if line.empty?
          line, missing_dry_run_marker = strip_dry_run_marker(line, dry_run)

          event, parsed = extract_event(line, warnings)
          if event
            events << event
            error_event = event.status == "Error" ? event : nil
            warn_missing_dry_run_marker(line, missing_dry_run_marker, warnings)
            next
          end
          next if parsed
          next if line.matches?(/^\s*==>\s+/)

          merge_continuation(events, line)

          if previous = error_event
            # Real rewrites the LAST event from the pre-merge error event,
            # not from the (possibly just-merged) list entry.
            events[-1] = concat_event_msg(previous, line)
            next
          end

          if line.starts_with?("Error ")
            error_event = Event.new("Unknown", "", "Error", line)
            events << error_event
            next
          end

          if lines.size == 1 || (nonzero_rc && index == lines.size - 1)
            error_event = Event.new("Unknown", "", "Error", line)
            events << error_event
            next
          end

          warn_missing_dry_run_marker(line, missing_dry_run_marker, warnings)
          warn_unparsable_line(line, warnings)
        end
        ParsedEvents.new(events: events, warnings: warnings)
      end

      # The marker real checks for at the start of a check-mode line
      # (`_DRY_RUN_MARKER`: no trailing space - the rest is lstripped).
      private DRY_RUN_MARKER = "DRY-RUN MODE -"

      # Real's warnings share this suffix verbatim (the collection asks
      # for a bug report when its parser meets an unknown line).
      private COMPOSE_PARSER_ADVICE = ". Please check with the latest community.docker version, and if the problem still happens there, please report this at https://github.com/ansible-collections/community.docker/issues/new?assignees=&labels=&projects=&template=bug_report.md"

      # python str.__repr__, byte for byte: real interpolates the raw line
      # with `{line!r}`, so the quote choice (single unless the text
      # carries a single quote and no double quote) and the escapes are
      # part of the transcript - an ANSI escape arrives as `\x1b`.
      private def python_repr(text : String) : String
        quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
        String.build do |io|
          io << quote
          text.each_char { |char| write_python_repr_char(io, char, quote) }
          io << quote
        end
      end

      private def write_python_repr_char(io : String::Builder, char : Char, quote : Char) : Nil
        case char
        when quote then io << '\\' << char
        when '\\'  then io << "\\\\"
        when '\n'  then io << "\\n"
        when '\r'  then io << "\\r"
        when '\t'  then io << "\\t"
        else
          code = char.ord
          if code < 0x20 || code == 0x7f
            io << "\\x" << code.to_s(16).rjust(2, '0')
          else
            io << char
          end
        end
      end

      # python bytes.__repr__: the JSON parser interpolates its stderr
      # LINES (bytes, not str) the same way, so the literal carries a `b`
      # prefix and everything outside printable ASCII becomes \xHH.
      private def python_bytes_repr(text : String) : String
        quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
        String.build do |io|
          io << 'b' << quote
          text.each_byte do |byte|
            char = byte.unsafe_chr
            case char
            when quote then io << '\\' << char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            else
              if byte < 0x20 || byte >= 0x7f
                io << "\\x" << byte.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
          io << quote
        end
      end

      # The DRY-RUN marker only exists in a check-mode run. Real drops it
      # from the line and reports the line afterwards (_warn_missing_dry_
      # run_prefix) when it is absent.
      private def strip_dry_run_marker(line : String, dry_run : Bool) : {String, Bool}
        return {line, false} unless dry_run
        return {line[DRY_RUN_MARKER.size..].lstrip, false} if line.starts_with?(DRY_RUN_MARKER)
        {line, true}
      end

      private def warn_unparsable_line(line : String, warnings : Array(String)) : Nil
        warnings << "Cannot parse event from line: #{python_repr(line)}#{COMPOSE_PARSER_ADVICE}"
      end

      private def warn_missing_dry_run_marker(line : String, active : Bool, warnings : Array(String)) : Nil
        return unless active
        warnings << "Event line is missing dry-run mode marker: #{python_repr(line)}#{COMPOSE_PARSER_ADVICE}"
      end

      # Continuing an existing event - compose prints the detail line for a
      # pull error under the service/image it belongs to.
      private def merge_continuation(events : Array(Event), line : String) : Nil
        m = line.match(/^(\S+)\s+-\s*(\S(?:.*\S)?)$/)
        return unless m
        index = events.rindex { |candidate| candidate.id == m[1] }
        return unless index
        events[index] = concat_event_msg(events[index], m[2])
      end

      # One line -> one event. The flag is real's `parsed`: a pattern
      # matched (the Warning event warns straight away and yields no
      # event, but is consumed), so the caller must not report the line
      # as unparsable.
      private def extract_event(line : String, warnings : Array(String)) : {Event?, Bool}
        if m = line.match(/^(Network|Image|Volume|Container)\s+(\S+)\s+(\S(?:.*\S)?)$/)
          status = m[3]
          # The real parser swaps status/msg when the third token isn't a
          # known status; such an event has status None, which is what
          # makes emit_warnings print its msg.
          return {KNOWN_STATUSES.includes?(status) ? Event.new(m[1], m[2], status) : Event.new(m[1], m[2], nil, status), true}
        end
        if m = line.match(/^(\S+)\s+(Pulling|Pulled)\s*$/)
          return {Event.new("Service", m[1], m[2]), true}
        end
        if m = line.match(/^(\S+)\s+Error\s*(\S.*\S)?$/)
          return {Event.new("Unknown", m[1], "Error", m[2]?), true}
        end
        if m = line.match(/^(\S+)\s+Warning\s*(\S.*\S)?$/)
          warnings << (m[2]? ? "#{m[1]}: #{m[2]}" : "Unspecified warning for #{m[1]}")
          return {nil, true}
        end
        if m = line.match(/^(\S+)\s+(Pulling fs layer|Waiting|Downloading|Verifying Checksum|Extracting|Already exists|Download complete|Pull complete)(\s.*)?$/)
          return {Event.new("ImageLayer", m[1], m[2]), true}
        end
        if m = line.match(/^(\S+)\s+Skipped(?:\s+-\s*(\S(?:.*\S)?)|\s*)$/)
          return {Event.new("Unknown", m[1], "Skipped", m[2]?), true}
        end
        if m = line.match(/^build service\s+(\S+)$/)
          return {Event.new("Service", m[1], "Building"), true}
        end
        {nil, false}
      end

      # The Ansible module's DOCKER_STATUS_PULL / pull-progress sets and the
      # JSON-only status maps: the JSON parser swaps status/text exactly
      # like the text one, against these.
      PULL_STATUSES              = %w[Pulled Pulling]
      PULL_PROGRESS_DONE         = %w[Already exists Download complete Pull complete]
      PULL_PROGRESS_WORKING_OLD  = %w[Pulling fs layer Waiting Downloading Verifying Checksum Extracting]
      KNOWN_STATUSES_AND_WARNING = KNOWN_STATUSES + %w[Warning]
      JSON_LEVEL_TO_STATUS       = {"warning" => "Warning", "error" => "Error"}

      # Compose >= 2.29 emits its progress as one JSON object per stderr
      # line (--progress json): a port of the Ansible module's
      # parse_json_events, which is what real runs there. A "Warning: "
      # prefixed line becomes a warning event (docker/compose#11996), and
      # every other non-JSON line is a parser warning - the ANSI-coloured
      # lines a `docker` shim writes land here exactly as they do in the
      # text parser.
      private def parse_json_events(stderr : String) : ParsedEvents
        lines = stderr.lines
        lines.pop if !lines.empty? && lines.last.empty?
        events = [] of Event
        warnings = [] of String
        lines.each do |raw|
          event = json_line_event(raw.strip, warnings)
          events << event if event
        end
        ParsedEvents.new(events: events, warnings: warnings)
      end

      # One stderr line -> one event (nil for the build chatter real
      # deliberately skips, and for anything it would only warn about).
      private def json_line_event(line : String, warnings : Array(String)) : Event?
        unless line.starts_with?("{") && line.ends_with?("}")
          return Event.new("Unknown", "", "Warning", line.lchop("Warning: ")) if line.starts_with?("Warning: ")
          # Real's own warning, over its BYTES line (see python_bytes_repr).
          warnings << "Cannot parse event from non-JSON line: #{python_bytes_repr(line)}#{COMPOSE_PARSER_ADVICE}"
          return nil
        end
        hash = (JSON.parse(line) rescue nil).try(&.as_h?)
        # Real warns here too, embedding json.JSONDecodeError's message
        # ("Expecting value: line 1 column 1 (char 0)"); that decoder text
        # is not reproduced, so such a line stays silent rather than
        # warning with wording real never prints.
        return nil if hash.nil?
        return json_tail_event(hash) if json_truthy?(hash["tail"]?)
        return json_error_event(hash) if json_truthy?(hash["error"]?)
        json_resource_event(hash)
      end

      private def json_tail_event(hash : Hash(String, JSON::Any)) : Event
        msg = hash["text"]?.try(&.as_s?)
        unless msg && msg.downcase.starts_with?("warning:")
          return Event.new("Unknown", "", "Error", msg)
        end
        # Writer.TailMsgf() is used for errors except in one place, where
        # compose prepends 'WARNING: ' (pkg/compose/pull.go).
        Event.new("Unknown", "", "Warning", msg.lchop("warning:").lstrip)
      end

      private def json_error_event(hash : Hash(String, JSON::Any)) : Event
        Event.new("Unknown", hash["id"]?.try(&.as_s?) || "", "Error", hash["message"]?.try(&.as_s?))
      end

      # One JSON resource event -> one event, or nil for build chatter.
      private def json_resource_event(hash : Hash(String, JSON::Any)) : Event?
        id, text = build_service_name(hash["id"]?.try(&.as_s?), hash["text"]?.try(&.as_s?))
        status = hash["status"]?.try(&.as_s?)
        return nil if build_progress_line?(id, text)

        if (parent = image_parent_ref(hash, status))
          # Compose 5.0.0+: {"id":"<layer>","parent_id":"Image <ref>",...}
          return Event.new("ImageLayer", parent, status, text)
        end

        if (resource_id = id) && resource_id.includes?(" ")
          # An id carries its own "<Type> <name>" prefix.
          type_str, rest = resource_id.split(" ", 2)
          status, text = swap_status_text(status, text)
          return Event.new(json_resource_type(type_str), rest, status, text)
        end

        type, status, text = classify_json_event(hash, status, text)
        status, text = swap_status_text(status, text)
        Event.new(type, id || "", status, text)
      end

      # {"id":" ","text":"build service app"} - compose names the service
      # in the text, not in the id.
      private def build_service_name(id : String?, text : String?) : {String?, String?}
        return {id, text} unless id == " " && (build = text) && build.starts_with?("build service ")
        {"S" + build["build s".size..], "Building"}
      end

      private def build_progress_line?(id : String?, text : String?) : Bool
        resource_id = id
        line_text = text
        return false unless resource_id && line_text
        (resource_id.ends_with?("==>") && line_text.starts_with?("==> writing image ")) ||
          (resource_id.ends_with?("==> ==>") && line_text.starts_with?("naming to "))
      end

      private def image_parent_ref(hash : Hash(String, JSON::Any), status : String?) : String?
        return nil unless status == "Working" || status == "Done"
        parent = hash["parent_id"]?.try(&.as_s?)
        return nil unless parent && parent.starts_with?("Image ")
        parent["Image ".size..]
      end

      # The resource-type/text reclassification real's parser does for
      # events whose id carries no "<Type> <name>" prefix.
      private def classify_json_event(hash : Hash(String, JSON::Any), status : String?, text : String?) : {String, String?, String?}
        return {"Image", text, status} if PULL_STATUSES.includes?(text.to_s)
        if PULL_PROGRESS_DONE.includes?(text.to_s) || PULL_PROGRESS_WORKING_OLD.includes?(text.to_s)
          return {"ImageLayer", text, status}
        end
        if status.nil? && (skipped = text) && skipped.starts_with?("Skipped - ")
          skipped_status, skipped_text = skipped.split(" - ", 2)
          return {"Unknown", skipped_status, skipped_text}
        end
        if (level = hash["level"]?.try(&.as_s?)) && (mapped = JSON_LEVEL_TO_STATUS[level]?) && hash["msg"]?
          return {"Unknown", mapped, hash["msg"]?.try(&.as_s?)}
        end
        {"Unknown", status, text}
      end

      private def json_resource_type(name : String) : String
        case name
        when "Network"   then "Network"
        when "Image"     then "Image"
        when "Volume"    then "Volume"
        when "Container" then "Container"
        else                  "Unknown"
        end
      end

      # A status field carrying compose's text and vice versa - real swaps
      # them (a message-carrying event ends up with status None).
      private def swap_status_text(status : String?, text : String?) : {String?, String?}
        return {status, text} if KNOWN_STATUSES_AND_WARNING.includes?(status.to_s)
        return {status, text} unless KNOWN_STATUSES_AND_WARNING.includes?(text.to_s)
        {text, status}
      end

      private def json_truthy?(value : JSON::Any?) : Bool
        case raw = value.try(&.raw)
        when Nil                 then false
        when Bool                then raw
        when Int64, Int32        then raw != 0
        when Float64             then raw != 0.0
        when String, Array, Hash then !raw.empty?
        else                          true
        end
      end

      private def concat_event_msg(event : Event, append : String) : Event
        Event.new(event.type, event.id, event.status, [event.msg, append].compact.join("\n"))
      end

      # Ansible module's has_changes.
      private def has_changes?(events : Array(Event), ignore_pulls : Bool, ignore_builds : Bool) : Bool
        events.any? do |e|
          status = e.status
          next false unless status
          if WORKING_STATUSES.includes?(status)
            # Real filters by status alone, never by resource type. A
            # `--progress json` pull labels its events "Image <ref>", so a
            # type-scoped ignore missed them and a failed pull (which
            # starts no image layer) reported changed.
            next false if ignore_pulls && status == "Pulling"
            next false if ignore_builds && status == "Building"
            true
          else
            e.type == "ImageLayer" && PULL_PROGRESS_WORKING.includes?(status)
          end
        end
      end
    end
  end
end
