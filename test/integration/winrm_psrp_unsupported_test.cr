require "../minitest_helper"
require "file_utils"

# ansible-core's winrm/psrp connection plugins are Windows transports this
# engine deliberately does not implement (KNOWN_MISSING.md). They used to
# be mapped onto the ssh transport, so a winrm host was dialled over ssh
# and failed with a misleading ssh error instead of naming the unsupported
# transport (issue #2881). They must now be refused with the same
# unsupported-plugin failure a resolvable Python connection plugin gets,
# before any transport - and above all before any ssh dial - happens.
#
# Real ansible-core resolves both names and then fails its own way (on a
# controller without pywinrm: "winrm or requests is not installed: No
# module named 'winrm'"), so the refusal deliberately prints krikri's own
# wording and cannot be a divergence-corpus case.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_unsupported_connection_play(connection : String, gather_facts : Bool,
                                            play_keyword : Bool = false) : {Process::Status, String, Bool}
  root = File.tempname("winrm-unsupported")
  Dir.mkdir_p(root)
  # A stand-in ssh executable: if the engine dials at all, it runs this
  # and records the attempt.
  marker = File.join(root, "ssh-dialed")
  ssh_stub = File.join(root, "ssh-stub")
  File.write(ssh_stub, "#!/bin/sh\nprintf '%s\\n' \"$@\" > #{marker}\nexit 255\n")
  File.chmod(ssh_stub, 0o755)
  File.write(File.join(root, "inv.ini"),
    "[windows]\nwindowsbox ansible_host=127.0.0.1 ansible_port=2299 ansible_ssh_executable=#{ssh_stub}\n")
  connection_lines = play_keyword ? "  connection: #{connection}\n" : ""
  connection_vars = play_keyword ? "" : "  vars:\n    ansible_connection: #{connection}\n"
  File.write(File.join(root, "pb.yml"), <<-YAML)
    - hosts: windows
      gather_facts: #{gather_facts}
    #{connection_lines}#{connection_vars}  tasks:
        - name: a task that must not run
          ansible.builtin.debug:
            msg: hi
    YAML
  captured = IO::Memory.new
  status = Process.run(BINARY, ["-i", File.join(root, "inv.ini"), "-T", "5", File.join(root, "pb.yml")],
    output: captured, error: captured)
  dialed = File.exists?(marker)
  {status, captured.to_s, dialed}
ensure
  FileUtils.rm_rf(root) if root && Dir.exists?(root)
end

private def assert_unsupported_connection(output : String, name : String) : Nil
  output.must_include("Task failed: the connection plugin '#{name}' cannot be executed by krikri-playbook", output)
  output.must_include("(Python connection plugins are not supported)", output)
  output.wont_include("was not found", output)
  output.wont_include("UNREACHABLE", output)
  output.wont_include("unreachable=1", output)
  output.wont_include("Failed to connect to the host via ssh", output)
  output.wont_include("ok: [windowsbox]", output)
end

describe "winrm/psrp are refused, never dialled over ssh (issue #2881)" do
  it "fails the task for a host pinned to ansible_connection=winrm, without dialling ssh" do
    status, output, dialed = run_unsupported_connection_play("winrm", gather_facts: false)
    status.success?.must_equal(false, output)
    assert_unsupported_connection(output, "winrm")
    output.must_include("failed=1", output)
    dialed.must_equal(false, "an ssh dial was attempted: #{output}")
  end

  it "fails Gathering Facts for ansible_connection=winrm before connecting" do
    status, output, dialed = run_unsupported_connection_play("winrm", gather_facts: true)
    status.success?.must_equal(false, output)
    output.must_include("TASK [Gathering Facts]", output)
    assert_unsupported_connection(output, "winrm")
    output.must_include("failed=1", output)
    dialed.must_equal(false, "an ssh dial was attempted: #{output}")
  end

  it "fails the play's own connection: winrm keyword without dialling ssh" do
    status, output, dialed = run_unsupported_connection_play("winrm", gather_facts: true, play_keyword: true)
    status.success?.must_equal(false, output)
    assert_unsupported_connection(output, "winrm")
    output.must_include("failed=1", output)
    dialed.must_equal(false, "an ssh dial was attempted: #{output}")
  end

  it "refuses the ansible.builtin.psrp spelling the same way" do
    status, output, dialed = run_unsupported_connection_play("ansible.builtin.psrp", gather_facts: false)
    status.success?.must_equal(false, output)
    assert_unsupported_connection(output, "ansible.builtin.psrp")
    output.must_include("failed=1", output)
    dialed.must_equal(false, "an ssh dial was attempted: #{output}")
  end
end
