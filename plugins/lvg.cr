#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  # lvg plugin - creates, extends, shrinks, or removes LVM volume groups
  # via pvcreate/vgcreate/vgextend/vgreduce/vgremove, a native reimplementation of
  # community.general.lvg (companion to this repo's existing
  # lvol/filesystem plugins).
  #
  # Implemented against community.general 12.5.0's lvg.py (krikri's baked
  # collection pin) statement by statement - live-verified against
  # ansible-core 2.21.6 with fake vgs/pvs/pv* binaries on PATH, so both
  # engines see the same tool output and only their argv/results can
  # differ. (13.5.0 rewrote the module onto the CmdRunner module_utils,
  # which is a different release this engine does not target.)
  #   - discovery is `vgs --noheadings -o vg_name,pv_count,lv_count
  #     --separator ';'` with NO vg argument (real lists every group and
  #     filters in Python), run through get_bin_path("vgs", required) and
  #     run_command(check_rc=True) - a failing vgs is a task failure
  #     carrying real's cmd/rc/stdout/stderr shape, never "no such VG"
  #   - `if not vg: return None` precedes the vgs lookup, so an empty vg
  #     name never probes/requires the vgs binary at all
  #   - on an existing VG, Ansible's PV diff - requested PVs missing from
  #     the VG get pvcreate -f + vgextend; VG PVs not in the request get
  #     `vgreduce --force` (unless remove_extra_pvs=false), with Ansible's
  #     "Unable to extend/reduce ..." fail_json messages. The WHOLE diff
  #     (and the pvresize/reset_pv_uuid walk over the VG's current PVs)
  #     sits behind `if dev_list:` - a present-state call without pvs is
  #     Ansible's do-nothing, not "reduce every PV"
  #   - state active/inactive runs vgchange (`--help` gate for
  #     --setautoactivation, `vgs -o lv_attr[,autoactivation] <vg>`,
  #     `vgchange --setautoactivation y|n <vg>`, `vgchange --activate
  #     y|n <vg>`)
  #   - reset_vg_uuid runs `vgchange -u <vg>`; reset_pv_uuid runs
  #     `pvs -o uuid <dev>`, `pvchange -u <dev>`, `pvs -o uuid <dev>`;
  #     pvresize runs pvdisplay/pvresize/pvdisplay and fails with the
  #     pvresize command's own rc/err/out when the PV size did not grow
  #   - a new VG's create path calls append_vgcreate_options first: real
  #     probes `vgcreate --help` (check_rc) and, when autoactivation is
  #     supported and state is active/inactive, appends
  #     --setautoactivation y|n to the vgcreate argv
  #   - a /dev/dm-N PV name is mapped through `dmsetup info -C
  #     --noheadings -o name` to /dev/mapper/<name> before any diff or
  #     comparison, exactly like real's parse_pvs
  #   - every tool goes through get_bin_path(name, required=True), so a
  #     host missing one fails with "Failed to find required executable"
  #     before any command runs
  #   - check mode: discovery/probes run for real, mutating commands are not
  #     run (changed verdict still reported)
  #
  # pesize is accepted and forwarded to vgcreate -s (Ansible's default
  # is 4M); pv_options/vg_options are split on whitespace and
  # appended, matching the Ansible module's own shlex-lite handling of
  # them.
  class LvgPlugin < BasePlugin
    # Real lvg.py's state choices (community.general 7.1.0 added
    # active/inactive: "The states V(active) and V(inactive) implies
    # V(present) state"), in declaration order.
    private LVG_STATES = %w[absent present active inactive]

    private LVG_SPEC = {
      "vg"               => [] of String,
      "pvs"              => [] of String,
      "pesize"           => [] of String,
      "pv_options"       => [] of String,
      "pvresize"         => [] of String,
      "vg_options"       => [] of String,
      "state"            => [] of String,
      "force"            => [] of String,
      "reset_vg_uuid"    => [] of String,
      "reset_pv_uuid"    => [] of String,
      "remove_extra_pvs" => [] of String,
    }

    # Real lvg.py's VG_AUTOACTIVATION_OPT, whose presence in `vgchange
    # --help` / `vgcreate --help` output decides the autoactivation branch.
    private VG_AUTOACTIVATION_OPT = "--setautoactivation"

    # Ansible's fail_json kwargs (rc, err) lead the registered result, then
    # failed/msg/changed/exception (round 992003 lvol_fail capture; same
    # rule for lvg's rc/err-carrying failures).
    private LVG_FAIL_KEY_ORDER = %w[rc err failed msg changed exception]

    # fail_json(msg, rc, err, out) key order - pvresize's size-unchanged
    # path and reset_uuid_pv's unchanged-UUID path carry the command's
    # stdout as `out` too.
    private LVG_OUT_FAIL_KEY_ORDER = %w[rc err out failed msg changed exception]

    private record PvEntry, name : String, vg_name : String

    # One command's result plus the command string basic.py's _clean_args
    # would report for it (shlex-quoted argv, NOT the shell string used to
    # run it) - check_rc failures quote that form.
    private record CommandRun, exit_code : Int32, stdout : String, stderr : String, cmd : String do
      def ok? : Bool
        exit_code == 0
      end
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      unsupported = @params.keys.reject { |k| k.starts_with?("_") || LVG_SPEC.has_key?(k) }
      unless unsupported.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "Unsupported parameters for (community.general.lvg) module: #{unsupported.sort.join(", ")}. Supported parameters include: #{LVG_SPEC.keys.join(", ")}.")
      end

      vg = @params["vg"]?
      unless vg
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: vg")
      end

      state = @params["state"]? || "present"
      unless LVG_STATES.includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: #{LVG_STATES.join(", ")}, got: #{state}")
      end

      # Real required_if: ["reset_pv_uuid", True, ["pvs"]].
      if true?(@params["reset_pv_uuid"]?) && @params["pvs"]?.nil?
        return PluginResult.new(changed: false, failed: true,
          msg: "reset_pv_uuid is True but all of the following are missing: pvs")
      end

      check_mode = true?(@params["_ansible_check_mode"]?)
      force = true?(@params["force"]?)
      pvresize = true?(@params["pvresize"]?)
      reset_vg_uuid = true?(@params["reset_vg_uuid"]?)
      reset_pv_uuid = true?(@params["reset_pv_uuid"]?)
      remove_extra_pvs = true?(@params["remove_extra_pvs"]?, default: true)
      pesize = @params["pesize"]? || "4"
      pv_options = (@params["pv_options"]? || "").split
      vg_options = (@params["vg_options"]? || "").split
      present_state = state != "absent"

      # The request's pvs as Ansible's type=list/elements=str conversion
      # leaves them, BEFORE realpath - real builds the pvs --select filter
      # from both forms (itertools.chain(dev_list, module.params["pvs"])).
      requested_pvs = pvs_param

      # Real find_vg() returns None for a falsy vg WITHOUT resolving the
      # vgs binary, so `vg: ""` must not fail on a host without vgs.
      this_vg = nil
      unless vg.empty?
        vgs_bin = required_binary("vgs")
        return vgs_bin if vgs_bin.is_a?(PluginResult)

        discovery = run([vgs_bin, "--noheadings", "-o", "vg_name,pv_count,lv_count", "--separator", ";"])
        return check_rc_failure(discovery) unless discovery.ok?

        vgs = parse_vgs(discovery.stdout)
        return vgs if vgs.is_a?(PluginResult)
        this_vg = vgs.find { |row| row[:name] == vg }
      end

      dev_list = requested_pvs
      if dev_list.empty? && present_state && this_vg.nil?
        return PluginResult.new(changed: false, failed: true,
          msg: "No physical volumes given.")
      end

      # Ansible's "LVM always uses real paths not symlinks" step runs for
      # every state, before any existence check: os.path.realpath does not
      # require the path to exist.
      dev_list = dev_list.map { |device| realpath(device) }

      entries = [] of PvEntry
      if present_state
        # Real checks every requested PV for existence BEFORE any LVM
        # command runs (os.path.exists -> "Device {dev} not found.").
        dev_list.each do |test_dev|
          unless remote_exec("[ -e #{Shell.single_quote(test_dev)} ]")[:exit_code] == 0
            return PluginResult.new(changed: false, failed: true,
              msg: "Device #{test_dev} not found.")
          end
        end

        pvs_bin = required_binary("pvs")
        return pvs_bin if pvs_bin.is_a?(PluginResult)

        pvs_argv = [pvs_bin, "--noheadings", "-o", "pv_name,vg_name", "--separator", ";"]
        unless dev_list.empty?
          # Real's own filter, verbatim: every requested name (resolved AND
          # as given) OR the VG's own PVs. Replaying it keeps the pvs argv
          # byte-identical; the filtered set is the same either way.
          pv_name_filter = (dev_list + requested_pvs).map { |name| "pv_name = #{name}" }.join(" || ")
          pvs_argv += ["--select", "#{pv_name_filter} || vg_name = #{vg}"]
        end
        probe = run(pvs_argv)
        unless probe.ok?
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed executing pvs command.",
            rc: probe.exit_code, err: probe.stderr,
            key_order: LVG_FAIL_KEY_ORDER)
        end

        parsed = parse_pvs(probe.stdout)
        return parsed if parsed.is_a?(PluginResult)
        entries = parsed

        # Ansible's used_pvs gate: a requested PV that already belongs to a
        # DIFFERENT volume group fails before any command runs.
        used = entries.select { |entry| dev_list.includes?(entry.name) && !entry.vg_name.empty? && entry.vg_name != vg }
        unless used.empty?
          return PluginResult.new(changed: false, failed: true,
            msg: "Device #{used[0].name} is already in #{used[0].vg_name} volume group.")
        end
      end

      if this_vg.nil?
        return PluginResult.new(changed: false, failed: false) unless present_state

        vgcreate_bin = required_binary("vgcreate")
        return vgcreate_bin if vgcreate_bin.is_a?(PluginResult)

        # append_vgcreate_options: real probes the vgcreate binary even in
        # check mode, and only adds the option for active/inactive.
        autoactivation = autoactivation_supported?(vgcreate_bin)
        return autoactivation if autoactivation.is_a?(PluginResult)
        if autoactivation && (state == "active" || state == "inactive")
          unless vg_options.includes?(VG_AUTOACTIVATION_OPT)
            vg_options = vg_options + [VG_AUTOACTIVATION_OPT, state == "active" ? "y" : "n"]
          end
        end

        return PluginResult.new(changed: true, failed: false) if check_mode

        pvcreate_bin = required_binary("pvcreate")
        return pvcreate_bin if pvcreate_bin.is_a?(PluginResult)

        changed = false
        dev_list.each do |device|
          result = run([pvcreate_bin] + pv_options + ["-f", device])
          if result.ok?
            changed = true
          else
            return PluginResult.new(changed: false, failed: true,
              msg: "Creating physical volume '#{device}' failed",
              rc: result.exit_code, err: result.stderr,
              key_order: LVG_FAIL_KEY_ORDER)
          end
        end

        result = run([vgcreate_bin] + vg_options + ["-s", pesize, vg] + dev_list)
        unless result.ok?
          return PluginResult.new(changed: false, failed: true,
            msg: "Creating volume group '#{vg}' failed",
            rc: result.exit_code, err: result.stderr,
            key_order: LVG_FAIL_KEY_ORDER)
        end
        return PluginResult.new(changed: changed, failed: false)
      end

      return absent_vg(vg, this_vg[:lv_count], force, check_mode) if state == "absent"

      changed = false
      if state == "active" || state == "inactive"
        activated = activate_vg(vg, state == "active", check_mode)
        return activated if activated.is_a?(PluginResult)
        changed = activated
      end

      if reset_vg_uuid
        reset = reset_uuid_vg(vg, check_mode)
        return reset if reset.is_a?(PluginResult)
        changed = reset || changed
      end

      # Real's whole PV-diff (and the pvresize/reset_pv_uuid walk) is
      # inside `if dev_list:` - a requested VG with no pvs given is a
      # no-op, never "reduce every PV it currently has".
      unless dev_list.empty?
        current_devs = entries.select { |entry| entry.vg_name == vg }.map { |entry| realpath(entry.name) }
        devs_to_remove = remove_extra_pvs ? current_devs.reject { |device| dev_list.includes?(device) } : [] of String
        devs_to_add = dev_list.reject { |device| current_devs.includes?(device) }

        if !current_devs.empty? && present_state
          current_devs.each do |device|
            if pvresize
              resized = resize_pv(device, check_mode)
              return resized if resized.is_a?(PluginResult)
              changed = resized || changed
            end
            if reset_pv_uuid
              reset = reset_uuid_pv(device, check_mode)
              return reset if reset.is_a?(PluginResult)
              changed = reset || changed
            end
          end
        end

        if !devs_to_add.empty? || !devs_to_remove.empty?
          if check_mode
            changed = true
          else
            unless devs_to_add.empty?
              pvcreate_bin = required_binary("pvcreate")
              return pvcreate_bin if pvcreate_bin.is_a?(PluginResult)

              devs_to_add.each do |device|
                result = run([pvcreate_bin] + pv_options + ["-f", device])
                unless result.ok?
                  return PluginResult.new(changed: false, failed: true,
                    msg: "Creating physical volume '#{device}' failed",
                    rc: result.exit_code, err: result.stderr,
                    key_order: LVG_FAIL_KEY_ORDER)
                end
              end

              vgextend_bin = required_binary("vgextend")
              return vgextend_bin if vgextend_bin.is_a?(PluginResult)

              result = run([vgextend_bin, vg] + devs_to_add)
              unless result.ok?
                return PluginResult.new(changed: false, failed: true,
                  msg: "Unable to extend #{vg} by #{devs_to_add.join(" ")}.",
                  rc: result.exit_code, err: result.stderr,
                  key_order: LVG_FAIL_KEY_ORDER)
              end
            end

            unless devs_to_remove.empty?
              vgreduce_bin = required_binary("vgreduce")
              return vgreduce_bin if vgreduce_bin.is_a?(PluginResult)

              result = run([vgreduce_bin, "--force", vg] + devs_to_remove)
              unless result.ok?
                return PluginResult.new(changed: false, failed: true,
                  msg: "Unable to reduce #{vg} by #{devs_to_remove.join(" ")}.",
                  rc: result.exit_code, err: result.stderr,
                  key_order: LVG_FAIL_KEY_ORDER)
              end
            end
            changed = true
          end
        end
      end

      PluginResult.new(changed: changed, failed: false)
    end

    private def absent_vg(vg : String, lv_count : Int32, force : Bool, check_mode : Bool) : PluginResult
      # Every real lvg exit is `module.exit_json(changed=...)` - the
      # module never passes msg on a success path, so the registered
      # result is [changed, failed] (round 992003 kop_storage lvg_create/
      # lvg_exists captures).
      return PluginResult.new(changed: true, failed: false) if check_mode

      # Ansible refuses to remove a VG that still holds logical volumes
      # unless force=true (round 993003 cold cleanup: kop_vg still
      # contained kop_lv, so real failed the cleanup task with Ansible's
      # exact refusal message while krikri marched into vgremove and
      # surfaced the interactive-prompt rc/err instead).
      unless lv_count == 0 || force
        return PluginResult.new(changed: false, failed: true,
          msg: "Refuse to remove non-empty volume group #{vg} without force=true")
      end

      vgremove_bin = required_binary("vgremove")
      return vgremove_bin if vgremove_bin.is_a?(PluginResult)

      # Ansible always passes --force here (its own command list hardcodes
      # it), whether or not the force parameter was set.
      result = run([vgremove_bin, "--force", vg])
      unless result.ok?
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to remove volume group #{vg}",
          rc: result.exit_code, err: result.stderr,
          key_order: LVG_FAIL_KEY_ORDER)
      end
      PluginResult.new(changed: true, failed: false)
    end

    # Real activate_vg(): lv_attr column decides whether anything needs
    # activating, and --setautoactivation (when the tool supports it) is
    # managed for the VG as a whole.
    private def activate_vg(vg : String, active : Bool, check_mode : Bool) : Bool | PluginResult # ameba:disable Metrics/CyclomaticComplexity
      vgchange_bin = required_binary("vgchange")
      return vgchange_bin if vgchange_bin.is_a?(PluginResult)
      vgs_bin = required_binary("vgs")
      return vgs_bin if vgs_bin.is_a?(PluginResult)

      autoactivation = autoactivation_supported?(vgchange_bin)
      return autoactivation if autoactivation.is_a?(PluginResult)

      fields = ["lv_attr"]
      fields << "autoactivation" if autoactivation
      # Note the vg argument: this probe is per-VG (unlike find_vg).
      probe = run([vgs_bin, "--noheadings", "-o", fields.join(","), "--separator", ";", vg])
      return check_rc_failure(probe) unless probe.ok?

      lv_active_count = 0
      lv_inactive_count = 0
      autoactivation_enabled = false
      probe.stdout.each_line do |line|
        parts = line.strip.split(';')
        switch = parts[0][4]?
        return PluginResult.module_crash("string index out of range") if switch.nil?
        if switch == 'a'
          lv_active_count += 1
        else
          lv_inactive_count += 1
        end
        if autoactivation
          auto = parts[1]?
          return PluginResult.module_crash("list index out of range") if auto.nil?
          autoactivation_enabled = true if auto == "enabled"
        end
      end

      activate_flag : String? = nil
      if active && lv_inactive_count > 0
        activate_flag = "y"
      elsif !active && lv_active_count > 0
        activate_flag = "n"
      end

      changed = false
      # Extra logic necessary because vgchange returns error when
      # autoactivation is already set (real's own comment).
      if autoactivation
        if active && !autoactivation_enabled
          if check_mode
            changed = true
          else
            result = run([vgchange_bin, VG_AUTOACTIVATION_OPT, "y", vg])
            return check_rc_failure(result) unless result.ok?
            changed = true
          end
        elsif !active && autoactivation_enabled
          if check_mode
            changed = true
          else
            result = run([vgchange_bin, VG_AUTOACTIVATION_OPT, "n", vg])
            return check_rc_failure(result) unless result.ok?
            changed = true
          end
        end
      end

      if flag = activate_flag
        if check_mode
          changed = true
        else
          result = run([vgchange_bin, "--activate", flag, vg])
          return check_rc_failure(result) unless result.ok?
          changed = true
        end
      end

      changed
    end

    private def reset_uuid_vg(vg : String, check_mode : Bool) : Bool | PluginResult
      vgchange_bin = required_binary("vgchange")
      return vgchange_bin if vgchange_bin.is_a?(PluginResult)

      return true if check_mode
      result = run([vgchange_bin, "-u", vg])
      return check_rc_failure(result) unless result.ok?
      true
    end

    # Real resize_pv(): only grows when the device has more space than the
    # PV covers, and reports the pvresize command's own rc/err/out when the
    # PV size did not change (the command "succeeded" without doing
    # anything, which real treats as a failure).
    private def resize_pv(device : String, check_mode : Bool) : Bool | PluginResult
      pvresize_bin = required_binary("pvresize")
      return pvresize_bin if pvresize_bin.is_a?(PluginResult)

      values = pv_values_for_resize(device)
      return values if values.is_a?(PluginResult)
      dev_size, pv_size, pe_start, vg_extent_size = values

      return false unless (dev_size - (pe_start + pv_size)) > vg_extent_size
      return true if check_mode

      result = run([pvresize_bin, device])
      new_values = pv_values_for_resize(device)
      return new_values if new_values.is_a?(PluginResult)
      new_pv_size = new_values[1]
      if pv_size == new_pv_size
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed executing pvresize command.",
          rc: result.exit_code, err: result.stderr, out: result.stdout,
          key_order: LVG_OUT_FAIL_KEY_ORDER)
      end
      true
    end

    # pvdisplay's four sizes, in real's own argv (the device comes before
    # the options) and with Python int() parsing: a non-numeric column is a
    # module traceback, not a value.
    private def pv_values_for_resize(device : String) : Tuple(Int64, Int64, Int64, Int64) | PluginResult
      pvdisplay_bin = required_binary("pvdisplay")
      return pvdisplay_bin if pvdisplay_bin.is_a?(PluginResult)

      result = run([pvdisplay_bin, device, "--units", "b", "--columns", "--noheadings",
                    "--nosuffix", "--separator", ";", "-o", "dev_size,pv_size,pe_start,vg_extent_size"])
      return check_rc_failure(result) unless result.ok?

      values = result.stdout.strip.split(';')
      # Real int()s values[0..3] in order: a short list raises IndexError at
      # the first missing column, an unparsable one ValueError on the
      # column it reached.
      parsed = [] of Int64
      4.times do |index|
        value = values[index]?
        return PluginResult.module_crash("list index out of range") if value.nil?
        parsed << (python_int(value) || return python_int_crash(value))
      end
      {parsed[0], parsed[1], parsed[2], parsed[3]}
    end

    # Real reset_uuid_pv(): the original UUID is read BEFORE the check-mode
    # branch (so a broken pvs still fails in check mode), and an unchanged
    # UUID after pvchange is a failure carrying pvchange's rc/err/out.
    private def reset_uuid_pv(device : String, check_mode : Bool) : Bool | PluginResult
      pvs_bin = required_binary("pvs")
      return pvs_bin if pvs_bin.is_a?(PluginResult)
      pvchange_bin = required_binary("pvchange")
      return pvchange_bin if pvchange_bin.is_a?(PluginResult)

      uuid_argv = [pvs_bin, "--noheadings", "-o", "uuid", device]
      original = run(uuid_argv)
      return check_rc_failure(original) unless original.ok?
      return true if check_mode

      change = run([pvchange_bin, "-u", device])
      fresh = run(uuid_argv)
      return check_rc_failure(fresh) unless fresh.ok?
      if original.stdout.strip == fresh.stdout.strip
        return PluginResult.new(changed: false, failed: true,
          msg: "PV (#{device}) UUID change failed",
          rc: change.exit_code, err: change.stderr, out: change.stdout,
          key_order: LVG_OUT_FAIL_KEY_ORDER)
      end
      true
    end

    # Real is_autoactivation_supported(): the option string must appear in
    # the tool's own --help output, which is run with check_rc=True.
    private def autoactivation_supported?(bin : String) : Bool | PluginResult
      result = run([bin, "--help"])
      return check_rc_failure(result) unless result.ok?
      result.stdout.includes?(VG_AUTOACTIVATION_OPT)
    end

    # Real parse_vgs(): int()s pv_count and lv_count for EVERY row before
    # find_vg compares names, so a malformed row crashes the module.
    private def parse_vgs(text : String) : Array(NamedTuple(name: String, lv_count: Int32)) | PluginResult
      rows = [] of NamedTuple(name: String, lv_count: Int32)
      text.each_line do |line|
        parts = line.strip.split(';')
        # Real indexes and int()s pv_count then lv_count in that order, so a
        # short row fails at the first missing column.
        pv_count = parts[1]?
        return PluginResult.module_crash("list index out of range") if pv_count.nil?
        return python_int_crash(pv_count) if python_int(pv_count).nil?
        lv_count = parts[2]?
        return PluginResult.module_crash("list index out of range") if lv_count.nil?
        return python_int_crash(lv_count) if python_int(lv_count).nil?
        rows << {name: parts[0], lv_count: lv_count.to_i32}
      end
      rows
    end

    # Real parse_pvs(): a /dev/dm-N name is replaced by its device-mapper
    # path before it is compared with the requested devices; dmsetup
    # failing (or missing) fails the module.
    private def parse_pvs(text : String) : Array(PvEntry) | PluginResult
      entries = [] of PvEntry
      text.each_line do |line|
        parts = line.strip.split(';')
        name = parts[0]
        if name.starts_with?("/dev/dm-")
          mapper = find_mapper_device_name(name)
          return mapper if mapper.is_a?(PluginResult)
          name = mapper
        end
        # Real reads the vg_name column AFTER the dm mapping, so a malformed
        # dm row still runs (and can fail) dmsetup first.
        vg_name = parts[1]?
        return PluginResult.module_crash("list index out of range") if vg_name.nil?
        entries << PvEntry.new(name: name, vg_name: vg_name)
      end
      entries
    end

    private def find_mapper_device_name(dm_device : String) : String | PluginResult
      dmsetup_bin = required_binary("dmsetup")
      return dmsetup_bin if dmsetup_bin.is_a?(PluginResult)

      result = run([dmsetup_bin, "info", "-C", "--noheadings", "-o", "name", dm_device])
      unless result.ok?
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed executing dmsetup command.",
          rc: result.exit_code, err: result.stderr,
          key_order: LVG_FAIL_KEY_ORDER)
      end
      "/dev/mapper/" + result.stdout.rstrip
    end

    # Ansible's type=list/elements=str conversion of the pvs param.
    # check_type_list splits a STRING on "," with no trimming, turns
    # int/float into one element and only accepts a list as-is; the
    # elements=str pass then runs check_type_str over every member
    # (None -> "", bools/ints -> str(), containers -> Python repr).
    # The strings-only wire makes a literal YAML list indistinguishable
    # from the same text, so the native forms the parser marks are
    # consulted first.
    private def pvs_param : Array(String)
      return [] of String unless @params.has_key?("pvs")
      return [] of String if explicit_null_param?("pvs")
      wire = @params["pvs"]? || ""

      if native = non_string_param("pvs")
        if list = native.as_a?
          return list.map { |item| element_text(item) }
        end
      end
      if members = non_string_member_list("pvs")
        return members.map { |item| element_text(item) }
      end

      # The parser's wire for a literal list carrying containers is the
      # list's own JSON (the empty list included: "[]", the same text a
      # templated empty container renders to) - real keeps it a list, one
      # member per element.
      if wire.starts_with?('[')
        if decoded = (JSON.parse(wire).as_a? rescue nil)
          return decoded.map { |item| element_text(item) }
        end
      end

      # check_type_list("") is [""] - one empty device, which realpath
      # resolves to the cwd - not "no devices".
      return [""] if wire.empty?
      wire.split(',')
    end

    # check_type_str over one native list member.
    private def element_text(value : JSON::Any) : String
      case raw = value.raw
      when Nil                                       then "" # check_type_str approximates None as ''
      when Bool                                      then raw ? "True" : "False"
      when Int64                                     then raw.to_s
      when Float64                                   then raw.to_s
      when String                                    then raw
      when Hash(String, JSON::Any), Array(JSON::Any) then python_repr(value)
      else                                                value.to_s
      end
    end

    # Python repr() of a native member container, as to_text's simplerepr
    # would render it. Local (not the controller's ResultDisplay, which a
    # plugin binary does not carry) but the same escaping rules.
    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when String  then python_repr_string(raw)
      when Hash(String, JSON::Any)
        "{" + raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ") + "}"
      when Array(JSON::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      else value.to_s
      end
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?('\'') && !raw.includes?('"') ? "\"" : "'"
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'     then io << "\\\\"
          when '\n'     then io << "\\n"
          when '\r'     then io << "\\r"
          when '\t'     then io << "\\t"
          when quote[0] then io << '\\' << char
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

    # Python int() over an lv_count/pv display column: Python accepts
    # surrounding whitespace and a sign, and rejects anything else.
    private def python_int(text : String) : Int64?
      stripped = text.strip
      return nil unless stripped.matches?(/\A[+-]?\d+\z/)
      stripped.to_i64?
    end

    private def python_int_crash(text : String) : PluginResult
      PluginResult.module_crash("invalid literal for int() with base 10: '#{text}'")
    end

    # os.path.realpath: resolves symlinks without requiring the path to
    # exist (the unresolved tail is appended) and returns the cwd for "".
    # readlink -f gives up when an intermediate component is missing, so
    # fall back to realpath -m (the same "no component needs to exist"
    # semantics) and then to a lexical absolute path.
    private def realpath(device : String) : String
      # Only the trailing newline is dropped: a path ending in whitespace
      # (" " is a device real reports as "<cwd>/ ") must keep it.
      resolved = remote_exec("readlink -f -- #{Shell.single_quote(device)}")[:stdout].chomp
      return resolved unless resolved.empty?

      resolved = remote_exec("realpath -m -- #{Shell.single_quote(device)} 2>/dev/null")[:stdout].chomp
      resolved.empty? ? File.expand_path(device) : resolved
    end

    private def required_binary(name : String) : String | PluginResult
      find_required_binary(name) || PluginResult.new(changed: false, failed: true,
        msg: missing_executable_message(name))
    end

    # One argv, run through the target's shell. run_command expands
    # `$name`/`${name}` and a leading `~` in every element before the exec
    # (expand_user_and_vars, on by default), and `cmd` is the shlex-quoted
    # argv of what it actually ran - the real module passes a list and
    # reports THAT form on a check_rc failure.
    private def run(argv : Array(String)) : CommandRun
      expanded = argv.map { |arg| expand_tilde(expand_dollar_vars(arg)) }
      command = expanded.map { |arg| Shell.quote_arg(arg) }.join(' ')
      result = remote_exec(command)
      CommandRun.new(result[:exit_code], result[:stdout], result[:stderr],
        PluginHelpers::RunCommandFailure.clean_args(expanded))
    end

    # run_command(check_rc=True) failure: msg = stderr.rstrip(), plus
    # cmd/rc/stdout/stderr and their *_lines splits.
    private def check_rc_failure(result : CommandRun) : PluginResult
      PluginHelpers::RunCommandFailure.nonzero_exit(result.cmd, result.exit_code, result.stdout, result.stderr)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::LvgPlugin.new(config)
plugin.run
