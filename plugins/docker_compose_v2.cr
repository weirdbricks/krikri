#!/usr/bin/env crystal
# community.docker.docker_compose_v2 - manages Docker Compose projects via
# the `docker compose` v2 CLI plugin. Behavior matched to community.docker's
# docker_compose_v2 module (KNOWN_MISSING's "unimplemented collection
# modules" entry: mrlesmithjr.blocky uses it; previously rc=4 "unavailable
# modules" where Ansible rc=0'd).
#
# Mirrors the Ansible module's structure (community.docker's
# the Ansible module BaseComposeManager + the module's own
# get_up_cmd/get_down_cmd/get_restart_cmd/cmd_stop):
#   - state=present   -> `docker compose ... up --detach --no-color
#     --quiet-pull` (ALWAYS detached - there is no attach mode), flags
#     mapped 1:1 from pull/build/recreate/remove_orphans/
#     renew_anon_volumes/dependencies/timeout/scale/wait/wait_timeout/
#     assume_yes/services
#   - state=absent    -> `down [--remove-orphans] [--rmi all|local]
#     [--volumes]`
#   - state=restarted -> `restart`
#   - state=stopped   -> `up --no-start` (creates missing containers)
#     then - only when `docker compose ps` shows something still running
#     - `stop` (Compose's stop "always claims it is stopping containers",
#     so the Ansible module gates the second command the same way)
#   - changed is computed from the command's own stderr event lines
#     (Container/Network/Volume/Image <id> <Status>, `<service> Pulling`,
#     image-layer pull progress), not hardcoded: only the "working"
#     statuses (Creating/Starting/Recreate/Stopping/Removing/Pulling/...)
#     count, never the done ones (Started/Created/Removed/Pulled/Built) -
#     that is what makes a warm `state: present` run converge to
#     changed=0. For up, service-level pull events are always ignored and
#     build events are ignored when ignore_build_events is true (the
#     default, matching the Ansible module).
#   - check_mode appends --dry-run to every command and still computes
#     changed from the parsed dry-run events.
#
# The machinery this shares with community.docker.docker_compose_v2_pull
# (the CLI probe, the version/project gates, the argv wiring, the stderr
# event parser and the failure wording, all of which real keeps in one
# BaseComposeManager) lives in plugin_helpers/compose_v2_base.cr.
#
# Deliberate simplifications, each equivalent on every supported Compose:
#   - events are always parsed as TEXT (the Ansible module switches to
#     --progress json + a JSON parser on Compose >= 2.29; the default
#     non-TTY progress output is the same text format either way, so the
#     parsed event set is identical)
#   - the Compose >= 2.18.0 minimum-version check is kept (Ansible module's
#     own failure message), but the version probe is skipped when
#     `docker compose version` itself fails - the first real command
#     fails with its own error in that case, same net rc/changed
#   - definition: (a dict) is written to a temp compose.yaml via JSON
#     flow syntax - JSON is valid YAML, so Compose parses it identically
#     to the Ansible module's safe_dump output
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_cli_probe"
require "../src/krikri/plugin_helpers/compose_v2_base"

