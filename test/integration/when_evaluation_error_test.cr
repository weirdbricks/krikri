require "../minitest_helper"

# Runs the compiled binary against real playbooks (not --check mode),
# since this bug is specifically about #when_passes? crashing the whole
# PROCESS with an unhandled exception rather than failing just the one
# task - not reachable from a unit spec without a live TaskExecutor run.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "when: evaluation raising an exception" do
  # Real bug found while auditing previously-documented-but-unfixed
  # gaps: `mounts | selectattr(...) | first` on an empty match (the
  # exact shape from robertdebock.mount_options, round140) already
  # raised correctly inside `{{ }}` module-arg templating (a clean
  # failed task, matching Ansible - fixed earlier via
  # substitute_task_params's own rescue), but the IDENTICAL expression
  # used inside a bare when: condition instead crashed the entire
  # process with an unhandled Crystal exception and stack trace -
  # #when_passes? (7 call sites: solo/looped/batched tasks and meta:)
  # had no rescue at all. ansible-playbook degrades to one clean
  # failed task ("Task failed: A 'when' expression failed: Error while evaluating conditional:
  # ...") and continues/exits normally.
  it "fails the task cleanly instead of crashing the whole process" do
    playbook = File.tempname("when-eval-error", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          mounts: []
        tasks:
          - name: raises during when
            ansible.builtin.debug:
              msg: should not print
            when: (mounts | selectattr('mount', 'equalto', '/data') | list | first).device == 'x'
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    output.to_s.wont_include("Unhandled exception")
    output.to_s.must_include("Error while evaluating conditional")
    output.to_s.must_include("failed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "honors ignore_errors: - ok+ignored, not failed, host not halted" do
    playbook = File.tempname("when-eval-error-ignored", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          mounts: []
        tasks:
          - name: raises during when, ignored
            ansible.builtin.debug:
              msg: should not print
            when: (mounts | selectattr('mount', 'equalto', '/data') | list | first).device == 'x'
            ignore_errors: true
          - name: still runs
            ansible.builtin.debug:
              msg: still runs
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("still runs")
    output.to_s.must_include("...ignoring")
    output.to_s.must_include("ignored=1")
    output.to_s.must_include("failed=0")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Follow-up (same investigation): the crash was fixed by having
  # when_passes? raise WhenEvaluationError instead of silently
  # swallowing it, but a LOOPED task's own per-item when_passes? calls
  # (execute_task_once, execute_looped_task_batched) originally still
  # treated a raise as an ordinary skip (returning nil for that item),
  # so the aggregate recap showed skipped=1 instead of Ansible's
  # failed=1 ("One or more items failed"). Fixed by having those two
  # call sites build a real failed: true result instead of returning
  # nil, so finish_looped_task's own aggregation counts it correctly.
  it "aggregates a looped when: failure to failed=1, not skipped=1" do
    playbook = File.tempname("when-eval-error-loop", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          mounts: []
        tasks:
          - name: looped, when raises
            ansible.builtin.debug:
              msg: "item={{ item }}"
            loop: [a, b]
            when: (mounts | selectattr('mount', 'equalto', '/data') | list | first).device == item
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    output.to_s.wont_include("Unhandled exception")
    output.to_s.must_include("failed: [localhost] (item=a) =>")
    output.to_s.must_include("failed: [localhost] (item=b) =>")
    output.to_s.must_include("failed=1")
    output.to_s.wont_include("skipped=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # A whole-`{{ }}` clause is rendered strictly in real, so the missing
  # name - not krikri's internal "undefined" sentinel string, which the
  # expression re-evaluation used to blame - is what the failure names
  # (issue #2902, live-verified vs 2.21.6).
  it "names the missing variable of a whole-template when, not the sentinel" do
    playbook = File.tempname("when-all-template-undefined", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - debug: msg="ran"
            when: "{{ nope }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.exit_code.must_equal(2)
    output.to_s.must_include("Error while evaluating conditional: 'nope' is undefined")
    output.to_s.wont_include("'undefined' is undefined")
    output.to_s.must_include("failed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end

describe "ignore_errors: on an ordinary (non-when-related) task failure" do
  # Real bug found while fixing the when: crash above: Ansible
  # ALWAYS prints a bare "...ignoring" line right after any failed
  # task's output when ignore_errors: catches it (verified directly
  # against a ansible-playbook run) - this engine never printed it
  # for an ordinary failure, only (after the fix above landed) for the
  # narrower when:-raises-an-exception case. Fixed in
  # ResultDisplay.display_result generally, not just for when:.
  it "prints ...ignoring the same way Ansible does" do
    playbook = File.tempname("ignore-errors-normal", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: normal fail ignored
            ansible.builtin.fail:
              msg: boom
            ignore_errors: true
          - name: after
            ansible.builtin.debug:
              msg: still runs
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include("...ignoring")
    output.to_s.must_include("ignored=1")
    output.to_s.must_include("failed=0")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # ansible-core 2.19 tracks where a conditional's tested value was
  # DEFINED and labels the non-boolean error with that position:
  #   "Conditional result (True) was derived from value of type 'str' at
  #   '<playbook>:<line>:<col>'. Conditionals must have a boolean result."
  # krikri covers the narrow bare-variable shape: `when: some_var` where
  # some_var is defined in the play's own vars: - the position comes from
  # YamlSourceMap's libyaml event pass (the same one that labels task
  # origins). Live-verified against 2.19.11.
  it "labels a non-boolean conditional error with the variable's definition position" do
    playbook = File.tempname("when-value-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          bogus: undefined_var | selectattr('nope')
        tasks:
          - name: conditional fails
            ansible.builtin.debug:
              msg: never
            when: bogus
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # vars: bogus sits on line 5, its value starting at column 12.
    output.to_s.must_include("was derived from value of type 'str' at '#{File.expand_path(playbook)}:5:12'", output.to_s)
    # The clause appears in the block AND the fatal dump.
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (True) was derived from value of type 'str' at '#{File.expand_path(playbook)}:5:12'. Conditionals must have a boolean result."}), output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Same lineage decoration for the other defining layers, each
  # live-verified against 2.19.11 (round 5210000's ktechmidas.openvpn
  # bare `when:` on a role default was the reported shape): a role
  # defaults/vars file reports the VALUE token in that file; a set_fact
  # value reports the value token in the set_fact task's own file; a
  # registered result or gathered fact has no defining site and reports
  # the when: token itself; a CLI -e value reports the option label in
  # DOUBLE quotes with no position.
  it "labels a role-default-sourced conditional value with its role-file position" do
    dir = File.tempname("when-role-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), "user: \"hello\"\n")
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: bare var conditional
        ansible.builtin.debug:
          msg: hi
        when: user
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    expected = "was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:7'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # ansible's data lineage follows a stored value that is itself a
  # single-variable template: a var whose value is `{{ other }}` (or
  # `{{ other | default('d') }}`) tested by a bare `when:` is labeled
  # with the innermost source value's defining position, not the
  # templated var's own line (live-verified vs 2.19.11, issue #151).
  it "labels a chained role-default conditional value with the innermost source position" do
    dir = File.tempname("when-role-chain-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      gitlab_flag: "some string"
      gitlab_cond: "{{ gitlab_flag }}"
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: chained conditional
        ansible.builtin.debug:
          msg: hi
        when: gitlab_cond
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # gitlab_flag's own value token (`gitlab_flag: "some string"`, value
    # at col 14), not gitlab_cond's line.
    expected = "was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:14'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "labels a default-filter-chained role-default conditional value with the innermost source position" do
    dir = File.tempname("when-role-chain-default-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      gitlab_flag: "some string"
      gitlab_cond: "{{ gitlab_flag | default('d') }}"
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: chained default conditional
        ansible.builtin.debug:
          msg: hi
        when: gitlab_cond
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    expected = "was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:14'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # ansible's `default` filter passes a DEFINED variable's own value
  # straight through, so the conditional's tested value keeps that
  # variable's lineage: with role defaults
  # `splunk_uf_inputs_conf_template: inputs.conf.j2` behind the task's
  # `when: splunk_uf_inputs_conf_template | default(false)`, real 2.19
  # labels the error with the defaults file's value position, NOT the
  # when: token's (issue #251, live-verified).
  it "labels a `var | default(false)` when: error with the variable's role-defaults position" do
    dir = File.tempname("when-default-passthrough-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      splunk_uf_inputs_conf_template: inputs.conf.j2
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: default passthrough conditional
        ansible.builtin.debug:
          msg: never runs
        when: splunk_uf_inputs_conf_template | default(false)
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # Value token `inputs.conf.j2` starts at column 33 - the same column
    # as issue #251's real-world label (defaults/main.yml:21:33).
    expected = "was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:33'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # An EMPTY-string pass-through value keeps its lineage too: with role
  # defaults `gitlab_version: ""` behind
  # `when: gitlab_version | default(false)`, real 2.19.11 labels the
  # strict error with the defaults file's value position, NOT the when:
  # token's (issue #877, JonasPammer.gitlab - we printed
  # tasks/main.yml:38:9 where real printed defaults/main.yml:10:17).
  it "labels an empty-string `var | default(false)` when: error with the variable's role-defaults position" do
    dir = File.tempname("when-default-empty-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      gitlab_version: ""
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: Define the Gitlab package name.
        ansible.builtin.set_fact:
          gitlab_package_name: "{{ gitlab_version }}"
        when: gitlab_version | default(false)
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # Value token `""` starts at column 17, matching the live repro of
    # issue #877 (defaults/main.yml:10:17 in the real role).
    expected = "was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:17'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # The `lst | d([], true)` shape's fallback is a fresh value with no
  # lineage of its own, and real keeps labeling it at the when: value
  # token - the defined-string pass-through relabeling must not catch it.
  it "keeps labeling a fresh `d([], true)` fallback value at the when: token" do
    dir = File.tempname("when-default-fresh-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      splunk_uf_list: []
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: fresh fallback conditional
        ansible.builtin.debug:
          msg: never runs
        when: splunk_uf_list | d([], true)
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # when: sits on line 4 at column 9 (the task keyword's own value
    # token), the pre-fix compound-shape behavior.
    expected = "was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "tasks", "main.yml")}:4:9'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # A container reached through the one-argument `default(...)`
  # pass-through keeps the lineage of where it was DEFINED: real labels
  # `when: ntpd_provider_defaults | default(false)` over an
  # include_vars:-loaded dict with the dict's own value position in the
  # included file, not the when: token (issue #1600, stafwag.ntpd -
  # live-verified vs 2.21.6; the role's provider file puts the dict's
  # first key at line 3, column 3).
  it "labels a `dict | default(false)` when: error with the included vars file's position" do
    dir = File.tempname("when-default-dict-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "vars"))
    provider_file = File.join(dir, "roles", "testrole", "vars", "provider.yml")
    File.write(provider_file, <<-YAML)
      ---
      ntpd_provider_defaults:
        packages:
          - chrony
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: Set provider related variables
        ansible.builtin.include_vars: "provider.yml"
      - name: Combine with provider_defaults
        ansible.builtin.set_fact:
          _ntpd: "{{ ntpd_provider_defaults | ansible.builtin.combine({}) }}"
        when:
          - ntpd_provider_defaults | default(false)
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    expected = "was derived from value of type 'dict' at '#{provider_file}:3:3'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Same decoration must survive an include_tasks: hop inside the role:
  # the included file's tasks are parsed outside the role, so without the
  # origins travelling with the values they describe the location silently
  # disappears from the failure (live-verified vs 2.19.11: a task reached
  # via include_tasks: still reports "at '<role>/defaults/main.yml:...'".
  it "labels a role-default-sourced conditional value reached via include_tasks with its role-file position" do
    dir = File.tempname("when-role-include-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), "some_var: {}\n")
    File.write(File.join(dir, "roles", "testrole", "tasks", "sub.yml"), <<-YAML)
      - name: dict conditional
        ansible.builtin.debug:
          msg: hi
        when: some_var
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: include sub
        ansible.builtin.include_tasks: sub.yml
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    expected = "was derived from value of type 'dict' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:1:11'"
    output.to_s.must_include(expected, output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "labels a set_fact-sourced conditional value with the set_fact value's position" do
    playbook = File.tempname("when-setfact-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.set_fact:
              sfv: notbool
          - name: set_fact conditional
            ansible.builtin.debug:
              msg: hi
            when: sfv
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # The value token's position (`sfv: notbool`, value at col 14) -
    # live-verified against 2.19.11 on the identical file.
    output.to_s.must_include("was derived from value of type 'str' at '#{File.expand_path(playbook)}:6:14'", output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "labels a set_fact-wrapped vars-file conditional value with the vars file's position" do
    vars_file = File.tempname("when-setfact-chain-vars", ".yml")
    File.write(vars_file, "inner_flag: notbool\n")
    playbook = File.tempname("when-setfact-chain", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars_files:
          - #{vars_file}
        tasks:
          - ansible.builtin.set_fact:
              outer: "{{ inner_flag }}"
          - name: set_fact chain conditional
            ansible.builtin.debug:
              msg: hi
            when: outer | default(false)
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # The set_fact's stored value is already rendered, but real's lineage
    # follows the single-variable template to the INNERMOST source - the
    # vars file's own value token (`inner_flag: notbool`, value at col 13) -
    # not the set_fact value token (issue #508).
    output.to_s.must_include("was derived from value of type 'str' at '#{File.expand_path(vars_file)}:1:13'", output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(vars_file) if vars_file && File.exists?(vars_file)
  end

  it "labels a registered-result conditional value with the when: token position" do
    playbook = File.tempname("when-registered-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: make reg
            ansible.builtin.command: "true"
            register: regout
          - name: reg conditional
            ansible.builtin.debug:
              msg: hi
            when: regout
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # A registered result has no defining site; real reports the when:
    # token itself (`when: regout`, col 13), type 'dict' - live-verified
    # against 2.19.11 on the identical file.
    output.to_s.must_include("was derived from value of type 'dict' at '#{File.expand_path(playbook)}:11:13'", output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Issue #1148 (dtoch56.upgrade_packages' Reboot task, check mode): the
  # same registered result reached through a filter chain (`reboot_required
  # | default(false)` - the skipped dict is defined, so the default never
  # substitutes and Jinja's `and` passes the dict through as the whole
  # expression's verdict) used to be reported as type 'str', because the
  # filter-chain delegation renders to text and json_any_to_value's
  # Hash-less branch stringifies the dict before the strict gate sees it.
  # Real 2.19 keeps the dict value and reports 'dict' - live-verified.
  it "labels a filter-chain dict conditional with the dict type like the bare variable" do
    playbook = File.tempname("when-filterchain-dict-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          upgrade_packages_reboot_if_needed: true
        tasks:
          - name: make skipped reg
            ansible.builtin.command: "true"
            register: reboot_required
            when: false
          - name: filter chain dict conditional
            ansible.builtin.debug:
              msg: hi
            when: upgrade_packages_reboot_if_needed and reboot_required | default(false)
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "--check", playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("was derived from value of type 'dict' at '#{File.expand_path(playbook)}:14:13'", output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (True) was derived from value of type 'dict' at '#{File.expand_path(playbook)}:14:13'. Conditionals must have a boolean result."}), output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "labels a CLI -e conditional value with the option label" do
    playbook = File.tempname("when-ivar-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: -e conditional
            ansible.builtin.debug:
              msg: hi
            when: ev
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "-e", "ev=notbool", playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include(%(was derived from value of type 'str' at "<CLI option '-e'>".), output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Issue #21: a compound when: whose result is an int (`x is defined
  # and x|length` on a non-empty list - the java_pre_packages shape
  # from tschifftner.java) gets the same ` at '...'` clause, labelled
  # with the when: value token's position - the same position as the
  # second Origin: block (as captured from ansible-core 2.19.11).
  it "labels a compound int conditional with the when: token position" do
    playbook = File.tempname("when-compound-int-origin", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          java_pre_packages: [foo]
        tasks:
          - name: compound int conditional
            ansible.builtin.debug:
              msg: hi
            when: java_pre_packages is defined and java_pre_packages|length
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # The when: value token sits on line 10, column 13 (`      when: `).
    output.to_s.must_include("was derived from value of type 'int' at '#{File.expand_path(playbook)}:10:13'", output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (True) was derived from value of type 'int' at '#{File.expand_path(playbook)}:10:13'. Conditionals must have a boolean result."}), output.to_s)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Issue #2198: a block:'s when: is evaluated on its CHILDREN, so real
  # labels the resulting strict-conditional error with the BLOCK's own
  # when: value token (webarchitect609.jet_brains_toolbox prints 6:9 for
  # `when: toolbox_install_for_user | length` on the role's block). The
  # forward scan from the failing child's name line can never reach a
  # keyword sitting above it, so the block's recorded per-clause position
  # is what the lineage clause has to follow.
  it "labels a block-inherited int conditional with the block's when: token position" do
    dir = File.tempname("when-block-int-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      ---
      toolbox_install_for_user: ""
      YAML
    tasks_file = File.join(dir, "roles", "testrole", "tasks", "main.yml")
    File.write(tasks_file, <<-YAML)
      ---
      - name: "Install for user {{ toolbox_install_for_user }}"
        when: toolbox_install_for_user | length
        block:
          - name: "Ensure installation dir exists"
            ansible.builtin.debug:
              msg: never runs
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # The block's `when: ` value token sits on line 3, column 9.
    expected = "was derived from value of type 'int' at '#{tasks_file}:3:9'"
    output.to_s.must_include(expected, output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'int' at '#{tasks_file}:3:9'. Conditionals must have a boolean result."}), output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #325: an import_tasks:'s when: is merged ahead of each imported
  # task's own when: as TWO SEPARATE strict conditionals (playbook_parser
  # keeps them in when_condition_list), so a non-boolean failure belongs to
  # ONE clause and real's lineage points at THAT clause's tested value's
  # defining site - with the import when-gated on a truthy comparison and
  # the child task failing on a bare `when: packages_accept` (an empty
  # role-default list), real 2.19 labels
  # "<role>/defaults/main.yml:3:18" (the variable's defining site), while
  # the joined "(import) and (own)" raw string fell into the compound
  # branch and mislabeled the child task's own when: token.
  it "labels an import-gated child when: failure with the child's variable's role-default position" do
    dir = File.tempname("when-import-clause-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      packages_main: []
      packages_accept: []
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "apt.yml"), <<-YAML)
      - name: apt install
        ansible.builtin.debug:
          msg: never runs
        when: packages_accept
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: import apt
        ansible.builtin.import_tasks: apt.yml
        when: true_var == "x"
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          true_var: x
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # The `[]` value token of line 2's `packages_accept:` starts at
    # column 18 - the variable's defining site in real's lineage (issue
    # #325's defaults/main.yml:3:18 shape).
    expected = "was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:2:18'"
    output.to_s.must_include(expected, output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:2:18'. Conditionals must have a boolean result."}), output.to_s)
    # The child task's own when: value token (line 4, column 9) is the
    # pre-fix mislabel - it must not come back under a different clause
    # ordering.
    output.to_s.wont_include("was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "tasks", "apt.yml")}:4:9'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #2418: a parenthesized and-chain whose DECIDING operand is a
  # `default`-pass-through variable tests that variable's own value, so real
  # labels the strict failure with its defining site. The outer parens used
  # to land on the chain's first/last operand, hiding the middle one, and a
  # `NAME | d()` operand was not recognized as carrying a variable at all -
  # so the whole clause fell back to the when: token. Live-verified vs 2.21.6
  # on debops-contrib.etckeeper's `(etckeeper__vcs == 'git' and
  # etckeeper__vcs_user|d() and etckeeper__vcs_email|d())` over empty role
  # defaults.
  it "labels a parenthesized and-chain with its deciding default-pass-through variable's role-default position" do
    dir = File.tempname("when-paren-chain-default-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      vcs: 'git'

      vcs_user: ''

      vcs_email: ''
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: Set user, email for the git repository
        ansible.builtin.debug:
          msg: never runs
        with_dict:
          name: '{{ vcs_user }}'
          email: '{{ vcs_email }}'
        when: (vcs == 'git' and vcs_user|d() and vcs_email|d())
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # vcs_user's empty-string value token sits at column 11 of line 3.
    origin = "#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:3:11"
    output.to_s.must_include("was derived from value of type 'str' at '#{origin}'", output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'str' at '#{origin}'. Conditionals must have a boolean result."}), output.to_s)
    # The when: value token is the pre-fix mislabel.
    output.to_s.wont_include("was derived from value of type 'str' at '#{File.join(dir, "roles", "testrole", "tasks", "main.yml")}:7:9'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #2998: a parenthesized and/or sub-chain hidden inside an outer
  # chain used to veto the walk (both operators showed in the raw text) or
  # read as a fresh value, so real's lineage naming the inner deciding
  # variable's role-default position was replaced by the when: token.
  # Live-verified vs 2.21.6 on steamulo.restic's `(restic_folders or
  # restic_stdouts) and restic_repositories` over empty defaults.
  it "labels a nested parenthesized or-chain with its inner deciding variable's role-default position" do
    dir = File.tempname("when-nested-or-chain-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      restic_folders: []

      restic_stdouts: []

      restic_repositories: {}
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: include
        ansible.builtin.debug:
          msg: never runs
        when: (restic_folders or restic_stdouts) and restic_repositories
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # restic_stdouts' `[]` value token sits at column 17 of line 3.
    origin = "#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:3:17"
    output.to_s.must_include("was derived from value of type 'list' at '#{origin}'", output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'list' at '#{origin}'. Conditionals must have a boolean result."}), output.to_s)
    output.to_s.wont_include("was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "tasks", "main.yml")}:4:9'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # The assert that: path shares deciding_bare_operand through
  # decorate_assert_that_origin, so a nested parenthesized or-chain must
  # name the inner deciding variable's defining site there too.
  it "labels a nested parenthesized or-chain in an assert that: with its inner deciding variable's position" do
    dir = File.tempname("assert-that-nested-or-chain-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      restic_folders: []

      restic_stdouts: []

      restic_repositories: {}
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      - name: assert
        ansible.builtin.assert:
          that:
            - "(restic_folders or restic_stdouts) and restic_repositories"
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    origin = "#{File.join(dir, "roles", "testrole", "defaults", "main.yml")}:3:17"
    output.to_s.must_include("was derived from value of type 'list' at '#{origin}'", output.to_s)
    output.to_s.wont_include("was derived from value of type 'list' at '#{File.join(dir, "roles", "testrole", "tasks", "main.yml")}:4:15'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # An assert:'s folded that: list whose EARLIER items are wrapped YAML
  # scalars (a multi-line `in [...]` membership test) used to end the
  # Origin locator's item scan at the first continuation line, so a
  # later failing item got no ` at '...'` lineage clause at all - real
  # 2.19 labels each item's failure with that item's own "- " line
  # (Turgon37.apcupsd's `apcupsd__polltime|int` behind wrapped
  # `apcupsd__upscable in [...]` items, init.yml:15:9).
  it "labels a that: item after a wrapped multi-line item with its own line" do
    dir = File.tempname("assert-that-wrapped-item-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      testrole__cable: usb
      testrole__polltime: 60
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "init.yml"), <<-YAML)
      ---
      - name: Assert required variables
        assert:
          that:
            - testrole__cable in ['simple', 'smart', 'ether', 'usb',
              '940-0127A', '940-0128A']
            - testrole__polltime|int
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yml"), <<-YAML)
      ---
      - name: Import init tasks
        ansible.builtin.import_tasks: init.yml
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # The failing item's own dash line: line 7, column 9 - the wrapped
    # item above it (lines 5-6) must not end the item scan early.
    init_file = File.join(dir, "roles", "testrole", "tasks", "init.yml")
    output.to_s.must_include("was derived from value of type 'int' at '#{init_file}:7:9'", output.to_s)
    output.to_s.must_include(%({"changed": false, "msg": "Task failed: Conditional result (True) was derived from value of type 'int' at '#{init_file}:7:9'. Conditionals must have a boolean result."}), output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #1395: an UNFILTERED dotted operand tests its nested leaf's own
  # stored value, so real's lineage labels where that leaf was written -
  # mateothegreat.aws_ec2_hostname's role-default mapping
  # `aws_ec2_hostname: {tag_based: "true"}` behind
  # `when: aws_ec2_hostname.tag_based` is labeled with the leaf's value
  # token (defaults/main.yaml:2:14), not the task's when: token, which is
  # what the compound-expression fallback printed.
  it "labels an unfiltered dotted when: operand with its nested leaf's default position" do
    dir = File.tempname("when-dotted-operand-origin", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "tasks"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yaml"), <<-YAML)
      hostname_role:
        tag_based: "true"
        name: example
      YAML
    apply_file = File.join(dir, "roles", "testrole", "tasks", "apply.yaml")
    File.write(apply_file, <<-YAML)
      - name: Get instance id from metadata api
        ansible.builtin.debug:
          msg: never runs
        when: hostname_role.tag_based
      YAML
    File.write(File.join(dir, "roles", "testrole", "tasks", "main.yaml"), <<-YAML)
      - name: Apply
        ansible.builtin.import_tasks: apply.yaml
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - testrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # `tag_based: "true"`'s value token starts at line 2, column 14.
    defaults_file = File.join(dir, "roles", "testrole", "defaults", "main.yaml")
    expected = "was derived from value of type 'str' at '#{defaults_file}:2:14'"
    output.to_s.must_include(expected, output.to_s)
    output.to_s.must_include(%({"msg": "Task failed: A 'when' expression failed: Conditional result (True) #{expected}. Conditionals must have a boolean result."}), output.to_s)
    # The task's own when: value token is the pre-fix mislabel.
    output.to_s.wont_include("was derived from value of type 'str' at '#{apply_file}:4:9'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #2171: RedHatOfficial.rhel7_stig's "Gather list of packages" ends
  # its when: LIST with a bare `- ''` (a role-side typo). ansible strips
  # every conditional and rejects an empty one before compiling it
  # (_strip_conditional_handle_empty), so the task FAILS on real ansible
  # while krikri treated the clause as truthy and ran the module.
  it "fails a when: list item that is an empty string" do
    playbook = File.tempname("when-empty-clause", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: empty list item
            ansible.builtin.debug:
              msg: SHOULD_NOT_PRINT
            when:
              - true | bool
              - ''
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    msg = "Task failed: A 'when' expression failed: Empty conditional expressions are not allowed."
    output.to_s.must_include("[ERROR]: #{msg}", output.to_s)
    # Real 2.21 shortens the middle link to the clause label and pins the
    # detail as a third record at the same empty item's token.
    item_origin = "#{File.expand_path(playbook)}:10:11"
    output.to_s.must_include("<<< caused by >>>\n\nA 'when' expression failed.\nOrigin: #{item_origin}", output.to_s)
    output.to_s.must_include("<<< caused by >>>\n\nEmpty conditional expressions are not allowed.\nOrigin: #{item_origin}", output.to_s)
    output.to_s.must_include("Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.", output.to_s)
    output.to_s.must_include(%({"msg": "#{msg}"}), output.to_s)
    output.to_s.must_include("failed=1")
    # The module never ran - the clause is rejected before it.
    output.to_s.wont_include("ok: [localhost]")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Real re-runs the empty check on an all-template clause's RENDER result,
  # so a clause that resolves to nothing fails exactly like a literally
  # empty one (live-verified vs 2.21.6).
  it "fails a when: clause that renders to an empty string" do
    playbook = File.tempname("when-empty-render", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          empty_var: ""
        tasks:
          - name: renders to nothing
            ansible.builtin.debug:
              msg: SHOULD_NOT_PRINT
            when: "{{ empty_var }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    msg = "Task failed: A 'when' expression failed: Empty conditional expressions are not allowed."
    output.to_s.must_include("[ERROR]: #{msg}", output.to_s)
    output.to_s.must_include(%({"msg": "#{msg}"}), output.to_s)
    output.to_s.wont_include("ok: [localhost]")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # A whitespace-only clause strips to the same empty expression, and real
  # still prints the full three-record chain with the Origin at that item
  # (live-verified vs 2.21.6) - the lookup must tolerate the spaces a
  # quoted `- '   '` item keeps.
  it "fails a whitespace-only when: list item and pins the chain at it" do
    playbook = File.tempname("when-blank-clause", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: blank list item
            ansible.builtin.debug:
              msg: SHOULD_NOT_PRINT
            when:
              - true | bool
              - '   '
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    item_origin = "#{File.expand_path(playbook)}:10:11"
    output.to_s.must_include("<<< caused by >>>\n\nA 'when' expression failed.\nOrigin: #{item_origin}", output.to_s)
    output.to_s.must_include("<<< caused by >>>\n\nEmpty conditional expressions are not allowed.\nOrigin: #{item_origin}", output.to_s)
    output.to_s.wont_include("ok: [localhost]")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Issue #2378: a looped task whose loop SOURCE failed still evaluates its
  # when:, which reads the never-bound loop variable through the task's own
  # `vars:` value. Real renders the full three-record chain for that class -
  # the head line, the clause-labelled middle link at the when: token, then
  # the bare missing-name cause at the value that read it (live-verified vs
  # 2.21.6) - where krikri printed the head plus the when: Origin only.
  it "chains a deferred loop when: failure through the task var that read the loop var" do
    playbook = File.tempname("when-loop-var-chain", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: loop source missing
            ansible.builtin.debug:
              msg: SHOULD_NOT_PRINT
            vars:
              json_item: "{{ item | from_json }}"
            loop: "{{ missing_loop_source | trim('\\n') | split('\\n') }}"
            when: "'Executor' in json_item"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    path = File.expand_path(playbook)
    output.to_s.must_include(
      "[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined\n" \
      "\n" \
      "A 'when' expression failed: Error while evaluating conditional.\n" \
      "Origin: #{path}:11:13\n", output.to_s)
    output.to_s.must_include("<<< caused by >>>\n\n'item' is undefined\nOrigin: #{path}:9:20\n", output.to_s)
    output.to_s.wont_include("ok: [localhost]")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # Issue #2445: the tested value is a LEAF of a container the role only
  # reaches through a single-variable template default, and the container
  # itself is loaded from an include_vars: file. ansible's lineage tags the
  # leaf with the position of the source the container was finally rendered
  # FROM, so the strict failure names that vars file's own value token; the
  # dotted leaf lookup read the role default's file, found no such leaf
  # there and fell back to the when: token (infOpen.rsync-server's
  # `when: 'rsync_server_paths.dirs.log.path'`, live-verified vs 2.21.6).
  it "labels a dotted leaf behind a templated role default with the included vars file's value" do
    dir = File.tempname("when-dotted-leaf-template-chain", ".d")
    Dir.mkdir(dir)
    Dir.mkdir_p(File.join(dir, "roles", "testrole", "defaults"))
    File.write(File.join(dir, "roles", "testrole", "defaults", "main.yml"), <<-YAML)
      ---
      paths: "{{ _paths }}"
      YAML
    File.write(File.join(dir, "vars_os.yml"), <<-YAML)
      ---
      _paths:
        dirs:
          log:
            path: '/var/log/probe'
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars_files:
          - roles/testrole/defaults/main.yml
        tasks:
          - include_vars: "{{ playbook_dir }}/vars_os.yml"

          - name: dotted leaf behind templated default
            debug:
              msg: never runs
            when: 'paths.dirs.log.path'
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # The included vars file's `path:` value token: line 5, column 13.
    origin = "#{File.join(dir, "vars_os.yml")}:5:13"
    output.to_s.must_include("was derived from value of type 'str' at '#{origin}'", output.to_s)
    # The when: value token is the pre-fix mislabel.
    output.to_s.wont_include("was derived from value of type 'str' at '#{playbook}:13:13'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  # Issue #2445's other call site: a subscripted `default(...)` operand
  # reaches the same leaf, and the "is this leaf defined?" probe read the
  # base name's own stored value - the raw single-variable template here - so
  # the leaf counted as undefined, the origin lookup was skipped and the
  # when: token came back. Live-verified vs 2.21.6.
  it "labels a subscripted default-pass-through leaf through the same template chain" do
    dir = File.tempname("when-subscripted-chain-leaf", ".d")
    Dir.mkdir(dir)
    File.write(File.join(dir, "vars_os.yml"), <<-YAML)
      ---
      _repos:
        log:
          path: '/var/log/probe'
      YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          repos: "{{ _repos }}"
        tasks:
          - include_vars: "{{ playbook_dir }}/vars_os.yml"

          - name: subscripted default operand
            debug:
              msg: never runs
            when: "repos['log'] | default(false)"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    status.exit_code.must_equal(2)
    # The included vars file's `log:` mapping start: line 4, column 5.
    origin = "#{File.join(dir, "vars_os.yml")}:4:5"
    output.to_s.must_include("was derived from value of type 'dict' at '#{origin}'", output.to_s)
    output.to_s.wont_include("was derived from value of type 'dict' at '#{playbook}:13:13'", output.to_s)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end
end
