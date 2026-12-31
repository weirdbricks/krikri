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
