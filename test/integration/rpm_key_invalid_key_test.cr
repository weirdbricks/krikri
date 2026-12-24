require "../minitest_helper"

# Issue #938 (kpg rpm_key chaos, WrongType on `key`): real rpm_key resolves
# `key` as URL -> bare key ID -> a file that exists on the target, and
# anything else fails right there with "Not a valid key <key>"
# (rpm_key.py's RpmKey.__init__), before the PGP parser is ever asked for
# key material. `key: 67` is not 8+ hex chars and is not a file, so
# ansible-playbook reports "Not a valid key 67" - krikri used to fall
# through to the parser and report its "Failed to get keyid" wording
# instead. Fake `rpm`/`rpmkeys` sit first on the plugin's own PATH so the
# module's two `get_bin_path` preconditions (checked before key
# resolution, rpmkeys second - live-verified order on Rocky 9) pass
# without any RPM database on this host.
describe "rpm_key key resolution (issue #938)" do
  it "rejects a key that is neither a key ID, a URL nor a target file" do
    shim = PluginSpecHelper.tmp_path("rpm-key-invalid-shim-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      result = PluginSpecHelper.run("rpm_key", {"key" => "67", "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Not a valid key 67")
    ensure
      FileUtils.rm_r(shim)
    end
  end

  it "does not strip leading whitespace before the key ID regex (only spaces are removed)" do
    shim = PluginSpecHelper.tmp_path("rpm-key-invalid-shim4-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      result = PluginSpecHelper.run("rpm_key", {"key" => "\tDEADB33F", "state" => "absent"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Not a valid key \tDEADB33F")
    ensure
      FileUtils.rm_r(shim)
    end
  end

  # `key: 0xdeadbeefcafeb00d` is a YAML integer, so the real module's
  # `type: str` hands Python str(int) = "16045690984503095309" - whose
  # leading 8 characters are hex, i.e. Ansible's is_keyid matches and the
  # key resolves as a key ID, not as a file (live-verified on the kpg
  # Rocky container: state=absent exits ok with changed=False). krikri
  # marks such a wide integer with BIGINT_SENTINEL_PREFIX on its param
  # wire, so the plugin must see the bare digits, never the marker.
  it "reads a too-wide integer key as the digits Python's str(int) gives" do
    shim = PluginSpecHelper.tmp_path("rpm-key-invalid-shim3-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 1\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    wide_int = Krikri::BIGINT_SENTINEL_PREFIX + "16045690984503095309"
    begin
      result = PluginSpecHelper.run("rpm_key", {"key" => wide_int, "state" => "absent"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"]?.must_be_nil
    ensure
      FileUtils.rm_r(shim)
    end
  end

  it "rejects the same key for state=absent, which resolves it the same way" do
    shim = PluginSpecHelper.tmp_path("rpm-key-invalid-shim2-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      result = PluginSpecHelper.run("rpm_key", {"key" => "67", "state" => "absent"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Not a valid key 67")
    ensure
      FileUtils.rm_r(shim)
    end
  end

  # RpmKey.__init__ resolves rpm, then rpmkeys, BEFORE it ever looks at
  # `key:` - live-verified on Rocky 9 / ansible-core 2.21.6 with
  # /usr/bin/rpmkeys renamed away: even a garbage key reports the
  # rpmkeys failure, not "Not a valid key". The old plugin checked
  # only rpm, so an rpm-only host (rpm < 4.14) proceeded where ansible
  # fails. The msg's path list is this host's own PATH, so only the
  # executable name and shape are pinned.
  it "requires rpmkeys before judging the key at all" do
    shim = PluginSpecHelper.tmp_path("rpm-key-norpmkeys-shim-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)

    begin
      # A PATH holding only the shim dir + the standard dirs: rpmkeys
      # exists nowhere on this Debian host, so the precondition fails
      # regardless of what else the host PATH carries.
      env = {"PATH" => "#{shim}:/usr/bin:/bin"}
      if File.exists?("/usr/bin/rpmkeys") || File.exists?("/bin/rpmkeys")
        skip "host has a real rpmkeys; the precondition cannot be shown missing here"
      end
      result = PluginSpecHelper.run("rpm_key", {"key" => "67", "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\AFailed to find required executable "rpmkeys" in paths: /)
    ensure
      FileUtils.rm_r(shim)
    end
  end
end
