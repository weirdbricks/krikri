require "../minitest_helper"
require "../../src/krikri/child_signal_defaults"

# Regression coverage for src/krikri/child_signal_defaults.cr: a command
# child must start with SIGPIPE at its default disposition (Ansible's
# subprocess.Popen restore_signals=True), like `yes | head -n 1` under
# ansible-playbook, instead of inheriting Crystal's ignored SIGPIPE.
describe "Spawned command child signal defaults" do
  it "lets a broken-pipe writer die silently on SIGPIPE" do
    output = IO::Memory.new
    error = IO::Memory.new

    status = Process.run("/bin/sh", ["-c", "yes | head -n 1"],
      output: output, error: error)

    status.success?.must_equal(true)
    output.to_s.must_equal("y\n")
    error.to_s.must_equal("")
  end

  it "reports a pipefail pipeline as signal 13 (141) with empty stderr" do
    output = IO::Memory.new
    error = IO::Memory.new

    status = Process.run("/bin/bash", ["-c", "set -o pipefail; yes | head -n 1"],
      output: output, error: error)

    status.normal_exit?.must_equal(true)
    status.exit_code.must_equal(141)
    output.to_s.must_equal("y\n")
    error.to_s.must_equal("")
  end
end
