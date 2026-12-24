require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"
require "file_utils"

# Proactive param-coverage pass for ansible.builtin.setup's four
# documented module params (gather_subset / gather_timeout / filter /
# fact_path), pinned against live ansible-core 2.19.4 behavior - every
# expected value below was either observed directly (`ansible localhost
# -m setup -a '...'`) or read out of the Ansible module's source
# (modules/setup.py, the Ansible module,
# module_utils/facts/{collector,timeout,system/local}.py).
private def config_with(params : String)
  JSON.parse(%({"host":{"name":"localhost","user":"root","port":22},"params":#{params},"vars":{}}))
end

describe "Krikri::FactsGatherer (setup_param_coverage_test.cr)" do
  describe "#resolve_enabled_families" do
    it "gathers every family with no tokens (real get_collector_names' `gather_subset or ['all']`)" do
      families = Krikri::FactsGatherer.resolve_enabled_families([] of String)
      families.must_equal(Set.new(%w[min local ssh_pub_keys network hardware mounts systemd virtual is_chroot loadavg fibre_channel_wwn iscsi hostnqn]))
    end

    it "keeps the min floor for !all, exactly like Ansible" do
      families = Krikri::FactsGatherer.resolve_enabled_families(["!all"])
      families.must_equal(Set.new(%w[min local ssh_pub_keys]))
    end

    it "gathers nothing but the min bundle for a bare !min" do
      # Real behavior (live-verified): !all,!min returns an ansible_facts
      # dict containing ONLY the gather_subset/module_setup meta keys -
      # a bare !min excludes the min bundle and nothing else is left.
      Krikri::FactsGatherer.resolve_enabled_families(["!all", "!min"]).must_equal(Set(String).new)
      Krikri::FactsGatherer.resolve_enabled_families(["!min"]).must_equal(Set(String).new)
    end

    it "restricts to the named families plus min" do
      Krikri::FactsGatherer.resolve_enabled_families(["network", "virtual"])
        .must_equal(Set.new(%w[min local ssh_pub_keys network virtual]))
    end

    it "lets an explicit positive token override a negation of the same family (real exclude-minus-explicit rule)" do
      # Not "later tokens win": Ansible's difference_update only
      # removes (exclude - explicitly_added), so a family named
      # positively is kept even when a negation elsewhere targets it.
      Krikri::FactsGatherer.resolve_enabled_families(["network", "!network"])
        .must_equal(Set.new(%w[min local ssh_pub_keys network]))
    end

    it "re-includes an explicitly named family excluded by !all" do
      Krikri::FactsGatherer.resolve_enabled_families(["!all", "network"])
        .must_equal(Set.new(%w[min local ssh_pub_keys network]))
    end

    it "ignores an unknown NEGATED token (real behavior: it disables nothing)" do
      # Live-verified against 2.19.4: gather_subset="!bogus" yields the
      # min bundle only - the unknown negation adds nothing to the
      # exclusion set, but the min floor is all that was ever added.
      Krikri::FactsGatherer.resolve_enabled_families(["!bogus"])
        .must_equal(Set.new(%w[min local ssh_pub_keys]))
    end

    it "activates a whole family from one of its per-fact aliases" do
      # Ansible's fact_id -> collector map: all_ipv4_addresses is
      # an alias of the network collector's family.
      Krikri::FactsGatherer.resolve_enabled_families(["all_ipv4_addresses"])
        .must_equal(Set.new(%w[min local ssh_pub_keys network]))
      Krikri::FactsGatherer.resolve_enabled_families(["devices"])
        .must_equal(Set.new(%w[min local ssh_pub_keys hardware]))
    end

    it "accepts valid-but-unimplemented subset names without failing" do
      # dns/selinux/... are real collectors this engine has no
      # implementation for - Ansible accepts the token, so this
      # must too (gathering nothing extra). virtual IS implemented now
      # (its own family), so only dns stays a gather-nothing token.
      Krikri::FactsGatherer.resolve_enabled_families(["virtual", "dns"])
        .must_equal(Set.new(%w[min local ssh_pub_keys virtual]))
    end

    it "fails on an unknown positive token with Ansible's message" do
      # Live-verified against 2.19.4: setup fails with "Bad subset
      # 'bogus' given to Ansible. gather_subset options allowed: all, ..."
      ex = assert_raises(Krikri::FactsGatherer::BadSubsetError) do
        Krikri::FactsGatherer.resolve_enabled_families(["bogus"])
      end
      expect(str_starts_with?(ex.message.to_s, "Bad subset 'bogus' given to Ansible. gather_subset options allowed: all, ")).must_equal(true)
    end
  end

  describe "#run" do
    # #run gathers real facts in-process, spawning ip/lsblk/... by PATH; the PATH-shim specs
    # swap PATH under ENV_MUTEX, so these take the same lock (seen flaking in fix-issues gates).
    serial!

    it "fails the module on a whitespace-padded token, exactly like Ansible" do
      # Ansible's type=list conversion splits on ',' WITHOUT
      # stripping (live-verified: `gather_subset: "network, virtual"`
      # fails with "Bad subset ' virtual'"). The old strip-on-split
      # behavior here was a divergence.
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": "network, virtual"}))))
      result["failed"].as_bool.must_equal(true)
      expect(str_starts_with?(result["msg"].as_s, "Bad subset ' virtual'")).must_equal(true)
    end

    it "fails the module on an empty token, exactly like Ansible (issue #2897)" do
      # Real's argument spec splits on ',' and KEEPS empty fields, and
      # get_collector_names then rejects the empty token: `gather_subset:
      # ""` and `","` are `Bad subset ''` (live-verified vs 2.21.6), not a
      # silent full gather. A literal `[]` stays Ansible's falsy "all".
      ["", ",", "network,", ",network"].each do |spec|
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": #{spec.to_json}}))))
        result["failed"].as_bool.must_equal(true)
        expect(str_starts_with?(result["msg"].as_s, "Bad subset '' given to Ansible. gather_subset options allowed: all, ")).must_equal(true)
      end
      sequences = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": [""]}))))
      sequences["failed"].as_bool.must_equal(true)
      expect(str_starts_with?(sequences["msg"].as_s, "Bad subset '' given to Ansible.")).must_equal(true)
    end

    it "keeps a literal empty gather_subset list a full gather (real's falsy -> all)" do
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": "[]"}))))
      expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      result["ansible_facts"]["gather_subset"].as_a.map(&.as_s).must_equal(["all"])
    end

    it "recovers a JSON-array-shaped STRING gather_subset (native-list task param re-serialized to a string wire value, the linux-system-roles.vpn/fapolicyd divergence)" do
      # A `setup: {gather_subset: "{{ list_var }}"}` task arrives on the
      # wire with the native list's JSON rendering inside a String field
      # - it must be parsed back to a list, not comma-split into tokens
      # like `["!all"`.
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": "[\\"!all\\", \\"!min\\", \\"distribution\\"]"}))))
      expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      facts = result["ansible_facts"]
      facts["gather_subset"].as_a.map(&.as_s).must_equal(["!all", "!min", "distribution"])
    end

    it "returns only the meta facts for !all,!min" do
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": ["!all", "!min"]}))))
      expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      facts = result["ansible_facts"].as_h
      facts.keys.sort!.must_equal(["gather_subset", "module_setup"])
      facts["gather_subset"].as_a.map(&.as_s).must_equal(["!all", "!min"])
      facts["module_setup"].as_bool.must_equal(true)
    end

    it "echoes the requested subset and module_setup in the facts (real meta keys)" do
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_subset": "min"}))))
      facts = result["ansible_facts"].as_h
      facts["gather_subset"].as_a.map(&.as_s).must_equal(["min"])
      facts["module_setup"].as_bool.must_equal(true)
    end

    it "gathers ansible_systemd only for all/systemd, never for a narrower subset (issue #2379)" do
      # Real's SystemdFactCollector is NOT in setup.py's
      # minimal_gather_subset, so tcharl.ansible_nameserver's
      # `gather_subset: [network]` setup dumped no ansible_systemd on the
      # round's host while this engine always added one (live-verified vs
      # 2.21.6: network and !all lack it, all and systemd have it).
      Krikri::FactsGatherer.gather_facts(["network"]).has_key?("ansible_systemd").must_equal(false)
      Krikri::FactsGatherer.gather_facts(["!all"]).has_key?("ansible_systemd").must_equal(false)
      # The positive facts need a systemd-managed host; without one real
      # has no ansible_systemd for `systemd`/`all` either.
      if Dir.exists?("/run/systemd/system")
        systemd = JSON.parse(Krikri::FactsGatherer.gather_facts(["systemd"])["ansible_systemd"].to_json)
        (systemd["version"].as_i64 > 0).must_equal(true)
      end
    end

    it "defaults the echoed subset to [\"all\"] (real argument-spec default)" do
      result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({}))))
      result["ansible_facts"]["gather_subset"].as_a.map(&.as_s).must_equal(["all"])
    end

    describe "filter" do
      # #run gathers real facts in-process, spawning ip/lsblk/... by PATH; the PATH-shim specs
      # swap PATH under ENV_MUTEX, so these take the same lock (seen flaking in fix-issues gates).
      serial!

      it "keeps only fnmatch-matching top-level keys (string form)" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "ansible_hostname"}))))
        facts = result["ansible_facts"].as_h
        facts.keys.must_equal(["ansible_hostname"])
      end

      it "splits a comma-separated string into multiple patterns" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "ansible_hostname,ansible_fips"}))))
        result["ansible_facts"].as_h.keys.sort!.must_equal(["ansible_fips", "ansible_hostname"])
      end

      it "accepts YAML list form" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": ["ansible_hostname", "ansible_fqdn"]}))))
        result["ansible_facts"].as_h.keys.sort!.must_equal(["ansible_fqdn", "ansible_hostname"])
      end

      it "supports shell-style globs and char classes" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "ansible_all_ipv[4]_addresses"}))))
        result["ansible_facts"].as_h.keys.must_equal(["ansible_all_ipv4_addresses"])
      end

      it "filters the meta keys too (live-verified shape)" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "ansible_hostname"}))))
        result["ansible_facts"].as_h.keys.wont_include("module_setup")
      end

      it "treats an empty string as no filter (live-verified)" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": ""}))))
        expect(result["ansible_facts"].as_h.size > 10).must_equal(true)
      end

      it "stamps discovered_interpreter_python post-filter only on the executor's first gather" do
        # Real playbook run: the FIRST setup invocation keeps the
        # interpreter-discovery stamp even under a filter matching
        # nothing (podman-diff setup case W1), later invocations and a
        # bare ad-hoc -m setup (no _first_gather param) never emit it.
        first = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "krikri_no_such_fact*", "_first_gather": "true"}))))
        first["ansible_facts"].as_h.keys.must_equal(["discovered_interpreter_python"])

        later = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "krikri_no_such_fact*"}))))
        later["ansible_facts"].as_h.must_be_empty
      end

      it "keeps a matched nested dict whole (filter only prunes level one)" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"filter": "ansible_memory_mb"}))))
        facts = result["ansible_facts"].as_h
        facts.size.must_equal(1)
        facts["ansible_memory_mb"].as_h["swap"].as_h["total"]?.wont_be_nil
      end
    end

    describe "gather_timeout parsing" do
      # #run gathers real facts in-process, spawning ip/lsblk/... by PATH; the PATH-shim specs
      # swap PATH under ENV_MUTEX, so these take the same lock (seen flaking in fix-issues gates).
      serial!

      it "accepts a JSON number" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_timeout": 3, "gather_subset": "min"}))))
        expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      end

      it "accepts a numeric string" do
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_timeout": "3", "gather_subset": "min"}))))
        expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      end

      it "fails with real check_type_int's message shape on a non-int" do
        # Live-verified: "argument 'gather_timeout' is of type str and
        # we were unable to convert to int: \"'abc'\" cannot be
        # converted to an int"
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"gather_timeout": "abc"}))))
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("argument 'gather_timeout' is of type str and we were unable to convert to int: \"'abc'\" cannot be converted to an int")
      end

      # The actual timeout TRIGGERING (a family collection genuinely
      # overrunning the deadline and being dropped with the "No ...
      # facts were gathered due to timeout." warning) is not asserted
      # here: it needs a deterministically slow collector, which none of
      # the real gatherers can be on CI. The fiber/scratch-drop
      # mechanism in gather_family_timed mirrors Ansible's
      # ThreadPool-based timeout decorator; its parse/validate surface
      # is what this spec pins.
    end

    describe "fact_path (ansible_local)" do
      # #run gathers real facts in-process, spawning ip/lsblk/... by PATH; the PATH-shim specs
      # swap PATH under ENV_MUTEX, so these take the same lock (seen flaking in fix-issues gates).
      serial!

      # Per-test dir (PluginSpecHelper.tmp_path, removed by the run_one
      # hook): a fixed /tmp path shared by both tests let one test's
      # cleanup delete the other's .fact files mid-run under -p.
      before_each do
        FileUtils.mkdir_p(PluginSpecHelper.tmp_path("fact-path"))
      end

      it "gathers JSON, sectioned ini, and script facts; stores Ansible's error strings for the rest" do
        dir = PluginSpecHelper.tmp_path("fact-path")
        File.write("#{dir}/json.fact", %({"json_key": 42, "nested": {"a": 1}}))
        File.write("#{dir}/ini.fact", "[main]\nhello=world\nfoo: bar\n")
        # A bare key=value with no [section] header is what real
        # configparser rejects (MissingSectionHeaderError) - the fact
        # becomes the same error string Ansible stores.
        File.write("#{dir}/noheader.fact", "hello=world\n")
        File.write("#{dir}/plain.fact", "plain text\n")
        script = "#{dir}/script.fact"
        File.write(script, "#!/bin/sh\necho '{\"from\": \"script\"}'\n")
        File.chmod(script, 0o755)
        failing = "#{dir}/failing.fact"
        # The failed script's stderr is the `err:` text, trailing newline
        # included (issue #3412: real 2.21.6 interpolates run_command's
        # err string verbatim).
        File.write(failing, "#!/bin/sh\necho oops >&2\nexit 3\n")
        File.chmod(failing, 0o755)

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        local = result["ansible_facts"]["ansible_local"].as_h

        local["json"].as_h["json_key"].as_i.must_equal(42)
        local["json"].as_h["nested"].as_h["a"].as_i.must_equal(1)
        local["ini"].as_h["main"].as_h.must_equal({"hello" => "world", "foo" => "bar"})
        local["script"].as_h["from"].as_s.must_equal("script")
        local["noheader"].as_s.must_equal("error loading facts as JSON or ini - please check content: #{dir}/noheader.fact")
        local["plain"].as_s.must_equal("error loading facts as JSON or ini - please check content: #{dir}/plain.fact")
        local["failing"].as_s.must_equal("Failure executing fact script (#{dir}/failing.fact), rc: 3, err: oops\n")
      end

      it "stores empty dicts for files with no parseable key lines, like configparser" do
        # Empty, whitespace-only and comment-only content is what
        # configparser accepts over zero sections (issue #3412): the fact
        # is {}, not the MissingSectionHeaderError string.
        dir = PluginSpecHelper.tmp_path("fact-path", "empty-likes")
        FileUtils.mkdir_p(dir)
        File.write("#{dir}/empty.fact", "")
        File.write("#{dir}/whitespace.fact", "   \n\t\n")
        File.write("#{dir}/comments.fact", "# hi\n; there\n\n")

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        local = result["ansible_facts"]["ansible_local"].as_h

        local["empty"].as_h.must_be_empty
        local["whitespace"].as_h.must_be_empty
        local["comments"].as_h.must_be_empty
      end

      it "reads a fact file that is not valid UTF-8 back as an empty dict" do
        # Real reads non-executable files in strict UTF-8 text mode and
        # swallows the UnicodeDecodeError, so the fact is {} (issue #3412;
        # local.py's "was not utf-8" branch is unreachable on Python 3).
        dir = PluginSpecHelper.tmp_path("fact-path", "binary")
        FileUtils.mkdir_p(dir)
        File.write("#{dir}/bin.fact", "\xff\xfe\x01bad\n")

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        result["ansible_facts"]["ansible_local"]["bin"].as_h.must_be_empty
      end

      it "applies configparser's BasicInterpolation to ini values" do
        # %% unescapes, %(key)s substitutes from the same section, keys are
        # optionxform'd (lowercased) - live-verified vs 2.21.6 (issue #3412).
        dir = PluginSpecHelper.tmp_path("fact-path", "interpolation")
        FileUtils.mkdir_p(dir)
        File.write("#{dir}/esc.fact", "[sec]\na=100%%\nb=2\n")
        File.write("#{dir}/ref.fact", "[sec]\nx=hello\nref=%(x)s\n")
        File.write("#{dir}/upper.fact", "[s]\nFoo=1\nBar=%(foo)s\n")

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        local = result["ansible_facts"]["ansible_local"].as_h

        local["esc"].as_h["sec"].as_h.must_equal({"a" => "100%", "b" => "2"})
        local["ref"].as_h["sec"].as_h.must_equal({"x" => "hello", "ref" => "hello"})
        local["upper"].as_h["s"].as_h.must_equal({"foo" => "1", "bar" => "1"})
      end

      it "stores configparser's per-option interpolation error string with its warning" do
        dir = PluginSpecHelper.tmp_path("fact-path", "pct-error")
        FileUtils.mkdir_p(dir)
        File.write("#{dir}/pct.fact", "[sec]\nbad=100%\n")
        expected = "error loading facts as ini - please check content: #{dir}/pct.fact ('%' must be followed by '%' or '(', found: '%')"

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        local = result["ansible_facts"]["ansible_local"].as_h

        local["pct"].as_s.must_equal(expected)
        warnings = result["warnings"].as_a.map(&.as_s)
        warnings.must_equal([expected])
      end

      it "drops ansible_local entirely when a failed option is followed by one that parses" do
        # Real's error handler replaces the fact dict with the error string
        # and continues; the next option's assignment then raises TypeError
        # and the whole LocalFactCollector dies - ansible_local is omitted
        # from the facts (live-verified vs 2.21.6, issue #3412).
        dir = PluginSpecHelper.tmp_path("fact-path", "crash")
        FileUtils.mkdir_p(dir)
        File.write("#{dir}/pctmid.fact", "[sec]\nbad=100%\ngood=1\n")

        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{dir}"}))))
        result["ansible_facts"].as_h.has_key?("ansible_local").must_equal(false)
        result["warnings"].as_a.size.must_equal(1)
      end

      it "always defines ansible_local, even with no fact_path directory at all" do
        # Real LocalFactCollector returns {'local': {}} unconditionally
        # when the path doesn't exist - ansible_local is {} there, never
        # undefined.
        result = JSON.parse(Krikri::FactsGatherer.run(config_with(%({"fact_path": "#{PluginSpecHelper.tmp_path("fact-path", "does-not-exist")}"}))))
        result["ansible_facts"]["ansible_local"].as_h.must_be_empty
      end
    end
  end

  describe "#fnmatch_to_regex" do
    it "translates the shell-style dialect Ansible's fnmatch uses" do
      {
        {"ansible_*_mb", "ansible_memfree_mb", true},
        {"ansible_*_mb", "ansible_memfree_mb_total", false},
        {"ansible_eth[0-2]", "ansible_eth1", true},
        {"ansible_eth[0-2]", "ansible_eth3", false},
        {"ansible_enp0s?", "ansible_enp0s3", true},
        {"ansible_enp?", "ansible_enp0s3", false},
        {"ansible_[!x]ost", "ansible_host", true},
        {"ansible_[!x]ost", "ansible_xost", false},
        {"ansible_[", "ansible_[", true},
        {"*", "anything_at_all", true},
      }.each do |(pattern, key, matches)|
        Krikri::FactsGatherer.fnmatch_to_regex(pattern).matches?(key).must_equal(matches)
      end
    end
  end
end
