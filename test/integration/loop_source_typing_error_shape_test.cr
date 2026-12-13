require "../minitest_helper"
require "file_utils"

# The [ERROR] console shapes + registered msgs of loop sources that ARE
# defined but resolve to the wrong type, live-verified against
# ansible-core 2.19.11 (round 5410000, badsectorlabs.ludus_vulhub; local
# 2.19.11 probes re-confirmed every shape below):
#
# - a defined-null `loop:` fails the task with its own bare [ERROR]
#   block ("The `loop` value must resolve to a 'list', not 'NoneType'.")
#   whose Origin points at the loop keyword's VALUE token (not the task
#   name, not the `loop:` key itself), plus the fixed tail line
#   "Provide a list of items/templates, or a template resolving to a
#   list." - and the registered fatal msg is the BARE text, with no
#   "Task failed:" prefix and no "Module failed:" middle;
# - that type error is NEVER when:-shielded (real fails the task even
#   behind `when: false`, where the same when: skips an UNDEFINED
#   source);
# - same verdict inside a block: whose own when: is false, and behind an
#   include_tasks:;
# - a `with_dict:` over a null rides the lookup plugin's own type
#   refusal channel ("The lookup plugin 'dict' failed: ... got 'None'
#   of type <class 'NoneType'>)", Origin: <unknown> + invoke_lookup()),
#   also with a bare registered msg;
# - a `with_items:` over a null keeps real's own scalar-wrapping
#   leniency (one iteration with item=None, success), and a `with_list:`
#   does the same even when the null hides behind a filter chain
#   (`| default([])` leaves a DEFINED null alone - issue #1390).
#
# This engine used to (a) treat the defined-null loop as empty and skip
# (when:-shielding swallowed the type error) and (b) print the
# triple-wrapped "Task failed: Module failed: Task failed: ..." chain
# with the prefixed registered msg where real prints the bare block.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private PLAY_HEADER = [
  "---",
  "- hosts: localhost",
  "  gather_facts: false",
  "  connection: local",
  "  vars:",
  "    nullv: null",
  "    usef: false",
  "  tasks:",
]

# A second task after the failing one - the play halts at the failure and
# `msg: AFTER` must never appear.
private AFTER_TASK = ["    - ansible.builtin.debug:", "        msg: AFTER"]

