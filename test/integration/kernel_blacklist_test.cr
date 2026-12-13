require "../minitest_helper"

# All of these specs operate on a throwaway blacklist file under
# spec/tmp - never touching /etc/modprobe.d.

describe "kernel_blacklist plugin" do
  it "blacklists a module in a new file, creating it before the change" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-new.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["changed"].as_bool.must_equal(true)
    File.read(file).must_equal("blacklist krikri_mod\n")
  end

  it "is idempotent when the module is already blacklisted" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-idempotent.conf")
    File.write(file, "blacklist krikri_mod\n")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["changed"].as_bool.must_equal(false)
    File.read(file).must_equal("blacklist krikri_mod\n")
  end

  it "removes an entry with state absent" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-absent.conf")
    File.write(file, "# comment\nblacklist krikri_mod\nother line\n")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "state" => "absent", "blacklist_file" => file})

    result["changed"].as_bool.must_equal(true)
    File.read(file).must_equal("# comment\nother line\n")
  end

  it "does not write in check mode, but still creates a missing file" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-check-mode.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(file).must_equal(true)
    File.read(file).must_equal("")
  end

  # kpg issue #1860: the check-mode oracle fingerprints the empty file
  # kernel_blacklist leaves behind. kernel_blacklist.py creates it with a
  # bare `open(path, "a")` - 0666 masked by the process umask - so under a
  # group-write umask (002) it is 0664, not the 0644 Crystal's File.touch
  # used to pin.
  it "creates the missing blacklist file with Ansible's 0666 creation mode under --check" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-check-mode-create-mode.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist",
      {"name" => "krikri_mod", "blacklist_file" => file, "_ansible_check_mode" => "true"},
      umask: 0o002)

    result["changed"].as_bool.must_equal(true)
    File.read(file).must_equal("")
    File.info(file).permissions.value.must_equal(0o664)
  end

  it "rejects a user-supplied check_mode module param like Ansible's unsupported-params validator" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-check-mode-param.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file, "check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (community.general.kernel_blacklist) module: check_mode. Supported parameters include: blacklist_file, name, state.")
    File.exists?(file).must_equal(false)
  end

  it "strips trailing whitespace when rewriting (Ansible's rstrip line read)" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-rstrip.conf")
    File.write(file, "blacklist other   \n")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["changed"].as_bool.must_equal(true)
    File.read(file).must_equal("blacklist other\nblacklist krikri_mod\n")
  end

  it "reports Ansible's missing-required-arguments wording" do
    result = PluginSpecHelper.run("kernel_blacklist", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "reports Ansible's choices wording in the spec's declaration order (absent, present)" do
    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "k", "state" => "bogus"})
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: bogus")
  end

  it "reports Ansible's unsupported-parameters wording" do
    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "k", "krikri_param" => "yes"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (community.general.kernel_blacklist) module: krikri_param. " \
                                  "Supported parameters include: blacklist_file, name, state.")
  end

  it "emits no msg key on success (Ansible's StateModuleHelper output has no msg)" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-no-msg.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})
    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("msg").must_equal(false)
  end

  it "fails with Ansible's wrapped Errno-2 open failure when the parent dir is missing (no mkdir_p)" do
    parent = PluginSpecHelper.tmp_path("kernel-blacklist-missing-parent")
    Dir.delete(parent) if Dir.exists?(parent)
    file = File.join(parent, "blacklist.conf")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Module failed with exception: [Errno 2] No such file or directory: '#{file}'")
    File.exists?(file).must_equal(false)
  end

  # kpg issue #1654: the module's only diff-flagged variable is `lines`,
  # so --diff pins the file content before/after. Verified against real
  # ansible-core 2.21.6 + community.general 13.2.0:
  #   changed:   {"before": {"lines": []}, "after": {"lines": ["blacklist stxgie"]}}
  #   unchanged: {}
  #   no --diff: no diff key at all.
  it "reports the lines VarDict diff under --diff" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-diff-new.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist",
      {"name" => "stxgie", "blacklist_file" => file, "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["diff"]["before"]["lines"].as_a.must_be_empty
    result["diff"]["after"]["lines"].as_a.map(&.as_s).must_equal(["blacklist stxgie"])
  end

  it "reports an empty diff dict on an unchanged --diff rerun" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-diff-unchanged.conf")
    File.write(file, "blacklist stxgie\n")

    result = PluginSpecHelper.run("kernel_blacklist",
      {"name" => "stxgie", "blacklist_file" => file, "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["diff"].as_h.must_be_empty
  end

  it "emits no diff key at all without --diff" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-no-diff.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "stxgie", "blacklist_file" => file})

    result.as_h.has_key?("diff").must_equal(false)
  end

  it "carries the empty diff dict in output but not vars on an --diff failure" do
    parent = PluginSpecHelper.tmp_path("kernel-blacklist-diff-missing-parent")
    Dir.delete(parent) if Dir.exists?(parent)
    file = File.join(parent, "blacklist.conf")

    result = PluginSpecHelper.run("kernel_blacklist",
      {"name" => "stxgie", "blacklist_file" => file, "_ansible_diff" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["diff"].as_h.must_be_empty
    result["output"].as_h.has_key?("diff").must_equal(true)
    result["output"]["diff"].as_h.must_be_empty
    result["vars"].as_h.has_key?("diff").must_equal(false)
  end

  # issue #2561 (live-verified against Ansible 2.21.6 +
  # community.general 12.5.0): the module SETS is_blacklisted in its
  # state handlers instead of re-matching the final lines, so an
  # empty or trailing-whitespace name reports true after present -
  # and such an entry never round-trips the stripped match, so every
  # rerun appends it again.
  it "reports is_blacklisted true for an empty name and re-appends on rerun" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-empty-name.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "", "blacklist_file" => file})
    result["is_blacklisted"].as_bool.must_equal(true)
    File.read(file).must_equal("blacklist \n")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "", "blacklist_file" => file})
    result["changed"].as_bool.must_equal(true)
    result["is_blacklisted"].as_bool.must_equal(true)
    File.read(file).must_equal("blacklist\nblacklist \n")
  end

  it "reports is_blacklisted true for a trailing-space name" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-trailing-space.conf")
    File.delete(file) if File.exists?(file)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "trail ", "blacklist_file" => file})
    result["is_blacklisted"].as_bool.must_equal(true)
    File.read(file).must_equal("blacklist trail \n")
  end

  # issue #2561: an empty blacklist_file reaches Python's append open
  # as "" and fails with the wrapped OSError carrying the init-time
  # state surface - not a generic plugin crash.
  it "fails with the wrapped Errno-2 surface for an empty blacklist_file" do
    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Module failed with exception: [Errno 2] No such file or directory: ''")
    result["output"]["filename"].as_s.must_equal("")
    result["output"]["name"].as_s.must_equal("krikri_mod")
    result["output"].as_h.has_key?("lines").must_equal(false)
  end

  # issue #2561: a parent path that is a regular file fails the append
  # open with ENOTDIR, not the ENOENT an earlier reading assumed.
  it "fails with the wrapped Errno-20 surface when the parent is a file" do
    parent_file = PluginSpecHelper.tmp_path("kernel-blacklist-parent-file")
    File.write(parent_file, "x\n")
    file = File.join(parent_file, "blacklist.conf")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Module failed with exception: [Errno 20] Not a directory: '#{file}'")
  end

  # issue #2561: a directory as the blacklist file fails the read with
  # the wrapped EISDIR surface.
  it "fails with the wrapped Errno-21 surface when the blacklist_file is a directory" do
    dir = PluginSpecHelper.tmp_path("kernel-blacklist-as-dir")
    FileUtils.mkdir_p(dir) unless Dir.exists?(dir)

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Module failed with exception: [Errno 21] Is a directory: '#{dir}'")
    result["output"]["filename"].as_s.must_equal(dir)
  end

  # issue #2561: an unreadable existing file fails the read with the
  # wrapped EACCES surface.
  it "fails with the wrapped Errno-13 surface for an unreadable blacklist file" do
    skip("permission bits do not bind root") if PluginSpecHelper.running_as_root?
    file = PluginSpecHelper.tmp_path("kernel-blacklist-unreadable.conf")
    File.write(file, "blacklist other\n")
    File.chmod(file, 0o000)
    begin
      result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Module failed with exception: [Errno 13] Permission denied: '#{file}'")
    ensure
      File.chmod(file, 0o644)
    end
  end

  # issue #2561: __quit_module__ backs the file up before rewriting it
  # and deletes the backup on exit; a write failure skips that cleanup
  # (the exception bypasses exit_json) and leaves the backup behind,
  # while the failure result carries the post-state lines surface.
  it "leaves its backup behind and reports the quit-time surface when the write fails" do
    skip("permission bits do not bind root") if PluginSpecHelper.running_as_root?
    file = PluginSpecHelper.tmp_path("kernel-blacklist-readonly-write.conf")
    File.write(file, "blacklist other\n")
    File.chmod(file, 0o444)
    begin
      result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Module failed with exception: [Errno 13] Permission denied: '#{file}'")
      result["lines"].as_a.map(&.as_s).must_equal(["blacklist other", "blacklist krikri_mod"])
      result["is_blacklisted"].as_bool.must_equal(true)
      result["output"]["lines"].as_a.map(&.as_s).must_equal(["blacklist other", "blacklist krikri_mod"])
      backups = Dir.glob("#{file}.*~")
      backups.size.must_equal(1)
      File.read(backups.first).must_equal("blacklist other\n")
      File.info(backups.first).permissions.value.must_equal(0o444)
      File.read(file).must_equal("blacklist other\n")
    ensure
      File.chmod(file, 0o644)
      Dir.glob("#{file}.*~").each { |backup| File.delete(backup) }
    end
  end

  # issue #2561: when the backup itself cannot be created (read-only
  # directory) the module fails before writing, with
  # backup_local's own wording, and the file is untouched.
  it "fails with the backup wording and writes nothing when the backup cannot be made" do
    skip("permission bits do not bind root") if PluginSpecHelper.running_as_root?
    dir = PluginSpecHelper.tmp_path("kernel-blacklist-backup-fail-dir")
    FileUtils.mkdir_p(dir) unless Dir.exists?(dir)
    file = File.join(dir, "blacklist.conf")
    File.write(file, "blacklist other\n")
    File.chmod(dir, 0o555)
    begin
      result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\AModule failed with exception: Could not make backup of '#{Regex.escape(file)}' to '#{Regex.escape(file)}\.\d+\.\d{4}-\d{2}-\d{2}@\d{2}:\d{2}:\d{2}~'\.\z/)
      result["lines"].as_a.map(&.as_s).must_equal(["blacklist other", "blacklist krikri_mod"])
      File.read(file).must_equal("blacklist other\n")
    ensure
      File.chmod(dir, 0o755)
    end
  end

  it "leaves no backup behind after a successful rewrite" do
    file = PluginSpecHelper.tmp_path("kernel-blacklist-backup-cleanup.conf")
    File.write(file, "blacklist other\n")

    result = PluginSpecHelper.run("kernel_blacklist", {"name" => "krikri_mod", "blacklist_file" => file})

    result["changed"].as_bool.must_equal(true)
    Dir.glob("#{file}.*~").must_be_empty
  end
end
