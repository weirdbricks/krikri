require "../minitest_helper"
require "file_utils"
require "digest/sha1"
require "../../src/krikri/param_sentinels"

# Proactive parameter-coverage pass for `copy:` - every behavior below
# was live-verified against the locally-installed ansible-core
# 2.19.4 (`ansible-playbook`/`ansible-doc` on PATH) before being pinned
# here, mirroring the conventions file.cr's attr:/attributes: specs and
# archive_spec.cr's own SELinux specs established.
private def sha1_of(path : String) : String
  Digest::SHA1.hexdigest(File.read(path))
end

describe "copy plugin - parameter coverage (checksum/attributes/SELinux/follow/local_follow/remote_src/directory_mode)" do
  describe "checksum:" do
    # Live-verified against ansible-core 2.19.11: `checksum:` states
    # the checksum the WRITTEN file must have, not a claim about the
    # destination's current content. Ansible's copy ACTION plugin only
    # short-circuits when the SOURCE's own checksum equals the dest's -
    # with content: and differing content that comparison never
    # matches, so the copy runs and the MODULE's checksum validation
    # then fails on the staged file: "Copied file does not match the
    # expected checksum. Transfer failed.", with the written file's
    # checksum under "checksum" and the caller's under
    # "expected_checksum", changed=false, and the existing dest left
    # untouched (the check happens before the staged file is moved in).
    it "writes and then fails the checksum validation when content differs from the dest, even though dest holds the given checksum" do
      dest = File.tempname("copy-checksum-skip-dest")
      File.write(dest, "on disk\n")

      result = PluginSpecHelper.run("copy", {
        "content"  => "different\n",
        "dest"     => dest,
        "checksum" => sha1_of(dest),
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Copied file does not match the expected checksum. Transfer failed.")
      result["checksum"].as_s.must_equal(Digest::SHA1.hexdigest("different\n"))
      result["expected_checksum"].as_s.must_equal(Digest::SHA1.hexdigest("on disk\n"))
      File.read(dest).must_equal("on disk\n")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "copies successfully when the written content matches the given checksum" do
      dest = File.tempname("copy-checksum-ok-dest")
      body = "verified body\n"

      result = PluginSpecHelper.run("copy", {
        "content"  => body,
        "dest"     => dest,
        "checksum" => Digest::SHA1.hexdigest(body),
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(dest).must_equal(body)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    # Live-verified against ansible-core 2.19.4: a copy whose written
    # content does not match the given checksum: fails with exactly
    # "Copied file does not match the expected checksum. Transfer
    # failed." (plus checksum/expected_checksum in the result), and an
    # absent dest stays absent - the verification happens on the staged
    # file BEFORE it is moved into place.
    it "fails with Ansible's exact message and leaves an absent dest absent when the written content doesn't match" do
      dest = File.tempname("copy-checksum-bad-dest")
      File.delete(dest) if File.exists?(dest)

      result = PluginSpecHelper.run("copy", {
        "content"  => "chk body\n",
        "dest"     => dest,
        "checksum" => "0" * 40,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Copied file does not match the expected checksum. Transfer failed.")
      result["checksum"].as_s.must_equal(Digest::SHA1.hexdigest("chk body\n"))
      result["expected_checksum"].as_s.must_equal("0" * 40)
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
    # Live-verified against ansible-core 2.19.11 (the aleksanderbl29.
    # sonos_stream role's `checksum: true` task, issue #404): the module's
    # argspec coerces the value through its type='str' conversion before
    # the module body sees it, so a non-string literal reports Python
    # str(True) = "True" under expected_checksum, not the demoted wire
    # text "true" - and "False" stays truthy as a non-empty Python string,
    # so the check still runs and still fails the transfer.
    it "reports a non-string literal checksum through Ansible's type='str' coercion (str(True) = \"True\")" do
      dest = File.tempname("copy-checksum-bool-dest")
      File.delete(dest) if File.exists?(dest)
      body = "chk bool body\n"

      result = PluginSpecHelper.run("copy", {
        "content"  => body,
        "dest"     => dest,
        "checksum" => Krikri::NON_STRING_PARAM_PREFIX + "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Copied file does not match the expected checksum. Transfer failed.")
      result["checksum"].as_s.must_equal(Digest::SHA1.hexdigest(body))
      result["expected_checksum"].as_s.must_equal("True")
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "treats a false non-string literal checksum as truthy too (Python str(False) = \"False\")" do
      dest = File.tempname("copy-checksum-bool-false-dest")
      File.delete(dest) if File.exists?(dest)
      body = "chk bool false body\n"

      result = PluginSpecHelper.run("copy", {
        "content"  => body,
        "dest"     => dest,
        "checksum" => Krikri::NON_STRING_PARAM_PREFIX + "false",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Copied file does not match the expected checksum. Transfer failed.")
      result["expected_checksum"].as_s.must_equal("False")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  describe "attributes:/attr: (chattr flags)" do
    # Mirrors file_spec.cr's own attr: specs - same set_attributes_if_
    # different semantics: '-'-prefixed requests report changed
    # unconditionally (ansible/ansible#33745).
    it "reports changed on every run for '-'-prefixed attributes, flag set or not (Ansible's quirk)" do
      # File.tempname lands on the default tempdir, which rootless
      # fuse-overlayfs containers back with a filesystem that rejects
      # every chattr flag op (Ansible fails the task there
      # identically) - skip the success-path pin on such a filesystem.
      skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
      dest = File.tempname("copy-attr-clear-dest")
      File.write(dest, "x")

      result = PluginSpecHelper.run("copy", {"content" => "x\n", "dest" => dest, "attributes" => "-i"})
      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

      warm = PluginSpecHelper.run("copy", {"content" => "x\n", "dest" => dest, "attributes" => "-i"})
      warm["changed"].as_bool.must_equal(true)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails the task when chattr itself errors (Ansible's chattr-failed shape)" do
      # tmpfs doesn't support chattr - /dev/shm is reliably tmpfs in
      # every environment this suite runs in (containers included).
      dest = File.join("/dev/shm", "krikri-copy-attr-fail-#{Random.new.hex(8)}")

      result = PluginSpecHelper.run("copy", {"content" => "x\n", "dest" => dest, "attributes" => "+i"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("chattr failed")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports changed in check mode without touching the file" do
      dest = File.tempname("copy-attr-check-dest")
      File.write(dest, "x")

      result = PluginSpecHelper.run("copy", {"content" => "x\n", "dest" => dest, "attributes" => "-i", "_ansible_check_mode" => "true"})
      result["changed"].as_bool.must_equal(true)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  describe "seuser:/serole:/setype:/selevel: (SELinux context)" do
    # Same convention as archive_spec.cr's own SELinux spec:
    # Ansible skips the whole chcon step when SELinux isn't enabled on
    # the target - this confirms copy: still succeeds cleanly (a true
    # no-op) rather than attempting (and failing) a chcon call.
    it "does not fail the copy when SELinux isn't enabled on the target (a true no-op, matching Ansible)" do
      dest = File.tempname("copy-selinux-noop-dest")

      result = PluginSpecHelper.run("copy", {
        "content" => "x\n", "dest" => dest,
        "seuser" => "system_u", "serole" => "object_r",
        "setype" => "etc_t", "selevel" => "s0",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("x\n")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  describe "follow: (dest symlink handling)" do
    # Live-verified against ansible-core 2.19.4: follow: true keeps the
    # dest symlink and writes through it to the target file.
    it "writes through a dest symlink when follow: is true (symlink survives, target updated)" do
      target = File.tempname("copy-follow-target")
      File.write(target, "before\n")
      link = File.tempname("copy-follow-link")
      File.delete(link) if File.exists?(link)
      File.symlink(target, link)

      result = PluginSpecHelper.run("copy", {"content" => "via follow\n", "dest" => link, "follow" => "true"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.symlink?(link).must_equal(true)
      File.read(target).must_equal("via follow\n")
    ensure
      File.delete(link) if link && (File.exists?(link) || File.symlink?(link))
      File.delete(target) if target && File.exists?(target)
    end

    # Live-verified against ansible-core 2.19.4: the default follow:
    # false replaces the symlink itself with a regular file.
    it "replaces a dest symlink with a regular file by default (follow: false)" do
      target = File.tempname("copy-replace-target")
      File.write(target, "before\n")
      link = File.tempname("copy-replace-link")
      File.delete(link) if File.exists?(link)
      File.symlink(target, link)

      result = PluginSpecHelper.run("copy", {"content" => "replace\n", "dest" => link})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(false)
      File.read(link).must_equal("replace\n")
      # The old target is untouched.
      File.read(target).must_equal("before\n")
    ensure
      File.delete(link) if link && (File.exists?(link) || File.symlink?(link))
      File.delete(target) if target && File.exists?(target)
    end
  end

  describe "local_follow: (source-tree symlink handling)" do
    # Live-verified against ansible-core 2.19.4: the default (None)
    # follows symlinks in the source directory - the dest gets a
    # regular file holding the target's content.
    it "follows a symlink in the source tree by default (content copied, not the link)" do
      src_dir = File.join(Dir.tempdir, "krikri-lf-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "target.txt"), "target body\n")
      File.symlink("target.txt", File.join(src_dir, "link.txt"))

      dest_dir = File.join(Dir.tempdir, "krikri-lf-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/"})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(File.join(dest_dir, "link.txt")).must_equal(false)
      File.read(File.join(dest_dir, "link.txt")).must_equal("target body\n")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    # Live-verified against ansible-core 2.19.4: an explicit
    # local_follow: false recreates the symlink at dest (same link
    # target, relative links stay relative).
    it "recreates the source symlink at dest when local_follow is explicitly false" do
      src_dir = File.join(Dir.tempdir, "krikri-lf2-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "target.txt"), "target body\n")
      File.symlink("target.txt", File.join(src_dir, "link.txt"))

      dest_dir = File.join(Dir.tempdir, "krikri-lf2-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "local_follow" => "false"})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(File.join(dest_dir, "link.txt")).must_equal(true)
      File.readlink(File.join(dest_dir, "link.txt")).must_equal("target.txt")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    # Ansible runs the FILE module (state=link, force=true) for each of
    # those entries, and it reports UNCHANGED for a dest link that
    # already points at the same target (file.py's ensure_symlink
    # compares readlink(b_path) with the requested src before it touches
    # anything). Unconditionally deleting and relinking made every warm
    # run of a local_follow: false tree copy report changed forever.
    it "reports the same symlink unchanged on a warm local_follow: false run" do
      src_dir = File.join(Dir.tempdir, "krikri-lf3-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "target.txt"), "target body\n")
      File.symlink("target.txt", File.join(src_dir, "link.txt"))

      dest_dir = File.join(Dir.tempdir, "krikri-lf3-dest-#{Random.new.hex(8)}")
      cold = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "local_follow" => "false"})
      warm = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "local_follow" => "false"})

      cold["changed"].as_bool.must_equal(true)
      falsey?(warm["failed"]?.try(&.as_bool)).must_equal(true)
      warm["changed"].as_bool.must_equal(false)
      File.readlink(File.join(dest_dir, "link.txt")).must_equal("target.txt")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    # A dest link pointing somewhere ELSE is the change case, and a dest
    # that is a plain file is replaced by the link (force=true in the
    # file module's call).
    it "re-points a dest symlink whose target differs" do
      src_dir = File.join(Dir.tempdir, "krikri-lf4-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "target.txt"), "target body\n")
      File.write(File.join(src_dir, "other.txt"), "other body\n")
      File.symlink("target.txt", File.join(src_dir, "link.txt"))

      dest_dir = File.join(Dir.tempdir, "krikri-lf4-dest-#{Random.new.hex(8)}")
      Dir.mkdir_p(dest_dir)
      File.symlink("other.txt", File.join(dest_dir, "link.txt"))
      result = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "local_follow" => "false"})

      result["changed"].as_bool.must_equal(true)
      File.readlink(File.join(dest_dir, "link.txt")).must_equal("target.txt")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end
  end

  describe "remote_src: (source resolved on the target host)" do
    # With remote_src: true the executor skips all controller-side
    # staging, so the src path this plugin receives IS a target-local
    # path and the copy is a plain server-side file-to-file copy. On a
    # local connection (which is how PluginSpecHelper runs the plugin)
    # that resolves to exactly this file-to-file copy too.
    it "copies a file already present on the target host" do
      src = File.tempname("copy-remote-src")
      File.write(src, "remote body\n")
      dest = File.tempname("copy-remote-dest")
      File.delete(dest) if File.exists?(dest)

      result = PluginSpecHelper.run("copy", {"src" => src, "dest" => dest, "remote_src" => "true"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(dest).must_equal("remote body\n")
    ensure
      File.delete(src) if src && File.exists?(src)
      File.delete(dest) if dest && File.exists?(dest)
    end

    # copy.py's remote_src staging is mkstemp + shutil.copystat(src, tmp)
    # and atomic_move(keep_dest_attrs=False), so a no-mode overwrite takes
    # the SOURCE file's mode, not the existing dest's (issue #2051: a 0444
    # dest copied over with a 0644 src stayed 0444 here).
    it "gives a no-mode remote_src overwrite the source file's mode" do
      src = File.tempname("copy-remote-mode-src")
      File.write(src, "remote body\n")
      File.chmod(src, 0o600)
      dest = File.tempname("copy-remote-mode-dest")
      File.write(dest, "locked body\n")
      File.chmod(dest, 0o444)

      result = PluginSpecHelper.run("copy", {"src" => src, "dest" => dest, "remote_src" => "true"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(dest).must_equal("remote body\n")
      File.info(dest).permissions.value.must_equal(0o600)
    ensure
      File.delete(src) if src && File.exists?(src)
      File.delete(dest) if dest && File.exists?(dest)
    end

    # Live-verified against ansible-core 2.19.4: a missing remote_src
    # source fails with exactly "Source <src> not found" (module-side,
    # since nothing controller-side runs for remote_src).
    it "fails with Ansible's exact message when the remote-side source is missing" do
      src = File.join(Dir.tempdir, "krikri-remote-missing-#{Random.new.hex(8)}")
      dest = File.tempname("copy-remote-missing-dest")

      result = PluginSpecHelper.run("copy", {"src" => src, "dest" => dest, "remote_src" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Source #{src} not found")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
    # Live-verified against ansible-core 2.21.6: the copy module's
    # exit-time set_fs_attributes_if_different runs over the task's dest
    # for a remote_src DIRECTORY copy, so mode:/owner:/group: land on the
    # destination directory itself (a local tree copy walks the files in
    # the ACTION plugin and leaves dest's own mode alone - see the
    # directory_mode: block below). Community.general.composer running as
    # www-data could not write composer.lock into a tree copied this way
    # while the directory stayed root-owned (issue #1797).
    it "applies the task's mode to the destination directory of a remote_src tree copy" do
      src_dir = File.join(Dir.tempdir, "krikri-rsdir-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(File.join(src_dir, "sub"))
      File.chmod(File.join(src_dir, "sub"), 0o770)
      File.write(File.join(src_dir, "a.txt"), "a\n")
      File.write(File.join(src_dir, "sub", "b.txt"), "b\n")

      dest_dir = File.join(Dir.tempdir, "krikri-rsdir-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run("copy", {
        "src"        => "#{src_dir}/",
        "dest"       => dest_dir,
        "remote_src" => "true",
        "mode"       => "0700",
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      (File.info(dest_dir).permissions.value & 0o777).must_equal(0o700)
      # Subdirectories keep the SOURCE mode (shutil.copytree's copystat),
      # not the task's mode: - live-verified against the same run.
      (File.info(File.join(dest_dir, "sub")).permissions.value & 0o777).must_equal(0o770)
      File.read(File.join(dest_dir, "sub", "b.txt")).must_equal("b\n")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    # Owner/group reach every directory in the copied tree, not just the
    # files (copy_directory's chown_recursive; the local path gets the
    # same from the ACTION plugin's file-module call per directory). The
    # role's own composer task runs as the tree's owner and writes INTO a
    # subdirectory (public_html), which a root-owned subdir blocks
    # (issue #1797).
    it "gives a remote_src tree copy's subdirectories the task's group" do
      gid = chgrp_target_group
      src_dir = File.join(Dir.tempdir, "krikri-rsgrp-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(File.join(src_dir, "sub"))
      File.write(File.join(src_dir, "sub", "b.txt"), "b\n")

      dest_dir = File.join(Dir.tempdir, "krikri-rsgrp-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run("copy", {
        "src"        => "#{src_dir}/",
        "dest"       => dest_dir,
        "remote_src" => "true",
        "group"      => gid.to_s,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.info(dest_dir, follow_symlinks: false).group_id.to_u32.must_equal(gid)
      File.info(File.join(dest_dir, "sub"), follow_symlinks: false).group_id.to_u32.must_equal(gid)
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end
  end

  # A gid the running user can chgrp to without root: a supplementary
  # group when there is one, else the primary (the assertion then only
  # pins the code path, not an observable ownership change).
  private def chgrp_target_group : UInt32
    output = IO::Memory.new
    Process.run("id", ["-G"], output: output)
    ids = output.to_s.split.map(&.to_u32)
    output.clear
    Process.run("id", ["-g"], output: output)
    primary = output.to_s.strip.to_u32
    ids.find { |id| id != primary } || primary
  end

  describe "directory_mode: (mode for directories the copy creates)" do
    # Live-verified against ansible-core 2.19.4: created directories
    # get exactly directory_mode; pre-existing directories are left
    # untouched; and the file's own mode: is NOT applied to created
    # directories (they get the umask default without directory_mode).
    it "applies directory_mode to every directory the copy creates" do
      src_dir = File.join(Dir.tempdir, "krikri-dm-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(File.join(src_dir, "sub"))
      File.write(File.join(src_dir, "a.txt"), "a\n")
      File.write(File.join(src_dir, "sub", "b.txt"), "b\n")

      dest_dir = File.join(Dir.tempdir, "krikri-dm-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "directory_mode" => "0700"})

      result["changed"].as_bool.must_equal(true)
      (File.info(dest_dir).permissions.value & 0o777).must_equal(0o700)
      (File.info(File.join(dest_dir, "sub")).permissions.value & 0o777).must_equal(0o700)
      File.read(File.join(dest_dir, "a.txt")).must_equal("a\n")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    it "applies symbolic X to a created directory after an earlier clause removed execute bits" do
      src_dir = File.join(Dir.tempdir, "krikri-dm3-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "a.txt"), "a\n")

      dest_dir = File.join(Dir.tempdir, "krikri-dm3-dest-#{Random.new.hex(8)}")
      result = PluginSpecHelper.run(
        "copy",
        {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "directory_mode" => "a-x,u+X"},
        umask: 0o022)

      result["changed"].as_bool.must_equal(true)
      (File.info(dest_dir).permissions.value & 0o777).must_equal(0o744)
      File.read(File.join(dest_dir, "a.txt")).must_equal("a\n")
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end

    it "leaves pre-existing directories untouched by directory_mode" do
      src_dir = File.join(Dir.tempdir, "krikri-dm2-src-#{Random.new.hex(8)}")
      Dir.mkdir_p(src_dir)
      File.write(File.join(src_dir, "a.txt"), "a\n")

      dest_dir = File.join(Dir.tempdir, "krikri-dm2-dest-#{Random.new.hex(8)}")
      Dir.mkdir_p(dest_dir)
      File.chmod(dest_dir, 0o755)

      result = PluginSpecHelper.run("copy", {"src" => "#{src_dir}/", "dest" => "#{dest_dir}/", "directory_mode" => "0700"})

      result["changed"].as_bool.must_equal(true)
      (File.info(dest_dir).permissions.value & 0o777).must_equal(0o755)
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
      FileUtils.rm_rf(dest_dir) if dest_dir
    end
  end

  describe "unsafe_writes: (non-atomic write fallback)" do
    # On a normal filesystem the rename-based atomic write simply
    # succeeds (live-verified: Ansible behaves identically with
    # unsafe_writes: true there) - this pins that the happy path is
    # unchanged when the param is given.
    it "writes normally when the atomic path succeeds (param has no effect on a normal filesystem)" do
      dest = File.tempname("copy-uw-ok-dest")

      result = PluginSpecHelper.run("copy", {"content" => "x\n", "dest" => dest, "unsafe_writes" => "true"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("x\n")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "preserves an existing dest's mode across an overwrite when no mode: is given (Ansible's atomic-move behavior)" do
      # Live-verified against ansible-core 2.19.4: an overwrite with no
      # explicit mode: preserves the existing dest's permissions - the
      # rename-based write copies them onto the temp file before the
      # move, exactly like Ansible's atomic_move does.
      dest = File.tempname("copy-uw-mode-dest")
      File.write(dest, "old\n")
      File.chmod(dest, 0o660)

      result = PluginSpecHelper.run("copy", {"content" => "new\n", "dest" => dest})

      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal("new\n")
      (File.info(dest).permissions.value & 0o777).must_equal(0o660)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  describe "content: (non-string JSON serialization)" do
    it "json-encodes a dict/list content the way ansible's copy action does, leaving string content verbatim" do
      # issue #1959: ansible-core's copy ACTION json.dumps'es a dict/list
      # content before anything writes it - json's default ", "/": "
      # separators and no trailing newline - and templates each mapping
      # value first (live-verified vs 2.21.6, the issue's own playbook).
      # A str content is written verbatim, including one that merely looks
      # like JSON.
      inventory = File.join(PluginSpecHelper::PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")
      mapping_path = PluginSpecHelper.tmp_path("copy-content-mapping.txt")
      list_path = PluginSpecHelper.tmp_path("copy-content-list.txt")
      templated_path = PluginSpecHelper.tmp_path("copy-content-templated.txt")
      verbatim_path = PluginSpecHelper.tmp_path("copy-content-verbatim.txt")
      playbook = PluginSpecHelper.tmp_path("copy-content.yml")
      File.write(playbook, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          vars:
            n: 7
            m: {a: b, n: 1}
          tasks:
            - ansible.builtin.copy:
                content: {a: b, n: 1}
                dest: #{mapping_path}
            - ansible.builtin.copy:
                content: [a, b]
                dest: #{list_path}
            - ansible.builtin.copy:
                content: "{{ m }}"
                dest: #{templated_path}
            - ansible.builtin.copy:
                content: '{"a":1}'
                dest: #{verbatim_path}
        YAML

      output = IO::Memory.new
      status = Process.run(File.join(PluginSpecHelper::PROJECT_ROOT, "bin", "krikri-playbook"),
        ["-i", inventory, playbook], output: output, error: output)
      status.success?.must_equal(true)
      File.read(mapping_path).must_equal(%({"a": "b", "n": 1}))
      File.read(list_path).must_equal(%(["a", "b"]))
      File.read(templated_path).must_equal(%({"a": "b", "n": 1}))
      File.read(verbatim_path).must_equal(%({"a":1}))
    ensure
      [mapping_path, list_path, templated_path, verbatim_path, playbook].each do |path|
        File.delete(path) if path && File.exists?(path)
      end
    end
  end
end
