#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/service_mgr_fact"
require "../src/krikri/plugin_helpers/systemd_enabled_state"
require "../src/krikri/plugin_helpers/systemd_glob_pattern"

module Krikri
  # Service Plugin - Manage system services
  #
  # Parameters:
  #   name (required): Service name
  #   state (optional): started, stopped, restarted, reloaded
  #   enabled (optional): yes/no - enable on boot
  #   use (optional): force a service manager (systemd/sysvinit/service/
  #                   openrc/auto) instead of auto-detecting
  #   runlevel (optional): OpenRC runlevel for enable/disable (default:
  #                        "default") - Ansible's own param
  #   arguments (optional): extra command-line arguments appended to the
  #                         init system's stop/start/restart/status command
  #                         (SysV and OpenRC forms, per Ansible's
  #                         LinuxService.service_control). Under systemd
  #                         it is IGNORED with Ansible's exact warning.
  #   sleep (optional): seconds between the stop and start halves of a
  #                     SysV restart (Ansible sleeps in-process;
  #                     this engine shells out to `sleep`). Under systemd
  #                     it is IGNORED with Ansible's exact warning.
  #   pattern (optional): accepted but NOT implemented by this engine's
  #                       SysV/OpenRC paths (Ansible only applies it
  #                       in a ps-output fallback used when an init script
  #                       has no usable status). Under systemd it is
  #                       IGNORED with Ansible's exact warning.
  #   check_mode (optional): Dry-run mode
  #
  # Examples:
  #   service:
  #     name: nginx
  #     state: started
  #     enabled: yes
  #
  # Init-system detection: Ansible's `service:` is a WRAPPER, not a
  # systemd module. Its action plugin dispatches on the
  # `ansible_service_mgr` fact (or an explicit `use:`), and when that
  # doesn't name a loadable module it falls through to the generic
  # `service` module, which detects the init system itself and drives
  # SysV init scripts / OpenRC / upstart instead. This plugin previously
  # ran `systemctl` unconditionally, so on any host where systemd is not
  # PID 1 every `service:` task failed with systemctl's own "System has
  # not been booted with systemd as init system (PID 1). Can't operate."
  # where Ansible succeeded via `service <name> start`. Found while
  # confirming the 0.9.726 fixes in a container (no init at all): both
  # engines were expected to agree and only krikri failed.
  class ServicePlugin < BasePlugin
    # ansible.builtin.service's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.service). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[enabled]
    end

    # Every bool option here defaults to None in Ansible's argspec, so an
    # explicit null skips type validation there (see
    # BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[enabled]
    end

    property? check_mode : Bool

    # Which init system drives this service. Mirrors the branches of
    # Ansible's `LinuxService.get_service_tools`, in its order.
    enum Manager
      Systemd
      Upstart
      OpenRC
      SysV
    end

    # Binaries Ansible looks for, and the extra directories it
    # searches beyond `$PATH` (`get_bin_path`'s `opt_dirs`) - `/sbin` and
    # `/usr/sbin` are routinely absent from a non-login shell's PATH,
    # which is exactly where `service`/`update-rc.d` live.
    TOOL_BINARIES  = %w[service chkconfig update-rc.d rc-service rc-update initctl systemctl insserv]
    EXTRA_BIN_DIRS = %w[/sbin /usr/sbin /bin /usr/bin]

    # Ansible's service ACTION plugin
    # defines UNUSED_PARAMS['systemd'] = ['pattern', 'runlevel', 'sleep',
    # 'arguments', 'args']: documented `service:` options the systemd module
    # has no use for. When the resolved service-manager module is systemd,
    # the action plugin strips each one present in the task args and emits a
    # controller warning per param - `Ignoring "<param>" as it is not used in
    # "systemd"` - then runs the systemd module WITHOUT them. Live-verified
    # against ansible-core 2.19.4 on this (systemd) machine:
    #   service: {name: cron, state: started, arguments: "--test-arg",
    #             sleep: 5, pattern: "cron"}
    # succeeds normally and carries warnings for all three in exactly that
    # pattern/runlevel/sleep/arguments order. `args` is deliberately absent
    # here: it is a task-level keyword the parser merges into the module
    # params before this plugin ever sees it, so it can never appear as a
    # param key the way it can't in Ansible's action plugin either.
    SYSTEMD_UNUSED_PARAMS = %w[pattern runlevel sleep arguments]

    @tools = Hash(String, String).new
    @manager : Manager = Manager::Systemd
    @svc_cmd : String? = nil
    @enable_cmd : String? = nil
    @svc_initscript : String? = nil
    @rc_start_links = 0
    @rc_kill_links = 0
    @systemd_load_state = ""
    @systemd_active_state = ""
    @probe_service_mgr = ""
    # The full `systemctl show <name>` property dict - Ansible's
    # service ACTION plugin dispatches to the systemd module on a
    # systemd host, and that module's registered result carries the
    # whole status dict (name, changed, status, [enabled], state).
    @systemd_status = Hash(String, String).new
    # The registered result's `enabled` (bool, only when the enabled:
    # param was given) and `state` (the requested state, with
    # restarted/reloaded settling on "started" - the systemd module's
    # own values), populated on the systemd path only.
    @result_enabled : Bool? = nil
    @result_state : String? = nil
    # The systemd module's "is actually an init script" warn text, set
    # on the systemd dispatch path when the unit resolves only as a SysV
    # init script (see #use_systemd) and attached to every result -
    # module.warn() precedes whatever exit_json/fail_json the module
    # takes, so it rides failures too.
    @systemd_init_script_warning : String? = nil
    # True when `use: service` named Ansible's generic service module and
    # that module's own detection landed on systemd. The result then keeps
    # the generic module's shape (no `status` dict, no UNUSED_PARAMS
    # warnings) instead of the systemd module's - the action plugin
    # dispatched to `service`, not `systemd`.
    @generic_service_module = false
    # True when the resolved module is `ansible.legacy.sysvinit` - the
    # ansible_service_mgr fact value "sysvinit" or an explicit
    # `use: sysvinit`. That module's result shape (name/changed/status,
    # never the generic module's name/enabled/state/changed) and its
    # wording are its own, so #execute routes to #run_sysvinit_module.
    @sysvinit_module = false

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    # Which params of #SYSTEMD_UNUSED_PARAMS were actually given, with
    # Ansible's exact warning text per param, in its own UNUSED_PARAMS list
    # order. Emitted whenever the resolved manager is systemd - both
    # auto-detected and `use: systemd` - because that is exactly when
    # Ansible's action plugin resolves the module name to "systemd" and
    # strips them. (An unresolvable `use:` value is this engine's auto-detect
    # fallback, so it warns too; Ansible would fall back to the generic
    # service module there, an obscure edge not worth the divergence risk.)
    private def systemd_unused_param_warnings : Array(String)?
      return nil unless @manager == Manager::Systemd
      # `use: service` runs the generic service module even when it detects
      # systemd itself; arguments/pattern/sleep/runlevel are real options
      # there (the action plugin only strips them for the systemd MODULE's
      # UNUSED_PARAMS), so warning about them would invent output Ansible
      # never prints. Live-verified against ansible-core 2.19.11 on this
      # systemd host: `service: {name: systemd-journald, state: started,
      # enabled: true, arguments: --test-arg, sleep: 5, pattern: journal,
      # use: service}` succeeds with no warnings.
      return nil if @generic_service_module

      warnings = SYSTEMD_UNUSED_PARAMS.compact_map do |param|
        next nil unless @params.has_key?(param)
        "Ignoring \"#{param}\" as it is not used in \"systemd\""
      end
      warnings.empty? ? nil : warnings
    end

    # Attaches the systemd-path warnings to a result using the same
    # extra["warnings"] convention command.cr's executable: warning uses:
    # the action plugin's "Ignoring ..." texts (emitted BEFORE the module
    # runs, so they surface on failure results too - a systemd unit that
    # doesn't exist still carries the warning alongside "Could not find
    # the requested service") and the module's own init-script warn, which
    # real prints at result-display time - after the controller-side ones.
    private def with_systemd_warnings(result : PluginResult) : PluginResult
      warnings = systemd_unused_param_warnings || [] of String
      if warning = @systemd_init_script_warning
        warnings = warnings + [warning]
      end
      result.extra["warnings"] = JSON.parse(warnings.to_json) unless warnings.empty?
      result
    end

    # Ansible appends `arguments:` verbatim after the action for both
    # its SysV (`service <name> <action> <arguments>`, or the init script
    # directly) and OpenRC (`rc-service <name> <action> <arguments>`)
    # command forms - including for the status probe, which goes through
    # the same service_control() there.
    private def init_arguments_suffix : String
      arguments = @params["arguments"]?.to_s
      arguments.empty? ? "" : " #{arguments}"
    end

    def execute : PluginResult
      validate_bool_params!
      # Validate required parameters
      name = @params["name"]?
      unless name
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: name"
        )
      end

      state = @params["state"]?
      enabled = @params["enabled"]?

      # Must have at least one action
      unless state || enabled
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Must specify 'state' or 'enabled'"
        )
      end

      if state && !{"started", "stopped", "restarted", "reloaded"}.includes?(state)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Invalid state: #{state}. Must be started, stopped, restarted, or reloaded"
        )
      end

      if error = detect_service_tools(name)
        return with_systemd_warnings(PluginResult.new(changed: false, failed: true, msg: error))
      end

      if @sysvinit_module
        return run_sysvinit_module(name, state, enabled)
      end

      changed = false

      # Handle enabled/disabled
      if enabled
        result = set_enabled(name, true?(enabled))
        if failure = result[:failure]
          return with_systemd_warnings(failure)
        end
        changed ||= result[:changed]
        # Ansible's systemd module reports the unit's NEW enabled state in
        # result['enabled'] - which is always the requested value (the
        # unchanged case is exactly the case where the old state already
        # equals it).
        @result_enabled = true?(enabled) if @manager == Manager::Systemd
      end

      # Handle state
      if state
        result = set_state(name, state)
        if failure = result[:failure]
          return with_systemd_warnings(failure)
        end
        changed ||= result[:changed]
        # Ansible's systemd module echoes the requested state, except that
        # its restarted/reloaded branch settles result['state'] on
        # "started" (both actions leave the unit running).
        if @manager == Manager::Systemd
          @result_state = {"restarted", "reloaded"}.includes?(state) ? "started" : state
        end
      end

      if generic_service_module?
        return with_systemd_warnings(generic_service_result(name, changed))
      end

      if @manager == Manager::Systemd
        # Ansible 2.19.11's registered `service` result on a systemd host IS
        # the systemd module's result (the action plugin dispatches to
        # it): name, changed, status, [enabled], state, failed - and NO
        # msg key at all (round994002 virt_net_helper_service /
        # round994003 firewalld_helper_service, live-verified via
        # {{ r | to_json }}). enabled appears only when the enabled:
        # param was given, with the systemd module's value semantics:
        # the unit's NEW enabled state (== the requested value, whatever
        # the previous state was). state carries the requested value,
        # except restarted/reloaded settle on "started" (the systemd
        # module's own `result['state'] = 'started'` for its restart/
        # reload branch). The krikri-only human msg texts are dropped
        # here to keep the registered shape byte-identical with Ansible's.
        result = PluginResult.new(
          changed: changed,
          failed: false,
          name: name,
          status: @systemd_status,
          key_order: ["name", "changed", "status", "enabled", "state"],
        )
        result.extra["enabled"] = JSON.parse(@result_enabled.to_json) unless @result_enabled.nil?
        result.extra["state"] = JSON.parse(@result_state.to_json) unless @result_state.nil?
        return with_systemd_warnings(result)
      end

      with_systemd_warnings(generic_service_result(name, changed))
    end

    # Whether the resolved module is the GENERIC `service` module: an
    # explicit `use: service`, or any manager the fact resolved to
    # something other than systemd/sysvinit (whose own modules are
    # handled above). Its exit_json shape is the same whatever init
    # system its own detection landed on.
    private def generic_service_module? : Bool
      return true if @generic_service_module
      @manager != Manager::Systemd
    end

    # The generic `service` module's own exit_json: name first, then
    # [enabled], [state] and changed. No status dict, no msg. `enabled`
    # is the REQUESTED value (the module echoes module.params['enabled']
    # on both exits); `state` is the settled one - 'started' for
    # started/reloaded/restarted, 'stopped' for anything else, and only
    # when a state: was given at all.
    private def generic_service_result(name : String, changed : Bool) : PluginResult
      result = PluginResult.new(
        changed: changed,
        failed: false,
        name: name,
        key_order: ["name", "changed", "enabled", "state"],
      )
      if enabled = @params["enabled"]?
        result.extra["enabled"] = JSON::Any.new(true?(enabled))
      end
      if state = @params["state"]?
        result.extra["state"] = JSON::Any.new({"reloaded", "restarted", "started"}.includes?(state) ? "started" : "stopped")
      end
      result
    end

    # ------------------------------------------------------------------
    # modules/sysvinit.py - the result shape the fact `sysvinit` (or an
    # explicit `use: sysvinit`) resolves to. Same commands and ordering
    # as #use_sysv's chain, but the module's own status dict, wording and
    # change accounting: name/changed/status, with a status entry for
    # `enabled` (always) plus one for the raw state: string, each holding
    # the changed flag and - once a command actually ran - its
    # rc/stdout/stderr triple.
    # ------------------------------------------------------------------

    private def run_sysvinit_module(name : String, state : String?, enabled : String?) : PluginResult
      warnings = [] of String
      is_started = sysvinit_started?(name, warnings)
      status_enabled = sysvinit_status_entry
      changed = false

      run_enabled = enabled.nil? ? nil : true?(enabled)
      unless run_enabled.nil?
        if run_enabled != (@rc_start_links > 0)
          changed = true
          status_enabled["changed"] = JSON::Any.new(true)
        end
        if !@check_mode && status_enabled["changed"].as_bool
          command =
            if run_enabled
              if updatercd = @tools["update-rc.d"]?
                "#{updatercd} #{name} defaults"
              elsif chkconfig = @tools["chkconfig"]?
                "#{chkconfig} #{name} on"
              end
            else
              if updatercd = @tools["update-rc.d"]?
                "#{updatercd} #{name} disable"
              elsif chkconfig = @tools["chkconfig"]?
                "#{chkconfig} #{name} off"
              end
            end
          if command
            output = remote_exec(command)
            status_enabled["rc"] = JSON::Any.new(output[:exit_code].to_i64)
            status_enabled["stdout"] = JSON::Any.new(output[:stdout].to_s)
            status_enabled["stderr"] = JSON::Any.new(output[:stderr].to_s)
            if output[:stderr].to_s.includes?("illegal runlevel specified")
              result = PluginResult.new(
                changed: changed,
                failed: true,
                msg: "Illegal runlevel specified for enable operation on service #{name}",
                name: name,
                key_order: ["msg", "name", "changed", "status", "failed"]
              )
              result.extra["status"] = JSON::Any.new({"enabled" => JSON::Any.new(status_enabled)})
              result.extra["warnings"] = JSON.parse(warnings.to_json) unless warnings.empty?
              return result
            end
          end
        end
      end

      status_state = sysvinit_status_entry
      if state
        action = state.downcase.sub(/p?ed$/, "")
        if action == "restart"
          changed = true
          status_state["changed"] = JSON::Any.new(true)
          unless @check_mode
            {"stop", "start"}.each do |verb|
              if failure = sysvinit_runme(verb, action, name, warnings)
                return failure
              end
              sleep_for = @params["sleep"]?.try(&.to_i?) || 1
              remote_exec("sleep #{sleep_for}") if sleep_for > 0
            end
            status_state["rc"] = JSON::Any.new(@sysvinit_rc.to_i64)
            status_state["stdout"] = JSON::Any.new(@sysvinit_stdout)
            status_state["stderr"] = JSON::Any.new(@sysvinit_stderr)
          end
        elsif is_started != (action == "start")
          changed = true
          status_state["changed"] = JSON::Any.new(true)
          unless @check_mode
            if failure = sysvinit_runme(action, action, name, warnings)
              return failure
            end
            status_state["rc"] = JSON::Any.new(@sysvinit_rc.to_i64)
            status_state["stdout"] = JSON::Any.new(@sysvinit_stdout)
            status_state["stderr"] = JSON::Any.new(@sysvinit_stderr)
          end
        elsif is_started == (action == "stop")
          changed = true
          status_state["changed"] = JSON::Any.new(true)
          unless @check_mode
            if failure = sysvinit_runme(action, action, name, warnings)
              return failure
            end
            status_state["rc"] = JSON::Any.new(@sysvinit_rc.to_i64)
            status_state["stdout"] = JSON::Any.new(@sysvinit_stdout)
            status_state["stderr"] = JSON::Any.new(@sysvinit_stderr)
          end
        end
      end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        name: name,
        key_order: ["name", "changed", "status", "warnings"]
      )
      result.extra["status"] = sysvinit_status_json(state || "null", status_enabled, status_state)
      result.extra["warnings"] = JSON.parse(warnings.to_json) unless warnings.empty?
      result
    end

    @sysvinit_rc = 0
    @sysvinit_stdout = ""
    @sysvinit_stderr = ""

    # sysvinit.py's runme closure: one init-system verb with the task's
    # arguments, failing the module on a non-zero rc with the triple in
    # the result. The command itself comes from #run_sysv - the same
    # `service <name> <verb>` / init-script pair real resolves, so a host
    # whose `service` binary exists runs exactly what the generic module
    # runs there too.
    private def sysvinit_runme(verb : String, action : String, name : String, warnings : Array(String)) : PluginResult?
      output = run_sysv(name, verb)
      @sysvinit_rc = output[:exit_code]
      @sysvinit_stdout = output[:stdout].to_s
      @sysvinit_stderr = output[:stderr].to_s
      return nil if @sysvinit_rc == 0

      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "Failed to #{action} service: #{name}",
        key_order: ["rc", "stdout", "stderr", "failed", "msg", "stdout_lines", "stderr_lines", "changed", "exception"]
      )
      result.extra["rc"] = JSON::Any.new(@sysvinit_rc.to_i64)
      result.extra["stdout"] = JSON::Any.new(@sysvinit_stdout)
      result.extra["stderr"] = JSON::Any.new(@sysvinit_stderr)
      result.extra["warnings"] = JSON.parse(warnings.to_json) unless warnings.empty?
      result
    end

    # sysvinit.py's status heuristics, which are NOT the generic
    # module's: its own stopped/started keyword lists, then the "bad"
    # LSB return codes, then a rc==0 guess. An undecidable status warns
    # ("Unable to determine if service is up, assuming it is down") and
    # counts as stopped.
    private def sysvinit_started?(name : String, warnings : Array(String)) : Bool
      is_started = false
      worked = false
      output = if service_cmd = @svc_cmd
                 remote_exec("#{service_cmd} #{name} status")
               else
                 remote_exec("#{@svc_initscript} status")
               end
      rc = output[:exit_code]
      out = output[:stdout].to_s

      if name == "iptables" && out.includes?("ACCEPT")
        worked = true
        is_started = true
      end

      if !worked && out.count('\n') <= 1
        cleanout = out.downcase.gsub(name.downcase, "")
        {"stop", "is dead ", "dead but ", "could not access pid file", "inactive"}.each do |stopped|
          if cleanout.includes?(stopped)
            worked = true
            break
          end
        end
        unless worked
          {"run", "start", "active"}.each do |started_status|
            if cleanout.includes?(started_status) && !cleanout.includes?("not ")
              is_started = true
              worked = true
              break
            end
          end
        end
      end

      worked = true if !worked && {1, 2, 3, 4, 69}.includes?(rc)
      if !worked && rc == 0
        is_started = true
        worked = true
      end

      warnings << "Unable to determine if service is up, assuming it is down" unless worked
      is_started
    end

    private def sysvinit_status_entry : Hash(String, JSON::Any)
      entry = Hash(String, JSON::Any).new
      entry["changed"] = JSON::Any.new(false)
      entry["rc"] = JSON::Any.new(nil)
      entry["stdout"] = JSON::Any.new(nil)
      entry["stderr"] = JSON::Any.new(nil)
      entry
    end

    # result['status']: `enabled` first, then the RAW state string as the
    # key - Python's setdefault(module.params['state'], {}) runs before
    # the state action is gated on, so a stateless enabled:-only task
    # carries a `null` entry too.
    private def sysvinit_status_json(key : String, enabled_entry : Hash(String, JSON::Any), state_entry : Hash(String, JSON::Any)) : JSON::Any
      outer = Hash(String, JSON::Any).new
      outer["enabled"] = JSON::Any.new(enabled_entry)
      outer[key] = JSON::Any.new(state_entry)
      JSON::Any.new(outer)
    end

    # ------------------------------------------------------------------
    # Detection
    # ------------------------------------------------------------------

    # Populates @manager/@svc_cmd/@enable_cmd/@svc_initscript, following
    # Ansible's `LinuxService.get_service_tools`. Returns an error
    # message when no usable tooling exists, nil otherwise.
    #
    # One round trip: everything the Python module reads via os.path/
    # get_bin_path is gathered by a single probe script instead, because
    # this plugin talks to the host through #remote_exec rather than
    # touching the filesystem directly (it runs controller-side for a
    # local connection, and is uploaded and run on the target otherwise -
    # in both cases only #remote_exec is guaranteed to reach the host
    # whose services these are).
    private def detect_service_tools(name : String) : String?
      probe = probe_output(name)

      probe.each_line do |line|
        key, _, value = line.strip.partition('=')
        case key
        when .starts_with?("bin:")
          @tools[key.lchop("bin:")] = value unless value.empty?
        when "initscript"
          @svc_initscript = value unless value.empty?
        when "service_mgr"
          @probe_service_mgr = value unless value.empty?
        when "rc_start_links"
          @rc_start_links = value.to_i? || 0
        when "rc_kill_links"
          @rc_kill_links = value.to_i? || 0
        end
      end

      systemd = probe.includes?("systemd_managed=yes")
      upstart_conf = probe.includes?("upstart_conf=yes")

      # `use:` - Ansible's own escape hatch, handled in its action
      # plugin (which strips the param before the module ever sees it).
      # "auto" is the default and means detect; anything else pins the
      # manager, so a role that knows better than the probe still wins.
      use_param = @params["use"]?.try(&.downcase)
      case use_param
      when "systemd"
        return use_systemd(name)
      when "sysvinit"
        # Ansible's action plugin resolves `use` to a MODULE name, and
        # sysvinit is one of the builtin service-manager modules - the
        # sysvinit module runs, with its own result shape (#run_sysvinit_module).
        @sysvinit_module = true
        return use_sysv(name)
      when "service"
        # `use: service` names Ansible's GENERIC service module, not the
        # sysvinit one, and that module runs is_systemd_managed() FIRST.
        # An explicit `use:` beats the ansible_service_mgr fact, so the
        # fact is deliberately not consulted here. Mapping "service" onto
        # the SysV-only chain (init script + update-rc.d/insserv/chkconfig)
        # failed on systemd hosts with fail_if_missing's "Could not find
        # the requested service <name>: host" for any unit without an
        # /etc/init.d script (datadog.dd.agent's "Ensure datadog-agent is
        # running", #1157).
        @generic_service_module = true
        return use_detected_service(name, systemd, upstart_conf)
      when "openrc"
        return use_openrc
      when "upstart"
        return use_upstart
      end

      # Ansible's service ACTION plugin dispatches on the
      # ansible_service_mgr fact: `systemd` runs the systemd module,
      # every other value (including ones that name no module at all -
      # a container whose PID 1 is, say, "sleep" becomes the fact value
      # "sleep") falls back to the generic service module, whose own
      # detection is the chain below. The fact collector's chain -
      # reproduced in the probe and in FactsGatherer - has a branch
      # this engine ignored for years: when PID 1 is unidentifiable
      # (a shell, or "init"), it checks systemctl presence + canaries,
      # then whether /sbin/init is a symlink to systemd
      # (is_systemd_managed_offline) - so a container with systemd
      # INSTALLED but not running reports "systemd". Ansible then
      # runs the systemd module, whose systemctl calls fail on a host
      # with no running init, and honestly reports "Service is in
      # unknown state". This plugin used to skip the fact entirely and
      # auto-detect via canaries only, landing on the SysV path and
      # "starting" the service by driving its init script directly - a
      # changed: true success where Ansible failed. Found via an
      # ad-hoc CLI comparison sweep against Ansible, 2026-09-13.
      fact_mgr = @vars["ansible_service_mgr"]?.try(&.as_s?) || @probe_service_mgr
      if PluginHelpers::ServiceMgrFact.runs_systemd_module?(use_param, fact_mgr)
        return use_systemd(name)
      end
      # `sysvinit` names a module too (ansible.builtin.sysvinit), so the
      # fact routes to that module rather than to the generic service
      # module's own SysV chain. A fact naming no module at all - a
      # container whose PID 1 is "sleep", "openwrt_init" (whose module
      # ansible-core no longer ships), "dinit", ... - falls through to
      # the generic service module below, which is where the action
      # plugin's has_plugin() check lands.
      @sysvinit_module = sysvinit_module_fact?(use_param, fact_mgr)

      use_detected_service(name, systemd, upstart_conf)
    end

    # The sysvinit arm of the service action plugin's fact routing: an
    # absent/auto `use:` plus the fact value "sysvinit" resolves the
    # module name `sysvinit`, and ServiceMgrFact's own runs_systemd_module?
    # predicate covers only the systemd module.
    private def sysvinit_module_fact?(use_param : String?, fact_mgr : String?) : Bool
      return false unless use_param.nil? || use_param.empty? || use_param.downcase == "auto"
      fact_mgr == "sysvinit"
    end

    # Ansible's generic `service` module's own detection chain
    # (LinuxService.get_service_tools), in its order: systemd first when
    # systemctl exists AND is_systemd_managed() agrees, then upstart (an
    # initctl + /etc/init/<name>.conf pair), then OpenRC (any rc-service),
    # then the SysV init-script chain. The auto path takes this same chain
    # for every ansible_service_mgr fact value other than systemd (that is
    # where Ansible's action plugin lands on the generic service module),
    # so the fact-less use: service path and the auto path share it.
    private def use_detected_service(name : String, systemd : Bool, upstart_conf : Bool) : String?
      if systemd && @tools["systemctl"]?
        use_systemd(name)
      elsif upstart_conf && @tools["initctl"]?
        use_upstart
      elsif @tools["rc-service"]?
        use_openrc
      else
        use_sysv(name)
      end
    end

    # Ansible's `systemd` module reads the unit's status ONCE at the
    # top of the run and reuses it for both the enabled: and state:
    # decisions, so this does the same - one `systemctl show` instead of
    # one per branch.
    private def use_systemd(name : String) : String?
      # The service action plugin dispatches to the systemd module on a
      # systemd host, and that module rejects glob metacharacters in the
      # unit name before any daemon-reload or systemctl probe.
      if glob_msg = SystemdGlobPattern.rejection_message(name)
        return glob_msg
      end

      @manager = Manager::Systemd
      cmd = @tools["systemctl"]? || "systemctl"
      @svc_cmd = cmd
      @enable_cmd = cmd

      # Ansible's service action plugin dispatches to the systemd module,
      # whose run() performs daemon-reload BEFORE its first `systemctl
      # show` and any enable/start - so a stale unit file's "Run
      # 'systemctl daemon-reload'" warning is absorbed by the reload
      # call itself instead of riding along on the start/stop stderr and
      # polluting the "Unable to start service ..." failure message
      # (evrardjp.keepalived round). Never sets changed - same reasoning
      # as plugins/systemd.cr: Ansible has no notion of daemon-reload
      # "changedness".
      if true?(@params["daemon_reload"]? || @params["daemon-reload"]?) && !@check_mode
        reload_result = remote_exec("#{cmd} daemon-reload")
        if reload_result[:exit_code] != 0
          return "failure #{reload_result[:exit_code]} during daemon-reload: #{reload_result[:stderr]}"
        end
      end

      # One full `systemctl show` - Ansible's systemd module reads
      # the whole property dict once (its `result['status']`), and this
      # plugin reuses the same output for both the enabled:/state:
      # decisions (LoadState/ActiveState) and the registered status dict.
      # stderr is kept rather than silenced: the generic service
      # module's own not-found message formats it in (see
      # #missing_unit_message), so dropping it would shorten the message
      # Ansible prints.
      show = remote_exec("#{cmd} show #{shell_single_quote(name)}")
      show[:stdout].to_s.each_line do |line|
        key, sep, value = line.partition('=')
        next unless sep == "="
        @systemd_status[key] = value
        case key
        when "LoadState"   then @systemd_load_state = value.strip
        when "ActiveState" then @systemd_active_state = value.strip
        end
      end

      # A unit that neither systemd nor /etc/init.d knows about is
      # reported by name rather than left to whatever systemctl says
      # about the missing unit - the systemd module through its own copy
      # of fail_if_missing ("Could not find the requested service nope:
      # host"), the generic service module through its own message (see
      # #missing_unit_message, issue #1159).
      is_systemd_unit = !@systemd_load_state.empty? && @systemd_load_state != "not-found"
      # systemd_service.py's module-level warn: the unit resolves only as
      # a SysV init script (its sysv_exists tests os.access X_OK on
      # /etc/init.d/<unit>, the same check as the probe's -x) while
      # systemd has no loadable unit for it (LoadState missing or
      # not-found). It fires BEFORE any enabled/state handling - check
      # mode included - and module.warn() rides whatever exit follows, so
      # a failing start keeps the warning (netzwirt.nexus-oss: the role
      # plants /etc/init.d/nexus with plain cp and its start handler
      # prints exactly this line and fails, no daemon-reload in between
      # for systemd to learn the unit). No warning when systemd DOES know
      # the unit, even with an init script alongside it.
      if !is_systemd_unit && @svc_initscript
        @systemd_init_script_warning = "The service (#{name}) is actually an init script but the system is managed by systemd"
      end
      if !is_systemd_unit && @svc_initscript.nil?
        return missing_unit_message(name, show[:stderr].to_s)
      end

      nil
    end

    # Ansible reports a missing unit with the wording of whichever
    # service-manager module its action plugin dispatched to, and on a
    # systemd host the two wordings differ (issue #1159, live-verified
    # against ansible-core 2.21.6):
    # - the systemd module fails via module_utils fail_if_missing:
    #   "Could not find the requested service %s: %s" over (name,
    #   'host'). That is what the plain `service:` (auto) path gets
    #   too, because there the action plugin dispatches to the systemd
    #   module on a systemd host.
    # - the GENERIC service module (what an explicit `use: service`
    #   runs) never reaches fail_if_missing on this branch: its
    #   get_systemd_status_dict() checks `systemctl show` for
    #   LoadState=not-found and fails with its own
    #   'systemd could not find the requested service "%r": %s' over the
    #   unit name's Python repr and that command's stderr
    #   (modules/service.py).
    private def missing_unit_message(name : String, show_stderr : String) : String
      return "Could not find the requested service #{name}: host" unless @generic_service_module
      %(systemd could not find the requested service "#{python_repr_string(name)}": #{show_stderr})
    end

    # Python's repr() of a str, for the `%r` in the generic service
    # module's not-found message: quotes with ' unless the string holds
    # ' and no ", escapes the quote char, backslashes and control bytes
    # (\n/\r/\t, lowercase \xNN otherwise) - the same rules Python's own
    # repr applies, and the ones Krikri::ResultDisplay.python_repr uses
    # for loop labels.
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

    private def use_openrc : String?
      @manager = Manager::OpenRC
      @svc_cmd = @tools["rc-service"]? || "rc-service"
      @enable_cmd = @tools["rc-update"]?
      nil
    end

    # Upstart is detected (so a host running it doesn't get silently
    # driven as SysV) but deliberately NOT implemented: its enable path
    # is an /etc/init/<name>.override file whose contents differ by
    # initctl version, and no currently-supported distro ships it
    # (Ubuntu 14.04, its last home, went EOL in 2019). A clear
    # unsupported error beats guessing at override-file semantics that
    # can't be verified against a live host.
    private def use_upstart : String?
      @manager = Manager::Upstart
      "upstart-managed services are not supported by this engine " \
      "(no supported distro still ships upstart); use the initctl " \
      "commands directly, or set `use:` to another service manager"
    end

    private def use_sysv(name : String) : String?
      @manager = Manager::SysV

      # modules/sysvinit.py's own tooling: update-rc.d, else chkconfig
      # (no insserv - that is the generic module's chain), and only
      # fail_if_missing on the INIT SCRIPT. Its empty extra leaves a
      # trailing ": " in the message, unlike the generic module's
      # ": host".
      if @sysvinit_module
        @enable_cmd = @svc_initscript.nil? ? nil : (@tools["update-rc.d"]? || @tools["chkconfig"]?)
        @svc_cmd = @tools["service"]?
        return nil unless @svc_initscript.nil?
        return "Could not find the requested service #{name}: "
      end

      # Enable/disable tool, in Ansible's own precedence order - and,
      # as there, ONLY when this service actually has an init script.
      # That coupling is what makes a typo'd/nonexistent service name fail
      # with Ansible's own "Could not find the requested service X:
      # host" (its `fail_if_missing`, reached because no branch of the
      # detection chain matched at all) instead of a confusing error from
      # whatever command got run against a name that doesn't exist.
      # Confirmed live against ansible-core 2.19 with
      # `service: name=definitely-not-a-service state=started`.
      @enable_cmd = @svc_initscript.nil? ? nil : (@tools["update-rc.d"]? || @tools["insserv"]? || @tools["chkconfig"]?)

      # fail_if_missing: Ansible reports this even for a state-only
      # task, so a host with no init script (or one with a script but no
      # way to enable it) fails identically here.
      if @enable_cmd.nil?
        return "Could not find the requested service #{name}: host"
      end

      @svc_cmd = @tools["service"]?

      if @svc_cmd.nil? && @svc_initscript.nil?
        return "cannot find 'service' binary or init script for service,  possible typo in service name?, aborting"
      end

      nil
    end

    # Single shell probe replacing Ansible's get_bin_path/os.path
    # lookups. `systemd_managed` mirrors module_utils' own
    # `is_systemd_managed`: systemctl present, then systemd's documented
    # sd_booted canaries, then /proc/1/comm - NOT merely "systemctl
    # exists", which is what made this plugin drive systemctl on hosts
    # where systemd is installed but isn't PID 1 (any container, a
    # chroot, a sysvinit host with the systemd package pulled in).
    private def probe_output(name : String) : String
      quoted = shell_single_quote(name)
      script = <<-SH
      for b in #{TOOL_BINARIES.join(' ')}; do
        found=""
        for d in $(printf '%s' "$PATH" | tr ':' ' ') #{EXTRA_BIN_DIRS.join(' ')}; do
          if [ -x "$d/$b" ]; then found="$d/$b"; break; fi
        done
        printf 'bin:%s=%s\\n' "$b" "$found"
        if [ "$b" = systemctl ]; then systemctl_path="$found"; fi
      done
      managed=no
      if [ -n "$systemctl_path" ]; then
        for canary in /run/systemd/system/ /dev/.run/systemd/ /dev/.systemd/; do
          if [ -e "$canary" ]; then managed=yes; break; fi
        done
        if [ "$managed" = no ] && [ "$(cat /proc/1/comm 2>/dev/null)" = systemd ]; then managed=yes; fi
      fi
      printf 'systemd_managed=%s\\n' "$managed"
      # ansible_service_mgr fact chain - Ansible's
      # ServiceMgrFactCollector, in its own order. PID 1 first
      # ("init" and anything ending in "sh" - a container's shell -
      # is untrusted and falls through), then the proc_1_map, then
      # the Linux fallbacks: live-systemd canaries, upstart, openrc,
      # the offline systemd check (systemctl present + /sbin/init
      # symlinked to systemd), sysvinit, dinit, generic "service".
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
        if [ -n "$systemctl_path" ]; then
          for canary in /run/systemd/system/ /dev/.run/systemd/ /dev/.systemd/; do
            if [ -e "$canary" ]; then svc_mgr=systemd; break; fi
          done
        fi
        if [ -z "$svc_mgr" ] && command -v initctl >/dev/null 2>&1 && [ -e /etc/init ]; then svc_mgr=upstart; fi
        if [ -z "$svc_mgr" ] && [ -e /sbin/openrc ]; then svc_mgr=openrc; fi
        if [ -z "$svc_mgr" ] && [ -n "$systemctl_path" ] && [ -L /sbin/init ] && [ "$(basename "$(readlink /sbin/init)" 2>/dev/null)" = systemd ]; then svc_mgr=systemd; fi
        if [ -z "$svc_mgr" ] && [ -d /etc/init.d ]; then svc_mgr=sysvinit; fi
        if [ -z "$svc_mgr" ] && [ -d /etc/dinit.d ]; then svc_mgr=dinit; fi
        if [ -z "$svc_mgr" ]; then svc_mgr=service; fi
      fi
      printf 'service_mgr=%s\\n' "$svc_mgr"
      if [ -x /etc/init.d/#{quoted} ]; then printf 'initscript=/etc/init.d/%s\\n' #{quoted}; else printf 'initscript=\\n'; fi
      if [ -e /etc/init/#{quoted}.conf ]; then printf 'upstart_conf=yes\\n'; else printf 'upstart_conf=no\\n'; fi
      printf 'rc_start_links=%s\\n' "$(ls -d /etc/rc?.d/S??#{quoted} 2>/dev/null | wc -l)"
      printf 'rc_kill_links=%s\\n' "$(ls -d /etc/rc?.d/K??#{quoted} 2>/dev/null | wc -l)"
      SH

      remote_exec(script)[:stdout].to_s
    end

    # ------------------------------------------------------------------
    # enabled:
    # ------------------------------------------------------------------

    private def set_enabled(name : String, should_enable : Bool) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      enable_cmd = @enable_cmd
      if enable_cmd.nil?
        return failure("cannot detect command to enable service #{name}, typo or init system potentially unknown")
      end

      case
      when enable_cmd.ends_with?("systemctl")   then enable_via_systemctl(name, should_enable)
      when enable_cmd.ends_with?("update-rc.d") then enable_via_update_rc_d(name, should_enable, enable_cmd)
      when enable_cmd.ends_with?("chkconfig")   then enable_via_chkconfig(name, should_enable, enable_cmd)
      when enable_cmd.ends_with?("rc-update")   then enable_via_rc_update(name, should_enable, enable_cmd)
      when enable_cmd.ends_with?("insserv")     then enable_via_insserv(name, should_enable, enable_cmd)
      else
        failure("cannot detect command to enable service #{name}, typo or init system potentially unknown")
      end
    end

    private def enable_via_systemctl(name : String, should_enable : Bool) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      # Same query and decision as plugins/systemd.cr's enabled?: `-l` and
      # stdout matter, since `alias` units (e.g. udev -> systemd-udevd) exit 0
      # but Ansible still calls `enable` for them. See SystemdEnabledState.
      result = remote_exec("systemctl is-enabled #{shell_single_quote(name)} -l 2>/dev/null")
      scope_system = (@params["scope"]?.try(&.to_s) || "system") == "system"
      is_enabled = SystemdEnabledState.enabled_from_is_enabled?(
        result[:exit_code],
        result[:stdout],
        scope_system: scope_system,
        is_initd: !@svc_initscript.nil?,
        sysv_enabled: @rc_start_links > 0
      )
      return unchanged if should_enable == is_enabled

      action = should_enable ? "enable" : "disable"
      return would("#{action} #{name}") if @check_mode

      result = remote_exec("systemctl #{action} #{shell_single_quote(name)}")
      if result[:exit_code] == 0
        changed("Service #{should_enable ? "enabled" : "disabled"}")
      else
        # Real systemd_service.py's enabled branch: "Unable to %s service
        # %s: %s" over (action, unit, out + err) - out AND err combined,
        # unlike the state branch which uses err alone (Oefenweb.
        # rstudio_server round 1300029 wording comparison).
        failure("Unable to #{action} service #{name}: #{result[:stdout]}#{result[:stderr]}")
      end
    end

    # Debian's update-rc.d has no query mode, so Ansible reads the
    # runlevel symlinks directly: an S?? link in any /etc/rc?.d means
    # enabled. A service with no K?? links at all has never been
    # registered, so `defaults` has to run before `enable` can do
    # anything.
    private def enable_via_update_rc_d(name : String, should_enable : Bool, cmd : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      is_enabled = @rc_start_links > 0
      return unchanged if should_enable == is_enabled

      action = should_enable ? "enable" : "disable"
      return would("#{action} #{name}") if @check_mode

      if should_enable && @rc_kill_links == 0
        result = remote_exec("#{cmd} #{shell_single_quote(name)} defaults")
        unless result[:exit_code] == 0
          return failure(result[:stderr].to_s.empty? ? result[:stdout].to_s : result[:stderr].to_s)
        end
      end

      result = remote_exec("#{cmd} #{shell_single_quote(name)} #{action}")
      if result[:exit_code] == 0
        changed("Service #{should_enable ? "enabled" : "disabled"}")
      else
        failure(result[:stderr].to_s.empty? ? result[:stdout].to_s : result[:stderr].to_s)
      end
    end

    private def enable_via_chkconfig(name : String, should_enable : Bool, cmd : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      action = should_enable ? "on" : "off"

      listing = remote_exec("#{cmd} --list #{shell_single_quote(name)}")
      out = listing[:stdout].to_s
      if listing[:stderr].to_s.includes?("chkconfig --add #{name}")
        remote_exec("#{cmd} --add #{shell_single_quote(name)}")
        out = remote_exec("#{cmd} --list #{shell_single_quote(name)}")[:stdout].to_s
      end

      unless out.includes?(name)
        return failure("service #{name} does not support chkconfig")
      end

      # Runlevels 3 and 5 are the ones chkconfig reports for the normal
      # multi-user/graphical targets - Ansible treats agreement on
      # both as "already in the requested state".
      return unchanged if out.includes?("3:#{action}") && out.includes?("5:#{action}")
      return would("#{should_enable ? "enable" : "disable"} #{name}") if @check_mode

      result = remote_exec("#{cmd} #{shell_single_quote(name)} #{action}")
      if result[:exit_code] == 0
        changed("Service #{should_enable ? "enabled" : "disabled"}")
      else
        enable_failure(action, name, result)
      end
    end

    private def enable_via_rc_update(name : String, should_enable : Bool, cmd : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      runlevel = @params["runlevel"]? || "default"
      action = should_enable ? "add" : "delete"

      needs_change = !should_enable
      found = false
      remote_exec("#{cmd} show")[:stdout].to_s.each_line do |line|
        service_name, sep, runlevels = line.partition('|')
        next if sep.empty?
        next unless service_name.strip == name
        found = true
        levels = runlevels.split(/\s+/).reject(&.empty?)
        needs_change = should_enable ? !levels.includes?(runlevel) : levels.includes?(runlevel)
        break
      end
      # Never listed at all: already disabled everywhere.
      needs_change = false if !found && !should_enable

      return unchanged unless needs_change
      return would("#{should_enable ? "enable" : "disable"} #{name}") if @check_mode

      result = remote_exec("#{cmd} #{action} #{shell_single_quote(name)} #{shell_single_quote(runlevel)}")
      if result[:exit_code] == 0
        changed("Service #{should_enable ? "enabled" : "disabled"}")
      else
        enable_failure(action, name, result)
      end
    end

    # insserv has no query mode either, but it does have a dry run
    # (`-n -v`) that reports on stderr what it WOULD do - which is how
    # Ansible decides whether anything needs changing.
    private def enable_via_insserv(name : String, should_enable : Bool, cmd : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      dry_run = should_enable ? "#{cmd} -n -v #{shell_single_quote(name)}" : "#{cmd} -n -r -v #{shell_single_quote(name)}"
      marker = should_enable ? "enable service" : "remove service"
      needs_change = remote_exec(dry_run)[:stderr].to_s.each_line.any?(&.includes?(marker))

      return unchanged unless needs_change
      return would("#{should_enable ? "enable" : "disable"} #{name}") if @check_mode

      result = remote_exec(should_enable ? "#{cmd} #{shell_single_quote(name)}" : "#{cmd} -r #{shell_single_quote(name)}")
      if result[:exit_code] != 0 || !result[:stderr].to_s.empty?
        verb = should_enable ? "install" : "remove"
        return failure("Failed to #{verb} service. rc: #{result[:exit_code]}, out: #{result[:stdout]}, err: #{result[:stderr]}")
      end
      changed("Service #{should_enable ? "enabled" : "disabled"}")
    end

    private def enable_failure(action : String, name : String, result)
      if (err = result[:stderr].to_s) && !err.empty?
        failure("Error when trying to #{action} #{name}: rc=#{result[:exit_code]} #{err}")
      else
        failure("Failure for #{action} #{name}: rc=#{result[:exit_code]} #{result[:stdout]}")
      end
    end

    # ------------------------------------------------------------------
    # state:
    # ------------------------------------------------------------------

    private def set_state(name : String, state : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      # Ansible's systemd module reads the unit's ActiveState once
      # via `systemctl show`; on a host where systemd is NOT PID 1 that
      # command fails and produces no ActiveState at all, and the
      # module's own "this should not happen?" branch fails with
      # "Service is in unknown state" - NOT systemctl's runtime error,
      # which is what this engine used to surface here. Only reachable
      # through a deliberate `use: systemd` override contradicting the
      # host (or a dead systemctl binary), since auto-detection would
      # have picked another manager.
      if @manager == Manager::Systemd && @systemd_active_state.empty?
        return failure("Service is in unknown state")
      end

      is_running = service_running?(name)
      # Ansible's `stopped` branch alone also counts a unit whose stop job
      # is still in flight as needing action: it tests
      # `is_running_service(...) or is_deactivating_service(...)` (its
      # systemd_service.py), where is_running_service is active|activating
      # and is_deactivating_service is deactivating. Every other requested
      # state looks at active|activating only, so a `deactivating` unit is
      # started (never restarted/reloaded) rather than treated as running -
      # which is why this widens ONLY the stop decision below.
      # Frzk.chrony's "Disable conflicting services" loop caught `ntp`
      # mid-stop on the Ansible host: Ansible issued another `systemctl
      # stop` and read changed, this engine read the same unit as already
      # stopped and reported ok (issue #378).
      needs_stop = is_running || (@manager == Manager::Systemd && @systemd_active_state == "deactivating")

      case state
      when "started"
        return unchanged if is_running
        return would("start #{name}") if @check_mode
        run_action(name, "start", "Service started")
      when "stopped"
        return unchanged unless needs_stop
        return would("stop #{name}") if @check_mode
        run_action(name, "stop", "Service stopped")
      when "restarted"
        return would("restart #{name}") if @check_mode
        # Delegating to systemd_service.py: an INACTIVE unit gets `start`,
        # never `restart`, so a failure reads "Unable to start service ...".
        action = @manager == Manager::Systemd && !is_running ? "start" : "restart"
        run_action(name, action, "Service restarted")
      else # "reloaded" - validated by the caller
        # Ansible's service module: `state: reloaded` reloads a
        # RUNNING service but STARTS an inactive one (systemctl reload
        # of an inactive unit fails "not active, cannot reload") -
        # nginxinc.nginx's "(Handler) Start/reload NGINX" handler on a
        # fresh-boot Debian target, where nginx had never started,
        # exposed it: Ansible started the service, krikri failed.
        return would("start #{name}") if @check_mode && !is_running
        return would("reload #{name}") if @check_mode
        return run_action(name, "start", "Service started") unless is_running
        run_action(name, "reload", "Service reloaded")
      end
    end

    private def service_running?(name : String) : Bool
      case @manager
      when Manager::Systemd
        # `systemctl is-active` only exits 0 for ActiveState=active - a unit
        # that's `activating`/`auto-restart` (e.g. crash-looping under
        # Restart=on-failure) exits non-zero even though Ansible's
        # systemd module already considers it "running" and won't reissue
        # `start` for it. Read the raw ActiveState instead (captured by
        # #use_systemd's single status read) so a crash-looping unit
        # doesn't get restarted (and reported changed) on every run.
        #
        # ActiveState is Ansible's entire answer: it never asks the unit's
        # socket, so a listening ssh.socket must NOT make an inactive
        # ssh.service read as already started. githubixx.harden_linux's
        # "Restart ssh" handler stops ssh and then starts it again on the
        # next loop item: Ansible reports both `changed` because the stop
        # leaves the unit inactive (issue #2316), and a listening socket
        # alone never contradicts that. The ssh-only socket shortcut this
        # replaces was added for #2285, where Ansible's probe read the unit
        # as active while this plugin's read did not - a difference no
        # socket state can stand in for.
        {"active", "activating"}.includes?(@systemd_active_state)
      when Manager::OpenRC
        result = remote_exec("#{@svc_cmd} #{shell_single_quote(name)} status")
        result[:stdout].to_s.includes?("started")
      else
        sysv_running?(name)
      end
    end

    # Ansible's own SysV status heuristics, in its order: LSB exit
    # codes first, then single-line keyword matching, then "rc=0 means
    # running". Init scripts are wildly inconsistent about all three,
    # which is why the fallbacks exist at all - reproducing them is what
    # keeps a `state: started` task idempotent against a real init script
    # rather than restarting the service on every run.
    private def sysv_running?(name : String) : Bool
      result = run_sysv(name, "status")
      rc = result[:exit_code]
      stdout = result[:stdout].to_s

      # http://refspecs.linuxbase.org/LSB_4.1.0/LSB-Core-generic/LSB-Core-generic/iniscrptact.html
      return false if {1, 2, 3, 4, 69}.includes?(rc)

      # Only trust keywords from a single line: a failing init script can
      # be verbose enough to hit a keyword by accident.
      if stdout.count('\n') <= 1
        cleanout = stdout.downcase.gsub(name.downcase, "")
        return false if cleanout.includes?("stop")
        return !cleanout.includes?("not ") if cleanout.includes?("run")
        return true if cleanout.includes?("start") && !cleanout.includes?("not ")
        return false if cleanout.includes?("could not access pid file")
        return false if cleanout.includes?("is dead and pid file exists")
        return false if cleanout.includes?("dead but subsys locked")
        return false if cleanout.includes?("dead but pid file exists")
      end

      return true if rc == 0

      # iptables' status output carries no usable rc or keyword at all.
      return true if name == "iptables" && stdout.includes?("ACCEPT")

      false
    end

    private def run_action(name : String, action : String, success_message : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      result =
        case @manager
        when Manager::Systemd
          remote_exec("systemctl #{action} #{shell_single_quote(name)}")
        when Manager::OpenRC
          # Every OpenRC service supports restart natively.
          remote_exec("#{@svc_cmd} #{shell_single_quote(name)} #{action}#{init_arguments_suffix}")
        else
          if action == "restart"
            # Ansible does NOT trust a SysV init script to implement
            # `restart` - plenty don't - and issues stop-then-start
            # instead, merging the two results the same way.
            first = run_sysv(name, "stop")
            # Ansible's LinuxService.service_control: stop, sleep,
            # start - the sleep runs unconditionally between the two
            # halves (its `time.sleep(self.sleep)`; this engine shells
            # out to `sleep` instead, same observable delay).
            if sleep_for = @params["sleep"]?.try(&.to_i?)
              remote_exec("sleep #{sleep_for}")
            end
            second = run_sysv(name, "start")
            if first[:exit_code] != 0 && second[:exit_code] == 0
              second
            else
              {exit_code: first[:exit_code] + second[:exit_code],
               stdout:    first[:stdout].to_s + second[:stdout].to_s,
               stderr:    first[:stderr].to_s + second[:stderr].to_s}
            end
          else
            run_sysv(name, action)
          end
        end

      if result[:exit_code] == 0
        changed(success_message)
      elsif @manager == Manager::Systemd
        # Real systemd_service.py's state branch: "Unable to %s service
        # %s: %s" over (action, unit, err) - err ALONE, not the out
        # fallback the non-systemd wording below uses, and no
        # start/restart verb mangling ("Failed to start service:" was
        # never Ansible's wording; Oefenweb.rstudio_server round 1300029
        # failed through handler and start task with both wordings side
        # by side).
        failure("Unable to #{action} service #{name}: #{result[:stderr]}")
      else
        # The generic service module's own failure (modules/service.py,
        # main): the command's stderr is the WHOLE msg when there is any,
        # else its stdout - no "Failed to <verb> service: " prefix, no
        # name. Upstart's "Job is already running" is the one exception:
        # a start whose stderr says so is treated as success (upstart got
        # confused - a job can be reported missing by initctl and still
        # be running), and rides the ordinary changed verdict.
        stderr = result[:stderr].to_s
        if stderr.includes?("Job is already running")
          changed(success_message)
        else
          failure(stderr.empty? ? result[:stdout].to_s : stderr)
        end
      end
    end

    # `service <name> <action>`, or the init script directly when no
    # `service` binary exists - Ansible's own two SysV command forms,
    # with `arguments:` appended verbatim after the action (its
    # service_control() appends it for every action, status included).
    private def run_sysv(name : String, action : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      if svc_cmd = @svc_cmd
        remote_exec("#{svc_cmd} #{shell_single_quote(name)} #{action}#{init_arguments_suffix}")
      else
        remote_exec("#{shell_single_quote(@svc_initscript.to_s)} #{action}#{init_arguments_suffix}")
      end
    end

    # ------------------------------------------------------------------
    # Small result helpers - every enabled:/state: branch returns one of
    # these so #execute can stay a straight accumulation.
    # ------------------------------------------------------------------

    private def unchanged : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      {changed: false, message: "", failure: nil.as(PluginResult?)}
    end

    private def changed(message : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      {changed: true, message: message, failure: nil.as(PluginResult?)}
    end

    private def would(description : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      {changed: true, message: "Would #{description}", failure: nil.as(PluginResult?)}
    end

    private def failure(msg : String) : NamedTuple(changed: Bool, message: String, failure: PluginResult?)
      {changed: false, message: "",
       failure: PluginResult.new(changed: false, failed: true, msg: msg).as(PluginResult?)}
    end

    # Helper to convert string/bool to boolean
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ServicePlugin.new(config)
plugin.run
