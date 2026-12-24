require "../minitest_helper"
require "file_utils"
require "system/user"
require "socket"

# The classic suite pre-created a shared spec/tmp/file in before_suite;
# the minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

# File::Info (and File) expose modification_time but not access time -
# read it via the same raw stat the plugin itself uses.
private def file_atime(path : String) : Time
  s = uninitialized LibC::Stat
  LibC.stat(path, pointerof(s))
  Time.unix(s.st_atim.tv_sec)
end

private NSS_SHIM_USER  = "nssonly2461"
private NSS_SHIM_GROUP = "nssonlygrp2461"
private NSS_SHIM_UID   = "42424"
private NSS_SHIM_GID   = "42424"

# Shims `getent` on the plugin child's PATH to stand in for an NSS source
# (SSSD/LDAP on the target): its entries belong to no /etc/passwd or
# /etc/group account, so only a getent fallback can resolve the names.
private def nss_getent_shim_env(uid : String = NSS_SHIM_UID, gid : String = NSS_SHIM_GID) : Hash(String, String)
  shim_dir = PluginSpecHelper.tmp_path("nss-getent-shim-2461")
  FileUtils.mkdir_p(shim_dir)
  body = <<-'SHIM'
  #!/bin/sh
  db="$1"; key="$2"
  case "$db:$key" in
    passwd:NSS_USER|passwd:NSS_UID)
      echo "NSS_USER:x:NSS_UID:NSS_GID:NSS only:/home/NSS_USER:/bin/false" ;;
    group:NSS_GROUP|group:NSS_GID)
      echo "NSS_GROUP:x:NSS_GID:" ;;
    *)
      exit 2 ;;
  esac
  SHIM
  shim = File.join(shim_dir, "getent")
  File.write(shim, body.gsub("NSS_USER", NSS_SHIM_USER)
    .gsub("NSS_GROUP", NSS_SHIM_GROUP)
    .gsub("NSS_UID", uid)
    .gsub("NSS_GID", gid))
  File.chmod(shim, 0o755)
  {"PATH" => "#{shim_dir}:/usr/bin:/bin"}
end

