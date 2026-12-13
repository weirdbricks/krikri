require "../minitest_helper"
require "file_utils"

# Issue #374 (2kloc.trellis-monit): a task with a `connection: local`
# override still resolves its python interpreter from the PLAYED HOST's
# vars - the ansible_python_interpreter var, or the interpreter the
# host's own fact gathering discovered (discovered_interpreter_python).
# When that path exists only on the remote host, real's controller-side
# module execution dies with rc 127 and an empty module stdout, which
# the action reports as the module-interpreter-not-found failure:
# "[ERROR]: Task failed: Action failed: The module interpreter '...'
# was not found." + the three-link chain with the help_text leaf, then
# `fatal: ... {"changed": false, "module_stderr": "/bin/sh: 1: ...:
# not found\n", "module_stdout": "", "msg": "The module interpreter
# '...' was not found.", "rc": 127}` (live-captured vs 2.19.11: a
# Ubuntu 22.04 target discovered /usr/bin/python3.10 that the
# controller lacks). Krikri's plugins are native binaries, so without
# the check the task ran fine where real failed - the whole tail of the
# role (tasks, handlers, recap block count) then diverged.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# A path no machine in this suite has a python at - the check must be
# about EXISTENCE on the controller, not about which python this box
# happens to have.
private MISSING_INTERPRETER = "/usr/bin/krikri-issue-374-missing-python3.10"

private def write_playbook(root : String, module_body : String) : String
  inventory = File.join(root, "inv.ini")
  File.write(inventory, "localh ansible_connection=local ansible_python_interpreter=#{MISSING_INTERPRETER}\n")
  tasks = module_body.lines.join("\n") { |line| line.empty? ? line : "    #{line}" }
  File.write(File.join(root, "pb.yml"), "- hosts: localh\n  gather_facts: false\n  tasks:\n#{tasks}\n")
  inventory
end

private def run_playbook(root : String, inventory : String) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, "pb.yml"], output: output, error: output, chdir: root)
  {status, output.to_s}
end

