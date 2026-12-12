#!/usr/bin/env crystal

require "json"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/bigint_json"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/py_set"

module Krikri
  # Firewalld info plugin - gathers firewalld zone state. Compatible with
  # Ansible's ansible.posix.firewalld_info module.
  #
  # Found by the deekayen.ping round (5460373): the module didn't exist
  # here at all, so the "Read the firewalld zone settings" task hit the
  # unavailable-module skip and its registered result carried no
  # `firewalld_info` key - the later firewalld task's
  # `ping_firewalld_info.firewalld_info.zones[zone].icmp_block_inversion`
  # lookup then died with "object of type 'dict' has no attribute
  # 'firewalld_info'" while ansible-playbook ran the same role clean.
  #
  # Backend: the real module is a thin D-Bus client - it imports
  # python-dbus + python-firewall and calls FirewallClient's
  # getZoneSettings/getZones/getDefaultZone getters, nothing else. This
  # plugin runs the same client calls through the target's own python
  # (the same imports, the same types the module's exit_json serializes:
  # ports/forward_ports/source_ports as [port, proto(, toport, toaddr)]
  # pair lists, icmp_block_inversion/masquerade/forward as real bools),
  # instead of re-deriving all of that from `firewall-cmd --info-zone`
  # text parsing. Live-verified shape against ansible.posix.firewalld_info
  # under ansible-core 2.20.7 in a firewalld 2.4.4 container.
  #
  # Failure/interpreter behavior mirrors the module's main():
  # - the interpreter is module_common's own choice: a task-level
  #   ansible_python_interpreter pin, else discovery (reported through
  #   its sys.executable, since that is what missing_required_lib names).
  # - python-dbus import gate first, python-firewall second (the module's
  #   own two fail_json checks, in that order), each with Ansible's
  #   missing_required_lib message via the shared python_lib_gate - and
  #   with the DISTRIBUTION names the module passes it ("python-dbus",
  #   "python-firewall"), not the import names.
  # - when BOTH are missing under that interpreter, the module respawns
  #   itself under ansible.posix's SYSTEM_PYTHON_INTERPRETERS (probing
  #   `import firewall` only) and re-runs there - reproduced, including
  #   the case where the respawned interpreter still lacks dbus
  #   (python-dbus failure wins there too).
  # - AttributeError during the gathering ("firewalld probably not be
  #   running...") and DBusException ("Unable to gather firewalld
  #   settings...", raised by the FirewallClient construction too - it
  #   sits inside the module's try block) become the module's exact
  #   fail_json messages; every other error is a plain module failure.
  #
  # Result (success, the module's own result-dict insertion order):
  # changed (always false - supports_check_mode, never mutates),
  # active_zones (echoed param), collected_zones, undefined_zones,
  # warnings (only when the ignored-zones note exists - exit_json drops an
  # empty warnings list - ahead of the deprecations the engine appends),
  # firewalld_info
  # {version, default_zone, zones: {<zone>: {target, icmp_block_inversion,
  # interfaces, sources, services, ports, protocols, masquerade,
  # forward_ports, source_ports, icmp_blocks, rich_rules, [forward]}}}.
  # `forward` only appears when firewalld's version is >= 0.9.0 (the
  # module's own StrictVersion gate).
  class FirewalldInfoPlugin < BasePlugin
    # ansible.posix's module_utils/_respawn.py SYSTEM_PYTHON_INTERPRETERS,
    # verbatim - the respawn probe order.
    SYSTEM_PYTHON_INTERPRETERS = [
      "/usr/bin/libexec/platform-python",
      "/usr/bin/python3",
      "/usr/bin/python2",
      "/usr/bin/python",
    ]

    def execute : PluginResult
      active_zones = true?(@params["active_zones"]?)
      zones = @params["zones"]?.try { |raw| parse_zone_list(raw) }

      # Interpreter selection, mirroring the module's import gates +
      # _respawn path (see the class comment).
      python = module_interpreter
      unless python
        return PluginResult.new(changed: false, failed: true,
          msg: Krikri.missing_required_lib_message("python-dbus", "(no python interpreter found)"))
      end

      dbus_ok = python_imports?(python, "dbus")
      firewall_ok = python_imports?(python, "firewall.client")

      if !dbus_ok && !firewall_ok
        # The module's respawn_module("firewall"): probe the system
        # interpreters for `import firewall` only, re-run there.
        SYSTEM_PYTHON_INTERPRETERS.each do |candidate|
          next unless File.executable?(candidate)
          next unless python_imports?(candidate, "firewall")
          python = candidate
          dbus_ok = python_imports?(python, "dbus")
          firewall_ok = true
          break
        end
      end

      unless dbus_ok
        gate = Krikri.missing_python_library("python-dbus", "dbus", python)
        return PluginResult.new(changed: false, failed: true, msg: gate.try(&.[:msg]) ||
                                                                   Krikri.missing_required_lib_message("python-dbus", python))
      end
      unless firewall_ok
        # The module's own gate names the DISTRIBUTION package
        # (`missing_required_lib('python-firewall')`), not the import name
        # `firewall` - issue #2621.
        gate = Krikri.missing_python_library("python-firewall", "firewall.client", python)
        return PluginResult.new(changed: false, failed: true, msg: gate.try(&.[:msg]) ||
                                                                   Krikri.missing_required_lib_message("python-firewall", python))
      end

      # 0700 dir + random name, same reasoning as py_module's own work dir.
      work_dir = File.join(Dir.tempdir, "krikri-fwinfo-#{Random::Secure.hex(8)}")
      Dir.mkdir_p(work_dir, 0o700)
      begin
        params_path = File.join(work_dir, "params.json")
        File.write(params_path, {active_zones: active_zones, zones: zones,
                                 warn_separator: ignored_zones_separator,
                                 set_order: Krikri::PyHash.fixed_seed?}.to_json)
        script_path = File.join(work_dir, "firewalld_info_probe.py")
        File.write(script_path, GATHER_SCRIPT)

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(python, {script_path, params_path}, output: stdout, error: stderr)

        # The module itself lets everything but AttributeError and
        # dbus.exceptions.DBusException escape main()'s try block, and the
        # most common escape is firewalld's own client construction: with no
        # system-bus daemon listening, FirewallClient wraps the D-Bus failure
        # in firewall.errors.FirewallError. Ansible then reports an uncaught
        # module exception ("Task failed: Module failed: <exception str>" with
        # a caused-by section) instead of the module's fail_json wording, and
        # drops the warnings/deprecations it had collected (live-verified vs
        # 2.21.6 against a target with python3-firewall but no firewalld
        # daemon, issue #1627's kpg round). The probe's traceback carries that
        # exception str, so a nonzero exit is real's crash, not a gather
        # failure to report with our own wording.
        return crash_result(stderr.to_s) unless status.success?

        # BigJson, not JSON.parse: the probe's stdout is Python result
        # data (issue #695) - a wide int must arrive as the bigint
        # marker instead of an "Invalid Int64" raise.
        data = Krikri::BigJson.parse(stdout.to_s)
        gathered_result(active_zones, data)
      rescue ex
        PluginResult.new(changed: false, failed: true,
          msg: "firewalld_info: failed to gather firewalld information: #{ex.message}")
      ensure
        FileUtils.rm_rf(work_dir)
      end
    end

    # An uncaught probe exception rendered the way Ansible's crash wrapper
    # reports a module that died: the brief is "Task failed: Module failed: "
    # plus the exception's own str(), and a Python implicit __context__ (a
    # raise inside an except block, as firewalld's D-Bus wrapper does) splits
    # the [ERROR] block into a second segment with a "<<< caused by >>>"
    # leaf. A message-less exception keeps the bare brief.
    private def crash_result(stderr : String) : PluginResult
      detail = exception_message(stderr)
      PluginResult.module_crash(detail,
        crash_context: stderr.includes?("During handling of the above exception, another exception occurred") ||
                       stderr.includes?("The above exception was the direct cause of the following exception"))
    end

    # The crash wrapper rebuilds the result from the exception alone, so the
    # deprecations firewalld_info's payload collected while importing do not
    # ride along on a crash (live-verified vs 2.21.6 through `register`: the
    # registered dict is only changed/exception/failed/msg).
    def finalize_result(result : PluginResult) : PluginResult
      return result if ModuleCrashWording.crash_msg?(result.msg) || result.msg == ModuleCrashWording::BARE
      super
    end

    # Python's traceback ends each chained exception with one line naming the
    # exception class and its str() ("firewall.errors.FirewallError: <str>").
    # Real renders str() alone (the class prefix stays out of the message), so
    # take the tail after the class on the LAST such header - the innermost
    # exception, the one Ansible's error event carries.
    private def exception_message(stderr : String) : String
      header = /\A(?:[A-Za-z_][A-Za-z0-9_]*\.)*[A-Za-z_][A-Za-z0-9_]*: (.*)\z/
      stderr.lines.reverse_each do |raw|
        line = raw.rstrip
        next if line.empty?
        if match = line.match(header)
          return match[1]
        end
        # A bare class name is Python's message-less (or multi-line) tail; the
        # message itself, if any, belongs to an earlier header line.
        return "" if line.matches?(/\A(?:[A-Za-z_][A-Za-z0-9_]*\.)*[A-Za-z_][A-Za-z0-9_]*\z/)
        # Anything else (indented traceback text, a warning) is not the
        # exception tail; keep looking.
      end
      ""
    end

    # The interpreter the module runs under, as module_common's _get_shebang
    # resolves it: a task-level ansible_python_interpreter pin wins over
    # discovery, because that is the interpreter the module executes under -
    # so its import gate, its probe and the sys.executable its
    # missing_required_lib message names are all that interpreter's. Running
    # discovery alone reported `/usr/bin/python3.13` on a host pinned to
    # `/usr/bin/python3` (issue #2621).
    private def module_interpreter : String?
      Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python
    end

    # The probe's parsed stdout turned into the module's result: the
    # probe-level failure shape first, else the exit_json kwargs/result
    # insertion order. No msg key on the success shape: a success
    # exit_json never passes one.
    private def gathered_result(active_zones : Bool, data : JSON::Any) : PluginResult
      unless data["ok"]?.try(&.as_bool?)
        return PluginResult.new(changed: false, failed: true, msg: data["msg"].as_s)
      end

      # exit_json POPS the module's `warnings` kwarg and re-adds the list only
      # when the module collected at least one of them (AnsibleModule's
      # _return_formatted), so a run that ignored no zone registers no
      # `warnings` key at all - `{{ result | to_json }}` showed the difference
      # against real even though the display path prints nothing either way
      # (issue #2621). Position matters too: when present the list sits ahead
      # of `deprecations` and the module's own kwargs, exactly where real's
      # controller puts it.
      warnings = data["warnings"].as_a?
      warned = warnings && !warnings.empty?
      key_order = ["changed", "active_zones", "collected_zones", "undefined_zones"]
      key_order << "warnings" if warned
      key_order << "firewalld_info"

      result = PluginResult.new(
        changed: false,
        failed: false,
        key_order: key_order,
        active_zones: JSON::Any.new(active_zones),
        collected_zones: data["collected_zones"],
        undefined_zones: data["undefined_zones"],
        firewalld_info: data["firewalld_info"],
      )
      result.extra["warnings"] = JSON::Any.new(warnings) if warnings && !warnings.empty?
      # Only the 2.1.x module line passes `warnings` to exit_json (see
      # the helper's own comment) - a 2.2.x one triggers no deprecation,
      # the same release gate mount.cr's identical helper takes.
      add_exit_json_warnings_deprecation(result) if resolved_collection_version_before?(2, 2, 0)
      result
    end

    # ansible.posix 2.2.0 moved the ignored-zones note out of the exit_json
    # `warnings` kwarg into module.warn(... % ", ".join(...)), so a 2.2.x
    # collection prints a space after each comma where 2.1.x used ','.
    private def ignored_zones_separator : String
      resolved_collection_version_before?(2, 2, 0) ? "," : ", "
    end

    private def python_imports?(interpreter : String, import_stmt : String) : Bool
      Process.run(interpreter, {"-c", "import #{import_stmt}"},
        output: Process::Redirect::Close, error: Process::Redirect::Close).success?
    rescue
      false
    end

    # The exact stderr text ansible-core 2.19 renders for this deprecation
    # (see mount.cr's identical helper - same shape, same reason: the
    # module passes its `warnings` list to exit_json, which ansible-core
    # 2.19's _return_formatted deprecates outright; the structured entry
    # rides every SUCCESS result into registered vars, live-verified
    # against 2.19.11). Called only for the 2.1.x module line, whose
    # result carries that kwarg - see the gather path's own gate.
    CORE_WARNINGS_DEPRECATION_TEXT = "Passing `warnings` to `exit_json` or `fail_json` is deprecated. " \
                                     "This feature will be removed from ansible-core version 2.23. " \
                                     "Use `AnsibleModule.warn` instead."

    private def add_exit_json_warnings_deprecation(result : PluginResult) : Nil
      # The entry's key order is the one ansible-core's AnsibleModule.deprecate
      # builds - msg, collection_name, version, deprecator - which is what a
      # registered `{{ result | to_json }}` shows; this helper used to emit
      # collection_name/deprecator first (issue #2621, mount.cr's own copy of
      # the same entry already had it right).
      result.extra["deprecations"] = JSON.parse([{
        "msg"             => "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
        "collection_name" => "ansible.builtin",
        "version"         => "2.23",
        "deprecator"      => {"resolved_name" => "ansible.builtin", "type" => nil},
      }].to_json)
      result.extra["_ansible_core_deprecations"] = JSON.parse([CORE_WARNINGS_DEPRECATION_TEXT].to_json)
    end

    # The whole-value `{{ list_var }}` form arrives as the JSON the wire
    # serialized it to; a bare string is Ansible's own type:list
    # comma-split (see find.cr's parse_list_param for the same shape).
    private def parse_zone_list(raw : String) : Array(String)
      trimmed = raw.strip
      if trimmed.starts_with?('[') && trimmed.ends_with?(']')
        parsed = begin
          Array(String).from_json(trimmed)
        rescue
          nil
        end
        return parsed.map(&.strip).reject(&.empty?) if parsed
      end
      trimmed.split(",").map(&.strip).reject(&.empty?)
    end

    # The gathering half of ansible.posix.firewalld_info's main(), verbatim
    # call-for-call (FirewallClient construction INSIDE the try, the
    # version/default-zone pair first, the StrictVersion 'forward' gate,
    # the two exception messages byte-for-byte). Emits one JSON object on
    # stdout; stderr is ignored (the module's warnings would land in
    # Ansible's warning channel, not the result).
    GATHER_SCRIPT = <<-PYTHON
      import json
      import sys

      import dbus
      import firewall.client as fw_client
      import firewall.config as fw_config


      def version_ge(version, other):
          def parts(value):
              return [int(p) for p in value.split(".")]

          left, right = parts(version), parts(other)
          width = max(len(left), len(right))
          left += [0] * (width - len(left))
          right += [0] * (width - len(right))
          return left >= right


      def main():
          with open(sys.argv[1]) as handle:
              params = json.load(handle)
          active_zones = params.get("active_zones", False)
          zones_param = params.get("zones")
          warn_separator = params.get("warn_separator", ",")
          # True when the run pins CPython's string hash secret
          # (PYTHONHASHSEED=0, what the benchmark rounds export for both
          # engines). It is the only seed whose set order krikri reproduces
          # - see Krikri::PyHash - and this probe IS a CPython process with
          # that same seed, so the module's own expressions below reproduce
          # its order byte for byte.
          set_order = params.get("set_order", False)

          firewalld_info = {}
          warn = []
          collected_zones = []
          undefined_zones = []
          try:
              client = fw_client.FirewallClient()
              firewalld_info["version"] = fw_config.VERSION
              firewalld_info["default_zone"] = client.getDefaultZone()

              zones_info = {}
              if active_zones:
                  collected_zones = list(client.getActiveZones().keys())
              elif zones_param:
                  all_zones = client.getZones()
                  specified = list(zones_param)
                  # firewalld_info.py builds both lists with set algebra:
                  #   collect_zones = list(set(specified_zones) & set(all_zones))
                  #   ignore_zones  = list(set(specified_zones) - set(collect_zones))
                  # so a repeated zone collapses to ONE entry (krikri used to
                  # echo the repeat) and the order is CPython's set-table
                  # order. Under a pinned seed that order is stable and this
                  # process reproduces it exactly; with a random secret two
                  # real runs disagree with each other, so krikri keeps the
                  # declared order (deduped - one of real's possible outputs)
                  # instead of inventing a third one. Issue #2621.
                  if set_order:
                      collected_zones = list(set(specified) & set(all_zones))
                      undefined_zones = list(set(specified) - set(collected_zones))
                  else:
                      collected_zones = list(dict.fromkeys(z for z in specified if z in all_zones))
                      undefined_zones = list(dict.fromkeys(z for z in specified if z not in all_zones))
                  if undefined_zones:
                      warn.append(
                          "Please note: zone:(%s) have been ignored in the gathering process."
                          % warn_separator.join(undefined_zones)
                      )
              else:
                  collected_zones = list(client.getZones())

              for zone in collected_zones:
                  zone_settings = client.getZoneSettings(zone)
                  zone_info = {}
                  zone_info["target"] = zone_settings.getTarget()
                  zone_info["icmp_block_inversion"] = zone_settings.getIcmpBlockInversion()
                  zone_info["interfaces"] = list(zone_settings.getInterfaces())
                  zone_info["sources"] = list(zone_settings.getSources())
                  zone_info["services"] = list(zone_settings.getServices())
                  zone_info["ports"] = [list(p) for p in zone_settings.getPorts()]
                  zone_info["protocols"] = list(zone_settings.getProtocols())
                  zone_info["masquerade"] = zone_settings.getMasquerade()
                  zone_info["forward_ports"] = [
                      list(p) for p in zone_settings.getForwardPorts()
                  ]
                  zone_info["source_ports"] = [
                      list(p) for p in zone_settings.getSourcePorts()
                  ]
                  zone_info["icmp_blocks"] = list(zone_settings.getIcmpBlocks())
                  zone_info["rich_rules"] = list(zone_settings.getRichRules())
                  if version_ge(firewalld_info["version"], "0.9.0"):
                      zone_info["forward"] = zone_settings.getForward()
                  zones_info[zone] = zone_info
              firewalld_info["zones"] = zones_info
          except AttributeError as err:
              json.dump(
                  {
                      "ok": False,
                      "msg": "firewalld probably not be running, Or the following method "
                      "is not supported with your python-firewall version. (Error: %s)"
                      % str(err),
                  },
                  sys.stdout,
              )
              return
          except dbus.exceptions.DBusException as err:
              json.dump(
                  {
                      "ok": False,
                      "msg": "Unable to gather firewalld settings. "
                      "You may need to run as the root user or use become. (Error: %s)"
                      % str(err),
                  },
                  sys.stdout,
              )
              return

          json.dump(
              {
                  "ok": True,
                  "collected_zones": collected_zones,
                  "undefined_zones": undefined_zones,
                  "warnings": warn,
                  "firewalld_info": firewalld_info,
              },
              sys.stdout,
          )


      main()
      PYTHON
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::FirewalldInfoPlugin.new(config)
plugin.run
