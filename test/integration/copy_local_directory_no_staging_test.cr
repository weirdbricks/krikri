require "../minitest_helper"

# Issue #2827: `copy:` with a directory `src:` staged the tree with
# `scp -r` to `<user>@<host>:<scratch>` even when the play ran with
# `connection: local` (and under `--check`). Real ansible's copy action
# only transfers through the connection plugin for a remote target; on a
# local connection the copy module already runs on the controller, so
# `src:` is read in place. The pre-fix behavior hung until the run
# deadline on a host whose localhost:22 accepted TCP but never completed
# a handshake.
#
# The sentinel below is named through `ansible_ssh_executable`, which the
# staging path passes to scp as its `-S` binary. A local directory copy
# must never spawn it, in a normal run or under --check. (The corpus case
# 2827-copy-local-staging pins the same behavior through real ansible's
# transcript; this spec pins the transport decision deterministically,
# independent of whether a local sshd happens to answer.)
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def write_local_directory_copy_playbook(path : String, sentinel : String,
                                                src : String, dest : String, check_mode : Bool) : Nil
  lines = [
    "- hosts: localhost",
    "  connection: local",
    "  gather_facts: false",
    "  vars:",
    %(    ansible_ssh_executable: "#{sentinel}"),
    "  tasks:",
    "    - name: copy a directory locally",
    "      ansible.builtin.copy:",
    %(        src: "#{src}/"),
    %(        dest: "#{dest}/"),
  ]
  lines << "      check_mode: true" if check_mode
  File.write(path, lines.join('\n') + "\n")
end

private def run_local_directory_copy(check_mode : Bool) : {String, String, String}
  dir = PluginSpecHelper.tmp_path(check_mode ? "issue-2827-check" : "issue-2827-run")
  FileUtils.mkdir_p(File.join(dir, "src", "sub"))
  File.write(File.join(dir, "src", "a.txt"), "a\n")
  File.write(File.join(dir, "src", "sub", "b.txt"), "b\n")

  marker = File.join(dir, "ssh-invoked")
  sentinel = File.join(dir, "ssh-sentinel")
  File.write(sentinel, "#!/bin/sh\ntouch #{marker}\nexit 1\n")
  File.chmod(sentinel, 0o755)

  dest = File.join(dir, "dest")
  playbook = File.join(dir, "play.yml")
  write_local_directory_copy_playbook(playbook, sentinel, File.join(dir, "src"), dest, check_mode)

  captured = IO::Memory.new
  status = Process.run(BINARY, [playbook], output: captured, error: captured, env: ENV.to_h)
  status.exit_code.must_equal(0)
  output = captured.to_s
  {dir, output, marker}
end

describe "copy local directory staging (issue #2827)" do
  it "does not spawn ssh/scp for a connection: local directory copy" do
    dir, output, marker = run_local_directory_copy(check_mode: false)
    output.must_include("changed: [localhost]")
    File.exists?(marker).must_equal(false)
    File.read(File.join(dir, "dest", "a.txt")).must_equal("a\n")
    File.read(File.join(dir, "dest", "sub", "b.txt")).must_equal("b\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "does not stage a directory copy under --check" do
    dir, output, marker = run_local_directory_copy(check_mode: true)
    output.must_include("changed: [localhost]")
    File.exists?(marker).must_equal(false)
    File.exists?(File.join(dir, "dest")).must_equal(false)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
