require "../minitest_helper"

# Pins plugins/openssh_keypair.cr's backend-selection and validation
# order against real community.crypto.openssh_keypair (live-diffed vs
# ansible-playbook 2.19.11): the size validation runs for EVERY
# state (before the absent branch), and the opensshbin backend rejects
# any private_key_format other than auto.
describe "openssh_keypair backend selection" do
  exclusive! # PATH-shim specs mutate the process environment for their children

  it "validates the size even for state=absent" do
    work = PluginSpecHelper.tmp_path("keypair-absent-size")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssh_keypair", {
      "state" => "absent",
      "path"  => File.join(work, "id_test"),
      "type"  => "rsa",
      "size"  => "100",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "For RSA keys, the minimum size is 1024 bits and the default is 4096 bits. " \
      "Attempting to use bit lengths under 1024 will cause the module to fail.")
  end

  it "rejects a non-auto private_key_format on the opensshbin backend" do
    work = PluginSpecHelper.tmp_path("keypair-format")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssh_keypair", {
      "path"               => File.join(work, "id_test"),
      "backend"            => "opensshbin",
      "private_key_format" => "pkcs8",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "'auto' is the only valid option for 'private_key_format' when 'backend' is not 'cryptography'")
  end

  it "fails an out-of-range ECDSA size with the updated wording" do
    work = PluginSpecHelper.tmp_path("keypair-ecdsa-size")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssh_keypair", {
      "path" => File.join(work, "id_test"),
      "type" => "ecdsa",
      "size" => "512",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "For ECDSA keys, size determines the key length by selecting from one of three elliptic curve sizes: " \
      "256, 384 or 521 bits. Attempting to use bit lengths other than these three values for ECDSA keys " \
      "will cause this module to fail.")
  end

  it "keeps community.crypto's own 'this module' wording for a tiny ECDSA size" do
    work = PluginSpecHelper.tmp_path("keypair-ecdsa-size-tiny")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssh_keypair", {
      "path" => File.join(work, "id_test"),
      "type" => "ecdsa",
      "size" => "2",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "For ECDSA keys, size determines the key length by selecting from one of three elliptic curve sizes: " \
      "256, 384 or 521 bits. Attempting to use bit lengths other than these three values for ECDSA keys " \
      "will cause this module to fail.")
  end

  it "reports public_key without the comment" do
    work = PluginSpecHelper.tmp_path("keypair-pubkey-comment")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssh_keypair", {
      "path"    => File.join(work, "id_test"),
      "type"    => "ed25519",
      "comment" => "Created by ansible",
    })
    result["comment"].as_s.must_equal("Created by ansible")
    result["public_key"].as_s.split(' ').size.must_equal(2)
  end

  it "fails an existing file that is not a private key for the default regenerate mode" do
    work = PluginSpecHelper.tmp_path("keypair-unreadable-file")
    Dir.mkdir_p(work)
    # The kpg corpus seeds /tmp/kpg-work/dest-0400.txt with plain text, and
    # community.crypto's KeypairBackend._validate_key_load aborts (rather
    # than regenerating) for every regenerate mode but the two that allow
    # replacing a broken key.
    path = File.join(work, "id_test")
    File.write(path, "kpg locked dest\nsecond line\n")
    File.chmod(path, 0o400)

    result = PluginSpecHelper.run("openssh_keypair", {
      "path"                => path,
      "_ansible_check_mode" => "true",
    })
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Unable to read the key. The key is protected with a passphrase or broken. " \
      "Will not proceed. To force regeneration, call the module with `generate` set to " \
      "`full_idempotence` or `always`, or with `force=true`.")
  end

  it "regenerates an unreadable existing key when regenerate allows it" do
    work = PluginSpecHelper.tmp_path("keypair-regenerate-broken")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")
    File.write(path, "not a key\n")

    result = PluginSpecHelper.run("openssh_keypair", {
      "path"                => path,
      "regenerate"          => "full_idempotence",
      "_ansible_check_mode" => "true",
    })
    (result["failed"]?.try(&.as_bool) || false).must_equal(false)
    result["changed"].as_bool.must_equal(true)
    # A check-mode preview still reports the backend's full result dict -
    # and nothing generated means empty fingerprint/public_key/comment -
    # with no `msg` (issue #2639).
    result["msg"]?.must_be_nil
    # The plugin wire dict carries these seven; the controller adds the
    # registered result's `failed: false`.
    result.as_h.keys.sort!.must_equal(%w[changed comment filename fingerprint public_key size type])
    result["fingerprint"].as_s.must_equal("")
    result["public_key"].as_s.must_equal("")
    result["comment"].as_s.must_equal("")
  end

  it "leaves the success result without a msg and with an empty comment by default" do
    work = PluginSpecHelper.tmp_path("keypair-default-comment")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    result = PluginSpecHelper.run("openssh_keypair", {"path" => path})
    result["msg"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.sort!.must_equal(%w[changed comment filename fingerprint public_key size type])
    # generate_keypair always passes -C '', so ssh-keygen's user@host
    # default comment never reaches the generated key.
    result["comment"].as_s.must_equal("")
    File.read("#{path}.pub").strip.split(' ').size.must_equal(2)
    result["public_key"].as_s.split(' ').size.must_equal(2)

    unchanged = PluginSpecHelper.run("openssh_keypair", {"path" => path})
    unchanged["changed"].as_bool.must_equal(false)
    unchanged["msg"]?.must_be_nil
  end

  it "regenerates a key whose type differs at the same bit size" do
    work = PluginSpecHelper.tmp_path("keypair-type-swap")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519"})
    result = PluginSpecHelper.run("openssh_keypair", {
      "path" => path,
      "type" => "ecdsa",
      "size" => "256",
    })
    result["changed"].as_bool.must_equal(true)
    result["type"].as_s.must_equal("ecdsa")
    result["public_key"].as_s.starts_with?("ecdsa-sha2-nistp256").must_equal(true)
  end

  it "fails regenerate=fail on a key of another type or size" do
    work = PluginSpecHelper.tmp_path("keypair-regenerate-fail")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519"})
    result = PluginSpecHelper.run("openssh_keypair", {
      "path"       => path,
      "type"       => "rsa",
      "size"       => "2048",
      "regenerate" => "fail",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Key has wrong type and/or size. Will not proceed. To force regeneration, call the " \
      "module with `generate` set to `partial_idempotence`, `full_idempotence` or `always`, " \
      "or with `force=true`.")
  end

  it "restores a missing public key from the private key" do
    work = PluginSpecHelper.tmp_path("keypair-restore-public")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519", "comment" => "keepme"})
    File.delete("#{path}.pub")

    result = PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519", "comment" => "keepme"})
    result["changed"].as_bool.must_equal(true)
    File.exists?("#{path}.pub").must_equal(true)
    result["public_key"].as_s.starts_with?("ssh-ed25519 ").must_equal(true)
    # _restore_public_key writes PublicKey.__str__ ("type data", no
    # comment) and then asks ssh-keygen -c to apply `comment:`; ssh-keygen
    # refuses when the private key already carries that comment, so the
    # restored .pub legitimately has none (the community.crypto quirk this
    # pins).
    result["comment"].as_s.must_equal("")
    File.read("#{path}.pub").strip.split(' ').size.must_equal(2)
  end

  it "reports the removed key on state=absent" do
    work = PluginSpecHelper.tmp_path("keypair-absent-result")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    created = PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519"})
    removed = PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519", "state" => "absent"})
    removed["changed"].as_bool.must_equal(true)
    removed["msg"]?.must_be_nil
    removed["filename"].as_s.must_equal(path)
    removed["fingerprint"].as_s.must_equal(created["fingerprint"].as_s)
    removed["public_key"].as_s.must_equal(created["public_key"].as_s)
    File.exists?(path).must_equal(false)
    File.exists?("#{path}.pub").must_equal(false)

    again = PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519", "state" => "absent"})
    again["changed"].as_bool.must_equal(false)
    again["size"].as_i.must_equal(256)
    again["type"].as_s.must_equal("ed25519")
    again["fingerprint"].as_s.must_equal("")
  end

  it "does not touch the files in check mode" do
    work = PluginSpecHelper.tmp_path("keypair-check-mode-attrs")
    Dir.mkdir_p(work)
    path = File.join(work, "id_test")

    PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "ed25519", "comment" => "seeded"})
    before = File.info(path).permissions.value

    result = PluginSpecHelper.run("openssh_keypair", {
      "path"                => path,
      "type"                => "ed25519",
      "comment"             => "seeded",
      "mode"                => "0604",
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    (File.info(path).permissions.value & 0o7777).must_equal(before & 0o7777)
  end

  it "names the missing base directory in the failure" do
    work = PluginSpecHelper.tmp_path("keypair-missing-dir")
    Dir.mkdir_p(work)
    missing = File.join(work, "nodir")
    path = File.join(missing, "id_test")

    result = PluginSpecHelper.run("openssh_keypair", {"path" => path})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("The directory #{missing} does not exist or the file is not a directory")
    result["name"].as_s.must_equal(missing)
  end

  it "reports a failed ssh-keygen the way run_command does" do
    work = PluginSpecHelper.tmp_path("keypair-keygen-failure")
    Dir.mkdir_p(work)
    shim_dir = File.join(work, "bin")
    Dir.mkdir_p(shim_dir)
    File.write(File.join(shim_dir, "ssh-keygen"), "#!/bin/sh\nprintf 'unknown key type dsa\\r\\n' >&2\nexit 255\n")
    File.chmod(File.join(shim_dir, "ssh-keygen"), 0o755)
    path = File.join(work, "id_test")

    with_path_prefixed(shim_dir) do
      result = PluginSpecHelper.run("openssh_keypair", {"path" => path, "type" => "dsa"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("unknown key type dsa")
      result["rc"].as_i.must_equal(255)
      result["stderr_lines"].as_a.map(&.as_s).must_equal(["unknown key type dsa"])
      result["stdout_lines"].as_a.size.must_equal(0)
      # real stages the keypair in its per-task module tmpdir and names
      # that path (and the full argv) in the failing command line.
      result["cmd"].as_s.must_match(%r{\A#{Regex.escape(File.join(shim_dir, "ssh-keygen"))} -q -N '' -b 1024 -t dsa -f .+/ansible-tmp-[\d.]+-\d+-\d+/id_test -C ''\z})
    end
  end
end

# Runs the block with *shim_dir* first on PATH, restoring the previous value
# afterwards. PATH is process-wide and the plugin is spawned as a child, so
# the describe above runs exclusive! (a serial! window still lets concurrent
# non-serial tests' children see the shim) and this holds the same mutex the
# other PATH-shim specs take.
private def with_path_prefixed(shim_dir : String, &) : Nil
  PluginSpecHelper::ENV_MUTEX.synchronize do
    old_path = ENV["PATH"]?
    ENV["PATH"] = "#{shim_dir}:#{old_path}"
    begin
      yield
    ensure
      old_path ? (ENV["PATH"] = old_path) : (ENV.delete("PATH"))
    end
  end
end
