require "../minitest_helper"
require "file_utils"
require "digest/sha1"
require "digest/md5"
require "system/user"

# fetch's 2.21.6 result and error shapes, one case per divergence confirmed
# against the real action plugin (see plugins/fetch.cr). The divergence
# corpus case `2583-fetch-result-and-error-shapes` pins the whole
# transcript; these specs pin what a corpus case cannot express (the tilde
# src expansion resolves to the login user's own home) and give each shape
# a narrow, fast assertion.
private FETCH_LOCAL_VARS = {"ansible_connection" => "local"}

private def with_fetch_dir(&)
  dir = File.tempname("fetch-shapes")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    File.chmod(File.join(dir, "locked"), 0o755) rescue nil
    FileUtils.rm_rf(dir)
  end
end

describe "fetch result shapes" do
  it "carries file on the changed result and reports the local digest as checksum" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "tree")

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest}, FETCH_LOCAL_VARS)

      result["changed"].as_bool.must_equal(true)
      # 2.21 added `file` to fetch.py's changed-result dict, after md5sum.
      result.as_h.keys.must_equal(%w[changed md5sum file dest remote_md5sum checksum remote_checksum])
      result["file"].as_s.must_equal(src)
      result["checksum"].as_s.must_equal(sha1_hex("hello\n"))
      result["remote_checksum"].as_s.must_equal(sha1_hex("hello\n"))
      result["md5sum"].as_s.must_equal(md5_hex("hello\n"))
      result["msg"]?.must_be_nil
    end
  end

  it "keeps the already-present result msg-free with file before dest" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "tree")
      PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest}, FETCH_LOCAL_VARS)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest}, FETCH_LOCAL_VARS)

      result["changed"].as_bool.must_equal(false)
      result.as_h.keys.must_equal(%w[changed md5sum file dest checksum])
      result["msg"]?.must_be_nil
    end
  end

  it "fails a directory src with fetch.py's own message and no file key" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src-dir")
      Dir.mkdir_p(src)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => File.join(dir, "tree")}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("remote file is a directory, fetch cannot work on directories")
      result["file"]?.must_be_nil
      # A RETURNED failed action result: real's block is
      # "Task failed: Action failed: <msg>".
      result["_ansible_action_failed_result"]?.try(&.as_bool?).must_equal(true)
    end
  end

  it "turns a directory src into an ok under fail_on_missing: false" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src-dir")
      Dir.mkdir_p(src)

      result = PluginSpecHelper.run("fetch",
        {"src" => src, "dest" => File.join(dir, "tree"), "fail_on_missing" => "false"}, FETCH_LOCAL_VARS)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("remote file is a directory, fetch cannot work on directories, not transferring, ignored")
      result["file"]?.must_be_nil
    end
  end

  it "refuses a flat dest that is an existing directory without a trailing slash" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "x")
      dest = File.join(dir, "outdir")
      Dir.mkdir_p(dest)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest, "flat" => "true"}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("dest is an existing directory, use a trailing slash if you want to fetch src into that directory")
      result["file"]?.must_be_nil
    end
  end

  it "refuses a flat calculated dest that is an existing directory" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src", "sub")
      Dir.mkdir_p(File.dirname(src))
      File.write(src, "x")
      Dir.mkdir_p(File.join(dir, "sub", "sub"))

      result = PluginSpecHelper.run("fetch",
        {"src" => src, "dest" => "#{File.join(dir, "sub")}/", "flat" => "true"}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "calculated dest '#{File.join(dir, "sub", "sub")}' is an existing directory, use another path that does not point to an existing directory")
    end
  end

  it "refuses list/dict src and dest as non-strings" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "x")

      result = PluginSpecHelper.run("fetch", {
        "src"  => Krikri::NON_STRING_PARAM_PREFIX + ["a", "b"].to_json,
        "dest" => File.join(dir, "tree"),
      }, FETCH_LOCAL_VARS)
      result["msg"].as_s.must_equal("Invalid type supplied for source option, it must be a string")

      result = PluginSpecHelper.run("fetch", {
        "src"  => src,
        "dest" => Krikri::NON_STRING_PARAM_PREFIX + {"a" => 1}.to_json,
      }, FETCH_LOCAL_VARS)
      result["msg"].as_s.must_equal("Invalid type supplied for dest option, it must be a string")
    end
  end

  it "reports an unreadable src with slurp's own message" do
    skip "root ignores the mode, so no EACCES exists to classify" if PluginSpecHelper.running_as_root?
    with_fetch_dir do |dir|
      src = File.join(dir, "unreadable.txt")
      File.write(src, "secret\n")
      File.chmod(src, 0o000)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => File.join(dir, "tree")}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("File is not readable: #{src}")
      result["_ansible_error_detail"].as_s.must_equal(
        "File is not readable: #{src}: [Errno 13] Permission denied: '#{src}'")
      result["file"]?.must_be_nil
    end
  end

  it "drops the msg entirely for an unreadable src under fail_on_missing: false" do
    skip "root ignores the mode, so no EACCES exists to classify" if PluginSpecHelper.running_as_root?
    with_fetch_dir do |dir|
      src = File.join(dir, "unreadable.txt")
      File.write(src, "secret\n")
      File.chmod(src, 0o000)

      result = PluginSpecHelper.run("fetch",
        {"src" => src, "dest" => File.join(dir, "tree"), "fail_on_missing" => "false"}, FETCH_LOCAL_VARS)

      result.as_h.keys.must_equal(%w[changed file])
      result["file"].as_s.must_equal(src)
    end
  end

  it "reports an unsearchable src parent as stat's failure, not a missing file" do
    skip "root ignores the mode, so no EACCES exists to classify" if PluginSpecHelper.running_as_root?
    with_fetch_dir do |dir|
      locked = File.join(dir, "locked")
      Dir.mkdir_p(locked)
      src = File.join(locked, "f.txt")
      File.write(src, "hidden\n")
      File.chmod(locked, 0o000)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => File.join(dir, "tree")}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to get information on remote file (#{src}): Permission denied")
      result["file"].as_s.must_equal(src)
      result["_ansible_action_failed_result"]?.try(&.as_bool?).must_equal(true)
    end
  end

  it "fails a dest the transfer cannot reproduce with checksum mismatch" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "devnull")
      File.symlink("/dev/null", dest)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest, "flat" => "true"}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("checksum mismatch")
      # Real's registered order is changed/failed/exception/msg first; the
      # plugin wire puts `exception` in its default tail slot and the
      # controller's ResultShape moves it ahead at register: time.
      result.as_h.keys.must_equal(
        %w[changed failed msg md5sum file dest remote_md5sum checksum remote_checksum exception _ansible_action_failed_result])
      result["checksum"].as_s.must_equal(sha1_hex(""))
      result["remote_checksum"].as_s.must_equal(sha1_hex("hello\n"))
      result["_ansible_action_failed_result"]?.try(&.as_bool?).must_equal(true)
    end
  end

  it "reports the local digest and succeeds under validate_checksum: false" do
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "devnull")
      File.symlink("/dev/null", dest)

      result = PluginSpecHelper.run("fetch",
        {"src" => src, "dest" => dest, "flat" => "true", "validate_checksum" => "false"}, FETCH_LOCAL_VARS)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["checksum"].as_s.must_equal(sha1_hex(""))
      result["remote_checksum"].as_s.must_equal(sha1_hex("hello\n"))
    end
  end

  it "fails an existing unreadable dest with secure_hash's AnsibleError" do
    skip "root ignores the mode, so no EACCES exists to classify" if PluginSpecHelper.running_as_root?
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "dest.txt")
      File.write(dest, "old\n")
      File.chmod(dest, 0o000)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest, "flat" => "true"}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Task failed: Error while accessing the file '#{dest}': [Errno 13] Permission denied: '#{dest}'")
      result["file"]?.must_be_nil
    end
  end

  it "fails an unwritable dest with local.py's transfer AnsibleError" do
    skip "root ignores the mode, so no EACCES exists to classify" if PluginSpecHelper.running_as_root?
    with_fetch_dir do |dir|
      src = File.join(dir, "src.txt")
      File.write(src, "hello\n")
      dest = File.join(dir, "dest.txt")
      File.write(dest, "old\n")
      File.chmod(dest, 0o444)

      result = PluginSpecHelper.run("fetch", {"src" => src, "dest" => dest, "flat" => "true"}, FETCH_LOCAL_VARS)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Task failed: Failed to transfer file to '#{dest}': [Errno 13] Permission denied: b'#{dest}'")
      result["file"]?.must_be_nil
    end
  end

  it "expands a leading ~ through the shell to the login user's home, not $HOME" do
    home = System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
    if home.nil?
      skip "no passwd entry for the current uid"
    else
      with_fetch_dir do |dir|
        # HOME points at an unrelated directory: real fetch expands a bare
        # `~` as `echo ~<remote_user>`, which the shell resolves through
        # passwd rather than $HOME.
        result = PluginSpecHelper.run("fetch",
          {"src" => "~/fetch-shapes-nope", "dest" => File.join(dir, "tree")}, FETCH_LOCAL_VARS,
          env: {"HOME" => dir})

        result["msg"].as_s.must_equal("the remote file does not exist, not transferring, ignored")
        result["_ansible_error_detail"].as_s.must_equal(
          "File not found: #{home}/fetch-shapes-nope: [Errno 2] No such file or directory: '#{home}/fetch-shapes-nope'")
      end
    end
  end
end

private def sha1_hex(text : String) : String
  Digest::SHA1.hexdigest(text)
end

private def md5_hex(text : String) : String
  Digest::MD5.hexdigest(text)
end
