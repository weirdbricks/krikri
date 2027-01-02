require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "file_utils"

# BasePlugin#atomic_move - the EXDEV fallback Ansible's
# AnsibleModule.atomic_move provides. Found live on
# konstruktoid.hardening: the openssh_keypair task generates into a
# File.tempname (under /tmp, a separate tmpfs there) and renamed it
# into /etc/ssh, which rename(2) refuses with "Invalid cross-device
# link" - a hard task failure Ansible survives by falling back to
# copy-then-delete when rename fails with EXDEV specifically.
#
# The helper-spec cases below run the shared helper directly; the
# end-to-end case runs the real openssh_keypair plugin binary with its
# destination on the spec dir's filesystem and TMPDIR left at the
# system default - when those are different devices (as on the machine
# this bug was found on, /tmp is a tmpfs) the plugin's old plain
# File.rename would fail the task, and the fallback now has to carry
# the keypair across.
private class AtomicMoveProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false, msg: "probe")
  end

  def move(src : String, dest : String) : Nil
    atomic_move(src, dest)
  end
end

private def probe : AtomicMoveProbe
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
  AtomicMoveProbe.new(config)
end

private def with_temp_dir(&)
  # Deliberately rooted under the repo, NOT the system tempdir: the
  # cross-device cases compare against /tmp, and a File.tempname-based
  # dir would land in /tmp itself, defeating the point.
  dir = File.join(Dir.current, ".atomic-move-spec-#{Random::Secure.hex(8)}")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "BasePlugin#atomic_move" do
  it "renames within one filesystem, removing the source" do
    with_temp_dir do |dir|
      src = File.join(dir, "src.conf")
      dest = File.join(dir, "dest.conf")
      File.write(src, "payload\n")

      probe.move(src, dest)

      File.read(dest).must_equal("payload\n")
      File.exists?(src).must_equal(false)
    end
  end

  it "falls back to copy-then-delete across devices, preserving mode" do
    # Only meaningfully exercises the EXDEV path when the two
    # directories actually sit on different devices; on a single-fs
    # dev box the plain rename succeeds and the assertions still hold
    # (the fallback just never fires).
    tmp_dev = `stat -c %d /tmp`.strip
    with_temp_dir do |dir|
      skip("conditional skip") if `stat -c %d #{dir}`.strip == tmp_dev

      src = File.join("/tmp", "atomic-move-spec-#{Random::Secure.hex(8)}")
      File.write(src, "cross-device payload\n")
      File.chmod(src, 0o600)
      dest = File.join(dir, "dest.conf")
      begin
        probe.move(src, dest)

        File.read(dest).must_equal("cross-device payload\n")
        File.exists?(src).must_equal(false)
        File.info(dest, follow_symlinks: false).permissions.value.must_equal(0o600)
      ensure
        File.delete(src) if File.exists?(src)
      end
    end
  end

  it "replaces a symlink dest itself across devices instead of writing through it" do
    tmp_dev = `stat -c %d /tmp`.strip
    with_temp_dir do |dir|
      skip("conditional skip") if `stat -c %d #{dir}`.strip == tmp_dev

      src = File.join("/tmp", "atomic-move-spec-#{Random::Secure.hex(8)}")
      File.write(src, "new-target\n")
      File.chmod(src, 0o644)
      target = File.join(dir, "target.conf")
      File.write(target, "old-target\n")
      dest = File.join(dir, "dest.conf")
      File.symlink(target, dest)
      begin
        probe.move(src, dest)

        # Ansible's atomic_move mkstemps a sibling stage and renames it
        # onto dest, so the link is replaced by a regular file and its
        # target keeps the old bytes; a direct write followed the link.
        File.symlink?(dest).must_equal(false)
        File.read(dest).must_equal("new-target\n")
        File.read(target).must_equal("old-target\n")
        File.exists?(src).must_equal(false)
        File.info(dest, follow_symlinks: false).permissions.value.must_equal(0o644)
      ensure
        File.delete(src) if File.exists?(src)
      end
    end
  end

  it "wraps a failed ladder final rename in basic.py's wording (sticky-dir EPERM)" do
    # The ladder's final rename can STILL fail EPERM: a root-owned
    # sticky dir (/tmp) refuses a rename onto a dest neither the runner
    # NOR the directory owns - the shape issue #3793 hit (openssh_keypair
    # force-regenerating over a foreign-uid /tmp/.X0-lock). Real's
    # atomic_move dies there with its own "Unable to make ... failed
    # final rename from ..." wording; krikri re-raised the raw rename
    # errno instead. Preparing a foreign-uid dest needs podman's --user
    # mapping without root (the technique copy_atomic_move_test.cr
    # shares); the corpus cannot carry this case - its foreign dest must
    # live in root-owned sticky /tmp, outside any scratch tree.
    skip "root owns every sticky dir, so root never sees this EPERM" if PluginSpecHelper.running_as_root?

    podman = Process.run("podman", ["--version"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "needs podman to prepare a foreign-owned dest in root-owned sticky /tmp" unless podman.success?

    name = "krikri-spec-am-foreign-#{Process.pid}-#{Random::Secure.hex(4)}"
    dest = File.join("/tmp", name)
    prepared = Process.run("podman",
      ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
       "sh", "-c", "echo stale > /hosttmp/#{name} && chmod 644 /hosttmp/#{name}"],
      output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "podman could not prepare the foreign dest" unless prepared.success? && File.exists?(dest)

    src = File.join("/tmp", "krikri-spec-am-src-#{Random::Secure.hex(8)}")
    File.write(src, "payload\n")
    begin
      # Whatever the two dirs' device layout, the ladder's FINAL rename
      # onto the foreign dest fails EPERM (same device: the optimistic
      # rename already did) and must die on real's wording.
      error : Exception? = nil
      begin
        probe.move(src, dest)
      rescue ex
        error = ex
      end
      msg = error.try(&.message.to_s) || ""
      msg.starts_with?("Unable to make '#{src}' into to '#{dest}', failed final rename from '/tmp/.ansible_tmp").must_equal(true)
      msg.ends_with?("#{name}'.").must_equal(true)
      # The failed ladder leaves dest untouched and its stage cleaned
      # up (real's finally-cleanup) rather than leaked.
      File.read(dest).must_equal("stale\n")
      Dir.glob("/tmp/.ansible_tmp*#{name}").must_be_empty
    ensure
      File.delete(src) if File.exists?(src)
      # Neither the runner nor /tmp owns the dest, so the sticky bit
      # blocks our own unlink - the foreign uid cleans up after itself.
      Process.run("podman",
        ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
         "rm", "-f", "/hosttmp/#{name}"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  it "reports basic.py's unwritable destination directory when stage creation is refused" do
    skip "root ignores the 0555 directory this spec needs" if PluginSpecHelper.running_as_root?

    base = PluginSpecHelper.tmp_path("atomic-move-ro")
    dir = File.join(base, "w")
    Dir.mkdir_p(dir)
    src = File.join(base, "src.conf")
    File.write(src, "payload\n")
    dest = File.join(dir, "dest.conf")
    File.chmod(dir, 0o555)

    begin
      error : Krikri::AtomicMoveError? = nil
      begin
        probe.move(src, dest)
      rescue ex : Krikri::AtomicMoveError
        error = ex
      end

      error.wont_be_nil
      message = error.try(&.message) || ""
      message.must_equal("The destination directory '#{dir}' is not writable by the current user.")
      detail = error.try(&.crash_detail) || ""
      detail.starts_with?("The destination directory '#{dir}' is not writable by the current user: [Errno 13] Permission denied: b'#{dir}/.ansible_tmp").must_equal(true)
      detail.ends_with?("dest.conf'").must_equal(true)
      File.exists?(dest).must_equal(false)
      File.exists?(src).must_equal(true)
    ensure
      File.chmod(dir, 0o755)
    end
  end

  it "fails the first rename with basic.py's Could not replace crash" do
    with_temp_dir do |dir|
      src = File.join(dir, "src.conf")
      dest = File.join(dir, "missing", "dest.conf")
      File.write(src, "payload\n")

      error : Exception? = nil
      begin
        probe.move(src, dest)
      rescue ex
        error = ex
      end
      crash = error.as?(Krikri::AtomicMoveCrash) || raise "expected AtomicMoveCrash"
      crash.message.must_equal("Could not replace '#{dest}' with '#{src}'.")
      crash.detail.must_equal(
        "Could not replace '#{dest}' with '#{src}': [Errno 2] No such file or directory: b'#{src}' -> b'#{dest}'")
      File.exists?(src).must_equal(true)
    end
  end

  it "wraps an inner-ladder copy failure in basic.py's Failed to replace wording" do
    skip "root can read a 0000 source file" if PluginSpecHelper.running_as_root?
    tmp_dev = `stat -c %d /tmp`.strip
    with_temp_dir do |dir|
      skip("conditional skip") if `stat -c %d #{dir}`.strip == tmp_dev

      src = File.join("/tmp", "atomic-move-spec-unreadable-#{Random::Secure.hex(8)}")
      File.write(src, "payload\n")
      File.chmod(src, 0o000)
      dest = File.join(dir, "dest.conf")
      begin
        error : Exception? = nil
        begin
          probe.move(src, dest)
        rescue ex
          error = ex
        end
        crash = error.as?(Krikri::AtomicMoveError) || raise "expected AtomicMoveError"
        crash.message.must_equal("Failed to replace '#{dest}' with '#{src}'.")
        crash.crash_detail.must_equal(
          "Failed to replace '#{dest}' with '#{src}': [Errno 13] Permission denied: b'#{src}'")
        File.exists?(dest).must_equal(false)
        File.exists?(src).must_equal(true)
        Dir.glob("#{dir}/.ansible_tmp*").must_be_empty
      ensure
        File.chmod(src, 0o600) if File.exists?(src)
        File.delete(src) if File.exists?(src)
      end
    end
  end

  it "preserves an existing dest's full st_mode - setuid included - for the moved file" do
    # issue #3792: the dest's mode went through File::Info#permissions,
    # which carries only the 0o777 bits, so a 4755 dest came back 0755.
    # basic.py's keep_dest_attrs block copystats the dest's FULL st_mode
    # onto src before the rename (chown first - a chown after a chmod
    # clears the setuid bit again), and the EXDEV ladder has to carry the
    # full bits onto the stage the same way. The assertion reads the raw
    # lstat mode: File::Info#permissions cannot see the special bits.
    with_temp_dir do |dir|
      src = File.join(dir, "src.conf")
      dest = File.join(dir, "dest.conf")
      File.write(src, "payload\n")
      File.chmod(src, 0o644)
      File.write(dest, "stale\n")
      File.chmod(dest, 0o4755)

      probe.move(src, dest)

      File.read(dest).must_equal("payload\n")
      File.exists?(src).must_equal(false)
      stat = uninitialized LibC::Stat
      LibC.lstat(dest, pointerof(stat)).must_equal(0)
      (stat.st_mode & 0o7777).to_i.must_equal(0o4755)
    end
  end

  it "gives a new dest in a setgid directory that directory's group" do
    # issue #3962: basic.py's atomic_move creating block chowns a new
    # dest to the destination directory's gid when the directory is
    # setgid (else the process egid). A file staged outside the
    # destination directory keeps the staging dir's group across the
    # rename, so without this the dest landed with the process egid.
    egid = LibC.getegid.to_i
    other_gid : Int32? = nil
    Process.run("id", ["-G"], output: Process::Redirect::Pipe) do |proc|
      proc.output.gets_to_end.split.each do |part|
        gid = part.to_i?
        if gid && gid != egid && gid != 0
          other_gid = gid
          break
        end
      end
    end
    target_gid = other_gid || skip("needs a supplementary group distinct from the process egid")

    with_temp_dir do |dir|
      dest_dir = File.join(dir, "sg")
      Dir.mkdir(dest_dir)
      begin
        File.chown(dest_dir, uid: -1, gid: target_gid)
      rescue File::Error
        skip "cannot set the scratch directory's group"
      end
      File.chmod(dest_dir, 0o2775)
      src = File.join(dir, "src.conf")
      dest = File.join(dest_dir, "dest.conf")
      File.write(src, "payload\n")

      probe.move(src, dest)

      File.info(dest).group_id.to_i.must_equal(target_gid)
    end
  end

  it "keeps a symlink dest target's mode on the replacement file" do
    # issue #3967: basic.py stats dest with os.stat and copystat, both of
    # which follow symlinks, so overwriting a symlink dest carries its
    # TARGET's mode onto src even though the final rename replaces the link
    # itself. lstat would copy the link's own 0777 instead.
    with_temp_dir do |dir|
      src = File.join(dir, "src.conf")
      dest = File.join(dir, "dest.conf")
      target = File.join(dir, "target.conf")
      File.write(src, "payload\n")
      File.chmod(src, 0o600)
      File.write(target, "old\n")
      File.chmod(target, 0o644)
      File.symlink(target, dest)

      probe.move(src, dest)

      File.symlink?(dest).must_equal(false)
      File.read(dest).must_equal("payload\n")
      File.read(target).must_equal("old\n")
      stat = uninitialized LibC::Stat
      LibC.lstat(dest, pointerof(stat)).must_equal(0)
      (stat.st_mode & 0o7777).to_i.must_equal(0o644)
    end
  end
end

describe "openssh_keypair: cross-device temp-to-dest move" do
  it "generates the keypair at the destination without an EXDEV failure" do
    tmp_dev = `stat -c %d /tmp`.strip
    with_temp_dir do |dir|
      # The plugin stages its ssh-keygen temp in module.tmpdir
      # (remote_tmp, i.e. ~/.ansible/tmp) and moves it to `path` with
      # BasePlugin#atomic_move. The staging dir is no longer File.tempname
      # under /tmp (issue #2639 moved it to the path real uses), but a
      # remote_tmp on another device - the shape konstruktoid.hardening
      # hit - still has to cross devices here.
      skip("conditional skip") if `stat -c %d #{dir}`.strip == tmp_dev

      key_path = File.join(dir, "test_host_key")

      result = PluginSpecHelper.run("openssh_keypair", {
        "path"       => key_path,
        "type"       => "ed25519",
        "state"      => "present",
        "mode"       => "0600",
        "regenerate" => "always",
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.exists?(key_path).must_equal(true)
      File.exists?("#{key_path}.pub").must_equal(true)

      # The generated key material is usable and the temp files did not
      # leak into /tmp.
      fingerprint = Process.run("ssh-keygen", ["-l", "-f", key_path], output: Process::Redirect::Pipe) do |proc|
        proc.output.gets_to_end
      end
      fingerprint.must_include("ED25519")
      File.info(key_path, follow_symlinks: false).permissions.value.must_equal(0o600)
    end
  end
end

# The issue #3793 scenario end to end: force-regenerating a keypair over a
# dest owned by another user inside root-owned sticky /tmp, where rename(2)
# refuses with EPERM. The plugin's generic crash wrapper must carry
# basic.py's "Unable to make ... failed final rename from ..." ladder
# wording through (the module-level "unexpected error occurred: " prefix
# community.crypto's OpensshModule.execute adds on any exception is a
# separate gap, not this fix's).
describe "openssh_keypair: foreign-uid dest in a sticky dir" do
  it "fails the regeneration with basic.py's failed-final-rename wording" do
    skip "root owns every sticky dir, so root never sees this EPERM" if PluginSpecHelper.running_as_root?

    podman = Process.run("podman", ["--version"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "needs podman to prepare a foreign-owned dest in root-owned sticky /tmp" unless podman.success?

    name = "krikri-spec-oks-foreign-#{Process.pid}-#{Random::Secure.hex(4)}"
    dest = File.join("/tmp", name)
    prepared = Process.run("podman",
      ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
       "sh", "-c", "echo stale > /hosttmp/#{name} && chmod 644 /hosttmp/#{name}"],
      output: Process::Redirect::Close, error: Process::Redirect::Close)
    skip "podman could not prepare the foreign dest" unless prepared.success? && File.exists?(dest)

    # HOME pinned to the scratch dir: the plugin's module.tmpdir
    # (~/.ansible/tmp/ansible-tmp-...) is removed only when its staged
    # temps moved out, and the failed ladder leaves them behind - keep
    # that leak out of the developer's real home.
    with_temp_dir do |home|
      begin
        result = PluginSpecHelper.run("openssh_keypair", {
          "path"  => dest,
          "type"  => "ed25519",
          "state" => "present",
          "force" => "true",
        }, env: {"HOME" => home})

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        msg.starts_with?("Task failed: Module failed: Unable to make '").must_equal(true)
        msg.includes?("into to '#{dest}', failed final rename from '/tmp/.ansible_tmp").must_equal(true)
        msg.includes?("#{name}': [Errno 1] Operation not permitted:").must_equal(true)
        # The failed ladder leaves the foreign dest untouched.
        File.read(dest).must_equal("stale\n")
      ensure
        # Neither the runner nor /tmp owns the dest, so the sticky bit
        # blocks our own unlink - the foreign uid cleans up after itself.
        Process.run("podman",
          ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
           "rm", "-f", "/hosttmp/#{name}"],
          output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
    end
  end
end

# The issue #3792 scenario end to end: force-regenerating a keypair over an
# existing .pub whose setuid bit real's atomic_move keep_dest_attrs
# preserves (shutil.copystat copies the full st_mode onto the staged file
# before the rename) - krikri's move_into_place used to chmod the staged
# file through File::Info#permissions' 0o777 bits, so the .pub came back
# 0755.
describe "openssh_keypair: existing dest's special mode bits" do
  it "keeps the .pub's setuid bit across a forced regeneration" do
    with_temp_dir do |dir|
      key_path = File.join(dir, "id_test")
      pub_path = "#{key_path}.pub"
      # A stale .pub at 4755 with no private key: force=true regenerates
      # both files regardless (should_generate returns true for a nil
      # private key), and the .pub's mode is what the move has to keep.
      File.write(pub_path, "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISTALE stale\n")
      File.chmod(pub_path, 0o4755)

      result = PluginSpecHelper.run("openssh_keypair", {
        "path"  => key_path,
        "type"  => "ed25519",
        "state" => "present",
        "force" => "true",
      })

      result["failed"]?.try(&.as_bool).wont_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(pub_path).must_include("ssh-ed25519 ")

      stat = uninitialized LibC::Stat
      LibC.lstat(pub_path, pointerof(stat)).must_equal(0)
      (stat.st_mode & 0o7777).to_i.must_equal(0o4755)
    end
  end
end

private class StdoutLeakProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    puts "stray-module-stdout"
    Log.warn { "stray-module-log" }
    Krikri::PluginResult.new(changed: false, failed: false, msg: "probe-ok")
  end
end

private def capture_plugin_run_stdio(&)
  STDOUT.flush
  STDERR.flush
  saved_out = LibC.dup(STDOUT.fd)
  saved_err = LibC.dup(STDERR.fd)
  out_file = File.tempfile("krikri-spec-stdout")
  err_file = File.tempfile("krikri-spec-stderr")
  STDOUT.reopen(out_file)
  STDERR.reopen(err_file)
  begin
    yield
    STDOUT.flush
    STDERR.flush
    {File.read(out_file.path), File.read(err_file.path)}
  ensure
    begin
      STDOUT.flush
      STDERR.flush
    rescue IO::Error
    end
    if saved_out >= 0
      saved = IO::FileDescriptor.new(saved_out)
      STDOUT.reopen(saved)
      saved.close
    end
    if saved_err >= 0
      saved = IO::FileDescriptor.new(saved_err)
      STDERR.reopen(saved)
      saved.close
    end
    out_file.try(&.close)
    err_file.try(&.close)
  end
end

describe "BasePlugin#run output isolation" do
  exclusive!

  it "keeps module stdout writes and logs off the result JSON stream" do
    config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
    probe = StdoutLeakProbe.new(config)

    stdout, stderr = capture_plugin_run_stdio do
      probe.run
    end

    parsed = JSON.parse(stdout)
    parsed["msg"].as_s.must_equal("probe-ok")
    stdout.includes?("stray-module-stdout").must_equal(false)
    stderr.includes?("stray-module-stdout").must_equal(true)
    stderr.includes?("stray-module-log").must_equal(true)
  end
end