describe "file plugin" do
  describe "state=directory" do
    it "creates a directory that doesn't exist yet" do
      path = tmp_path("newdir")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0750"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      Dir.exists?(path).must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o750)
    end

    it "is idempotent when the directory already exists with correct mode" do
      path = tmp_path("idempotentdir")
      PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755"})
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755"})

      result["changed"].as_bool.must_equal(false)
    end

    it "reports changed but doesn't create anything in check mode" do
      path = tmp_path("checkmodedir")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      Dir.exists?(path).must_equal(false)
    end

    # file.py's ensure_directory returns straight after initial_diff() in
    # check mode, so a directory that would be created diffs ONLY the
    # absent -> directory transition - no mode: entry even though the
    # task requests one (live-verified vs ansible-core 2.21.5).
    it "diffs an absent directory's state transition in check mode (issue #1482)" do
      path = tmp_path("checkmodedir-diff")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0700", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"].as_h.keys.must_equal(["path", "state"])
      result["diff"]["before"]["path"].as_s.must_equal(path)
      result["diff"]["before"]["state"].as_s.must_equal("absent")
      result["diff"]["after"].as_h.keys.must_equal(["path", "state"])
      result["diff"]["after"]["state"].as_s.must_equal("directory")
    end

    # A real (non-check) creation records each newly created directory's
    # mode BEFORE the requested attributes are applied, so the diff's
    # before side is the mode the bare mkdir produced.
    it "diffs a created directory as absent -> directory with its umask mode (issue #1482)" do
      path = tmp_path("createddir-diff")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0700", "_ansible_diff" => "true"}, umask: 0o022)

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"]["state"].as_s.must_equal("absent")
      result["diff"]["after"]["state"].as_s.must_equal("directory")
      result["diff"]["before"]["mode"].as_s.must_equal("0755")
      result["diff"]["after"]["mode"].as_s.must_equal("0700")
    end

    it "diffs an existing directory's mode change (issue #1482)" do
      path = tmp_path("existingdir-diff")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0700", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"].as_h.keys.must_equal(["path", "mode"])
      result["diff"]["before"]["mode"].as_s.must_equal("0755")
      result["diff"]["after"]["mode"].as_s.must_equal("0700")
    end

    # recursive_set_attributes calls set_fs_attributes_if_different with no
    # diff argument, so a change carried only by a recursed child leaves the
    # top-level diff as the bare path pair (which the callback never
    # renders, having no differing line).
    it "carries only the path pair when just a recursed child changes (issue #1482)" do
      path = tmp_path("recursed-child-diff")
      sub = File.join(path, "sub")
      Dir.mkdir_p(sub)
      File.chmod(path, 0o755)
      File.chmod(sub, 0o755)
      child = File.join(sub, "f")
      File.write(child, "x")
      File.chmod(child, 0o600)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755", "recurse" => "yes", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"].as_h.keys.must_equal(["path"])
      result["diff"]["after"].as_h.keys.must_equal(["path"])
    end

    it "warns instead of failing in check mode when owner:/group: name an unknown user/group" do
      # ansible-core 2.19 check mode resolves the names and warns
      # "failed to look up user X. Create user up to this point in real play".
      path = tmp_path("checkmode-unknown-owner")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "nosuchuser734", "group" => "nosuchgroup734", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["warnings"].as_a.map(&.as_s).must_equal([
        "failed to look up user nosuchuser734. Create user up to this point in real play",
        "failed to look up group nosuchgroup734. Create group up to this point in real play",
      ])
      Dir.exists?(path).must_equal(false)
    end

    it "carries no msg when the directory's attributes already match (round900902 juju4.adduser)" do
      # Ansible's file module result on an unchanged directory has
      # NO msg key at all - just the stat fields; this engine used to
      # report "Directory attributes updated" alongside changed: false
      # on every converged re-run.
      path = tmp_path("unchanged_msg_dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755"})

      result["changed"].as_bool.must_equal(false)
      result["msg"]?.must_be_nil
    end

    it "reports a change without any msg when a directory's attributes change (Ansible's file module has none)" do
      path = tmp_path("changed_msg_dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0700"})

      result["changed"].as_bool.must_equal(true)
      result["msg"]?.must_be_nil
    end
  end

  describe "a path whose parent is a file (issue #2398)" do
    # Primexz.sp_utm_node_exporter leaves its own `tar --strip-components=1`
    # output at /root/node_exporter, so the task that follows
    # (`file: path=/root/node_exporter/node_exporter mode=0755`) has a
    # regular file as a parent component.
    it "crashes as ansible's uncaught get_state lstat, not as an absent file" do
      parent = tmp_path("node_exporter")
      File.write(parent, "binary")
      path = File.join(parent, "node_exporter")

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0755"})

      result["changed"].as_bool.must_equal(false)
      result["failed"].as_bool.must_equal(true)
      # Ansible's get_state catches only ENOENT/EACCES around its os.lstat,
      # so ENOTDIR escapes and AnsibleModule's top-level handler reports
      # str(OSError) - never ensure_file's "file (...) is absent".
      result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 20] Not a directory: b'#{path}'")
      # A crash carries no module result, so no path/stat block rides along.
      result["path"]?.must_be_nil
      result["state"]?.must_be_nil
    end

    it "fails a state=directory over a file with ansible's already-exists message" do
      path = tmp_path("dir_over_file")
      File.write(path, "node exporter binary")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755", "force" => "true"})

      result["changed"].as_bool.must_equal(false)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{path} already exists as a file")
      # fail_json(path=...) still merges the existing path's stat block.
      result["path"].as_s.must_equal(path)
      result["state"].as_s.must_equal("file")
      result["size"].as_i.must_equal("node exporter binary".bytesize)
      File.file?(path).must_equal(true)
    end

    it "fails the same way in check mode, where real only short-circuits an absent path" do
      path = tmp_path("dir_over_file_check")
      File.write(path, "binary")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{path} already exists as a file")
    end

    it "names the follow-resolved target when the path is a symlink to a file" do
      target = tmp_path("link_target_file")
      File.write(target, "binary")
      link = tmp_path("link_to_file")
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "directory"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{target} already exists as a file")
      result["path"].as_s.must_equal(target)
    end

    it "creates the target of a followed dangling symlink, leaving the link in place" do
      link = tmp_path("dangling_link")
      target = tmp_path("dangling_link_target")
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "directory", "mode" => "0750"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      Dir.exists?(target).must_equal(true)
      (File.info(target, follow_symlinks: false).permissions.value & 0o777).must_equal(0o750)
      File.symlink?(link).must_equal(true)
    end

    it "rejects a symlink to a directory that follow: false leaves unresolved" do
      target = tmp_path("unfollowed_dir_target")
      Dir.mkdir_p(target)
      link = tmp_path("unfollowed_dir_link")
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "directory", "follow" => "false", "mode" => "0700"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{link} already exists as a link")
      # The target's own mode is untouched - real never gets that far.
      (File.info(target, follow_symlinks: false).permissions.value & 0o777).wont_equal(0o700)
    end
  end

  describe "present-but-empty path (round900912 rolehippie.storage)" do
    # Live-verified against ansible-core 2.19.4: a path param that is
    # present but resolves to '' fails - never a silent create. The
    # message is state-specific, and the directory msg interpolates the
    # empty path to nothing ("issue creating  as" - double space) with
    # the errno text in Python's b'' bytes-repr, same convention as
    # oserror_repr.
    it "fails state=directory with Ansible's ensure_directory OSError abort" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "directory"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("There was an issue creating  as requested: [Errno 2] No such file or directory: b''")
      result["path"].as_s.must_equal("")
    end

    it "fails state=file with ensure_file's absent-continuation abort" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "file"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("file () is absent, cannot continue")
      result["state"].as_s.must_equal("absent")
    end

    it "fails state=touch with the bare touch-target abort (no errno suffix)" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "touch"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Error, could not touch target.")
    end

    it "is a no-op ok for state=absent (Ansible's empty-path absent)" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "absent"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end

    it "fails through the dest: alias too (path/dest/name are interchangeable)" do
      result = PluginSpecHelper.run("file", {"dest" => "", "state" => "directory"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("There was an issue creating  as requested: [Errno 2] No such file or directory: b''")
    end

    # Ansible's ensure_directory answers an absent path with changed:true
    # BEFORE it splits the path and mkdirs each component, so --check
    # never reaches the empty-path os.mkdir abort (issue #1798:
    # milad.ansible_role_create_dot_env_file leaves its directory ""
    # and real ansible's check run reports changed, not a failure).
    it "reports changed instead of failing for state=directory in check mode (issue #1798)" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "directory", "mode" => "0755", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["path"].as_s.must_equal("")
      result["msg"]?.must_be_nil
      result["state"]?.must_be_nil
    end

    # initial_diff() runs before ensure_directory's check-mode return, so
    # the empty path still diffs its absent -> directory transition.
    it "diffs the empty path's absent -> directory transition in check mode (issue #1798)" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "directory", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["diff"]["before"]["path"].as_s.must_equal("")
      result["diff"]["before"]["state"].as_s.must_equal("absent")
      result["diff"]["after"]["path"].as_s.must_equal("")
      result["diff"]["after"]["state"].as_s.must_equal("directory")
    end

    # execute_touch likewise returns changed:true for an absent path in
    # check mode before its open(), so the empty path reports under dest
    # (touch's result key) instead of failing.
    it "reports changed instead of failing for state=touch in check mode" do
      result = PluginSpecHelper.run("file", {"path" => "", "state" => "touch", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["dest"].as_s.must_equal("")
      result["msg"]?.must_be_nil
    end
  end

  describe "state=touch" do
    it "creates a new file" do
      path = tmp_path("touched.txt")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "mode" => "0640"})

      result["changed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o640)
    end

    it "updates mtime on an existing file" do
      path = tmp_path("retouch.txt")
      File.write(path, "x")
      # Backdate the mtime instead of sleeping out a whole second: the
      # assertion only needs the touch to move mtime FORWARD, and utimes
      # gives the old stamp an unambiguous past value without the wait.
      old_mtime = Time.unix(1_000_000_000)
      File.utime(old_mtime, old_mtime, path)
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch"})

      result["changed"].as_bool.must_equal(true)
      expect((File.info(path).modification_time) > (old_mtime)).must_equal(true)
    end

    it "expands a leading ~ in path using $HOME (Ansible's file module is type: path)" do
      home = File.join(Dir.tempdir, "crystal_ansible_spec_home_#{Random.rand(100_000)}")
      Dir.mkdir_p(home)
      begin
        # The override goes to the plugin CHILD: this process's HOME is
        # process-global, and a non-serial test keeps reading it concurrently
        # (issue #1191).
        result = PluginSpecHelper.run("file", {"path" => "~/tilde_touched.txt", "state" => "touch"},
          env: {"HOME" => home})

        result["changed"].as_bool.must_equal(true)
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        File.exists?(File.join(home, "tilde_touched.txt")).must_equal(true)
      ensure
        FileUtils.rm_rf(home)
      end
    end
  end

  describe "state=file" do
    it "fails when the path doesn't exist" do
      result = PluginSpecHelper.run("file", {"path" => tmp_path("missing.txt"), "state" => "file"})

      result["failed"].as_bool.must_equal(true)
    end

    it "updates a directory's attributes under the state it resolves to" do
      # Ansible's file module applies owner/group/mode to whatever type
      # the path already is, because an ABSENT state: defaults to that type
      # (additional_parameter_handling's get_state) - dev-sec os_hardening
      # loops such a task over /etc/crontab plus the /etc/cron.*
      # directories. An EXPLICIT state: file on a directory is a conflict
      # instead (see the next test).
      path = tmp_path("adir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0700"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
    end

    it "fails an explicit state: file on a directory like ensure_file_attributes" do
      path = tmp_path("file-on-dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "0700"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("file (#{path}) is directory, cannot continue")
      result["state"].as_s.must_equal("directory")
      result["path"].as_s.must_equal(path)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o755)
    end

    it "fails an explicit state: file on a symlink with follow: false" do
      target = tmp_path("file-on-link-target.txt")
      link = tmp_path("file-on-link")
      File.write(target, "x")
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "file", "follow" => "false"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("file (#{link}) is link, cannot continue")
      result["state"].as_s.must_equal("link")
    end

    it "reports the follow-resolved target in the stat block for state: file through a symlink" do
      target = tmp_path("file-follow-stat-target.txt")
      link = tmp_path("file-follow-stat-link")
      File.write(target, "x")
      File.chmod(target, 0o644)
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "file", "mode" => "0600"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["path"].as_s.must_equal(File.realpath(target))
      result["mode"].as_s.must_equal("0600")
      result["state"].as_s.must_equal("file")
      result["size"].as_i64.must_equal(1)
    end

    it "follows a symlink to a directory for an explicit state: file and names the target" do
      target = tmp_path("file-follow-dir-target")
      link = tmp_path("file-follow-dir-link")
      Dir.mkdir_p(target)
      File.symlink(target, link)

      result = PluginSpecHelper.run("file", {"path" => link, "state" => "file"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("file (#{File.realpath(target)}) is directory, cannot continue")
      result["path"].as_s.must_equal(File.realpath(target))
    end

    it "applies modification_time:/access_time: to a converged file (update_timestamp_for_file is unconditional)" do
      path = tmp_path("converged-times.txt")
      File.write(path, "x")
      File.chmod(path, 0o644)
      File.utime(Time.unix(1_000_000_000), Time.unix(1_000_000_000), path)

      result = PluginSpecHelper.run("file", {"path" => path, "modification_time" => "now"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      expect(File.info(path).modification_time > Time.unix(1_000_000_000)).must_equal(true)
      file_atime(path).must_equal(Time.unix(1_000_000_000))
    end

    it "is idempotent for a literal timestamp it already applied" do
      path = tmp_path("converged-literal-times.txt")
      File.write(path, "x")
      params = {"path" => path, "modification_time" => "202401011200.00", "access_time" => "202401011200.00"}
      PluginSpecHelper.run("file", params)

      result = PluginSpecHelper.run("file", params)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end

    it "reports a timestamp-only change in check mode without touching the file" do
      path = tmp_path("check-times.txt")
      File.write(path, "x")
      File.utime(Time.unix(1_000_000_000), Time.unix(1_000_000_000), path)

      result = PluginSpecHelper.run("file", {"path" => path, "modification_time" => "now", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      File.info(path).modification_time.must_equal(Time.unix(1_000_000_000))
    end

    it "fails a malformed timestamp before the prev_state conflict, with no path key" do
      path = tmp_path("file-on-dir-bad-ts")
      Dir.mkdir_p(path)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "modification_time" => "banana"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Error while obtaining timestamp for time banana")
      result.as_h.has_key?("path").must_equal(false)
      result.as_h.has_key?("owner").must_equal(false)
    end

    it "rejects an upper-case NOW instead of treating it as the now keyword" do
      path = tmp_path("file-ts-case.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "modification_time" => "NOW"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("time data 'NOW' does not match format")
    end

    it "updates group ownership on a Unix socket (Ansible's own default-to-file behavior for any non-directory path)" do
      # robertdebock.docker's own "Change group for docker socket" handler
      # does exactly this against a real dockerd-created /var/run/docker.sock.
      path = tmp_path("real.sock")
      File.delete(path) if File.exists?(path)
      server = UNIXServer.new(path)
      begin
        own_gid = File.info(path, follow_symlinks: false).group_id.to_s
        result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "group" => own_gid})

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      ensure
        server.close
        File.delete(path) if File.exists?(path)
      end
    end

    it "updates mode on an existing file and is idempotent afterward" do
      path = tmp_path("modefile.txt")
      File.write(path, "x")
      File.chmod(path, 0o644)

      changed = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "0600"})
      changed["changed"].as_bool.must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)

      unchanged = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "0600"})
      unchanged["changed"].as_bool.must_equal(false)
    end

    it "applies a symbolic mode (the one narrow shell-fallback path)" do
      path = tmp_path("symbolic.txt")
      File.write(path, "x")
      File.chmod(path, 0o644)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "u+x"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o100).must_equal(0o100)
    end

    it "fails on an invalid symbolic mode with Ansible's message" do
      path = tmp_path("invalid-mode.txt")
      File.write(path, "hi")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "mode" => "u=rwx,g=elephant"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    end

    it "preserves setuid/setgid/sticky bits in change detection" do
      path = tmp_path("setuid.txt")
      File.write(path, "x")
      File.chmod(path, 0o4755)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "4755"})
      result["changed"].as_bool.must_equal(false)
    end

    it "a '=' symbolic assignment clears the setgid bit of its class, as Ansible does" do
      path = tmp_path("eq-clears-setgid.txt")
      File.write(path, "x")
      File.chmod(path, 0o2750)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "u=rwX,g=rX,o="})

      result["changed"].as_bool.must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o7777).must_equal(0o750)
    end

    it "a '=' symbolic mode converges on a setgid file (second run reports no change)" do
      path = tmp_path("eq-setgid-converge.txt")
      File.write(path, "x")
      File.chmod(path, 0o2750)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "u=rwX,g=rX,o="})
      result["changed"].as_bool.must_equal(true)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "u=rwX,g=rX,o="})
      result["changed"].as_bool.must_equal(false)
    end

    it "a '+' symbolic clause keeps the setgid bit" do
      path = tmp_path("plus-keeps-setgid.txt")
      File.write(path, "x")
      File.chmod(path, 0o2750)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "mode" => "g+rX"})

      result["changed"].as_bool.must_equal(false)
    end
  end

  describe "default state resolution (no state:)" do
    it "creates the directory tree when the path is absent and recurse: yes (Ansible's absent-path + recurse defaulting)" do
      # Ansible's file module defaults state to the path's *current*
      # state; when the path doesn't exist at all and recurse: yes is set,
      # that default resolves to state=directory and the module creates
      # the tree. dev-sec nginx-hardening's `file: {path: /etc/nginx,
      # mode: o-rw, recurse: yes}` against a host without nginx relies
      # on this instead of failing.
      path = tmp_path("missing/recurse-default-dir")
      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0750", "recurse" => "yes"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      Dir.exists?(path).must_equal(true)
      result["state"].as_s.must_equal("directory")
    end

    it "stays a state=file failure for an absent path without recurse" do
      result = PluginSpecHelper.run("file", {"path" => tmp_path("missing-norecurse.txt")})

      result["failed"].as_bool.must_equal(true)
    end

    # 2.21's get_state() switched from os.path.lexists to a raw os.lstat
    # and treats EACCES as absent-with-warning; 2.19 kept it a silent
    # absent. Live-verified vs 2.21.6.
    it "warns when an unreadable ancestor makes the path look absent (2.21)" do
      # Root reads through mode 0000, so the EACCES this spec pins never
      # happens (CI runs the suite as root inside its container).
      skip "root reads through the 0000 ancestor this spec needs" if PluginSpecHelper.running_as_root?

      locked = tmp_path("locked-ancestor")
      Dir.mkdir_p(locked)
      child = File.join(locked, "child")
      File.write(child, "x")

      begin
        File.chmod(locked, 0o000)
        result = PluginSpecHelper.run("file", {"path" => child})

        result["warnings"].as_a.map(&.as_s).must_include(
          "Insufficient permissions to access #{child}. Treating as absent")
      ensure
        File.chmod(locked, 0o755)
      end
    end

    it "defaults to file semantics when the path exists and recurse isn't set" do
      path = tmp_path("exists-default.txt")
      File.write(path, "x")
      File.chmod(path, 0o644)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0600"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)
    end

    it "fails an existing FILE with recurse: yes and no state (Ansible: 'recurse option requires state to be directory')" do
      # Live-verified against ansible-core 2.19.4: `recurse` is checked
      # UNCONDITIONALLY after state resolution - an existing file (state
      # defaults to "file", its own current type) with recurse: yes
      # fails outright, it does not silently apply attributes.
      path = tmp_path("exists-recurse-file.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0600", "recurse" => "yes"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("recurse option requires state to be 'directory'")
    end

    it "fails an explicit state: file with recurse: yes the same way" do
      path = tmp_path("exists-recurse-explicit-file.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "recurse" => "yes"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("recurse option requires state to be 'directory'")
    end

    it "succeeds recursing an existing directory with no state given" do
      path = tmp_path("exists-recurse-dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0750", "recurse" => "yes"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["state"].as_s.must_equal("directory")
    end

    it "reports changed and fixes a nested file's attributes even when the directory itself already matches (recurse: true)" do
      # Real bug found benchmarking bitintheskud.ansible-role-ecs-agent's
      # own "Create ecs directory (volume)" (owner/group/mode: 0755,
      # recurse: yes on /etc/ecs) - a LATER task in the same role writes
      # /etc/ecs/ecs.env with a different mode, so on the next run the
      # directory's OWN attributes already matched but the file inside
      # didn't. `changed` was decided from the top-level path alone, so
      # the recursive fix-up (gated on `changed`) never even ran -
      # `recurse: true` was effectively a no-op whenever the directory
      # itself happened to already be correct, silently leaving a stale
      # nested file wrong forever while still reporting `changed: false`.
      path = tmp_path("recurse-nested-dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)
      nested = File.join(path, "nested.txt")
      File.write(nested, "hi")
      File.chmod(nested, 0o600)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0755", "recurse" => "yes"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (File.info(nested).permissions.value & 0o777).must_equal(0o755)
    end

    it "reports changed for a symlink inside an otherwise converged recursed directory in check mode only (issues #1152, #2883)" do
      # kurron.php-developer: the JDK tarballs leave ~200 symlinks (lstat
      # 0777) inside /usr/lib/jvm, so on the check phase against the
      # converged host ansible's "Create privileged folders" (mode: 0755,
      # recurse: yes) reports changed - the walk hands the link's own path
      # to set_fs_attributes_if_different, whose set_mode_if_different
      # compares the link's own lstat bits and returns changed BEFORE any
      # chmod. The real run says ok instead: basic.py:928-933 reports
      # changed only when the lstat mode AFTER its chmod attempt differs
      # from the one before it, and the chmod dance (basic.py:899-912)
      # restores the target while the link's own 0777 bits never move.
      # Verified against ansible-playbook 2.21.6 before being encoded here.
      path = tmp_path("recurse-link-mode-dir")
      Dir.mkdir_p(path)
      File.chmod(path, 0o755)
      nested = File.join(path, "nested.txt")
      File.write(nested, "hi")
      File.chmod(nested, 0o755)
      link = File.join(path, "nested-link")
      File.symlink("nested.txt", link)

      check = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755", "recurse" => "yes", "_ansible_check_mode" => "true"})
      falsey?(check["failed"]?.try(&.as_bool)).must_equal(true)
      check["changed"].as_bool.must_equal(true)

      real = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "mode" => "0755", "recurse" => "yes"})
      falsey?(real["failed"]?.try(&.as_bool)).must_equal(true)
      real["changed"].as_bool.must_equal(false)
      (File.info(link, follow_symlinks: false).permissions.value & 0o777).must_equal(0o777)
    end
  end

  describe "state=link" do
    it "creates a symbolic link" do
      target = tmp_path("linktarget.txt")
      link = tmp_path("mylink")
      File.write(target, "hi")

      result = PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(true)
      File.readlink(link).must_equal(target)
    end

    it "is idempotent when the link already points to src" do
      target = tmp_path("linktarget2.txt")
      link = tmp_path("mylink2")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})

      result = PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})
      result["changed"].as_bool.must_equal(false)
    end

    it "retargets an existing symlink to a new src without force" do
      target_a = tmp_path("linktarget5.txt")
      target_b = tmp_path("linktarget6.txt")
      link = tmp_path("retargeted")
      File.write(target_a, "a")
      File.write(target_b, "b")
      PluginSpecHelper.run("file", {"path" => link, "src" => target_a, "state" => "link"})

      result = PluginSpecHelper.run("file", {"path" => link, "src" => target_b, "state" => "link"})
      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.readlink(link).must_equal(target_b)
    end

    it "refuses to overwrite an existing regular file without force" do
      target = tmp_path("linktarget3.txt")
      path = tmp_path("occupied")
      File.write(target, "hi")
      File.write(path, "already here")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link"})
      result["failed"].as_bool.must_equal(true)
      File.symlink?(path).must_equal(false)
    end

    it "overwrites an existing file when force=yes" do
      target = tmp_path("linktarget4.txt")
      path = tmp_path("occupied2")
      File.write(target, "hi")
      File.write(path, "already here")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link", "force" => "yes"})
      result["changed"].as_bool.must_equal(true)
      File.symlink?(path).must_equal(true)
    end

    it "refuses to create a link to a nonexistent src without force" do
      target = tmp_path("no-such-target")
      link = tmp_path("broken-link")

      result = PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src file does not exist, use 'force=yes' if you really want to create the link: #{target}")
      File.symlink?(link).must_equal(false)
    end

    it "creates a broken link when force=yes" do
      target = tmp_path("no-such-target2")
      link = tmp_path("forced-broken-link")

      result = PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link", "force" => "yes"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.symlink?(link).must_equal(true)
      File.readlink(link).must_equal(target)
    end

    # Ansible's ensure_symlink only needs src: to CREATE a link: over a dest
    # that is already a symlink it takes the link's own target as src when
    # follow: is on (its default) and just runs the attribute setters.
    # rhel9_stig's `file: path={{ item }} owner: root` loop over /lib and
    # /lib64 is `ok` for real; krikri failed it "src parameter required for
    # state=link" and aborted the play (round29939660).
    it "updates an existing symlink's attributes when the task gives no src" do
      target = tmp_path("nosrc-target.txt")
      link = tmp_path("nosrc-link")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})

      result = PluginSpecHelper.run("file", {"path" => link})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["src"].as_s.must_equal(target)
      File.readlink(link).must_equal(target)
    end

    # follow: false never reads the link's target, so real echoes a null src
    # (live-verified vs ansible-core 2.21.6 at -v).
    it "echoes a null src for a no-src run over a link with follow: false" do
      target = tmp_path("nosrc-nofollow-target.txt")
      link = tmp_path("nosrc-nofollow-link")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => link, "src" => target, "state" => "link"})

      result = PluginSpecHelper.run("file", {"path" => link, "follow" => "false"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["src"].raw.must_be_nil
      File.readlink(link).must_equal(target)
    end
  end

  describe "state=hard" do
    it "creates a hard link" do
      target = tmp_path("hardtarget.txt")
      path = tmp_path("hardlink")
      File.write(target, "hi")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})

      result["changed"].as_bool.must_equal(true)
      File.same?(path, target).must_equal(true)
    end

    it "is idempotent when the hard link already exists" do
      target = tmp_path("hardtarget2.txt")
      path = tmp_path("hardlink2")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})
      result["changed"].as_bool.must_equal(false)
    end

    it "applies owner/group/mode to an already-linked dest (ensure_hardlink always runs the setters)" do
      # Real's ensure_hardlink ends in set_fs_attributes_if_different +
      # update_timestamp_for_file whether or not the link had to be made, so
      # a stale mode on an existing hard link is fixed instead of reported ok
      # forever (live-verified vs 2.21.6).
      target = tmp_path("hard-attr-target.txt")
      path = tmp_path("hard-attr-link")
      File.write(target, "hi")
      File.chmod(target, 0o644)
      PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard", "mode" => "0640"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o640)

      again = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard", "mode" => "0640"})
      again["changed"].as_bool.must_equal(false)
    end

    it "applies modification_time: to a hard link" do
      target = tmp_path("hard-time-target.txt")
      path = tmp_path("hard-time-link")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})
      File.utime(Time.unix(1_000_000_000), Time.unix(1_000_000_000), path)

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard", "modification_time" => "now"})

      result["changed"].as_bool.must_equal(true)
      expect(File.info(path).modification_time > Time.unix(1_000_000_000)).must_equal(true)
    end

    it "needs no src: for an already-linked dest and echoes a null src" do
      # file.py only requires src: when the dest isn't already a hard link
      # (`if prev_state != 'hard' and src is None`), so this is a plain
      # attribute run over the existing link (live-verified vs 2.21.6).
      target = tmp_path("hard-nosrc-target.txt")
      path = tmp_path("hard-nosrc-link")
      File.write(target, "hi")
      PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "hard"})

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "hard"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["src"].raw.must_be_nil
      result["dest"].as_s.must_equal(path)
    end

    it "fails an absent dest without src: with real's own wording" do
      result = PluginSpecHelper.run("file", {"path" => tmp_path("hard-no-src-new"), "state" => "hard"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src is required for creating new hardlinks")
    end

    it "reports a nonexistent src with dest and src keys" do
      own = tmp_path("hard-bad-src-dest.txt")
      File.write(own, "x")

      result = PluginSpecHelper.run("file", {"path" => own, "src" => tmp_path("hard-bad-src"), "state" => "hard"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src does not exist")
      result["dest"].as_s.must_equal(own)
      result["src"].as_s.must_equal(tmp_path("hard-bad-src"))
    end
  end

  describe "state=directory timestamps" do
    it "applies modification_time: to a converged directory" do
      path = tmp_path("dir-times")
      Dir.mkdir_p(path)
      File.utime(Time.unix(1_000_000_000), Time.unix(1_000_000_000), path)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "modification_time" => "now"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      expect(File.info(path).modification_time > Time.unix(1_000_000_000)).must_equal(true)
    end

    it "stays idempotent with both timestamps preserved" do
      path = tmp_path("dir-times-preserve")
      Dir.mkdir_p(path)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "modification_time" => "preserve", "access_time" => "preserve"})

      result["changed"].as_bool.must_equal(false)
    end

    it "applies modification_time: to a freshly created directory" do
      path = tmp_path("dir-times-created")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "modification_time" => "202401011200.00"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.info(path).modification_time.must_equal(Time.local(2024, 1, 1, 12, 0, 0))
    end
  end

  describe "state=link conversion gates" do
    it "refuses a directory dest without force, naming the directory" do
      target = tmp_path("link-gate-target.txt")
      path = tmp_path("link-gate-dir")
      File.write(target, "x")
      Dir.mkdir_p(path)

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("refusing to convert from directory to symlink for #{path}")
      result["path"].as_s.must_equal(path)
      Dir.exists?(path).must_equal(true)
    end

    it "refuses a non-empty directory even with force" do
      target = tmp_path("link-gate2-target.txt")
      path = tmp_path("link-gate2-dir")
      File.write(target, "x")
      Dir.mkdir_p(path)
      File.write(File.join(path, "inside.txt"), "x")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link", "force" => "yes"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("the directory #{path} is not empty, refusing to convert it")
      File.symlink?(path).must_equal(false)
    end

    it "converts an empty directory with force" do
      target = tmp_path("link-gate3-target.txt")
      path = tmp_path("link-gate3-dir")
      File.write(target, "x")
      Dir.mkdir_p(path)

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link", "force" => "yes"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.symlink?(path).must_equal(true)
      File.readlink(path).must_equal(target)
    end

    it "fails the conversion gate in check mode too" do
      target = tmp_path("link-gate4-target.txt")
      path = tmp_path("link-gate4-file")
      File.write(target, "x")
      File.write(path, "occupied")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("refusing to convert from file to symlink for #{path}")
    end

    it "runs the conversion gates before the missing-src failure" do
      # ensure_symlink's directory/file force gates precede its
      # 'src is required for creating new symlinks' branch
      # (live-verified vs 2.21.6 with follow: false, where real does not
      # first try to read the link's target).
      path = tmp_path("link-gate-no-src-dir")
      Dir.mkdir_p(path)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "link", "follow" => "false"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("refusing to convert from directory to symlink for #{path}")
    end

    it "refuses an absent dest with no src: using real's own wording" do
      result = PluginSpecHelper.run("file", {"path" => tmp_path("link-no-src"), "state" => "link"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src is required for creating new symlinks")
    end

    it "diffs a created link as absent -> link" do
      target = tmp_path("link-diff-target.txt")
      path = tmp_path("link-diff-new")
      File.write(target, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target, "state" => "link", "_ansible_diff" => "true"})

      result["diff"]["before"].as_h.must_equal({"path" => JSON::Any.new(path), "state" => JSON::Any.new("absent")})
      result["diff"]["after"].as_h.must_equal({"path" => JSON::Any.new(path), "state" => JSON::Any.new("link")})
    end

    it "diffs a re-pointed link as before/after src only" do
      target_a = tmp_path("link-diff-a.txt")
      target_b = tmp_path("link-diff-b.txt")
      path = tmp_path("link-diff-repoint")
      File.write(target_a, "a")
      File.write(target_b, "b")
      PluginSpecHelper.run("file", {"path" => path, "src" => target_a, "state" => "link"})

      result = PluginSpecHelper.run("file", {"path" => path, "src" => target_b, "state" => "link", "_ansible_diff" => "true"})

      result["diff"]["before"].as_h.must_equal({"path" => JSON::Any.new(path), "src" => JSON::Any.new(target_a)})
      result["diff"]["after"].as_h.must_equal({"path" => JSON::Any.new(path), "src" => JSON::Any.new(target_b)})
    end

    it "applies modification_time: to a link (following it like real's load_file_common_arguments)" do
      target = tmp_path("link-time-target.txt")
      path = tmp_path("link-time")
      File.write(target, "x")
      File.symlink(target, path)
      File.utime(Time.unix(1_000_000_000), Time.unix(1_000_000_000), target)

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "link", "modification_time" => "now"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      expect(File.info(target).modification_time > Time.unix(1_000_000_000)).must_equal(true)
    end
  end

  describe "additional_parameter_handling" do
    it "fails src: outside link/hard, after rewriting a directory path to its member" do
      dir = tmp_path("param-rewrite-dir")
      source = tmp_path("param-rewrite-src.txt")
      Dir.mkdir_p(dir)
      File.write(source, "x")

      result = PluginSpecHelper.run("file", {"path" => dir, "state" => "file", "src" => source})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src option requires state to be 'link' or 'hard'")
      result["path"].as_s.must_equal(File.join(dir, File.basename(source)))
    end

    it "fails src: with no state: at all, like real's post-default check" do
      dir = tmp_path("param-rewrite-default-dir")
      source = tmp_path("param-rewrite-default-src.txt")
      Dir.mkdir_p(dir)
      File.write(source, "x")

      result = PluginSpecHelper.run("file", {"path" => dir, "src" => source})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("src option requires state to be 'link' or 'hard'")
    end

    it "keeps state=link's own directory gate instead of rewriting the path" do
      dir = tmp_path("param-rewrite-link-dir")
      source = tmp_path("param-rewrite-link-src.txt")
      Dir.mkdir_p(dir)
      File.write(source, "x")

      result = PluginSpecHelper.run("file", {"path" => dir, "state" => "link", "src" => source})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("refusing to convert from directory to symlink for #{dir}")
    end
  end

  describe "implicit state resolution" do
    it "resolves a multi-link file to hard and manages it under dest/src like ensure_hardlink" do
      # get_state() answers 'hard' for st_nlink > 1, so a bare
      # `file: path=/x mode=...` over a hard link is an ensure_hardlink run
      # (live-verified vs 2.21.6: dest + src: null + state: hard).
      target = tmp_path("implicit-hard-target.txt")
      path = tmp_path("implicit-hard-link")
      File.write(target, "hi")
      File.link(target, path)
      File.chmod(path, 0o644)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0600"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["state"].as_s.must_equal("hard")
      result["src"].raw.must_be_nil
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)

      again = PluginSpecHelper.run("file", {"path" => path, "mode" => "0600"})
      again["changed"].as_bool.must_equal(false)
    end
  end

  describe "state=absent" do
    it "removes a regular file" do
      path = tmp_path("toremove.txt")
      File.write(path, "bye")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"})
      result["changed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(false)
    end

    it "removes a directory recursively" do
      path = tmp_path("toremovedir")
      Dir.mkdir_p(File.join(path, "nested"))
      File.write(File.join(path, "nested", "f.txt"), "x")

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"})
      result["changed"].as_bool.must_equal(true)
      Dir.exists?(path).must_equal(false)
    end

    it "reports changed: false when already absent" do
      result = PluginSpecHelper.run("file", {"path" => tmp_path("never-existed"), "state" => "absent"})
      result["changed"].as_bool.must_equal(false)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end

    # Ansible's additional_parameter_handling and ensure_absent both call
    # get_state(), which treats EACCES as absent-with-warning, so a
    # state=absent task whose path sits behind an unreadable ancestor is
    # ok/changed=false for real - never "Unable to get file info: ...
    # Permission denied" (live-verified vs ansible-core 2.21.6).
    it "treats a path behind an unreadable ancestor as absent (2.21 warning, no failure)" do
      # Root reads through mode 0000, so the EACCES this spec pins never
      # happens (CI runs the suite as root inside its container).
      skip "root reads through the 0000 ancestor this spec needs" if PluginSpecHelper.running_as_root?

      locked = tmp_path("absent-locked-ancestor")
      Dir.mkdir_p(locked)
      child = File.join(locked, "root-owned.txt")
      File.write(child, "x")

      begin
        File.chmod(locked, 0o000)

        [nil, "true"].each do |check_mode|
          params = {"path" => child, "state" => "absent"}
          params["_ansible_check_mode"] = check_mode if check_mode
          result = PluginSpecHelper.run("file", params)

          falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
          result["changed"].as_bool.must_equal(false)
          result["warnings"].as_a.map(&.as_s).must_include(
            "Insufficient permissions to access #{child}. Treating as absent")
        end
      ensure
        File.chmod(locked, 0o755)
      end
    end

    # Ansible's ensure_absent fails the task ("Unlinking failed.") when
    # os.unlink refuses; krikri used to swallow the error through
    # FileUtils.rm_rf and report changed over an untouched path (issue
    # #1485), so the play never converged.
    it "fails with Unlinking failed. when the file cannot be unlinked" do
      # Root unlinks through a read-only parent, so this needs a real lockout.
      skip "root unlinks inside a 0555 parent" if PluginSpecHelper.running_as_root?

      locked = tmp_path("unlink-locked")
      Dir.mkdir_p(locked)
      path = File.join(locked, "stuck.txt")
      File.write(path, "x")

      begin
        File.chmod(locked, 0o555)
        result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("Unlinking failed.")
        result["path"].as_s.must_equal(path)
        # The still-existing path's stats ride along (add_path_info).
        result["state"].as_s.must_equal("file")
        File.exists?(path).must_equal(true)
      ensure
        File.chmod(locked, 0o755)
      end
    end

    # shutil.rmtree's failure text (and its lack of a path: kwarg, hence
    # no stat block) differs from os.unlink's.
    it "fails with rmtree failed: when the directory cannot be removed" do
      skip "root removes inside a 0555 parent" if PluginSpecHelper.running_as_root?

      locked = tmp_path("rmtree-locked")
      Dir.mkdir_p(locked)
      path = File.join(locked, "stuckdir")
      Dir.mkdir_p(path)

      begin
        File.chmod(locked, 0o555)
        result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal(
          "rmtree failed: [Errno 13] Permission denied: '#{path}'")
        result["path"]?.must_be_nil
        Dir.exists?(path).must_equal(true)
      ensure
        File.chmod(locked, 0o755)
      end
    end

    # shutil.rmtree removes children relative to a directory descriptor, and
    # the filename in its OSError comes from the TARGET interpreter's
    # standard library: 3.12 hands the bare entry name to the syscall (issue
    # #2942's real ubuntu 24.04 run reported 'authorized_keys'), while 3.13
    # rewrites it to the failing frame's path (the parent directory here).
    # A fake interpreter pins each shape without needing both Pythons.
    it "names the failing rmtree entry the way the target's Python does" do
      skip "root unlinks inside a 0555 parent" if PluginSpecHelper.running_as_root?

      locked = tmp_path("rmtree-entry-locked")
      path = File.join(locked, "ssh")
      Dir.mkdir_p(path)
      File.write(File.join(path, "authorized_keys"), "x")

      begin
        File.chmod(path, 0o555)

        {"12" => "authorized_keys", "13" => path}.each do |minor, reported|
          result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"},
            {"ansible_python_interpreter" => fake_python(minor)})

          result["failed"].as_bool.must_equal(true)
          result["changed"].as_bool.must_equal(false)
          result["msg"].as_s.must_equal(
            "rmtree failed: [Errno 13] Permission denied: '#{reported}'")
        end

        File.exists?(File.join(path, "authorized_keys")).must_equal(true)
      ensure
        File.chmod(path, 0o755)
      end
    end

    private def fake_python(minor : String) : String
      path = tmp_path("python3-#{minor}-fake")
      File.write(path, "#!/bin/sh\nprintf '3 #{minor}\\n'\n")
      File.chmod(path, 0o755)
      path
    end
  end

  describe "owner/group" do
    it "is a no-op when owner/group already match" do
      path = tmp_path("ownerfile.txt")
      File.write(path, "x")
      me = (System::User.find_by?(id: LibC.getuid.to_s) || raise "unexpected nil").username

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "owner" => me})
      result["changed"].as_bool.must_equal(false)
    end

    it "accepts a raw numeric uid/gid string for owner:/group: (not just a name)" do
      # Real bug found benchmarking buluma.maven (round 165): `group:
      # "0"` (a real, common numeric-ID idiom - Ansible resolves it
      # directly rather than treating it as a name lookup) always raised
      # "chown failed: failed to look up group 0" - round162's 0.9.519
      # owner:/group: strict-lookup fix only ever tried a NAME lookup.
      # Uses our own real uid/gid (no root needed) so both the "already
      # correct, changed: false" idempotency-comparison path AND the
      # "would attempt a real chown" path are exercised without failing
      # for lack of privilege.
      path = tmp_path("numeric-owner-group-file.txt")
      File.write(path, "x")
      my_uid = LibC.getuid.to_s
      my_gid = `id -g`.strip

      result = PluginSpecHelper.run("file", {"path" => path, "state" => "file", "owner" => my_uid, "group" => my_gid})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end

    it "fails (matching Ansible's own 'chown failed: failed to look up user') when owner: names a nonexistent user" do
      # Real bug found benchmarking robertdebock.openbao_agent on Rocky
      # 9.6 (round 162): a directory-creation task with `owner: openbao`
      # BEFORE any earlier task creates that system user -
      # ansible-playbook correctly fails ("chown failed: failed to look
      # up user openbao"); this previously left the chown uid at its -1
      # sentinel (never set, never checked) and simply never attempted
      # the chown at all, silently creating the directory as root:root
      # and reporting success.
      path = tmp_path("nonexistent-owner-dir")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "nonexistent_user_xyz_abc"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("chown failed: failed to look up user nonexistent_user_xyz_abc")
    end

    it "reports the first created ancestor, with its stat fields, when a nested new path fails the owner lookup" do
      # Ansible fails on the first created ancestor, so fail_json's path
      # (and add_path_info's stat) is that ancestor, not the missing leaf
      # (gavika.aws_cloudwatchagent, issue #57).
      top = tmp_path("nonexistent-owner-nested")
      result = PluginSpecHelper.run("file", {"path" => "#{top}/a/b", "state" => "directory", "owner" => "nonexistent_user_xyz_abc"})

      result["failed"].as_bool.must_equal(true)
      result["path"].as_s.must_equal(top)
      result["state"].as_s.must_equal("directory")
      result["uid"].as_i64.must_equal(LibC.getuid.to_i64)
      result.as_h.has_key?("mode").must_equal(true)
      result.as_h.has_key?("size").must_equal(true)
    end

    it "carries path and the created directory's stat fields on the owner lookup failure" do
      # Ansible's fail_json(path=...) runs add_path_info, and the leaf
      # directory already exists by the time the chown lookup fails.
      path = tmp_path("nonexistent-owner-stat-dir")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "nonexistent_user_xyz_abc"})

      result["failed"].as_bool.must_equal(true)
      result["path"].as_s.must_equal(path)
      result["state"].as_s.must_equal("directory")
      result["uid"].as_i64.must_equal(LibC.getuid.to_i64)
    end

    it "fails when group: names a nonexistent group" do
      path = tmp_path("nonexistent-group-dir")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "group" => "nonexistent_group_xyz_abc"})

      result["failed"].as_bool.must_equal(true)
      # "chgrp failed", not "chown failed" - Ansible's basic.py
      # set_group_if_different (basic.py:830) fails with exactly this
      # string, verified live against ansible-core 2.19.11 (both a
      # nonexistent name and an explicit group: "" produce "chgrp
      # failed: failed to look up group <name>"; the owner: analogue is
      # "chown failed: failed to look up user <name>", basic.py:789).
      result["msg"].as_s.must_include("chgrp failed: failed to look up group nonexistent_group_xyz_abc")
    end

    it "skips a chown whose owner/group already match and fails in the mode step like Ansible (issue #2237)" do
      # thomaslorentsen.ssh-client's "set permissions for authorised keys"
      # set mode: 0640 on an already root-owned file on a read-only
      # filesystem. basic.py's set_owner_if_different/set_group_if_different
      # compare before calling os.lchown, so real skipped both and died in
      # set_mode_if_different, whose re-raised OSError is an UNCAUGHT module
      # exception ("Task failed: Module failed: <errno text>", no path/stat
      # block). /proc/version is the cheapest path every kernel refuses to
      # chmod (EPERM) while staying root-owned.
      result = PluginSpecHelper.run("file", {"path" => "/proc/version", "state" => "file", "mode" => "0640", "owner" => "root", "group" => "root"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\ATask failed: Module failed: \[Errno \d+\] [^:]+: b'\/proc\/version'\z/)
      result["path"]?.must_be_nil
      result["uid"]?.must_be_nil
    end

    it "reports a recurse chgrp failure as the bare 'chgrp failed', naming the walked entry (issue #2343)" do
      # elan.monitoring_promtail's "make adm group own /var/log on RedHat"
      # (`file: path=/var/log group=adm recurse: true`) died in the round's
      # container on a walked symlink's TARGET rather than on /var/log
      # itself. basic.py's set_group_if_different fails
      # `fail_json(path=path, msg='chgrp failed')` - no exception at all -
      # and file.py's recursive_set_attributes has already swapped the
      # entry's own path into the module's file_args, so real's block text
      # is the bare msg and its dumped stat block is the ENTRY's.
      # /proc/version is the cheapest target every kernel refuses to chgrp
      # for an unprivileged caller; the walk's own entry is a symlink to it,
      # the shape the round's /var/log held.
      skip "must run unprivileged: root's chgrp of the target is not refused" if PluginSpecHelper.running_as_root?
      group = `id -Gn`.split.find { |name| `getent group #{name} | cut -d: -f3`.strip != "0" }
      skip "needs a group this user may chgrp into whose gid is not 0" unless group
      tree = tmp_path("recurse-chgrp-entry")
      Dir.mkdir_p(tree)
      File.symlink("/proc/version", File.join(tree, "version"))

      result = PluginSpecHelper.run("file", {"path" => tree, "group" => group, "recurse" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("chgrp failed")
      # No exception= argument reaches fail_json, so nothing but the
      # placeholder every failed result carries is left for the renderer -
      # which ignores it, leaving real's bare "<msg>" header (see the
      # 2343- divergence corpus case for the rendered transcript).
      result["exception"].as_s.must_equal("(traceback unavailable)")
      result["path"].as_s.must_equal("/proc/version")
      result["state"].as_s.must_equal("file")
      result["group"].as_s.must_equal("root")
    end

    it "reports a recurse chown failure naming the walked entry, not the task's path (issue #2343)" do
      # Same walk, the other setter: set_owner_if_different passes
      # `exception=ex`, so the [ERROR] block carries the OSError - raised
      # over the ENTRY's path, since that is the b_path real's os.lchown
      # handed it. The top-level dest is already owned by this user, so the
      # only refused change is the walk's own entry.
      skip "must run unprivileged: root's chown of the target is not refused" if PluginSpecHelper.running_as_root?
      me = (System::User.find_by?(id: LibC.getuid.to_s) || raise "unexpected nil").username
      tree = tmp_path("recurse-chown-entry")
      Dir.mkdir_p(tree)
      File.symlink("/proc/version", File.join(tree, "version"))

      result = PluginSpecHelper.run("file", {"path" => tree, "owner" => me, "recurse" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed")
      result["exception"].as_s.must_match(/\A\[Errno \d+\] [^:]+: b'\/proc\/version'\z/)
      result["path"].as_s.must_equal("/proc/version")
      result["owner"].as_s.must_equal("root")
    end

    it "reports the chown-already-applied owner when a later group lookup fails (issue #1166)" do
      # Ansible's set_fs_attributes_if_different runs set_owner_if_different
      # to completion (chown included) before set_group_if_different looks
      # the group up, so a task with a resolvable owner and an unresolvable
      # group name fails with the chown already on disk - fail_json's
      # exit-time add_path_info then reports the NEW owner
      # (basserselim.upstart, round29908311: real reports owner nobody /
      # uid 65534; resolving both names up front left the failure reporting
      # the pre-chown root / uid 0). The chown to nobody only mutates as
      # root, hence the gate.
      skip "must run as root for the owner chown to actually apply" unless PluginSpecHelper.running_as_root?
      nobody = System::User.find_by?(name: "nobody") || skip("no nobody user on this host")
      path = tmp_path("group-lookup-failure-after-chown")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "nobody", "group" => "nonexistent_group_xyz_abc"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("chgrp failed: failed to look up group nonexistent_group_xyz_abc")
      result["uid"].as_i64.must_equal(nobody.id.to_i64)
      result["owner"].as_s.must_equal("nobody")
    end

    it "fails the owner lookup in check mode when the path already exists (issue #1041)" do
      # Ansible's check mode only skips set_owner_if_different's lookup
      # for paths that don't exist yet (basic.py
      # check_file_absent_if_check_mode); on an existing path the lookup
      # runs and fails "chown failed: failed to look up user <name>" just
      # like the real run. cogini.elixir-release's "Create deploy dirs"
      # (issue #1041) must fail its check-mode run this way - the old
      # changed verdict let the play run on through 27 tasks ansible
      # never reaches.
      path = tmp_path("checkmode-existing-unknown-owner")
      Dir.mkdir_p(path)
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "nosuchuser734", "group" => "nosuchgroup734", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser734")
      result["path"].as_s.must_equal(path)
      result["warnings"].as_a.map(&.as_s).must_equal([
        "failed to look up user nosuchuser734. Create user up to this point in real play",
        "failed to look up group nosuchgroup734. Create group up to this point in real play",
      ])
    end

    it "fails the group lookup with Ansible's 'chgrp failed' wording in check mode on an existing path" do
      path = tmp_path("checkmode-existing-unknown-group")
      Dir.mkdir_p(path)
      me = (System::User.find_by?(id: LibC.getuid.to_s) || raise "unexpected nil").username
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => me, "group" => "nosuchgroup734", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chgrp failed: failed to look up group nosuchgroup734")
      result["path"].as_s.must_equal(path)
    end

    it "fails the owner lookup in check mode for state=touch on an existing file" do
      path = tmp_path("checkmode-touch-existing-unknown-owner")
      File.write(path, "x")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "owner" => "nosuchuser734", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser734")
      result["path"].as_s.must_equal(path)
    end

    it "removes the file it created when a real state=touch then fails on an unknown owner" do
      # fNxONE.baseline (issue #1870): Ansible's execute_touch unwinds a
      # failed attribute apply by removing the file it just created (`if
      # prev_state == 'absent': os.remove(b_path)`, its SystemExit handler),
      # so a failed touch of a nonexistent path leaves nothing behind. The
      # role's next --check run then sees the path absent and reports changed
      # instead of failing the owner lookup a check-mode touch of an
      # EXISTING path performs.
      path = tmp_path("touch-failed-owner-cleanup")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "owner" => "nosuchuser734"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser734")
      # The failure still carries the stat block of the file that existed when
      # Ansible's fail_json ran - its removal happens afterwards.
      result["path"].as_s.must_equal(path)
      result["state"].as_s.must_equal("file")
      File.exists?(path).must_equal(false)
    end

    it "keeps a pre-existing file when state=touch fails on an unknown owner" do
      # Ansible's cleanup only fires for prev_state 'absent' - a failed touch
      # of a file that was already there must not delete it.
      path = tmp_path("touch-failed-owner-kept")
      File.write(path, "x")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "owner" => "nosuchuser734"})

      result["failed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(true)
    end

    it "fails the owner lookup in check mode on an already-linked hard link" do
      src = tmp_path("checkmode-hard-src")
      dest = tmp_path("checkmode-hard-dest")
      File.write(src, "x")
      File.link(src, dest)
      result = PluginSpecHelper.run("file", {"path" => dest, "state" => "hard", "src" => src, "owner" => "nosuchuser734", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser734")
      result["path"].as_s.must_equal(dest)
    end

    it "names the follow-resolved target on a check-mode owner lookup failure through a symlink" do
      # basic.py's fail_json(path=...) carries the resolved target when
      # the dest is a symlink and follow: is true, same as the chown
      # syscall failures (issue #603).
      target = tmp_path("checkmode-link-target")
      link = tmp_path("checkmode-link")
      File.write(target, "x")
      File.symlink(target, link)
      result = PluginSpecHelper.run("file", {"path" => link, "state" => "link", "src" => target, "owner" => "nosuchuser734", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser734")
      result["path"].as_s.must_equal(target)
    end

    it "warns about an unknown numeric uid in check mode with the getpwuid wording" do
      # file.py's check_owner_exists resolves a numeric owner through
      # getpwuid and warns "failed to look up user with uid <id>..." -
      # never a failure, the id itself is valid input.
      path = tmp_path("checkmode-numeric-unknown-uid")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "402402", "_ansible_check_mode" => "true"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["warnings"].as_a.map(&.as_s).must_equal([
        "failed to look up user with uid 402402. Create user up to this point in real play",
      ])
    end

    it "keeps an empty owner: silent on check-mode warnings (falsy in Python) but still fails the lookup" do
      path = tmp_path("checkmode-empty-owner")
      Dir.mkdir_p(path)
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory", "owner" => "", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chown failed: failed to look up user ")
      result.as_h.has_key?("warnings").must_equal(false)
    end
  end

  describe "an owner/group only NSS can resolve (issue 2461)" do
    # SSSD/LDAP-only names (`passwd: sss files` in nsswitch.conf, nothing
    # in /etc/passwd) resolve for real ansible's module - Python's
    # pwd.getpwnam consults NSS - but not for a STATICALLY linked plugin
    # binary's libc lookup: musl's getpwnam/getgrnam read /etc/passwd and
    # /etc/group directly, and static binaries are exactly how krikri's
    # Linux plugins ship for a foreign-OS controller (issue 2461's macOS
    # controller managing an Amazon Linux SSSD target). The plugin must
    # therefore fall back to the target's own `getent` on a libc-lookup
    # miss; the shimmed getent here is the only thing that can answer
    # these names, so every case below exercises that fallback.
    it "resolves an NSS-only owner/group on an existing path in check mode instead of failing the lookup" do
      path = tmp_path("nss-only-owner-existing")
      Dir.mkdir_p(path)
      result = PluginSpecHelper.run("file",
        {"path" => path, "state" => "directory", "owner" => NSS_SHIM_USER, "group" => NSS_SHIM_GROUP, "_ansible_check_mode" => "true"},
        env: nss_getent_shim_env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("warnings").must_equal(false)
    end

    it "warns nothing in check mode for an NSS-only owner/group on an absent path" do
      path = tmp_path("nss-only-owner-absent")
      result = PluginSpecHelper.run("file",
        {"path" => path, "state" => "directory", "owner" => NSS_SHIM_USER, "group" => NSS_SHIM_GROUP, "_ansible_check_mode" => "true"},
        env: nss_getent_shim_env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("warnings").must_equal(false)
    end

    it "applies the getent-resolved ids and echoes the resolved names in the result" do
      # The non-check half of the issue's repro: the chown to the
      # NSS-resolved uid/gid, and add_path_info's owner:/group: echo,
      # which must carry the resolved NAME (Python's pwd.getpwuid resolves
      # the id through NSS) rather than falling back to the numeric id.
      skip "must run as root for the chown to a foreign uid to apply" unless PluginSpecHelper.running_as_root?
      path = tmp_path("nss-only-owner-chown")
      Dir.mkdir_p(path)
      result = PluginSpecHelper.run("file",
        {"path" => path, "state" => "directory", "owner" => NSS_SHIM_USER, "group" => NSS_SHIM_GROUP},
        env: nss_getent_shim_env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["owner"].as_s.must_equal(NSS_SHIM_USER)
      result["group"].as_s.must_equal(NSS_SHIM_GROUP)
      File.info(path).owner_id.must_equal(NSS_SHIM_UID)
      File.info(path).group_id.must_equal(NSS_SHIM_GID)
    end
  end

  describe "recurse" do
    it "applies mode to every file and directory under path" do
      root = tmp_path("recursedir")
      Dir.mkdir_p(File.join(root, "sub"))
      File.write(File.join(root, "a.txt"), "x")
      File.write(File.join(root, "sub", "b.txt"), "x")
      File.chmod(root, 0o755)
      File.chmod(File.join(root, "a.txt"), 0o644)
      File.chmod(File.join(root, "sub"), 0o755)
      File.chmod(File.join(root, "sub", "b.txt"), 0o644)

      result = PluginSpecHelper.run("file", {"path" => root, "state" => "directory", "mode" => "0700", "recurse" => "yes"})
      result["changed"].as_bool.must_equal(true)

      (File.info(root, follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
      (File.info(File.join(root, "a.txt"), follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
      (File.info(File.join(root, "sub"), follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
      (File.info(File.join(root, "sub", "b.txt"), follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
    end
  end

  describe "creating a nested directory path" do
    it "applies mode to every newly-created intermediate component, not just the leaf" do
      # Real bug found benchmarking geerlingguy.solr: "Ensure Solr conf
      # directories exist." (path: .../data/collection1/conf, owner:
      # solr_user, recurse: true) needed a LATER become_user: solr task
      # to delete/recreate that same conf/ subdirectory - which needs
      # WRITE permission on its PARENT (collection1). Dir.mkdir_p
      # created the whole missing chain in one shot with no
      # per-component hook, so #apply_file_attributes only ever ran on
      # the leaf afterward - every newly-created ANCESTOR directory
      # (collection1 itself) kept the default mode/owner from whoever
      # ran this process (root), not the requested one.
      root = tmp_path("nesteddir")
      leaf = File.join(root, "middle", "conf")

      result = PluginSpecHelper.run("file", {"path" => leaf, "state" => "directory", "mode" => "0700"})
      result["changed"].as_bool.must_equal(true)

      (File.info(root, follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
      (File.info(File.join(root, "middle"), follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
      (File.info(leaf, follow_symlinks: false).permissions.value & 0o777).must_equal(0o700)
    end

    it "reports a newly-created leaf without the path's trailing slash when the group lookup fails" do
      # Ansible's ensure_directory rejoins path.strip('/').split('/'), so
      # the curpath it applies attributes to (and reports in fail_json's
      # path) has no trailing slash: arillso.traefik's
      # "path: /etc/traefik/" failure names "/etc/traefik" (issue #2031).
      root = tmp_path("nesteddir-trailing-slash")
      Dir.mkdir_p(root)
      result = PluginSpecHelper.run("file", {"path" => "#{root}/leaf/", "state" => "directory", "group" => "nosuchgroup2031"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("chgrp failed: failed to look up group nosuchgroup2031")
      result["path"].as_s.must_equal("#{root}/leaf")
      result["state"].as_s.must_equal("directory")
    end
  end

  describe "attr:/attributes: (chattr flags)" do
    # Real bug found benchmarking l3d.resolvconf (warm idempotency):
    # Ansible's "Resolv.conf is ino longer immutable." task
    # (file: {path: /etc/resolv.conf, attr: '-i'}) reports changed on
    # EVERY run - Ansible's set_attributes_if_different
    # re-runs chattr and reports changed
    # unconditionally for '-'-prefixed requests, whether or not the flag
    # is actually set (ansible/ansible#33745). Krikri previously ignored
    # the attr: param entirely, so the warm rerun under-reported
    # changed=0 where Ansible reports changed=1.
    it "reports changed on every run for '-'-prefixed attr, flag set or not (Ansible's quirk)" do
      # Skip on filesystems that reject chattr flag ops entirely
      # (rootless fuse-overlayfs containers) - Ansible fails the
      # task there identically, so this success-path pin can't hold.
      skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
      path = tmp_path("attr_clear_i.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "attr" => "-i"})
      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

      # Warm rerun - still changed, this task never converges in
      # Ansible either.
      warm = PluginSpecHelper.run("file", {"path" => path, "attr" => "-i"})
      warm["changed"].as_bool.must_equal(true)
    end

    it "reports changed in check mode without touching the file" do
      path = tmp_path("attr_check.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "attr" => "-i", "_ansible_check_mode" => "true"})
      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end

    it "reports changed when the requested flags differ from the current lsattr flags" do
      # '='-mod requests compare the whole current lsattr flag string
      # against the requested letters - a plain file's flags ("e" on
      # ext4, "" on tmpfs) never equal "i", so changed is reported
      # (Ansible's own whole-string comparison, not per-flag).
      path = tmp_path("attr_set_i.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path, "attr" => "i", "_ansible_check_mode" => "true"})
      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end

    it "reports ok, not a failure, when chattr is not installed" do
      # Issue #2174 (l3d.resolvconf, cold and warm): a host without
      # e2fsprogs. basic.py's set_attributes_if_different resolves chattr
      # with get_bin_path and, finding nothing, changes nothing and leaves
      # the task ok; krikri ran the bare name anyway and failed the task
      # with "chattr failed - ... No such file or directory".
      path = tmp_path("attr_no_chattr.txt")
      File.write(path, "x")

      env = {"PATH" => "/nonexistent/2174-no-chattr-bin"}
      result = PluginSpecHelper.run("file", {"path" => path, "attr" => "-i"}, env: env)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"]?.must_be_nil

      # Check mode too: with no chattr to run Ansible reports nothing
      # pending either (its `if attrcmd:` gate sits before the check-mode
      # branch).
      check = PluginSpecHelper.run("file", {"path" => path, "attr" => "-i", "_ansible_check_mode" => "true"}, env: env)
      falsey?(check["failed"]?.try(&.as_bool)).must_equal(true)
      check["changed"].as_bool.must_equal(false)
    end

    it "stays idempotent for tasks without attr:" do
      path = tmp_path("attr_absent.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {"path" => path})
      result["changed"].as_bool.must_equal(false)
    end
  end

  describe "access_time_format:/modification_time_format:" do
    # Ansible's file module defaults both format params to
    # %Y%m%d%H%M.%S - the shape this plugin hard-coded before the
    # format params existed. Live-verified against ansible-core 2.19.4
    # (including the custom-format case below).
    it "applies the default %Y%m%d%H%M.%S format to literal timestamps" do
      path = tmp_path("fmt_default.txt")
      result = PluginSpecHelper.run("file", {
        "path"              => path,
        "state"             => "touch",
        "modification_time" => "202401011200.00",
        "access_time"       => "202401011200.00",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.info(path).modification_time.must_equal(Time.local(2024, 1, 1, 12, 0, 0))
      file_atime(path).must_equal(Time.local(2024, 1, 1, 12, 0, 0))
    end

    it "applies a custom strptime format when one is given" do
      # Mirrors the Ansible module's own EXAMPLES entry:
      # access_time: '{{ "%Y%m%d%H%M.%S" | strftime(stat.atime) }}' - but
      # with a differently-shaped format to prove the format param is
      # actually consulted, not just the default shape parsed.
      path = tmp_path("fmt_custom.txt")
      result = PluginSpecHelper.run("file", {
        "path"               => path,
        "state"              => "touch",
        "access_time"        => "2024-01-01 12:00",
        "access_time_format" => "%Y-%m-%d %H:%M",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      file_atime(path).must_equal(Time.local(2024, 1, 1, 12, 0, 0))
    end

    it "fails a malformed build-time timestamp before creating anything, in check mode too" do
      # execute_touch parses BOTH timestamps before its own open(), so
      # --check over an absent path with a bad value FAILS instead of
      # reporting changed (live-verified vs 2.21.6), and the fail_json
      # carries no path (so no stat block) even when the path exists.
      path = tmp_path("touch-bad-ts-check")

      result = PluginSpecHelper.run("file", {
        "path"                => path,
        "state"               => "touch",
        "modification_time"   => "banana",
        "_ansible_check_mode" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_include("Error while obtaining timestamp for time banana")
      result.as_h.has_key?("path").must_equal(false)
      File.exists?(path).must_equal(false)
    end

    it "leaves no file behind when a malformed access_time fails a real touch of an absent path" do
      path = tmp_path("touch-bad-ts-real")

      result = PluginSpecHelper.run("file", {
        "path"        => path,
        "state"       => "touch",
        "access_time" => "banana",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Error while obtaining timestamp for time banana")
      File.exists?(path).must_equal(false)
    end

    it "fails the task when the value doesn't match its format (Ansible's own fail_json message shape)" do
      # Ansible module: get_timestamp_for_time -> fail_json("Error while
      # obtaining timestamp for time X using format Y: ...") - the
      # default format can't parse "2024-01-01 12:00".
      path = tmp_path("fmt_mismatch.txt")
      result = PluginSpecHelper.run("file", {
        "path"        => path,
        "state"       => "touch",
        "access_time" => "2024-01-01 12:00",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Error while obtaining timestamp for time 2024-01-01 12:00 using format %Y%m%d%H%M.%S")
    end

    it "honors %y (2-digit year) and %p (AM/PM) directives" do
      path = tmp_path("fmt_directives.txt")
      result = PluginSpecHelper.run("file", {
        "path"                     => path,
        "state"                    => "touch",
        "modification_time"        => "68-01-01 11 30 pm",
        "modification_time_format" => "%y-%m-%d %I %M %p",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      # Python strptime's own %y mapping: 00-68 -> 20xx
      File.info(path).modification_time.must_equal(Time.local(2068, 1, 1, 23, 30, 0))
    end

    it "uses Python strptime's 1900 year default when the format omits a year" do
      path = tmp_path("fmt_default_year.txt")
      File.write(path, "")
      File.utime(Time.unix(0), Time.unix(0), path)
      result = PluginSpecHelper.run("file", {
        "path"                     => path,
        "state"                    => "touch",
        "modification_time"        => "0130",
        "modification_time_format" => "%m%d",
        "access_time"              => "preserve",
        "_ansible_diff"            => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["diff"]["before"]["mtime"].as_f.must_equal(0.0)
      result["diff"]["after"]["mtime"].as_f.must_equal(Time.local(1900, 1, 30, 0, 0, 0).to_unix_f)
    end
  end

  describe "seuser:/serole:/setype:/selevel: (SELinux context params)" do
    # Real behavior live-verified against ansible-core 2.19.4 on this
    # non-SELinux machine: all four params are silently ACCEPTED, the
    # task reports plain ok/changed per the stat result, no error, and
    # the result carries no SELinux-context keys at all - Ansible's
    # set_context_if_different opens with `if not self.selinux_enabled():
    # return changed`, a graceful no-op, and its add_path_info only adds
    # a `secontext` result key when SELinux is enabled.
    it "accepts all four params as a graceful no-op on a non-SELinux host" do
      path = tmp_path("se_nop.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {
        "path"    => path,
        "setype"  => "httpd_sys_content_t",
        "seuser"  => "unconfined_u",
        "serole"  => "object_r",
        "selevel" => "s0",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("secontext").must_equal(false)
      File.exists?(path).must_equal(true)
    end

    it "reports no error when the params ride along with an attribute change" do
      path = tmp_path("se_along.txt")
      File.write(path, "x")

      result = PluginSpecHelper.run("file", {
        "path"   => path,
        "state"  => "touch",
        "mode"   => "0600",
        "setype" => "httpd_sys_content_t",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)
    end
  end

  describe "unsafe_writes:" do
    # Ansible's file module accepts unsafe_writes: via the file-common
    # args (the Ansible module adds it with default False), but for
    # file: specifically it has no observable effect - file.py never calls
    # atomic_move (the only place unsafe_writes actually changes behavior,
    # a fallback when the atomic temp-file+rename fails). Live-verified
    # against ansible-core 2.19.4: the param is accepted silently and the
    # task behaves identically to without it. So: accept-and-track, no
    # real write-path logic - matching Ansible's own behavior for
    # this module.
    it "is accepted and has no observable effect (matching Ansible's file module)" do
      path = tmp_path("unsafe_writes.txt")
      result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "unsafe_writes" => "true"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(true)
    end

    it "leaves idempotency unchanged when given on a rerun" do
      path = tmp_path("unsafe_writes_rerun.txt")
      PluginSpecHelper.run("file", {"path" => path, "state" => "touch", "unsafe_writes" => "true"})
      result = PluginSpecHelper.run("file", {"path" => path, "unsafe_writes" => "true"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end
  end

  describe "diff-mode attribute diff payload (issue #687)" do
    # Ansible's file.py initial_diff() seeds before/after with {"path": ...}
    # and basic.py's set_mode_if_different formats both sides with Python's
    # '0%03o' (a literal "0" over a >=3-digit octal) - so a 0664 file diffs
    # as "0664", not GNU-stat's "664". Live-verified vs 2.19.11 --check
    # --diff.
    it "diffs the mode as 4-digit octal with the path present in both sides" do
      path = tmp_path("diff-mode-0664.txt")
      File.write(path, "x")
      File.chmod(path, 0o664)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0640", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"].as_h.keys.must_equal(["path", "mode"])
      result["diff"]["before"]["path"].as_s.must_equal(path)
      result["diff"]["before"]["mode"].as_s.must_equal("0664")
      result["diff"]["after"].as_h.keys.must_equal(["path", "mode"])
      result["diff"]["after"]["path"].as_s.must_equal(path)
      result["diff"]["after"]["mode"].as_s.must_equal("0640")
    end

    # A task `mode: "640"` diffs against the RESOLVED target ("0640"),
    # because basic.py parses the octal string with int(mode, 8) before
    # formatting - the raw task string never reaches the diff.
    it "diffs an unpadded task mode against the padded resolved form" do
      path = tmp_path("diff-mode-unpadded.txt")
      File.write(path, "x")
      File.chmod(path, 0o660)

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "640", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["after"]["mode"].as_s.must_equal("0640")
    end

    # basic.py's set_owner_if_different/set_group_if_different only add
    # their diff entries when the uid/gid ACTUALLY differs, and as the
    # raw numeric id (diff['before']['owner'] = orig_uid), never the
    # resolved name - a requested-but-already-correct owner:/group:
    # contributes no diff lines at all.
    it "omits owner/group entries when the requested values already match" do
      path = tmp_path("diff-mode-owner-match.txt")
      File.write(path, "x")
      File.chmod(path, 0o664)
      own_uid = File.info(path, follow_symlinks: false).owner_id
      own_gid = File.info(path, follow_symlinks: false).group_id

      result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0640", "owner" => own_uid.to_s, "group" => own_gid.to_s, "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"].as_h.keys.must_equal(["path", "mode"])
      result["diff"]["after"].as_h.keys.must_equal(["path", "mode"])
    end

    it "diffs a changed owner as the raw numeric uid, not the name" do
      path = tmp_path("diff-mode-owner-change.txt")
      File.write(path, "x")
      File.chmod(path, 0o664)
      # File::Info#owner_id/#group_id return the numeric id as a STRING
      # (st_uid.to_s), so parse it - a string-vs-int `== 0` is always
      # false and the request would never differ from the current owner.
      own_uid = File.info(path, follow_symlinks: false).owner_id.to_i
      # CI runs as root, where a requested owner "0" already matches and
      # contributes no diff at all - always request an owner that differs.
      other_uid = own_uid == 0 ? 1 : 0

      result = PluginSpecHelper.run("file", {"path" => path, "owner" => other_uid.to_s, "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["diff"]["before"]["owner"].as_i.must_equal(own_uid.to_i)
      result["diff"]["after"]["owner"].as_i.must_equal(other_uid)
      result["diff"]["before"].as_h.keys.must_equal(["path", "owner"])
    end
  end
end

# ansible-core 2.19.11's registered file result key order -
# live-verified via `{{ r | to_json }}` on registered file: tasks (the
# -v dump sorts alphabetically, so the order is only observable
# programmatically). The module's ensure_* helpers build their dict as
# path|dest, changed (, diff - only under --diff), then add_path_info
# merges uid/gid/owner/group/mode/state/size and _return_formatted
# appends failed: false. krikri emits no `failed` key on success
# results, so the pins below stop at the last stat field. The two
# order shapes that differ live: state=absent's module dict echoes
# state before add_path_info runs (a Python dict assignment keeps the
# existing key's position, so state lands BEFORE uid there), while
# every other state gets state appended after mode.
describe "file plugin result key order" do
  it "serializes a mode change on an existing file with no msg key" do
    path = tmp_path("file-order-mode-change")
    File.write(path, "x\n")

    result = PluginSpecHelper.run("file", {"path" => path, "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    # Ansible's file module carries NO msg key on any success path -
    # attribute updates included (live-verified vs 2.19.11: a mode
    # change on an existing file serializes as path, changed, the stat
    # block, failed). The old "File attributes updated" msg must stay
    # gone.
    result.as_h.has_key?("msg").must_equal(false)
    result.as_h.keys.must_equal([
      "path", "changed", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "serializes a created directory in real file's key order" do
    path = tmp_path("file-order-dir")

    result = PluginSpecHelper.run("file", {"path" => path, "state" => "directory"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "path", "changed", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    FileUtils.rm_rf(path) if path && Dir.exists?(path)
  end

  it "serializes a touched file under dest in real file's key order" do
    path = tmp_path("file-order-touch")

    result = PluginSpecHelper.run("file", {"path" => path, "state" => "touch"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "dest", "changed", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "serializes a created symbolic link in real file's key order" do
    target = tmp_path("file-order-link-target")
    File.write(target, "x")
    link = tmp_path("file-order-link")

    result = PluginSpecHelper.run("file", {"src" => target, "dest" => link, "state" => "link"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "dest", "src", "changed", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    File.delete(link) if link && File.exists?(link)
    File.delete(target) if target && File.exists?(target)
  end

  it "serializes a removed path in real file's key order" do
    path = tmp_path("file-order-absent")
    File.write(path, "x")

    result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal(["path", "changed", "state"])
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "serializes a state=absent check-mode run on an existing path with state BEFORE uid" do
    path = tmp_path("file-order-absent-check")
    File.write(path, "x")

    result = PluginSpecHelper.run("file", {"path" => path, "state" => "absent", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.keys.must_equal([
      "path", "changed", "state", "uid", "gid", "owner", "group", "mode", "size",
    ])
  ensure
    File.delete(path) if path && File.exists?(path)
  end
end
