#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # Seboolean plugin - toggles an SELinux boolean. Compatible with
  # Ansible's ansible.posix.seboolean (its only home: community.general
  # ships no seboolean, and ansible.builtin.seboolean reaches it through
  # core's legacy redirect - live-verified against ansible-core 2.21.6,
  # which refuses community.general.seboolean outright).
  #
  # Real seboolean.py binds libselinux/libsemanage directly rather than
  # shelling out - this uses the equivalent CLI tools instead (matching
  # this codebase's general shell-out approach for SELinux/RPM tooling -
  # see selinux.cr/rpm_key.cr's own class docs for the same trade-off),
  # since `getsebool`/`setsebool` are the same underlying libsemanage
  # policy store the Ansible module manipulates. Where the CLI tools
  # cannot see what the bindings see (the persistent policy store's own
  # value, which `getsebool` never reports), the plugin asks the target's
  # python3 - the interpreter the library gate already proved - through
  # those same bindings.
  #
  # Argument validation runs at module setup, before the module body -
  # including before its library gate: AnsibleModule validates the
  # argspec (missing required, then each provided bool in argument_spec
  # declaration order - ignore_selinux_state, name, persistent, state)
  # while it is still constructing, and only then does seboolean.py's
  # own body check the libraries it imported. Live-verified ordering
  # against 2.21.6: a missing state beats a bad persistent, a bad
  # ignore_selinux_state beats a bad persistent, and every validation
  # failure above beats the missing-library failure. The bool wording
  # is the shared check_type_bool pass (BasePlugin#validate_bool_params!).
  #
  # The library gate mirrors seboolean.py's own order and its respawn:
  # when neither binding imports under the module's interpreter (and the
  # resolved collection predates 2.2.0, which carries the respawn util),
  # real re-executes the module under the first system interpreter that
  # imports selinux before failing - so the failure, when it comes,
  # names THAT interpreter, and a system interpreter with both bindings
  # runs the task to success. The gate therefore probes the module
  # interpreter first, then the respawn candidates in real's order, and
  # adopts the first interpreter that imports both. A host where only
  # one binding imports anywhere respawns nowhere (real's own condition
  # needs both missing), and fails on the module interpreter.
  #
  # Disabled-host behavior mirrors the Ansible module's flow exactly: the
  # enabled-check (`get_runtime_status`) only runs when
  # ignore_selinux_state is false, and the non-persistent branch is
  # guarded by `selinux.is_selinux_enabled()` - so with
  # ignore_selinux_state: true on a SELinux-less host, a non-persistent
  # seboolean is a no-op SUCCESS (changed=False), not a failure. The
  # persistent branch runs regardless of enabled state in real too (it
  # talks to the semanage policy store directly), so it still fails here
  # when there is no store, just via a different mechanism.
  #
  # The persistent branch resolves the boolean against the POLICY STORE,
  # not the running kernel: real compares the desired value against
  # semanage's own stored value (semanage_bool_get_value) and only writes
  # when they differ, so a boolean whose active value already matches
  # but whose stored value does not still reports changed - and the
  # reverse reports unchanged. A name the policy does not define fails
  # with "SELinux boolean <name> is not defined in persistent policy",
  # before any runtime getsebool is attempted. Where no interpreter can
  # answer the store question (the CLI fallback), the running value is
  # the only readable proxy, which is also what `setsebool -P` writes.
  #
  # Supported parameters:
  # - name: required.
  # - state: required. Boolean-ish string (true/false/yes/no/1/0/on/off
  #   and Ansible's t/f spellings).
  # - persistent: default false. Passes `-P` to `setsebool`, writing the
  #   change into the persistent policy store (survives a reboot) rather
  #   than only the running kernel's active value.
  # - ignore_selinux_state: default false. Skips the "SELinux enabled"
  #   pre-check (Ansible module's own escape hatch for chrooted targets
  #   where the real runtime state can't be queried).
  class SebooleanPlugin < BasePlugin
    # bool_params in real's argument_spec declaration order
    # (ignore_selinux_state, persistent, state among the bool options);
    # the shared validator raises on the first violation exactly as
    # AnsibleModule's type pass does.
    protected def bool_params : Array(String)
      ["ignore_selinux_state", "persistent", "state"]
    end

    @python_interpreter : String? = nil

    def execute : PluginResult
      missing = ["name", "state"].select { |arg| @params[arg]?.nil? }
      unless missing.empty?
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: #{missing.join(", ")}")
      end

      # AnsibleModule's type pass: every provided bool is converted
      # during module construction, before the module body (and its
      # library gate) runs - live-verified against 2.21.6.
      validate_bool_params!

      name = @params["name"]
      desired_on = parse_bool(@params["state"].to_s)
      # The strict pass above has already rejected every unconvertible
      # spelling with Ansible's own wording; this guards only a raw
      # wire the validator could not judge (a templated value), where
      # real's module process would still convert or fail the text.
      return PluginResult.new(changed: false, failed: true, msg: "argument 'state' of type bool could not be converted to a bool") unless desired_on.is_a?(Bool)

      persistent = parse_bool_param("persistent")
      ignore_selinux_state = parse_bool_param("ignore_selinux_state")

      # Real seboolean.py imports libselinux and libsemanage at module
      # scope and fails through missing_required_lib() when either is
      # absent - BEFORE the SELinux-enabled check and before any
      # parameter's runtime use, so on a host without those Python
      # bindings EVERY seboolean task fails, whatever ignore_selinux_state
      # says (found via the kpg32 generator sweep, 15/15 seboolean
      # playbooks: this used to report an unchanged success there).
      # This plugin is Crystal and has no Python dependency of its own,
      # so it asks the target's own python3 for the same two modules.
      if gate = library_gate
        return gate
      end

      unless ignore_selinux_state
        return PluginResult.new(changed: false, failed: true, msg: "SELinux is disabled on this host.") unless selinux_enabled?
      end

      # Ansible builds its name/persistent/state result dict before the
      # boolean work, but every failure path calls fail_json(msg=...)
      # without it - a FAILED seboolean task registers only
      # changed/msg/exception, so the extras belong to the success shape
      # alone (found via the kpg seboolean diff, issue #1298).
      result = PluginResult.new(changed: false, failed: false, msg: "")

      # Ansible's persistent branch talks to the semanage policy store
      # regardless of the running kernel state; the non-persistent
      # branch is guarded by is_selinux_enabled() - a disabled host is
      # a no-op success there, matching real. Check mode changes
      # nothing about which of those branches runs: real still reads
      # the current value in --check and only skips the write, so a
      # --check run on a disabled host (with the escape hatch) is the
      # same no-op success.
      unless persistent
        return with_boolean_extras(result, name, desired_on, persistent) unless selinux_enabled?
      end
      set_boolean(name, desired_on, persistent, result)
    end

    private def with_boolean_extras(result : PluginResult, name : String, desired_on : Bool, persistent : Bool) : PluginResult
      result.extra["name"] = JSON.parse(name.to_json)
      result.extra["persistent"] = JSON.parse(persistent.to_json)
      result.extra["state"] = JSON.parse(desired_on.to_json)
      result
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    private def set_boolean(name : String, desired_on : Bool, persistent : Bool, result : PluginResult) : PluginResult
      if persistent
        return set_boolean_persistent(name, desired_on, result)
      end

      current = remote_exec("getsebool #{shell_single_quote(name)}")
      unless current[:exit_code] == 0
        # Real's non-persistent branch reads the running kernel
        # (security_get_boolean_active) and its OSError lands in the
        # "determine current state" message (issue #1301).
        return PluginResult.new(changed: false, failed: true, msg: "Failed to determine current state for boolean #{name}")
      end

      # `getsebool <name>` prints "<name> --> on" / "<name> --> off".
      current_on = current[:stdout].strip.ends_with?("--> on")

      return with_boolean_extras(result, name, desired_on, persistent) if current_on == desired_on

      value = desired_on ? "on" : "off"
      # Real answers changed from the read alone in --check and never
      # calls security_set_boolean there.
      result.changed = true
      return with_boolean_extras(result, name, desired_on, persistent) if check_mode?

      set_result = remote_exec("setsebool #{shell_single_quote(name)} #{value}")
      unless set_result[:exit_code] == 0
        # Ansible interpolates the bool parameter itself here ("True"/
        # "False"), with no libselinux error detail appended.
        return PluginResult.new(changed: false, failed: true, msg: "Failed to set boolean #{name} to #{desired_on ? "True" : "False"}")
      end

      with_boolean_extras(result, name, desired_on, persistent)
    end

    # Real's persistent branch never reads the running kernel: it asks
    # the semanage policy store first (semanage_get_boolean_value), so a
    # boolean absent from the policy fails there ("not defined in
    # persistent policy") and the changed verdict compares against the
    # STORED value - which `getsebool` cannot report (it prints the
    # active one). The store question goes to the interpreter the
    # library gate proved; the CLI tools below are only the fallback
    # for a host where that probe cannot answer.
    private def set_boolean_persistent(name : String, desired_on : Bool, result : PluginResult) : PluginResult
      if policy = persistent_policy_state(name)
        stored_on, defined = policy
        unless defined
          return PluginResult.new(changed: false, failed: true, msg: "SELinux boolean #{name} is not defined in persistent policy")
        end
        return apply_persistent(name, desired_on, result) unless stored_on == desired_on
        return with_boolean_extras(result, name, desired_on, true)
      end

      # CLI fallback: no interpreter could read the store, so the
      # running value (the only one getsebool reports) stands in for
      # the stored one, and a getsebool failure on a defined boolean
      # surfaces with the persistent branch's own wording.
      if persistent_boolean_defined?(name) == false
        return PluginResult.new(changed: false, failed: true, msg: "SELinux boolean #{name} is not defined in persistent policy")
      end

      current = remote_exec("getsebool #{shell_single_quote(name)}")
      unless current[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: "SELinux boolean #{name} is not defined in persistent policy")
      end

      return apply_persistent(name, desired_on, result) unless current[:stdout].strip.ends_with?("--> on") == desired_on
      with_boolean_extras(result, name, desired_on, true)
    end

    # The write half of the persistent branch once the stored (or, in
    # the CLI fallback, running) value is known to differ: real answers
    # changed from that read alone in --check and skips the semanage
    # write/commit there.
    private def apply_persistent(name : String, desired_on : Bool, result : PluginResult) : PluginResult
      result.changed = true
      return with_boolean_extras(result, name, desired_on, true) if check_mode?

      value = desired_on ? "on" : "off"
      set_result = remote_exec("setsebool -P #{shell_single_quote(name)} #{value}")
      unless set_result[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: "Failed to manage policy for boolean #{name}: Failed to set boolean #{name} to #{desired_on ? "True" : "False"}")
      end

      with_boolean_extras(result, name, desired_on, true)
    end

    # The (stored value, defined?) pair for `name` from the semanage
    # policy store, asked of the interpreter the library gate proved
    # imports semanage - the same call real's
    # semanage_get_boolean_value makes. nil (no interpreter, an
    # unanswered probe, or a store error real would surface as its own
    # failure) keeps the caller's CLI-based fallback.
    private def persistent_policy_state(name : String) : {Bool, Bool}?
      interpreter = @python_interpreter
      return nil unless interpreter
      probe = <<-PYTHON
        import sys
        try:
            import semanage
            handle = semanage.semanage_handle_create()
            if not handle:
                sys.exit(2)
            if semanage.semanage_connect(handle) < 0:
                sys.exit(2)
            rc, t_b = semanage.semanage_bool_create(handle)
            if rc < 0:
                sys.exit(2)
            if semanage.semanage_bool_set_name(handle, t_b, sys.argv[1]) < 0:
                sys.exit(2)
            rc, boolkey = semanage.semanage_bool_key_extract(handle, t_b)
            if rc < 0:
                sys.exit(2)
            rc, exists = semanage.semanage_bool_exists(handle, boolkey)
            if rc < 0:
                sys.exit(2)
            if not exists:
                print("undefined")
                sys.exit(0)
            rc, sebool = semanage.semanage_bool_query(handle, boolkey)
            if rc < 0:
                sys.exit(2)
            value = semanage.semanage_bool_get_value(sebool)
            semanage.semanage_bool_key_free(boolkey)
            semanage.semanage_bool_free(t_b)
            semanage.semanage_bool_free(sebool)
            semanage.semanage_disconnect(handle)
            semanage.semanage_handle_destroy(handle)
            print("on" if value else "off")
        except Exception:
            sys.exit(2)
        PYTHON
      io = IO::Memory.new
      status = Process.run(interpreter, {"-c", probe, name}, output: io, error: Process::Redirect::Close)
      return nil unless status.success?
      case io.to_s.strip
      when "on"        then {true, true}
      when "off"       then {false, true}
      when "undefined" then {false, false}
      end
    end

    # Ansible's semanage_bool_exists() against the persistent policy store,
    # through the interpreter the library gate already proved imports
    # semanage. nil (no interpreter, or the store cannot answer) keeps the
    # caller's CLI-based fallback.
    private def persistent_boolean_defined?(name : String) : Bool?
      persistent_policy_state(name).try { |(_, defined)| defined }
    end

    # Ansible's enabled check is libselinux's is_selinux_enabled(); the
    # closest CLI proxy is whether `getenforce` runs and reports
    # something other than Disabled.
    # missing_required_lib() gate: probe the target's python3 for the two
    # modules real binds against, in the same order real checks them.
    # Returns nil when python3 itself is unavailable to answer the
    # question (the plugin then falls back to its CLI-tool behavior).
    private def library_gate : PluginResult?
      # The interpreter the module itself runs under: the task's pinned
      # ansible_python_interpreter (or the recorded discovery) when the
      # task carries one, else Ansible's own discovery ladder - the
      # sys.executable real's import failure names is that interpreter's.
      pinned = Krikri.interpreter_from_vars(@vars)
      module_interpreter = pinned || Krikri.discovered_target_python

      # A pinned interpreter that cannot run at all never reaches the
      # gate question (real's module process would not start either);
      # fall back to discovery rather than inventing a failure. The
      # rung check is the gate probe itself answering below, so this
      # only distinguishes "cannot run" (nil probe) from "ran and
      # reported" - python_executable's own fallback would blur them.
      if pinned && module_interpreter
        if probe_python_bindings(module_interpreter).nil?
          module_interpreter = Krikri.discovered_target_python
        end
      end
      return nil unless module_interpreter

      found = probe_python_bindings(module_interpreter)
      return nil unless found

      has_selinux, has_semanage, executable = found
      if has_selinux && has_semanage
        @python_interpreter = module_interpreter
        return nil
      end

      probed = {interpreter: module_interpreter, executable: executable, has_selinux: has_selinux, has_semanage: has_semanage}

      # Real respawns the module under a system interpreter only when
      # BOTH bindings are missing under the module interpreter (and the
      # resolved collection carries the respawn util - pre-2.2.0
      # ansible.posix; an unknown release models the older line, the
      # same conservative default the deprecation gate uses). The
      # respawned module then runs its whole body, gate included, under
      # the first system interpreter importing selinux - so an
      # interpreter importing both adopts the task, and one importing
      # only selinux leaves semanage the failure, named against it.
      if gate = respawn_gate(probed)
        return gate
      end
      return nil if @python_interpreter

      return missing_library_result("libselinux-python", probed) unless has_selinux
      missing_library_result("libsemanage-python or python3-libsemanage", probed)
    end

    # The respawn half of the gate: a non-nil result is the failure the
    # respawned module process produces; nil with @python_interpreter
    # adopted means the candidate runs the task, and nil without it
    # means no candidate imports selinux and the caller fails against
    # the module interpreter, exactly as real does.
    private def respawn_gate(probed : {interpreter: String, executable: String, has_selinux: Bool, has_semanage: Bool}) : PluginResult?
      return nil if probed[:has_selinux] || probed[:has_semanage]
      return nil unless resolved_collection_version_before?(2, 2, 0)

      respawned = respawn_candidate
      return nil unless respawned

      if respawned[:has_selinux] && respawned[:has_semanage]
        @python_interpreter = respawned[:interpreter]
        return nil
      end
      missing_library_result("libsemanage-python or python3-libsemanage", respawned)
    end

    # seboolean.py's respawn candidates, in _respawn.py's own order: the
    # first system interpreter that imports selinux (real probes
    # `import selinux, ansible.module_utils.basic` there - the basic
    # import rides along because the respawned payload needs it, and a
    # candidate failing it cannot run the module at all).
    private def respawn_candidate : {interpreter: String, executable: String, has_selinux: Bool, has_semanage: Bool}?
      ["/usr/bin/libexec/platform-python", "/usr/bin/python3", "/usr/bin/python2", "/usr/bin/python"].each do |candidate|
        next unless File::Info.executable?(candidate)
        found = probe_python_bindings(candidate)
        next unless found
        has_selinux, has_semanage, executable = found
        next unless has_selinux
        return {interpreter: candidate, executable: executable, has_selinux: has_selinux, has_semanage: has_semanage}
      end
      nil
    end

    # Whether one interpreter imports selinux and semanage, and the
    # name real's import failure reports for it - the gate's whole
    # question in one probe. nil when the interpreter cannot run the
    # probe at all. The reported name is the interpreter's own
    # sys.executable as invoked (what basic.py builds the message
    # from), not its realpath: `/usr/bin/python3` names
    # `/usr/bin/python3`, not the `python3.13` it symlinks to
    # (live-verified against 2.21.6).
    private def probe_python_bindings(interpreter : String) : {Bool, Bool, String}?
      probe = <<-PYTHON
        import sys
        for name in ("selinux", "semanage"):
            try:
                __import__(name)
                print(name + "=yes")
            except Exception:
                print(name + "=no")
        PYTHON
      io = IO::Memory.new
      status = Process.run(interpreter, {"-c", probe}, output: io, error: Process::Redirect::Close)
      return nil unless status.success?

      found = {} of String => String
      io.to_s.each_line do |line|
        key, _, value = line.strip.partition("=")
        found[key] = value unless key.empty?
      end
      executable = Krikri.python_executable(interpreter)
      executable = interpreter if executable.empty?
      {found["selinux"]? == "yes", found["semanage"]? == "yes", executable}
    end

    private def missing_library_result(library : String, probed : {interpreter: String, executable: String, has_selinux: Bool, has_semanage: Bool}) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: Krikri.missing_required_lib_message(library, probed[:executable]),
      )
    end

    private def selinux_enabled? : Bool
      enforce = remote_exec("getenforce")
      enforce[:exit_code] == 0 && enforce[:stdout].strip.downcase != "disabled"
    end

    # A bool param off the demoted wire, converted the way
    # AnsibleModule's type pass leaves it: the strict validator has
    # already rejected anything unconvertible, so the lenient read
    # here only ever sees a convertible spelling (or the default).
    private def parse_bool_param(key : String) : Bool
      value = @params[key]?
      return false unless value
      parse_bool(value) || false
    end

    # Ansible's BOOLEANS set, case-insensitive (boolean() lowercases and
    # strips first); anything else is a validation failure, never a
    # silent default. The t/f spellings ride along: convert_bool's
    # BOOLEANS_TRUE/FALSE carry them, and real accepts `state: t`.
    # Native YAML scalars arrive demoted to their plain text ("true",
    # "1", "1.5") by the wire; the numbers 0/1 match the string set,
    # and every other number has already failed the strict pass.
    private def parse_bool(value : String) : Bool?
      lowered = value.downcase.strip
      return true if ["y", "yes", "on", "1", "true", "t"].includes?(lowered)
      return false if ["n", "no", "off", "0", "false", "f"].includes?(lowered)
      nil
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::SebooleanPlugin.new(config)
plugin.run
