require "../minitest_helper"

# Issue #2880: ansible_ssh_retries / ANSIBLE_SSH_RETRIES was not implemented -
# krikri dialled ssh once and booked the host UNREACHABLE, where real
# ansible's ssh plugin wraps every exec and file transfer in _ssh_retry
# (plugins/connection/ssh.py) and makes `reconnection_retries + 1` attempts
# at the transport, narrating each retried failure at display.vv (-vv and
# above) after a 2**attempt - 1 second pause, capped at 30.
#
# No live ssh target exists here, so the wrapper named by
# ansible_ssh_executable counts its own invocations: one transport operation
# must spawn it exactly 1 + retries times. A live-less stub is also why this
# is a plain regression test rather than a divergence-corpus case: the corpus
# compares a whole transcript against real ansible, and a stub that only
# fails can never put the retry COUNT into that transcript (real prints
# nothing per attempt at default verbosity - the narration is display.vv -
# and the recap is identical with and without retries), while a stub that
# eventually succeeds cannot stand in for krikri's remote dispatch at all,
# because krikri lists and stages its plugin binaries over the same
# ssh/scp transport and a JSON-printing fake sshd would have to emulate it.
private SSH_RETRY_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private SSH_RETRY_BINARY       = File.join(SSH_RETRY_PROJECT_ROOT, "bin", "krikri-playbook")
private SSH_RETRY_WORDING      = "ssh: connect to host 192.0.2.1 port 22: Connection refused"
private SSH_RETRY_PLAYBOOK     = <<-YAML
  - hosts: all
    gather_facts: false
    tasks:
      - ping:
  YAML

# Writes the counting ssh wrapper and an inventory naming it, and returns the
# inventory path. *retries* nil leaves ansible_ssh_retries unset, so the
# option's own 0 default applies. The host address is TEST-NET-1: nothing may
# dial it, the wrapper is what runs.
private def ssh_retry_fixture(dir : String, retries : Int32?) : String
  wrapper = File.join(dir, "ssh-wrapper")
  log = File.join(dir, "calls.log")
  File.write(wrapper, <<-SH)
    #!/bin/sh
    printf '%s\\n' "$*" >> #{log}
    echo "#{SSH_RETRY_WORDING}" >&2
    exit 255
    SH
  File.chmod(wrapper, 0o755)

  retries_var = retries ? " ansible_ssh_retries=#{retries}" : ""
  inventory = File.join(dir, "inv.ini")
  File.write(inventory,
    "target ansible_connection=ssh ansible_host=192.0.2.1 ansible_user=root " \
    "ansible_ssh_executable=#{wrapper} ansible_ssh_common_args='-o ConnectTimeout=1'#{retries_var}\n")
  inventory
end

# Every distinct transport argv the wrapper was spawned with, counted. One
# operation's retries re-run the identical argv, so a working retry loop
# shows 1 + retries for every key.
private def ssh_retry_calls(log : String) : Hash(String, Int32)
  tally = Hash(String, Int32).new(0)
  File.each_line(log) { |line| tally[line] += 1 } if File.exists?(log)
  tally
end

# Runs the playbook against a fresh fixture and returns the transcript, the
# exit code and the per-argv spawn counts.
private def ssh_retry_run(base : String, name : String, retries : Int32?,
                          flags : Array(String) = [] of String) : {String, Int32, Hash(String, Int32)}
  dir = File.join(base, name)
  Dir.mkdir_p(dir)
  inventory = ssh_retry_fixture(dir, retries)
  playbook = File.join(dir, "pb.yml")
  File.write(playbook, SSH_RETRY_PLAYBOOK)
  output = IO::Memory.new
  status = Process.run(SSH_RETRY_BINARY, ["-i", inventory] + flags + [playbook],
    output: output, error: output, chdir: dir)
  {output.to_s, status.exit_code, ssh_retry_calls(File.join(dir, "calls.log"))}
end

describe "ansible_ssh_retries (issue #2880)" do
  it "retries every failed transport 1 + retries times before booking UNREACHABLE" do
    base = PluginSpecHelper.tmp_path("ssh-retries-count-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(base)

    plain_text, plain_exit, plain_calls = ssh_retry_run(base, "plain", nil)
    retried_text, retried_exit, retried_calls = ssh_retry_run(base, "retried", 2)

    plain_exit.must_equal(4, plain_text)
    retried_exit.must_equal(4, retried_text)
    plain_calls.empty?.must_equal(false, "the wrapper never ran: #{plain_text}")
    retried_calls.values.sum.must_equal(plain_calls.values.sum * 3)
    # Every distinct transport (the plugin listing probe, the staging
    # transfer, the module exec) is retried, not just one of them.
    retried_calls.values.uniq!.must_equal([3])
    # The retry narration is display.vv, so a default-verbosity run must not
    # show it - only the final UNREACHABLE.
    plain_text.includes?("ssh_retry:").must_equal(false, plain_text)
    retried_text.includes?("ssh_retry:").must_equal(false, retried_text)
    retried_text.includes?(SSH_RETRY_WORDING).must_equal(true, retried_text)
  end

  it "narrates each retry at -vv with real's ssh_retry line" do
    base = PluginSpecHelper.tmp_path("ssh-retries-narration-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(base)

    text, exit_code, calls = ssh_retry_run(base, "narrated", 1, ["-vv"])

    exit_code.must_equal(4, text)
    calls.values.uniq!.must_equal([2])
    text.includes?("<192.0.2.1> ssh_retry: attempt: 1, ssh return code is 255. cmd ([b'").must_equal(true, text)
    text.includes?("...), pausing for 0 seconds").must_equal(true, text)
    # One retry means no second narration line.
    text.includes?("ssh_retry: attempt: 2").must_equal(false, text)
  end
end