describe "loop: source typing errors" do
  # Writes the playbook (plus optional same-directory sidecar files) and
  # runs it. Returns (success?, output, playbook path).
  private def run_play_file(yaml : String, sidecars : Hash(String, String) = {} of String => String, extra_args : Array(String) = [] of String) : {Bool, String, String}
    path = PluginSpecHelper.tmp_path("loop-typing-error-#{Random::Secure.hex(4)}.yml")
    File.write(path, yaml)
    dir = File.dirname(path)
    sidecars.each { |name, content| File.write(File.join(dir, name), content) }
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY] + extra_args + [path], output: output, error: output, input: IO::Memory.new)
    {status.success?, output.to_s, File.expand_path(path)}
  ensure
    File.delete(path) if path && File.exists?(path)
    sidecars.try &.each do |name, _|
      file = File.join(File.dirname(path.not_nil!), name)
      File.delete(file) if File.exists?(file)
    end
  end

  # The standard single-task play - the `loop:` value token lands at
  # line 12, column 9 (6-space task-key indent, the round's own role
  # task shape), so the context/caret block is fully predictable.
  it "prints real's exact bare [ERROR] block + tail and registers the bare msg for a defined-null loop" do
    success, output, path = run_play_file((PLAY_HEADER + [
      "    - name: null loop task",
      "      ansible.builtin.debug:",
      "        msg: \"static text\"",
      "      loop: \"{{ nullv }}\"",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include(
      "[ERROR]: The `loop` value must resolve to a 'list', not 'NoneType'.\n" \
      "Origin: #{path}:12:13\n" \
      "\n" \
      "10       ansible.builtin.debug:\n" \
      "11         msg: \"static text\"\n" \
      "12       loop: \"{{ nullv }}\"\n" \
      "               ^ column 13\n" \
      "\n" \
      "Provide a list of items/templates, or a template resolving to a list.\n")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"The `loop` value must resolve to a 'list', not 'NoneType'.\"}")
    output.wont_include("Task failed: The `loop` value")
    output.wont_include("Module failed: The `loop` value")
    output.must_include("failed=1")
    output.wont_include("AFTER")
  end

  # Behind `when: false`: real still fails - the loop keyword's type
  # error is raised at task finalization, before any when: verdict
  # (while the same when: skips an UNDEFINED source - the next test).
  it "fails a defined-null loop even behind when: false" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: null loop behind when",
      "      ansible.builtin.debug:",
      "        msg: \"static text\"",
      "      loop: \"{{ nullv }}\"",
      "      when: usef",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include("The `loop` value must resolve to a 'list', not 'NoneType'.")
    output.must_include("Provide a list of items/templates, or a template resolving to a list.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"The `loop` value must resolve to a 'list', not 'NoneType'.\"}")
    output.wont_include("AFTER")
  end

  # Regression: an UNDEFINED loop source behind when: false still skips
  # (round174 scenario 7) - the un-shielding is scoped to the type
  # error, the undefined reference keeps its when:-consulted channel.
  it "still skips an undefined loop behind when: false" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: undefined loop behind when",
      "      ansible.builtin.debug:",
      "        msg: \"static text\"",
      "      loop: \"{{ nope }}\"",
      "      when: usef",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(true)
    output.must_include("skipping: [localhost]")
    output.must_include("AFTER")
    output.must_include("failed=0")
  end

  # A null loop inside a BLOCK whose when: is false (inherited False):
  # real fails the child with the same shape, never skipping.
  it "fails a defined-null loop inside a when:-false block" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - block:",
      "        - name: null loop in block",
      "          ansible.builtin.debug:",
      "            msg: \"static text\"",
      "          loop: \"{{ nullv }}\"",
      "      when: false",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include("The `loop` value must resolve to a 'list', not 'NoneType'.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"The `loop` value must resolve to a 'list', not 'NoneType'.\"}")
    output.wont_include("AFTER")
  end

  # include_tasks: with a null loop: - real fails the include task
  # itself, before any included file is entered (same Origin shape).
  it "fails a defined-null include_tasks: loop" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: null include loop",
      "      ansible.builtin.include_tasks: included-tasks.yml",
      "      loop: \"{{ nullv }}\"",
    ] + AFTER_TASK).join("\n") + "\n",
      {"included-tasks.yml" => "---\n- name: child\n  ansible.builtin.debug:\n    msg: child\n"})

    success.must_equal(false)
    output.must_include("The `loop` value must resolve to a 'list', not 'NoneType'.")
    output.must_include("Provide a list of items/templates, or a template resolving to a list.")
    # include_tasks is not a debug: action, so its fatal keeps changed -
    # the module-keyed dump rule (see loop_source_error_result).
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"The `loop` value must resolve to a 'list', not 'NoneType'.\"}")
    output.wont_include("msg: child")
  end

  # A non-list scalar loop: source (here the `usef: false` bool, a
  # defined value like the round's NoneType source) keeps its own
  # non-list type error, now bare with the same block shape (the
  # wording family was already pinned by loop_source_list_type_test).
  it "gives a scalar loop: the bare msg and the same [ERROR] shape" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: scalar loop task",
      "      ansible.builtin.debug:",
      "        msg: \"static text\"",
      "      loop: \"{{ usef }}\"",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include("The `loop` value must resolve to a 'list', not 'bool'.")
    output.must_include("Provide a list of items/templates, or a template resolving to a list.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"The `loop` value must resolve to a 'list', not 'bool'.\"}")
    output.wont_include("Task failed: The `loop` value")
  end

  # with_dict: keeps the lookup plugin's own type-refusal channel
  # (NOT the `loop:` TypeError block): Origin: <unknown> +
  # invoke_lookup(), bare registered msg, failed=1.
  it "fails a with_dict: over a defined null with the dict lookup's own refusal shape" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: null dict loop",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item.key }}\"",
      "      with_dict: \"{{ nullv }}\"",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include(
      "[ERROR]: The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'None' of type <class 'NoneType'>)")
    output.must_include("Origin: <unknown>")
    output.must_include("invoke_lookup()")
    output.must_include(
      "fatal: [localhost]: FAILED! => {\"msg\": \"The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'None' of type <class 'NoneType'>)\"}")
    output.wont_include("Task failed: The lookup plugin 'dict' failed")
    output.must_include("failed=1")
    output.wont_include("AFTER")
  end

  # with_dict: given as a LIST of dicts (damianlewis.octobercms's own
  # configure-app.yml): the list is the dict lookup's terms, so each
  # element is one dictionary whose entries become {'key','value'} items.
  # The old parse only recognized the hash form - the list form fell
  # through every branch and ran the task ONCE with `item` unbound
  # ("'item' is undefined" at arg finalization) where real iterates the
  # elements (live-verified vs ansible-core 2.21.6).
  it "iterates a with_dict: LIST of dicts one item per element" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: list-of-dicts dict loop",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item.key }}={{ item.value }}\"",
      "      with_dict:",
      "        - name: \"\\\\g<current_value>\"",
      "        - timezone: \"\\\\g<current_value>\"",
      "    - name: multi-key element loop",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item.key }}={{ item.value }}\"",
      "      with_dict:",
      "        - a: 1",
      "          b: 2",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(true)
    output.must_include("ok: [localhost] => (item={'key': 'name', 'value': '\\\\g<current_value>'})")
    output.must_include("ok: [localhost] => (item={'key': 'timezone', 'value': '\\\\g<current_value>'})")
    output.must_include("msg\": \"a=1\"")
    output.must_include("msg\": \"b=2\"")
    output.must_include("failed=0")
    output.must_include("AFTER")
  end

  # A non-dictionary element of a literal with_dict: list fails the WHOLE
  # task at the dict lookup's own refusal - the lookup validates every
  # term before any item is produced, so the task never runs partially.
  it "fails a with_dict: list with a non-dictionary term at the dict lookup's own refusal shape" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: scalar-term dict loop",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_dict:",
      "        - name: 1",
      "        - scalar",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(false)
    output.must_include(
      "[ERROR]: The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'scalar' of type <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>)")
    output.must_include("Origin: <unknown>")
    output.must_include("invoke_lookup()")
    output.must_include(
      "fatal: [localhost]: FAILED! => {\"msg\": \"The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'scalar' of type <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>)\"}")
    output.wont_include("Task failed: The lookup plugin 'dict' failed")
    output.must_include("failed=1")
    output.wont_include("AFTER")
  end

  # A BARE scalar with_dict: source is ONE literal lookup TERM, never a
  # variable name: ansible's listify_lookup_plugin_terms runs with
  # convert_bare=False, so the text itself reaches the dict lookup and is
  # refused as a non-Mapping - even when a variable of that name holds a
  # real dict (mickengland.ldap-auth-client's own
  # `with_dict: ldap_auth_config`, issue #1597, live-verified vs
  # ansible-core 2.21.6). The old parse matched no branch at all, so the
  # task ran ONCE with `item` unbound ("'item' is undefined" at arg
  # finalization) where real fails the lookup.
  it "fails a bare scalar with_dict: at the dict lookup's own refusal shape" do
    success, output, _pb = run_play_file(<<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          ldap_auth_config:
            dbrootlogin:
              type: boolean
        tasks:
          - name: set debconf variables
            ansible.builtin.debug:
              msg: "{{ item.key }}"
            with_dict: ldap_auth_config
      YAML

    success.must_equal(false)
    output.must_include(
      "[ERROR]: The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'ldap_auth_config' of type <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>)")
    output.must_include("Origin: <unknown>")
    output.must_include("invoke_lookup()")
    output.must_include(
      "fatal: [localhost]: FAILED! => {\"msg\": \"The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got 'ldap_auth_config' of type <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>)\"}")
    output.wont_include("'item' is undefined")
    output.wont_include("Task failed: The lookup plugin 'dict' failed")
    output.must_include("failed=1")
  end

  # Every other bare scalar term gets the same refusal, with the class
  # real's templar tags the term as: str/int/float ride the internal
  # tagged classes, bool does not (live-verified vs ansible-core 2.21.6).
  it "names the tagged class of each bare scalar with_dict: term" do
    success, output, _pb = run_play_file(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict: 5
            ignore_errors: true
          - ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict: true
            ignore_errors: true
      YAML

    success.must_equal(true)
    output.must_include("got '5' of type <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>)")
    output.must_include("got 'True' of type <class 'bool'>)")
    output.must_include("ignored=2")
  end

  # volker-raschek.git's `with_dict:\n  - "{{ git_users }}"` (issue #2345):
  # the array-wrapped source's explicit YAML list is itself ONE lookup term,
  # and lookup/dict.py reports a templated list term's class as ansible's
  # lazy template container, not the plain 'list' this engine printed. The
  # refusal rides the same bodyless lookup block every other non-Mapping
  # term gets.
  it "refuses an array-wrapped templated with_dict: list as ansible's lazy template list" do
    success, output, _pb = run_play_file(<<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          git_users: []
        tasks:
          - name: Configure git
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict:
              - "{{ git_users }}"
          - ansible.builtin.debug:
              msg: AFTER
      YAML

    success.must_equal(false)
    output.must_include(
      "[ERROR]: The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got '[]' of type <class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>)")
    output.must_include("Origin: <unknown>")
    output.must_include("invoke_lookup()")
    output.must_include(
      "fatal: [localhost]: FAILED! => {\"msg\": \"The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got '[]' of type <class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>)\"}")
    output.wont_include("<class 'list'>")
    output.wont_include("Task failed: The lookup plugin 'dict' failed")
    output.must_include("failed=1")
    output.wont_include("AFTER")
  end

  # The other two routes into lookup/dict.py's refusal, both of which used
  # to diverge here: a with_dict: FILTER CHAIN resolving to a scalar printed
  # the "Task failed:"-prefixed conditional chain instead of the lookup's
  # own bodyless block, and an array-wrapped templated SCALAR source bound
  # no loop item at all (the task then died on "'item' is undefined" where
  # real refuses the term).
  it "refuses a filter-chain and an array-wrapped templated scalar with_dict: term at the lookup's own refusal shape" do
    success, output, _pb = run_play_file(<<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          scalar_var: hello
        tasks:
          - name: filter-chain term
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict: "{{ scalar_var | upper }}"
            ignore_errors: true
          - name: array-wrapped scalar term
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict:
              - "{{ scalar_var }}"
            ignore_errors: true
      YAML

    success.must_equal(true)
    output.wont_include("Task failed: The lookup plugin 'dict' failed")
    output.wont_include("'item' is undefined")
    output.scan(/\[ERROR\]: The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got '(?:HELLO|hello)' of type <class 'ansible\.module_utils\._internal\._datatag\._AnsibleTaggedStr'>\)/).size.must_equal(2)
    output.must_include("ignored=2")
  end

  # Python's str() of a container is its repr(): a refused list term prints
  # single-quoted with ", " separators, not this engine's compact JSON
  # (live-verified vs 2.21.6 on a literal nested-list term).
  it "renders a refused container with_dict: term the way Python's str() does" do
    success, output, _pb = run_play_file(<<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: literal list term
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_dict:
              - [1, 2]
      YAML

    success.must_equal(false)
    output.must_include(
      "got '[1, 2]' of type <class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>)")
    output.wont_include("got '[1,2]'")
  end

  # The issue's own check-mode shape (round29906962): a replace: whose
  # regexp templates `item` over a with_dict: LIST, target file missing -
  # real fails each ITEM with the module's own "Path ... does not exist !"
  # (rc 257); the unbound-`item` bug failed the whole task at arg
  # finalization ("Error while resolving value for 'regexp': 'item' is
  # undefined") before any item ever ran.
  it "finalizes a looped replace:'s args per item in check mode instead of failing on unbound item" do
    success, output, _ = run_play_file(([
      "---",
      "- hosts: localhost",
      "  gather_facts: false",
      "  connection: local",
      "  tasks:",
      "    - name: Configure application name and timezone",
      "      ansible.builtin.replace:",
      "        path: #{PluginSpecHelper.tmp_path("no-such-#{Random::Secure.hex(4)}.php")}",
      "        regexp: \"(?P<start>'{{ item.key }}'\\\\s*=>\\\\s*'?)(?P<current_value>.*?)(?P<end>'?,)\"",
      "        replace: \"\\\\g<start>{{ item.value }}\\\\g<end>\"",
      "      with_dict:",
      "        - name: \"\\\\g<current_value>\"",
      "        - timezone: \"\\\\g<current_value>\"",
    ]).join("\n") + "\n", extra_args: ["--check"])

    success.must_equal(false)
    output.wont_include("'item' is undefined")
    output.wont_include("Finalization of task args")
    output.must_include("ok=0")
    output.must_include("failed=1")
    output.scan(/failed: \[localhost\] \(item=\{'key': '(?:name|timezone)', 'value': '\\\\g<current_value>'\}\) => \{.*"msg": "Path [^"]* does not exist !", "rc": 257\}\n/).size.must_equal(2)
  end

  # with_items:'s own scalar-wrapping leniency survives: a defined null
  # is one iteration with item=None, success, not a failure.
  it "keeps with_items:'s scalar-wrapping for a defined null" do
    success, output, _ = run_play_file((PLAY_HEADER + [
      "    - name: null items loop",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_items: \"{{ nullv }}\"",
    ] + AFTER_TASK).join("\n") + "\n")

    success.must_equal(true)
    output.must_include("ok: [localhost] => (item=None)")
    output.must_include("AFTER")
    output.must_include("failed=0")
    output.wont_include("must resolve to a 'list'")
  end

  # Bare scalar loop sources (janneojala.strongswan round 5410000:
  # `with_items: strongswan`; probed vs 2.19.11 2026-10-10):
  # - with_items:/with_list: on a bare scalar = ONE literal item
  # - loop: on a bare scalar fails the typing check with 'str'
  it "with_items on a bare string loops once with the literal" do
    _ok, output, _pb = run_play_file(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "ITEM|{{ item }}"
            with_items: strongswan
      YAML
    output.must_include("ITEM|strongswan")
  end

  it "with_list on a bare string loops once with the literal" do
    _ok, output, _pb = run_play_file(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "WL|{{ item }}"
            with_list: strongswan
      YAML
    output.must_include("WL|strongswan")
  end

  # andiveloper.hadoop (issue #1390): `with_list: "{{ pkgs | default([]) }}"`
  # where `pkgs` is DEFINED as null - `default([])` only replaces an
  # undefined name, so the lookup term stays None. Ansible listifies that
  # non-iterable term to ONE item, runs the task once with `item=None` and
  # lets the task's own when: skip it (live-verified vs ansible-core 2.21.6
  # locally: `skipping: [localhost] => (item=None)` then
  # `skipping: [localhost]`, exit 0). This engine raised the `loop:` type
  # error instead and failed the play with "not 'NoneType'".
  it "with_list over a defined null behind a filter chain wraps to one item" do
    ok, output, _pb = run_play_file(<<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          sample_pkgs: null
        tasks:
          - ansible.builtin.debug:
              msg: "WLN|{{ item }}"
            when: sample_pkgs != None
            with_list: "{{ sample_pkgs | default([]) }}"
      YAML

    ok.must_equal(true)
    output.must_include("skipping: [localhost] => (item=None)")
    output.must_include("failed=0")
    output.wont_include("WLN|")
    output.wont_include("must resolve to a 'list'")
  end

  it "with_items on a bare int loops once with the int" do
    _ok, output, _pb = run_play_file(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "WI|{{ item }}"
            with_items: 5
      YAML
    output.must_include("WI|5")
  end

  it "loop on a bare string fails the typing check with 'str'" do
    _ok, output, _pb = run_play_file(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "LP|{{ item }}"
            loop: strongswan
      YAML
    output.must_include("The `loop` value must resolve to a 'list', not 'str'.")
    output.wont_include("is undefined")
  end
end
