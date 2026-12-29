require "../minitest_helper"

# ansible-core 2.21.6's set_fact action plugin (live-verified; the shapes
# below were originally captured against 2.19.11 in the krikri repo's
# output-parity sweep, round sweep10/000016 + probe playbooks):
#
# - `cacheable:` is popped FIRST and run through convert_bool.boolean()
#   with strict=True - any value outside Ansible's BOOLEANS set fails the
#   whole task with
#   "The value '<x>' is not a valid boolean. Valid booleans include: ..."
#   (a plain TypeError: the fatal msg carries the "Task failed: " brief
#   prefix, the [ERROR] block is the single collapsed segment).
# - every remaining KEY is validated with validate_variable_name() in
#   insertion order; the first invalid one fails with
#   "Invalid variable name '<key>'." - an AnsibleError whose cause chain
#   cannot collapse: the block's second segment points at the key's own
#   Origin and carries Ansible's variable-name help text.
# - no key/value pairs at all fails with
#   "No key/value pairs provided, at least one is required for this action
#   to succeed" (an AnsibleActionFail: NO "Task failed: " prefix in the
#   fatal msg).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("set-fact-cacheable", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "set_fact cacheable/keys match Ansible 2.21.6 validation" do
  it "fails a non-boolean cacheable string with Ansible's strict message" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf bad
            set_fact:
              cacheable: esfzey
              key_value: zmsyhk
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: The value 'esfzey' is not a valid boolean. Valid booleans include: " +
                        "'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: The value 'esfzey' is not a valid boolean.")
    output.must_include("...ignoring")
    output.must_include("ignored=1")
    # the collapsed shape: no second segment for this failure class
    output.wont_include("<<< caused by >>>")
  end

  it "fails a native int cacheable and a native list cacheable like real" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf int
            set_fact:
              cacheable: 5
            ignore_errors: true
          - name: sf list
            set_fact:
              cacheable: []
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("The value '5' is not a valid boolean.")
    output.must_include("The value '[]' is not a valid boolean.")
  end

  it "still accepts a boolean cacheable and stores the facts" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf ok
            set_fact:
              cacheable: true
              key_value: zmsyhk
          - debug:
              var: key_value
      YAML

    status.success?.must_equal(true)
    output.must_include("\"key_value\": \"zmsyhk\"")
    output.wont_include("not a valid boolean")
  end

  it "fails an invalid variable-name key with the two-level block and help text" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf dotted
            set_fact:
              a.b: xyz
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: Invalid variable name 'a.b'.")
    output.must_include("<<< caused by >>>")
    output.must_include("Invalid variable name 'a.b'.")
    output.must_include("Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores.")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Invalid variable name 'a.b'.\"}")
  end

  it "fails an empty set_fact with Ansible's no-pairs message (no Task-failed prefix)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf empty
            set_fact:
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: No key/value pairs provided, at least one is required for this action to succeed")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"No key/value pairs provided, at least one is required for this action to succeed\"}")
    output.wont_include("Invalid variable name")
  end
end

