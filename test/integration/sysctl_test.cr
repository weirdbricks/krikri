require "../minitest_helper"
require "file_utils"

private def fresh_conf(name : String, seed : String = "") : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, seed)
  path
end

describe "sysctl plugin" do
  it "updates an existing key in place, preserving comments and other lines" do
    conf = fresh_conf("update.conf", "# custom sysctl\nnet.ipv4.ip_forward=0\n")

    result = PluginSpecHelper.run("sysctl", {
      "name" => "net.ipv4.ip_forward", "value" => "1", "sysctl_file" => conf, "reload" => "false",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("# custom sysctl\nnet.ipv4.ip_forward=1\n")
  end

  # ansible.posix.sysctl's argument_spec declares `name` with aliases
  # ['key'] and `value` with ['val'] (sysctl.py:423-424), so the alias
  # spelling is a documented way to write the task - gwerlas.system's
  # "Networks - IPv6 support" uses `key:` (issue #2322). Real ansible
  # resolves the alias before every argument check, so it reported ok where
  # this plugin failed with "missing required argument: name".
  it "resolves name's key: and value's val: argument-spec aliases" do
    conf = fresh_conf("aliases.conf")

    result = PluginSpecHelper.run("sysctl", {
      "key" => "net.ipv4.ip_forward", "val" => "1", "sysctl_file" => conf, "reload" => "false",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=1\n")
  end

  it "reports changed: false on an idempotent rerun" do
    conf = fresh_conf("idempotent.conf")
    params = {"name" => "net.ipv4.ip_forward", "value" => "1", "sysctl_file" => conf, "reload" => "false"}
    PluginSpecHelper.run("sysctl", params)

    result = PluginSpecHelper.run("sysctl", params)

    result["changed"].as_bool.must_equal(false)
  end

  it "appends a new key that isn't present yet" do
    conf = fresh_conf("append.conf", "net.ipv4.ip_forward=1\n")

    result = PluginSpecHelper.run("sysctl", {"name" => "vm.swappiness", "value" => "10", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=1\nvm.swappiness=10\n")
  end

  it "removes the key entirely with state: absent" do
    conf = fresh_conf("remove.conf", "net.ipv4.ip_forward=1\nvm.swappiness=10\n")

    result = PluginSpecHelper.run("sysctl", {"name" => "vm.swappiness", "state" => "absent", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=1\n")
  end

  it "reports changed: false removing a key that isn't present" do
    conf = fresh_conf("remove-noop.conf", "net.ipv4.ip_forward=1\n")

    result = PluginSpecHelper.run("sysctl", {"name" => "never.there", "state" => "absent", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(false)
  end

  # Crystal's YAML layer demotes u64-range integers to Float64, so a
  # role's `kernel.shmall: 18446744073692774399` reaches this plugin as
  # the string "1.8446744073692774e+19" - `sysctl -w` rejects the
  # exponent notation ("Invalid argument") where real Ansible writes
  # plain digits (jtprogru.sysctl, round 1300003).
  it "writes a scientific-notation u64 value as plain decimal digits" do
    conf = fresh_conf("big-int.conf", "kernel.shmall=18446744073692774399\n")

    result = PluginSpecHelper.run("sysctl", {
      "name" => "kernel.shmall", "value" => "1.8446744073692774e+19",
      "sysctl_file" => conf, "reload" => "false",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("kernel.shmall=18446744073692774400\n")
  end

  it "keeps a below-Int64-max scientific-notation value as the float renders it (real str(float) behavior)" do
    conf = fresh_conf("small-float.conf", "vm.swappiness=1e3\n")

    PluginSpecHelper.run("sysctl", {"name" => "vm.swappiness", "value" => "1e3", "sysctl_file" => conf, "reload" => "false"})

    File.read(conf).must_equal("vm.swappiness=1e3\n")
  end

  it "creates the file from scratch when it doesn't exist yet" do
    conf = PluginSpecHelper.tmp_path("new-file.conf")
    File.delete(conf) if File.exists?(conf)

    result = PluginSpecHelper.run("sysctl", {"name" => "vm.swappiness", "value" => "5", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("vm.swappiness=5\n")
  end

  it "does not write anything in check mode" do
    conf = fresh_conf("check-mode.conf", "net.ipv4.ip_forward=1\n")

    result = PluginSpecHelper.run("sysctl", {
      "name" => "vm.swappiness", "value" => "10", "sysctl_file" => conf, "reload" => "false", "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=1\n")
  end

  it "fails the task when sysctl_set: true and the live `sysctl -w` call itself fails" do
    # Proactive audit fix (same bug shape as apt_repository.cr's own
    # update_cache failure this round, found in a different plugin):
    # apply_kernel_value's `sysctl -w` result used to be discarded
    # entirely - execute() unconditionally returned failed: false
    # regardless of whether the live kernel-parameter set actually
    # succeeded. Ansible.posix.sysctl fails the task when this
    # fails, unless ignoreerrors: is set. Using a bogus dotted name
    # here (real `sysctl -w` genuinely fails on any Linux host for a
    # name with no matching /proc/sys/ path - verified directly against
    # the real `sysctl` binary, not assumed) - no real kernel parameter
    # is touched either way.
    conf = fresh_conf("sysctl-set-fail.conf")
    bogus_name = "this.is.not.a.real.sysctl.key.crystal_ansible_spec"

    result = PluginSpecHelper.run("sysctl", {
      "name"        => bogus_name,
      "value"       => "1",
      "sysctl_file" => conf,
      "sysctl_set"  => "true",
      "reload"      => "false",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(bogus_name)
  end

  it "does not fail on a live sysctl -w failure when ignoreerrors: true" do
    conf = fresh_conf("sysctl-set-ignore.conf")
    bogus_name = "this.is.not.a.real.sysctl.key.crystal_ansible_spec"

    result = PluginSpecHelper.run("sysctl", {
      "name"         => bogus_name,
      "value"        => "1",
      "sysctl_file"  => conf,
      "sysctl_set"   => "true",
      "ignoreerrors" => "true",
      "reload"       => "false",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "applies a space-separated value via sysctl_set without splitting it into two shell words" do
    # apply_kernel_value used to build `sysctl -w name=value` with value
    # unquoted - a space-separated value (net.ipv4.ip_local_port_range's
    # own real shape: "32768 65535") split into two shell words, so
    # sysctl set only the first token and then failed on the second as a
    # bogus bare key, failing the whole task where
    # ansible.posix.sysctl's own quoted write succeeds. Found via
    # juju4.harden_sysctl, round 60128. Re-applies the key's own CURRENT
    # live value (read directly from /proc/sys first) so this is a
    # verified no-op against the real kernel, not a mutation the spec
    # needs to undo.
    key_path = "/proc/sys/net/ipv4/ip_local_port_range"
    skip "no #{key_path} on this host" unless File.exists?(key_path)
    skip "sysctl -w needs root" unless PluginSpecHelper.running_as_root?
    current_value = File.read(key_path).strip.split(/\s+/).join(" ")

    conf = fresh_conf("space-value.conf")
    result = PluginSpecHelper.run("sysctl", {
      "name" => "net.ipv4.ip_local_port_range", "value" => current_value,
      "sysctl_file" => conf, "sysctl_set" => "true", "reload" => "false",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "normalizes boolean values to 1/0 like real _parse_value, and stays idempotent across equivalent booleans" do
    # Real _parse_value turns y/yes/on/1/true (any case) into "1" and
    # n/no/off/0/false into "0" before comparing or writing, so value:
    # yes then value: true is a no-op rerun, not a second change.
    conf = fresh_conf("bool-normalize.conf")

    result = PluginSpecHelper.run("sysctl", {"name" => "net.ipv4.krikri_spec_bool", "value" => "yes", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.krikri_spec_bool=1\n")

    rerun = PluginSpecHelper.run("sysctl", {"name" => "net.ipv4.krikri_spec_bool", "value" => "true", "sysctl_file" => conf, "reload" => "false"})

    rerun["changed"].as_bool.must_equal(false)
    File.read(conf).must_equal("net.ipv4.krikri_spec_bool=1\n")
  end

  it "rewrites a loosely-spaced existing key line in real fix_lines form (key=value, stripped)" do
    # Real fix_lines re-emits every parsed key as "key=value" with both
    # sides stripped, so pre-existing "key = value" spacing is
    # normalized on the next write of the file.
    conf = fresh_conf("spacing.conf", "net.ipv4.ip_forward = 0\n")

    result = PluginSpecHelper.run("sysctl", {"name" => "net.ipv4.ip_forward", "value" => "1", "sysctl_file" => conf, "reload" => "false"})

    result["changed"].as_bool.must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=1\n")
  end

  it "fails with a clear message when value is missing for state: present" do
    conf = fresh_conf("missing-value.conf")

    result = PluginSpecHelper.run("sysctl", {"name" => "vm.swappiness", "sysctl_file" => conf, "reload" => "false"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("value")
  end

  it "fails with a clear message when name is missing" do
    result = PluginSpecHelper.run("sysctl", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("name")
  end

  # Real reload_sysctl's failure is a bare fail_json(msg="Failed to
  # reload sysctl: ...") - no name/sysctl_file echo (live-verified vs
  # 2.19.11: fatal => {"changed": false, "msg": "Failed to reload
  # sysctl: sysctl: cannot stat /proc/sys/ajdstr: ..."}). The reload
  # genuinely fails here either way: non-root gets permission denied,
  # root gets "cannot stat" for the bogus key - no kernel state is
  # touched in either case.
  it "fails reload with msg only - no name/sysctl_file echo" do
    conf = fresh_conf("reload-fail.conf")

    result = PluginSpecHelper.run("sysctl", {"name" => "krikri.parity.probe", "value" => "1", "sysctl_file" => conf})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Failed to reload sysctl: ").must_equal(true)
    result.as_h.has_key?("name").must_equal(false)
    result.as_h.has_key?("sysctl_file").must_equal(false)
  end

  # ansible.posix.sysctl imports `to_native` from the deprecated
  # ansible.module_utils._text shim (sysctl.py:108), so ansible-core
  # 2.21.6 deprecates every sysctl task the moment the module is
  # imported - on stderr as the hint line plus one [DEPRECATION WARNING],
  # and in the registered result's `deprecations` list (live-verified:
  # `r1.deprecations` is exactly one entry, msg without a removal tail).
  # krikri wrote the same file but printed neither line (issue #992,
  # officel.sysctl-conf round 29902200).
  it "carries the module_utils._text import deprecation on every result" do
    conf = fresh_conf("text-deprecation.conf")

    result = PluginSpecHelper.run("sysctl", {"name" => "net.ipv4.ip_forward", "value" => "1", "sysctl_file" => conf, "reload" => "false"})

    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated. " \
      "This feature will be removed from ansible-core version 2.24. " \
      "Use ansible.module_utils.common.text.converters instead.",
    ])
    result["deprecations"].as_a.must_equal([
      JSON.parse({
        "msg"             => "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
        "collection_name" => "ansible.builtin",
        "version"         => "2.24",
        "deprecator"      => {"resolved_name" => "ansible.builtin", "type" => nil},
      }.to_json),
    ])
  end

  # The collection happens before argument validation, so a fail_json
  # exit carries the same entry - real's module bootstrap collects the
  # import deprecation, then the fail_json result is returned with it.
  it "carries the import deprecation on a fail_json exit too" do
    result = PluginSpecHelper.run("sysctl", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["_ansible_core_deprecations"].as_a.size.must_equal(1)
    result["deprecations"].as_a.size.must_equal(1)
  end

  # The 2.1.x sysctl.py is the one that imports from the deprecated
  # `_text` shim: ansible.posix 2.2.x takes `to_native` from
  # `ansible.module_utils.common.text.converters` (sysctl.py:134),
  # which deprecates nothing - so a 2.2.x run carries no entry at all,
  # on any exit path (issue #1060's release split).
  it "carries no import deprecation when the resolved collection release is 2.2.x" do
    result = PluginSpecHelper.run("sysctl", {} of String => String, collection_version: "2.2.2")

    result["failed"].as_bool.must_equal(true)
    result.as_h.has_key?("deprecations").must_equal(false)
    result.as_h.has_key?("_ansible_core_deprecations").must_equal(false)
  end

  # ansible.posix.sysctl's write_sysctl() stages the rewrite with
  # tempfile.mkstemp('.conf', '.ansible_m_sysctl_', dirname(realpath(
  # sysctl_file))) and calls AnsibleModule#atomic_move - the destination
  # inode is REPLACED, never opened for writing. The kpg work tree seeds
  # exactly this shape (`dest-0444.txt`/`dest-0400.txt`) to compare
  # replace-vs-write-in-place, and the old in-place File.write failed the
  # task with "Permission denied" where real reported changed (issue
  # #2637).
  it "rewrites a read-only sysctl_file in place-of-inode, keeping its mode" do
    conf = fresh_conf("read-only.conf", "net.ipv4.ip_forward=0\n")
    File.chmod(conf, 0o444)

    result = PluginSpecHelper.run("sysctl", {
      "name" => "vm.swappiness", "value" => "10", "sysctl_file" => conf, "reload" => "false",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(conf).must_equal("net.ipv4.ip_forward=0\nvm.swappiness=10\n")
    File.info(conf).permissions.value.must_equal(0o444)
  end

  # atomic_move's "creating" branch chmods the new destination to
  # 0666 & ~umask - not File.write's 0644 - which is the mode the kpg
  # state oracle compares on a fresh system.
  it "gives a not-yet-existing sysctl_file 0666 & ~umask like atomic_move" do
    conf = PluginSpecHelper.tmp_path("created-mode.conf")
    File.delete(conf) if File.exists?(conf)

    result = PluginSpecHelper.run("sysctl", {
      "name" => "vm.swappiness", "value" => "5", "sysctl_file" => conf, "reload" => "false",
    }, umask: 0o002)

    result["changed"].as_bool.must_equal(true)
    File.info(conf).permissions.value.must_equal(0o664)
  end

  # main()'s blank checks compare the RAW params, before process()
  # strips them: only an explicit "" is an error, so a whitespace-only
  # name/value strips to an empty key/blank value and IS written
  # (live-verified vs ansible-core 2.21.6 + ansible.posix 2.1.0).
  it "accepts a whitespace-only name and value, writing the stripped forms" do
    conf = fresh_conf("blank-args.conf")

    blank_value = PluginSpecHelper.run("sysctl", {
      "name" => "vm.blank", "value" => "   ", "sysctl_file" => conf, "reload" => "false",
    })
    blank_value["changed"].as_bool.must_equal(true)
    falsey?(blank_value["failed"]?.try(&.as_bool)).must_equal(true)

    blank_name = PluginSpecHelper.run("sysctl", {
      "name" => "   ", "value" => "1", "sysctl_file" => conf, "reload" => "false",
    })
    blank_name["changed"].as_bool.must_equal(true)
    falsey?(blank_name["failed"]?.try(&.as_bool)).must_equal(true)

    File.read(conf).must_equal("vm.blank=\n=1\n")
  end

  # `value:` with no value at all is NOT the required_if miss (the key is
  # present) - it reaches main()'s own `value is None` guard, whose
  # wording is "value cannot be None", not "blank".
  it "reports a null value as value cannot be None" do
    conf = fresh_conf("null-value.conf")
    result = PluginSpecHelper.run_raw("sysctl", {
      "name"        => JSON::Any.new("vm.nullvalue"),
      "value"       => JSON::Any.new(nil),
      "sysctl_file" => JSON::Any.new(conf),
      "reload"      => JSON::Any.new("false"),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value cannot be None")
  end

  # read_sysctl_file only reads `os.path.isfile(sysctl_file)`, so a
  # directory is left unread and the module goes on to rewrite it, where
  # atomic_move's rename fails EISDIR. The mkstemp name's 8 random
  # characters move between runs (the kpg harness masks them), so only
  # the shape is pinned here.
  it "crashes with real's Could not replace wording when sysctl_file is a directory" do
    dir = PluginSpecHelper.tmp_path("a-directory")
    Dir.mkdir(dir) unless Dir.exists?(dir)

    result = PluginSpecHelper.run("sysctl", {
      "name" => "vm.isdir", "value" => "1", "sysctl_file" => dir, "reload" => "false",
    })

    result["failed"].as_bool.must_equal(true)
    # mkstemp stages beside the destination, so with a directory for
    # sysctl_file the stage lands in that directory's PARENT.
    parent = File.dirname(dir)
    result["msg"].as_s.must_match(/\ATask failed: Module failed: Could not replace '#{Regex.escape(dir)}' with '#{Regex.escape(parent)}\/\.ansible_m_sysctl_[a-z0-9_]{8}\.conf': \[Errno 21\] Is a directory: b'/)
  end

  # mkstemp runs in the realpath's own directory, so a missing parent is a
  # chained OSError from tempfile, not a write error.
  it "crashes with tempfile's Errno text when the sysctl_file parent is missing" do
    missing = PluginSpecHelper.tmp_path("no-such-dir/sysctl.conf")

    result = PluginSpecHelper.run("sysctl", {
      "name" => "vm.nodir", "value" => "1", "sysctl_file" => missing, "reload" => "false",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\ATask failed: Module failed: \[Errno 2\] No such file or directory: '#{Regex.escape(File.dirname(missing))}\/\.ansible_m_sysctl_[a-z0-9_]{8}\.conf'\z/)
  end
end
