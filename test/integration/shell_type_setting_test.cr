require "../minitest_helper"
require "file_utils"

# Issue #2879: real resolves `ansible_shell_type` into a shell plugin for
# EVERY connection a task makes (ansible/plugins/loader.py's
# get_shell_plugin, called from ConnectionBase.__init__), so a name no
# plugin has fails the task before any module payload is staged. The lookup
# is FILENAME-based and case-sensitive: only the shipped names resolve, which
# is why even "bash" fails (live-verified vs ansible-core 2.21.6).
#
# krikri's local transport execs its compiled plugin binaries directly and
# has no shell plugin layer, so it used to ignore the setting entirely. The
# executor now validates the effective value where real builds the
# connection.
#
# The same issue reported `ansible_shell_executable` and `ansible_remote_tmp`.
# Those stay accepted-and-ignored deliberate no-ops (KNOWN_MISSING.md): there
# is no remote Python interpreter and no remote temp tree, so reproducing
# real's temp-directory UNREACHABLE through a compiled-binary transport would
# be artificial. The last test pins that no-op so it cannot silently start
# failing.
private SHELL_TYPE_TEST_ROOT   = File.expand_path("../..", __DIR__)
private SHELL_TYPE_TEST_BINARY = File.join(SHELL_TYPE_TEST_ROOT, "bin", "krikri-playbook")

private def run_shell_type_playbook(host_vars : String, playbook : String) : {Process::Status, String}
  dir = File.tempname("shell-type-setting")
  Dir.mkdir_p(dir)
  inv = File.join(dir, "inv.ini")
  # Host vars, not -e: ansible_shell_type is a PlayContext variable
  # (MAGIC_VARIABLE_MAPPING), and a host var is the placement both engines
  # resolve identically. The interpreter pin silences real's (and this
  # engine's) interpreter-discovery warning, which is on KNOWN_MISSING's
  # unmatchable list and would only add noise here.
  File.write(inv, "[local]\nlocalhost ansible_connection=local " \
                  "ansible_python_interpreter=/usr/bin/python3 #{host_vars}\n")
  playbook_path = File.join(dir, "pb.yml")
  File.write(playbook_path, playbook)
  captured = IO::Memory.new
  status = Process.run(SHELL_TYPE_TEST_BINARY, ["-i", inv, playbook_path], output: captured, error: captured)
  {status, captured.to_s}
ensure
  FileUtils.rm_r(dir) if dir && Dir.exists?(dir)
end

private SHELL_TYPE_COMMAND_TASK = <<-YAML
  - hosts: localhost
    gather_facts: false
    tasks:
      - ansible.builtin.command: echo hi
        changed_when: false
  YAML

describe "ansible_shell_type on the local connection" do
  it "fails the task with real's message for a name no shell plugin has" do
    status, output = run_shell_type_playbook("ansible_shell_type=nonsense", SHELL_TYPE_COMMAND_TASK)
    status.success?.must_equal(false, output)
    output.must_include("Task failed: Could not find the shell plugin required (nonsense).", output)
    output.must_include("PLAY RECAP", output)
    output.must_include("failed=1", output)
    output.wont_include("unreachable=1", output)
    # Real raises before a result exists, so the chain collapses to the one
    # [ERROR] line over the task's Origin, not the generic
    # "Task failed."/"Module failed." chain.
    output.wont_include("<<< caused by >>>", output)
  end

  it "refuses bash like real does (the loader matches plugin filenames only)" do
    status, output = run_shell_type_playbook("ansible_shell_type=bash", SHELL_TYPE_COMMAND_TASK)
    status.success?.must_equal(false, output)
    output.must_include("Task failed: Could not find the shell plugin required (bash).", output)
    output.must_include("failed=1", output)
  end

  it "still runs a task under the default shell" do
    status, output = run_shell_type_playbook("", SHELL_TYPE_COMMAND_TASK)
    status.success?.must_equal(true, output)
    output.must_include("ok=1", output)
    output.wont_include("Could not find the shell plugin required", output)
  end

  it "still runs a task under ansible_shell_type=sh" do
    status, output = run_shell_type_playbook("ansible_shell_type=sh", SHELL_TYPE_COMMAND_TASK)
    status.success?.must_equal(true, output)
    output.must_include("ok=1", output)
  end

  it "fails a debug task too, since real builds a connection for every task" do
    status, output = run_shell_type_playbook("ansible_shell_type=nonsense", <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: hi
      YAML
    status.success?.must_equal(false, output)
    output.must_include("Task failed: Could not find the shell plugin required (nonsense).", output)
    output.wont_include("\"msg\": \"hi\"", output)
  end

  # Deliberate no-op, see KNOWN_MISSING.md: a bad controller-side shell
  # executable or remote temp dir makes real go UNREACHABLE trying to create
  # a per-task remote Python temp directory. This engine has no remote module
  # payload and no remote temp tree to create, so the settings are accepted
  # and ignored instead of failing artificially.
  it "accepts and ignores ansible_shell_executable and ansible_remote_tmp" do
    status, output = run_shell_type_playbook(
      "ansible_shell_executable=/nonexistent/shell_x ansible_remote_tmp=/nonexistent/remote-tmp",
      SHELL_TYPE_COMMAND_TASK)
    status.success?.must_equal(true, output)
    output.must_include("ok=1", output)
    output.wont_include("Failed to create temporary directory", output)
  end
end