describe "connection: local task with a controller-missing interpreter" do
  it "fails the python-module task like real's deserialization failure (issue #374)" do
    root = File.tempname("local-conn-missing-interpreter")
    Dir.mkdir_p(root)
    inventory = write_playbook(root, <<-BODY
    - name: Build list of Monit configurations
      ansible.builtin.find:
        paths:
          - /etc/monit
        pattern: "*.conf.j2"
        recurse: yes
      become: no
      connection: local
      register: monit_configurations
    - name: after
      ansible.builtin.debug:
        msg: still running
BODY
    )

    status, output = run_playbook(root, inventory)

    status.success?.must_equal(false, output)
    output.must_include("[ERROR]: Task failed: Action failed: The module interpreter '#{MISSING_INTERPRETER}' was not found.", output)
    output.must_include("Task failed: Action failed.", output)
    output.must_include("<<< caused by >>>", output)
    output.must_include("The module interpreter '#{MISSING_INTERPRETER}' was not found. Consider overriding the configured interpreter path for this host. See stdout/stderr for the returned output.", output)
    output.must_include(%({"changed": false, "module_stderr": "/bin/sh: 1: #{MISSING_INTERPRETER}: not found\\n", "module_stdout": "", "msg": "The module interpreter '#{MISSING_INTERPRETER}' was not found.", "rc": 127}), output)
    output.must_include("failed=1", output)
    # The failed task halts the host like any fatal: the later task never
    # runs (that is the block-count divergence the round reported).
    output.wont_include("still running", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # command: looks interpreter-free but is not: its action plugin is a
  # thin wrapper around _execute_module('ansible.legacy.command'), so the
  # payload is python and real fails it exactly like find: (live-verified
  # vs 2.21.6, `connection: local` with a missing interpreter path).
  it "fails a command: task like any other module (issue #1646)" do
    root = File.tempname("local-conn-missing-interpreter-command")
    Dir.mkdir_p(root)
    inventory = write_playbook(root, <<-BODY
    - name: run without python
      ansible.builtin.command: echo hi
      connection: local
      register: out
    - name: after
      ansible.builtin.debug:
        msg: "{{ out.stdout }}"
BODY
    )

    status, output = run_playbook(root, inventory)

    status.success?.must_equal(false, output)
    output.must_include("[ERROR]: Task failed: Action failed: The module interpreter '#{MISSING_INTERPRETER}' was not found.", output)
    output.must_include(%({"changed": false, "module_stderr": "/bin/sh: 1: #{MISSING_INTERPRETER}: not found\\n", "module_stdout": "", "msg": "The module interpreter '#{MISSING_INTERPRETER}' was not found.", "rc": 127}), output)
    output.must_include("failed=1", output)
    output.wont_include("TASK [after]", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # raw: is the one that really is interpreter-free: its action plugin
  # hands the text to the connection's shell (live-verified vs 2.21.6:
  # real reports changed/ok=1 with no interpreter error at all).
  it "leaves a raw: task alone - real never resolves an interpreter for it" do
    root = File.tempname("local-conn-missing-interpreter-raw")
    Dir.mkdir_p(root)
    inventory = write_playbook(root, <<-BODY
    - name: run without python
      ansible.builtin.raw: echo hi
      connection: local
BODY
    )

    status, output = run_playbook(root, inventory)

    status.success?.must_equal(true, output)
    output.must_include("changed: [localh]", output)
    output.wont_include("was not found", output)
    output.must_include("ok=1", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # A module's OWN interpreter line is what real launches it with -
  # module_common's _get_shebang only rewrites a line whose interpreter is
  # named `python`. For `#!/usr/bin/env python3` (bodsch.syslog_ng's own
  # library/syslog_cmd.py) the module command then carries the whole line
  # as ONE shlex-quoted word, `'/usr/bin/env python3' <payload>`, which no
  # shell can exec: real fails the task with the interpreter-not-found
  # action error even on a host where python3 resolves (live-verified vs
  # 2.21.6). This engine launched the raw script through the python it
  # resolved itself and succeeded, so the role's "detect config version"
  # task diverged and the whole tail of the play with it (issue #2263).
  it "fails a library module whose interpreter line carries arguments (issue #2263)" do
    root = File.tempname("library-env-shebang")
    Dir.mkdir_p(File.join(root, "library"))
    File.write(File.join(root, "library", "probe_cmd.py"), <<-'PY')
    #!/usr/bin/env python3
    from ansible.module_utils.basic import AnsibleModule

    module = AnsibleModule(argument_spec=dict(parameters=dict(required=True, type='list')))
    module.exit_json(changed=False, version="4.8")
    PY
    inventory = File.join(root, "inv.ini")
    File.write(inventory, "localh ansible_connection=local\n")
    File.write(File.join(root, "pb.yml"), <<-PLAYBOOK)
    - hosts: localh
      gather_facts: false
      tasks:
        - name: detect config version
          probe_cmd:
            parameters:
              - --version
        - name: after
          ansible.builtin.debug:
            msg: still running
    PLAYBOOK

    status, output = run_playbook(root, inventory)

    interpreter = "/usr/bin/env python3"
    status.success?.must_equal(false, output)
    output.must_include("[ERROR]: Task failed: Action failed: The module interpreter '#{interpreter}' was not found.", output)
    output.must_include("The module interpreter '#{interpreter}' was not found. Consider overriding the configured interpreter path for this host. See stdout/stderr for the returned output.", output)
    output.must_include(%({"changed": false, "module_stderr": "/bin/sh: 1: #{interpreter}: not found\\n", "module_stdout": "", "msg": "The module interpreter '#{interpreter}' was not found.", "rc": 127}), output)
    output.must_include("failed=1", output)
    output.wont_include("TASK [after]", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # A PowerShell module (`win_*`) is one this engine ships no payload for
  # (KNOWN_MISSING's no-Windows non-goal) but real RUNS: module_common's
  # _get_shebang resolves a `#!powershell` payload to ansible_pwsh_interpreter
  # (default /usr/bin/pwsh on a posix target), so a target without that
  # interpreter FAILS the task rather than skipping it (issue #2443:
  # P4T12ICK.ludus_ar_windows' `win_shell: Uninstall-WindowsFeature` on
  # rocky - real rc=2 with exactly this block, krikri printed `skipping:`,
  # ran on to a later task and exited 4). The run must HALT at that task
  # like real's does.
  it "fails a win_* task on its missing PowerShell interpreter (issue #2443)" do
    root = File.tempname("powershell-missing-interpreter")
    Dir.mkdir_p(root)
    inventory = File.join(root, "inv.ini")
    interpreter = "/usr/bin/krikri-issue-2443-missing-pwsh"
    File.write(inventory, "localh ansible_connection=local ansible_pwsh_interpreter=#{interpreter}\n")
    File.write(File.join(root, "pb.yml"), <<-PLAYBOOK)
    - hosts: localh
      gather_facts: false
      tasks:
        - name: Disable Windows Defender in Windows Server windows_domain_controller
          win_shell: 'Uninstall-WindowsFeature -Name Windows-Defender'
        - name: after
          ansible.builtin.debug:
            msg: still running
    PLAYBOOK

    status, output = run_playbook(root, inventory)

    status.exit_code.must_equal(2, output)
    output.must_include("[ERROR]: Task failed: Action failed: The module interpreter '#{interpreter}' was not found.", output)
    output.must_include("Task failed: Action failed.", output)
    output.must_include("<<< caused by >>>", output)
    output.must_include("The module interpreter '#{interpreter}' was not found. Consider overriding the configured interpreter path for this host. See stdout/stderr for the returned output.", output)
    output.must_include(%({"changed": false, "module_stderr": "/bin/sh: 1: #{interpreter}: not found\\n", "module_stdout": "", "msg": "The module interpreter '#{interpreter}' was not found.", "rc": 127}), output)
    output.must_include("failed=1", output)
    output.wont_include("TASK [after]", output)
    # The failure is the task's own, not the engine-limit accounting an
    # unported module still takes.
    output.wont_include("uses unimplemented plugin", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # Without an ansible_pwsh_interpreter override real launches the payload
  # under the posix platform default, /usr/bin/pwsh.
  it "defaults a win_* task's interpreter to /usr/bin/pwsh" do
    skip "/usr/bin/pwsh is installed on this box" if File.exists?("/usr/bin/pwsh")
    root = File.tempname("powershell-default-interpreter")
    Dir.mkdir_p(root)
    inventory = File.join(root, "inv.ini")
    File.write(inventory, "localh ansible_connection=local\n")
    File.write(File.join(root, "pb.yml"), <<-PLAYBOOK)
    - hosts: localh
      gather_facts: false
      tasks:
        - name: read the defender service
          win_command: sc.exe query WinDefend
    PLAYBOOK

    status, output = run_playbook(root, inventory)

    status.exit_code.must_equal(2, output)
    output.must_include("The module interpreter '/usr/bin/pwsh' was not found.", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # A win_* task whose when: is false never reaches module resolution, so it
  # skips exactly like any other conditional skip (real included).
  it "skips a when:-false win_* task instead of failing it" do
    root = File.tempname("powershell-when-false")
    Dir.mkdir_p(root)
    inventory = File.join(root, "inv.ini")
    File.write(inventory, "localh ansible_connection=local\n")
    File.write(File.join(root, "pb.yml"), <<-PLAYBOOK)
    - hosts: localh
      gather_facts: false
      tasks:
        - name: Disable Windows Defender in Windows Server windows_domain_controller
          win_shell: 'Uninstall-WindowsFeature -Name Windows-Defender'
          when: false
    PLAYBOOK

    status, output = run_playbook(root, inventory)

    status.success?.must_equal(true, output)
    output.must_include("skipping: [localh]", output)
    output.wont_include("was not found", output)
    output.must_include("skipped=1", output)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # The handler path takes the same resolution (and must fail instead of
  # skipping, exactly like a task's), through the one shared
  # interpreter-not-found payload.
  it "fails a win_* handler on its missing PowerShell interpreter (issue #2443)" do
    root = File.tempname("powershell-missing-interpreter-handler")
    Dir.mkdir_p(root)
    inventory = File.join(root, "inv.ini")
    interpreter = "/usr/bin/krikri-issue-2443-missing-pwsh"
    File.write(inventory, "localh ansible_connection=local ansible_pwsh_interpreter=#{interpreter}\n")
    File.write(File.join(root, "pb.yml"), <<-PLAYBOOK)
    - hosts: localh
      gather_facts: false
      handlers:
        - name: restart defender
          win_shell: 'Restart-Service WinDefend'
      tasks:
        - name: trigger the handler
          ansible.builtin.debug:
            msg: trigger
          changed_when: true
          notify: restart defender
    PLAYBOOK

    status, output = run_playbook(root, inventory)

    status.exit_code.must_equal(2, output)
    output.must_include("RUNNING HANDLER [restart defender]", output)
    output.must_include("[ERROR]: Task failed: Action failed: The module interpreter '#{interpreter}' was not found.", output)
    output.must_include(%({"changed": false, "module_stderr": "/bin/sh: 1: #{interpreter}: not found\\n", "module_stdout": "", "msg": "The module interpreter '#{interpreter}' was not found.", "rc": 127}), output)
    output.must_include("failed=1", output)
    output.wont_include("uses unimplemented plugin", output)
  ensure
    FileUtils.rm_rf(root) if root
  end
end
