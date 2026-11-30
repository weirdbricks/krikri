require "../minitest_helper"

require "socket"

# Issue #2122 (pacifica.ansible_pacifica, split off #2115).
#
# The dnf4 module (dnf.py) probes for an interpreter that can import the
# python-dnf bindings in DnfModule.__init__: `sys.executable` first, then
# /usr/libexec/platform-python, /usr/bin/python3 and /usr/bin/python. That
# probe does not capture its subprocess's stderr, so every failing candidate
# leaves a Python traceback on the MODULE's own stderr - and async_wrapper
# folds a module's stderr into the async job file
# (`if stderr: result['stderr'] = stderr`), which is why real's ASYNC dnf
# result carries tracebacks that a sync run drops with the rest of the
# module's stderr.
#
# The round's only remaining difference was exactly that field: on a Rocky 9
# host ansible discovered /usr/bin/python3.12 (no python-dnf), the probe's
# traceback leaked into the result's stderr, and krikri's dnf plugin - which
# shells out to the dnf CLI and never probed - reported "".
#
# A fake ansible_python_interpreter stands in for that discovered python so
# the recorded probe text does not depend on the spec host's own pythons:
# the first candidate always fails with a known line, which is what has to
# show up in the async result (later candidates differ per host and nothing
# here asserts on them).
#
# The remote case matters as much as the local one: krikri's remote async
# worker hands the module a stderr file of its own (a shell script cannot
# fold the stream into the job's JSON), so the controller has to merge that
# sidecar on the finished read - without it the module's text landed in the
# result stream and the job came back as "Timeout exceeded".
private DNF_PROBE_SHIM_LINE = "fake interpreter cannot import dnf"

private DNF_PROBE_SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private DNF_PROBE_SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private DNF_PROBE_SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private DNF_PROBE_SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private def dnf_probe_sshd_reachable? : Bool
  return false unless File.exists?(DNF_PROBE_SSHD_KEY)
  TCPSocket.new(DNF_PROBE_SSHD_HOST, DNF_PROBE_SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

private def dnf_probe_failing_shim(dir : String) : String
  path = File.join(dir, "failing-python")
  File.write(path, "#!/bin/sh\necho '#{DNF_PROBE_SHIM_LINE}' >&2\nexit 1\n")
  File.chmod(path, 0o755)
  path
end

private def dnf_probe_playbook(dir : String, host : String, shim : String) : String
  path = File.join(dir, "dnf-async-probe.yml")
  File.write(path, <<-YAML)
    - hosts: #{host}
      gather_facts: false
      tasks:
        - name: an async dnf task
          ansible.builtin.dnf:
            name: foo
            state: present
            use_backend: dnf4
          vars:
            ansible_python_interpreter: #{shim}
          async: 60
          poll: 1
          register: dnf_result
          ignore_errors: true

        - name: show the registered result
          ansible.builtin.debug:
            var: dnf_result
    YAML
  path
end

private def dnf_probe_run(dir : String, inventory : String, playbook : String) : String
  output = IO::Memory.new
  status = Process.run(File.join(File.expand_path("../..", __DIR__), "bin", "krikri-playbook"),
    ["-i", inventory, playbook], output: output, error: output, env: {"HOME" => File.join(dir, "home")})
  status.success?.must_equal(true, output.to_s)
  output.to_s
end

describe "async dnf python-dnf probe stderr" do
  it "carries the module's own probe stderr into the local async result" do
    dir = PluginSpecHelper.tmp_path("dnf-async-probe")
    Dir.mkdir_p(File.join(dir, "home"))
    shim = dnf_probe_failing_shim(dir)
    playbook = dnf_probe_playbook(dir, "localhost", shim)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "[local]\nlocalhost ansible_connection=local\n")

    transcript = dnf_probe_run(dir, inventory, playbook)

    # The stderr value is the module process's raw stream, so the shim's line
    # and the newline separating it from the next candidate survive into the
    # fatal line's JSON-escaped form.
    transcript.must_include(%Q("stderr": "#{DNF_PROBE_SHIM_LINE}\\n))
    # ... and stderr_lines derives from Python's str.splitlines() over that
    # same text, not a Crystal newline split (PluginHelpers::AnsibleSplitlines).
    transcript.must_include(%Q("stderr_lines": ["#{DNF_PROBE_SHIM_LINE}"))
  end

  it "carries it through the remote worker's stderr sidecar" do
    skip "no reachable test sshd (see task_timeout_ssh_loop_test.cr's header)" unless dnf_probe_sshd_reachable?

    dir = PluginSpecHelper.tmp_path("dnf-async-probe-ssh")
    Dir.mkdir_p(File.join(dir, "home"))
    shim = dnf_probe_failing_shim(dir)
    playbook = dnf_probe_playbook(dir, "target", shim)
    inventory = File.join(dir, "inventory.ini")
    # IdentitiesOnly=yes keeps a desktop session's ssh-agent keys from
    # exhausting the throwaway sshd's MaxAuthTries (same reason the other
    # ssh specs pin it). The pinned interpreter path is this same machine's,
    # which is where the spec's sshd runs.
    File.write(inventory, "[remote]\ntarget ansible_connection=ssh ansible_host=#{DNF_PROBE_SSHD_HOST} " \
                          "ansible_user=#{DNF_PROBE_SSHD_USER} ansible_port=#{DNF_PROBE_SSHD_PORT} " \
                          "ansible_ssh_private_key_file=#{DNF_PROBE_SSHD_KEY} " \
                          "ansible_ssh_common_args='-o IdentitiesOnly=yes -o StrictHostKeyChecking=no " \
                          "-o UserKnownHostsFile=/dev/null -o ConnectTimeout=5'\n")

    transcript = dnf_probe_run(dir, inventory, playbook)

    transcript.must_include(%Q("stderr": "#{DNF_PROBE_SHIM_LINE}\\n))
    transcript.must_include(%Q("stderr_lines": ["#{DNF_PROBE_SHIM_LINE}"))
  end
end
