require "../minitest_helper"
require "../support/zip_fixtures"
require "../../src/krikri/task_executor"
require "../../src/krikri/vault"
require "file_utils"
require "system/user"
require "socket"
require "http/server"
require "openssl"

private FB_TMP = File.join(Dir.tempdir, "unarchive-fb3205-#{Random::Secure.hex(4)}")

private def fb_cmd(args : Array(String), chdir : String? = nil)
  result = Process.run(args[0], args[1..], chdir: chdir, output: Process::Redirect::Close, error: Process::Redirect::Close)
  raise "command failed: #{args.join(" ")}" unless result.success?
end

private def fb_touch(path : String, epoch : Int64 = 1704164645_i64)
  time = Time.unix(epoch)
  File.utime(time, time, path)
end

private def fb_make_zip(dir_name : String, archive : String, paths : Array(String), recursive : Bool = false)
  dir = File.join(FB_TMP, dir_name)
  FileUtils.rm_rf(dir)
  Dir.mkdir_p(dir)
  paths.each do |path|
    full = File.join(dir, path)
    if path.ends_with?("/")
      FileUtils.mkdir_p(full)
      fb_touch(full, Time.utc(2024, 1, 2, 3, 4, 6).to_unix)
    else
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, "data\n")
      fb_touch(full, Time.utc(2024, 1, 2, 3, 4, 6).to_unix)
    end
  end
  zip_time = Time.utc(2024, 1, 2, 3, 4, 6)
  members = [] of ZipFixtures::Member
  if recursive
    names = paths.map { |path| path.chomp("/").split("/").first }
    names.uniq!
    names.each { |name| fb_zip_tree(dir, name, zip_time, members) }
  else
    paths.each do |path|
      members << if path.ends_with?("/")
        ZipFixtures.dir(path, zip_time)
      else
        ZipFixtures.file(path, "data\n", zip_time)
      end
    end
  end
  ZipFixtures.build(File.join(FB_TMP, archive), members)
end

# Members of a `zip -r`-shaped archive: the directory entry first, then
# its children (sorted, so the fixture is deterministic) recursively.
private def fb_zip_tree(root : String, relative : String, time : Time, members : Array(ZipFixtures::Member)) : Nil
  full = File.join(root, relative)
  if Dir.exists?(full)
    members << ZipFixtures.dir(relative, time)
    Dir.children(full).sort.each do |entry|
      child = relative.ends_with?('/') ? relative + entry : "#{relative}/#{entry}"
      fb_zip_tree(root, child, time, members)
    end
  else
    members << ZipFixtures.file(relative, File.read(full), time)
  end
end

private def fb_build_fixtures(root : String)
  FileUtils.rm_rf(root)
  Dir.mkdir_p(root)

  basic_src = File.join(root, "basic_src")
  Dir.mkdir_p(File.join(basic_src, "sub"))
  File.write(File.join(basic_src, "a.txt"), "hello\n")
  File.write(File.join(basic_src, "sub", "b.txt"), "nested\n")
  fb_touch(File.join(basic_src, "a.txt"))
  fb_touch(File.join(basic_src, "sub", "b.txt"))
  fb_touch(File.join(basic_src, "sub"))
  fb_touch(basic_src)
  fb_cmd(["tar", "czf", File.join(root, "basic.tar.gz"), "-C", basic_src, "a.txt", "sub/b.txt"])

  wrap_src = File.join(root, "wrap_src")
  Dir.mkdir_p(File.join(wrap_src, "wrap"))
  File.write(File.join(wrap_src, "wrap", "a.txt"), "wrapped\n")
  fb_touch(File.join(wrap_src, "wrap", "a.txt"))
  fb_cmd(["tar", "czf", File.join(root, "wrapped.tar.gz"), "-C", wrap_src, "wrap"])

  multi_src = File.join(root, "multi_src")
  Dir.mkdir_p(File.join(multi_src, "top", "sub"))
  File.write(File.join(multi_src, "top", "a.txt"), "aaa")
  File.write(File.join(multi_src, "top", "b.log"), "bbb")
  File.write(File.join(multi_src, "top", "sub", "c.txt"), "ccc")
  fb_cmd(["tar", "czf", File.join(root, "multi.tar.gz"), "-C", multi_src, "top/a.txt", "top/b.log", "top/sub/c.txt"])

  abs_src = File.join(root, "abs_src")
  Dir.mkdir_p(abs_src)
  File.write(File.join(abs_src, "f.txt"), "absolute\n")
  fb_cmd(["tar", "czf", File.join(root, "abs.tar.gz"), "-C", abs_src, "--transform", "s|^|/|", "f.txt"])

  fb_cmd(["tar", "czf", File.join(root, "empty.tar.gz"), "-T", "/dev/null"])

  fb_make_zip("z_one", "one.zip", ["top.txt"])
  fb_make_zip("z_dir", "dir.zip", ["emptydir/"], recursive: true)
  fb_make_zip("z_logs", "logs.zip", ["a.log", "b.txt"])
  fb_make_zip("z_newer", "newer.zip", ["old.txt", "new.txt"])
  fb_make_zip("z_include", "include.zip", ["a.txt", "b.log"])
