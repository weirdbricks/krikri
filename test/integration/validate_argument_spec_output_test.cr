require "../minitest_helper"
require "file_utils"

# ansible.builtin.validate_argument_spec output parity (issue #103,
# originally live-verified byte-for-byte against ansible-core 2.19.11;
# re-verified against the ansible-core 2.21.6 target, issue #3446):
#
# - Gap A (role-synthesized task): a role with meta/argument_specs.yml
#   failing validation prints the [ERROR] chain block before the fatal
#   line (headline "Task failed: Action failed: Validation of arguments
#   failed: ...", an "Origin: <unknown>" segment, the shortened
#   python-repr of the action call) and the fatal result carries
#   argument_spec_data + validate_args_context.
# - Gap B (inline user task): `validate_argument_spec:` (any spelling)
#   is a real controller-side task, not a skipped unknown module - a
#   failing one prints the [ERROR] block with the task's own source
#   Origin and validate_args_context {}, a passing one prints bare ok.
#   The inline form validates combine_vars(task_vars, provided_arguments)
#   like the role form - a play var satisfies an inline required option
#   (verified in the 2.21.6 action plugin source and live).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(playbook : String, files : Hash(String, String)) : {Process::Status, String}
  dir = File.tempname("validate-argspec", ".d")
  Dir.mkdir(dir)
  files.each do |path, content|
    full = File.join(dir, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, File.join(dir, playbook)], output: output, error: output)
  {status, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private def run_playbook_verbose(playbook : String, files : Hash(String, String)) : {Process::Status, String}
  dir = File.tempname("validate-argspec-v", ".d")
  Dir.mkdir(dir)
  files.each do |path, content|
    full = File.join(dir, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end
  output = IO::Memory.new
  status = Process.run(BINARY, ["-v", "-i", INVENTORY, File.join(dir, playbook)], output: output, error: output)
  {status, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private ROLE_SPEC = <<-YAML
  argument_specs:
    main:
      short_description: Ansible role to install X
      options:
        a:
          type: str
          required: true
        b:
          type: str
          default: x
  YAML

# dborisov.zookeeper's meta/argument_specs.yml shape (issue #2510): templated
# defaults, a default naming a sibling option whose own role default is itself
# a template, a nested dict default and a plain string one.
private TEMPLATED_DEFAULTS_SPEC = <<-YAML
  argument_specs:
    main:
      short_description: Ansible role with templated spec defaults
      options:
        required_one:
          type: str
          required: true
        version:
          type: str
          default: "3.8.4"
        distro_file:
          type: str
          default: "app-{{ version }}-bin.tar.gz"
        distro_url:
          type: str
          default: "https://example.test/{{ version }}/{{ distro_file }}"
        conf_dir:
          type: str
          default: /etc/app
        ssl_dir:
          type: str
          default: "{{ conf_dir }}/ssl"
        java_env:
          type: dict
          default:
            LOG_DIR: "{{ conf_dir }}/log"
  YAML

describe "validate_argument_spec output parity" do
  it "prints the [ERROR] block and result context keys on role-spec validation failure" do
    status, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => ROLE_SPEC,
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: false\n  roles:\n    - r1\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Action failed: Validation of arguments failed:")
    output.must_include("missing required arguments: a")
    output.must_include("Origin: <unknown>")
    output.must_include("'action': 'ansible.builtin.validate_argument_spec'")
    output.must_include(%q("argument_spec_data": {"a": {"required": true, "type": "str"}, "b": {"default": "x", "type": "str"}}))
    output.must_include(%q("validate_args_context": {"argument_spec_name": "main", "name": "r1", "path": ))
    output.must_include(%q("type": "role"}))
    # The [ERROR] block precedes the fatal line.
    err_idx = output.index("[ERROR]: Task failed:") || 0
    fatal_idx = output.index("fatal: [localhost]: FAILED!") || 0
    (err_idx < fatal_idx).must_equal(true)
    output.wont_include("msg: hi")
  end

  it "keeps the passing role-spec task a bare ok with no extra result keys" do
    status, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => ROLE_SPEC,
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: false\n  vars:\n    a: hi\n  roles:\n    - r1\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("ok: [localhost]")
    output.wont_include("argument_spec_data")
  end

  it "prints the task-source [ERROR] Origin block and empty context on inline failure" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n          b: {type: str, default: x}\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("TASK [Validating arguments]")
    output.must_include("[ERROR]: Task failed: Action failed: Validation of arguments failed:")
    output.must_include("missing required arguments: a")
    # Origin pins the task's own `name:` key (line 4, column 7).
    output.must_include("Origin: ")
    output.must_include("pb.yml:4:7")
    output.must_include("4     - name: Validating arguments")
    output.must_include("^ column 7")
    output.must_include(%q("argument_spec_data": {"a": {"required": true, "type": "str"}, "b": {"default": "x", "type": "str"}}))
    output.must_include(%q("validate_args_context": {}))
    output.wont_include("skipping: [localhost]")
  end

  it "prints a bare ok for an inline passing task and still runs later tasks" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n          b: {type: str, default: x}\n        provided_arguments:\n          a: hello\n    - ansible.builtin.debug:\n        msg: after\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("ok: [localhost]")
    output.must_include("\"msg\": \"after\"")
    output.must_include("failed=0")
  end

  it "registers the passing inline task's result so a later when: can read it" do
    # Real 2.21.6 registers the action's own result (changed/failed/msg/
    # validate_args_context) on a user-written validate_argument_spec task
    # - issue #1080: the register used to stay undefined, killing a later
    # `when: <reg> is not skipped` with an undefined-name error.
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n      register: kpg_task_0\n      ignore_errors: true\n    - name: Wait for connection\n      ansible.builtin.debug:\n        msg: ran\n      when: kpg_task_0 is not skipped\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("ok: [localhost]")
    output.must_include("\"msg\": \"ran\"")
    output.must_include("failed=0")
    output.wont_include("'kpg_task_0' is undefined")
  end

  it "carries msg and validate_args_context in the registered success shape" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n      register: res\n    - ansible.builtin.debug:\n        var: res\n",
    })

    status.exit_code.must_equal(0)
    output.must_include(%q("changed": false))
    output.must_include(%q("failed": false))
    output.must_include(%q("msg": "The arg spec validation passed"))
    output.must_include(%q("validate_args_context": {}))
  end

  it "registers the skipped shape when the inline task's when: is false" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n      register: res\n      when: false\n    - ansible.builtin.debug:\n        var: res\n      when: res is not skipped\n      ignore_errors: true\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("skipping: [localhost]")
    output.wont_include("'res' is undefined")
  end

  it "satisfies an inline required option from a play var (combine_vars semantics)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    a: from_var\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n    - ansible.builtin.debug:\n        msg: after\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("\"msg\": \"after\"")
  end

  it "registers a passing inline task's result for a later when: gate (issue #1081)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: {}\n      register: kpg_task_0\n      ignore_errors: true\n    - name: gated on register\n      ansible.builtin.debug:\n        msg: ran\n      when: kpg_task_0 is not skipped\n    - ansible.builtin.debug:\n        var: kpg_task_0\n",
    })

    status.exit_code.must_equal(0)
    # The registered var must exist for the when: - krikri used to leave it
    # undefined and fail the gate with "'kpg_task_0' is undefined".
    output.wont_include("'kpg_task_0' is undefined")
    output.must_include("\"msg\": \"ran\"")
    # Real's registered passing shape carries the msg the display omits
    # (live-verified vs 2.21.6).
    output.must_include("\"msg\": \"The arg spec validation passed\"")
  end

  it "registers a failing inline task's result under ignore_errors for a later when: gate" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n      register: kpg_task_1\n      ignore_errors: true\n    - name: gated on register\n      ansible.builtin.debug:\n        msg: ran\n      when: kpg_task_1 is not skipped\n",
    })

    status.exit_code.must_equal(0)
    output.wont_include("'kpg_task_1' is undefined")
    output.must_include("\"msg\": \"ran\"")
    output.must_include("ignored=1")
  end

  it "registers the passing inline task's result for later tasks (issue #1079)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str}\n        provided_arguments:\n          a: hello\n      register: val\n    - name: gated on the register\n      ansible.builtin.debug:\n        msg: \"{{ val.msg }}\"\n      when: val is not skipped\n",
    })

    # The kpg generator's register + when pairs (issue #1079) died with
    # "'val' is undefined" because only display/stats ran and the registered
    # var was never stored. Real registers the action's full return - msg
    # ("The arg spec validation passed") and validate_args_context included -
    # even though the ok line itself stays bare.
    status.exit_code.must_equal(0)
    output.must_include("The arg spec validation passed")
    output.must_include("failed=0")
  end

  it "registers the failing inline task's result under ignore_errors (issue #1079)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n      register: val\n      ignore_errors: true\n    - name: reads the registered failure\n      ansible.builtin.debug:\n        msg: \"{{ val.failed }}\"\n",
    })

    # A failed-but-ignored validation still registers (failed: true - the
    # kpg generator's follow-up tasks read the failure instead of an
    # undefined var), so the later task renders true rather than erroring.
    status.exit_code.must_equal(0)
    output.must_include("\"msg\": true")
    output.must_include("...ignoring")
    output.must_include("failed=0")
    output.must_include("ignored=1")
  end

  it "rejects an inline provided key the spec does not declare" do
    _, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n        provided_arguments:\n          b: nope\n      ignore_errors: true\n",
    })

    # Failed but ignored: real's UnsupportedError wording (the
    # arg-spec-validator shape has no "Unsupported parameters" prefix),
    # then "...ignoring", not a host halt.
    output.must_include("b. Supported parameters include: a.")
    output.must_include("...ignoring")
  end

  it "accepts the bare and ansible.legacy spellings of the inline task" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Short spelling\n      validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n        provided_arguments:\n          a: x\n    - name: Legacy spelling\n      ansible.legacy.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n        provided_arguments:\n          a: y\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("failed=0")
  end

  it "resolves an inline Jinja-string argument_spec at execution time" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    spec: {a: {type: str, required: True}}\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: \"{{ spec }}\"\n        provided_arguments:\n          a: z\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("failed=0")
  end

  it "fails a plain-string argument_spec with the action's Incorrect type brief (issue #764)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: 'validate_argument_spec #0'\n      ansible.builtin.validate_argument_spec:\n        argument_spec: ojgkdl\n      ignore_errors: true\n",
    })

    # Real 2.21.6: the action raises an AnsibleError that renders the
    # collapsed one-segment [ERROR] chain at the task's Origin, the
    # "Task failed: " brief in the fatal msg, then "...ignoring" - the
    # recap's ignored=1 (not ok) is what the generator's recap comparison
    # caught. A plain string rides real's chain templar unchanged, so even
    # a JSON-shaped one stays a tagged str.
    status.exit_code.must_equal(0)
    output.must_include("[ERROR]: Task failed: Incorrect type for argument_spec, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>")
    output.must_include("pb.yml:4:7")
    output.must_include("^ column 7")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Incorrect type for argument_spec, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>\"}")
    output.must_include("...ignoring")
    output.must_include("ignored=1")
    output.wont_include("ok: [localhost]")
  end

  it "names the resolved value's own class for each non-mapping argument_spec shape (issue #764)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    spec_str: ojgkdl\n  tasks:\n    - name: list spec\n      ansible.builtin.validate_argument_spec:\n        argument_spec: [a, b]\n      ignore_errors: true\n    - name: int spec\n      ansible.builtin.validate_argument_spec:\n        argument_spec: 3\n      ignore_errors: true\n    - name: bool spec\n      ansible.builtin.validate_argument_spec:\n        argument_spec: true\n      ignore_errors: true\n    - name: none spec\n      ansible.builtin.validate_argument_spec:\n        argument_spec: null\n      ignore_errors: true\n    - name: jinja resolving to string\n      ansible.builtin.validate_argument_spec:\n        argument_spec: \"{{ spec_str }}\"\n      ignore_errors: true\n",
    })

    # The class name follows the VALUE's type, not its content: bools ride
    # untagged, an explicit null is NoneType, ints/lists the tagged
    # subclasses, and a template resolving to a string fails as a tagged
    # str (live-verified vs 2.21.6).
    status.exit_code.must_equal(0)
    output.must_include("<class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>")
    output.must_include("<class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
    output.must_include("<class 'bool'>")
    output.must_include("<class 'NoneType'>")
    output.wont_include("ok: [localhost]")
    output.must_include("ignored=5")
  end

  it "reports NoneType when a template resolves argument_spec to null (issue #764)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    spec_none: null\n  tasks:\n    - name: none template spec\n      ansible.builtin.validate_argument_spec:\n        argument_spec: \"{{ spec_none }}\"\n      ignore_errors: true\n",
    })

    # A whole-span template resolving to null stays None, not the empty
    # string its text render produces (live-verified vs 2.21.6).
    status.exit_code.must_equal(0)
    output.must_include("[ERROR]: Task failed: Incorrect type for argument_spec, expected dict and got <class 'NoneType'>")
    output.must_include("ignored=1")
  end

  it "prints the inline task-origin block once for a var-value templating crash" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    badval: \"{{ undef_var_xyz }}\"\n  tasks:\n    - name: crash\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          badval: {type: str}\n      ignore_errors: true\n",
    })

    # Real 2.21.6 pins the ROLE form at Origin <unknown> with the action
    # repr; the INLINE form carries the task's own Origin and emits one
    # block (live-verified vs 2.21.6).
    status.exit_code.must_equal(0)
    output.must_include("[ERROR]: Task failed: 'undef_var_xyz' is undefined\n\nTask failed.\nOrigin: ")
    output.must_include("pb.yml:6:7")
    output.must_include("<<< caused by >>>\n\n'undef_var_xyz' is undefined\nOrigin: ")
    output.must_include("pb.yml:4:13")
    output.scan("[ERROR]: Task failed: 'undef_var_xyz' is undefined").size.must_equal(1)
    output.wont_include("Origin: <unknown>")
    output.wont_include("Module failed: Task failed:")
  end

  it "rejects a non-mapping provided_arguments with the action's Incorrect type brief (issue #1263)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: int provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: 49\n      ignore_errors: true\n    - name: string provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: hello\n      ignore_errors: true\n    - name: list provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: [a, b]\n      ignore_errors: true\n    - name: null provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: null\n      ignore_errors: true\n",
    })

    # Real's action plugin checks the provided_arguments type right after
    # argument_spec's (live-verified vs 2.21.6), so each shape fails with
    # its own Python class instead of validating the vars context alone -
    # the generator caught the recap as ok instead of ignored.
    status.exit_code.must_equal(0)
    output.must_include("[ERROR]: Task failed: Incorrect type for provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
    output.must_include("pb.yml:4:7")
    output.must_include("^ column 7")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Incorrect type for provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>\"}")
    output.must_include("Incorrect type for provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>")
    output.must_include("Incorrect type for provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>")
    output.must_include("Incorrect type for provided_arguments, expected dict and got <class 'NoneType'>")
    output.wont_include("ok: [localhost]")
    output.must_include("ignored=4")
  end

  it "resolves a Jinja-string provided_arguments and types the resolved value (issue #1263)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    provided: {a: hello}\n    provided_int: 7\n  tasks:\n    - name: templated dict provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n        provided_arguments: \"{{ provided }}\"\n    - name: templated int provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: \"{{ provided_int }}\"\n      ignore_errors: true\n",
    })

    # The dict check runs on the RESOLVED value (real templates the task's
    # args during finalization): a template yielding a mapping satisfies
    # the required option, one yielding an int fails as a tagged int
    # (live-verified vs 2.21.6).
    status.exit_code.must_equal(0)
    output.wont_include("missing required arguments: a")
    output.must_include("Incorrect type for provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
    output.must_include("ignored=1")
  end

  it "keeps a template's own value type instead of re-parsing its text (issue #1264)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  vars:\n    json_text: '{\"a\": 1}'\n    bool_text: 'true'\n    float_val: 1.5\n    bool_val: true\n  tasks:\n    - name: json-looking string template provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: \"{{ json_text }}\"\n      ignore_errors: true\n    - name: bool-looking string template provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: \"{{ bool_text }}\"\n      ignore_errors: true\n    - name: float provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: \"{{ float_val }}\"\n      ignore_errors: true\n    - name: bool provided\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: \"{{ bool_val }}\"\n      ignore_errors: true\n",
    })

    # Real templates the args and type-checks the RESULT, so a variable
    # holding the STRING '{"a": 1}' (or 'true') stays a tagged str and
    # fails instead of being read back as a container/bool; floats and
    # bools keep their own classes (live-verified vs 2.21.6).
    status.exit_code.must_equal(0)
    output.must_include("provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>")
    output.must_include("provided_arguments, expected dict and got <class 'ansible.module_utils._internal._datatag._AnsibleTaggedFloat'>")
    output.must_include("provided_arguments, expected dict and got <class 'bool'>")
    output.wont_include("missing required arguments")
    output.wont_include("ok: [localhost]")
    output.must_include("ignored=4")
  end

  it "still registers a failed provided_arguments type check (issue #1264)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: 'Validate_argument_spec #20.0'\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n        provided_arguments: 49\n      register: kpg_task_0\n      ignore_errors: true\n    - name: gated on the register\n      ansible.builtin.debug:\n        msg: ran\n      when: kpg_task_0 is not skipped\n",
    })

    # The action-level failure still lands the register, so a later
    # `when: <reg> is not skipped` gate runs its task instead of raising
    # an undefined-name error.
    status.exit_code.must_equal(0)
    output.must_include("...ignoring")
    output.must_include("ran")
    output.must_include("ignored=1")
  end

  it "labels a delegated inline task's result lines with the delegate (issue #1530)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n    - name: Validating arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec: {}\n      delegate_to: target2\n    - name: Failing arguments\n      ansible.builtin.validate_argument_spec:\n        argument_spec:\n          a: {type: str, required: true}\n      ignore_errors: true\n      delegate_to: target2\n",
    })

    # CallbackBase.host_label stamps `host -> delegate` from the task keyword
    # even for a controller-side action, so both the ok and the fatal line
    # read `[localhost -> target2]` (live-verified vs 2.21.6, which does not
    # require the delegate to be in inventory). The dedicated inline parser
    # dropped delegate_to:, so krikri printed a bare `[localhost]` - the kpg
    # generator's diff.
    status.exit_code.must_equal(0)
    output.must_include("ok: [localhost -> target2]")
    output.must_include("fatal: [localhost -> target2]: FAILED!")
    output.wont_include("ok: [localhost]\n")
    output.must_include("ignored=1")
  end

  it "prints the fact deprecation a spec option's own value trips (issue #2149)" do
    _, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => "argument_specs:\n  main:\n    short_description: Reads a fact\n    options:\n      nat_local_ip:\n        type: str\n      hostname_copy:\n        type: str\n",
      "roles/r1/defaults/main.yml"       => "---\nnat_local_ip: \"{{ ansible_default_ipv4.address | default(ansible_all_ipv4_addresses[0]) }}\"\nhostname_copy: \"{{ ansible_hostname }}\"\n",
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: true\n  roles:\n    - r1\n",
    })

    # Real's action templates the dict of spec values it collected out of
    # task_vars as ONE operation (get_args_from_task_vars), so the read is
    # attributed to the value's own declaration and the whole dict keeps
    # only its FIRST fact access - live-verified vs 2.21.6: two such options
    # print a single block, at the earlier declaration.
    output.must_include("Origin: ")
    output.must_include("roles/r1/defaults/main.yml:2:15")
    output.must_include("^ column 15")
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(1)
  end

  it "prints the fact deprecation a spec option's LIST value trips (issue #2481)" do
    _, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => "argument_specs:\n  main:\n    short_description: Reads a fact in a list\n    options:\n      packages:\n        type: list\n        elements: str\n",
      "roles/r1/defaults/main.yml"       => "---\npackages:\n  - apache2\n  - \"{{ 'python3' if ansible_python.version.major | int == 3 else 'python' }}-passlib\"\n",
      "roles/r1/tasks/main.yml"          => "---\n- name: Show a plain message\n  ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: true\n  roles:\n    - r1\n",
    })

    # systemli.apache24's `apache24_packages` is a spec option whose value is
    # a LIST with a fact-reading leaf. Real's action recurses into the
    # container while templating the collected spec values, so the block
    # prints - Origin'd at that leaf's own declaration - at the VALIDATING
    # task, before any role task runs. krikri registered only a STRING
    # value as the one being re-rendered, so a container's read had no
    # placeable Origin, stayed silent at the validation task and surfaced
    # at whichever later task first consumed the value (issue #2481,
    # live-verified vs 2.21.6).
    output.must_include("Origin: ")
    output.must_include("roles/r1/defaults/main.yml:4:5")
    output.must_include("^ column 5")
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(1)
    deprecation_at = output.index!("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
    role_task_at = output.index!("TASK [r1 : Show a plain message]")
    assert deprecation_at < role_task_at
  end

  it "origins a failing spec value at that option's own declaration (issue #2190)" do
    # Rheinwerk.update_postfix_config: every default naming the undefined
    # `SITE` fails with the same "'SITE' is undefined", so a scan for the
    # unique failing definition is ambiguous and prints none - while real
    # ansible tags the value it templates and points at THAT option's
    # declaration (live-verified vs 2.21.6 on the round's role).
    status, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => "argument_specs:\n  main:\n    short_description: Names an undefined site\n    options:\n      _postfix_domain:\n        type: str\n      _postfix_default_aliases:\n        type: str\n",
      "roles/r1/defaults/main.yml"       => "---\n_postfix_domain: \"{{ SITE.email.domain }}\"\n_postfix_default_aliases: \"{{ SITE.email.aliases }}\"\n",
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: false\n  roles:\n    - r1\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: 'SITE' is undefined")
    output.must_include("<<< caused by >>>\n\n'SITE' is undefined\nOrigin: ")
    output.must_include("roles/r1/defaults/main.yml:2:18")
    output.must_include("2 _postfix_domain: \"{{ SITE.email.domain }}\"")
    output.must_include("^ column 18")
    # The FIRST failing spec option is the one real templates first, so
    # the sibling definition failing alike never takes its place.
    output.wont_include("defaults/main.yml:3:")
  end

  it "origins a failing NESTED spec value at that leaf's own declaration (issue #2202)" do
    # Rheinwerk.update_sshd_config's defaults name the consumer's undefined
    # `CD_ENV` one level down, inside the `_sshd_krl` dict. Real's action
    # hands the collected spec values to the templar as ONE dict, and the
    # templar recurses, so the nested leaf fails the VALIDATION task and the
    # cause is Origin'd at that leaf's declaration (live-verified vs 2.21.6
    # on the round's role). Templating only the top-level value let the dict
    # through, passed validation, and surfaced the same error two tasks
    # later at the role's own block.
    status, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => "argument_specs:\n  main:\n    short_description: Nested undefined\n    options:\n      krl:\n        type: dict\n",
      "roles/r1/defaults/main.yml"       => "---\nkrl:\n  s3_key: \"cd.{{ CD_ENV.iaas.account }}/revoked_keys.krl\"\n  filename: /etc/ssh/revoked_keys.krl\n",
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: false\n  roles:\n    - r1\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: 'CD_ENV' is undefined")
    output.must_include("<<< caused by >>>\n\n'CD_ENV' is undefined\nOrigin: ")
    output.must_include("roles/r1/defaults/main.yml:3:11")
    output.must_include("^ column 11")
    output.wont_include("msg: hi")
  end

  it "reports a role spec's templated defaults rendered (issue #2510)" do
    # Real templates the WHOLE argument_spec while post-validating the
    # synthesized task's args, so the failure's argument_spec_data carries
    # RESOLVED values, and a default naming another templated default
    # resolves recursively through it (dborisov.zookeeper: the round's
    # `default: "apache-zookeeper-{{ zookeeper_version }}-bin.tar.gz"` and
    # the `{{ zookeeper_distro_file }}` URL built from it, live-verified vs
    # 2.21.6 on the round's role). The names they read come from the role's
    # own defaults, exactly as they did there.
    status, output = run_playbook("play.yml", {
      "roles/r1/meta/argument_specs.yml" => TEMPLATED_DEFAULTS_SPEC,
      "roles/r1/defaults/main.yml"       => "---\nversion: \"3.8.4\"\ndistro_file: \"app-{{ version }}-bin.tar.gz\"\nconf_dir: /etc/app\n",
      "roles/r1/tasks/main.yml"          => "---\n- ansible.builtin.debug:\n    msg: hi\n",
      "play.yml"                         => "- hosts: all\n  gather_facts: false\n  roles:\n    - r1\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("missing required arguments: required_one")
    output.must_include(%q("distro_file": {"default": "app-3.8.4-bin.tar.gz", "type": "str"}))
    output.must_include(%q("distro_url": {"default": "https://example.test/3.8.4/app-3.8.4-bin.tar.gz", "type": "str"}))
    output.must_include(%q("ssl_dir": {"default": "/etc/app/ssl", "type": "str"}))
    output.must_include(%q("java_env": {"default": {"LOG_DIR": "/etc/app/log"}, "type": "dict"}))
    output.wont_include("{{ version }}")
  end

  it "raises the action's required-argument error when argument_spec is absent (issue #2574)" do
    # Real's action plugin raises '"argument_spec" arg is required in args:
    # <finalized args repr>' before any type/option check. The repr is
    # alphabetical (TaskArgsFinalizer rebuilds args from a sorted key set),
    # so the YAML order (provided_arguments first) is not what it prints.
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n" \
                  "    - name: missing spec\n" \
                  "      ansible.builtin.validate_argument_spec:\n" \
                  "        provided_arguments:\n" \
                  "          x: 1\n" \
                  "        bogus_key: 2\n",
    })

    status.exit_code.must_equal(2)
    output.must_include(%q{[ERROR]: Task failed: "argument_spec" arg is required in args: {'bogus_key': 2, 'provided_arguments': {'x': 1}}})
    output.must_include("fatal: [localhost]: FAILED!")
    output.wont_include("Validation of arguments failed")
    output.wont_include("argument_errors")
  end

  it "reports choices and nested sub-spec errors in the validator's order (issue #2574)" do
    status, output = run_playbook("pb.yml", {
      "pb.yml" => "- hosts: all\n  gather_facts: false\n  tasks:\n" \
                  "    - name: nested\n" \
                  "      ansible.builtin.validate_argument_spec:\n" \
                  "        argument_spec:\n" \
                  "          state:\n" \
                  "            type: str\n" \
                  "            choices: [present, absent]\n" \
                  "          parent:\n" \
                  "            type: dict\n" \
                  "            options:\n" \
                  "              sub_num:\n" \
                  "                type: int\n" \
                  "        provided_arguments:\n" \
                  "          state: nope\n" \
                  "          parent:\n" \
                  "            sub_num: xx\n" \
                  "            bogus: 1\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("value of state must be one of: present, absent, got: nope")
    output.must_include(%(argument 'sub_num' is of type str found in 'parent'. and we were unable to convert to int))
    output.must_include("parent.bogus. Supported parameters include: sub_num.")
    # Top-level choices precede the nested walk, which precedes the
    # unsupported-parameters message.
    choices_at = output.index("value of state must be one of") || 0
    nested_at = output.index("found in 'parent'") || 0
    unsupported_at = output.index("parent.bogus. Supported parameters include") || 0
    (choices_at < nested_at).must_equal(true)
    (nested_at < unsupported_at).must_equal(true)
  end

  it "dumps the passing result's msg and context at -v and keeps the ok line bare by default (issue #2574)" do
    playbook = "- hosts: all\n  gather_facts: false\n  tasks:\n" \
               "    - name: Validating arguments\n" \
               "      ansible.builtin.validate_argument_spec:\n" \
               "        argument_spec:\n" \
               "          a: {type: str, default: x}\n" \
               "        provided_arguments:\n" \
               "          a: hello\n"
    status, output = run_playbook("pb.yml", {"pb.yml" => playbook})
    status.exit_code.must_equal(0)
    output.must_include("ok: [localhost]\n")
    output.wont_include("The arg spec validation passed")

    status, output = run_playbook_verbose("pb.yml", {"pb.yml" => playbook})
    status.exit_code.must_equal(0)
    output.must_include(%q{ok: [localhost] => {"changed": false, "msg": "The arg spec validation passed", "validate_args_context": {}}})
  end

  it "runs the implicit play-level validation task before the play's tasks (issue #2930)" do
    status, output = run_playbook("site.yml", {
      "site.meta.yml" => "argument_specs:\n  min:\n    options:\n      foo:\n        type: int\n        required: false\n",
      "site.yml"      => "- hosts: all\n  gather_facts: false\n  validate_argspec: min\n  tasks:\n    - debug: msg=\"task\"\n",
    })

    status.exit_code.must_equal(0)
    output.must_include("TASK [Validating arguments against arg spec min]")
    output.must_include("TASK [debug]")
    output.must_include("ok=2")
    validation_at = output.index("TASK [Validating arguments against arg spec min]") || 0
    debug_at = output.index("TASK [debug]") || 0
    (validation_at < debug_at).must_equal(true)
  end

  it "fails the play with the play validate_args_context when a required option is missing (issue #2930)" do
    status, output = run_playbook("site.yml", {
      "site.meta.yml" => "argument_specs:\n  req:\n    options:\n      foo:\n        type: int\n        required: true\n",
      "site.yml"      => "- hosts: all\n  gather_facts: false\n  validate_argspec: req\n  tasks:\n    - debug: msg=\"task\"\n",
    })

    status.exit_code.must_equal(2)
    output.must_include("TASK [Validating arguments against arg spec req]")
    output.must_include("missing required arguments: foo")
    output.must_include(%q("validate_args_context": {"argument_spec_name": "req", "name": "req", "path": ))
    output.must_include(%q("type": "play"}))
    output.wont_include("TASK [debug]")
  end

  it "refuses a play-level validate_argspec with no playbook meta file (issue #2930)" do
    status, output = run_playbook("site.yml", {
      "site.yml" => "- hosts: all\n  gather_facts: false\n  validate_argspec: min\n  tasks:\n    - debug: msg=\"task\"\n",
    })

    status.exit_code.must_equal(4)
    output.must_include("Error processing keyword 'validate_argspec': A playbook meta file is required. Considered:")
    output.must_include("site.meta.yml")
    output.must_include("site.meta.yaml")
    output.must_include("site.meta.json")
    output.must_include("site.meta\n")
    output.wont_include("TASK [debug]")
  end
end