module Krikri
  class DockerComposeV2Plugin < PluginHelpers::ComposeV2BasePlugin
    def execute : PluginResult
      check_mode = true?(@params["_ansible_check_mode"]?)
      state = @params["state"]? || "present"
      pull = @params["pull"]? || "policy"
      build = @params["build"]? || "policy"
      recreate = @params["recreate"]? || "auto"
      # AnsibleModule validation order (arg_spec.ArgumentSpecValidator
      # .validate): mutually_exclusive -> type conversion -> choices ->
      # required_together -> required_one_of -> required_by.
      if err = validate_mutually_exclusive
        return err
      end

      if err = validate_arg_types
        return err
      end

      if err = validate_choices
        return err
      end

      if err = validate_required_together
        return err
      end

      if err = resolve_project
        return err
      end

      # Real constructs its DockerCLIClient (common_cli.py) after the
      # module's own argspec validation but BEFORE any manager logic -
      # get_bin_path('docker'), then `docker --host ... version --format
      # '{{ json . }}'` through run_command(check_rc=True). A daemon that
      # cannot be reached fails right there (even a missing compose file
      # never gets that far), with the CLI's own stderr as the message
      # and the run_command failure shape.
      probe = PluginHelpers::DockerCliProbe.probe(->(cmd : String) { remote_exec(cmd) }, @params["docker_cli"]?, PluginHelpers::DockerClient.resolved_docker_host(@params), @params["cli_context"]?, @params)
      if failure = probe.failure
        return probe_failure_result(failure)
      end
      @resolved_cli = probe.cli

      if err = validate_compose_version
        return err
      end

      # Ansible module's validation order: project dir first, then files.
      if err = validate_project_files
        return err
      end

      result = if state == "present"
                 run_up(check_mode, pull, build, recreate)
               elsif state == "absent"
                 run_down(check_mode)
               elsif state == "stopped"
                 run_stop(check_mode, pull, build, recreate)
               else
                 run_command(restart_cmd(check_mode), ignore_pulls: false, ignore_builds: false, check_mode: check_mode)
               end

      # Ansible's ComposeManager#run finishes every non-failing path with
      # `result["containers"] = self.list_containers()` and
      # `result["images"] = self.list_images()` (and cleanup_result drops
      # an empty stdout/stderr, which run_command already did).
      # Live-verified key-for-key against 2.19.11 + community.docker 5.2.1.
      return result if result.failed?
      result.extra["containers"] = list_containers unless check_mode
      result.extra["images"] = list_images unless check_mode
      result.key_order = SUCCESS_KEY_ORDER
      result
    end

    # The Ansible module's argspec choices - each param validated against
    # its own list, in argument_spec declaration order (AnsibleModule
    # renders them in that order).
    CHOICE_VALUES = {
      "state"         => %w[absent present stopped restarted],
      "pull"          => %w[always missing never policy],
      "build"         => %w[always never policy],
      "recreate"      => %w[always never auto],
      "remove_images" => %w[all local],
    }
    CHOICE_DEFAULTS = {
      "state"    => "present",
      "pull"     => "policy",
      "build"    => "policy",
      "recreate" => "auto",
    }

    private def validate_choices : PluginResult?
      CHOICE_VALUES.each do |param, allowed|
        value = @params[param]? || CHOICE_DEFAULTS[param]?
        next if value.nil?
        next if allowed.includes?(value)
        return choices_error(param, allowed, value)
      end
      nil
    end

    # Real parameters.py type conversion, which runs before choice
    # validation: timeout/wait_timeout are int, definition/scale are dict.
    private def validate_arg_types : PluginResult?
      {"timeout", "wait_timeout"}.each do |param|
        next unless raw = @params[param]?
        next if int_convertible?(raw)
        type_name = json_type_name(raw)
        return type_error(param, type_name, "int", "#{type_name} cannot be converted to an int")
      end
      {"definition", "scale"}.each do |param|
        next unless raw = @params[param]?
        if err = convert_dict(param, raw)
          return err
        end
      end
      nil
    end

    # state=present: Ansible module's get_up_cmd.
    private def run_up(check_mode : Bool, pull : String, build : String, recreate : String) : PluginResult
      ignore_builds = @params["ignore_build_events"]?.nil? || @params["ignore_build_events"] != "false"
      run_command(up_cmd(check_mode, pull, build, recreate, no_start: false),
        ignore_pulls: true, ignore_builds: ignore_builds, check_mode: check_mode)
    end

    # state=absent: Ansible module's get_down_cmd.
    private def run_down(check_mode : Bool) : PluginResult
      args = ["down"]
      args << "--remove-orphans" if true?(@params["remove_orphans"]?)
      if remove_images = @params["remove_images"]?
        args << "--rmi" << remove_images if %w[all local].includes?(remove_images)
      end
      args << "--volumes" if true?(@params["remove_volumes"]?)
      args << "--timeout" << @params["timeout"] if @params["timeout"]?
      args << "--dry-run" if check_mode
      services = split_list(@params["services"]?)
      args << "--" unless services.empty?
      args.concat(services)
      run_command(args, ignore_pulls: false, ignore_builds: false, check_mode: check_mode)
    end

    # state=stopped: Ansible module's cmd_stop - `up --no-start` first
    # (creates any missing containers), then `stop` only when something
    # is actually still running.
    private def run_stop(check_mode : Bool, pull : String, build : String, recreate : String) : PluginResult
      up = run_command(up_cmd(check_mode, pull, build, recreate, no_start: true),
        ignore_pulls: false, ignore_builds: false, check_mode: check_mode)
      return up if up.failed?

      return up if containers_all_stopped?

      args = ["stop"]
      args << "--timeout" << @params["timeout"] if @params["timeout"]?
      args << "--dry-run" if check_mode
      services = split_list(@params["services"]?)
      args << "--" unless services.empty?
      args.concat(services)
      run_command(args, ignore_pulls: false, ignore_builds: false, check_mode: check_mode)
    end

    # Ansible module's get_up_cmd - ALWAYS detached, --no-color --quiet-pull
    # unconditionally, every other flag strictly conditional.
    private def up_cmd(check_mode : Bool, pull : String, build : String, recreate : String, no_start : Bool) : Array(String)
      args = ["up", "--detach", "--no-color", "--quiet-pull"]
      args << "--pull" << pull unless pull == "policy"
      args << "--remove-orphans" if true?(@params["remove_orphans"]?)
      args << "--force-recreate" if recreate == "always"
      args << "--no-recreate" if recreate == "never"
      args << "--renew-anon-volumes" if true?(@params["renew_anon_volumes"]?)
      args << "--no-deps" if false?(@params["dependencies"]?)
      args << "--timeout" << @params["timeout"] if @params["timeout"]?
      args << "--build" if build == "always"
      args << "--no-build" if build == "never"
      scale.each { |service, count| args << "--scale" << "#{service}=#{count}" }
      if true?(@params["wait"]?)
        args << "--wait"
        args << "--wait-timeout" << @params["wait_timeout"] if @params["wait_timeout"]?
      end
      args << "--no-start" if no_start
      args << "--dry-run" if check_mode
      args << "-y" if true?(@params["assume_yes"]?)
      services = split_list(@params["services"]?)
      args << "--" unless services.empty?
      args.concat(services)
      args
    end

    private def restart_cmd(check_mode : Bool) : Array(String)
      args = ["restart"]
      args << "--no-deps" if false?(@params["dependencies"]?)
      args << "--timeout" << @params["timeout"] if @params["timeout"]?
      args << "--dry-run" if check_mode
      services = split_list(@params["services"]?)
      args << "--" unless services.empty?
      args.concat(services)
      args
    end

    # scale: arrives as the stringified JSON of the YAML dict - parse it
    # back out (dict-ness was already enforced by validate_arg_types).
    private def scale : Array({String, String})
      raw = @params["scale"]?
      return [] of {String, String} if raw.nil?
      h = JSON.parse(raw).as_h? rescue nil
      return [] of {String, String} if h.nil? || h.empty?
      h.to_a.sort_by(&.[0]).map { |pair| {pair[0], pair[1].to_s} }
    end

    # Ansible's list_containers_raw argv: `ps --format json --all`, plus
    # --no-trunc appended on Compose >= 2.23 (docker/compose#11038). That
    # flag is what makes the result's container IDs the FULL ids real
    # reports - without it compose prints their 12-character prefixes.
    private def list_containers_args : String
      compose_version_at_least?("2.23.0") ? "ps --format json --all --no-trunc" : "ps --format json --all"
    end

    # Ansible's list_containers: the list_containers_raw argv above, with
    # Labels split on commas into a dict and Names/Networks split into
    # lists (Publishers defaulted to a list).
    private def list_containers : JSON::Any
      entries = compose_json_array(list_containers_args).map do |entry|
        next entry unless entry.as_h?
        container = entry.as_h.dup
        if labels = container["Labels"]?.try(&.as_s?)
          dict = Hash(String, JSON::Any).new
          labels.split(',').each do |part|
            key, value = part.split('=', 2)
            dict[key] = JSON::Any.new(value || "")
          end
          container["Labels"] = JSON::Any.new(dict)
        end
        container["Names"] = json_string_array((container["Names"]?.try(&.as_s?) || container["Name"]?.try(&.as_s?) || "").split(','))
        container["Networks"] = json_string_array((container["Networks"]?.try(&.as_s?) || "").split(','))
        container["Publishers"] = JSON::Any.new([] of JSON::Any) unless container["Publishers"]?.try(&.raw).is_a?(Array)
        JSON::Any.new(container)
      end
      JSON::Any.new(entries)
    end

    private def json_string_array(items : Array(String)) : JSON::Any
      JSON::Any.new(items.map { |item| JSON::Any.new(item) })
    end

    # Ansible's list_images: `compose images --format json` (a JSON array,
    # or a dict keyed by image ID on Compose >= 2.37).
    private def list_images : JSON::Any
      entries = compose_json_array("images --format json")
      JSON::Any.new(entries)
    end

    # Runs one `compose <args>` and decodes its JSON stdout - the CLI
    # prints one JSON object per line.
    private def compose_json_array(args : String) : Array(JSON::Any)
      result = remote_exec("cd #{q(project_src!)} && #{cli_prefix} #{compose_base_args.join(" ")} #{args}")
      return [] of JSON::Any if result[:exit_code] != 0
      decoded = [] of JSON::Any
      result[:stdout].strip.lines.reject(&.empty?).each do |line|
        next unless line.strip.starts_with?("{") || line.strip.starts_with?("[")
        (parsed = JSON.parse(line) rescue nil) && decoded << parsed
      end
      decoded.flat_map do |parsed|
        case parsed.raw
        when Array then parsed.as_a
        when Hash
          # Compose >= 2.37 returns images as {id: {...}}.
          values = parsed.as_h.values
          values.any?(&.as_h?) ? values : [parsed]
        else
          [parsed]
        end
      end
    end

    # Ansible module's _are_containers_stopped: true when every container
    # list_containers_raw returns has a State in the stopped set (or there
    # are no containers at all) - the same argv, --no-trunc included.
    private def containers_all_stopped? : Bool
      stopped_states = %w[created exited stopped killed]
      result = remote_exec("cd #{q(project_src!)} && #{cli_prefix} #{compose_base_args.join(" ")} #{list_containers_args}")
      return true if result[:exit_code] != 0
      containers = result[:stdout].strip.lines.reject(&.empty?).select(&.starts_with?("{"))
      return true if containers.empty?
      containers.all? do |line|
        parsed = JSON.parse(line) rescue nil
        next true unless parsed && parsed.as_h?
        state = parsed["State"]?.try(&.as_s?) || parsed["state"]?.try(&.as_s?) || ""
        stopped_states.includes?(state.downcase)
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DockerComposeV2Plugin.new(config)
plugin.run
