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
