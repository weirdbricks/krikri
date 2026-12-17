require "../minitest_helper"
require "file_utils"

# Differential audit (2026-12-17) batch-3a sweep: one invariant covers every
# task-arg finalization failure path - the structured [ERROR] block has the
# leading message, a bare "Task failed." segment at the task's Origin, a
# "Finalization of task args for '<module>' failed." segment at the module
# key's Origin, then the "Error while resolving value for '<arg>': ..." cause
# at the param value's Origin, with "<<< caused by >>>" between them - and the
# fatal line repeats the leading message. Quote-style JSON playbooks
# ("- \"name\": ..." / "  \"module\":") must locate the task/module keys just
# like unquoted YAML does.
private ERROR_SWEEP_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private ERROR_SWEEP_BINARY       = File.join(ERROR_SWEEP_PROJECT_ROOT, "bin", "krikri-playbook")
private ERROR_SWEEP_INVENTORY    = File.join(ERROR_SWEEP_PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_error_sweep_playbook(path : String, args : Array(String) = [] of String) : {Process::Status, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(ERROR_SWEEP_BINARY, ["-i", ERROR_SWEEP_INVENTORY] + args + [path], output: stdout, error: stderr)
  {status, stdout.to_s, stderr.to_s}
end

describe "error origin chain sweep (audit both-error cases)" do
  it "emits the full three-segment finalization chain for every failure path in quoted-key playbooks" do
    cases = [
      {"SWEEP-001", "{{ nosuchvar }}", "'nosuchvar' is undefined"},
      {"SWEEP-002", "{{ 's'.nosuchattr }}", "object of type 'str' has no attribute 'nosuchattr'"},
      {"SWEEP-003", "{{ lookup('random_string') }}", "The lookup plugin 'random_string' was not found."},
      {"SWEEP-004", "{{ 'abc' | replace('a') }}", "The filter plugin 'ansible.builtin.replace' failed: do_replace() missing 1 required positional argument: 'new'"},
      {"SWEEP-005", "{{ [nosuchvar] | to_json }}", "'nosuchvar' is undefined"},
      {"SWEEP-006", "{{ 1 + }}", "Syntax error in template: unexpected 'end of print statement'"},
      {"SWEEP-007", "{% if true %}unclosed", "Syntax error in template: Unexpected end of template. Jinja was looking for the following tags: 'elif' or 'else' or 'endif'. The innermost block that needs to be closed is 'if'."},
      {"SWEEP-008", "{{ 'x' is string is defined }}", "Syntax error in template: You cannot chain multiple tests with is"},
      {"IT-005", "{{ 'x' is divisibleby(2) }}", "The test plugin 'ansible.builtin.divisibleby' failed: not all arguments converted during string formatting"},
      {"IT-006", "{{ 4 is divisibleby(0) }}", "The test plugin 'ansible.builtin.divisibleby' failed: integer modulo by zero"},
      {"OT-012", "{{ 1 / 0 }}", "Error rendering template: division by zero"},
      {"UD-026", "{{ foo | default({})['bar'] | default('d') }}", "Syntax error in template: expected token 'end of print statement', got '['"},
    ]

    dir = PluginSpecHelper.tmp_path("error-chain-sweep-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "sweep.yml")
    lines = [
      %(- "hosts": "localhost"),
      %(  "gather_facts": false),
      %(  "tasks":),
    ]
    cases.each do |(name, expr, _detail)|
      lines << %(  - "name": "#{name}")
      lines << %(    "ansible.builtin.debug":)
      lines << %(      "msg": "#{expr}")
      lines << %(    "ignore_errors": true)
    end
    File.write(playbook, lines.join("\n") + "\n")

    status, out, err = run_error_sweep_playbook(playbook)
    text = out + err
    status.exit_code.must_equal(0)

    cases.each_with_index do |(name, _expr, detail), index|
      name_line = 4 + 4 * index
      module_line = 5 + 4 * index
      msg_line = 6 + 4 * index
      headline = "[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': #{detail}"
      text.must_include(headline)
      text.must_include("\nTask failed.\nOrigin: #{playbook}:#{name_line}:5\n")
      text.must_include("\nFinalization of task args for 'ansible.builtin.debug' failed.\nOrigin: #{playbook}:#{module_line}:5\n")
      text.must_include("Error while resolving value for 'msg': #{detail}\nOrigin: #{playbook}:#{msg_line}:14\n")
      text.must_include(%(fatal: [localhost]: FAILED! => {"msg": "Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': #{detail}"}))
      text.must_include("TASK [#{name}]")
    end

    # Every task produced ONE bare "Task failed." stanza and never the old
    # collapsed "Task failed: Finalization..." heading.
    text.scan("\nTask failed.\nOrigin:").size.must_equal(cases.size)
    text.scan("\n<<< caused by >>>\n\nFinalization of task args for 'ansible.builtin.debug' failed.\n").size.must_equal(cases.size)
    text.wont_include("\nTask failed: Finalization of task args")
  end

  it "matches the full expected error block byte for byte on a quoted-key UD-001-shaped task" do
    dir = PluginSpecHelper.tmp_path("error-chain-exact-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "exact.yml")
    File.write(playbook, <<-YAML)
      - "hosts": "localhost"
        "gather_facts": false
        "tasks":
        - "name": "UD-001"
          "ansible.builtin.debug":
            "msg": "{{ nosuchvar }}"
          "ignore_errors": true
      YAML

    status, out, err = run_error_sweep_playbook(playbook)
    text = out + err
    status.exit_code.must_equal(0)

    expected = String.build do |io|
      io << "[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': 'nosuchvar' is undefined\n"
      io << "\nTask failed.\nOrigin: #{playbook}:4:5\n"
      io << "\n2   \"gather_facts\": false\n"
      io << "3   \"tasks\":\n"
      io << "4   - \"name\": \"UD-001\"\n"
      io << "      ^ column 5\n"
      io << "\n<<< caused by >>>\n\n"
      io << "Finalization of task args for 'ansible.builtin.debug' failed.\nOrigin: #{playbook}:5:5\n"
      io << "\n3   \"tasks\":\n"
      io << "4   - \"name\": \"UD-001\"\n"
      io << "5     \"ansible.builtin.debug\":\n"
      io << "      ^ column 5\n"
      io << "\n<<< caused by >>>\n\n"
      io << "Error while resolving value for 'msg': 'nosuchvar' is undefined\nOrigin: #{playbook}:6:14\n"
      io << "\n4   - \"name\": \"UD-001\"\n"
      io << "5     \"ansible.builtin.debug\":\n"
      io << "6       \"msg\": \"{{ nosuchvar }}\"\n"
      io << "               ^ column 14\n"
      io << "\nfatal: [localhost]: FAILED! => {\"msg\": \"Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': 'nosuchvar' is undefined\"}\n"
    end
    text.must_include(expected)
  end

  it "matches the full expected error block byte for byte on an invalid json_query expression (UF-004)" do
    dir = PluginSpecHelper.tmp_path("json-query-chain-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "uf004.yml")
    File.write(playbook, <<-YAML)
      - "hosts": "localhost"
        "gather_facts": false
        "tasks":
        - "name": "UF-004"
          "ansible.builtin.debug":
            "msg": "{{ {'a': 1} | json_query('[') }}"
          "ignore_errors": true
      YAML

    status, out, err = run_error_sweep_playbook(playbook)
    text = out + err
    status.exit_code.must_equal(0)

    detail = "The filter plugin 'community.general.json_query' failed: JMESPathError in json_query filter plugin:\n" \
             "Invalid jmespath expression: Incomplete expression:\n\"[\"\n  ^"
    headline = "Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': #{detail}"
    expected = String.build do |io|
      io << "[ERROR]: " << headline << "\n"
      io << "\nTask failed.\nOrigin: #{playbook}:4:5\n"
      io << "\n2   \"gather_facts\": false\n"
      io << "3   \"tasks\":\n"
      io << "4   - \"name\": \"UF-004\"\n"
      io << "      ^ column 5\n"
      io << "\n<<< caused by >>>\n\n"
      io << "Finalization of task args for 'ansible.builtin.debug' failed.\nOrigin: #{playbook}:5:5\n"
      io << "\n3   \"tasks\":\n"
      io << "4   - \"name\": \"UF-004\"\n"
      io << "5     \"ansible.builtin.debug\":\n"
      io << "      ^ column 5\n"
      io << "\n<<< caused by >>>\n\n"
      io << "Error while resolving value for 'msg': #{detail}\nOrigin: #{playbook}:6:14\n"
      io << "\n4   - \"name\": \"UF-004\"\n"
      io << "5     \"ansible.builtin.debug\":\n"
      io << "6       \"msg\": \"{{ {'a': 1} | json_query('[') }}\"\n"
      io << "               ^ column 14\n"
      io << "\nfatal: [localhost]: FAILED! => {\"msg\": #{headline.to_json}}\n"
    end
    text.must_include(expected)
  end

  it "routes template include/import recursion through the finalization chain with the template origin (RC-001..RC-004)" do
    dir = PluginSpecHelper.tmp_path("template-recursion-chain-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "RC-001.j2"), "x{% include 'RC-001.j2' %}")
    File.write(File.join(dir, "RC-002.j2"), "{% import 'RC-002.j2' as m %}y")
    File.write(File.join(dir, "RC-003.j2"), "a{% include 'RC-003b.j2' %}")
    File.write(File.join(dir, "RC-003b.j2"), "b{% include 'RC-003.j2' %}")
    File.write(File.join(dir, "RC-004.j2"), "{% from 'RC-004.j2' import m %}z")
    files = ["RC-001", "RC-002", "RC-003", "RC-004"]
    playbook = File.join(dir, "recursion.yml")
    lines = [
      %(- "hosts": "localhost"),
      %(  "gather_facts": false),
      %(  "tasks":),
    ]
    files.each do |name|
      lines << %(  - "name": "#{name}")
      lines << %(    "ansible.builtin.debug":)
      lines << %(      "msg": "{{ lookup('template', '#{name}.j2') }}")
      lines << %(    "ignore_errors": true)
    end
    File.write(playbook, lines.join("\n") + "\n")

    status, out, err = run_error_sweep_playbook(playbook)
    text = out + err
    status.exit_code.must_equal(0)
    headline = "[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': Recursive loop detected in template: maximum recursion depth exceeded"
    files.each_with_index do |name, index|
      name_line = 4 + 4 * index
      module_line = 5 + 4 * index
      msg_line = 6 + 4 * index
      template_path = File.join(dir, "#{name}.j2")
      text.must_include(headline)
      text.must_include("\nTask failed.\nOrigin: #{playbook}:#{name_line}:5\n")
      text.must_include("\nFinalization of task args for 'ansible.builtin.debug' failed.\nOrigin: #{playbook}:#{module_line}:5\n")
      text.must_include("\nError while resolving value for 'msg'.\nOrigin: #{playbook}:#{msg_line}:14\n")
      text.must_include("\nRecursive loop detected in template: maximum recursion depth exceeded\nOrigin: #{template_path}\n")
    end
    text.scan("\n<<< caused by >>>\n\nError while resolving value for 'msg'.\n").size.must_equal(files.size)
    text.scan("\nRecursive loop detected in template: maximum recursion depth exceeded\nOrigin:").size.must_equal(files.size)
    text.wont_include("Action failed: Recursive loop detected")
  end

  it "rejects a chained is-test in a when condition with ansible's expression syntax error" do
    dir = PluginSpecHelper.tmp_path("chained-is-when-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    playbook = File.join(dir, "when.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: chained is
            ansible.builtin.debug:
              msg: hi
            when: "'x' is string is defined"
            ignore_errors: true
      YAML

    status, out, err = run_error_sweep_playbook(playbook)
    text = out + err
    status.exit_code.must_equal(0)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression: You cannot chain multiple tests with is")
    text.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression: You cannot chain multiple tests with is\"}")
    text.must_include("...ignoring")
  end
end

describe "template lookup recursion guard (audit RC-005)" do
  it "aborts a self-recursive template lookup with ansible's recursive-loop error instead of overflowing the stack" do
    dir = PluginSpecHelper.tmp_path("template-lookup-recursion-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    template = File.join(dir, "RC-005.j2")
    File.write(template, "{{ lookup('template', 'RC-005.j2') }}")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - "hosts": "localhost"
        "gather_facts": false
        "tasks":
        - "name": "RC-005"
          "ansible.builtin.debug":
            "msg": "{{ lookup('template', 'RC-005.j2') }}"
          "ignore_errors": true
      YAML

    status, out, err = run_error_sweep_playbook(playbook, ["-c", "local"])
    text = out + err
    status.exit_code.must_equal(0)
    text.wont_include("Stack overflow")
    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': Recursive loop detected in template: maximum recursion depth exceeded")
    text.must_include("\nTask failed.\nOrigin: #{playbook}:4:5\n")
    text.must_include("Error while resolving value for 'msg'.\nOrigin: #{playbook}:6:14\n")
    text.must_include("Recursive loop detected in template: maximum recursion depth exceeded\nOrigin: #{template}\n")
    text.must_include("...ignoring")
  end
end

describe "runtime include recursion guards (audit RC-006 and include_role)" do
  it "aborts self-recursive include_tasks with maximum recursion depth exceeded and exit 250 instead of segfaulting" do
    dir = PluginSpecHelper.tmp_path("include-tasks-recursion-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "site.yml"), "- hosts: localhost\n  gather_facts: false\n  tasks:\n    - name: RC-006\n      ansible.builtin.include_tasks: t.yml\n      ignore_errors: true\n")
    File.write(File.join(dir, "t.yml"), "- name: RC-006-inc\n  ansible.builtin.include_tasks: t.yml\n  ignore_errors: true\n")

    stderr = IO::Memory.new
    stdout = IO::Memory.new
    status = Process.run(ERROR_SWEEP_BINARY, ["-i", ERROR_SWEEP_INVENTORY, File.join(dir, "site.yml")],
      output: stdout, error: stderr, chdir: dir)
    text = stdout.to_s + stderr.to_s
    status.exit_code.must_equal(250)
    text.wont_include("Stack overflow")
    stderr.to_s.must_include("[ERROR]: Unexpected Exception, this is probably a bug: maximum recursion depth exceeded")
    # ansible-core 2.21.6 / Python 3.13 traceback shape (RC-006): the
    # repeated include frames compressed with Python's "[Previous line
    # repeated N more times]" run, then the chained AnsibleError.
    stdout.to_s.scan("included:").size.must_equal(248)
    stderr.to_s.must_include("RecursionError: maximum recursion depth exceeded\n\nThe above exception was the direct cause of the following exception:")
    stderr.to_s.must_include("[Previous line repeated 244 more times]")
    stderr.to_s.must_include("ansible.errors.AnsibleError: Unexpected Exception, this is probably a bug: maximum recursion depth exceeded")
  end

  it "aborts a self-recursive dynamic include_role cleanly instead of overflowing the stack" do
    dir = PluginSpecHelper.tmp_path("include-role-recursion-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "roles", "r", "tasks"))
    File.write(File.join(dir, "site.yml"), "- hosts: localhost\n  gather_facts: false\n  tasks:\n    - include_role:\n        name: r\n")
    File.write(File.join(dir, "roles", "r", "tasks", "main.yml"), "- name: recur\n  include_role:\n    name: r\n")

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(ERROR_SWEEP_BINARY, ["-i", ERROR_SWEEP_INVENTORY, File.join(dir, "site.yml")],
      output: stdout, error: stderr, chdir: dir)
    text = stdout.to_s + stderr.to_s
    status.exit_code.must_equal(250)
    text.wont_include("Stack overflow")
    text.must_include("[ERROR]: Unexpected Exception, this is probably a bug: maximum recursion depth exceeded")
  end
end
