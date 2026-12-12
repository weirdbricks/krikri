require "../minitest_helper"
require "system/user"
require "../../src/krikri/plugin_helpers/facts_gatherer"
require "../../src/krikri/variable_substitutor/jinja_renderer"
require "../../src/krikri/krikri_jinja_filters"

# Perf item 2 - `facts` under the daemon.
#
# The item itself is one line (drop "facts" from
# DAEMON_INELIGIBLE_PLUGINS); the actual work, and the actual risk, was
# getting `facts` INTO the fat plugin binary so a daemon request for it
# does not hit the generated dispatcher's "unknown plugin" fallback.
# That meant lifting the whole gathering body out of the top level of
# `plugins/facts.cr` into `Krikri::FactsGatherer`, which is exactly
# the kind of move that quietly changes a payload.
#
# So what is pinned here is the CONTRACT the extraction had to preserve:
# the same three top-level keys, no others (notably no `msg` on the
# success path - the reason this was not reshaped into a BasePlugin
# subclass, whose PluginResult always emits one), and gather_subset
# still honoured. The live daemon round trip is verified separately in
# plugin_daemon_spec.cr.
describe Krikri::FactsGatherer do
  it "returns the same three top-level keys the standalone driver always emitted" do
    result = JSON.parse(Krikri::FactsGatherer.run(nil))

    result.as_h.keys.sort!.must_equal(["ansible_facts", "changed", "failed"])
    result["changed"].as_bool.must_equal(false)
    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    # An always-empty "msg" would be the tell-tale of a BasePlugin
    # reshape; there has never been one on the success payload.
    result["msg"]?.must_be_nil
  end

  it "gathers a full fact set with no config at all" do
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

    # Spot-check the families every real role reads first.
    facts["ansible_system"]?.wont_be_nil
    facts["ansible_os_family"]?.wont_be_nil
    facts["ansible_distribution"]?.wont_be_nil
    facts["ansible_hostname"]?.wont_be_nil
  end

  it "always sets ansible_system_vendor, even when DMI info isn't readable" do
    # Ansible's DMI collector falls back to "NA" rather than leaving
    # the fact undefined - a `when: ansible_system_vendor == 'QEMU'` guard
    # (sbaerlocher.qemu-guest-agent/.ovirt-guest-agent's own idiom) must
    # always have something to compare against, never raise "undefined".
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    facts["ansible_system_vendor"]?.wont_be_nil
    facts["ansible_system_vendor"].as_s.wont_be_empty
  end

  it "always sets ansible_product_version, even when DMI info isn't readable" do
    # Same class as ansible_system_vendor above - robertdebock.bios_update's
    # own rescue: block references ansible_product_version in a debug: msg,
    # which must always resolve to something rather than raise "undefined".
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    facts["ansible_product_version"]?.wont_be_nil
    facts["ansible_product_version"].as_s.wont_be_empty
  end

  it "always sets ansible_fips as a real boolean" do
    # Ansible's FipsFactCollector always populates this (true only
    # when /proc/sys/crypto/fips_enabled reads exactly "1") - and as a
    # genuine JSON bool, NOT a "False" string: a string "False" is
    # truthy under Jinja2 semantics, so geerlingguy.postgresql's own
    # `{{ ansible_fips | ternary('scram-sha-256', 'md5') }}` (flowing
    # into pg_hba.conf) would pick the FIPS branch on every host. With
    # the fact missing entirely, the ternary rendered the literal text
    # "undefined" into pg_hba.conf and postgresql.service refused to
    # start after a successful initdb (round 65000+).
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    facts["ansible_fips"]?.wont_be_nil
    facts["ansible_fips"].as_bool.must_be_instance_of(Bool)
  end

  it "never emits ansible_python_interpreter as a fact, for a local target either" do
    # `ansible_python_interpreter` is a MAGIC_VARIABLE_MAPPING name, and
    # real's clean_facts strips every `ansible_.*_interpreter` fact
    # before namespace_facts builds the ansible_facts dict - so real has
    # neither the flat key nor `ansible_facts.python_interpreter`, even
    # with `connection: local` and no pinned interpreter (live-verified
    # vs 2.21.6). krikri's own fact made both appear in a dumped `vars`
    # (buluma.debug's `debug: var: vars`, issue #2291) and made
    # `ansible_python_interpreter is defined` answer True where real
    # alone seeds it (the implicit localhost, as a var, not a fact).
    # ansible_python.executable keeps reporting the resolved path.
    result = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    result.has_key?("ansible_python_interpreter").must_equal(false)
    result["ansible_python"]["executable"].as_s.must_include("python")
  end

  it "always sets ansible_processor_threads_per_core on hosts whose cpuinfo has siblings and cpu cores" do
    # Ansible's Linux hardware collector always derives this fact
    # (siblings / cpu cores from /proc/cpuinfo) - marvel-nccr.slurm's
    # templates/slurm.conf references it directly, and with the fact
    # never set the template died with "is undefined" while
    # ansible-playbook completes. Value varies by host, so only pin
    # presence and positivity.
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    facts["ansible_processor_threads_per_core"]?.wont_be_nil
    expect(facts["ansible_processor_threads_per_core"].as_i64 > 0).must_equal(true)
  end

  it "parses a real x86 cpuinfo into ansible's flat [index, vendor, model] list" do
    # ansible-core's Linux get_cpu_facts appends the value of every
    # 'processor'/'vendor_id'/'model name' line to ONE flat list in
    # cpuinfo order: [index, vendor, model] per logical CPU. On x86 index
    # 1 is the vendor, which is the slot roles-ansible.amdgpu_firmware's
    # `when: ansible_processor[1] == 'AuthenticAMD'` reads - krikri used
    # to publish only the first 'model name' string instead, so that
    # whole condition died with "undefined". The keys between
    # ('cpu family', 'model', 'cpu MHz', ...) must NOT contribute.
    two_cpus = <<-CPUDATA
      processor\t: 0
      vendor_id\t: AuthenticAMD
      cpu family\t: 25
      model\t\t: 80
      model name\t: AMD Ryzen 9 5900X 12-Core Processor
      processor\t: 1
      vendor_id\t: AuthenticAMD
      cpu family\t: 25
      model\t\t: 80
      model name\t: AMD Ryzen 9 5900X 12-Core Processor
      CPUDATA
    Krikri::FactsGatherer.parse_processor_list(two_cpus).must_equal([
      "0", "AuthenticAMD", "AMD Ryzen 9 5900X 12-Core Processor",
      "1", "AuthenticAMD", "AMD Ryzen 9 5900X 12-Core Processor",
    ])
  end

  it "collects the arm/power 'Processor'/'cpu' keys ansible also appends" do
    # The same four-alternatives key set covers non-x86 layouts; whatever
    # of those keys exist all land in the list, in file order.
    arm = "Processor\t: FOO\n"
    Krikri::FactsGatherer.parse_processor_list(arm).must_equal(["FOO"])
    power = "cpu\t: POWER9 (raw), altivec supported\n"
    Krikri::FactsGatherer.parse_processor_list(power).must_equal(["POWER9 (raw), altivec supported"])
  end

  it "publishes the parsed-from-real-cpuinfo list as the ansible_processor fact" do
    facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    facts["ansible_processor"]?.wont_be_nil
    live = facts["ansible_processor"].as_a.map(&.as_s)
    live.must_equal(Krikri::FactsGatherer.parse_processor_list(File.read("/proc/cpuinfo")))
  end

  it "honours gather_subset from the config it is handed" do
    # The daemon hands over an already-parsed JSON::Any rather than a
    # STDIN string, so this is the shape that matters now.
    config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{"gather_subset":"min"},"vars":{}}))

    full = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
    minimal = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h

    expect(minimal.size < full.size).must_equal(true)
    # min still carries the identity facts - it drops families, not
    # the basics every play needs.
    minimal["ansible_system"]?.wont_be_nil
    minimal["ansible_distribution"]?.wont_be_nil
  end

  it "tolerates a config carrying no params at all" do
    config = JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"vars":{}}))
    result = JSON.parse(Krikri::FactsGatherer.run(config))

    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    result["ansible_facts"].as_h.wont_be_empty
  end

  describe "#parse_container_env" do
    # Found live confirming the round-303 dict-iteration fix via
    # `jtyr.motd`: a minimal podman container with no systemd package
    # installed has neither `systemd-detect-virt` nor
    # `/run/systemd/container`, so #detect_virtualization's only other
    # checks (dockerenv/cgroup substring/systemd-detect-virt/DMI) all
    # fell through to "None" while ansible-playbook (whose primary
    # signal is PID 1's own `container=` environment variable, per
    # the Ansible module) correctly reported "podman".
    # `/proc/1/environ` is NUL-separated, not newline-separated.
    it "detects podman from a NUL-separated container=podman entry" do
      environ = "PATH=/usr/bin\x00container=podman\x00HOME=/root\x00"
      Krikri::FactsGatherer.parse_container_env(environ).must_equal("podman")
    end

    it "detects lxc from container=lxc, taking priority over a later generic entry" do
      environ = "container=lxc\x00SOME_VAR=1\x00"
      Krikri::FactsGatherer.parse_container_env(environ).must_equal("lxc")
    end

    it "normalizes any other non-empty container= marker to the generic literal 'container', not the raw value" do
      # Ansible's `^container=.` branch (linux.py) only special-
      # cases lxc/podman above; every other value - docker, systemd-
      # nspawn, oci, ... - sets virtualization_type to the literal
      # string "container", never the matched value itself. Previously
      # this returned the raw value verbatim, so a Kata VM whose guest
      # environ happened to carry `container=docker` (a leftover from
      # the base rootfs having been built via `podman build`/
      # Containerfile, even though Kata boots a real, non-containerized
      # guest kernel) reported "docker" - matching a role's `== "docker"`
      # when: check that Ansible correctly left false. Found
      # benchmarking juju4.auditd's "Not in container" block guard.
      environ = "container=systemd-nspawn\x00PATH=/usr/bin\x00"
      Krikri::FactsGatherer.parse_container_env(environ).must_equal("container")

      environ2 = "container=docker\x00PATH=/usr/bin\x00"
      Krikri::FactsGatherer.parse_container_env(environ2).must_equal("container")
    end

    it "returns nil on a plain host with no container= entry at all" do
      environ = "PATH=/usr/bin\x00HOME=/root\x00TERM=xterm\x00"
      Krikri::FactsGatherer.parse_container_env(environ).must_be_nil
    end

    it "returns nil rather than an empty string for a bare 'container=' with no value" do
      environ = "container=\x00PATH=/usr/bin\x00"
      Krikri::FactsGatherer.parse_container_env(environ).must_be_nil
    end
  end

  describe "#parse_lsb_release" do
    # Ansible's LSBFactCollector always derives major_release from
    # release whenever the lsb dict has a release at all (lsb.py:
    # `lsb_facts['major_release'] = lsb_facts['release'].split('.')[0]`),
    # confirmed live: `ansible localhost -m setup -a filter=ansible_lsb`
    # on LMDE 7 (release "7", no dot) reports major_release "7" verbatim.
    # This engine only set id/description/release/codename, so avnes.plank's
    # own `when: ansible_lsb.major_release|int >= 16` raised
    # "'ansible_lsb.major_release' is undefined" where Ansible's
    # when: passed cleanly (round900297).
    it "derives major_release as the portion of release before the first dot" do
      lsb = Krikri::FactsGatherer.parse_lsb_release(
        %(DISTRIB_ID=Ubuntu\nDISTRIB_RELEASE="22.04"\nDISTRIB_CODENAME="jammy"\nDISTRIB_DESCRIPTION="Ubuntu 22.04.5 LTS"\n)
      )
      lsb["major_release"].must_equal("22")
      lsb["release"].must_equal("22.04")
    end

    it "passes a dotless release through verbatim as major_release" do
      # Python's str.split('.')[0] is the whole string when there is no
      # dot - LMDE 7's release is just "7" and Ansible reports
      # major_release "7" (verified live on this machine).
      lsb = Krikri::FactsGatherer.parse_lsb_release(
        %(DISTRIB_ID=Linuxmint\nDISTRIB_RELEASE=7\nDISTRIB_CODENAME=gigi\nDISTRIB_DESCRIPTION="LMDE 7 (gigi)"\n)
      )
      lsb["major_release"].must_equal("7")
    end

    it "omits major_release (like the other keys) when release is absent" do
      # Ansible gates the derivation on `'release' in lsb_facts` - a
      # dict without release stays without major_release.
      lsb = Krikri::FactsGatherer.parse_lsb_release(%(DISTRIB_ID=Debian\nDISTRIB_CODENAME=bookworm\n))
      lsb.has_key?("major_release").must_equal(false)
      lsb.has_key?("release").must_equal(false)
      lsb["id"].must_equal("Debian")
    end

    it "returns an empty dict for empty content, matching the always-defined-but-possibly-empty ansible_lsb" do
      Krikri::FactsGatherer.parse_lsb_release("").must_be_empty
    end
  end

  describe "#parse_lsb_release_binary" do
    # Ansible's LSBFactCollector asks `lsb_release -a` FIRST and only parses
    # /etc/lsb-release when that is absent or fails (lsb.py). Debian and
    # LMDE ship the binary without the file, so krikri reported ansible_lsb
    # as {} there where real reports the release info (issue #2551).
    it "parses lsb_release -a's Key: value lines" do
      output = "Distributor ID:\tLinuxmint\nDescription:\tLMDE 7 (gigi)\nRelease:\t7\nCodename:\tgigi\n"
      Krikri::FactsGatherer.parse_lsb_release_binary(output).must_equal({
        "id"          => "Linuxmint",
        "description" => "LMDE 7 (gigi)",
        "release"     => "7",
        "codename"    => "gigi",
      })
    end

    it "lets Release: overwrite LSB Version:'s release, like Ansible's elif chain" do
      output = "LSB Version:\t1.0\nDistributor ID:\tUbuntu\nRelease:\t22.04\nCodename:\tjammy\n"
      Krikri::FactsGatherer.parse_lsb_release_binary(output)["release"].must_equal("22.04")
    end

    it "strips Ansible's STRIP_QUOTES set from every value" do
      output = "Distributor ID:\t\"Debian\"\nRelease:\t'12'\nCodename:\tbookworm\\\\\n"
      facts = Krikri::FactsGatherer.parse_lsb_release_binary(output)
      facts["id"].must_equal("Debian")
      facts["release"].must_equal("12")
      facts["codename"].must_equal("bookworm")
    end

    it "skips lines without a colon" do
      Krikri::FactsGatherer.parse_lsb_release_binary("no colon here\nDistributor ID:\tDebian\n")
        .must_equal({"id" => "Debian"})
    end
  end

  describe "#darwin_distribution_facts" do
    # Issue #2105: macOS has no /etc/os-release, so the Linux distribution
    # walk produced no os_family/distribution at all. Ansible's Darwin
    # collector renames platform.system() to MacOSX and takes the version
    # from `sw_vers -productVersion`; the baseline distribution_release
    # (platform.release(), the Darwin kernel) is left untouched.
    it "reports MacOSX / Darwin with the sw_vers product version" do
      facts = Krikri::FactsGatherer.darwin_distribution_facts("26.7", "25.6.0")

      facts["ansible_distribution"].must_equal("MacOSX")
      facts["ansible_os_family"].must_equal("Darwin")
      facts["ansible_distribution_version"].must_equal("26.7")
      facts["ansible_distribution_major_version"].must_equal("26")
      facts["ansible_distribution_release"].must_equal("25.6.0")
    end

    it "keeps the kernel release when sw_vers is unavailable" do
      facts = Krikri::FactsGatherer.darwin_distribution_facts("", "25.6.0")

      facts["ansible_distribution"].must_equal("MacOSX")
      facts["ansible_os_family"].must_equal("Darwin")
      facts["ansible_distribution_release"].must_equal("25.6.0")
      facts.has_key?("ansible_distribution_version").must_equal(false)
      facts.has_key?("ansible_distribution_major_version").must_equal(false)
    end
  end

  describe "#detect_virtualization" do
    it "returns a non-empty string on this real host, matching Ansible's always-populated virtualization_type" do
      # Live-environment smoke test, not a controlled-input unit test -
      # this repo's own convention for facts that read real /proc/DMI
      # state (see #parse_container_env above for the actual regression
      # coverage of the new logic).
      Krikri::FactsGatherer.detect_virtualization.wont_be_empty
    end

    # Real's LinuxVirtual answers "NA" only when NO signal named a type, so
    # the old bare "None" sentinel (a bare-metal host with the kvm module
    # loaded) must never come back - issue #2435.
    it "never reports the old None sentinel" do
      Krikri::FactsGatherer.detect_virtualization.wont_equal("None")
      Krikri::FactsGatherer.detect_virtualization_facts.role.wont_equal("None")
    end

    it "pairs the type and role the way real's found_virt ladder does" do
      virtual = Krikri::FactsGatherer.detect_virtualization_facts
      if virtual.type == "NA"
        virtual.role.must_equal("NA")
      else
        {"guest", "host"}.must_include(virtual.role)
      end
    end

    it "counts a loaded kvm module as host-side kvm like real's VirtualFactCollector" do
      skip "no kvm module on this host" unless File.read("/proc/modules").includes?("kvm")
      Krikri::FactsGatherer.detect_virtualization_facts.host_tech.includes?("kvm").must_equal(true)
    end
  end

  describe "#fqdn_from_getent_hosts" do
    # ansible_fqdn must come from socket.getfqdn()'s REVERSE-lookup
    # algorithm, not `hostname -f`'s forward lookup of the name itself.
    # oasis_roles.hostname sets a short hostname and colocates it on the
    # 127.0.0.1 line of /etc/hosts; reverse-resolving 127.0.0.1 there
    # yields "localhost localhost.localdomain", and Python skips the
    # dotless "localhost" in favor of "localhost.localdomain" - so
    # ansible-playbook reports ansible_fqdn as "localhost.localdomain"
    # (and keeps re-reporting changed on the role's hostname:/blockinfile:
    # tasks every run) while a `hostname -f`-based value stays at the
    # short name, making this engine falsely idempotent. These pin the
    # parse of that reverse-lookup output; the shelling-out half of the
    # algorithm stays a live-host concern, same convention as
    # #detect_virtualization above.
    it "prefers the first dot-qualified name over the dotless canonical one" do
      Krikri::FactsGatherer.fqdn_from_getent_hosts("127.0.0.1 localhost localhost.localdomain localhost4 localhost4.localdomain4").must_equal("localhost.localdomain")
    end

    it "returns the canonical name when it already carries a dot" do
      Krikri::FactsGatherer.fqdn_from_getent_hosts("10.0.0.5 myhost.example.com").must_equal("myhost.example.com")
    end

    it "scans aliases in order after the canonical name" do
      Krikri::FactsGatherer.fqdn_from_getent_hosts("10.0.0.5 short alias.example.com other").must_equal("alias.example.com")
    end

    it "falls back to the reverse line's canonical name when every name is dotless" do
      # Python's getfqdn falls back to the reverse lookup's own canonical
      # name, NOT the machine's current hostname: seen live when a role
      # added `127.0.1.1 testhost <machine-short-name>` to /etc/hosts and
      # ansible-playbook reported ansible_fqdn "testhost" while the
      # machine named itself the long one - a System.hostname fallback
      # kept a later `hostname: name={{ ansible_fqdn }}` task ok where
      # ansible reported changed.
      Krikri::FactsGatherer.fqdn_from_getent_hosts("127.0.0.1 myhost").must_equal("myhost")
      Krikri::FactsGatherer.fqdn_from_getent_hosts("127.0.1.1 testhost b29879416rockyl3dmailserv").must_equal("testhost")
    end

    it "returns empty for a bare address with no names at all" do
      Krikri::FactsGatherer.fqdn_from_getent_hosts("127.0.0.1").must_equal("")
    end
  end

  describe "ansible_fqdn fallback when the resolver yields nothing" do
    it "falls back to the plain hostname, never hostname -f's forward canonical" do
      # Oefenweb.hostname (issue #382): on a host whose DNS forward-resolves
      # the short name but has no PTR for it, ansible's socket.getfqdn()
      # returns the queried name itself (its gethostbyaddr error branch),
      # so the role's `when: ansible_facts['fqdn'] != hostname_hostname`
      # (inventory alias, dotless) was false and the task skipped; the old
      # `hostname -f` fallback here reported the DNS canonical instead,
      # flipped that when: to true, and the role's
      # `{{ hostname_hostname.split('.', 1)[1] }}` crashed arg finalization.
      # The shims emulate exactly that resolver state for the child plugin
      # process only: forward answer, no reverse answer, and a hostname -f
      # that reports a dotted canonical.
      shim_dir = PluginSpecHelper.tmp_path("fqdn-fallback-shim")
      Dir.mkdir_p(shim_dir)
      getent_shim = File.join(shim_dir, "getent")
      File.write(getent_shim, <<-SH)
        #!/bin/sh
        if [ "$1" = "ahosts" ]; then
          echo "10.0.0.5     STREAM $2"
          exit 0
        fi
        if [ "$1" = "hosts" ] && [ "$2" = "10.0.0.5" ]; then
          exit 2
        fi
        exec /usr/bin/getent "$@"
        SH
      hostname_shim = File.join(shim_dir, "hostname")
      File.write(hostname_shim, <<-SH)
        #!/bin/sh
        if [ "$1" = "-f" ]; then
          echo "testhost.example.net"
          exit 0
        fi
        exec /usr/bin/hostname "$@"
        SH
      File.chmod(getent_shim, 0o755)
      File.chmod(hostname_shim, 0o755)
      result = PluginSpecHelper.run("facts", {} of String => String,
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]? || "/usr/bin:/bin"}"})
      facts = result["ansible_facts"].as_h
      facts["ansible_fqdn"].as_s.must_equal(System.hostname)
      facts["ansible_domain"].as_s.must_equal("")
    end
  end

  describe "ansible_memory_mb (ansible_facts.memory_mb)" do
    it "gathers the namespaced memory dict, not just the legacy flat facts" do
      # Found via geerlingguy.swap's "Disable swap (if configured).":
      # `when: ansible_facts.memory_mb['swap']['total'] > 0` died with
      # "object of type 'dict' has no attribute 'memory_mb'" - only the
      # legacy ansible_memtotal_mb/ansible_swaptotal_mb/... flat facts
      # existed, the namespaced dict ansible-core's Linux hardware
      # collector produces (real/nocache/swap) was never gathered.
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      mem_mb = facts["ansible_memory_mb"]?
      mem_mb.wont_be_nil
      mem_mb = mem_mb.not_nil!.as_h
      mem_mb["swap"]?.wont_be_nil
      mem_mb["real"]?.wont_be_nil
      mem_mb["nocache"]?.wont_be_nil

      swap = mem_mb["swap"].as_h
      swap["total"]?.wont_be_nil
      swap["free"]?.wont_be_nil
      swap["used"]?.wont_be_nil

      # Consistency with the legacy flat facts (Ansible derives
      # both from the same /proc/meminfo line).
      if (legacy_total = facts["ansible_swaptotal_mb"]?.try(&.as_i64?)) && (ns_total = swap["total"].as_i64?)
        ns_total.must_equal(legacy_total)
      end
      if (legacy_memtotal = facts["ansible_memtotal_mb"]?.try(&.as_i64?)) && (real_total = mem_mb["real"].as_h["total"].as_i64?)
        real_total.must_equal(legacy_memtotal)
      end
    end

    it "takes ansible_memfree_mb from MemFree, like memory_mb.real.free" do
      # ansible's ORIGINAL_MEMORY_FACTS reads MemFree for the flat fact and
      # MEMORY_FACTS reads it for real.free, so the two are the same number
      # in every ansible run. MemAvailable (krikri's old source) is larger by
      # the page cache, and buluma.debug's `debug: var: vars` printed the two
      # values side by side: krikri's own memory_mb.real.free matched real
      # ansible while its memfree_mb did not (issue #2290).
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      memfree = facts["ansible_memfree_mb"]?.try(&.as_i64?)
      memfree.wont_be_nil
      real_free = facts["ansible_memory_mb"].as_h["real"].as_h["free"].as_i64?
      real_free.wont_be_nil
      memfree.must_equal(real_free)
    end
  end

  describe "ansible_devices" do
    # Found via Tecnativa.hetzner_rescue_installimage's templates/autosetup.j2:
    # `{% for device in ansible_devices if device.startswith("sd") ... %}` died
    # with "can't iterate over undefined" because the fact was never gathered
    # at all - Ansible's setup module always defines the key (even as an
    # empty dict), so the role's "configure installation" task succeeds there.
    it "is always present, never omitted - even when the /sys/block scan finds nothing" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      devices = facts["ansible_devices"]?
      devices.wont_be_nil
      # A dict, so `{% for device in ansible_devices %}` iterates (possibly
      # zero times) instead of erroring.
      devices.not_nil!.as_h?.wont_be_nil
    end

    it "contains real block-device names as keys on this host" do
      # Live-environment smoke test, same convention as the virtualization
      # facts above: the controlled-input regression is the always-set
      # contract plus the template rendering spec below.
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      devices = facts["ansible_devices"].as_h

      skip "no block devices on this host" if devices.empty?

      devices.keys.each do |name|
        # Ansible's DEVICE_EXCLUDE_PATTERNS drops loopback and ram.
        name.wont_match(/^(loop|ram)/)
      end
      dev = devices.each_value.first.as_h
      dev["partitions"]?.wont_be_nil
      dev["virtual"]?.wont_be_nil
    end

    it "renders Tecnativa.hetzner_rescue_installimage's autosetup.j2 loop shape" do
      # The empty-dict case is the shape a minimal container presents; the
      # loop must be a zero-iteration no-op, not "can't iterate over
      # undefined". Rendered through the real JinjaRenderer wrapper, same
      # pattern as ansible_mounts_numeric_stats_spec.cr.
      vars = {"ansible_devices" => JSON.parse(%({}))}
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)

      template = <<-TPL
        {% for device in ansible_devices if device.startswith("sd") or device.startswith("nvme") -%}
        DRIVE{{ loop.index }} /dev/{{ device }}
        {% endfor %}
        TPL

      renderer.render(template).strip.must_equal("")
    end

    it "renders the autosetup.j2 loop shape over a populated device dict" do
      vars = {"ansible_devices" => JSON.parse(%({"sda": {"partitions": {}, "virtual": "0", "size": "111.79 GB", "sectors": 234441648}, "vdb": {"partitions": {}, "virtual": "0", "size": "10.00 GB", "sectors": 20971520}}))} of String => JSON::Any
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)

      template = <<-TPL
        {% for device in ansible_devices if device.startswith("sd") or device.startswith("nvme") -%}
        DRIVE{{ loop.index }} /dev/{{ device }}
        {% endfor %}
        TPL

      renderer.render(template).strip.must_equal("DRIVE1 /dev/sda")
    end
  end

  describe "ansible_devices shape (issue #2287)" do
    # A fake sysfs/dev tree pins ansible's per-device key set without
    # depending on whatever disks the recording host happens to have. The
    # block entry is a real symlink, like /sys/block/<disk> on a live host.
    private def fake_block_tree : {String, String}
      root = PluginSpecHelper.tmp_path("device-facts-#{Random::Secure.hex(4)}")
      sys_block = File.join(root, "sys", "block")
      sysdir = File.join(root, "sys", "devices", "pci0000:00", "0000:00:02.0",
        "0000:01:00.0", "nvme", "nvme0", "nvme0n1")
      dev_disk = File.join(root, "dev", "disk")

      FileUtils.mkdir_p(sysdir)
      {"queue", "device", "holders/dm-0/dm", "nvme0n1p1"}.each do |sub|
        FileUtils.mkdir_p(File.join(sysdir, sub))
      end
      File.write(File.join(sysdir, "size"), "1000215216\n")
      File.write(File.join(sysdir, "removable"), "0\n")
      File.write(File.join(sysdir, "queue", "rotational"), "0\n")
      File.write(File.join(sysdir, "queue", "scheduler"), "[none] mq-deadline\n")
      File.write(File.join(sysdir, "queue", "logical_block_size"), "512\n")
      File.write(File.join(sysdir, "queue", "discard_max_hw_bytes"), "2199023255040\n")
      File.write(File.join(sysdir, "queue", "discard_granularity"), "512\n")
      File.write(File.join(sysdir, "device", "model"), "SAMSUNG MZVL4512HBLU-00BH1\n")
      File.write(File.join(sysdir, "device", "serial"), "S6B5NL2X338093\n")
      File.write(File.join(sysdir, "holders", "dm-0", "dm", "name"), "data\n")
      File.write(File.join(sysdir, "nvme0n1p1", "size"), "585728\n")
      File.write(File.join(sysdir, "nvme0n1p1", "start"), "4096\n")

      FileUtils.mkdir_p(sys_block)
      FileUtils.mkdir_p(File.join(root, "dev"))
      File.write(File.join(root, "dev", "nvme0n1"), "")
      File.write(File.join(root, "dev", "nvme0n1p1"), "")
      File.symlink("../devices/pci0000:00/0000:00:02.0/0000:01:00.0/nvme/nvme0/nvme0n1",
        File.join(sys_block, "nvme0n1"))
      {"by-id", "by-uuid", "by-label"}.each do |sub|
        FileUtils.mkdir_p(File.join(dev_disk, sub))
      end
      File.symlink("../../nvme0n1", File.join(dev_disk, "by-id",
        "nvme-SAMSUNG_MZVL4512HBLU-00BH1_S6B5NL2X338093"))
      File.symlink("../../nvme0n1p1", File.join(dev_disk, "by-uuid", "9F76-2EEB"))
      {sys_block, dev_disk}
    end

    it "carries ansible's per-device and per-partition keys, with ansible's types" do
      sys_block, dev_disk = fake_block_tree
      facts = Krikri::FactsGatherer::FactSet.new
      Krikri::FactsGatherer.gather_device_facts(
        facts,
        sysfs_block_dir: sys_block,
        dev_disk_dir: dev_disk,
        probe_tools: false,
        pcidata: "0000:01:00.0 Non-Volatile memory controller: Samsung Electronics Co Ltd",
      )

      stored = facts["ansible_devices"].as(Hash(String, JSON::Any))
      device = JSON.parse(stored.to_json)["nvme0n1"].as_h
      device.keys.sort!.must_equal(%w[
        holders host links model partitions removable rotational sas_address
        sas_device_handle scheduler_mode sectors sectorsize serial size
        support_discard vendor virtual
      ])
      device["virtual"].must_equal(1)
      device["host"].as_s.must_equal("Non-Volatile memory controller: Samsung Electronics Co Ltd")
      device["model"].as_s.must_equal("SAMSUNG MZVL4512HBLU-00BH1")
      device["serial"].as_s.must_equal("S6B5NL2X338093")
      # Present-but-absent attributes: real prints null, never a missing key.
      device["vendor"].raw.must_be_nil
      device["sas_address"].raw.must_be_nil
      device["sas_device_handle"].raw.must_be_nil
      device["holders"].as_a.map(&.as_s).must_equal(["data"])
      device["scheduler_mode"].as_s.must_equal("none")
      device["support_discard"].as_s.must_equal("512")
      device["sectorsize"].as_s.must_equal("512")
      device["sectors"].must_equal(1000215216)
      device["size"].as_s.must_equal("476.94 GB")
      device["links"].as_h.keys.sort!.must_equal(%w[ids labels masters uuids])

      partition = device["partitions"]["nvme0n1p1"].as_h
      # No "name" key: real identifies a partition by its dict key only.
      partition.keys.sort!.must_equal(%w[holders links sectors sectorsize size start uuid])
      partition["start"].as_s.must_equal("4096")
      # The partition-level sector size falls back to ansible's int 512.
      partition["sectorsize"].must_equal(512)
      partition["sectors"].must_equal(585728)
      partition["size"].as_s.must_equal("286.00 MB")
      partition["uuid"].as_s.must_equal("9F76-2EEB")
      partition["holders"].as_a.must_be_empty
    end

    it "maps device links device -> sorted link names and has no disks key" do
      sys_block, dev_disk = fake_block_tree
      File.symlink("../../nvme0n1", File.join(dev_disk, "by-id",
        "ata-SAMSUNG_MZVL4512HBLU-00BH1"))
      FileUtils.mkdir_p(File.join(sys_block, "dm-0", "slaves"))
      File.write(File.join(sys_block, "dm-0", "size"), "204800\n")
      File.write(File.join(sys_block, "dm-0", "slaves", "nvme0n1p1"), "")

      links = Krikri::FactsGatherer.gather_device_links(dev_disk, sys_block)
      links.keys.sort!.must_equal(%w[ids labels masters uuids])
      links["ids"].as_h["nvme0n1"].as_a.map(&.as_s).must_equal([
        "ata-SAMSUNG_MZVL4512HBLU-00BH1",
        "nvme-SAMSUNG_MZVL4512HBLU-00BH1_S6B5NL2X338093",
      ])
      links["uuids"].as_h.keys.must_equal(["nvme0n1p1"])
      links["labels"].as_h.must_be_empty
      links["masters"].as_h["nvme0n1p1"].as_a.map(&.as_s).must_equal(["dm-0"])
    end

    # Real's order comes from iteritems(get_all_device_links()), i.e.
    # ids, uuids, labels, masters - and it is observable, not just a key
    # set: rhel9_stig prints each device dict as a loop item, where a
    # differently ordered subdict is a different transcript line even
    # though both lines are 2285 bytes (round29939660).
    it "orders each links subdict ids, uuids, labels, masters like real" do
      sys_block, dev_disk = fake_block_tree
      facts = Krikri::FactsGatherer::FactSet.new
      Krikri::FactsGatherer.gather_device_facts(
        facts,
        sysfs_block_dir: sys_block,
        dev_disk_dir: dev_disk,
        probe_tools: false,
      )

      stored = facts["ansible_devices"].as(Hash(String, JSON::Any))
      device = JSON.parse(stored.to_json)["nvme0n1"].as_h
      device["links"].as_h.keys.must_equal(%w[ids uuids labels masters])
      device["partitions"]["nvme0n1p1"].as_h["links"].as_h.keys.must_equal(%w[ids uuids labels masters])
    end
  end

  describe "user_facts passwd reading (issue #1544)" do
    private def entry_with(name : String?, gecos : String?, dir : String?, shell : String?)
      entry = uninitialized LibC::Passwd
      entry.pw_name = name.try(&.to_unsafe) || Pointer(UInt8).null
      entry.pw_passwd = "x".to_unsafe
      entry.pw_uid = 1001_u32
      entry.pw_gid = 1001_u32
      entry.pw_gecos = gecos.try(&.to_unsafe) || Pointer(UInt8).null
      entry.pw_dir = dir.try(&.to_unsafe) || Pointer(UInt8).null
      entry.pw_shell = shell.try(&.to_unsafe) || Pointer(UInt8).null
      entry
    end

    # The crash on macOS came from the hand-written glibc struct: the
    # platform's own entry was read at the wrong offsets, and the resulting
    # NULL pointer blew up in String.new. An entry whose pointers are
    # legitimately NULL must simply leave those facts unset.
    it "leaves a fact unset instead of raising when its passwd pointer is NULL" do
      facts = Krikri::FactsGatherer::FactSet.new
      Krikri::FactsGatherer.apply_passwd_facts(facts, entry_with(nil, nil, nil, nil))

      facts["ansible_user_id"]?.must_be_nil
      facts["ansible_user_dir"]?.must_be_nil
      facts["ansible_user_shell"]?.must_be_nil
      facts["ansible_user_gecos"]?.must_be_nil
    end

    it "copies pw_gecos verbatim rather than splitting it on commas" do
      facts = Krikri::FactsGatherer::FactSet.new
      Krikri::FactsGatherer.apply_passwd_facts(facts, entry_with("specuser", "Spec User,Room 1", "/home/specuser", "/bin/zsh"))

      facts["ansible_user_id"].must_equal("specuser")
      facts["ansible_user_dir"].must_equal("/home/specuser")
      facts["ansible_user_shell"].must_equal("/bin/zsh")
      facts["ansible_user_gecos"].must_equal("Spec User,Room 1")
    end

    # Independent oracle for the platform's struct passwd: the stdlib's own
    # System::User reads it through the right per-platform layout. Comparing
    # against it is what would have caught the macOS offsets on a Darwin host
    # (gather_user_facts itself raised there before the fix).
    it "matches the platform's own passwd entry for the current uid" do
      if expected = System::User.find_by?(id: LibC.getuid.to_s)
        facts = Krikri::FactsGatherer::FactSet.new
        Krikri::FactsGatherer.gather_user_facts(facts)

        facts["ansible_user_id"].must_equal(expected.username)
        facts["ansible_user_dir"].must_equal(expected.home_directory)
        facts["ansible_user_shell"].must_equal(expected.shell)
      end
    end
  end

  describe "min-bundle parity with Ansible (podman-diff setup case)" do
    # Found adding the setup edge cases to the podman-diff harness:
    # ansible-core's min bundle (`gather_subset: "!all"`) reports several
    # facts this engine never gathered at all, and two families
    # (virtualization, DMI) this engine reported UNDER MIN that
    # Ansible only reports under the virtual/hardware subsets.
    private def config
      JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":{"gather_subset":"!all"},"vars":{}}))
    end

    it "always sets ansible_dns (empty dict when resolv.conf has nothing usable)" do
      facts = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h
      facts["ansible_dns"]?.wont_be_nil
      facts["ansible_dns"].as_h?.wont_be_nil
    end

    it "sets ansible_cmdline/ansible_proc_cmdline with flag=True and k=v semantics" do
      parsed = Krikri::FactsGatherer.parse_cmdline("quiet splash root=UUID=abc-1 console=tty0 console=ttyS0", false)
      parsed["quiet"].as_bool.must_equal(true)
      parsed["root"].as_s.must_equal("UUID=abc-1")
      parsed["console"].as_s.must_equal("ttyS0")

      multi = Krikri::FactsGatherer.parse_cmdline("console=tty0 console=ttyS0", true)
      multi["console"].as_a.map(&.as_s).must_equal(["tty0", "ttyS0"])

      empty_value = Krikri::FactsGatherer.parse_cmdline("opt=", false)
      empty_value["opt"].as_s.must_equal("")
    end

    it "sets the real/effective user and group id facts" do
      facts = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h
      facts["ansible_real_user_id"]?.wont_be_nil
      facts["ansible_real_group_id"]?.wont_be_nil
      facts["ansible_effective_user_id"]?.wont_be_nil
      facts["ansible_effective_group_id"]?.wont_be_nil
      facts["ansible_effective_user_id"].as_i64.must_equal(facts["ansible_user_uid"].as_i64)
    end

    it "sets ansible_system_capabilities/_enforced (real N/A defaults without capsh)" do
      facts = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h
      facts["ansible_system_capabilities_enforced"]?.wont_be_nil
      facts["ansible_system_capabilities"]?.wont_be_nil
    end

    it "reports ansible_distribution_minor_version only from the Debian /etc/debian_version branch" do
      # real sets this key ONLY in parse_distribution_file_Debian's
      # Debian/Raspbian branch (from /etc/debian_version) and for Amazon -
      # every other distro, Rocky included, has no such fact at all (issue
      # #2290). So: absent here unless this host's own debian_version says
      # otherwise, and then exactly its minor.
      facts = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h
      if minor = facts["ansible_distribution_minor_version"]?
        match = File.read("/etc/debian_version").match(/(\d+)\.(\d+)/)
        match.wont_be_nil
        minor.as_s.must_equal(match.not_nil![2])
      end
    end

    it "does NOT report virtualization facts under min" do
      facts = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h
      facts["ansible_virtualization_type"]?.must_be_nil
      facts["ansible_virtualization_role"]?.must_be_nil
    end

    it "reports virtualization facts (incl. the tech lists) under the default all gather" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      facts["ansible_virtualization_type"]?.wont_be_nil
      facts["ansible_virtualization_role"]?.wont_be_nil
      facts["ansible_virtualization_tech_guest"]?.wont_be_nil
      facts["ansible_virtualization_tech_host"]?.wont_be_nil
      # host_tech reports kvm whenever /proc/modules lists the kvm or virtio
      # module (real's own check), not an always-empty list (issue #2290).
      modules = File.exists?("/proc/modules") ? File.read("/proc/modules") : ""
      kvm_loaded = modules.each_line.any? do |line|
        name = line.split(" ", 2).first?
        name == "kvm" || name == "virtio"
      end
      facts["ansible_virtualization_tech_host"].as_a.map(&.as_s).includes?("kvm").must_equal(kvm_loaded)
    end

    it "reports processor_nproc and uptime under the default gather" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      facts["ansible_processor_nproc"]?.wont_be_nil
      expect(facts["ansible_processor_nproc"].as_i64 > 0).must_equal(true)
      facts["ansible_uptime_seconds"]?.wont_be_nil
      expect(facts["ansible_uptime_seconds"].as_i64 > 0).must_equal(true)
    end

    it "reports the DMI set under the default gather" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      %w[ansible_system_vendor ansible_product_version ansible_product_name
        ansible_product_serial ansible_product_uuid ansible_bios_vendor
        ansible_bios_version ansible_bios_date ansible_board_vendor
        ansible_board_name ansible_chassis_vendor ansible_form_factor
        ansible_lvm ansible_device_links].each do |key|
        facts[key]?.wont_be_nil
      end
      # real reports the literal string "N/A" unless vgs is on PATH and the
      # module runs as root; only then the lvs/vgs/pvs dicts (issue #2290).
      lvm = facts["ansible_lvm"]
      if lvm.as_h?
        lvm.as_h["lvs"].as_h?.wont_be_nil
        lvm.as_h["vgs"].as_h?.wont_be_nil
      else
        lvm.as_s.must_equal("N/A")
      end
    end

    # The families gather concurrently (each into a private scratch set);
    # the merge must still land them in the sequential family order, since
    # the result's key order is visible in `-vvv`/debug dumps.
    it "keeps the sequential family order in the merged result despite concurrent gathering" do
      keys = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h.keys
      order = %w[ansible_hostname ansible_distribution ansible_python ansible_user_id
        ansible_date_time ansible_env ansible_cmdline ansible_local ansible_interfaces
        ansible_memtotal_mb ansible_mounts].map { |key| keys.index(key) }
      order.each(&.wont_be_nil)
      positions = order.compact
      positions.dup.sort!.must_equal(positions)
    end

    it "resolves the new family subsets like Ansible's alias map" do
      Krikri::FactsGatherer.resolve_enabled_families(["virtualization_type"]).must_include("virtual")
      Krikri::FactsGatherer.resolve_enabled_families(["is_chroot"]).must_include("is_chroot")
      Krikri::FactsGatherer.resolve_enabled_families(["all"]).must_include("virtual")
      Krikri::FactsGatherer.resolve_enabled_families(["!all"]).wont_include("virtual")
      # !virtualization_type excludes the whole alias family, not just one fact.
      Krikri::FactsGatherer.resolve_enabled_families(["!virtualization_type"]).wont_include("virtual")
    end
  end

  # Issue #2097 - openmicroscopy.network-cloud-interfaces' "add nics"
  # task loops over `network_cloud_interfaces | default(ansible_interfaces)`,
  # so the order the fact lists its names in is the order the run prints
  # its (item=...) lines in. Ansible's LinuxNetwork builds `interfaces`
  # by iterating glob.glob('/sys/class/net/*') - raw readdir order,
  # which is not alphabetical (the round's host listed wlo1 before lo).
  # Readdir order is filesystem-dependent, so the expectation is derived
  # from the same listing rather than hardcoded.
  describe "ansible_interfaces order (issue #2097)" do
    it "keeps /sys/class/net readdir order instead of sorting the names" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      facts["ansible_interfaces"].as_a.map(&.as_s).must_equal(Dir.children("/sys/class/net"))
    end

    # /sys/class/net's readdir order is alphabetical on some hosts (this
    # box lists lo before wlo1), which would make the assertion above pass
    # even if the names were sorted. These names are created in a
    # non-alphabetical order, so on a directory whose readdir order is not
    # itself alphabetical, re-adding a sort to the listing fails here.
    it "lists a directory's entries in readdir order, never sorted" do
      dir = PluginSpecHelper.tmp_path("interfaces-#{Random::Secure.hex(4)}")
      Dir.mkdir_p(dir)
      names = %w[wlo1 eth0 lo ens3 ens4 docker0 veth7f enp0s3 tun0 tunsrc]
      names.each { |name| File.write(File.join(dir, name), "") }

      Krikri::FactsGatherer.list_network_interfaces(dir).must_equal(Dir.children(dir))
    end
  end

  # Real ansible's EnvFactCollector copies the module process's whole
  # os.environ, and juju4.lxdconfigure's `debug: var=ansible_facts['env']`
  # spreads that dict straight into the play output - so a shortlist shows
  # up there as lines ansible printed and this engine did not.
  describe "ansible_env holds the whole environment (issue #1569)" do
    serial!

    it "reports every variable the process has, not a fixed shortlist" do
      ENV["KRIKRI_FACTS_ENV_PROBE"] = "probe-value"
      begin
        env = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h["ansible_env"].as_h
        env["KRIKRI_FACTS_ENV_PROBE"].as_s.must_equal("probe-value")
        ENV.to_h.each do |key, value|
          env[key]?.try(&.as_s).must_equal(value)
        end
      ensure
        ENV.delete("KRIKRI_FACTS_ENV_PROBE")
      end
    end
  end

  # real runs setup as a command of the target's shell over `ssh -tt`, so
  # its module environment carries that shell chain's `_` and the pty sshd
  # allocated. This transport execs a plugin binary instead and asks ssh
  # for no tty, so both entries have to be reported from what real's
  # session would have carried - buluma.debug's whole-scope
  # `debug: var: vars` printed them (issue #2302).
  describe "ansible_env on a remote (ssh) gather (issue #2302)" do
    serial! # the interpreter path and the shell probe are process state

    it "reports what real's shell chain leaves in _" do
      interpreter = Process.find_executable("python3") || "/usr/bin/python3"
      config = JSON.parse({
        "params" => {
          "_krikri_ssh_session"        => "1",
          "_krikri_ssh_pty"            => "0",
          "ansible_python_interpreter" => interpreter,
        },
      }.to_json)

      env = JSON.parse(Krikri::FactsGatherer.run(config))["ansible_facts"].as_h["ansible_env"].as_h
      env["_"].as_s.must_equal(Krikri::FactsGatherer.module_underscore(interpreter))
      # Pipelining sends the payload over stdin and allocates no tty, so
      # real's session carries no SSH_TTY either.
      env["SSH_TTY"]?.must_be_nil
    end

    it "answers the interpreter when the target's /bin/sh rewrites _" do
      # bash (the RHEL family's) hands every command it execs down as `_`,
      # so real's module process sees the interpreter (live-verified on
      # rocky 9: /usr/bin/python3.12).
      Krikri::FactsGatherer.module_underscore("/usr/bin/python3.12", shell_rewrites_underscore: true)
        .must_equal("/usr/bin/python3.12")
    end

    it "answers the constant /bin/sh when the target's /bin/sh does not" do
      # dash (Debian/Ubuntu) leaves the `/bin/sh` the outer shell used, and
      # neither sudo nor the inner sh touches it (live-verified on ubuntu
      # 24.04: /bin/sh).
      Krikri::FactsGatherer.module_underscore("/usr/bin/python3", shell_rewrites_underscore: false)
        .must_equal(Krikri::FactsGatherer::ANSIBLE_SH_UNDERSCORE)
    end

    it "reports the session's terminal as SSH_TTY" do
      env = {} of String => String
      Krikri::FactsGatherer.apply_ssh_session_environment(env,
        Krikri::FactsGatherer::SshSession.new("/usr/bin/python3.12", "/dev/pts/0"))

      env["_"].must_equal("/usr/bin/python3.12")
      env["SSH_TTY"].must_equal("/dev/pts/0")
    end

    # The implicit gather marks its own payload; an explicit setup: task is
    # dispatched like any other module, so the executor adds the same pair
    # to its params (issue #2379 - tcharl.ansible_nameserver's
    # `gather_subset: [network]` setup printed a `_` naming this engine's
    # plugin binary where real printed /usr/bin/python3.12, and no SSH_TTY).
    it "marks a facts module's params with the session pair" do
      params = {"gather_subset" => "network"} of String => String
      Krikri::FactsGatherer.add_ssh_session_markers(params, pipelining: false)
      params.must_equal({
        "gather_subset"       => "network",
        "_krikri_ssh_session" => "1",
        "_krikri_ssh_pty"     => "1",
      })

      # Pipelining sends the payload over stdin and allocates no tty, so
      # real's session carries no SSH_TTY there either.
      pipelined = {} of String => String
      Krikri::FactsGatherer.add_ssh_session_markers(pipelined, pipelining: true)
      pipelined["_krikri_ssh_pty"].must_equal("0")
    end

    it "keeps whatever the session reports when nothing is known" do
      env = {"_" => "/usr/bin/python3.12"} of String => String
      Krikri::FactsGatherer.apply_ssh_session_environment(env,
        Krikri::FactsGatherer::SshSession.new(nil, nil))

      env.must_equal({"_" => "/usr/bin/python3.12"})
    end

    it "leaves a local gather's own environment untouched" do
      inherited = ENV["_"]?
      env = JSON.parse(Krikri::FactsGatherer.run(JSON.parse({"params" => {} of String => String}.to_json)))["ansible_facts"].as_h["ansible_env"].as_h
      env["_"].as_s.must_equal(inherited) if inherited
      env["SSH_TTY"]?.must_be_nil
    end
  end
end
