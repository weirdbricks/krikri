require "../minitest_helper"

# Issue #111: ansible-core 2.19.11 labels a non-boolean conditional error
# with " at '<file>:<line>:<col>'" for compound expressions too. An and/or
# chain points at the defining position of the variable operand that decided
# it; a filter result is a fresh value, labelled with the when: token.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("strict-conditionals-origin", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s, playbook}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "strict conditional origin for compound expressions" do
  it "labels an and-chain with the deciding variable's defining position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        nvm_dir: ""
        nvm_profile: ""
      tasks:
        - fail:
          when: nvm_dir and not nvm_profile
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'str' at '#{playbook}:5:14'. Conditionals must have a boolean result.")
  end

  it "labels an and-chain with quoted comparison operands after the deciding variable" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        nvm_dir: ""
        nvm_profile: ".bashrc"
        nvm_install: "wget"
      tasks:
        - fail:
          when: nvm_dir and nvm_profile == '.bashrc' and nvm_install != 'git'
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'str' at '#{playbook}:5:14'. Conditionals must have a boolean result.")
  end

  # Issue #370: `X is defined` yields a bool the chain passes through, so
  # real labels the surviving bare operand's defining position, not the
  # when: token.
  it "labels an X is defined and X chain with the defining variable's position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        proj_dir: /tmp/krikri-issue-370-proj
      tasks:
        - fail:
          when: proj_dir is defined and proj_dir
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'str' at '#{playbook}:5:15'. Conditionals must have a boolean result.")
  end

  it "labels a parenthesized X is defined and X chain with the defining variable's position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        flag: "yes"
      tasks:
        - fail:
          when: (flag is defined ) and (flag)
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'str' at '#{playbook}:5:11'. Conditionals must have a boolean result.")
  end

  it "labels a filter result with the when: token position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        lst: []
      tasks:
        - fail:
          when: lst | d([], true)
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'list' at '#{playbook}:8:13'. Conditionals must have a boolean result.")
  end

  # Issue #342: a YAML null has no origin tag in real 2.19 - its strict
  # check reports `at '<unknown>'`, no file position, while the chain's
  # own tracing Origin: block keeps the when: token position.
  it "labels a bare null variable's error with '<unknown>'" do
    status, output, _playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        nullvar:
      tasks:
        - fail:
          when: nullvar
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'NoneType' at '<unknown>'. Conditionals must have a boolean result.")
    output.must_include("\"msg\": \"Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'NoneType' at '<unknown>'. Conditionals must have a boolean result.\"")
  end

  it "labels a null variable in a compound clause with '<unknown>'" do
    status, output, _playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        users_group:
      tasks:
        - fail:
          when: users_group is defined and users_group
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'NoneType' at '<unknown>'. Conditionals must have a boolean result.")
  end

  # Issue #1349 (idealista.php_role): a block-tag `set_fact:` template
  # (`{% if x %}True{% endif %}`) leaves a plain STRING in variable
  # storage - real ansible-core only keeps an expression's native type
  # for a whole-value `{{ }}` template - so "False" is truthy text
  # there. `not php_is_installed` is therefore False under `or` and the
  # chain walks on to php_new_version, whose own "True" string is what
  # real labels the failure with (verified live against 2.21.6; the
  # pre-fix engine stopped at the `not` operand and ran the task).
  it "walks past a false-looking 'not' operand to the string operand that decides" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        php_reinstall: false
        php_version: 7.4.2
      tasks:
        - name: PHP | Set installed fact
          set_fact:
            php_is_installed: "{% if false %}True{% else %}False{% endif %}"
        - name: PHP | Set new version fact
          set_fact:
            php_new_version: "{% if php_version not in 'nope' %}True{% else %}False{% endif %}"
        - name: PHP | Install
          fail:
            msg: install
          when: php_reinstall or not php_is_installed or php_new_version
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'str' at '#{playbook}:13:26'. Conditionals must have a boolean result.")
  end

  it "skips a 'not' on a block-tag set_fact string whose text reads False" do
    status, output, _playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: set flag
          set_fact:
            php_is_installed: "{% if false %}True{% else %}False{% endif %}"
        - name: gated
          debug:
            msg: must not run
          when: not php_is_installed
    YAML

    status.success?.must_equal(true)
    output.must_include("skipping: [localhost]")
    output.wont_include("must not run")
    output.must_include("failed=0")
  end

  # Issue #2195 (mdsketch.teleport): a value a runtime `from_yaml` parse
  # produced is tagged with its position inside the PARSED DOCUMENT, and
  # because a parsed string has no file behind it the tag prints as
  # `<unknown>:<line>:<col>`. The role's `old_conf` comes from
  # `slurp | b64decode | from_yaml` and its `when:` tests
  # `old_conf.teleport.auth_token | string` - live-verified vs 2.21.6,
  # real labels the failure with the auth_token VALUE token's position in
  # the parsed config (`<unknown>:4:15`), not the when: token.
  it "labels a when: on a from_yaml leaf with the parsed document position" do
    status, output, _playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        cfg_text: |
          ---
          version: v3
          teleport:
            auth_token: ""
            ca_pin: ""
      tasks:
        - name: Set the precedent configuration as a fact.
          set_fact:
            old_conf: "{{ cfg_text | from_yaml }}"
        - name: Set fact teleport_auth_token from precedent configuration
          set_fact:
            teleport_auth_token: "{{ old_conf.teleport.auth_token }}"
          when:
            - old_conf.teleport.auth_token is defined
            - old_conf.teleport.auth_token | string
            - not teleport_auth_token | string
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'str' at '<unknown>:4:15'. Conditionals must have a boolean result.")
  end

  # The same leaf through a filter that BUILDS a new value: real keeps no
  # parse tag on it, so the when: token is the origin (live-verified vs
  # 2.21.6 - `| string` over an already-str value is a pass-through and
  # keeps `<unknown>:4:15`, `| trim` does not).
  it "keeps the when: token for a rebuild filter over a from_yaml leaf" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        cfg_text: |
          ---
          version: v3
          teleport:
            auth_token: ""
      tasks:
        - name: Set the precedent configuration as a fact.
          set_fact:
            old_conf: "{{ cfg_text | from_yaml }}"
        - name: Test the trimmed token
          debug:
            msg: hi
          when: old_conf.teleport.auth_token | trim
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'str' at '#{playbook}:17:13'. Conditionals must have a boolean result.")
  end

  # Issue #2275: a block:'s when: belongs to the BLOCK's clause, which real
  # evaluates on each child before the child's own when:. The clause sits
  # above the child in the file, so the child's own when: line must not stand
  # in for it (live-verified vs 2.21.6: usegalaxy_eu.htcondor's block
  # `when: condor_installed_version.stdout` reported at latest.yml:27:9, not
  # at the child task's own conditional on line 25).
  it "labels a block's failing when: at the block's token, not the child's" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: Probe a runtime value
          command: "true"
          register: probed
        - name: Block with a runtime str when
          block:
            - name: Inner task
              debug:
                msg: hello
              when: probed.rc == 0
          when: probed.stdout
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'str' at '#{playbook}:14:13'. Conditionals must have a boolean result.")
    output.must_include("A 'when' expression failed.\nOrigin: #{playbook}:14:13")
    output.wont_include("#{playbook}:13:17")
  end

  # Issue #2929: a whole-template conditional loses its wrapper before real
  # compiles the rendered result, so a bare name keeps the tested value's
  # own lineage instead of falling back to the when: token.
  it "labels a whole-template when: at the tested value's defining position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        n: 0
      tasks:
        - debug: msg="ran"
          when: "{{ n }}"
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'int' at '#{playbook}:5:8'. Conditionals must have a boolean result.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'int' at '#{playbook}:5:8'. Conditionals must have a boolean result.\"}")
  end

  it "labels a whole-template changed_when: at the tested value's defining position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        n: 0
      tasks:
        - debug: msg="ran"
          changed_when: "{{ n }}"
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'int' at '#{playbook}:5:8'. Conditionals must have a boolean result.")
  end

  it "labels a whole-template default pass-through at the tested value's position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        n: 0
      tasks:
        - debug: msg="ran"
          when: "{{ n | default(false) }}"
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'int' at '#{playbook}:5:8'. Conditionals must have a boolean result.")
  end

  # Issue #2980 (tomhesse.traefik): a bare when: written in outer parens
  # still tests the variable's own value, so real labels its defining
  # site (task-level vars here) instead of the when: token.
  it "labels a parenthesized bare when: at the variable's defining position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: gated
          debug: msg="ran"
          when: (_flag)
          vars:
            _flag: "{% if true %}yes{% endif %}"
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'str' at '#{playbook}:9:16'. Conditionals must have a boolean result.")
    output.wont_include("#{playbook}:7:13'. Conditionals must have a boolean result.")
  end

  # The same outer-paren unwrap reaches the other bare-shaped origins the
  # shared decorator resolves: a parenthesized default-pass-through.
  it "labels a parenthesized default pass-through at the tested value's position" do
    status, output, playbook = run_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        n: 0
      tasks:
        - debug: msg="ran"
          when: (n | default(false))
    YAML

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (False) was derived from value of type 'int' at '#{playbook}:5:8'. Conditionals must have a boolean result.")
  end
end
