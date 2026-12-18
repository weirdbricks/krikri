require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

# Issue #2922: real type-checks every task keyword. `name:` and `tags:`
# are refused at load time (rc=4 and rc=1 respectively, before any play
# banner), while the runtime post-validation keywords (ignore_errors,
# no_log, timeout, debugger) convert at task time and fail just that task
# (rc=2, failed=1) with an "Error processing keyword 'X'" chain. krikri's
# parser read these values loosely and silently dropped an unconvertible
# one, running the task instead.
private def run_keyword_playbook(name : String, task_yaml : String) : {Process::Status, String}
  playbook = File.tempname(name, ".yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
    #{task_yaml}
    YAML

  output = IO::Memory.new
  status = Process.run(BINARY, ["-c", "local", "-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "task keyword value type validation" do
  it "refuses a non-string task name at load time (rc 4, no play banner)" do
    status, output = run_keyword_playbook("keyword-name-list", <<-YAML)
      - name: [1]
        ansible.builtin.debug:
          msg: NAME-LIST-RAN
    YAML

    status.exit_code.must_equal(4, output)
    output.includes?("The field 'name' is supposed to be a string type, however the incoming data structure is a <class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>").must_equal(true, output)
    output.wont_include("PLAY [")
    output.wont_include(%("msg": "NAME-LIST-RAN"))
  end

  it "refuses a non-list, non-string task tags value with real's rc 1" do
    status, output = run_keyword_playbook("keyword-tags-int", <<-YAML)
      - ansible.builtin.debug:
          msg: TAGS-INT-RAN
        tags: 1
    YAML

    status.exit_code.must_equal(1, output)
    output.must_include("tags must be specified as a list")
    output.wont_include("PLAY [")
    output.wont_include(%("msg": "TAGS-INT-RAN"))
  end

  it "refuses an unconvertible ignore_errors with the value's Python repr" do
    status, output = run_keyword_playbook("keyword-ignore-errors", <<-YAML)
      - ansible.builtin.debug:
          msg: IGNORE-ERRORS-RAN
        ignore_errors: maybe
    YAML

    status.exit_code.must_equal(2, output)
    output.must_include("Error processing keyword 'ignore_errors': The value 'maybe' could not be converted to 'bool'.")
    output.wont_include(%("msg": "IGNORE-ERRORS-RAN"))
    output.must_match(/failed=1\b/)
  end

  it "prints an int bool keyword value without quotes" do
    status, output = run_keyword_playbook("keyword-ignore-errors-int", <<-YAML)
      - ansible.builtin.debug:
          msg: IGNORE-ERRORS-INT-RAN
        ignore_errors: 2
    YAML

    status.exit_code.must_equal(2, output)
    output.must_include("Error processing keyword 'ignore_errors': The value 2 could not be converted to 'bool'.")
    output.wont_include(%("msg": "IGNORE-ERRORS-INT-RAN"))
  end

  it "refuses an unconvertible timeout as an int conversion failure" do
    status, output = run_keyword_playbook("keyword-timeout", <<-YAML)
      - ansible.builtin.debug:
          msg: TIMEOUT-RAN
        timeout: abc
    YAML

    status.exit_code.must_equal(2, output)
    output.must_include("Error processing keyword 'timeout': The value 'abc' could not be converted to 'int'.")
    output.wont_include(%("msg": "TIMEOUT-RAN"))
    output.must_match(/failed=1\b/)
  end

  it "still accepts an integral float timeout" do
    status, output = run_keyword_playbook("keyword-timeout-float", <<-YAML)
      - ansible.builtin.debug:
          msg: TIMEOUT-FLOAT-RAN
        timeout: 2.0
    YAML

    status.success?.must_equal(true, output)
    output.must_include("TIMEOUT-FLOAT-RAN")
  end

  it "fails an unconvertible no_log, warns, and masks the result" do
    status, output = run_keyword_playbook("keyword-no-log", <<-YAML)
      - ansible.builtin.debug:
          msg: NO-LOG-RAN
        no_log: maybe
    YAML

    status.exit_code.must_equal(2, output)
    output.must_include("[WARNING]: Invalid no_log value for task, output will be masked: Error processing keyword 'no_log': The value 'maybe' could not be converted to 'bool'.")
    output.must_include("Error processing keyword 'no_log': The value 'maybe' could not be converted to 'bool'.")
    output.must_include(%({"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result"}))
    output.wont_include(%("msg": "NO-LOG-RAN"))
    output.must_match(/failed=1\b/)
  end

  it "refuses an invalid debugger value with its innermost link at the task" do
    status, output = run_keyword_playbook("keyword-debugger", <<-YAML)
      - ansible.builtin.debug:
          msg: DEBUGGER-RAN
        debugger: x
    YAML

    status.exit_code.must_equal(2, output)
    output.must_include("Error processing keyword 'debugger': 'x' is not a valid value for debugger. Must be one of ")
    output.wont_include(%("msg": "DEBUGGER-RAN"))
    output.must_match(/failed=1\b/)
  end

  it "fails an include_tasks whose own keyword value is unconvertible" do
    dir = File.tempname("keyword-include")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inner.yml"), <<-YAML)
      - ansible.builtin.debug:
          msg: INCLUDE-RAN
    YAML
    playbook = File.join(dir, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.include_tasks: inner.yml
            timeout: abc
    YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-c", "local", "-i", INVENTORY, playbook], output: output, error: output)

    output_text = output.to_s
    status.exit_code.must_equal(2, output_text)
    output_text.must_include("Error processing keyword 'timeout': The value 'abc' could not be converted to 'int'.")
    output_text.wont_include(%("msg": "INCLUDE-RAN"))
    output_text.must_match(/failed=1\b/)
  ensure
    FileUtils.rm_rf(dir) if dir && File.directory?(dir)
  end

  it "refuses a non-string collections value at load time" do
    status, output = run_keyword_playbook("keyword-collections-int", <<-YAML)
      - ansible.builtin.debug:
          msg: COLLECTIONS-INT-RAN
        collections: 1
    YAML

    status.exit_code.must_equal(4, output)
    output.must_include("Keyword 'collections' items must be of type 'str', not 'int'.")
    output.wont_include("PLAY [")
    output.wont_include(%("msg": "COLLECTIONS-INT-RAN"))
  end

  it "refuses a non-string collections list item at load time" do
    status, output = run_keyword_playbook("keyword-collections-list-int", <<-YAML)
      - ansible.builtin.debug:
          msg: COLLECTIONS-LIST-RAN
        collections: [community.general, 2]
    YAML

    status.exit_code.must_equal(4, output)
    output.must_include("Keyword 'collections' items must be of type 'str', not 'int'.")
    output.wont_include("PLAY [")
    output.wont_include(%("msg": "COLLECTIONS-LIST-RAN"))
  end

  it "warns about an invalid collections reference but still runs the task" do
    status, output = run_keyword_playbook("keyword-collections-invalid", <<-YAML)
      - debug:
          msg: COLLECTIONS-RAN
        collections: x
    YAML

    status.success?.must_equal(true, output)
    output.must_include("[WARNING]: Error loading plugin 'debug': x.debug is not a valid collection reference")
    output.must_include(%("msg": "COLLECTIONS-RAN"))
  end

  it "stays quiet for a well-formed but unknown collections reference" do
    status, output = run_keyword_playbook("keyword-collections-unknown", <<-YAML)
      - debug:
          msg: COLLECTIONS-UNKNOWN-RAN
        collections: x.y
    YAML

    status.success?.must_equal(true, output)
    output.wont_include("Error loading plugin")
    output.must_include(%("msg": "COLLECTIONS-UNKNOWN-RAN"))
  end
end

private def run_keyword_omit_playbook(name : String, yaml : String) : {Process::Status, String}
  playbook = File.tempname(name, ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-c", "local", "-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "templated task keywords resolving to omit (issue #3024)" do
  it "runs a task whose become keywords resolve to omit" do
    status, output = run_keyword_omit_playbook("keyword-omit-become", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars: {podman_rootless: false, podman_user_account: podman}
        tasks:
          - name: Ensure Podman services
            ansible.builtin.debug: {msg: "{{ service }}"}
            become: "{{ (podman_rootless) | ternary(true, omit) }}"
            become_user: "{{ (podman_rootless) | ternary(podman_user_account, omit) }}"
            loop: [podman.socket, podman-auto-update.timer]
            loop_control: {loop_var: service}
      YAML

    status.success?.must_equal(true, output)
    output.must_include(%("msg": "podman.socket"))
    output.must_include(%("msg": "podman-auto-update.timer"))
    output.wont_include("__crystal_ansible_omit__")
  end

  it "resets check_mode, diff, timeout and port to their defaults when templated to omit" do
    status, output = run_keyword_omit_playbook("keyword-omit-bool-int", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Omitted keywords
            ansible.builtin.debug: {msg: hi}
            check_mode: "{{ (false) | ternary(true, omit) }}"
            diff: "{{ (false) | ternary(true, omit) }}"
            timeout: "{{ (false) | ternary(5, omit) }}"
            port: "{{ (false) | ternary(2222, omit) }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include(%("msg": "hi"))
    output.wont_include("__crystal_ansible_omit__")
  end

  it "fails the run on a templated run_once or any_errors_fatal resolving to omit" do
    status, output = run_keyword_omit_playbook("keyword-omit-run-once", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Omitted run_once
            ansible.builtin.debug: {msg: RUN-ONCE-RAN}
            run_once: "{{ (false) | ternary(true, omit) }}"
      YAML

    status.exit_code.must_equal(1, output)
    output.must_include("[ERROR]: A template was resolved to an Omit scalar.")
    output.must_include("Callers must be prepared to handle this value.")
    output.wont_include(%("msg": "RUN-ONCE-RAN"))
    output.wont_include("PLAY RECAP")

    status, output = run_keyword_omit_playbook("keyword-omit-any-errors-fatal", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Omitted any_errors_fatal
            ansible.builtin.debug: {msg: ANY-ERRORS-RAN}
            any_errors_fatal: "{{ (false) | ternary(true, omit) }}"
      YAML

    status.exit_code.must_equal(1, output)
    output.must_include("TASK [Omitted any_errors_fatal]")
    output.must_include("[ERROR]: A template was resolved to an Omit scalar.")
    output.wont_include(%("msg": "ANY-ERRORS-RAN"))
    output.wont_include("PLAY RECAP")
  end

  it "reports throttle omit as the wrapped Omit-scalar conversion failure" do
    status, output = run_keyword_omit_playbook("keyword-omit-throttle", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Omitted throttle
            ansible.builtin.debug: {msg: THROTTLE-RAN}
            throttle: "{{ (false) | ternary(1, omit) }}"
      YAML

    status.exit_code.must_equal(1, output)
    output.must_include("Failed to convert the throttle value to an integer: A template was resolved to an Omit scalar.")
    output.must_include("<<< caused by >>>")
    output.wont_include("__crystal_ansible_omit__")
  end

  it "ignores a failure when ignore_errors inherits true from the play across an omit template" do
    status, output = run_keyword_omit_playbook("keyword-omit-ignore-errors", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        ignore_errors: true
        tasks:
          - name: Omitted ignore_errors
            ansible.builtin.debug: {msg: hi}
            ignore_errors: "{{ (false) | ternary(true, omit) }}"
            failed_when: true
          - name: After
            ansible.builtin.debug: {msg: after}
      YAML

    status.success?.must_equal(true, output)
    output.must_include("...ignoring")
    output.must_include(%("msg": "after"))
  end

  it "masks output when no_log inherits true from the play across an omit template" do
    status, output = run_keyword_omit_playbook("keyword-omit-no-log", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        no_log: true
        tasks:
          - name: Omitted no_log
            ansible.builtin.debug: {msg: SECRETVALUE}
            no_log: "{{ (false) | ternary(true, omit) }}"
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("SECRETVALUE")
  end
end
