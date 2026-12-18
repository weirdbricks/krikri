require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_empty_source_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("command-empty-source", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# real's mod_args → parse_kv never creates the free-form command key for
# an EMPTY string task arg (`command: ''` / `shell: ''` / `raw: ''`), so
# the module sees NO command source: command/shell fail the required_one_of
# gate, `argv:` beside such a value runs without any mutual-exclusion
# complaint, and raw:'s action plugin crashes on its own None command with
# "'NoneType' object is not iterable". A mapping-form `cmd: ''` keeps its
# key and reaches run_command as the falsy args that raise the
# "Argument 'args'..." TypeError instead. Every expected string below is
# copied verbatim from an ansible-core 2.21.6 run of the same playbook on
# this machine (the required_one_of lines come from a SECOND task, where
# neither engine carries the first-module-run discovered_interpreter fact).
describe "empty free-form command source" do
  it "command: '' fails real's required_one_of gate with its exact wording" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Warm up discovery
            ansible.builtin.command: /bin/true
          - name: Empty free form
            ansible.builtin.command: ''
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: Module failed: one of the following is required: _raw_params, cmd, argv")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"one of the following is required: _raw_params, cmd, argv\"}")
    output.wont_include("list index out of range")
  end

  it "shell: '' fails the same gate - a rendered-empty template is the same empty string" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          empty_cmd: ''
        tasks:
          - name: Warm up discovery
            ansible.builtin.command: /bin/true
          - name: Empty shell free form
            ansible.builtin.shell: '{{ empty_cmd }}'
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: Module failed: one of the following is required: _raw_params, cmd, argv")
    output.must_include("ok=1    changed=1    unreachable=0    failed=1")
  end

  it "an empty free form beside argv: runs the argv - real drops the key, so no mutex fires" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Empty free form with argv
            ansible.builtin.command: ''
            args:
              argv: [/bin/echo, p1ok]
      YAML

    status.success?.must_equal(true)
    output.must_include("changed: [localhost]")
    output.must_include("ok=1")
    output.wont_include("mutually exclusive")
    output.wont_include("FAILED")
  end

  it "raw: '' crashes with real's NoneType wording - the action plugin reads only _raw_params" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Empty raw free form
            ansible.builtin.raw: ''
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: 'NoneType' object is not iterable")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: 'NoneType' object is not iterable\"}")
    output.wont_include("changed: [localhost]")
  end

  it "shell with a mapping-form empty cmd reaches run_command and fails its TypeError shape" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Empty cmd mapping
            ansible.builtin.shell:
              cmd: ''
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: Module failed: Argument 'args' to run_command must be list or string")
    output.must_include(%("changed": false, "cmd": null, "msg": "Argument 'args' to run_command must be list or string", "rc": 257}))
  end

  it "command with a whitespace-only cmd shlex-splits to the empty list and fails the same TypeError" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Whitespace cmd mapping
            ansible.builtin.command:
              cmd: '   '
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: Module failed: Argument 'args' to run_command must be list or string")
    output.must_include(%("cmd": null, "msg": "Argument 'args' to run_command must be list or string", "rc": 257}))
  end

  it "command with an empty argv element reports the empty executable as execvp's EACCES" do
    status, output = run_empty_source_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Empty argv element
            ansible.builtin.command:
              argv: ['']
      YAML

    status.success?.must_equal(false)
    output.must_include("[ERROR]: Task failed: Module failed: Error executing command: [Errno 13] Permission denied: b''")
    output.must_include(%("cmd": "''", "msg": "Error executing command.", "rc": 13, "stderr": "", "stderr_lines": [], "stdout": "", "stdout_lines": []}))
    output.wont_include("[Errno 2]")
  end
end