describe "set_fact non-string keys name their YAML type (issue #2673)" do
  # Live-verified vs ansible-core 2.21.6: validate_variable_name names a
  # non-string key's type ('1' of type 'int', 'True' of type 'bool',
  # 'None' of type 'NoneType', '1.5' of type 'float'), bool/null display
  # through Python str() (never the YAML "true"/"" spellings - null used
  # to report '' here), a bool cause prints `Origin: <unknown>` plus the
  # key text, and a None cause joins the help text to the message line
  # with no Origin at all. A quoted '1' stays typeless, and same-type
  # multi-key order is real's numeric sorted() (2 before 10), not YAML
  # order. The full byte transcripts live in the divergence corpus case
  # 2673-set-fact-key-types; these assertions pin the residual shapes
  # the corpus cannot carry (a date key names no display at all, a
  # templated key's Origin is its own template line).
  it "names int bool null float date and bigint keys with their types" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf int
            set_fact: {1: 2}
            ignore_errors: true
          - name: sf bool
            set_fact: {true: 2}
            ignore_errors: true
          - name: sf null
            set_fact: {null: 2}
            ignore_errors: true
          - name: sf float
            set_fact: {1.5: 2}
            ignore_errors: true
          - name: sf date
            set_fact: {2026-01-01: 2}
            ignore_errors: true
          - name: sf big
            set_fact: {99999999999999999999999: 2}
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: Invalid variable name '1' of type 'int'.")
    output.must_include("[ERROR]: Task failed: Invalid variable name 'True' of type 'bool'.")
    output.must_include("Invalid variable name 'True' of type 'bool'.\nOrigin: <unknown>\n\nTrue\n")
    output.must_include("[ERROR]: Task failed: Invalid variable name 'None' of type 'NoneType'.")
    output.must_include("Invalid variable name 'None' of type 'NoneType'. Variable names must be strings starting")
    output.must_include("[ERROR]: Task failed: Invalid variable name '1.5' of type 'float'.")
    output.must_include("[ERROR]: Task failed: Invalid variable name of type 'date'.")
    output.must_include("[ERROR]: Task failed: Invalid variable name '99999999999999999999999' of type 'int'.")
    output.wont_include("Invalid variable name 'true' of type")
    output.wont_include("Invalid variable name '' of type")
  end

  it "keeps a quoted numeric key typeless and orders same-type keys numerically" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf strnum
            set_fact: {'1': 2}
            ignore_errors: true
          - name: sf two ints
            set_fact: {10: 1, 2: 2}
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: Invalid variable name '1'.")
    output.wont_include("Invalid variable name '1' of type")
    output.must_include("[ERROR]: Task failed: Invalid variable name '2' of type 'int'.")
  end

  it "names a templated key's rendered type at the template's own Origin" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf literal first
            set_fact: {1: 2}
            ignore_errors: true
          - name: sf templated
            set_fact: {"{{ 1 }}": 2}
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: Invalid variable name '1' of type 'int'.")
    # The templated task's cause points at its own "{{ 1 }}" line, not
    # at the earlier literal {1: 2} task's key: the excerpt under the
    # second cause shows the template text itself.
    output.must_include(%("{{ 1 }}": 2))
  end
end

describe "set_fact/set_stats date/datetime keys point their cause at the key (issue #3626)" do
  # Live-verified vs ansible-core 2.21.6 (divergence corpus case
  # 3626-date-datetime-facts-keys): a YAML date/datetime mapping key in
  # set_fact or set_stats data names its type with no quoted display
  # ("Invalid variable name of type 'date'."), and like int/float the
  # loader tags the key with an Origin, so the second block segment points
  # at the key's own position and carries the variable-name help text.
  it "names date and datetime keys and points the caused-by Origin at the key" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: sf date key
            set_fact: {2026-03-10: value}
            ignore_errors: true
          - name: sf datetime key
            set_fact: {2026-03-10 01:02:03: value}
            ignore_errors: true
          - name: ss date key
            set_stats:
              data: {2026-03-10: value}
            ignore_errors: true
          - name: ss datetime key
            set_stats:
              data: {2026-03-10 01:02:03: value}
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[ERROR]: Task failed: Invalid variable name of type 'date'.")
    output.must_include("[ERROR]: Task failed: Invalid variable name of type 'datetime'.")
    output.must_include("<<< caused by >>>")
    output.must_include("Invalid variable name of type 'date'.\nOrigin:")
    output.must_include("Invalid variable name of type 'datetime'.\nOrigin:")
    output.must_include("Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores.")
    # the key-level Origin excerpt shows the offending key line itself
    output.must_include("set_fact: {2026-03-10: value}")
    output.must_include("set_fact: {2026-03-10 01:02:03: value}")
    output.must_include("data: {2026-03-10: value}")
    output.must_include("data: {2026-03-10 01:02:03: value}")
    output.wont_include("Invalid variable name '2026-03-10'")
  end
end
