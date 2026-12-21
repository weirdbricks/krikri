#!/usr/bin/env crystal

require "json"
require "base64"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/sysvinit_module"
require "../src/krikri/plugin_helpers/systemd_enabled_state"
require "../src/krikri/plugin_helpers/systemd_glob_pattern"

module Krikri
  # ansible.builtin.service - the action plugin wrapper plus the service
  # manager modules it dispatches to (ansible.legacy.systemd/sysvinit/service).
  # The action plugin picks the module from `use:` / ansible_service_mgr,
  # strips the systemd-unused params with their warnings, and hands the
  # remaining args to the selected module; each backend here mirrors its
  # Python module's own result shape, validation and check-mode exits.
  class ServicePlugin < BasePlugin
    include PluginHelpers::SysvinitModule

    protected def bool_params : Array(String)
      %w[enabled]
    end

    protected def bool_params_none_default : Array(String)
      %w[enabled]
    end

    property? check_mode : Bool

    private enum Backend
      Systemd
      Sysvinit
      Service
    end

    private enum GenericManager
      Systemd
      Upstart
      OpenRC
      SysV
    end

    # ansible.builtin.service's systemd action plugin UNUSED_PARAMS, in
    # the real list order (action/service.py): each present param is
    # stripped with an `Ignoring "<param>" as it is not used in "systemd"`
    # warning. `args` is the alias spelling and warns under its own name.
    SYSTEMD_UNUSED_PARAMS = %w[pattern runlevel sleep arguments args]

    # LinuxService.get_service_tools's get_bin_path opt_dirs (searched
    # BEFORE $PATH, unlike the systemd module's plain get_bin_path).
    GENERIC_OPT_DIRS = %w[/sbin /usr/sbin /bin /usr/bin]
    GENERIC_BINARIES = %w[service chkconfig update-rc.d rc-service rc-update initctl systemctl start stop restart insserv]

    private record HostProbe,
      service_mgr : String,
      systemd_managed : Bool,
      initscript_generic_file : Bool,
      initscript_generic_exec : Bool,
      initscript_sysv : Bool,
      upstart_conf : Bool,
      rc_start_links : Int32,
      rc_kill_links : Int32,
      sysv_enabled : Bool,
      bins : Hash(String, String)

    @probe : HostProbe? = nil
    @probe_name : String? = nil

    # systemd module state
    @systemd_status = Hash(String, String).new
    @systemd_action_warnings = [] of String
    @systemd_alias_warnings = [] of String
    @systemd_init_script_warning : String? = nil

    # generic service module state
    @generic_alias_warnings = [] of String
    @generic_name = ""
    @generic_unit = ""
    @generic_manager = GenericManager::SysV
    @generic_bins = Hash(String, String).new
    @gen_svc_cmd : String? = nil
    @gen_enable_cmd : String? = nil
    @gen_svc_initscript : String? = nil
    @gen_svc_initctl : String? = nil
    @gen_upstart_version = "0.0.0"
    @gen_changed = false
    @gen_svc_change = false
    @gen_running : Bool? = nil
    @gen_crashed = false
    @gen_rc_start_links = 0
    @gen_rc_kill_links = 0
    @gen_sysv_enabled = false
    @gen_initscript_exec = false

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if failure = invalid_use_type_failure
        return failure
      end
      validate_bool_params!
      backend, strip_unused = resolve_backend
      case backend
      when Backend::Sysvinit
        execute_sysvinit_module
      when Backend::Systemd
        execute_systemd_module(strip_unused)
      else
        execute_generic_service_module
      end
    end

    # ------------------------------------------------------------------
    # Action plugin dispatch
    # ------------------------------------------------------------------

    # plugins/action/service.py calls args.get('use', 'auto').lower() before
    # any other check; a non-string use is an uncaught AttributeError in the
    # action plugin, which Ansible reports as a bare "Task failed: '<type>'
    # object has no attribute 'lower'" (no Module failed segment). YAML
    # scalars/containers arrive tagged in real Ansible, hence the
    # _AnsibleTagged* names; bool/None stay builtin.
    private def invalid_use_type_failure : PluginResult?
      type_name : String? = nil
      if explicit_null_param?("use")
        type_name = "NoneType"
      elsif native = non_string_param("use")
        type_name = case native.raw
                    when Bool    then "bool"
                    when Int64   then "_AnsibleTaggedInt"
                    when Float64 then "_AnsibleTaggedFloat"
                    when Array   then "_AnsibleTaggedList"
                    when Hash    then "_AnsibleTaggedDict"
                    end
      end
      return nil unless type_name
      wording = "'#{type_name}' object has no attribute 'lower'"
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "Task failed: #{wording}",
        _ansible_error_detail: wording,
        _ansible_action_level: true,
      )
      result
    end

    # Mirrors plugins/action/service.py's module resolution: `use: auto`
    # (or absent) resolves the ansible_service_mgr fact to a backend module
    # (`systemd`, `sysvinit`, or the generic `service` module for every
    # other/unknown value); an explicit `use:` naming a builtin module
    # selects it, and any value whose module does not exist falls back to
    # ansible.legacy.service. Only the exact module key "systemd" is in
    # UNUSED_PARAMS, so only that spelling (including fact-resolved
    # systemd) strips the unused params.
    private def resolve_backend : {Backend, Bool}
      use = @params["use"]?
      if use.nil? || use.downcase == "auto"
        fact : String? = nil
        facts = @vars["ansible_facts"]?.try(&.as_h?)
        if facts
          if facts.has_key?("service_mgr")
            raw = facts["service_mgr"]
            fact = raw.raw.nil? ? "" : (raw.as_s? || raw.to_s)
          end
        elsif flat = @vars["ansible_service_mgr"]?.try(&.as_s?)
          # Direct plugin callers (unit specs) pass the flat spelling; the
          # playbook wire carries only the nested ansible_facts.service_mgr.
          fact = flat
        end
        fact = probe_system.service_mgr if fact.nil?
        case fact
        when "systemd"  then {Backend::Systemd, true}
        when "sysvinit" then {Backend::Sysvinit, false}
        else                 {Backend::Service, false}
        end
      else
        u = use.downcase
        case u
        when "systemd"
          {Backend::Systemd, true}
        when "systemd_service", "ansible.legacy.systemd", "ansible.builtin.systemd",
             "ansible.builtin.systemd_service", "ansible.legacy.systemd_service"
          {Backend::Systemd, false}
        when "sysvinit", "ansible.builtin.sysvinit", "ansible.legacy.sysvinit"
          {Backend::Sysvinit, false}
        else
          {Backend::Service, false}
        end
      end
    end

    # ------------------------------------------------------------------
    # systemd module (ansible.legacy.systemd / ansible.builtin.systemd)
    # ------------------------------------------------------------------

    private def execute_systemd_module(strip_unused : Bool) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      @systemd_status.clear
      @systemd_init_script_warning = nil
      @systemd_action_warnings = [] of String
      if strip_unused
        SYSTEMD_UNUSED_PARAMS.each do |param|
          if @params.has_key?(param)
            @systemd_action_warnings << %(Ignoring "#{param}" as it is not used in "systemd")
          end
        end
      end
      @systemd_alias_warnings = resolve_param_aliases_with_warnings!({
        "name"          => ["service", "unit"],
        "daemon_reload" => ["daemon-reload"],
        "daemon_reexec" => ["daemon-reexec"],
      })

      unit : String? = @params["name"] if @params.has_key?("name") && !explicit_null_param?("name")

      if u = unit
        if glob_msg = SystemdGlobPattern.rejection_message(u)
          return systemd_failure(glob_msg)
        end
      end

      systemctl = find_required_binary("systemctl")
      unless systemctl
        return systemd_failure(PluginHelpers::GetBinPath.missing_executable_error("systemctl", @bin_searched_paths))
      end

      scope = if @params.has_key?("scope") && !explicit_null_param?("scope")
                @params["scope"]
              else
                "system"
              end
      force = @params.has_key?("force") && !explicit_null_param?("force") && true?(@params["force"])
      no_block = @params.has_key?("no_block") && !explicit_null_param?("no_block") && true?(@params["no_block"])
      daemon_reload = @params.has_key?("daemon_reload") && !explicit_null_param?("daemon_reload") && true?(@params["daemon_reload"])
      daemon_reexec = @params.has_key?("daemon_reexec") && !explicit_null_param?("daemon_reexec") && true?(@params["daemon_reexec"])

      systemctl_cmd = systemctl
      systemctl_cmd += " --#{scope}" unless scope == "system"
      systemctl_cmd += " --no-block" if no_block
      systemctl_cmd += " --force" if force

      # systemd_service.py sets XDG_RUNTIME_DIR on its process environment
      # when absent; child systemctl calls see it.
      ENV["XDG_RUNTIME_DIR"] ||= "/run/user/#{LibC.geteuid}"

      changed = false
      result_enabled : Bool? = nil
      result_state : String? = nil

      if daemon_reload && !@check_mode
        if failure = systemd_run("#{systemctl_cmd} daemon-reload")
          return failure
        end
        if @rc != 0
          if chroot? || ENV["SYSTEMD_OFFLINE"]? == "1"
            @systemd_action_warnings << "daemon-reload failed, but target is a chroot or systemd is offline. Continuing. Error was: #{@rc} / #{@err}"
          else
            return systemd_failure("failure #{@rc} during daemon-reload: #{@err}")
          end
        end
      end

      if daemon_reexec && !@check_mode
        if failure = systemd_run("#{systemctl_cmd} daemon-reexec")
          return failure
        end
        if @rc != 0
          if chroot? || ENV["SYSTEMD_OFFLINE"]? == "1"
            @systemd_action_warnings << "daemon-reexec failed, but target is a chroot or systemd is offline. Continuing. Error was: #{@rc} / #{@err}"
          else
            return systemd_failure("failure #{@rc} during daemon-reexec: #{@err}")
          end
        end
      end

      body_unit : String? = unit.try { |value| value.empty? ? nil : value }
      if u = body_unit
        probe = ensure_probe!(u)
        is_initd = probe.initscript_sysv
        is_systemd = false

        if failure = systemd_run("#{systemctl_cmd} show '#{u}'")
          return failure
        end
        show_rc = @rc
        show_out = @out
        show_err = @err

        if show_rc == 0 && !(request_was_ignored?(show_out) || request_was_ignored?(show_err))
          if !show_out.empty?
            @systemd_status = parse_systemctl_show(show_out.split('\n'))
            load_state = @systemd_status["LoadState"]?
            is_systemd = !load_state.nil? && load_state != "not-found"
            is_masked = load_state == "masked"
            if is_systemd && !is_masked && @systemd_status.has_key?("LoadError")
              return systemd_failure("Error loading unit file '#{u}': #{@systemd_status["LoadError"]}")
            end
          end
        elsif !show_err.empty? && show_rc == 1 && show_err.includes?("Failed to parse bus message")
          @systemd_status = parse_systemctl_show(show_out.split('\n'))
          unit_base, sep, _suffix = u.partition('@')
          unit_search = "#{unit_base}#{sep}"
          if failure = systemd_run("#{systemctl_cmd} list-unit-files '#{unit_search}*'")
            return failure
          end
          is_systemd = @out.includes?(unit_search)
          if failure = systemd_run("#{systemctl_cmd} is-active '#{u}'")
            return failure
          end
          @systemd_status["ActiveState"] = @out.rstrip('\n')
        else
          valid_enabled_states = %w[enabled enabled-runtime linked linked-runtime masked masked-runtime static indirect disabled generated transient]
          if failure = systemd_run("#{systemctl_cmd} is-enabled '#{u}'")
            return failure
          end
          if valid_enabled_states.includes?(@out.strip)
            is_systemd = true
          else
            if failure = systemd_run("#{systemctl_cmd} list-unit-files '#{u}'")
              return failure
            end
            if @rc == 0
              is_systemd = true
            else
              if failure = systemd_run(systemctl_cmd)
                return failure
              end
              if @rc != 0
                return systemd_check_rc_failure(systemctl_cmd)
              end
            end
          end
        end

        found = is_systemd || is_initd
        if is_initd && !is_systemd
          @systemd_init_script_warning = "The service (#{u}) is actually an init script but the system is managed by systemd"
        end

        if @params.has_key?("masked") && !explicit_null_param?("masked")
          if failure = systemd_run("#{systemctl_cmd} is-enabled '#{u}'")
            return failure
          end
          masked_now = @out.strip == "masked"
          should_mask = true?(@params["masked"])
          if masked_now != should_mask
            changed = true
            action = should_mask ? "mask" : "unmask"
            unless @check_mode
              if failure = systemd_run("#{systemctl_cmd} #{action} '#{u}'")
                return failure
              end
              if @rc != 0
                unless found
                  return systemd_failure("Could not find the requested service #{u}: host")
                end
                return systemd_failure("Failed to #{action} the service (#{u}): #{@err.strip}")
              end
            end
          end
        end

        if @params.has_key?("enabled") && !explicit_null_param?("enabled")
          should_enable = true?(@params["enabled"])
          action = should_enable ? "enable" : "disable"
          unless found
            return systemd_failure("Could not find the requested service #{u}: host")
          end
          if failure = systemd_run("#{systemctl_cmd} is-enabled '#{u}' -l")
            return failure
          end
          currently_enabled = SystemdEnabledState.enabled_from_is_enabled?(
            @rc, @out,
            scope_system: scope == "system",
            is_initd: is_initd,
            sysv_enabled: probe.sysv_enabled)
          result_enabled = currently_enabled
          if currently_enabled != should_enable
            changed = true
            unless @check_mode
              if failure = systemd_run("#{systemctl_cmd} #{action} '#{u}'")
                return failure
              end
              if @rc != 0
                return systemd_failure("Unable to #{action} service #{u}: #{@out}#{@err}")
              end
            end
            result_enabled = !currently_enabled
          end
        end

        if @params.has_key?("state") && !explicit_null_param?("state")
          state = @params["state"]
          unless found
            return systemd_failure("Could not find the requested service #{u}: host")
          end
          result_state = state
          if @systemd_status.has_key?("ActiveState")
            active = @systemd_status["ActiveState"]
            is_running = {"active", "activating"}.includes?(active)
            is_deactivating = active == "deactivating"
            state_action : String? = nil
            if state == "started"
              state_action = "start" unless is_running
            elsif state == "stopped"
              state_action = "stop" if is_running || is_deactivating
            else
              if !is_running
                state_action = "start"
              else
                state_action = state[0...-2]
              end
              result_state = "started"
            end
            if state_action
              changed = true
              unless @check_mode
                if failure = systemd_run("#{systemctl_cmd} #{state_action} '#{u}'")
                  return failure
                end
                if @rc != 0
                  return systemd_failure("Unable to #{state_action} service #{u}: #{@err}")
                end
              end
            end
          elsif chroot? || ENV["SYSTEMD_OFFLINE"]? == "1"
            @systemd_action_warnings << "Target is a chroot or systemd is offline. This can lead to false positives or prevent the init system tools from working."
          else
            return systemd_failure("Service is in unknown state", @systemd_status)
          end
        end
      end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        key_order: ["name", "changed", "status", "enabled", "state"],
      )
      result.extra["name"] = unit.try { |value| JSON::Any.new(value) } || JSON::Any.new(nil)
      result.extra["status"] = JSON.parse(@systemd_status.to_json)
      result_enabled.try { |value| result.extra["enabled"] = JSON::Any.new(value) }
      result_state.try { |value| result.extra["state"] = JSON::Any.new(value) }
      attach_systemd_warnings(result)
    end

    private def systemd_run(cmd : String) : PluginResult?
      if failure = run_command(cmd)
        return attach_systemd_warnings(failure)
      end
      nil
    end

    private def systemd_failure(msg : String, status : Hash(String, String)? = nil) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: msg, include_empty_msg: msg.empty?)
      if st = status
        result.extra["status"] = JSON.parse(st.to_json)
      end
      attach_systemd_warnings(result)
    end

    # run_command(check_rc=True) failure shape from systemd_service.py's
    # last-resort `module.run_command(systemctl, check_rc=True)`.
    private def systemd_check_rc_failure(cmd : String) : PluginResult
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: @err.rstrip,
        key_order: ["cmd", "stdout", "stderr", "rc", "failed", "msg", "stdout_lines", "stderr_lines", "changed", "exception"],
      )
      result.extra["cmd"] = JSON::Any.new(cmd)
      result.extra["rc"] = JSON::Any.new(@rc.to_i64)
      result.extra["stdout"] = JSON::Any.new(@out)
      result.extra["stderr"] = JSON::Any.new(@err)
      attach_systemd_warnings(result)
    end

    private def attach_systemd_warnings(result : PluginResult) : PluginResult
      warnings = @systemd_action_warnings + @systemd_alias_warnings
      if w = @systemd_init_script_warning
        warnings = warnings + [w]
      end
      existing = result.extra["warnings"]?.try(&.as_a?)
      if existing
        merged = existing.map(&.as_s?) + warnings
        result.extra["warnings"] = JSON.parse(merged.to_json)
      elsif !warnings.empty?
        result.extra["warnings"] = JSON.parse(warnings.to_json)
      end
      result
    end

    private def request_was_ignored?(text : String) : Bool
      !text.includes?('=') && (text.includes?("ignoring request") || text.includes?("ignoring command"))
    end

    # systemd_service.py's parse_systemctl_show: values stripped; only
    # Exec* values starting with `{` span multiple lines until one ends `}`.
    private def parse_systemctl_show(lines : Array(String)) : Hash(String, String)
      parsed = Hash(String, String).new
      multival = [] of String
      k : String? = nil
      lines.each do |line|
        if k.nil?
          if line.includes?('=')
            key, value = line.split('=', 2)
            if key.starts_with?("Exec") && value.lstrip.starts_with?('{')
              unless value.rstrip.ends_with?('}')
                multival = [value]
                k = key
                next
              end
            end
            parsed[key] = value.strip
            k = nil
          end
        else
          multival << line
          if line.rstrip.ends_with?('}')
            if current_key = k
              parsed[current_key] = multival.join('\n').strip
            end
            multival.clear
            k = nil
          end
        end
      end
      parsed
    end

    private def chroot? : Bool
      if dc = ENV["debian_chroot"]?
        return true unless dc.empty?
      end
      if File.exists?("/proc/1/root")
        return File.realpath("/proc/1/root") != File.realpath("/")
      end
      false
    end

    # ------------------------------------------------------------------
    # Shared host probe (bins with opt_dirs order + init/systemd facts)
    # ------------------------------------------------------------------

    private def probe_system : HostProbe
      ensure_probe!("")
    end

    private def ensure_probe!(name : String) : HostProbe
      if (cached = @probe) && @probe_name == name
        return cached
      end
      # `_service_bins_from_path` / `_service_no_systemd` are spec seams
      # only (never set by a real playbook): unit specs run on a systemd
      # host where the generic module's opt_dirs would otherwise shadow
      # their PATH shims and hide is_systemd_managed, so they pin the
      # probe to PATH order and can model a non-systemd host.
      path_bins = @params["_service_bins_from_path"]? == "true"
      no_systemd = @params["_service_no_systemd"]? == "true"
      force_systemd = @params["_service_force_systemd"]? == "true"
      bins, _searched = PluginHelpers::GetBinPath.find_many(
        ->(cmd : String) { remote_exec(cmd) },
        GENERIC_BINARIES,
        opt_dirs: path_bins ? [] of String : GENERIC_OPT_DIRS,
        extra_dirs: path_bins ? [] of String : PluginHelpers::GetBinPath::SBIN_DIRS,
      )
      quoted_name = shell_single_quote(name)
      script = <<-SH
        nm=#{quoted_name}
        ours_sysctl=""
        seen=" "
        for d in $(printf '%s' "$PATH" | tr ':' ' ') /sbin /usr/sbin /usr/local/sbin; do
          [ -n "$d" ] || continue
          case "$seen" in *" $d "*) continue;; esac
          seen="$seen$d "
          if [ -e "$d/systemctl" ] && [ ! -d "$d/systemctl" ] && [ -x "$d/systemctl" ]; then
            ours_sysctl="$d/systemctl"; break
          fi
        done
        managed=no
        if [ -n "$ours_sysctl" ]; then
          for canary in /run/systemd/system/ /dev/.run/systemd/ /dev/.systemd/; do
            if [ -e "$canary" ]; then managed=yes; break; fi
          done
          if [ "$managed" = no ] && [ "$(cat /proc/1/comm 2>/dev/null)" = systemd ]; then managed=yes; fi
        fi
        printf 'systemd_managed=%s\\n' "$managed"
        if [ -n "$ours_sysctl" ]; then printf 'has_sysctl=yes\\n'; else printf 'has_sysctl=no\\n'; fi
        if [ -f /etc/init.d/"$nm" ]; then printf 'initscript_generic_file=1\\n'; else printf 'initscript_generic_file=0\\n'; fi
        if [ -x /etc/init.d/"$nm" ]; then printf 'initscript_generic_exec=1\\n'; else printf 'initscript_generic_exec=0\\n'; fi
        case "$nm" in
          /*) sysv_script="$nm" ;;
          *) sysv_script="/etc/init.d/$nm" ;;
        esac
        if [ -e "$sysv_script" ]; then printf 'initscript_sysv=1\\n'; else printf 'initscript_sysv=0\\n'; fi
        if [ -e /etc/init/"$nm".conf ]; then printf 'upstart_conf=1\\n'; else printf 'upstart_conf=0\\n'; fi
        set -- /etc/rc?.d/S??$nm; c=0
        for f in "$@"; do if [ -e "$f" ]; then c=$((c+1)); fi; done
        printf 'rc_start_links=%s\\n' "$c"
        set -- /etc/rc?.d/K??$nm; c=0
        for f in "$@"; do if [ -e "$f" ]; then c=$((c+1)); fi; done
        printf 'rc_kill_links=%s\\n' "$c"
        if [ -d /etc/rc0.d/ ]; then
          set -- /etc/rc?.d/S??$nm
        else
          set -- /etc/init.d/rc?.d/S??$nm
        fi
        c=0
        for f in "$@"; do if [ -e "$f" ]; then c=$((c+1)); fi; done
        if [ "$c" -gt 0 ]; then printf 'sysv_enabled=1\\n'; else printf 'sysv_enabled=0\\n'; fi
        svc_mgr=""
        p1="$(cat /proc/1/comm 2>/dev/null)"
        case "$p1" in ""|init|*sh) p1="";; esac
        case "$p1" in
          procd) p1="openwrt_init";;
          runit-init) p1="runit";;
          svscan) p1="svc";;
          openrc-init) p1="openrc";;
        esac
        if [ -n "$p1" ]; then
          svc_mgr="$p1"
        else
          if [ -n "$ours_sysctl" ]; then
            for canary in /run/systemd/system/ /dev/.run/systemd/ /dev/.systemd/; do
              if [ -e "$canary" ]; then svc_mgr=systemd; break; fi
            done
          fi
          if [ -z "$svc_mgr" ] && command -v initctl >/dev/null 2>&1 && [ -e /etc/init ]; then svc_mgr=upstart; fi
          if [ -z "$svc_mgr" ] && [ -e /sbin/openrc ]; then svc_mgr=openrc; fi
          if [ -z "$svc_mgr" ] && [ -n "$ours_sysctl" ] && [ -L /sbin/init ] && [ "$(basename "$(readlink /sbin/init)" 2>/dev/null)" = systemd ]; then svc_mgr=systemd; fi
          if [ -z "$svc_mgr" ] && [ -d /etc/init.d ]; then svc_mgr=sysvinit; fi
          if [ -z "$svc_mgr" ] && [ -d /etc/dinit.d ]; then svc_mgr=dinit; fi
          if [ -z "$svc_mgr" ]; then svc_mgr=service; fi
        fi
        printf 'service_mgr=%s\\n' "$svc_mgr"
      SH
      output = remote_exec(script)[:stdout].to_s
      values = Hash(String, String).new
      output.each_line do |line|
        key, _, value = line.strip.partition('=')
        values[key] = value
      end
      probe = HostProbe.new(
        service_mgr: values["service_mgr"]? || "",
        systemd_managed: (values["systemd_managed"]? == "yes" || force_systemd) && !no_systemd,
        initscript_generic_file: values["initscript_generic_file"]? == "1",
        initscript_generic_exec: values["initscript_generic_exec"]? == "1",
        initscript_sysv: values["initscript_sysv"]? == "1",
        upstart_conf: values["upstart_conf"]? == "1",
        rc_start_links: (values["rc_start_links"]? || "0").to_i? || 0,
        rc_kill_links: (values["rc_kill_links"]? || "0").to_i? || 0,
        sysv_enabled: values["sysv_enabled"]? == "1",
        bins: bins,
      )
      @probe = probe
      @probe_name = name
      probe
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?("'") && !raw.includes?('"') ? '"' : '\''
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # ------------------------------------------------------------------
    # Generic service module (ansible.legacy.service / ansible.builtin.service)
    # ------------------------------------------------------------------

    private def execute_generic_service_module : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      @generic_alias_warnings = resolve_param_aliases_with_warnings!({"arguments" => ["args"]})
      @generic_name = @params["name"]? || ""
      @generic_unit = @generic_name
      probe = ensure_probe!(@generic_name)

      state : String? = @params["state"] if @params.has_key?("state") && !explicit_null_param?("state")
      enabled : Bool? = true?(@params["enabled"]) if @params.has_key?("enabled") && !explicit_null_param?("enabled")
      sleep_for : Int32? = @params["sleep"].to_i? if @params.has_key?("sleep") && !explicit_null_param?("sleep")
      pattern : String? = @params["pattern"] if @params.has_key?("pattern") && !explicit_null_param?("pattern") && !@params["pattern"].empty?
      arguments = if @params.has_key?("arguments") && !explicit_null_param?("arguments")
                    @params["arguments"]
                  else
                    ""
                  end
      runlevel = if @params.has_key?("runlevel") && !explicit_null_param?("runlevel")
                   @params["runlevel"]
                 else
                   "default"
                 end

      @generic_bins = probe.bins
      @gen_svc_cmd = nil
      @gen_enable_cmd = nil
      @gen_svc_initscript = nil
      @gen_svc_initctl = nil
      @gen_changed = false
      @gen_svc_change = false
      @gen_running = nil
      @gen_crashed = false
      @gen_rc_start_links = probe.rc_start_links
      @gen_rc_kill_links = probe.rc_kill_links
      @gen_sysv_enabled = probe.sysv_enabled
      @gen_initscript_exec = probe.initscript_generic_exec

      if failure = generic_get_service_tools(probe)
        return failure
      end

      if exit_result = enabled.try { |value| generic_service_enable(value, runlevel) }
        return generic_attach_warnings(exit_result)
      end

      if state.nil?
        result = PluginResult.new(
          changed: @gen_changed,
          failed: false,
          key_order: ["name", "changed", "enabled", "state"],
        )
        result.extra["name"] = JSON::Any.new(@generic_name)
        enabled.try { |value| result.extra["enabled"] = JSON::Any.new(value) }
        return generic_attach_warnings(result)
      end

      if p = pattern
        generic_check_ps(p, probe)
      else
        if failure = generic_get_service_status(arguments)
          return generic_attach_warnings(failure)
        end
      end
      if failure = @gen_check_failure
        @gen_check_failure = nil
        return generic_attach_warnings(failure)
      end

      # check_service_changed: a still-unknown running state fails the
      # module, and check mode exits early with the module's tiny
      # {changed, msg: "service state changed"} result before the main
      # result dict is ever populated.
      running = @gen_running
      if running.nil?
        return generic_failure("failed determining service state, possible typo of service name?")
      end
      if !running && {"reloaded", "started"}.includes?(state)
        @gen_svc_change = true
      elsif running && {"reloaded", "stopped"}.includes?(state)
        @gen_svc_change = true
      elsif state == "restarted"
        @gen_svc_change = true
      end
      if @check_mode && @gen_svc_change
        return generic_attach_warnings(PluginResult.new(changed: true, failed: false, msg: "service state changed"))
      end

      rc = 0
      out = ""
      err = ""
      if @gen_svc_change
        action = case state
                 when "started"   then "start"
                 when "stopped"   then "stop"
                 when "restarted" then "restart"
                 else # reloaded
                   running ? "reload" : "start"
                 end
        control = generic_service_control(action, arguments, sleep_for)
        if control.is_a?(PluginResult)
          return generic_attach_warnings(control)
        end
        rc = control[:exit_code]
        out = control[:stdout]
        err = control[:stderr]
      end

      if rc != 0
        if !err.empty? && err.includes?("Job is already running")
          # upstart got confused; real treats this as a successful change
        else
          msg = err.empty? ? out : err
          return generic_failure(msg)
        end
      end

      changed = @gen_changed || @gen_svc_change
      final_state = {"reloaded", "restarted", "started"}.includes?(state) ? "started" : "stopped"
      result = PluginResult.new(
        changed: changed,
        failed: false,
        key_order: ["name", "changed", "enabled", "state"],
      )
      result.extra["name"] = JSON::Any.new(@generic_name)
      enabled.try { |value| result.extra["enabled"] = JSON::Any.new(value) }
      result.extra["state"] = JSON::Any.new(final_state)
      generic_attach_warnings(result)
    end

    @gen_check_failure : PluginResult? = nil

    private def generic_attach_warnings(result : PluginResult) : PluginResult
      warnings = @generic_alias_warnings
      return result if warnings.empty?
      # An uncaught module exception's crash result is rebuilt without the
      # module-init alias warnings AnsibleModule had collected.
      return result if ModuleCrashWording.crash_msg?(result.msg)
      existing = result.extra["warnings"]?.try(&.as_a?)
      merged = existing ? existing.map { |warning| warning.as_s? || warning.to_s } : [] of String
      warnings.each { |warning| merged << warning unless merged.includes?(warning) }
      result.extra["warnings"] = JSON.parse(merged.to_json)
      result
    end

    private def generic_failure(msg : String) : PluginResult
      generic_attach_warnings(PluginResult.new(changed: false, failed: true, msg: msg, include_empty_msg: msg.empty?))
    end

    # Mirrors LinuxService.get_service_tools: systemd, then upstart, then
    # OpenRC, then the SysV init-script chain, with the tool lookup using
    # the module's opt_dirs before $PATH.
    private def generic_get_service_tools(probe : HostProbe) : PluginResult?
      bins = probe.bins
      systemctl = bins["systemctl"]?
      initctl = bins["initctl"]?
      rc_service = bins["rc-service"]?

      if !systemctl.nil? && !systemctl.empty?
        if probe.systemd_managed
          @generic_manager = GenericManager::Systemd
          @gen_svc_cmd = systemctl
          @gen_enable_cmd = systemctl
        end
      end

      if @gen_svc_cmd.nil?
        if !initctl.nil? && !initctl.empty? && probe.upstart_conf
          @generic_manager = GenericManager::Upstart
          @gen_enable_cmd = initctl
          @gen_svc_cmd = initctl
          @gen_upstart_version = detect_upstart_version(initctl)
        elsif !rc_service.nil? && !rc_service.empty?
          @generic_manager = GenericManager::OpenRC
          @gen_svc_cmd = rc_service
          @gen_enable_cmd = bins["rc-update"]?.presence
          return nil
        elsif probe.initscript_generic_file
          @generic_manager = GenericManager::SysV
          @gen_svc_initscript = "/etc/init.d/#{@generic_name}"
          if v = bins["update-rc.d"]?.presence
            @gen_enable_cmd = v
          elsif v = bins["insserv"]?.presence
            @gen_enable_cmd = v
          elsif v = bins["chkconfig"]?.presence
            @gen_enable_cmd = v
          end
        end
      end

      if @gen_enable_cmd.nil?
        return generic_failure("Could not find the requested service #{@generic_name}: host")
      end

      if @gen_svc_cmd.nil? && (service = bins["service"]?.presence)
        @gen_svc_cmd = service
      end
      if @gen_svc_cmd.nil? && @gen_svc_initscript.nil?
        return generic_failure("cannot find 'service' binary or init script for service,  possible typo in service name?, aborting")
      end
      if !initctl.nil? && !initctl.empty?
        @gen_svc_initctl = initctl
      end
      nil
    end

    private def detect_upstart_version(initctl : String) : String
      return "0.0.0" if run_command("#{initctl} version") != nil
      return "0.0.0" unless @rc == 0
      if m = /\(upstart (.*)\)/.match(@out)
        m[1]
      else
        "0.0.0"
      end
    end

    # LinuxService.service_enable. Returns nil when the module continues
    # to the state section, or a terminal PluginResult (check-mode early
    # exit or failure).
    private def generic_service_enable(should_enable : Bool, runlevel : String) : PluginResult? # ameba:disable Metrics/CyclomaticComplexity
      enable_cmd = @gen_enable_cmd
      if enable_cmd.nil?
        return generic_failure("cannot detect command to enable service #{@generic_name}, typo or init system potentially unknown")
      end

      @gen_changed = true
      action : String? = nil

      if enable_cmd.ends_with?("initctl")
        if failure = generic_enable_upstart(should_enable, enable_cmd)
          return failure
        end
        return nil
      elsif enable_cmd.ends_with?("chkconfig")
        action = should_enable ? "on" : "off"
        if failure = gen_run("#{enable_cmd} --list #{@generic_name}", daemonize: false)
          return failure
        end
        if @err.includes?("chkconfig --add #{@generic_name}")
          if failure = gen_run("#{enable_cmd} --add #{@generic_name}", daemonize: false)
            return failure
          end
          if failure = gen_run("#{enable_cmd} --list #{@generic_name}", daemonize: false)
            return failure
          end
        end
        unless @out.includes?(@generic_name)
          return generic_failure("service #{@generic_name} does not support chkconfig")
        end
        if @out.includes?("3:#{action}") && @out.includes?("5:#{action}")
          @gen_changed = false
          return nil
        end
      elsif enable_cmd.ends_with?("systemctl")
        action = should_enable ? "enable" : "disable"
        service_enabled = generic_get_systemd_service_enabled
        if should_enable == service_enabled
          @gen_changed = false
          return nil
        end
      elsif enable_cmd.ends_with?("rc-update")
        action = should_enable ? "add" : "delete"
        if failure = gen_run("#{enable_cmd} show", daemonize: false)
          return failure
        end
        found_line = false
        @out.each_line do |line|
          # Python's `service_name, runlevels = line.split('|')` raises an
          # uncaught ValueError on any line without exactly two fields,
          # which AnsibleModule reports as a module crash.
          parts = line.split('|')
          if parts.size < 2
            return PluginResult.module_crash("not enough values to unpack (expected 2, got #{parts.size})")
          elsif parts.size > 2
            return PluginResult.module_crash("too many values to unpack (expected 2)")
          end
          service_name = parts[0]
          runlevels_part = parts[1]
          next unless service_name.strip == @generic_name
          levels = runlevels_part.split(/\s+/)
          if should_enable && levels.includes?(runlevel)
            @gen_changed = false
          elsif !should_enable && !levels.includes?(runlevel)
            @gen_changed = false
          end
          found_line = true
          break
        end
        if !found_line && !should_enable
          @gen_changed = false
        end
        return nil unless @gen_changed
      elsif enable_cmd.ends_with?("update-rc.d")
        enabled_now = @gen_rc_start_links > 0
        if should_enable != enabled_now
          @gen_changed = true
          if should_enable
            action = "enable"
            if @gen_rc_kill_links == 0 && !@check_mode
              if failure = gen_run("#{enable_cmd} #{@generic_name} defaults", daemonize: false)
                return failure
              end
              if @rc != 0
                return generic_failure(@err.empty? ? @out : @err)
              end
            end
          else
            action = "disable"
          end
          unless @check_mode
            if failure = gen_run("#{enable_cmd} #{@generic_name} #{action}", daemonize: false)
              return failure
            end
            if @rc != 0
              return generic_failure(@err.empty? ? @out : @err)
            end
          end
        else
          @gen_changed = false
        end
        return nil
      elsif enable_cmd.ends_with?("insserv")
        dry = should_enable ? "#{enable_cmd} -n -v #{@generic_name}" : "#{enable_cmd} -n -r -v #{@generic_name}"
        if failure = gen_run(dry, daemonize: false)
          return failure
        end
        @gen_changed = false
        @err.split('\n').each do |line|
          if should_enable && line.includes?("enable service")
            @gen_changed = true
            break
          end
          if !should_enable && line.includes?("remove service")
            @gen_changed = true
            break
          end
        end
        if @check_mode
          return PluginResult.new(changed: @gen_changed, failed: false)
        end
        return nil unless @gen_changed
        if should_enable
          if failure = gen_run("#{enable_cmd} #{@generic_name}", daemonize: false)
            return failure
          end
          if @rc != 0 || !@err.empty?
            return generic_failure("Failed to install service. rc: #{@rc}, out: #{@out}, err: #{@err}")
          end
        else
          if failure = gen_run("#{enable_cmd} -r #{@generic_name}", daemonize: false)
            return failure
          end
          if @rc != 0 || !@err.empty?
            return generic_failure("Failed to remove service. rc: #{@rc}, out: #{@out}, err: #{@err}")
          end
        end
        return nil
      end

      if @check_mode
        return PluginResult.new(changed: @gen_changed, failed: false)
      end

      command = if enable_cmd.ends_with?("rc-update")
                  "#{enable_cmd} #{action} #{@generic_name} #{runlevel}"
                elsif enable_cmd.ends_with?("systemctl")
                  "#{enable_cmd} #{action} #{@generic_unit}"
                else
                  "#{enable_cmd} #{@generic_name} #{action}"
                end
      if failure = gen_run(command, daemonize: false)
        return failure
      end
      if @rc != 0
        if !@err.empty?
          return generic_failure("Error when trying to #{action} #{@generic_name}: rc=#{@rc} #{@err}")
        else
          return generic_failure("Failure for #{action} #{@generic_name}: rc=#{@rc} #{@out}")
        end
      end
      nil
    end

    private def generic_enable_upstart(should_enable : Bool, initctl : String) : PluginResult?
      version = @gen_upstart_version
      new_enough = version_at_least?(version, "0.6.7")
      man_pattern = new_enough ? /^manual\s*$/mi : /^start on manual\s*$/mi
      config_line = new_enough ? "manual\n" : "start on manual\n"
      conf_path = "/etc/init/#{@generic_name}.conf"
      override_path = "/etc/init/#{@generic_name}.override"

      conf_content = remote_read_file(conf_path)
      if man_pattern.matches?(conf_content)
        return generic_failure("manual stanza not supported in a .conf file")
      end

      @gen_changed = false
      override_state = ""
      override_exists = remote_file_exists?(override_path)
      if override_exists
        override_contents = remote_read_file(override_path)
        if should_enable && man_pattern.matches?(override_contents)
          @gen_changed = true
          override_state = override_contents.gsub(man_pattern, "")
        elsif !should_enable && !man_pattern.matches?(override_contents)
          @gen_changed = true
          override_state = "#{override_contents}\n#{config_line}"
        end
      elsif !should_enable
        @gen_changed = true
        override_state = config_line
      end

      if @check_mode
        return PluginResult.new(changed: @gen_changed, failed: false)
      end
      if @gen_changed
        unless remote_write_file(override_path, override_state)
          return generic_failure("Could not modify override file")
        end
      end
      nil
    end

    private def version_at_least?(version : String, required : String) : Bool
      a = version.split('.').map { |part| part.to_i? || 0 }
      b = required.split('.').map { |part| part.to_i? || 0 }
      max = [a.size, b.size].max
      max.times do |i|
        av = a[i]? || 0
        bv = b[i]? || 0
        return true if av > bv
        return false if av < bv
      end
      true
    end

    private def remote_file_exists?(path : String) : Bool
      remote_exec("test -e #{shell_single_quote(path)}")[:exit_code] == 0
    end

    private def remote_read_file(path : String) : String
      remote_exec("cat #{shell_single_quote(path)}")[:stdout].to_s
    end

    private def remote_write_file(path : String, content : String) : Bool
      encoded = Base64.strict_encode(content)
      result = remote_exec("printf '%s' #{shell_single_quote(encoded)} | base64 -d > #{shell_single_quote(path)}")
      result[:exit_code] == 0
    end

    private def generic_get_systemd_service_enabled : Bool
      enable_cmd = @gen_enable_cmd || return false
      return false if gen_run("#{enable_cmd} is-enabled #{@generic_unit}", daemonize: false)
      if @rc == 0
        return true
      end
      if @out.starts_with?("disabled")
        return false
      end
      if @gen_initscript_exec
        return @gen_rc_start_links > 0
      end
      false
    end

    private def generic_get_service_status(arguments : String) : PluginResult?
      svc_cmd = @gen_svc_cmd
      if svc_cmd && svc_cmd.ends_with?("systemctl")
        return generic_get_systemd_service_status
      end

      @gen_action = "status"
      control = generic_service_control("status", arguments, nil)
      return control if control.is_a?(PluginResult)
      rc = control[:exit_code]
      status_stdout = control[:stdout]

      if (initctl = @gen_svc_initctl) && @gen_running.nil?
        if failure = gen_run("#{initctl} status #{@generic_name} #{arguments}", daemonize: false)
          return failure
        end
        if @out.includes?("stop/waiting")
          @gen_running = false
        elsif @out.includes?("start/running")
          @gen_running = true
        end
      end

      if (sc = @gen_svc_cmd) && sc.ends_with?("rc-service") && @gen_running.nil?
        if failure = gen_run("#{sc} #{@generic_name} status", daemonize: false)
          return failure
        end
        @gen_running = @out.includes?("started")
        @gen_crashed = @err.includes?("crashed")
      end

      if @gen_running.nil? && {1, 2, 3, 4, 69}.includes?(rc)
        @gen_running = false
      end

      if @gen_running.nil? && status_stdout.count('\n') <= 1
        cleanout = status_stdout.downcase.gsub(@generic_name.downcase, "")
        if cleanout.includes?("stop")
          @gen_running = false
        elsif cleanout.includes?("run")
          @gen_running = !cleanout.includes?("not ")
        elsif cleanout.includes?("start") && !cleanout.includes?("not ")
          @gen_running = true
        elsif cleanout.includes?("could not access pid file")
          @gen_running = false
        elsif cleanout.includes?("is dead and pid file exists")
          @gen_running = false
        elsif cleanout.includes?("dead but subsys locked")
          @gen_running = false
        elsif cleanout.includes?("dead but pid file exists")
          @gen_running = false
        end
      end

      if @gen_running.nil? && rc == 0
        @gen_running = true
      end

      if @gen_running.nil? && @generic_name == "iptables" && status_stdout.includes?("ACCEPT")
        @gen_running = true
      end
      nil
    end

    private def generic_get_systemd_service_status : PluginResult?
      enable_cmd = @gen_enable_cmd
      unless enable_cmd
        return generic_failure("cannot detect command to enable service #{@generic_name}, typo or init system potentially unknown")
      end
      if failure = gen_run("#{enable_cmd} show '#{@generic_unit}'", daemonize: false)
        return failure
      end
      if @rc != 0
        return generic_failure("failure #{@rc} running systemctl show for #{python_repr_string(@generic_unit)}: #{@err}")
      end
      if @out.includes?("LoadState=not-found")
        return generic_failure("systemd could not find the requested service \"#{python_repr_string(@generic_unit)}\": #{@err}")
      end
      status = parse_generic_systemd_show(@out)
      active = status["ActiveState"]?
      if active == "active"
        @gen_running = true
        @gen_crashed = false
      elsif active == "failed"
        @gen_running = false
        @gen_crashed = true
      elsif active.nil?
        return generic_failure("No ActiveState value in systemctl show output for #{python_repr_string(@generic_unit)}")
      else
        @gen_running = false
        @gen_crashed = false
      end
      nil
    end

    # modules/service.py's own get_systemd_status_dict parser (distinct
    # from systemd_service.py's parse_systemctl_show).
    private def parse_generic_systemd_show(text : String) : Hash(String, String)
      key : String? = nil
      value_buffer = [] of String
      status = Hash(String, String).new
      text.split('\n').each do |line|
        if line.includes?('=')
          if key.nil?
            k, value = line.split('=', 2)
            if value.lstrip.starts_with?('{')
              if value.rstrip.ends_with?('}')
                status[k] = value
                key = nil
              else
                value_buffer = [value]
                key = k
              end
            else
              status[k] = value
              key = nil
            end
          else
            if line.rstrip.ends_with?('}')
              if current_key = key
                status[current_key] = value_buffer.join('\n')
              end
              key = nil
            else
              value_buffer << line
            end
          end
        else
          value_buffer << line
        end
      end
      status
    end

    @gen_action = ""

    # LinuxService.service_control.
    private def generic_service_control(action : String, arguments : String, sleep_for : Int32?) : NamedTuple(exit_code: Int32, stdout: String, stderr: String) | PluginResult
      svc_cmd = ""
      args = arguments
      if sc = @gen_svc_cmd
        if !sc.ends_with?("systemctl")
          if sc.ends_with?("initctl")
            svc_cmd = sc
            args = "#{@generic_name} #{args}"
          else
            svc_cmd = "#{sc} #{@generic_name}"
          end
        else
          svc_cmd = sc
          args = "#{@generic_unit} #{args}"
        end
      elsif @gen_svc_cmd.nil? && (script = @gen_svc_initscript)
        svc_cmd = script
      end

      if (sc = @gen_svc_cmd) && sc.ends_with?("rc-service") && action == "start" && @gen_crashed
        if failure = gen_run("#{svc_cmd} zap", daemonize: true)
          return failure
        end
      end

      if action != "restart"
        command = svc_cmd != "" ? "#{svc_cmd} #{action} #{args}" : "#{action} #{@generic_name} #{args}"
        if failure = gen_run(command, daemonize: true)
          return failure
        end
        return {exit_code: @rc, stdout: @out, stderr: @err}
      elsif (sc = @gen_svc_cmd) && sc.ends_with?("rc-service")
        if failure = gen_run("#{svc_cmd} #{action} #{args}", daemonize: true)
          return failure
        end
        return {exit_code: @rc, stdout: @out, stderr: @err}
      else
        stop_cmd = svc_cmd != "" ? "#{svc_cmd} stop #{args}" : "stop #{@generic_name} #{args}"
        if failure = gen_run(stop_cmd, daemonize: true)
          return failure
        end
        rc1, out1, err1 = @rc, @out, @err
        if sf = sleep_for
          if sf < 0
            return PluginResult.module_crash("sleep length must be non-negative")
          end
          sleep(sf.seconds) if sf > 0
        end
        start_cmd = svc_cmd != "" ? "#{svc_cmd} start #{args}" : "start #{@generic_name} #{args}"
        if failure = gen_run(start_cmd, daemonize: true)
          return failure
        end
        rc2, out2, err2 = @rc, @out, @err
        if rc1 != 0 && rc2 == 0
          return {exit_code: rc2, stdout: out2, stderr: err2}
        end
        return {exit_code: rc1 + rc2, stdout: out1 + out2, stderr: err1 + err2}
      end
    end

    private def generic_check_ps(pattern : String, probe : HostProbe) : Nil
      psbin = find_required_binary("ps")
      if psbin.nil?
        @gen_check_failure = generic_failure(PluginHelpers::GetBinPath.missing_executable_error("ps", @bin_searched_paths))
        return
      end
      if failure = gen_run("#{psbin} auxww", daemonize: false)
        @gen_check_failure = failure
        return
      end
      if @rc == 0
        @gen_running = false
        @out.split('\n').each do |line|
          if line.includes?(pattern) && !line.includes?("pattern=")
            @gen_running = true
            break
          end
        end
      end
    end

    # The generic module's execute_command: daemonized calls use the
    # service module's own env/locale-light fork path; others go through
    # AnsibleModule.run_command (shared shlex/expand implementation).
    private def gen_run(cmd : String, daemonize : Bool) : PluginResult?
      if daemonize
        daemonize_run(cmd)
        nil
      else
        run_command(cmd)
      end
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ServicePlugin.new(config)
plugin.run
