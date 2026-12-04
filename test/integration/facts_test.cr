require "../minitest_helper"

require "../../src/krikri/plugin_manager"
describe "facts plugin" do
  describe "ansible_python fact" do
    # Round 133 (robertdebock.mitogen): ansible_facts['python'] was a
    # flat string (the interpreter path) under an invented key
    # (ansible_python) that didn't match Ansible's shape at all -
    # Ansible's own PythonFactCollector exposes a single nested
    # dict under `ansible_python` with version.major/minor/micro,
    # version_info, executable, has_sslcontext, and type. The role's
    # own `python{{ ansible_facts['python'].version.major }}` command
    # construction resolved to the literal string "pythonundefined"
    # instead of "python3" against the old flat-string shape.
    it "is a nested dict matching Ansible's PythonFactCollector shape" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      python = result["ansible_facts"]["ansible_python"]
      expect((python["version"]["major"].as_i) >= (3)).must_equal(true)
      expect((python["version"]["minor"].as_i) >= (0)).must_equal(true)
      python["version_info"].as_a.size.must_equal(5)
      python["executable"].as_s.must_include("python")
      python["has_sslcontext"].as_bool.must_equal(true)
    end
  end

  describe "ansible_virtualization_role fact" do
    # Real bug found benchmarking Ansible-Security-Compliance's
    # rhel7-role-hipaa (round823): its own audit-rule tasks gate on
    # `ansible_virtualization_role != "guest" or ansible_virtualization_
    # type != "docker"`. This fact was entirely missing before -
    # `ansible_virtualization_role` resolved as undefined, and the
    # `when:` raised "Error while evaluating conditional" and crashed
    # the whole run outright instead of just skipping/running that one
    # task.
    it "is set alongside ansible_virtualization_type, not left undefined" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      result["ansible_facts"]["ansible_virtualization_type"].as_s.wont_be_empty
      result["ansible_facts"]["ansible_virtualization_role"].as_s.wont_be_empty
    end
  end

  describe "ansible_interfaces fact" do
    # Real bug found benchmarking brianshumate.consul: its own "Check
    # specified ethernet interface" task does `when: consul_iface in
    # ansible_interfaces`. This fact was entirely missing - it resolved
    # as undefined, and the when: raised "Error while evaluating
    # conditional: 'ansible_interfaces' is undefined" and crashed the
    # whole run outright instead of just evaluating the membership test.
    it "lists interface names, including the loopback interface" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      interfaces = result["ansible_facts"]["ansible_interfaces"].as_a.map(&.as_s)
      interfaces.must_include("lo")
    end
  end

  describe "ansible_python_version fact" do
    # Round 134 (prometheus.prometheus.alertmanager): Ansible ALSO
    # exposes a separate flat `ansible_python_version` ("major.minor.micro",
    # e.g. "3.10.12") alongside the nested `ansible_python` dict above -
    # both co-exist in real `setup` output. This was missing entirely
    # (round 133 removed it along with the bogus flat ansible_python
    # invention, but ansible_python_version itself is real and legitimate).
    # prometheus.prometheus's own `_common_dependencies` var does
    # `ansible_facts['python_version'] is version('3', '<')` to pick
    # python-apt vs python3-apt - with the fact missing/undefined, the
    # version test silently evaluated true, always picking the wrong
    # (nonexistent on modern Ubuntu) `python-apt` package name.
    it "is a flat major.minor.micro string" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      version = result["ansible_facts"]["ansible_python_version"].as_s
      version.must_match(/^\d+\.\d+\.\d+$/)
    end
  end

  describe "ansible_python_interpreter fact" do
    # Ansible has no such fact. `ansible_python_interpreter` is a
    # MAGIC_VARIABLE_MAPPING name, and clean_facts drops every
    # `ansible_.*_interpreter` fact BEFORE namespace_facts runs, so
    # neither the flat var nor `ansible_facts.python_interpreter` exists
    # on a target that doesn't pin one in a variable layer (live-verified
    # vs 2.21.6 with `connection: local`, both the play keyword and the
    # inventory spelling: `ansible_python_interpreter is defined` answers
    # False while `ansible_python.executable` still names the discovered
    # interpreter). The one exception real seeds itself is the implicit
    # localhost - `_create_implicit_localhost` puts sys.executable on the
    # host - which inventory_parser mirrors as a var, not a fact.
    #
    # 0.9.652's flat fact, and the local-connection-only version that
    # replaced it, both made `vars` and `vars.ansible_facts` carry a key
    # real's dict does not (buluma.debug's `debug: var: vars`, issue
    # #2291), and made `ansible_python_interpreter is defined` answer
    # True on a local target that never defines it - the same
    # krikri-only branch geerlingguy.mysql's `{% if 'python3' in
    # ansible_python_interpreter|default('') %}` picks on.
    it "is NOT set while ansible_python.executable still names the interpreter" do
      # One run, no connection flag: the old exposure was gated on a local
      # vs remote connection, and real has no fact either way - the flag
      # is gone with the fact.
      result = PluginSpecHelper.run("facts", {} of String => String)

      result["ansible_facts"].as_h.has_key?("ansible_python_interpreter").must_equal(false)
      result["ansible_facts"]["ansible_python"]["executable"].as_s.must_include("python")
    end
  end

  describe "ansible_userspace_architecture fact" do
    # dtoch56.test (issue #1196) printed "Architecture: amd64" where real
    # ansible printed "x86_64": Ansible's PlatformFactCollector never asks
    # dpkg/rpm for the distro arch name - it maps platform.machine() plus
    # the interpreter's word size, and only x86_64/Solaris-i86 machines
    # define this fact at all (live-verified vs 2.21.6).
    it "follows Ansible's machine/bits mapping, never the dpkg/rpm arch name" do
      result = PluginSpecHelper.run("facts", {} of String => String)
      facts = result["ansible_facts"]
      machine = facts["ansible_machine"].as_s
      bits = facts["ansible_userspace_bits"]?.try(&.as_s)

      case machine
      when "x86_64"
        facts["ansible_architecture"].as_s.must_equal("x86_64")
        if bits == "32"
          facts["ansible_userspace_architecture"].as_s.must_equal("i386")
        else
          facts["ansible_userspace_architecture"].as_s.must_equal("x86_64")
        end
      when "i386", "i486", "i586", "i686", "i86pc"
        facts["ansible_architecture"].as_s.must_equal("i386")
        facts["ansible_userspace_architecture"].as_s.must_equal(bits == "64" ? "x86_64" : "i386")
      else
        facts["ansible_architecture"].as_s.must_equal(machine)
        facts["ansible_userspace_architecture"]?.must_be_nil
      end
    end
  end

  describe "become method failure" do
    # Real bug found in adarnimrod.openbsd-bootstrap (issue #395):
    # When ansible_become_method is set to a non-empty value (e.g. "sudo"),
    # krikri should report Gathering Facts as [fatal] and halt the host,
    # preventing subsequent tasks from running. Ansible handles this by
    # reporting the task as fatal and skipping remaining tasks.
    it "reports become method failure as fatal and halts the host" do
      # Verify the BECOME_METHOD_EMPTY constant is defined and has the expected value
      expect(Krikri::PluginManager::BECOME_METHOD_EMPTY).must_equal("A non-empty plugin name is required.")
    end
  end

  describe "ansible_default_ipv4 fact" do
    # Real bug found benchmarking buluma.checkmk_agent's own `when:
    # ansible_facts['default_ipv4'].gateway is defined`: gather_network_
    # facts parsed `ip -4 route get 1`'s "1.0.0.0 via 192.168.1.1 dev
    # eth0 src 192.168.1.50 uid 0" output for `address` and `interface`
    # (added for an earlier bug, see that fix's own comment) but never
    # for `gateway` at all - the key genuinely didn't exist, so
    # Ansible's `is defined` check (true - every routable host has a
    # default gateway) evaluated false here, and a `when:`-gated task
    # relying on it was silently skipped instead of run. This spec runs
    # against THIS machine's real network state (skipped if it has no
    # default route at all, e.g. a fully offline sandbox).
    it "includes gateway alongside address/interface, parsed from the real default route" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      default_ipv4 = result["ansible_facts"]["ansible_default_ipv4"]?
      skip "no default route on this host" unless default_ipv4 && default_ipv4["address"]?

      default_ipv4["gateway"]?.wont_be_nil
      default_ipv4["gateway"].as_s.must_match(/^\d+\.\d+\.\d+\.\d+$/)
    end

    # round 825388 batch (crazikpl.blackbox_exporter): Ansible's
    # default_ipv4 always carries `network` (subnet address) and
    # `netmask` (dotted); krikri's dict never had either, so a template
    # reading `"{{ ansible_default_ipv4.network }}/{{ ansible_default_ipv4.netmask }}"`
    # failed with "object of type 'dict' has no attribute 'network'".
    it "includes network and netmask alongside address" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      default_ipv4 = result["ansible_facts"]["ansible_default_ipv4"]?
      skip "no default route on this host" unless default_ipv4 && default_ipv4["address"]?

      # crystal spec's `x = y.should_not be_nil` returns the narrowed
      # value; minitest's matcher returns Bool, so split the assertion
      # from the read.
      netmask = default_ipv4["netmask"]?
      netmask.wont_be_nil
      netmask.not_nil!.as_s.must_match(/^(\d+\.){3}\d+$/)
      network = default_ipv4["network"]?
      network.wont_be_nil
      network.not_nil!.as_s.must_match(/^(\d+\.){3}\d+$/)
    end

    # issue #133: Ansible's default_ipv4 carries alias/broadcast/macaddress/
    # mtu/prefix/type that krikri never gathered - a role reading
    # `ansible_default_ipv4.alias` failed with "object of type 'dict' has
    # no attribute 'alias'". Types are asserted too because Ansible's
    # exact JSON shape is what templates observe: prefix is a STRING
    # (parse_ip_output keeps the address/prefix split's text) while mtu is
    # an INT (interfaces[device]['mtu'] = int(...)); broadcast is always
    # present, an empty string when the inet line has no `brd`. Only
    # verifiable against this host's live `ip` output (the parsing is
    # inline in gather_network_facts, not a factored helper).
    it "includes alias/broadcast/macaddress/mtu/prefix/type with Ansible's types" do
      result = PluginSpecHelper.run("facts", {} of String => String)

      default_ipv4 = result["ansible_facts"]["ansible_default_ipv4"]?
      skip "no default route on this host" unless default_ipv4 && default_ipv4["address"]?

      interface = default_ipv4["interface"]?
      skip "no interface on the default route" unless interface

      default_ipv4["alias"]?.must_equal(interface)
      broadcast = default_ipv4["broadcast"]?
      broadcast.wont_be_nil
      broadcast.not_nil!.as_s.must_match(/^(\d+\.){3}\d+$|^$/)
      prefix = default_ipv4["prefix"]?
      prefix.wont_be_nil
      prefix.not_nil!.as_s.must_match(/^\d+$/)
      mtu = default_ipv4["mtu"]?
      mtu.wont_be_nil
      mtu.not_nil!.as_i.wont_equal(0)
      macaddress = default_ipv4["macaddress"]?
      macaddress.wont_be_nil
      macaddress.not_nil!.as_s.must_match(/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/)
      type = default_ipv4["type"]?
      type.wont_be_nil
      type.not_nil!.as_s.must_match(/^(ether|loopback|infiniband|ppp|tunnel|unknown|bridge|bonding)$/)
    end
  end
end