end

fb_build_fixtures(FB_TMP)

private def fb_dest(name : String) : String
  path = PluginSpecHelper.tmp_path(name)
  FileUtils.rm_rf(path)
  Dir.mkdir_p(path)
  path
end

private def fb_fakebin(dir : String, names : Array(String)) : String
  FileUtils.rm_rf(dir)
  Dir.mkdir_p(dir)
  names.each do |name|
    source = ["/usr/bin/#{name}", "/bin/#{name}"].find { |candidate| File.exists?(candidate) }
    next unless source
    File.symlink(source, File.join(dir, name))
  end
  dir
end

private class FrbUnarchiveStageProbe < Krikri::TaskExecutor
  def probe(task, params, host, vars_context)
    stage_unarchive_controller_src(task, params, host, vars_context)
  end
end

private def fb_tls_server(body : Bytes) : Int32
  context = OpenSSL::SSL::Context::Server.new
  context.certificate_chain = File.expand_path("../fixtures/get_url_spec_self_signed.crt", __DIR__)
  context.private_key = File.expand_path("../fixtures/get_url_spec_self_signed.key", __DIR__)
  server = HTTP::Server.new do |http|
    http.response.status_code = 200
    http.response.content_type = "application/gzip"
    http.response.write(body)
  end
  address = server.bind_tls("127.0.0.1", 0, context)
  spawn { server.listen }
  Fiber.yield
  address.port
end

