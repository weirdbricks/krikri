require "../minitest_helper"
require "../../src/krikri/inventory_parser"
require "../../src/krikri/task_batcher"

private def task(name : String, register : String? = nil) : Krikri::Task
  # ansible.builtin.command: a plain module with no action plugin - was
  # ansible.builtin.debug until debug: itself became a (batching-
  # excluded) controller-side action plugin, which broke every "generic
  # batchable task" fixture in this file for reasons unrelated to what
  # each spec actually tests (register:/when: run-splitting logic, not
  # debug: semantics specifically).
  t = Krikri::Task.new(name, "ansible.builtin.command")
  t.register = register
  t
end

private def plan_play(plays_yaml : String) : Array(Array(String))
  playbook = Krikri::PlaybookParser.parse_string(plays_yaml)
  Krikri::TaskBatcher.plan(playbook.plays[0].tasks).map { |group| group.map(&.name) }
end

private def indirect_task(param : String, value : String) : Krikri::Task
  t = Krikri::Task.new("member", "ansible.builtin.command")
  t.params[param] = value
  t
end

private def indirect_vars(**entries : String) : Hash(String, JSON::Any)
  entries.to_h.transform_keys(&.to_s).transform_values { |value| JSON::Any.new(value) }
end

describe Krikri::TaskBatcher do
  it "groups a run of fully independent tasks into a single batch" do
    tasks = [task("a"), task("b"), task("c")]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.size.must_equal(1)
    groups.first.map(&.name).must_equal(["a", "b", "c"])
  end

  it "ends the batch after a task whose notify: is certain to abort the run" do
    # Ansible aborts at the notifying task, having run nothing
    # after it; a batch group would already have executed every
    # remaining step in the same SSH round trip, applying side effects
    # Ansible never applies (verified live over SSH - round 181).
    a = task("a")
    b = task("b")
    b.notify = ["no_such_handler"]
    c = task("c")

    groups = Krikri::TaskBatcher.plan([a, b, c], ->(t : Krikri::Task) { t.notify == ["no_such_handler"] })

    groups.map(&.map(&.name)).must_equal([["a", "b"], ["c"]])
  end

  it "keeps batching a notify: that can be answered - the ordinary case pays nothing" do
    a = task("a")
    b = task("b")
    b.notify = ["real handler"]
    c = task("c")

    groups = Krikri::TaskBatcher.plan([a, b, c], ->(_t : Krikri::Task) { false })

    groups.size.must_equal(1)
    groups.first.map(&.name).must_equal(["a", "b", "c"])
  end

  it "splits a run right before a task that references an earlier register: (bare when:)" do
    a = task("a", register: "result_a")
    b = task("b")
    b.when_condition = "result_a.changed"
    tasks = [a, b]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"]])
  end

  it "splits a run right before a task that references an earlier register: in params: ({{ }} wrapped)" do
    a = task("a", register: "result_a")
    b = task("b")
    b.params["msg"] = "value is {{ result_a.stdout }}"
    tasks = [a, b]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"]])
  end

  it "does not split when a later task references a register: from a task that already ended its own run" do
    # a registers result_a but is itself in a length-1 group (loop:), so
    # by the time b/c run, result_a is already known controller-side -
    # no reason to split b/c apart from each other.
    a = task("a", register: "result_a")
    a.loop_kw.items = [JSON::Any.new("x")]
    b = task("b")
    b.when_condition = "result_a.changed"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b", "c"]])
  end

  it "does not split on a register: reference that isn't a real match (substring, not whole word)" do
    a = task("a", register: "result")
    b = task("b")
    b.when_condition = "result_extended.changed" # "result" is a substring but not a whole-word match
    tasks = [a, b]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.size.must_equal(1)
  end

  it "ends the run at a service_facts: task, even with no register: for a later task to reference" do
    # Real bug found benchmarking geerlingguy.ntp: its own "Disable
    # systemd-timesyncd if it's running but ntp is enabled." task reads
    # the bare `services` fact (service_facts:'s own top-level
    # registered var, no register: name at all) in a `when:` right
    # after "Populate service facts." - produces_ansible_facts? already
    # had this exact guard for getent:/package_facts:/set_fact:, which
    # write facts with no register: name either, but service_facts:
    # itself was missing from that list. Batched together, the later
    # task's `when:` got rendered against pre-batch (still-undefined)
    # `services`, always silently skipping - a real behavioral
    # divergence from Ansible, not just wasted batching.
    a = task("a")
    b = Krikri::Task.new("b", "ansible.builtin.service_facts")
    c = task("c")
    c.when_condition = "\"foo.service\" in services"
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a deploy_helper: task, whose fact the next task templates" do
    # issue #2003, mbaran0v.ansible_role_prometheus_nginxlog_exporter:
    # the role's "create release directory" task templates
    # `deploy_helper.new_release_path` right after the module that
    # publishes it. Batched together, the file: task's args rendered
    # before the fact existed and the run failed with "'deploy_helper'
    # is undefined" where real answered changed.
    a = task("a")
    b = Krikri::Task.new("b", "community.general.deploy_helper")
    c = task("c")
    c.params["dest"] = "{{ deploy_helper.new_release_path }}"
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a block: task" do
    a = task("a")
    b = Krikri::Task.new("b", "_block")
    b.block_tasks = [] of Krikri::Task
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at an include_tasks: task" do
    a = task("a")
    b = Krikri::Task.new("b", "_include_tasks")
    b.include_file = "x.yml"
    b.include_file_dir = "."
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at an include_role: task" do
    a = task("a")
    b = Krikri::Task.new("b", "_include_role")
    b.include_role_kw.name = "x"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a looped task (loop_items)" do
    a = task("a")
    b = task("b")
    b.loop_kw.items = [JSON::Any.new("x"), JSON::Any.new("y")]
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a task with until_condition" do
    a = task("a")
    b = task("b")
    b.until_condition = "result.rc == 0"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at an async: task" do
    a = task("a")
    b = task("b")
    b.async_seconds = 60
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a delegate_to: task" do
    a = task("a")
    b = task("b")
    b.delegate_to = "localhost"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a controller-only fetch: task" do
    # Regression (modules-data benchmark's "Remove fetched controller
    # copy"): fetch: reverses the direction of every other plugin - it
    # SSH-pulls a file from the target and writes it to the CONTROLLER's
    # filesystem. A batch group is one script run over the target's
    # connection, so a batched fetch ran ON the target and wrote the
    # pulled file into the target's /tmp instead. A later
    # `delegate_to: localhost` task then looked for it on the controller
    # and found nothing ("already absent") while real reported it removed
    # - and only on a long remote run that grouped it with neighbors (an
    # isolation repro used a local connection, which the runner already
    # sends solo, hiding the bug). It must break the run like delegate_to:
    # /reboot: do.
    a = task("a")
    fetch = Krikri::Task.new("pull", "ansible.builtin.fetch")
    c = task("c")
    tasks = [a, fetch, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["pull"], ["c"]])
  end

  it "ends the run at a controller-only wait_for_connection: task" do
    # Same category as fetch: above - wait_for_connection: retries the
    # SSH connection FROM the controller, so it can never run inside the
    # target-side batch script it would otherwise be grouped with.
    a = task("a")
    wait = Krikri::Task.new("wait", "ansible.builtin.wait_for_connection")
    c = task("c")
    tasks = [a, wait, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["wait"], ["c"]])
  end

  it "ends the run at an ansible.builtin.reboot task" do
    # Regression: reboot: has no plugin binary at all (TaskExecutor#
    # execute_reboot handles it entirely on the controller, over its own
    # direct SSH calls) - batching it alongside other tasks would run it
    # inside a shared SSH batch script, killing that whole connection
    # mid-script (and everything else in the same batch) the moment the
    # target actually reboots, instead of the single dedicated
    # connection execute_reboot expects to control itself.
    a = task("a")
    b = Krikri::Task.new("reboot", "ansible.builtin.reboot")
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["reboot"], ["c"]])
  end

  it "ends the run at a run_once: task" do
    a = task("a")
    b = task("b")
    b.run_once = true
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "keeps a changed_when:-only task batched with its neighbors" do
    # changed_when: only ever rewrites a member's `changed` field,
    # controller-side, after the batch's results come back
    # (execute_batch_group runs apply_changed_failed_when per member,
    # exactly like the solo path). The batch script/daemon fail-fast
    # reads only the raw `failed` field, which changed_when: never
    # touches, so there is nothing for the group to get wrong - forcing
    # it solo bought a whole extra SSH round trip for every
    # `changed_when: false` on a read-only command:/shell: step, one of
    # the most common idioms in real roles.
    a = task("a")
    b = task("b")
    b.changed_when = "false"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a", "b", "c"]])
  end

  it "splits a run right before a changed_when: task that references an earlier register:" do
    # The one remaining hazard batching a changed_when: task still has:
    # execute_batch_group evaluates each member's changed_when: AFTER
    # the batch returns, against that member's batch-prep-time
    # vars_context - a register: an earlier group member produces only
    # reaches the controller's vars after the whole group has already
    # run, so the reference has to split the run the same way a when:
    # reference does (which then puts the registering task in its own
    # group and the changed_when: task in a fresh one whose prep-time
    # context already has the register).
    a = task("a", register: "result_a")
    b = task("b")
    b.changed_when = "result_a.stdout != ''"
    tasks = [a, b]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"]])
  end

  it "ends the run at a failed_when: task" do
    a = task("a")
    b = task("b")
    b.failed_when = "result.rc != 0"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "ends the run at a failed_when: task even when it also carries changed_when:" do
    # failed_when: is the hazard, not changed_when: - it can flip a raw
    # `failed: true` to a pass (or the reverse) before the batch
    # script's own fail-fast would have halted the group, letting later
    # members execute real side effects Ansible never applies.
    # changed_when: riding along on the same task doesn't soften that.
    a = task("a")
    b = task("b")
    b.failed_when = "false"
    b.changed_when = "false"
    c = task("c")
    tasks = [a, b, c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.map { |group| group.map(&.name) }.must_equal([["a"], ["b"], ["c"]])
  end

  it "every task appears in exactly one group, in original order" do
    c = task("c")
    c.when_condition = "r.changed"
    tasks = [task("a"), task("b", register: "r"), c]

    groups = Krikri::TaskBatcher.plan(tasks)

    groups.flat_map(&.map(&.name)).must_equal(["a", "b", "c"])
  end

  describe "template: action-plugin batching" do
    # runs_as_action_plugin? used to force every action-plugin task into
    # its own solo group unconditionally, because a .j2 file's content
    # is never scanned for register-name references at batch-planning
    # time. But that hazard only points backwards: the file can only
    # reference a register some EARLIER member of the group being built
    # produced. With no registers in the group yet, a template: is safe
    # to let join - this is the common real-role shape (template: tasks
    # far outnumber register:-then-template: pairs), so the solo rule
    # cost a whole extra SSH round trip per template: task for nothing.
    it "lets a template: task join the group while no earlier member has registered anything" do
      tpl = Krikri::Task.new("render", "ansible.builtin.template")
      b = task("b")
      c = task("c")
      tasks = [tpl, b, c]

      groups = Krikri::TaskBatcher.plan(tasks)

      groups.map { |group| group.map(&.name) }.must_equal([["render", "b", "c"]])
    end

    it "still splits a template: task off after an earlier member registered something" do
      # The konstruktoid-hardening shape: an earlier task's register:
      # could be referenced from inside the .j2 file's own content
      # (invisible to references_register?, which only scans the task's
      # own YAML fields) - the old all-solo rule must survive here.
      a = task("a", register: "result_a")
      tpl = Krikri::Task.new("render", "ansible.builtin.template")
      c = task("c")
      tasks = [a, tpl, c]

      groups = Krikri::TaskBatcher.plan(tasks)

      groups.map { |group| group.map(&.name) }.must_equal([["a"], ["render"], ["c"]])
    end

    it "re-splits on a second template: after the first one registered its result" do
      # The joining template:'s own register: is tracked like any other
      # task's for the members that follow it - so a later template:
      # (whose file could reference it) must split again.
      first = Krikri::Task.new("render1", "ansible.builtin.template")
      first.register = "rendered"
      second = Krikri::Task.new("render2", "ansible.builtin.template")
      tasks = [first, second]

      groups = Krikri::TaskBatcher.plan(tasks)

      groups.map { |group| group.map(&.name) }.must_equal([["render1"], ["render2"]])
    end

    it "keeps other action plugins solo even with no registers in the group" do
      # The join exception is deliberately narrowed to template: - the
      # one action plugin whose controller-side input is an external
      # file. Everything else (debug:, assert:, ...) takes its input
      # from task params, which references_register? already scans, so
      # they keep the unconditional solo rule.
      a = task("a")
      dbg = Krikri::Task.new("dbg", "ansible.builtin.debug")
      c = task("c")
      tasks = [a, dbg, c]

      groups = Krikri::TaskBatcher.plan(tasks)

      groups.map { |group| group.map(&.name) }.must_equal([["a"], ["dbg"], ["c"]])
    end
  end

  # Real bug found benchmarking gantsign.sdkman (round 74, 0.9.868): a
  # with_nested: task whose sources are `{{ var }}` references sets
  # loop_nested_sources (not loop_items/loop_template_kind), so it was
  # treated as an ordinary batchable step. Batched together with the next
  # unconditional task, execute_batch_group prepared the looped member's
  # step with `item` unbound, its strict `{{ item[1] }}` param
  # substitution raised, and the group's fail-fast halted the batch
  # before the next member was ever prepared - which then got no
  # batch-cache entry and printed "skipping:" (Ansible: "ok:"),
  # silently dropping a real task's execution whenever an empty-list
  # templated loop task sat directly before a non-looped one.
  describe "runtime-resolved loop sources are never batched with their neighbors" do
    it "keeps an empty-list with_items: loop task out of the next task's group" do
      groups = plan_play(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: empty loop
              ansible.builtin.debug:
                msg: '{{ item }}'
              with_items: []

            - name: download candidates
              ansible.builtin.uri:
                url: 'http://example.com/'
        YAML

      groups.map(&.size).must_equal([1, 1])
      groups.first.first.must_equal("empty loop")
      groups[1].first.must_equal("download candidates")
    end

    it "keeps a templated with_nested: task (the gantsign.sdkman shape) out of the next task's group" do
      groups = plan_play(<<-YAML)
        - hosts: all
          gather_facts: false
          vars:
            sdkman_users: []
          tasks:
            - name: create the SDKMAN installation directories
              ansible.builtin.file:
                state: directory
                dest: '{{ item[1] }}'
              with_nested:
                - '{{ sdkman_users }}'
                - - /opt/sdkman
                  - /opt/sdkman/bin

            - name: download candidates
              ansible.builtin.uri:
                url: 'http://example.com/'
                return_content: yes
        YAML

      groups.map(&.size).must_equal([1, 1])
      groups.first.first.must_equal("create the SDKMAN installation directories")
      groups[1].first.must_equal("download candidates")
    end

    it "keeps with_flattened:/with_subelements:/with_first_found:/with_file: tasks out of their neighbors' groups too" do
      groups = plan_play(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: flattened
              ansible.builtin.debug:
                msg: '{{ item }}'
              with_flattened:
                - '{{ maybe_empty_list }}'

            - name: after flattened
              ansible.builtin.uri:
                url: 'http://example.com/'

            - name: subelements
              ansible.builtin.uri:
                url: 'http://example.com/'
              with_subelements:
                - '{{ users }}'
                - keys

            - name: after subelements
              ansible.builtin.uri:
                url: 'http://example.com/'

            - name: first found
              ansible.builtin.include_vars:
                file: '{{ item }}'
              with_first_found:
                - ../vars/packages/default.yml

            - name: after first found
              ansible.builtin.uri:
                url: 'http://example.com/'

            - name: with file
              ansible.builtin.copy:
                src: '{{ item }}'
                dest: /tmp/
              with_file:
                - some_file

            - name: after with file
              ansible.builtin.uri:
                url: 'http://example.com/'
        YAML

      groups.map(&.first).must_equal([
        "flattened", "after flattened",
        "subelements", "after subelements",
        "first found", "after first found",
        "with file", "after with file",
      ])
    end

    # Real bug found benchmarking ipr-cnrs.xymon_server (round 29907002,
    # issue #1151): a with_filetree: source is a raw directory spec that
    # only resolves when the loop path runs, but loop_filetree was missing
    # from needs_runtime_loop_source?, so the role's three with_filetree:
    # tasks batched together with the following plain `service:` task. The
    # group's batch build died on the first loop member's unbound
    # `{{ item.* }}` args, the script never ran, and the trailing
    # non-looped member (the only member that would ever read this mixed
    # group's cache, since each looped member executes through its own loop
    # path and never consults the group) got no cache entry and printed
    # "skipping:" where Ansible ran it (check phase: krikri skipped=2,
    # ansible skipped=1, exit 0 both).
    it "keeps a with_filetree: task (the ipr-cnrs.xymon_server shape) out of the next task's group" do
      groups = plan_play(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: Ensure /etc directory structure exists
              ansible.builtin.file:
                path: '/etc/xymon/{{ item.path }}'
                state: directory
              with_filetree: '{{ xymon_server__etc_src }}'
              when: item.state == 'directory'

            - name: Manage Xymon server service
              ansible.builtin.service:
                name: xymon
                state: started
        YAML

      groups.map(&.size).must_equal([1, 1])
      groups.first.first.must_equal("Ensure /etc directory structure exists")
      groups[1].first.must_equal("Manage Xymon server service")
    end
  end

  it "keeps raw: in a group of its own - only the solo path reproduces Ansible's capture" do
    # raw: is an ACTION plugin in real Ansible, not a module: it hands
    # the command to the connection over a pty and reports a bare
    # {rc, stdout, stderr} shape with no command-module keys, failing
    # with "non-zero return code" instead of a module msg (issue #960,
    # adarnimrod.openwrt-bootstrap: a grouped raw printed the shell
    # plugin's own cmd/start/end/delta result as "Module failed: The
    # command exited with a non-zero return code." where real printed
    # "Action failed: non-zero return code"). execute_task_once runs that
    # command over the connection itself (execute_raw_direct, issue
    # #2795), and a batch script cannot reproduce the connection's own
    # capture or its pty - so a raw member must never take the batch
    # transport.
    groups = plan_play(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: update lists
            raw: opkg update
          - name: install python
            raw: opkg install python
      YAML

    groups.must_equal([["update lists"], ["install python"]])
  end

  # Issue #2387: the register name was invisible to `plan` because it only
  # appears inside a VARIABLE's own unrendered value, which batch-build then
  # rendered before the task producing that register had run.
  describe "reaches_register_through_vars?" do
    it "reaches a register one variable away from the task's own text" do
      t = indirect_task("creates", "{{ target_exe }}")
      context = indirect_vars(target_exe: "/usr/local/bin/luajit-{{ luajit_relver.content | b64decode }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, ["luajit_relver"]).must_equal(true)
      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, ["another_register"]).must_equal(false)
    end

    it "walks more than one variable hop" do
      t = indirect_task("creates", "{{ target_exe }}")
      context = indirect_vars(target_exe: "{{ install_root }}/luajit", install_root: "/opt/{{ relver.out }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, ["relver"]).must_equal(true)
    end

    it "does not match a longer identifier that merely starts with the register name" do
      t = indirect_task("creates", "{{ target_exe }}")
      context = indirect_vars(target_exe: "/opt/{{ relver_txt }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, ["relver"]).must_equal(false)
    end

    it "sees the dependency through a when: and a changed_when: as well" do
      guarded = Krikri::Task.new("guarded", "ansible.builtin.command")
      guarded.when_condition = "slurped_txt | length > 0"
      changed = Krikri::Task.new("changed", "ansible.builtin.command")
      changed.changed_when = "slurped_txt != ''"
      context = indirect_vars(slurped_txt: "{{ slurped.content | b64decode | trim }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(guarded, context, ["slurped"]).must_equal(true)
      Krikri::TaskBatcher.reaches_register_through_vars?(changed, context, ["slurped"]).must_equal(true)
    end

    # Batch-build post-validates the keywords too, so a keyword templating an
    # indirect register fails the task exactly like an arg does.
    it "sees the dependency through a keyword batch-build post-validates" do
      user = Krikri::Task.new("user", "ansible.builtin.command")
      user.become_kw.user = "{{ service_user }}"
      env = Krikri::Task.new("env", "ansible.builtin.command")
      env.environment = {"PATH" => "{{ install_root }}/bin"}
      context = indirect_vars(service_user: "{{ account.out | trim }}", install_root: "/opt/{{ account.out | trim }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(user, context, ["account"]).must_equal(true)
      Krikri::TaskBatcher.reaches_register_through_vars?(env, context, ["account"]).must_equal(true)
    end

    it "walks a container variable as its JSON text" do
      t = indirect_task("creates", "{{ paths.exe }}")
      context = Hash(String, JSON::Any){
        "paths" => JSON.parse(%({"exe": "/opt/{{ relver.out }}", "link": "/usr/bin/x"})),
      }

      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, ["relver"]).must_equal(true)
    end

    it "answers false when the run has produced no register yet" do
      t = indirect_task("creates", "{{ target_exe }}")
      context = indirect_vars(target_exe: "/opt/{{ relver.out }}")

      Krikri::TaskBatcher.reaches_register_through_vars?(t, context, [] of String).must_equal(false)
    end
  end
end
