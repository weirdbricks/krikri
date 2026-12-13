#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/virsh_net"

module Krikri
  # virt_net plugin (community.libvirt.virt_net) - manages libvirt
  # networks through the `virsh` CLI, mirroring the Ansible module's
  # core() control flow exactly (Ansible module source read, not assumed).
  #
  # Params: name (aliases network), state (active/inactive/present/
  # absent/undefined), command (define/create/start/stop/destroy/
  # undefine/get_xml/list_nets/facts/info/status/modify), uri (default
  # qemu:///system), xml, autostart.
  #
  # Real-module quirks ported deliberately:
  # - argument-spec validation (state/command choices, required_if
  #   name for the entry commands, an unsupported or wrong-typed option)
  #   fires at AnsibleModule construction time - BEFORE the libvirt
  #   import probe - so an invalid choice fails with parameters.py
  #   wording on a host with no libvirt at all, never with the import
  #   message. `virt_net` is a BARE AVAILABLE_PLUGINS entry, so its spec
  #   is keyed by that bare name in data/argspecs.json
  #   (scripts/gen_argspecs.py's spec_sources reads it from the
  #   MODULE_ALIASES FQCN's module file).
  # - `state:` RETURNS before the `command:` and `autostart:` sections
  #   run - `state: active, autostart: yes` (mattgeddes.libvirt_kvm's
  #   own "libvirt networks running state" task, round 410102) never
  #   touches autostart in Ansible either. `autostart:` alone (no
  #   state/command) is the spelling that actually toggles it.
  # - `command: define` on an already-defined network is a silent
  #   no-op (only defines when the network is missing), and
  #   `command: modify` defines it too when missing.
  # - every state branch that changed something registers Ansible's own
  #   `msg`: `res['msg'] = v.start/destroy/undefine/set_autostart(...)`,
  #   i.e. the libvirt error code 0 as a NATIVE int, positioned right
  #   after `changed` (round996005 virt_net_start/virt_net_stop
  #   registered {changed: true, msg: 0, failed: false}). create(),
  #   destroy() and the entry-not-found half of undefine() exit from
  #   INSIDE the method under --check, which is why only those arms drop
  #   the msg; undefine()'s found arm has no check-mode gate and really
  #   removes the network under --check too.
  # - modify implements the Ansible module's only supported section: a
  #   single `<host mac=... name=... ip=.../>` DHCP entry added last
  #   (virsh net-update), idempotent on mac; anything else fails with
  #   the Ansible module's "updating this is not supported yet" message.
  # - facts()/info() register only the fact keys the network's XML
  #   actually carries: forward_mode/domain/macaddress are each skipped
  #   when their element is absent, never null. info() also ignores a
  #   supplied name and registers its dict at the TOP level (`networks`),
  #   since core() only wraps a NON-dict result under the command key.
  #
  # Not implemented: the facts/info `dhcp_leases` entry (needs a
  # live-network handle the CLI does not expose in a stable form) - see
  # KNOWN_MISSING.md.
  class VirtNetPlugin < BasePlugin
    private ENTRY_COMMANDS = %w[create status start stop undefine destroy get_xml define modify]
    private HOST_COMMANDS  = %w[list_nets facts info]
    private STATE_CHOICES  = %w[active inactive present absent]

    def execute : PluginResult
      name = @params["name"]? || @params["network"]?
      state = @params["state"]?
      command = @params["command"]?
      uri = @params["uri"]? || "qemu:///system"
      xml = @params["xml"]?
      autostart = @params["autostart"]? ? true?(@params["autostart"]?) : nil
      check_mode = true?(@params["_ansible_check_mode"]?)

      # AnsibleModule construction - choices for state/command and
      # the required_if name for the entry commands all fire here,
      # before the HAS_VIRT probe below (Ansible fails "value of state
      # must be one of: ..." on a libvirt-less host for an invalid
      # choice, with the import message reserved for valid arguments).
      if state && !STATE_CHOICES.includes?(state)
        return fail("value of state must be one of: #{STATE_CHOICES.join(", ")}, got: #{state}")
      end
      all_commands = ENTRY_COMMANDS + HOST_COMMANDS
      if command && !all_commands.includes?(command)
        return fail("value of command must be one of: #{all_commands.join(", ")}, got: #{command}")
      end
      if command && ENTRY_COMMANDS.includes?(command) && !name
        return fail("command is #{command} but all of the following are missing: name")
      end

      # Ansible's HAS_VIRT probe - on a host with no libvirt the
      # Ansible module fails up front with this exact message (its python
      # binding isn't importable), after argument validation.
      # The CLI equivalent is the virsh binary itself being absent.
      return fail("The `libvirt` module is not importable. Check the requirements.") unless executable_in_path?("virsh")

      if state && command == "list_nets"
        nets = list_nets(uri).select { |net| net_state(uri, net) == state }
        return ok(false, "list_nets", JSON::Any.new(nets.map { |net| JSON::Any.new(net) }))
      end

      if state
        return fail("state change requires a specified name") unless name

        changed = false
        # Ansible's core() puts the libvirt return value itself into `msg`
        # on every state branch that changed anything:
        # `res['msg'] = v.start(name)` / `v.destroy(name)` /
        # v.undefine(name) - each of those returns what
        # network.create()/destroy()/undefine() returned, i.e. the
        # libvirt error code 0 as a NATIVE int (round996005
        # virt_net_start/virt_net_stop: registered
        # {changed: true, msg: 0, failed: false}). Never set in check
        # mode: Ansible's conn.create/destroy/undefine exit_json(changed=
        # True) from INSIDE the method there, so no msg key exists at
        # all (round994002 virt_net_check).
        libvirt_rc : JSON::Any? = nil
        case state
        when "active"
          if net_state(uri, name) != "active"
            changed = true
            if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-start", name), check_mode)
              return res
            end
            libvirt_rc = JSON::Any.new(0) unless check_mode
          end
        when "present"
          unless net_exists?(uri, name)
            return fail("network '#{name}' not present, but xml not specified") unless xml
            if res = define_network(uri, xml, check_mode)
              return res
            end
            # Ansible REPLACES res here (res = {'changed': True, 'created':
            # name}), so the defined network's name is registered. Under
            # --check define_from_xml exits INSIDE the method
            # (exit_json(changed=True)) before core() gets to that line, so
            # only a real define carries the created key (issue #2635).
            res = ok(true)
            res.extra["created"] = JSON::Any.new(name) unless check_mode
            return res
          end
        when "inactive"
          if net_exists?(uri, name) && net_state(uri, name) != "inactive"
            changed = true
            if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-destroy", name), check_mode)
              return res
            end
            libvirt_rc = JSON::Any.new(0) unless check_mode
          end
        when "absent", "undefined"
          if net_exists?(uri, name)
            if net_state(uri, name) != "inactive"
              # destroy()'s check-mode branch exits INSIDE the method with
              # exit_json(changed=True), so a --check run over an ACTIVE
              # network stops right there - it neither destroys nor
              # undefines anything.
              return ok(true) if check_mode
              if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-destroy", name), check_mode)
                return res
              end
            end
            changed = true
            # undefine() has no check-mode gate on its found arm, so real
            # REMOVES the network under --check too (verified against
            # 2.21.6: only the entry-not-found arm consults check_mode).
            # Its rc becomes the registered msg in both modes.
            if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-undefine", name), false)
              return res
            end
            libvirt_rc = JSON::Any.new(0)
          end
        else
          return fail("unexpected state #{state}")
        end

        return ok(changed, nil, nil, nil, nil, libvirt_rc)
      end

      if command
        if ENTRY_COMMANDS.includes?(command)
          return fail("#{command} requires 1 argument: name") unless name

          case command
          when "define", "modify"
            return fail("#{command} requires xml argument") unless xml
            unless net_exists?(uri, name)
              if res = define_network(uri, xml, check_mode)
                return res
              end
              res = ok(true)
              # define_from_xml's check-mode branch exits inside the method
              # with exit_json(changed=True), before core() sets created.
              res.extra["created"] = JSON::Any.new(name) unless check_mode
              return res
            end
            if command == "modify"
              mod = modify_network(uri, name, xml, check_mode)
              return mod if mod.is_a?(PluginResult)
              res = ok(mod)
              res.extra["modified"] = JSON::Any.new(name)
              return res
            end
            return ok(false)
          when "create", "start"
            if net_state(uri, name) == "active"
              return command_result(command, JSON::Any.new(nil))
            end
            if check_mode
              # Real start()/create(): the check-mode branch exits INSIDE
              # the method with exit_json(changed=True).
              return ok(true)
            end
            if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-start", name), check_mode)
              return res
            end
            return command_result(command, JSON::Any.new(0))
          when "stop", "destroy"
            if net_state(uri, name) == "active"
              if check_mode
                return ok(true)
              end
              if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-destroy", name), check_mode)
                return res
              end
              return command_result(command, JSON::Any.new(0))
            end
            return command_result(command, JSON::Any.new(nil))
          when "undefine"
            if net_exists?(uri, name)
              # undefine() only gates its entry-NOT-found arm on
              # check_mode, so a found network is really removed under
              # --check as well (issue #2635: krikri used to skip it and
              # leave the network behind).
              if res = run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-undefine", name), false)
                return res
              end
              return command_result(command, JSON::Any.new(0))
            end
            # ...and that gated arm answers with a bare
            # exit_json(changed=found), so --check on a missing network
            # registers no undefine key at all; outside check mode the
            # method falls through and core() wraps its None.
            return ok(false) if check_mode
            return command_result(command, JSON::Any.new(nil))
          when "get_xml"
            rc, stdout_text, err = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-dumpxml", name))
            return fail(virsh_error_msg(err)) unless rc == 0
            return command_result(command, JSON::Any.new(stdout_text))
          when "status"
            # Real get_status(): non-check mode lets find_entry's
            # EntryNotFound escape to fail_json ("network %s not found"),
            # while the check-mode branch catches it and answers with
            # ENTRY_STATE_ACTIVE_MAP.get("inactive", "unknown") - and
            # since the map's keys are 0/1, that fallback is "unknown".
            unless net_exists?(uri, name)
              return command_result(command, JSON::Any.new("unknown")) if check_mode
              return fail("network #{name} not found")
            end
            return command_result(command, JSON::Any.new(net_state(uri, name)))
          end
        elsif HOST_COMMANDS.includes?(command)
          case command
          when "list_nets"
            return ok(false, command, JSON::Any.new(list_nets(uri).map { |net| JSON::Any.new(net) }))
          when "facts"
            # Only facts() is handed the name; it looks the network up and
            # lets EntryNotFound escape to main()'s except, so an unknown
            # name fails the task instead of answering "unknown" facts.
            if name && !net_exists?(uri, name)
              return fail("network #{name} not found")
            end
            networks = gather_facts(uri, name)
            return ok(false, nil, nil, "ansible_facts", JSON::Any.new({"ansible_libvirt_networks" => networks}))
          when "info"
            # core() calls info() with NO argument (a name is ignored) and
            # info() returns a dict, so it is registered as
            # {'networks': ...} at the top level - never wrapped under the
            # command's own key the way a string/list result is.
            return ok(false, nil, nil, "networks", gather_facts(uri, nil))
          end
        else
          return fail("Command #{command} not recognized")
        end
      end

      if !autostart.nil?
        return fail("state change requires a specified name") unless name

        current = net_info(uri, name)[:autostart]
        if current != autostart
          cmd = Krikri::PluginHelpers::VirshNet.virsh(uri, "net-autostart", name)
          cmd << "--disable" unless autostart
          if res = run!(cmd, check_mode)
            return res
          end
          # Ansible registers set_autostart()'s return value as msg - the
          # libvirt rc 0 as a NATIVE int - exactly like the state branches.
          # Under --check the method exits from INSIDE itself
          # (exit_json(changed=True)) or returns None, so only a real
          # toggle carries the key (issue #2635: krikri dropped it in both
          # modes).
          return ok(true, nil, nil, nil, nil, check_mode ? nil : JSON::Any.new(0))
        end
        return ok(false)
      end

      fail("expected state or command parameter to be specified")
    end

    private def fail(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def executable_in_path?(binary : String) : Bool
      ENV.fetch("PATH", "").split(':').any? do |dir|
        exe = File.join(dir, binary)
        File.exists?(exe) && File::Info.executable?(exe)
      end
    end

    # msg_native carries Ansible's NATIVE-typed `msg` (the libvirt error
    # code integer its state branches pass straight through); nil keeps
    # the string msg (which PluginResult then drops when empty, exactly
    # like Ansible's absent msg key).
    private def ok(changed : Bool, command : String? = nil, command_value : JSON::Any? = nil, facts_key : String? = nil, facts_value : JSON::Any? = nil, msg_native : JSON::Any? = nil) : PluginResult
      res = PluginResult.new(changed: changed, failed: false, msg: "", native_msg: msg_native)
      if command && command_value
        res.extra[command] = command_value
      elsif facts_key && facts_value
        res.extra[facts_key] = facts_value
      end
      res
    end

    # Ansible's ENTRY_COMMANDS command results are exit_json(**{command:
    # value}) with NO `changed` key at all - core() only sets
    # res['changed'] on the state branch and the define/modify branches
    # (round 994002 kop_misc2 helper_undefine: registered undefine,
    # failed, changed). The task executor backfills failed, then
    # changed, at the tail.
    private def command_result(command : String, value : JSON::Any) : PluginResult
      res = PluginResult.new(changed: false, failed: false, omit_changed: true, key_order: [command])
      res.extra[command] = value
      res
    end

    private def net_exists?(uri : String, name : String) : Bool
      capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-info", name))[0] == 0
    end

    private def net_info(uri : String, name : String) : NamedTuple(active: Bool?, autostart: Bool?, persistent: Bool?, bridge: String?)
      rc, stdout_text, _ = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-info", name))
      return {active: nil, autostart: nil, persistent: nil, bridge: nil} unless rc == 0
      Krikri::PluginHelpers::VirshNet.parse_net_info(stdout_text)
    end

    private def net_state(uri : String, name : String) : String
      active = net_info(uri, name)[:active]
      active.nil? ? "inactive" : (active ? "active" : "inactive")
    end

    # Ansible's find_entry(-1) concatenates conn.listNetworks() with
    # conn.listDefinedNetworks(), so list_nets returns every ACTIVE network
    # first and only then the inactive ones - a single `net-list --all`
    # interleaves them in libvirt's own order instead (issue #2635).
    private def list_nets(uri : String) : Array(String)
      rc, active_out, _ = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-list", "--name"))
      return [] of String unless rc == 0
      names = split_net_names(active_out)
      rc, inactive_out, _ = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-list", "--inactive", "--name"))
      names += split_net_names(inactive_out) if rc == 0
      names
    end

    private def split_net_names(output : String) : Array(String)
      output.split("\n").map(&.strip).reject(&.empty?)
    end

    private def define_network(uri : String, xml : String, check_mode : Bool) : PluginResult?
      return nil if check_mode
      tmp = File.tempfile("krikri-virt-net", ".xml")
      tmp.print(xml)
      tmp.close
      begin
        run!(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-define", tmp.path), false)
      ensure
        File.delete?(tmp.path)
      end
    end

    # The Ansible module's modify(): finds the DHCP <host> entry with the
    # same mac in the network's XML and adds (ADD_LAST) or rewrites it.
    # A same-mac host with matching name AND ip is a no-op. A PluginResult
    # return is that method's fail_json: 'updating this is not supported
    # yet <xml>' is raised from INSIDE modify() upstream, so it reaches the
    # task as the module's own msg - a raise here would instead surface as
    # krikri's "Plugin execution failed: ..." wrapper (issue #2635).
    private def modify_network(uri : String, name : String, xml : String, check_mode : Bool) : Bool | PluginResult
      rc, dump, err = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-dumpxml", name))
      raise "Cannot get network XML: #{err.strip}" unless rc == 0

      requested = Krikri::PluginHelpers::VirshNet.parse_dhcp_hosts(xml).first?
      return fail("updating this is not supported yet #{xml}") unless requested

      existing = Krikri::PluginHelpers::VirshNet.parse_dhcp_hosts(dump).find { |host| host.mac == requested.mac }
      if existing && existing.name == requested.name && existing.ip == requested.ip
        return false
      end

      cmd = Krikri::PluginHelpers::VirshNet.net_update_command(uri, name, xml, net_state(uri, name) == "active")
      return fail("updating this is not supported yet #{xml}") unless cmd
      if res = run!(cmd, check_mode)
        return res
      end
      true
    end

    private def gather_facts(uri : String, single : String?) : JSON::Any
      entries = single ? [single] : list_nets(uri)
      results = Hash(String, JSON::Any).new
      entries.each do |net|
        info = net_info(uri, net)
        rc, dump, _ = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-dumpxml", net))
        xml = rc == 0 ? dump : ""

        # Ansible's facts() assigns the four always-present keys first and
        # then only sets forward_mode/domain/macaddress when the matching
        # xpath finds an element (each getter raises ValueError when it
        # does not, and facts() skips the key on that). A network with no
        # <forward>/<domain>/<mac> therefore has NO such key - never a null
        # (issue #2635: `when: net.macaddress is defined` answered
        # differently on the two engines).
        facts = {
          "autostart"  => JSON::Any.new(info[:autostart].nil? ? "unknown" : (info[:autostart] == true ? "yes" : "no")),
          "persistent" => JSON::Any.new(info[:persistent].nil? ? "unknown" : (info[:persistent] == true ? "yes" : "no")),
          "state"      => JSON::Any.new(info[:active].nil? ? "unknown" : (info[:active] == true ? "active" : "inactive")),
          "bridge"     => (b = info[:bridge]) ? JSON::Any.new(b) : JSON::Any.new(nil),
        } of String => JSON::Any

        rc, uuid_out, _ = capture(Krikri::PluginHelpers::VirshNet.virsh(uri, "net-uuid", net))
        facts["uuid"] = JSON::Any.new(rc == 0 ? uuid_out.strip : "")
        # Ansible also registers dhcp_leases here (network.DHCPLeases() /
        # libvirt's own lease structs); the virsh CLI's net-dhcp-leases
        # table cannot reproduce expirytime, prefix and type faithfully, so
        # that key stays a documented limit (KNOWN_MISSING.md).
        if fm = Krikri::PluginHelpers::VirshNet.parse_forward_mode(xml)
          facts["forward_mode"] = JSON::Any.new(fm)
        end
        if dm = Krikri::PluginHelpers::VirshNet.parse_domain(xml)
          facts["domain"] = JSON::Any.new(dm)
        end
        if ma = Krikri::PluginHelpers::VirshNet.parse_macaddress(xml)
          facts["macaddress"] = JSON::Any.new(ma)
        end

        results[net] = JSON::Any.new(facts)
      end
      JSON::Any.new(results)
    end

    private def capture(cmd : Array(String)) : {Int32, String, String}
      out_io = IO::Memory.new
      err_io = IO::Memory.new
      status = Process.run(cmd[0], cmd[1..], output: out_io, error: err_io)
      {status.success? ? 0 : 1, out_io.to_s, err_io.to_s}
    end

    # Real talks to libvirt through its python bindings and reports
    # libvirt's own error text verbatim (EntryNotFound's
    # "network %s not found" for a missing network, str(libvirtError)
    # for everything else). virsh instead wraps the same errors as
    # "error: " lines, with an extra "Failed to ... from <tmpfile>"
    # headline on the define path - strip those wrappers so the
    # registered msg matches Ansible's (round 995005 virt_net_define/
    # start/get_xml/fail).
    private def virsh_error_msg(err : String) : String
      lines = err.strip.split("\n").map(&.sub(/^error: /, "")).reject(&.empty?)
      if line = lines.find(&.starts_with?("failed to get network '"))
        if name = line[/\Afailed to get network '(.*)'\z/, 1]
          return "network #{name} not found"
        end
      end
      lines.reject(&.starts_with?("Failed to ")).join("\n")
    end

    private def run!(cmd : Array(String), check_mode : Bool) : PluginResult?
      return nil if check_mode
      rc, _, err = capture(cmd)
      return nil if rc == 0
      fail(virsh_error_msg(err))
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::VirtNetPlugin.new(config)
plugin.run
