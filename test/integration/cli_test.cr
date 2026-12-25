require "../minitest_helper"
require "./cli_test_helpers"

describe "krikri-playbook CLI (local fixtures)" do
  include CLITestSupport

  it "iterates loop:, with_items:, with_dict:, with_nested:, with_sequence: and with_indexed_items:" do
    status, output = run_playbook("test-loop-quick.yml")

    status.success?.must_equal(true)
    output.must_include("=> (item=a)")
    output.must_include("loop item: a")
    output.must_include("=> (item=b)")
    output.must_include("=> (item=c)")
    output.must_include("with_items item: x")
    output.must_include("with_items item: y")
    output.must_include("one=1")
    output.must_include("two=2")
    output.must_include(%(nested item: ['a', 'x']))
    output.must_include(%(nested item: ['b', 'y']))
    output.must_include("sequence item: 1")
    output.must_include("sequence item: 3")
    output.must_include(%(indexed item: [0, 'x']))
    output.must_include(%(indexed item: [1, 'y']))
    output.must_include("var loop item: red")
    output.must_include("var loop item: green")
    output.must_include("var loop item: blue")
    output.must_include("var dict: one=1")
    output.must_include("var dict: two=2")
    output.must_include("max_requests=500")
    output.must_include("idx=0 item=red")
    output.must_include("idx=1 item=green")
    output.must_include("idx=2 item=blue")
  end

  it "flattens each with_items: source through a filter chain, not just a bare list, one level" do
    # A with_items: source that is a single `{{ }}` span carrying a filter
    # chain keeps its native Array type, so each `item` is the real scalar
    # path (idempotent: an existing directory reports ok, not changed).
    dirs = [spec_tmp_path("flatten-a"), spec_tmp_path("flatten-b")]
    tmp = write_scratch_playbook("with_items_filter_chain.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          conf_paths: ["#{dirs[0]}"]
          extension_conf_paths: ["#{dirs[1]}"]
        tasks:
          - name: make dirs
            ansible.builtin.file:
              path: "{{ item }}"
              state: directory
            with_items:
              - "{{ conf_paths | flatten }}"
              - "{{ extension_conf_paths | flatten }}"
      YAML
    status, output = run_playbook(tmp, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    status.success?.must_equal(true)
    output.must_include("=> (item=#{dirs[0]})")
    output.must_include("=> (item=#{dirs[1]})")
    output.must_include("changed=1")

    warm_status, warm_output = run_playbook(tmp, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    warm_status.success?.must_equal(true)
    warm_output.must_include("changed=0")
  end

  it "counts a looped task once in the recap (not once per item), matching Ansible" do
    # ansible-playbook aggregates a looped task into a single recap
    # line: a 3-item create loop reports ok=1 changed=1, never ok=3.
    # This guards the loop-aggregation parity fix in finish_looped_task.
    status, output = run_playbook(write_loop_counting_playbook, [] of String)

    status.success?.must_equal(true)
    output.must_include(%(localhost                  : ok=1    changed=1    unreachable=0    failed=0))
  end

  it "always prints all 7 PLAY RECAP counters, even when 0, matching ansible-playbook" do
    # ansible-playbook's recap always prints ok=/changed=/
    # unreachable=/failed=/skipped=/rescued=/ignored= in that exact
    # order, never conditionally omitting a 0-valued counter (verified
    # directly against an ansible-playbook run).
    status, output = run_playbook(write_loop_counting_playbook, [] of String)

    status.success?.must_equal(true)
    output.must_include(%(unreachable=0    failed=0    skipped=0    rescued=0    ignored=0))
  end

  it "runs a role: meta dependency first, applies defaults/vars/invocation-var precedence, resolves src: relative to the role's files/ dir, fires role handlers, then runs the play's own tasks" do
    # ansible-playbook 2.19.11 never echoes the copy src path or any
    # "Would copy" text - its --check copy of a MISSING dest reports plain
    # `changed: [localhost]` and notifies the handler. The dest is a fresh
    # per-test path so the src-resolution assertion has a real, deterministic
    # signal: a broken role-files/ resolution would fail the task with
    # "Could not find or access", and a resolved one reports changed and
    # fires the notified handler (verified byte-identical against
    # ansible-playbook 2.19.11 for both the missing-dest and existing-dest
    # shapes).
    greeting_dest = spec_tmp_path("role-greeting.txt")
    status, output = run_playbook(
      "test-roles-quick.yml", ["--check", "-e", "greeter_dest=#{greeting_dest}"]
    )

    status.success?.must_equal(true)
    task_order = output.lines.select(&.starts_with?("TASK ["))
    base_index = task_order.index(&.includes?("base role task runs first"))
    default_index = task_order.index(&.includes?("show the default var"))
    base_index.wont_be_nil
    default_index.wont_be_nil
    (base_index.as(Int32) < default_index.as(Int32)).must_equal(true)

    output.must_include("greeting target: krikri-playbook") # role invocation var overrides defaults/main.yml
    output.must_include("greeting style: friendly")         # from vars/main.yml
    output.must_include("RUNNING HANDLER [greeter : announce greeting]")
    output.must_include("greeting announced")
    output.must_include(%(changed=1    unreachable=0))
    output.wont_include("Could not find or access")
    output.must_include("SUCCESS: play task ran after role tasks")
  end

  it "set_fact sets vars visible to later tasks (string/bool/int, when: gating, and overwrite)" do
    status, output = run_playbook("test-set-fact-quick.yml")

    status.success?.must_equal(true)
    output.must_include("greeting is hello from set_fact")
    output.must_include("retry_count is 3")
    output.must_include("is_ready gated task ran")
    output.must_include("greeting is updated greeting")
  end

  it "runs the Gathering Facts task and exposes ansible_* facts when gather_facts: true" do
    status, output = run_playbook("test-gather-facts-true-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("TASK [Gathering Facts]")
    # The INJECT_FACTS_AS_VARS deprecation's Origin block quotes the raw
    # msg: source line, so this has to match the rendered JSON line and
    # not the bare template text.
    output.wont_include(%("msg": "hostname is {{ ansible_hostname }}")) # substitution actually happened
  end

  it "skips the Gathering Facts task entirely when gather_facts: false" do
    status, output = run_playbook("test-gather-facts-false-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.wont_include("TASK [Gathering Facts]")
    output.must_include("no facts needed here")
  end

  it "runs include_tasks: once per loop item with item: in scope, and skips the whole include (not per nested task) when its own when: is false" do
    status, output = run_playbook("test-include-tasks-quick.yml")

    status.success?.must_equal(true)
    output.must_include("dynamic task ran, item=a")
    output.must_include("dynamic task ran, item=b")
    output.must_include("dynamic task ran, item=c")
    output.scan("skipping: [localhost]").size.must_equal(1) # one skip for the whole `when: false` include, not one per nested task
    output.must_include("include_tasks smoke test complete!")

    # A when:-false include_tasks: counts its skipped include once in
    # skipped= and does not increment ok=.
    output.must_include("ok=7")
    output.must_include("skipped=1")
  end

  it "batches a top-level include_tasks: across every host sharing the same resolved file, instead of running it one whole host at a time" do
    # A top-level include_tasks: whose hosts resolve to the same file is
    # batched across them, so --forks applies to its tasks.
    status, output = run_playbook(
      "test-multihost-include-tasks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("included task ran on web1")
    output.must_include("included task ran on web2")
    # One shared "included: <path> for web1, web2" line - not two
    # separate single-host include resolutions.
    output.must_include("for web1, web2")
    output.must_include("multi-host include_tasks smoke test complete!")
  end

  it "batches a top-level block: across hosts too, still honoring per-host when: skips correctly" do
    status, output = run_playbook(
      "test-multihost-block-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("block task ran on web1")
    output.wont_include("block task ran on web2")
    output.must_include("skipping: [web2]")
    output.must_include("multi-host block smoke test complete!")
  end

  it "forks a LOOPED top-level include_tasks: across hosts too, still threading each iteration's loop_var correctly per host" do
    # A looped top-level include_tasks: also forks across hosts; each host
    # runs its own full loop concurrently, not batched per item.
    status, output = run_playbook(
      "test-multihost-looped-include-tasks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("included task ran on web1 for fruit apple")
    output.must_include("included task ran on web1 for fruit banana")
    output.must_include("included task ran on web2 for fruit apple")
    output.must_include("included task ran on web2 for fruit banana")
    output.must_include("multi-host looped include_tasks smoke test complete!")
  end

  it "keeps a nested loop's own item bound inside a looped include_tasks:, not the outer include's item" do
    # A looped include_tasks: whose included task also loops keeps the
    # inner item bound, not the outer include's item.
    status, output = run_playbook("test-nested-loop-in-include-quick.yml")

    status.success?.must_equal(true)
    output.must_include(%(mount={'name': 'first'} item=a))
    output.must_include(%(mount={'name': 'first'} item=b))
    output.must_include(%(mount={'name': 'second'} item=a))
    output.must_include(%(mount={'name': 'second'} item=b))
    output.must_include("nested loop in include smoke test complete!")
  end

  it "runs include_role: once per loop item, applies invocation vars, and fires the role's handler exactly once even though the role (and its handler) were dynamically loaded twice" do
    status, output = run_playbook("test-include-role-quick.yml")

    status.success?.must_equal(true)
    output.must_include("hello krikri-playbook, item=x")
    output.must_include("hello krikri-playbook, item=y")
    # Role-prefixed ("include_role_target : ...") now that HANDLER
    # banners carry the owning role's name, matching Ansible.
    output.scan("HANDLER [include_role_target : dynamically included handler]").size.must_equal(1)
    output.must_include("include_role smoke test complete!")
  end

  it "counts a non-looped include_role: task itself as one `ok` in the PLAY RECAP, matching Ansible" do
    # A non-looped include_role: counts itself as one ok in the recap
    # (ok=5 changed=1 for this fixture).
    status, output = run_playbook("test-include-role-okcount-quick.yml")

    status.success?.must_equal(true)
    output.must_include("ok=5    changed=1")
  end

  it "propagates ansible_parent_role_names through a role's own include_tasks: -> include_role: chain" do
    # ansible_parent_role_names propagates through an intermediate
    # include_tasks: into a nested include_role: (with tasks_from:).
    status, output = run_playbook("test-nested-role-parent-chain-quick.yml")

    status.success?.must_equal(true)
    output.must_include("nested role chain complete! parent=outer_role")
    output.must_include("nested role parent-chain smoke test complete!")
  end

  it "continues the play past a failed task when ignore_errors: yes, and does not fail the process" do
    status, output = run_playbook("test-error-handling-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("ignore_errors let the play continue")
  end

  it "overrides changed/failed via changed_when:/failed_when:" do
    status, output = run_playbook("test-changed-when-quick.yml", [] of String)

    status.success?.must_equal(true)
    lines = output.lines

    status_after = ->(task_line : String) {
      task_index = lines.index(&.includes?(task_line))
      task_index.wont_be_nil
      status_line = lines[(task_index.as(Int32) + 1)..].find { |line| line.starts_with?("ok:") || line.starts_with?("changed:") || line.starts_with?("failed:") }
      status_line.wont_be_nil
      status_line.as(String)
    }

    expect(status_after.call("a command that would normally report changed, forced to ok").starts_with?("ok:")).must_equal(true)
    expect(status_after.call("a command whose changed status is derived from its own rc").starts_with?("ok:")).must_equal(true)
    expect(status_after.call("a command downgraded from failed to ok via failed_when").starts_with?("changed:")).must_equal(true)

    output.must_include("failed_when: false let the play continue")
    output.must_include("changed_when / failed_when smoke test complete!")
    output.wont_include("failed=1")
  end

  it "runs run_once: only on the first host but still exposes its register: to every host, and keeps delegate_to: vars attributed to the delegating host" do
    status, output = run_playbook(
      "test-delegate-run-once-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # run_once: only actually executes (and is displayed/counted) for the
    # first host in the play.
    output.must_include("changed: [web1]")
    output.wont_include("changed: [web2]")
    # but its registered result is still visible from both hosts.
    output.scan("once_result changed=True").size.must_equal(2)
    # delegate_to: redirects the connection, not the variables - each
    # host's own inventory_hostname still shows through.
    output.must_include("inventory_hostname=web1")
    output.must_include("inventory_hostname=web2")
    output.must_include("delegate_to / run_once smoke test complete!")
  end

  it "halts every host in the play when a run_once: task fails, while only the executing host's failure is counted" do
    status, output = run_playbook(
      "test-run-once-fail-quick.yml",
      [] of String,
      inventory: THREE_LOCAL_HOSTS_INVENTORY
    )

    # ansible-playbook 2.19.11 behavior: the failed run_once result
    # marks every host in the play failed (no host proceeds into later
    # tasks), but only the executing host's failures stat is incremented.
    status.success?.must_equal(false)
    # The next task's banner/output never appears for ANY host.
    output.wont_include("should never run")
    output.wont_include("TASK [never reached by any host]")
    # Only the executing host shows a failure line; the other two get
    # nothing of their own for this task. A non-loop failed task displays
    # as ansible-core does: `fatal: [host]: FAILED! => {json}`.
    output.scan(/fatal: \[node/).size.must_equal(1)
    # Recap: exactly one failure, spread over the three hosts.
    output.must_include("failed=1")
    output.wont_include("failed=2")
    output.wont_include("failed=3")
  end

  it "re-resolves a templated delegate_to: per loop iteration instead of once before the loop binds item" do
    status, output = run_playbook(
      "test-delegate-loop-item-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # run_once: true runs on web1 only; its delegate_to: "{{ item }}" loop
    # resolves per item and delegates facts to both hosts.
    output.must_include("host=web1 marker=web1")
    output.must_include("host=web2 marker=web1")
    output.wont_include("marker=undefined")
    output.must_include("delegate_to templated on loop item smoke test complete!")
  end

  it "keeps a play var winning over an ordinary fact-gathering module's same-name fact, while set_fact still overrides it" do
    # A play-level var wins over an ordinary fact-gathering module's
    # same-name host fact; only set_fact overrides it.
    status, output = run_playbook("test-fact-precedence-quick.yml")

    status.success?.must_equal(true)
    output.must_include("packages is {'foo': 1}")
    output.must_include("gathered package count is")
    output.wont_include("gathered package count is 0")
    output.must_include("packages is now {'bar': 2}")
  end

  it "keeps a set_fact using json_query with a dot-multiselect-hash query defined for later tasks" do
    # Issue #9: json_query supports the post-dot `{...}` multiselect hash.
    playbook = write_scratch_playbook("test-json-query-multiselect-hash-quick.yml", <<-YML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          platform: linux-x64
        tasks:
          - set_fact:
              urls:
                json:
                  assets:
                    - name: geckodriver-v0.35.0-linux-arm64.tar.gz
                      browser_download_url: u-arm
                    - name: geckodriver-v0.35.0-linux-x64.tar.gz
                      browser_download_url: u-x64
          - name: Determining the URL for the latest release
            set_fact:
              download_url: "{{ urls.json | json_query(jmesquery) }}"
            vars:
              jmesquery: "assets[?ends_with(name, '{{ platform }}.tar.gz')].{name: name, url: browser_download_url}"
          - set_fact:
              chosen: "{{ download_url[0].url }}"
          - debug:
              msg: "download_url is {{ download_url }} and chosen is {{ chosen }}"
    YML

    status, output = run_playbook(playbook, [] of String, inventory: EXPLICIT_LOCALHOST_INVENTORY)

    status.success?.must_equal(true)
    output.must_include("chosen is u-x64")
    output.wont_include("'download_url' is undefined")
  end

  describe "include_vars: / with_first_found:" do
    it "loads a file chosen by with_first_found into a named dict, and merges without name:" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # `name:` stages the whole file under one variable...
      output.must_include("named=from-os-family-file")
      # ...while the bare form merges its keys into the context.
      output.must_include("merged=from-os-family-file")
    end

    it "keeps set_fact: winning over include_vars:" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # include_vars sits below set_fact in Ansible's precedence
      # ladder, and @included_vars is applied before facts for that reason.
      output.must_include("precedence=from-set-fact")
    end

    it "skips rather than fails when no with_first_found candidate exists and skip: true" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("skipping:")
      output.wont_include("file not found")
    end

    it "resolves a with_first_found candidate that bakes vars/ into the filename against the role root" do
      # A with_first_found candidate that bakes in vars/ resolves from the
      # role root, not role_vars_dir/vars/.
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("prefixed=from-os-family-file")
    end

    it "fails (not skips) when no with_first_found candidate exists and skip: true is NOT given" do
      # first_found defaults skip: to false, so no candidate fails the
      # include_vars: task unless skip: true is given.
      status, output = run_playbook(
        "test-include-vars-noskip-fail.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("The lookup plugin 'first_found' failed")
    end

    it "resolves query('first_found', ...) as a real include_vars: loop source, with a custom loop_var and a tasks/-relative paths: entry" do
      # query('first_found', ...) is an include_vars: loop source: query()
      # is parsed as a lookup call, a templated loop: is found, loop_control
      # loop_var is bound, and a paths: entry resolves relative to tasks/.
      status, output = run_playbook(
        "test-query-first-found-loop.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("confluence_marker=found-via-query")
    end

    it "resolves with_first_found: as an include_vars: loop source, with a custom loop_var" do
      # with_first_found: as an include_vars: loop source binds a custom
      # loop_control loop_var, not just the literal "item".
      status, output = run_playbook(
        "test-with-first-found-custom-loop-var.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("arillso_marker=found-via-with-first-found")
    end

    it "honors with_first_found:'s own custom paths: sub-key, not just the hardcoded search roots" do
      # with_first_found:'s dict form honors its own paths: sub-key, not
      # just the default files/templates/vars/role-root search roots.
      status, output = run_playbook(
        "test-with-first-found-custom-paths.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("arillso_authorized_key_marker=found-via-custom-paths")
    end

    it "resolves a relative include_vars: path against the role's own tasks/ dir, not just role_vars_dir/Dir.current" do
      # A relative include_vars: path resolves against the current task
      # file's directory even in a role with no vars/ dir (only defaults/).
      status, output = run_playbook(
        "test-include-vars-relative-path.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("backports_marker=found-via-relative-path")
    end
  end

  describe "strict-undefined module-arg templating" do
    it "fails (not silently continues) when a bare module-arg reference is genuinely undefined" do
      # Module-arg templating is strict-undefined by default: a genuinely
      # undefined reference fails the task with "'x' is undefined" rather
      # than rendering the literal text "undefined".
      status, output = run_playbook(
        "test-strict-undefined-module-arg.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("'some_var_never_set' is undefined")
    end
  end

  describe "template:/copy: src: with the subdir prefix already baked in" do
    it "resolves src: against the role ROOT, not role_templates_dir again, when src: already bakes in the subdir prefix" do
      # A template: src: that already bakes in templates/ resolves against
      # the role root, not role_templates_dir again (no doubled templates/).
      dest = spec_tmp_path("template_src_prefix_test_output.txt")
      status, output = run_playbook(
        "test-template-src-baked-in-prefix.yml",
        ["-e", "template_src_prefix_output=#{dest}"],
        inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("Template file not found")
      File.read(dest).must_include("value=baked-in-prefix-works")
    end
  end

  describe "template:/copy: src: in a role with no top-level templates dir" do
    it "resolves template: src: via the ROLE ROOT when role_templates_dir is nil" do
      # template: src: also resolves via the role root when the role has no
      # top-level templates/ dir (role_templates_dir is nil).
      dest = spec_tmp_path("template_src_no_templates_dir_output.txt")
      status, output = run_playbook(
        "test-template-src-no-templates-dir.yml",
        ["-e", "template_src_no_templates_dir_output=#{dest}"],
        inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("Template file not found")
      File.read(dest).must_include("value=no-templates-dir-works")
    end
  end

  describe "magic variables" do
    it "are visible to bare when:/assert:/changed_when:/failed_when: conditions" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # Bare when:/assert:/changed_when:/failed_when: conditions see the
      # magic variables, just like {{ }} substitution.
      output.must_include("BARE-WHEN-RAN")
      output.must_include("CHANGED-WHEN=False")
      output.must_include("FAILED-WHEN-SURVIVED")
      output.wont_include("failed=1")
    end

    it "does not overwrite an inventory ansible_host with the inventory name" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # ansible_host is the connection address, not the inventory name.
      output.must_include("inv=web1 ahost=127.0.0.1")
    end

    it "prefers the gathered ansible_hostname fact over the inventory name" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # ansible_hostname is a fact - the target's own hostname, usually
      # not the inventory name; it is only a fallback when no facts were
      # gathered. Sanity first: if the real hostname happened to be
      # "web1", the wont_include below would prove nothing.
      System.hostname.wont_equal("web1")
      output.wont_include("ahostname=web1")
    end
  end
  it "--forks 1 (one-host-at-a-time) produces the same content as the --forks 5 default's parallel fan-out" do
    default_status, default_output = run_playbook(
      "test-forks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )
    forks1_status, forks1_output = run_playbook(
      "test-forks-quick.yml",
      ["--forks", "1"],
      inventory: MULTI_LOCAL_INVENTORY
    )

    default_status.success?.must_equal(true)
    forks1_status.success?.must_equal(true)

    # Compared as a multiset of lines, not byte-for-byte: each host's block
    # prints when that host finishes, so line order can differ. What must
    # not change with --forks is WHAT happened - every line, once.
    forks1_output.lines.sort!.must_equal(default_output.lines.sort!)
  end

  it "--forks N runs every host per task, still runs run_once: only on the first host, and keeps each host's output un-interleaved" do
    status, output = run_playbook(
      "test-forks-quick.yml",
      ["--forks", "5"],
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # Every host actually ran the plain (non-run_once) task.
    output.must_include("changed: [web1]")
    output.must_include("changed: [web2]")
    # run_once: still only executes on the first host under --forks -
    # task_forkable? excludes it from the parallel fan-out entirely.
    output.scan("changed: [web1]").size.must_equal(2) # the plain task + run_once
    output.scan("changed: [web2]").size.must_equal(1) # the plain task only
    # ...but its registered result is still visible from both hosts.
    output.scan("once_result changed=True").size.must_equal(2)
    output.scan("cmd_result changed=True").size.must_equal(2)
    # Both hosts discover their interpreter on this first module contact,
    # exactly as real ansible does: one warning per host, never a single
    # one for whichever host happened to run first (issue #2699).
    output.scan("is using the discovered Python interpreter").size.must_equal(2)
    # Each host's own lines stay together, never interleaved mid-task by
    # the concurrent fan-out; either completion order is correct, so the
    # two host result lines must be adjacent. The per-host discovery
    # warning is stderr output that real also emits around those results,
    # so it is not part of either host's block.
    result_output = output.lines
      .reject(&.includes?("is using the discovered Python interpreter"))
      .join("\n")
    adjacent = result_output.includes?("changed: [web1]\nchanged: [web2]") ||
               result_output.includes?("changed: [web2]\nchanged: [web1]")
    adjacent.must_equal(true)
    output.must_include("forks smoke test complete!")
  end

  it "loads group_vars/all.yml, group_vars/<group>.yml, and host_vars/<host>.yml from beside the inventory file" do
    status, output = run_playbook(
      "test-group-host-vars-quick.yml",
      [] of String,
      inventory: File.join(__DIR__, "..", "fixtures", "group_host_vars", "inventory.ini")
    )

    status.success?.must_equal(true)
    output.must_include("datacenter=dc1 role=webserver app_version=1.2.3")
    output.must_include("group_vars / host_vars smoke test complete!")
  end

  it "runs async: tasks in the background, blocks for poll: > 0, and lets async_status: poll a poll: 0 job to completion" do
    # The playbook's job files go under $HOME/.ansible_async
    # (AsyncJobs::DIR is a require-time constant of the child). The real
    # ~/.ansible_async is host-wide - the async_jobs unit specs'
    # cleanup_all sweep, or any other process running this suite, wipes it
    # - so the child gets its own per-test HOME and nothing else can touch
    # its jobs.
    home = PluginSpecHelper.tmp_path("home")
    Dir.mkdir_p(home)
    status, output = run_playbook(
      "test-async-quick.yml",
      [] of String,
      inventory: TESTSERVERS_LOCAL_INVENTORY,
      env: {"HOME" => home}
    )

    status.success?.must_equal(true)
    # poll: > 0 blocks and returns the real (finished) module result -
    # ansible-core 2.19.11 renders its registered .finished as the
    # JSON boolean True (live-verified), not the integer 1.
    output.must_include("polled_result finished=True changed=True")
    # ansible's async_status poll loop prints a POLL line for each tick
    # that finds the job unfinished and an OK line when it finishes
    # successfully - the sleep 2 / poll 1 fixture task yields at least one
    # of each (how many POLL ticks it gets depends on scheduling).
    output.must_match(/ASYNC POLL on localhost: jid=\S+ started=True finished=False/)
    output.must_match(/ASYNC OK on localhost: jid=\S+/)
    # poll: 0 returns immediately with a job id and no "Job started"
    # console line; the registered fire-and-forget result is
    # {ansible_job_id, changed: true, failed: false, finished: false,
    # results_file, started: true}.
    output.must_include("\"finished\": false")
    output.must_include("\"results_file\"")
    # async_status: eventually sees the fire-and-forget job finish.
    output.must_include("job_result finished=True")
    output.must_include("async / poll / async_status smoke test complete!")
  end

  it "detects an executable inventory file as a dynamic inventory script and uses its --list JSON output" do
    status, output = run_playbook(
      "test-dynamic-inventory-quick.yml",
      [] of String,
      inventory: File.join(__DIR__, "..", "fixtures", "dynamic_inventory", "inventory.sh")
    )

    status.success?.must_equal(true)
    output.must_include("ok: [dynhost1]")
    output.must_include("connection=local")
    output.must_include("dynamic inventory smoke test complete!")
  end
  it "skips a same-user become entirely, matching Ansible, and rejects an invalid become_user without shelling out" do
    # The unit spec that wipes this user's staging tree mid-run
    # (plugin_manager_local_connection_test) takes the same cross-process
    # staging lock, whose mutex also serializes the two in this process:
    # without it, that wipe landed between this run's staging copy and the
    # mode assertion below (or the exec itself) under the full suite's
    # parallel load (issue #2681). This describe is not exclusive!, so a
    # process-local tag could not help - the wiper runs in a sibling shard.
    PluginSpecHelper.with_ssm_staging_lock do
      inventory = TESTSERVERS_LOCAL_INVENTORY
      status, output = run_playbook("test-become-quick.yml", [] of String, inventory: inventory)

      status.success?.must_equal(true, output)
      output.must_include("bad_user_failed=True")

      # become_user: the user already running this process is not wrapped
      # in sudo (Ansible's BECOME_ALLOW_SAME_USER gate), so SUDO_USER is
      # never set in the child. Its debug callback JSON-escapes the msg
      # value, so the empty trailing var ends at the closing quote.
      output.must_match(/current_user=\S+ became_sudo_user="/m)
      output.must_include("become smoke test complete!")

      # ANSIBLE_BECOME_ALLOW_SAME_USER is Ansible's own opt-out from
      # that gate, and forcing it back on is what still exercises the sudo
      # wrapping itself: sudo always sets SUDO_USER in the child when it
      # actually wraps a command, so this only passes if become: really
      # executed the plugin through sudo - not a no-op that happened not to
      # error.
      status, forced = run_playbook(
        "test-become-quick.yml", [] of String, inventory: inventory,
        env: {"ANSIBLE_BECOME_ALLOW_SAME_USER" => "1"}
      )

      status.success?.must_equal(true, forced)
      match = forced.match(/current_user=(\S+) became_sudo_user=([^\s"]+)/)
      match.wont_be_nil
      captures = (match || raise "unexpected nil")
      captures[1].must_equal(captures[2])

      # A become: task stages a world-traversable copy of the plugin binary
      # in PluginManager.remote_plugin_dir (per-user, mode 0755) so sudo can
      # execute it even when the install tree is not traversable.
      current_user = captures[1]
      staged_command_plugin = File.join(Krikri::PluginManager.remote_plugin_dir(current_user), "command")
      File.exists?(staged_command_plugin).must_equal(true)
      (File.info(staged_command_plugin).permissions.value & 0o777).must_equal(0o755)
    end
  end

  it "keeps register:/set_fact:/include_vars: visible across tasks, and role_defaults from leaking past their own role, through build_vars_context's per-host caching" do
    # build_vars_context caches its per-host-invariant inputs (baseA:
    # play_vars/host.vars/registered_vars; baseB: included_vars/facts/
    # host-magic) behind a shared generation counter. This exercises
    # every invalidation path on one host: register:/set_fact:/
    # include_vars: visible on the very next task, a role's
    # role_defaults visible during that role but gone immediately
    # afterward (per-TASK, not part of either cached base), and all
    # earlier values still correct after the role ran.
    status, output = run_playbook(
      "test-vars-context-cache-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("reg=registered-value")
    output.must_include("fact=from-set-fact")
    output.must_include("included=from-os-family-file")
    output.must_include("after_role_default=MISSING")
    output.must_include("still_visible=reg:registered-value fact:from-set-fact included:from-os-family-file")
    output.must_include("vars_context cache invalidation smoke test complete!")
  end

  it "resolves hostvars['other_host'] to that OTHER host's own inventory vars, both bracket and dot syntax" do
    # hostvars resolves every inventory host's own vars, not just hosts the
    # current play targets, via both bracket and dot syntax.
    status, output = run_playbook(
      "test-hostvars-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("h2_via_bracket=from_h2")
    output.must_include("h2_via_dot=from_h2")
    output.must_include("h1_via_hostvars=from_h1")
    output.must_include("hostvars smoke test complete!")
  end

  it "exposes an implicit hostvars['localhost'] even when the play targets another host" do
    # ansible-core always synthesizes an implicit localhost pseudo-host;
    # any play can read hostvars['localhost'] even when targeting other
    # hosts, and the implicit entry has no inventory_file.
    status, output = run_playbook(
      "test-implicit-localhost-hostvars-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("implicit localhost hostvars smoke test complete!")
  end

  it "serves a delegate_to: localhost delegate_facts: fact through the implicit hostvars['localhost'] entry" do
    # Issue #755: a fact written to the implicit localhost via
    # delegate_to: localhost + delegate_facts: true is visible through
    # hostvars['localhost'] on the next task.
    status, output = run_playbook(
      "test-implicit-localhost-delegate-facts-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include(%("msg": "hello"))
    output.must_include("implicit localhost delegated facts smoke test complete!")
  end

  it "keeps an explicitly inventory-defined localhost's real vars over the implicit entry" do
    # The other half of Ansible's implicit-localhost contract: when the
    # inventory DOES define localhost, its real entry wins and the
    # synthesized one must not clobber it (verified live against
    # ansible-core 2.19.11 with an identical inventory).
    status, output = run_playbook(
      "test-explicit-localhost-hostvars-quick.yml",
      [] of String,
      inventory: explicit_localhost_plus_h1_inventory
    )

    status.success?.must_equal(true)
    output.must_include("explicit localhost hostvars smoke test complete!")
  end

  it "reflects a register:/set_fact:/meta: clear_facts done by one host in another host's hostvars[...] on the very next task" do
    # build_hostvars/build_groups are memoized behind a generation counter
    # bumped on @facts/@registered_vars mutations, so cross-host reads
    # reflect earlier register:/set_fact:/clear_facts in the same play.
    status, output = run_playbook(
      "test-hostvars-cache-invalidation-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("got_register=dynamic_h1_value")
    output.must_include("got_fact=fact_value_one")
    output.must_include("cleared=True")
    output.must_include("hostvars cache invalidation smoke test complete!")
  end

  it "resolves groups['group_name'] to that group's member host names, incl. the synthesized 'all'" do
    # groups is populated from the inventory, including the synthesized 'all'
    # group, with member host names.
    status, output = run_playbook(
      "test-groups-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include(%(multilocal_members=['web1', 'web2']))
    output.must_include(%(all_members=['web1', 'web2']))
    output.must_include("groups smoke test complete!")
  end

  it "recovers a failed block: via rescue:, always runs always:, and the play continues" do
    status, output = run_playbook("test-error-handling-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("block was rescued")
    output.must_include("always runs whether the block failed or not")
    output.must_include("play continues past a rescued block")
    output.must_include("error handling smoke test complete!")
    output.wont_include("SHOULD NOT APPEAR")
    # A successfully-rescued failure shouldn't count against the play.
    output.must_include("rescued=1")
    output.wont_include("failed=1")
  end

  it "halts the rest of the play when a block: fails with no rescue:, but always: still runs, and the process exits non-zero" do
    status, output = run_playbook("test-error-handling-unrescued.yml", [] of String)

    status.success?.must_equal(false)
    output.must_include("always runs regardless")
    output.wont_include("SHOULD NOT APPEAR")
    output.must_include("failed=1")
  end

  it "finds its plugins when invoked from a directory other than its own checkout" do
    # Plugins are located relative to the binary, not the cwd, so running
    # from any other directory works.
    status, output = run_playbook("test-debug-quick.yml", ["--check"], chdir: spec_tmp_path)

    status.success?.must_equal(true)
    output.wont_include("Plugin binary not found")
    output.must_include("PLAY RECAP")
  end

  it "runs a plugin against a host with no explicit ansible_user= (regression: Host.from_json crashed on a JSON-null user)" do
    # test/fixtures/inventory.ini is empty, so "localhost" always takes the
    # separate "implicit localhost" path in InventoryParser#get_hosts,
    # which unconditionally defaults a non-nil user - it never exercises a
    # Host whose user is genuinely nil. An explicitly-declared
    # `localhost ansible_connection=local` (no ansible_user=) does, and is
    # a completely ordinary, common inventory line in the real world.
    status, output = run_playbook("test-debug-quick.yml", [] of String, inventory: EXPLICIT_LOCALHOST_INVENTORY)

    status.success?.must_equal(true)
    output.wont_include("Cast from Nil to String failed")
    output.wont_include("Failed to parse plugin output")
  end

  it "skips plays whose hosts pattern matches nothing in the inventory" do
    status, output = run_playbook("test-command.yml")

    status.success?.must_equal(true)
    # ansible-playbook prints a bare "skipping: no hosts matched" line
    # under the PLAY banner.
    output.must_include("skipping: no hosts matched")
  end

  it "--limit restricts a hosts: all play to just the named host, not every matching host" do
    # --limit restricts a hosts: all play to the named host.
    status, output = run_playbook(
      "test-limit-hosts.yml",
      ["--limit", "hosttwo"],
      inventory: TWO_LOCAL_HOSTS_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("ran on hosttwo")
    output.wont_include("ran on hostone")
  end

  it "fires a handler notified by a block: itself when a nested task (with no notify: of its own) changes" do
    # A handler notified by the enclosing block: task fires when a nested
    # task without its own notify: changes.
    status, output = run_playbook("test-block-notify-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("RUNNING HANDLER")
    output.must_include("handler fired")
  end

  it "parses connection: on a task separately from delegate_to:, and exposes it as ansible_connection for that task" do
    # connection: (distinct from delegate_to: - it changes HOW the task's
    # module runs, not WHICH host's vars/facts apply) is parsed and exposed
    # as ansible_connection for that task. Both hosts here are already
    # local-connection, so this proves parsing/threading, not overriding an
    # otherwise-remote host.
    status, output = run_playbook(
      "test-connection-local-quick.yml",
      [] of String,
      inventory: TWO_LOCAL_HOSTS_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("connection is local")
  end

  it "doesn't crash a task whose when: skips it, even when its own task-level vars: would raise if evaluated (render_task_vars laziness)" do
    # Task-level vars: are rendered lazily, only if when: does not skip the
    # task, so a raising vars: expression does not crash a skipped task.
    status, output = run_playbook("test-task-vars-lazy-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("SUCCESS")
    output.wont_include("should never print")
  end
  it "exits non-zero and reports the error for an invalid playbook" do
    bad_playbook = write_scratch_playbook("invalid.yml", "not: a: valid: playbook: [")

    status, output = run_playbook(bad_playbook)

    status.success?.must_equal(false)
    # YAML syntax errors use ansible-playbook's "[ERROR]: YAML parsing
    # failed:" shape, see YamlSyntaxError#render.
    output.must_include("[ERROR]: YAML parsing failed:")
    output.must_include("Origin: ")
    status.exit_code.must_equal(4)
  end
end

describe "a task combining a module with a pre-2.0 legacy directive" do
  include CLITestSupport
  it "aborts the whole run with 'conflicting action statements', matching ansible-playbook" do
    # A task combining a module with a pre-2.0 legacy directive fails as a
    # parser error (rc=4, "conflicting action statements: ...") before any
    # task runs.
    write_scratch_playbook("conflicting_action_statements.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: an old task with a removed legacy directive
            shell: echo hi
            always_run: true
      YAML

    status, output = run_playbook(
      spec_tmp_path("conflicting_action_statements.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(4)
    output.must_include("[ERROR]: conflicting action statements: shell, always_run")
    output.wont_include("PLAY RECAP")
  end
end

describe "a loop_control: loop_var: name in a registered result's own results list" do
  include CLITestSupport
  it "is exposed under the custom name too, not just the default 'item'" do
    # A loop_control: loop_var: name is present in each registered result
    # dict under that custom name, not only "item".
    write_scratch_playbook("loop_var_in_registered_results.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: loop with a custom loop_var, registered
            ansible.builtin.debug:
              msg: "{{ path }}"
            loop:
              - a
              - b
            loop_control:
              loop_var: path
            register: looped
          - name: assert the custom name is present in each registered result
            ansible.builtin.assert:
              that:
                - looped.results | map(attribute='path') | list == ['a', 'b']
      YAML

    status, output = run_playbook(
      spec_tmp_path("loop_var_in_registered_results.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(0)
    output.wont_include("FAILED")
  end
end

# Once a host fails a task and is halted, ansible-playbook ends the play
# there: it does not keep printing "TASK [...]" banners for later tasks,
# since no host is left to run them against.
describe "a halted host after a task failure" do
  include CLITestSupport
  it "stops printing TASK banners for tasks after the failure, matching ansible-playbook" do
    write_scratch_playbook("halted_host_no_more_banners.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: this one fails
            ansible.builtin.fail:
              msg: boom
          - name: should never be reached
            ansible.builtin.debug:
              msg: should never be reached
      YAML

    status, output = run_playbook(
      spec_tmp_path("halted_host_no_more_banners.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(2)
    output.must_include("TASK [this one fails]")
    output.wont_include("TASK [should never be reached]")
    output.wont_include("should never be reached")
  end

  # Skipped block children keep their "role : " banner prefix, and a skipped
  # named meta: task is excluded from the recap skipped=.
  it "keeps the role prefix on skipped block children and keeps skipped meta out of the recap" do
    status, output = run_playbook("test-block-skip-prefix.yml")

    status.success?.must_equal(true)
    output.must_include("TASK [block_skip_prefix : Broadcast uninstall signal]")
    output.must_include("TASK [block_skip_prefix : Flush handlers]")
    # only the command task is counted; the skipped meta is not
    output.must_match(/skipped=1/)
  end

  # Skipped block children reached straight from a role's tasks keep the
  # role prefix on their TASK banners too.
  it "keeps the role prefix on skipped block children reached straight from a role's tasks" do
    status, output = run_playbook("test-block-skip-prefix-role.yml")

    status.success?.must_equal(true)
    output.must_include("TASK [skip_block_role_prefix : skipped child]")
    # a block that actually RAN keeps its prefix too (guard against a
    # "fix" that just always adds the prefix on the skip path)
    output.must_include("TASK [skip_block_role_prefix : running child]")
  end
end

describe "an unarchive with a bare relative src" do
  include CLITestSupport
  # A bare relative unarchive: src: resolves against the role's files/ dir
  # and is transferred; runs without --check and needs local tar. The role
  # uses a fresh self-cleaning scratch dest, so a run reports changed=True.
  it "resolves a bare relative unarchive src against the role's files/ dir" do
    status, output = run_playbook("test-unarchive-role-files.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("changed=True failed=False")
  end
end

describe "a role-relative copy: src: with a trailing slash" do
  include CLITestSupport
  # Issue #739: a trailing "/" on copy: src: copies the directory's contents
  # directly into dest, never into a nested subdir; runs without --check
  # twice and asserts changed then ok.
  it "copies the contents into dest itself and reports ok on the warm run" do
    tmp = spec_tmp_path("copy-dir-trailing-slash")
    FileUtils.rm_rf(tmp)
    role = File.join(tmp, "roles", "copy_dir_trailing_slash")
    Dir.mkdir_p(File.join(role, "tasks"))
    Dir.mkdir_p(File.join(role, "files"))
    File.write(File.join(role, "files", "server.conf"), "server test config\n")
    File.write(File.join(role, "files", "server.key"), "fake key bytes\n")
    dest = File.join(tmp, "ssl")
    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - name: Make SSL directory
        ansible.builtin.file:
          path: #{dest}
          state: directory
          mode: "0755"

      - name: Copy SSL key to directory
        ansible.builtin.copy:
          src: files/
          dest: #{dest}
      YAML
    playbook = File.join(tmp, "play.yml")
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        roles:
          - copy_dir_trailing_slash
      YAML

    status, output = run_playbook(playbook, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    status.success?.must_equal(true)
    task_line = output.lines.index { |line| line.includes?("Copy SSL key to directory") }
    task_line.wont_be_nil
    output.lines[(task_line.as(Int32) + 1)..].join("\n").must_include("changed: [localhost]")

    # The contents land directly in dest - never under a nested subdir,
    # and never under a staging scratch directory.
    File.exists?(File.join(dest, "server.conf")).must_equal(true)
    File.exists?(File.join(dest, "server.key")).must_equal(true)
    krikri_scratch_dir_count(dest).must_equal(0)
    Dir.exists?(File.join(dest, "files")).must_equal(false)

    # Idempotent like ansible-playbook: the second (warm) run reports ok.
    warm_status, warm_output = run_playbook(playbook, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    warm_status.success?.must_equal(true)
    warm_task = warm_output.lines.index { |line| line.includes?("Copy SSL key to directory") }
    warm_task.wont_be_nil
    warm_output.lines[(warm_task.as(Int32) + 1)..].join("\n").wont_include("changed: [localhost]")
    warm_output.lines[(warm_task.as(Int32) + 1)..].join("\n").must_include("ok: [localhost]")
    krikri_scratch_dir_count(dest).must_equal(0)
  end
end

describe "command: with argv: instead of cmd:/free-form" do
  include CLITestSupport
  # command: argv: passes the exact argument list, preserving a space
  # inside one element as a single arg; runs without --check.
  it "runs argv:'s exact argument list, preserving a space inside one element as a single arg" do
    status, output = run_playbook("test-command-argv.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("changed=True failed=False stdout=hello world with spaces")
  end
end

describe "a loop: source referencing an unimplemented filter" do
  include CLITestSupport
  # A loop: source referencing an unimplemented filter (e.g. a role-local
  # Python filter plugin, which krikri cannot execute) fails only the task,
  # not the whole process (no "Unhandled exception").
  it "fails only the task, not the whole process" do
    status, output = run_playbook("test-loop-unknown-filter.yml", [] of String)

    status.success?.must_equal(true)
    output.wont_include("Unhandled exception")
    output.must_include("No filter named 'totally_unimplemented_filter_xyz'")
    output.must_include("survived changed=False failed=False")
  end
end

describe "include_vars: with register:" do
  include CLITestSupport
  # include_vars: preserves register: for both looped (.results, matching
  # the generic looped-task register shape) and non-looped (ansible_facts:,
  # matching Ansible's include_vars result) cases.
  it "populates register: for both a looped and a non-looped include_vars:" do
    status, output = run_playbook("test-include-vars-register.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("web_port=80 db_port=5432")
    output.must_include("single_ansible_facts_port=80")
  end
end

describe "krikri-playbook --help connection documentation" do
  include CLITestSupport
  # Issue #1748: --help documents the accepted connection types and where
  # the SSM timeout comes from.
  it "names the connection types and where the SSM timeout comes from" do
    status, text = run_cli(["--help"])

    status.success?.must_equal(true)
    text.must_include("aws_ssm")
    text.must_include("ansible.builtin.local")
    text.must_include("amazon.aws.aws_ssm")
    text.must_include("ansible_aws_ssm_timeout")
  end
end

describe "load-refusal streams" do
  include CLITestSupport
  # Issues #3480/#3484: real ansible writes every load refusal to stderr
  # with its parser-error/generic exit code, never to stdout (live-verified
  # vs 2.21.6 with the streams captured separately). The corpus replays
  # merge the streams, so each arm also gets a split-stream check here;
  # the no-render fallbacks are unreachable through a playbook file (see
  # the issue summary), so these pin the rendered arms' streams.
  it "prints the static import undefined refusal to stderr with rc 4" do
    dir = spec_tmp_path("static-import-undef-stream")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"),
      "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_tasks: "{{ ansible_os_family }}.yml"
      YAML
    status, stdout, stderr = run_cli_split(["-i", "inv.ini", "-c", "local", "pb.yml"], chdir: dir)
    status.exit_code.must_equal(4)
    stderr.must_include("[ERROR]: Error when evaluating variable in import path")
    stdout.wont_include("[ERROR]")
    stdout.wont_include("Error parsing playbook")
  end

  it "prints the static import_role undefined refusal to stderr with rc 1" do
    dir = spec_tmp_path("import-role-undef-stream")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"),
      "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_role:
              name: "{{ ansible_os_family }}"
      YAML
    status, stdout, stderr = run_cli_split(["-i", "inv.ini", "-c", "local", "pb.yml"], chdir: dir)
    status.exit_code.must_equal(1)
    stderr.must_include("[ERROR]: 'ansible_os_family' is undefined")
    stdout.wont_include("[ERROR]")
  end
end

describe "krikri-playbook --help scp/sftp argument documentation" do
  include CLITestSupport
  # Issue #2832: --scp-extra-args' help text claimed this engine does not
  # shell out to scp, while SSHManager#upload_file/#download_file and
  # PluginManager's rsync-missing fallback all build real `scp` command
  # lines that the flag extends. --sftp-extra-args stays inert because
  # nothing here invokes sftp.
  it "describes --scp-extra-args as reaching the real scp invocations" do
    status, text = run_cli(["--help"])

    status.success?.must_equal(true)
    text.must_include("Extra arguments appended to every scp invocation")
    text.wont_include("does not shell out to scp")
  end
end
