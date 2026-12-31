require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# Issue #3795: a remote staging/tmpdir-creation failure is a FAILED command
# on a reachable host, never an ssh transport failure - the message must be
# ansible's tmpdir-creation shape (ActionBase._make_tmp_path's wording),
# quoting the command the target actually ran and its exit status.
describe "SSHManager::RemoteStagingFailureError" do
  it "is not classified as an ssh transport failure" do
    ex = Krikri::SSHManager::RemoteStagingFailureError.new("( umask 77 && mkdir -p x )", 1)
    Krikri::SSHManager.connection_level_exception?(ex).must_equal(false)
    Krikri::SSHManager::RemoteStagingFailureError.staging_failure_text?(ex.message.to_s).must_equal(true)
  end

  it "composes ansible's tmpdir-creation wording with the command and its exit status" do
    command = %q[( umask 77 && mkdir -p "` echo ~k3795/.ansible/tmp `"&& mkdir "` echo ~k3795/.ansible/tmp/ansible-tmp-1.2-3-4 `" && echo ansible-tmp-1.2-3-4="` echo ~k3795/.ansible/tmp/ansible-tmp-1.2-3-4 `" )]
    ex = Krikri::SSHManager::RemoteStagingFailureError.new(command, 1)
    ex.message.must_equal(
      "Failed to create temporary directory. " \
      "In some cases, you may have been able to authenticate and did not have permissions on the target directory. " \
      "Consider changing the remote tmp path in ansible.cfg to a path rooted in \"/tmp\", for more error information use -vvv. " \
      "Failed command was: #{command}, exited with result 1"
    )
  end

  it "reports the command's own exit status, not a hardcoded one" do
    ex = Krikri::SSHManager::RemoteStagingFailureError.new("mkdir -p x", 2)
    ex.message.to_s.ends_with?("Failed command was: mkdir -p x, exited with result 2").must_equal(true)
  end
end

# Issue #3856: the upload path's tmpdir probe books ansible-core 2.21.6
# ActionBase._make_tmp_path's own error handling for the failed command,
# VERBATIM - the rc==5 / rc==255-over-ssh / ENOSPC branches, the default
# tmpdir-creation wording, and the stdout/stderr appends - instead of
# re-wrapping every failure in the tmpdir-creation shape.
RSFE_3856 = Krikri::SSHManager::RemoteStagingFailureError

describe "SSHManager::RemoteStagingFailureError _make_tmp_path output" do
  it "books rc 5 as ansible's Authentication failure." do
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 5, "", "", true, 0).must_equal("Authentication failure.")
  end

  it "appends a nonempty stdout to any branch's output" do
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 5, "remote staging banner\n", "err\n", true, 0)
      .must_equal("Authentication failure., stdout output: remote staging banner\n")
  end

  it "books rc 255 over ssh as the unknown-error wording at default verbosity" do
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 255, "", "Traceback (most recent call last):\n", true, 0).must_equal(
      "SSH encountered an unknown error during the connection. " \
      "We recommend you re-run the command using -vvvv, which will enable SSH debugging output to help diagnose the issue"
    )
  end

  it "embeds stdout and stderr in the rc 255 wording above verbosity 3, then appends both" do
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 255, "out\n", "err\n", true, 4).must_equal(
      "SSH encountered an unknown error. The output was:\nout\nerr\n, stdout output: out\n, stderr output: err\n"
    )
  end

  it "skips the rc 255 ssh wording for a non-ssh transport" do
    # ansible gates the rc==255 branch on `transport in ('ssh',)`; an SSM
    # connection's 255 falls through to the ENOSPC/default branches.
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 255, "", "", false, 0)
      .starts_with?("Failed to create temporary directory. ").must_equal(true)
  end

  it "books ENOSPC as the remote stderr verbatim, not the tmpdir wording" do
    RSFE_3856.ansible_tmpdir_output("mkdir -p x", 1, "", "mkdir: cannot create directory: No space left on device\n", true, 0)
      .must_equal("mkdir: cannot create directory: No space left on device\n")
  end

  it "books any other nonzero exit with the default tmpdir wording" do
    command = "mkdir -p x"
    RSFE_3856.ansible_tmpdir_output(command, 1, "", "Read-only file system\n", true, 0).must_equal(
      "Failed to create temporary directory. " \
      "In some cases, you may have been able to authenticate and did not have permissions on the target directory. " \
      "Consider changing the remote tmp path in ansible.cfg to a path rooted in \"/tmp\", for more error information use -vvv. " \
      "Failed command was: #{command}, exited with result 1"
    )
  end

  it "carries the verbatim output as the error's message, unwrapped" do
    ex = RSFE_3856.ansible_tmpdir_failure("mkdir -p x", 5, "banner\n", "", true, 0)
    ex.message.must_equal("Authentication failure., stdout output: banner\n")
  end

  it "classifies every branch's output as a staging failure, not a transport error" do
    [
      RSFE_3856.ansible_tmpdir_output("mkdir -p x", 5, "", "", true, 0),
      RSFE_3856.ansible_tmpdir_output("mkdir -p x", 255, "", "", true, 0),
      RSFE_3856.ansible_tmpdir_output("mkdir -p x", 1, "", "mkdir: cannot create directory: No space left on device\n", true, 0),
      RSFE_3856.ansible_tmpdir_output("mkdir -p x", 1, "", "Read-only file system\n", true, 0),
    ].each do |output|
      RSFE_3856.staging_failure_text?(output).must_equal(true)
      Krikri::SSHManager.connection_level_exception?(RSFE_3856.new(output, :verbatim)).must_equal(false)
    end
  end

  it "does not classify a transport error as a staging failure" do
    RSFE_3856.staging_failure_text?("ssh: connect to host 127.0.0.1 port 22: Connection refused").must_equal(false)
  end
end