describe "unarchive byte-for-byte parity audit" do
  it "reports src as its abspath for a relative src and derives the command from it" do
    work = PluginSpecHelper.tmp_path("fb-relative-src")
    FileUtils.rm_rf(work)
    Dir.mkdir_p(File.join(work, "dest"))
    FileUtils.cp(File.join(FB_TMP, "basic.tar.gz"), File.join(work, "basic.tar.gz"))

    result = PluginSpecHelper.run("unarchive", {
      "src"        => "basic.tar.gz",
      "dest"       => "dest",
      "remote_src" => "true",
      "list_files" => "true",
    }, chdir: work)

    src = result["src"].as_s
    src.must_equal(File.join(work, "basic.tar.gz"))
    result["handler"].as_s.must_equal("TgzArchive")
    cmd = result["extract_results"]["cmd"].as_a.map(&.as_s)
    cmd.must_include(src)
    result["files"].as_a.map(&.as_s).must_equal(["a.txt", "sub/b.txt"])
  end

  it "fails an unreadable src and a zero-byte src with unarchive.py's own messages" do
    dest = fb_dest("fb-unreadable-dest")
    unreadable = File.join(FB_TMP, "unreadable.tar.gz")
    FileUtils.cp(File.join(FB_TMP, "basic.tar.gz"), unreadable)
    File.chmod(unreadable, 0o000)
    begin
      result = PluginSpecHelper.run("unarchive", {"src" => unreadable, "dest" => dest, "remote_src" => "true"})
      unless PluginSpecHelper.running_as_root?
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Source '#{unreadable}' not readable")
      end
    ensure
      File.chmod(unreadable, 0o644) if File.exists?(unreadable)
    end

    empty = File.join(FB_TMP, "zero.tar.gz")
    File.write(empty, "")
    result = PluginSpecHelper.run("unarchive", {"src" => empty, "dest" => dest, "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid archive '#{empty}', the file is 0 bytes")
  end

  it "words the creates: skip as ansible's action plugin does" do
    dest = fb_dest("fb-creates-message")
    marker = File.join(dest, "present")
    File.write(marker, "x")
    result = PluginSpecHelper.run("unarchive", {
      "src"     => File.join(FB_TMP, "basic.tar.gz"),
      "dest"    => dest,
      "creates" => marker,
    })
    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("skipped, since #{marker} exists")
  end

  it "defers module argspec validation when creates: already exists" do
    marker = PluginSpecHelper.tmp_path("fb-creates-defer-marker")
    File.write(marker, "x")
    vars = Hash(String, JSON::Any).new
    failure = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => "a.tar", "dest" => "/tmp", "remote_src" => "maybe", "creates" => marker}, vars)
    failure.must_be_nil
    failure = Krikri::ArgspecValidator.validate("unarchive", "ansible.builtin.unarchive",
      {"src" => "https://example/a.tar", "dest" => "/tmp", "include" => "a", "exclude" => "b"}, vars)
    failure.must_be_nil
  end

  it "skips creates: before looking up a missing controller src on a local connection" do
    marker = PluginSpecHelper.tmp_path("fb-creates-stage-marker")
    File.write(marker, "x")
    host = Krikri::Host.new("localhost", "root", 22)
    host.vars["ansible_connection"] = JSON::Any.new("local")
    task = Krikri::Task.new("Unarchive skip spec", "ansible.builtin.unarchive")
    params = {"src" => "/nonexistent/fb3205-missing.tar.gz", "dest" => "/tmp", "creates" => marker}
    staged = FrbUnarchiveStageProbe.new([host] of Krikri::Host, [task] of Krikri::Task)
      .probe(task, params, host, {} of String => JSON::Any)
    staged.must_be_instance_of(Hash(String, String))
    staged.as(Hash(String, String))["src"].must_equal(params["src"])
  end

  it "re-extracts when tar --compare reports Contents differ or Size differs" do
    contents_dest = fb_dest("fb-contents-differ")
    src = File.join(FB_TMP, "basic.tar.gz")
    PluginSpecHelper.run("unarchive", {"src" => src, "dest" => contents_dest, "remote_src" => "true"})
    a = File.join(contents_dest, "a.txt")
    info = File.info(a)
    File.write(a, "HELLO\n")
    File.utime(info.modification_time, info.modification_time, a)
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => contents_dest, "remote_src" => "true"})
    result["changed"].as_bool.must_equal(true)
    File.read(a).must_equal("hello\n")

    size_dest = fb_dest("fb-size-differ")
    PluginSpecHelper.run("unarchive", {"src" => src, "dest" => size_dest, "remote_src" => "true"})
    a2 = File.join(size_dest, "a.txt")
    info2 = File.info(a2)
    File.write(a2, "more bytes here\n")
    File.utime(info2.modification_time, info2.modification_time, a2)
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => size_dest, "remote_src" => "true"})
    result["changed"].as_bool.must_equal(true)
    File.read(a2).must_equal("hello\n")
  end

  it "strips a trailing slash from tar exclude patterns and lists absolute members without the leading slash" do
    dest = fb_dest("fb-tar-exclude")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "multi.tar.gz"),
      "dest"       => dest,
      "remote_src" => "true",
      "exclude"    => "top/sub/",
      "list_files" => "true",
    })
    cmd = result["extract_results"]["cmd"].as_a.map(&.as_s)
    cmd.must_include("--exclude=top/sub")
    cmd.wont_include("--exclude=top/sub/")
    File.exists?(File.join(dest, "top", "sub", "c.txt")).must_equal(false)

    abs_dest = fb_dest("fb-tar-abs")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "abs.tar.gz"),
      "dest"       => abs_dest,
      "remote_src" => "true",
      "list_files" => "true",
    })
    result["files"].as_a.map(&.as_s).must_equal(["f.txt"])
    File.exists?(File.join(abs_dest, "f.txt")).must_equal(true)
  end

  it "fails handler lookup when include: filters every tar member and for an empty tar archive" do
    dest = fb_dest("fb-include-nomatch")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "basic.tar.gz"),
      "dest"       => dest,
      "remote_src" => "true",
      "include"    => "nomatch",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Failed to find handler for ").must_equal(true)
    result["msg"].as_s.must_include("nomatch: Not found in archive")

    empty_dest = fb_dest("fb-empty-tar")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "empty.tar.gz"),
      "dest"       => empty_dest,
      "remote_src" => "true",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("found no files in archive. Empty archive files are not supported.")
  end

  it "selects gtar when it is on PATH, including in the reported handler and command" do
    bin = fb_fakebin(PluginSpecHelper.tmp_path("fb-gtar-bin"), ["gtar"])
    File.delete(File.join(bin, "gtar")) rescue nil
    tar_source = ["/usr/bin/tar", "/bin/tar"].find! { |candidate| File.exists?(candidate) }
    File.symlink(tar_source, File.join(bin, "gtar"))
    dest = fb_dest("fb-gtar-dest")
    env_path = "#{bin}:#{ENV["PATH"]?}"
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "basic.tar.gz"),
      "dest"       => dest,
      "remote_src" => "true",
    }, env: {"PATH" => env_path})
    result["changed"].as_bool.must_equal(true)
    result["handler"].as_s.must_equal("TgzArchive")
    result["extract_results"]["cmd"].as_a.first.as_s.must_equal(File.join(bin, "gtar"))
  end

  it "reports ZipZArchive and compares through unzip -Zl when zipinfo is absent from PATH" do
    names = %w[bash sh unzip id stat readlink cat test getent find chmod]
    bin = fb_fakebin(PluginSpecHelper.tmp_path("fb-nozipinfo-bin"), names)
    dest = fb_dest("fb-nozipinfo-dest")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "one.zip"),
      "dest"       => dest,
      "remote_src" => "true",
      "list_files" => "true",
    }, env: {"PATH" => bin})
    result["changed"].as_bool.must_equal(true)
    result["handler"].as_s.must_equal("ZipZArchive")
    result["files"].as_a.map(&.as_s).must_equal(["top.txt"])
    result["diff"]["prepared"].as_s.must_equal(">f++++++.?? top.txt\n")
  end

  it "carries zip's prepared diff exactly for missing and changed members" do
    dest = fb_dest("fb-zip-diff")
    src = File.join(FB_TMP, "one.zip")
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"})
    result["diff"]["prepared"].as_s.must_equal(">f++++++.?? top.txt\n")

    top = File.join(dest, "top.txt")
    info = File.info(top)
    File.write(top, "DATA\n")
    File.utime(info.modification_time, info.modification_time, top)
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"})
    result["diff"]["prepared"].as_s.must_equal(".fc......?? top.txt\n")

    info = File.info(top)
    File.chmod(top, 0o600)
    File.utime(info.modification_time, info.modification_time, top)
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"})
    result["diff"]["prepared"].as_s.must_equal(".f...p...?? top.txt\n")
  end

  it "keeps zip keep_newer newer files excluded through unzip -o -x and the files list" do
    dest = fb_dest("fb-zip-keep-newer")
    File.write(File.join(dest, "new.txt"), "existing\n")
    newer = Time.utc(2030, 1, 1)
    File.utime(newer, newer, File.join(dest, "new.txt"))
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "newer.zip"),
      "dest"       => dest,
      "remote_src" => "true",
      "keep_newer" => "true",
      "list_files" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["files"].as_a.map(&.as_s).must_equal(["old.txt"])
    cmd = result["extract_results"]["cmd"].as_a.map(&.as_s)
    cmd[1].must_equal("-o")
    cmd.must_include("-x")
    cmd.must_include("new.txt")
    File.read(File.join(dest, "new.txt")).must_equal("existing\n")
    File.exists?(File.join(dest, "old.txt")).must_equal(true)
  end

  it "extracts a directory-only zip and filters excludes/includes with real's semantics" do
    dest = fb_dest("fb-zip-dir-only")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "dir.zip"),
      "dest"       => dest,
      "remote_src" => "true",
      "list_files" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["diff"]["prepared"].as_s.must_equal(">d++++++.?? emptydir/\n")
    File.directory?(File.join(dest, "emptydir")).must_equal(true)

    logs_dest = fb_dest("fb-zip-exclude-glob")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "logs.zip"),
      "dest"       => logs_dest,
      "remote_src" => "true",
      "exclude"    => "*.log",
      "list_files" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["files"].as_a.map(&.as_s).must_equal(["b.txt"])
    result["diff"]["prepared"].as_s.must_equal(">f++++++.?? b.txt\n")
    File.exists?(File.join(logs_dest, "a.log")).must_equal(false)
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "logs.zip"),
      "dest"       => logs_dest,
      "remote_src" => "true",
      "exclude"    => "*.log",
      "list_files" => "true",
    })
    result["changed"].as_bool.must_equal(false)

    inc_dest = fb_dest("fb-zip-include")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "include.zip"),
      "dest"       => inc_dest,
      "remote_src" => "true",
      "include"    => "*.txt",
      "list_files" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["files"].as_a.map(&.as_s).must_equal(["a.txt"])
    result["extract_results"]["cmd"].as_a.map(&.as_s).must_include("*.txt")
    File.exists?(File.join(inc_dest, "b.log")).must_equal(false)
  end

  it "matches basic.py's chown/chgrp/mode failures and zip's non-root ownership crash" do
    skip("needs an unprivileged run") if PluginSpecHelper.running_as_root?
    tar_src = File.join(FB_TMP, "basic.tar.gz")
    dest = fb_dest("fb-owner-fail")
    result = PluginSpecHelper.run("unarchive", {"src" => tar_src, "dest" => dest, "remote_src" => "true", "owner" => "root"})
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    result["path"].as_s.must_equal(File.join(dest, "a.txt"))
    result["exception"].as_s.starts_with?("[Errno 1] ").must_equal(true)
    result["state"].as_s.must_equal("file")
    result.as_h.keys.must_equal(%w[changed failed exception msg path uid gid owner group mode state size])

    dest2 = fb_dest("fb-group-fail")
    result = PluginSpecHelper.run("unarchive", {"src" => tar_src, "dest" => dest2, "remote_src" => "true", "group" => "root"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed")
    result["path"].as_s.must_equal(File.join(dest2, "a.txt"))
    result["exception"].as_s.must_equal("(traceback unavailable)")

    dest3 = fb_dest("fb-mode-fail")
    result = PluginSpecHelper.run("unarchive", {"src" => tar_src, "dest" => dest3, "remote_src" => "true", "mode" => "not-a-mode"})
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: not-a-mode")
    result["path"].as_s.must_equal(File.join(dest3, "a.txt"))

    zip_dest = fb_dest("fb-zip-owner-crash")
    zip_src = File.join(FB_TMP, "one.zip")
    PluginSpecHelper.run("unarchive", {"src" => zip_src, "dest" => zip_dest, "remote_src" => "true", "owner" => "root"})
    result = PluginSpecHelper.run("unarchive", {"src" => zip_src, "dest" => zip_dest, "remote_src" => "true", "owner" => "root"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: Cannot change ownership of top.txt to root, as user #{(System::User.find_by?(id: LibC.getuid.to_s).try(&.username) || LibC.getuid.to_s)}")
    result.as_h.has_key?("warnings").must_equal(false)

    zip_mode_dest = fb_dest("fb-zip-mode-bad")
    PluginSpecHelper.run("unarchive", {"src" => zip_src, "dest" => zip_mode_dest, "remote_src" => "true", "mode" => "not-a-mode"})
    result = PluginSpecHelper.run("unarchive", {"src" => zip_src, "dest" => zip_mode_dest, "remote_src" => "true", "mode" => "not-a-mode"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("bad symbolic permission for mode: not-a-mode")
    result["path"].as_s.must_equal("top.txt")
  end

  it "decrypts a vault-armored controller src and honors decrypt: false" do
    with_vault do
      plaintext = "vaulted archive bytes\n"
      vault_src = PluginSpecHelper.tmp_path("fb-vault-src.tar.gz")
      File.write(vault_src, Krikri::Vault.encrypt(plaintext, "spec-vault-pass"))
      host = Krikri::Host.new("localhost", "root", 22)
      host.vars["ansible_connection"] = JSON::Any.new("local")
      task = Krikri::Task.new("Unarchive vault spec", "ansible.builtin.unarchive")
      params = {"src" => vault_src, "dest" => "/tmp"}

      Krikri::Vault.password = "spec-vault-pass"
      resolved = FrbUnarchiveStageProbe.new([host] of Krikri::Host, [task] of Krikri::Task)
        .probe(task, params, host, {} of String => JSON::Any)
      staged = resolved.as(Hash(String, String))["src"]
      staged.wont_equal(vault_src)
      File.read(staged).must_equal(plaintext)
      resolved.as(Hash(String, String))["__cleanup_after_unarchive"].must_equal("true")
      File.delete(staged) if File.exists?(staged)

      resolved = FrbUnarchiveStageProbe.new([host] of Krikri::Host, [task] of Krikri::Task)
        .probe(task, params.merge({"decrypt" => "false"}), host, {} of String => JSON::Any)
      resolved.as(Hash(String, String))["src"].must_equal(vault_src)
    end
  end

  it "honors validate_certs: false against a self-signed https src while still rejecting by default" do
    body = File.read(File.join(FB_TMP, "basic.tar.gz")).to_slice
    port = fb_tls_server(body)
    url = "https://127.0.0.1:#{port}/archive.tar.gz"
    dest = fb_dest("fb-https-insecure")
    result = PluginSpecHelper.run("unarchive", {
      "src"            => url,
      "dest"           => dest,
      "remote_src"     => "true",
      "validate_certs" => "false",
    })
    result["changed"].as_bool.must_equal(true, result.to_json)
    result["handler"].as_s.must_equal("TgzArchive")
    File.read(File.join(dest, "a.txt")).must_equal("hello\n")

    dest2 = fb_dest("fb-https-verify")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => url,
      "dest"       => dest2,
      "remote_src" => "true",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Failure downloading #{url}, Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED]").must_equal(true)
  end

  it "uses CPython's fixed PYTHONHASHSEED=0 ordering for booleans and handler failure reasons" do
    dest = fb_dest("fb-seed0-bool")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(FB_TMP, "basic.tar.gz"),
      "dest"       => dest,
      "remote_src" => "maybe",
    }, env: {"PYTHONHASHSEED" => "0"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.ends_with?("Valid booleans include: 0, 'y', 'true', 1, 'f', 'n', 'off', 't', '0', 'no', 'false', '1', 'on', 'yes'").must_equal(true)

    garbage = File.join(FB_TMP, "garbage.bin")
    File.write(garbage, "not an archive\n")
    dest2 = fb_dest("fb-seed0-reasons")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => garbage,
      "dest"       => dest2,
      "remote_src" => "true",
    }, env: {"PYTHONHASHSEED" => "0"})
    result["failed"].as_bool.must_equal(true)
    msg = result["msg"].as_s
    msg.must_include("bzip2: (stdin) is not a bzip2 file.")
    msg.must_include("gzip: stdin: not in gzip format")
    msg.must_include("zstd: /*stdin*\\: unsupported format")
    msg.must_include("unzip:  cannot find zipfile directory")
    msg.must_include("This does not look like a tar archive")
    msg.must_include("xz: (stdin): File format not recognized")
  end
end
