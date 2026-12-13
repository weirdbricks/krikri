require "../minitest_helper"
require "base64"
require "openssl/hmac"

private KEY1 = "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKeyDataHereXXXXXXXXXXXXXXXX"
private KEY2 = "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDifferentKeyDataYYYYYYYYYYYYYYYYYY"

describe "known_hosts plugin" do
  it "adds a new entry and reports changed" do
    path = PluginSpecHelper.tmp_path("known_hosts_add")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["msg"]?.must_be_nil("real known_hosts returns no msg on success")
    File.read(path).must_include("example.com")
  end

  it "is idempotent when the same key is already present" do
    path = PluginSpecHelper.tmp_path("known_hosts_idempotent")
    File.delete(path) if File.exists?(path)
    PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"]?.must_be_nil("real known_hosts returns no msg on success")
  end

  it "replaces a differing key for the same host" do
    path = PluginSpecHelper.tmp_path("known_hosts_replace")
    File.delete(path) if File.exists?(path)
    PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY2, "path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["msg"]?.must_be_nil("real known_hosts returns no msg on success")
    content = File.read(path)
    content.must_include("DifferentKeyData")
    content.wont_include("ExampleKeyData")
  end

  it "removes an entry when state: absent" do
    path = PluginSpecHelper.tmp_path("known_hosts_remove")
    File.delete(path) if File.exists?(path)
    PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "state" => "absent", "path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["msg"]?.must_be_nil("real known_hosts returns no msg on success")
    File.read(path).wont_include("example.com")
  end

  it "is a no-op removing an entry that isn't present" do
    path = PluginSpecHelper.tmp_path("known_hosts_remove_absent")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "state" => "absent", "path" => path})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"]?.must_be_nil("real known_hosts returns no msg on success")
  end

  it "fails when state: present is given without a key" do
    path = PluginSpecHelper.tmp_path("known_hosts_missing_key")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "path" => path})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("No key specified when adding a host")
  end

  it "fails when the parent directory of path does not exist" do
    path = File.join(PluginSpecHelper.tmp_path("no-such-dir"), "known_hosts_parent_missing")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    File.exists?(File.dirname(path)).must_equal(false)
  end

  it "crashes like real atomic_move on a new bare relative path" do
    dir = PluginSpecHelper.tmp_path("known_hosts_bare_relative")
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "37")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => "37"}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 2] No such file or directory: b''")
    result["exception"].as_s.must_equal("(traceback unavailable)")
    # real's rename happens before the stat that raises, so the new file stays
    File.read(path).must_include("example.com")
  end

  # Real's params echo is AnsibleModule's own dict order: supply-sorted,
  # then the defaulted options in spec order (path, hash_host, STATE) and
  # key=None last. A state: the task omitted therefore sits between
  # hash_host and changed - not at the tail behind the stat block.
  it "keeps the defaulted state in its AnsibleModule slot in the params echo" do
    path = PluginSpecHelper.tmp_path("known_hosts_default_state_order")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result.as_h.keys.first(8).must_equal(
      ["key", "name", "path", "hash_host", "state", "changed", "diff", "uid"])
    result["state"].as_s.must_equal("file")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # _handle_aliases leaves the alias spelling in params and adds the
  # canonical name right after the supplied args, so real echoes BOTH.
  it "echoes the host alias next to the canonical name it resolves to" do
    path = PluginSpecHelper.tmp_path("known_hosts_alias_echo")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"host" => "example.com", "key" => KEY1, "path" => path})

    result.as_h.keys.first(7).must_equal(["host", "key", "path", "name", "hash_host", "state", "changed"])
    result["host"].as_s.must_equal("example.com")
    result["name"].as_s.must_equal("example.com")
    result["warnings"]?.must_be_nil
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # Both spellings: real warns and the ALIAS value overwrites the
  # canonical one (module_utils _handle_aliases).
  it "warns and lets host win when both host and name are set" do
    path = PluginSpecHelper.tmp_path("known_hosts_alias_both")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {
      "host" => "other.example",
      "name" => "example.com",
      "key"  => "other.example ssh-ed25519 AAAA",
      "path" => path,
    })

    result["warnings"].as_a.map(&.as_s).must_equal(["Both option name and its alias host are set."])
    result["name"].as_s.must_equal("other.example")
    File.read(path).must_include("other.example")
    File.read(path).wont_include("example.com")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # ssh-keygen -F prints nothing for a host that isn't in the file: real
  # returns found=False BEFORE its no-key shortcut, so an absent-without-key
  # task is a no-op instead of a whole-host -R/rewrite that reports changed.
  it "is a no-op when an absent host is missing from an existing file" do
    path = PluginSpecHelper.tmp_path("known_hosts_absent_missing_host")
    File.write(path, "other.com ssh-rsa AAAA\n")

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "state" => "absent", "path" => path})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("other.com ssh-rsa AAAA\n")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # type: path is expanduser(expandvars(value)); an env-var path is never
  # the literal "$HOME/kh".
  it "expands environment variables in path" do
    home = PluginSpecHelper.tmp_path("known_hosts_env_home")
    FileUtils.mkdir_p(home)

    result = PluginSpecHelper.run("known_hosts", {
      "name" => "example.com", "key" => KEY1, "path" => "$HOME/kh",
    }, env: {"HOME" => home})

    file = File.join(home, "kh")
    File.exists?(file).must_equal(true)
    result["path"].as_s.must_equal(file)
  ensure
    FileUtils.rm_rf(home) if home
  end

  # The params echo keeps an explicit null key as JSON null (only a key
  # the task never spelled is absent from the module's params).
  it "echoes an explicit null key as null" do
    path = PluginSpecHelper.tmp_path("known_hosts_null_key")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run_raw("known_hosts", {
      "name"  => JSON::Any.new("example.com"),
      "state" => JSON::Any.new("absent"),
      "key"   => JSON::Any.new(nil),
      "path"  => JSON::Any.new(path),
    })

    result["key"].raw.must_be_nil
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # Python opens the file in text mode: CRLF becomes LF in the diff and in
  # the rewritten file.
  it "normalizes CRLF before diffing and rewriting" do
    path = PluginSpecHelper.tmp_path("known_hosts_crlf")
    File.open(path, "wb") { |file| file.print("other.com ssh-rsa AAAA\r\n") }

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result["diff"]["before"].as_s.must_equal("other.com ssh-rsa AAAA\n")
    File.read(path).includes?('\r').must_equal(false)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # Python truthiness: " " is a key (sanity_check then fails), and with
  # hash_host real's hash_host_key indexes an empty split and crashes.
  it "treats a whitespace-only key as a key and fails sanity_check" do
    path = PluginSpecHelper.tmp_path("known_hosts_blank_key")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => " ", "path" => path})

    result["msg"].as_s.must_equal("Host parameter does not match hashed host field in supplied key")
    result["rc"].as_i.must_equal(1)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "crashes like real when hash_host splits a whitespace-only key" do
    path = PluginSpecHelper.tmp_path("known_hosts_blank_key_hash")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts", {
      "name" => "example.com", "key" => " ", "hash_host" => "true", "path" => path,
    })

    result["msg"].as_s.must_equal("Task failed: Module failed: list index out of range")
    File.exists?(path).must_equal(false)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # enforce_state's get_bin_path(required=True) runs before its own
  # "No key specified" check: even a state=absent no-op needs ssh-keygen.
  it "fails every task when ssh-keygen is not on PATH" do
    path = PluginSpecHelper.tmp_path("known_hosts_no_binary")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("known_hosts",
      {"name" => "example.com", "state" => "absent", "path" => path},
      env: {"PATH" => "/nonexistent-only"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "ssh-keygen" in paths: /nonexistent-only)).must_equal(true)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # A directory path gets past ssh-keygen -F (nothing found) and then
  # real's text-mode open raises, chained under "Failed to read".
  it "crashes with real's read-error chain when path is a directory" do
    path = PluginSpecHelper.tmp_path("known_hosts_path_dir")
    Dir.mkdir_p(path)

    result = PluginSpecHelper.run("known_hosts", {"name" => "example.com", "key" => KEY1, "path" => path})

    result["msg"].as_s.must_equal(
      "Task failed: Module failed: Failed to read '#{path}': [Errno 21] Is a directory: '#{path}'")
  ensure
    Dir.delete(path) if path && Dir.exists?(path)
  end

  # An explicit empty path is NOT the option default: real tries to rename
  # the temp file over the empty filename and atomic_move crashes.
  it "crashes like real when path is explicitly empty" do
    dir = PluginSpecHelper.tmp_path("known_hosts_empty_path")
    FileUtils.mkdir_p(dir)

    result = PluginSpecHelper.run("known_hosts",
      {"name" => "example.com", "key" => KEY1, "path" => ""}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Task failed: Module failed: Could not replace '' with '#{dir}/tmp").must_equal(true)
    result["msg"].as_s.includes?("No such file or directory: b'").must_equal(true)
    result["msg"].as_s.ends_with?("' -> b''").must_equal(true)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # params["name"].lower(): the hash_host digest is HMAC(salt, lowercase
  # host), not HMAC(salt, the spelling the task used).
  it "hashes the lowercased host for hash_host" do
    path = PluginSpecHelper.tmp_path("known_hosts_hash_lower")
    File.delete(path) if File.exists?(path)

    PluginSpecHelper.run("known_hosts", {
      "name" => "Example.COM", "key" => KEY1, "hash_host" => "true", "path" => path,
    })

    host_field = File.read(path).split(' ').first.not_nil!
    parts = host_field.split('|')
    salt = Base64.decode(parts[2])
    digest = Base64.decode(parts[3])
    OpenSSL::HMAC.digest(OpenSSL::Algorithm::SHA1, salt, "example.com").must_equal(digest)
    OpenSSL::HMAC.digest(OpenSSL::Algorithm::SHA1, salt, "Example.COM").wont_equal(digest)
  ensure
    File.delete(path) if path && File.exists?(path)
  end
end
