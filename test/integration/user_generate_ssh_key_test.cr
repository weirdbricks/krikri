require "file_utils"
require "../minitest_helper"

# Regression spec for round 84001 (abaez.user): the user plugin never read
# generate_ssh_key: (or any of its ssh_key_* friends) at all, so a
# `generate_ssh_key: yes` task never generated a keypair and always
# reported ok where Ansible generates via ssh-keygen and reports
# changed. These specs exercise the real plugin binary against a temp
# directory via an ABSOLUTE ssh_key_file (relative paths resolve against
# the account's real home, which would mutate a developer's own ~/.ssh) -
# no account is created, modified, or removed here.
private TEST_USER = ENV["USER"]?.try(&.empty?) == false ? ENV["USER"] : `id -un`.strip

describe "user plugin generate_ssh_key" do
  it "generates the keypair for a missing key and reports changed" do
    dir = File.tempname("krikri-ssh-key")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")

    begin
      result = PluginSpecHelper.run("user", {
        "name"             => TEST_USER,
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => key_path,
        "ssh_key_comment"  => "krikri-spec",
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["ssh_key_file"].as_s.must_equal(key_path)
      result["ssh_public_key"].as_s.must_include("ssh-ed25519")
      result["ssh_public_key"].as_s.must_include("krikri-spec")
      result["ssh_fingerprint"].as_s.must_include("SHA256:")
      File.exists?(key_path).must_equal(true)
      File.exists?(key_path + ".pub").must_equal(true)
      File.read(key_path).must_include("PRIVATE KEY")
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  it "reports ok on rerun without regenerating (idempotent, key preserved)" do
    dir = File.tempname("krikri-ssh-key")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")

    begin
      PluginSpecHelper.run("user", {
        "name"             => TEST_USER,
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => key_path,
      })

      # Sanity: the first run really did create the key.
      File.exists?(key_path).must_equal(true)
      before = File.read(key_path)

      result = PluginSpecHelper.run("user", {
        "name"             => TEST_USER,
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => key_path,
      })

      result["changed"].as_bool.must_equal(false)
      # Main() always sets ssh_key_file/ssh_public_key/ssh_fingerprint
      # after ssh_key_gen when rc is not None, even on the
      # already-exists skip; only the warning is new.
      result["ssh_key_file"].as_s.must_equal(key_path)
      result["ssh_public_key"].as_s.must_include("ssh-ed25519")
      result["ssh_fingerprint"].as_s.must_include("SHA256:")
      File.read(key_path).must_equal(before)
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  it "would generate in check mode without creating anything" do
    dir = File.tempname("krikri-ssh-key")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")

    begin
      result = PluginSpecHelper.run("user", {
        "name"                => TEST_USER,
        "generate_ssh_key"    => "true",
        "ssh_key_file"        => key_path,
        "_ansible_check_mode" => "true",
      })

      result["changed"].as_bool.must_equal(true)
      File.exists?(key_path).must_equal(false)
      # Issue #2579: main()'s ssh-key tail sets all three fields on the
      # check-mode rc-0 path too. The key file was not created, so
      # ssh_key_fingerprint's `err.strip()` (empty) is the fingerprint and
      # the public key is null.
      result["ssh_fingerprint"].as_s.must_equal("")
      result["ssh_key_file"].as_s.must_equal(key_path)
      result["ssh_public_key"]?.try(&.raw).must_be_nil
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  # Issue #2579: real's force branch warns once per existing key file and
  # os.unlink()s the public key BEFORE the check-mode guard, so a
  # --check force run still deletes the .pub; krikri neither warned nor
  # touched it and dropped the ssh_key_* fields.
  it "warns for both existing files and unlinks the .pub in check mode when force is set" do
    dir = File.tempname("krikri-ssh-key-force")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")
    File.write(key_path, "not a real key")
    File.write(key_path + ".pub", "ssh-ed25519 AAAA krikri-spec")

    begin
      result = PluginSpecHelper.run("user", {
        "name"                => TEST_USER,
        "generate_ssh_key"    => "true",
        "ssh_key_file"        => key_path,
        "force"               => "true",
        "_ansible_check_mode" => "true",
      })

      result["changed"].as_bool.must_equal(true)
      warnings = result["warnings"].as_a.map(&.as_s)
      warnings.must_equal([
        "Overwriting existing ssh key private file \"#{key_path}\"",
        "Overwriting existing ssh key public file \"#{key_path}.pub\"",
      ])
      File.exists?(key_path + ".pub").must_equal(false)
      File.exists?(key_path).must_equal(true)
      result["ssh_key_file"].as_s.must_equal(key_path)
      result["ssh_public_key"]?.try(&.raw).must_be_nil
      result["ssh_fingerprint"].as_s.empty?.must_equal(false)
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  # Regression for issue #501 (fiaasco.borgbackup): real user.py declares
  # ssh_key_file type='path', so AnsibleModule runs os.path.expanduser on
  # it before the module sees it - "~root/.ssh/id_borg_rsa" arrives
  # absolute and the key gets generated, while krikri treated the tilde
  # path as relative and joined it onto the home (mkdir on a literal
  # '~root' directory). The account below is one whose passwd home does
  # not exist on purpose: with expansion working the path becomes
  # absolute and the home is never consulted, but if expansion ever
  # regresses the relative path fails the home-existence check instead of
  # writing a literal '~' directory into a real home - so a regression
  # fails this spec without touching anything outside the temp dir.
  # create_home: false keeps ansible's missing-homedirs tail from building
  # that absent home before the key work starts.
  it "expands a ~/-prefixed ssh_key_file against $HOME like ansible's path-type args" do
    line = `getent passwd`.split("\n").find do |entry|
      home = entry.split(":")[5]?
      home && !home.empty? && !File.directory?(home)
    end
    skip "no account with a missing home directory on this host" unless line
    account_name = line.not_nil!.split(":")[0]

    dir = File.tempname("krikri-ssh-key")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")

    begin
      result = PluginSpecHelper.run("user", {
        "name"             => account_name,
        "createhome"       => "false",
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => "~/id_ed25519",
        "ssh_key_comment"  => "krikri-spec",
      }, env: {"HOME" => dir})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["ssh_key_file"].as_s.must_equal(key_path)
      File.exists?(key_path).must_equal(true)
      File.exists?(key_path + ".pub").must_equal(true)
      File.exists?(File.join(dir, "~")).must_equal(false)
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  it "populates ssh_key_file/public_key/fingerprint on existing-key skip (issue #848)" do
    dir = File.tempname("krikri-ssh-key-848")
    Dir.mkdir_p(dir)
    key_path = File.join(dir, "id_ed25519")

    begin
      PluginSpecHelper.run("user", {
        "name"             => TEST_USER,
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => key_path,
      })

      result = PluginSpecHelper.run("user", {
        "name"             => TEST_USER,
        "generate_ssh_key" => "true",
        "ssh_key_type"     => "ed25519",
        "ssh_key_file"     => key_path,
      })

      result["changed"].as_bool.must_equal(false)
      result["ssh_key_file"].as_s.must_equal(key_path)
      result["ssh_public_key"].as_s.must_include("ssh-ed25519")
      result["ssh_fingerprint"].as_s.must_include("SHA256:")
      result["warnings"].as_a.first.as_s.must_include("no force, so skipping")
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end
  end

  # A missing home directory is real user.py's ssh_key_gen failure, and
  # main() reports it the way it reports every other command failure:
  # fail_json(name=..., msg=..., rc=1). The account name and rc were
  # missing from this engine's result, so a `register:`d failure carried
  # a bare msg (found by the kpg30 sweep on `user: {name: ...,
  # create_home: false, generate_ssh_key: true}`, live-verified against
  # 2.19.11). Exercised through an account whose passwd home simply
  # does not exist (nobody, on Debian/Ubuntu), so no account is created,
  # modified or removed here. create_home: false is the case it was found
  # in, and what keeps ansible's missing-homedirs tail from building that
  # absent home before ssh_key_gen ever runs.
  it "fails with the account name and rc when the account's home directory does not exist" do
    line = `getent passwd`.split("\n").find do |entry|
      home = entry.split(":")[5]?
      home && !home.empty? && !File.directory?(home)
    end
    skip "no account with a missing home directory on this host" unless line
    account_name = line.not_nil!.split(":")[0]

    result = PluginSpecHelper.run("user", {
      "name"             => account_name,
      "createhome"       => "false",
      "generate_ssh_key" => "true",
      "ssh_key_type"     => "ed25519",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("User #{account_name} home directory does not exist")
    result["name"].as_s.must_equal(account_name)
    result["rc"].as_i.must_equal(1)
  end

  # Issue #2047 (kpg generator's `User #25.1`): real user.py's ssh_key_gen
  # wraps its os.mkdir in a try and answers `Failed to create <dir>: <str(e)>`,
  # so a key directory whose parent is a regular FILE fails with Python's own
  # `[Errno 20] Not a directory` text. krikri echoed mkdir(1)'s stderr instead,
  # which carries the same errno in different words. An absolute ssh_key_file
  # keeps the account's real home untouched and the mkdir fails before
  # anything is written.
  it "reports ansible's Failed to create text when the key directory cannot be made" do
    dir = PluginSpecHelper.tmp_path("user-ssh-key-not-a-dir")
    FileUtils.mkdir_p(dir)
    not_a_dir = File.join(dir, "home.txt")
    File.write(not_a_dir, "not a directory")
    key_dir = File.join(not_a_dir, ".ssh")

    result = PluginSpecHelper.run("user", {
      "name"             => TEST_USER,
      "generate_ssh_key" => "true",
      "ssh_key_type"     => "ed25519",
      "ssh_key_file"     => File.join(key_dir, "id_ed25519"),
    })

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to create #{key_dir}: [Errno 20] Not a directory: '#{key_dir}'")
    result["name"].as_s.must_equal(TEST_USER)
    result["rc"].as_i.must_equal(1)
    File.directory?(key_dir).must_equal(false)
  end
end
