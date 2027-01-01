require "../minitest_helper"
require "file_utils"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"

private VALID_PLAYBOOK = <<-YAML
  - name: Example play
    hosts: webservers
    gather_facts: false
    vars:
      greeting: hello
    tasks:
      - name: Say hello
        ansible.builtin.debug:
          msg: "{{ greeting }}"
        register: result
        when: greeting == "hello"
        tags: [demo]
    handlers:
      - name: Restart service
        ansible.builtin.service:
          name: nginx
          state: restarted
  YAML

private PLAYBOOK_WITH_BLOCK = <<-YAML
  - name: play
    hosts: all
    tasks:
      - name: my block
        block:
          - name: inner one
            ansible.builtin.debug:
              msg: one
        rescue:
          - name: inner two
            ansible.builtin.debug:
              msg: two
        always:
          - name: inner three
            ansible.builtin.command: /bin/true
  YAML

private REGISTER_RULES = "Variable names must be strings starting with a letter or underscore character, " \
                         "and contain only letters, numbers and underscores."

private def scratch_dir(name : String) : String
  root = PluginSpecHelper.tmp_path(name)
  Dir.mkdir_p(root)
  root
end

private def import_tasks_playbook(name : String, common_yml : String,
                                  import_attrs : String = "",
                                  play_attrs : String = "") : Array(Krikri::Task)
  root = scratch_dir(name)
  File.write(File.join(root, "common.yml"), common_yml)
  playbook = Krikri::PlaybookParser.parse_string(
    "- name: play\n  hosts: all\n#{play_attrs}  tasks:\n    - import_tasks: common.yml\n#{import_attrs}",
    File.join(root, "site.yml"))
  playbook.plays[0].tasks
end

private def single_task(task_yaml : String) : Krikri::Task
  task_block = task_yaml.strip.lines.map { |line| "    #{line}" }.join("\n")
  playbook_yaml = "- name: Loop test play\n  hosts: all\n  tasks:\n#{task_block}\n"
  playbook = Krikri::PlaybookParser.parse_string(playbook_yaml)
  playbook.plays[0].tasks[0]
end

describe Krikri::PlaybookParser do
  describe ".parse_string" do
    it "parses plays, tasks and handlers" do
      playbook = Krikri::PlaybookParser.parse_string(VALID_PLAYBOOK)

      playbook.plays.size.must_equal(1)
      play = playbook.plays[0]
      play.name.must_equal("Example play")
      play.hosts.must_equal("webservers")
      play.gather_facts?.must_equal(false)
      play.tasks.size.must_equal(1)
      play.handlers.size.must_equal(1)

      task = play.tasks[0]
      task.module_name.must_equal("ansible.builtin.debug")
      task.params["msg"].must_equal("{{ greeting }}")
      task.register.must_equal("result")
      task.when_condition.must_equal(%(greeting == "hello"))
      task.tags.must_equal(["demo"])
    end

    it "flattens a task tags: value with nested lists instead of dropping the task" do
      # Real Ansible flattens nested tag lists (tags: [[never, debug],
      # create_pdandsp] -> never, debug, create_pdandsp).
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: first
              ansible.builtin.debug:
                msg: one
              tags:
                - [never, debug]
                - create_pdandsp
            - name: second
              ansible.builtin.debug:
                msg: two
        YAML

      playbook.plays[0].tasks.size.must_equal(2)
      playbook.plays[0].tasks[0].tags.must_equal(["never", "debug", "create_pdandsp"])
    end

    it "refuses a non-mapping entry in a task list with ansible's malformed block error" do
      ex = assert_raises(Krikri::MalformedImportedTasksError) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - hello
          YAML
      end

      ex.message.must_equal(
        "A malformed block was encountered while loading block: " \
        "The ds (['hello']) should be a dict but was a <class 'list'>")
      ex.render.must_equal(
        "[ERROR]: A malformed block was encountered while loading block: " \
        "The ds (['hello']) should be a dict but was a <class 'list'>\n" \
        "Origin: <unknown>\n\n['hello']\n\n")
    end

    it "still drops a null task entry without refusing the list" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            -
            - name: kept
              ansible.builtin.debug:
                msg: kept
        YAML

      playbook.plays[0].tasks.size.must_equal(1)
      playbook.plays[0].tasks[0].name.must_equal("kept")
    end

    it "points an explicit block's malformed entry Origin at the block" do
      root = scratch_dir("malformed_block_origin_spec")
      path = File.join(root, "playbook.yml")
      content = <<-YAML
        - hosts: all
          gather_facts: false
          tasks:
            - name: explicit
              block:
                - hello
        YAML
      File.write(path, content)

      ex = assert_raises(Krikri::MalformedImportedTasksError) do
        Krikri::PlaybookParser.parse_string(content, path)
      end

      ex.render.must_include(
        "The ds (['hello']) should be a dict but was a " \
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>")
      ex.render.must_include("Origin: #{path}:4:7")
      ex.render.must_include("^ column 7")
    end

    it "names the rescue section in a malformed block error" do
      root = scratch_dir("malformed_rescue_origin_spec")
      path = File.join(root, "playbook.yml")
      content = <<-YAML
        - hosts: all
          gather_facts: false
          tasks:
            - name: explicit
              block:
                - ansible.builtin.debug:
                    msg: ok
              rescue:
                - hello
        YAML
      File.write(path, content)

      ex = assert_raises(Krikri::MalformedImportedTasksError) do
        Krikri::PlaybookParser.parse_string(content, path)
      end

      ex.render.must_include("while loading rescue: The ds (['hello'])")
      ex.render.must_include("Origin: #{path}:4:7")
    end

    it "falls back to the hosts: value as the play name, not a generic 'Play N' placeholder" do
      # ansible-playbook displays a nameless play's PLAY banner as its
      # hosts: value (`PLAY [all]`).
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].name.must_equal("all")
    end

    it "parses a task whose name: key is present but null like a missing name (issue #11)" do
      # A null `name:` is accepted and displays the TASK [<action>]
      # header, the same fallback as a missing name.
      task = single_task("- name:\n  ansible.builtin.debug:\n    msg: hi")

      task.has_explicit_name?.must_equal(false)
      task.name.must_equal("ansible.builtin.debug")
    end

    it "parses a play whose name: key is present but null like a missing play name (issue #11)" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name:
          hosts: all
          gather_facts: false
          tasks:
            - ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].name.must_equal("all")
      playbook.plays[0].tasks[0].name.must_equal("ansible.builtin.debug")
    end

    it "applies play-level ignore_errors to tasks and block children unless they set their own (issue #99)" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          ignore_errors: true
          tasks:
            - command: "false"
            - command: "false"
              ignore_errors: false
            - block:
                - command: "false"
        YAML

      tasks = playbook.plays[0].tasks
      tasks[0].ignore_errors_kw.value?.must_equal(true)
      tasks[1].ignore_errors_kw.value?.must_equal(false)
      tasks[2].block_tasks.try(&.[0].ignore_errors_kw.value?).must_equal(true)
    end

    it "parses the play-level connection: keyword (issue #684)" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          connection: local
          gather_facts: false
          tasks:
            - ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].connection.must_equal("local")
    end

    it "joins a list hosts: value with commas for the fallback play name" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: [web, db]
          gather_facts: false
          tasks:
            - ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].name.must_equal("web,db")
    end

    it "keeps a task whose own integer param exceeds Int32 range, instead of silently dropping it with \"Arithmetic overflow\"" do
      # YAML::Any#as_i is Int32-only, so a uid: past Int32::MAX must not
      # overflow and drop the task at parse time.
      playbook = <<-YAML
        - name: Example play
          hosts: all
          gather_facts: false
          tasks:
            - name: Create user
              ansible.builtin.user:
                name: cve_2018_19788
                uid: 2147483659
                state: present
        YAML

      result = Krikri::PlaybookParser.parse_string(playbook)

      result.plays[0].tasks.size.must_equal(1)
      # The int literal rides the parser's non-string-literal marker
      # (NON_STRING_PARAM_PREFIX + JSON); BasePlugin demotes it back to the
      # "2147483659" text the plugin wire carries.
      result.plays[0].tasks[0].params["uid"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "2147483659")
    end

    it "keeps a list value for a scalar option native instead of comma-joining it" do
      # Issue #2662: a YAML list handed to a scalar-typed option is never
      # a list by the time Ansible's module runs - its checker either
      # str()s it (str/path) or rejects it (int/bool/dict/...). Preserve
      # the container so real ansible's type/choices error is reachable.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: Probe state
              ansible.builtin.file:
                path: /tmp/probe
                state: [present]
            - name: Probe timeout and headers
              ansible.builtin.uri:
                url: http://127.0.0.1:1/x
                timeout: [30]
                headers: [a=b]
        YAML

      task = playbook.plays[0].tasks[0]
      # A str option keeps Python str()'s repr text, which is what real's
      # check_type_str hands the module: its choices check then reports
      # "got: ['present']" instead of "got: present".
      task.params["state"].must_equal("['present']")
      # A rejecting option keeps the container itself, under the same
      # marker the per-module seams use, so the argspec validator reports
      # the list/dict type error real does.
      task = playbook.plays[0].tasks[1]
      task.params["timeout"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "[30]")
      task.params["headers"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + %(["a=b"]))
    end

    it "keeps the generic list wires for list, raw and scalar options" do
      # The wire above is only for SCALAR-typed options: a list option's
      # checker comma-splits the text itself, check_type_raw passes
      # whatever it is given straight through, and a scalar option's
      # checker preserves the container for real's type error (#2662).
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: Probe list option
              ansible.builtin.pip:
                name: [a, b]
            - name: Probe raw and path options
              ansible.builtin.command:
                cmd: echo hi
                argv: [echo, hi]
                creates: [/tmp/probe]
            - name: Probe a scalar option on an argspec'd module
              community.docker.docker_volume:
                name: probe
                state: [present]
        YAML

      task = playbook.plays[0].tasks[0]
      task.params["name"].must_equal(Krikri::LIST_PARAM_PREFIX + %(["a","b"]))
      task = playbook.plays[0].tasks[1]
      task.params["argv"].must_equal(%(["echo","hi"]))
      # `creates:` is a path, so a list there is real's str() text.
      task.params["creates"].must_equal("['/tmp/probe']")
      # docker_volume's baked argspec (#2661) types `state` as scalar, so
      # its checker preserves the list for real's type error (#2662 rule).
      playbook.plays[0].tasks[2].params["state"].must_equal("['present']")
    end

    it "recognizes listen: as a task keyword on a handler, not a module name" do
      # `listen:` is a task keyword, not a module name: a handler whose YAML
      # lists it before its Ansible module key must still pick the module
      # underneath it.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          handlers:
            - name: Restart thing
              listen: "restart thing"
              ansible.builtin.debug:
                msg: restarted
        YAML

      handler = playbook.plays[0].handlers[0]
      handler.module_name.must_equal("ansible.builtin.debug")
      handler.listen.must_equal(["restart thing"])
    end

    it "parses a handler's listen: as a LIST of topics when written as one" do
      # Ansible's handler listen: accepts a single string OR a YAML list
      # of topics; keep the list in notify_handlers rather than
      # stringifying it.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          handlers:
            - name: Restart sidecar service
              listen:
                - restart thanos
                - restart thanos-sidecar
                - restart thanos bucket
              ansible.builtin.systemd:
                name: thanos-sidecar
                state: restarted
        YAML

      handler = playbook.plays[0].handlers[0]
      handler.module_name.must_equal("ansible.builtin.systemd")
      handler.listen.must_equal(["restart thanos", "restart thanos-sidecar", "restart thanos bucket"])
    end

    it "recognizes become_method: as a task keyword, not a module name" do
      # become_method:/become_flags:/become_exe: are task keywords, not
      # module names, wherever they appear in the task YAML. become_pass:
      # is deliberately not excluded: real refuses it as a conflicting
      # action statement (issue #2694).
      task = single_task(<<-YAML)
        - name: Activating LogDNA Agent Service
          become: true
          become_method: sudo
          shell: "update-rc.d logdna-agent defaults"
        YAML

      task.module_name.must_equal("ansible.builtin.shell")
      task.unavailable_module.must_be_nil
    end

    it "resolves become_method: from the task, its block and its play" do
      # become_method: is an inherited FieldAttribute: a task that writes
      # none of its own takes the enclosing block's or the play's value
      # (issue #2509).
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: play
          hosts: all
          become: true
          become_method: su
          tasks:
            - name: play default
              ansible.builtin.command: id
            - name: block default
              become_method: doas
              block:
                - name: inside the block
                  ansible.builtin.command: id
            - name: own keyword
              ansible.builtin.command: id
              become_method: su
        YAML

      tasks = playbook.plays[0].tasks
      tasks[0].become_kw.method.must_equal("su")
      block_tasks = tasks[1].block_tasks || [] of Krikri::Task
      block_tasks.size.must_equal(1)
      block_tasks[0].become_kw.method.must_equal("doas")
      tasks[2].become_kw.method.must_equal("su")
    end

    it "merges args: (a sibling keyword) into a free-form module's params" do
      # args: is a sibling keyword merged into a free-form module's params
      # (command/shell's stdin:/chdir:/creates:/etc), not special_keys and
      # not the module name.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: cat
          args:
            stdin: "hello"
            chdir: /tmp
        YAML

      task.params["stdin"].must_equal("hello")
      task.params["chdir"].must_equal("/tmp")
    end

    it "wraps a free-form assert: that=... value as one condition string" do
      # ansible's parse_kv leaves a free-form `that=...` value a bare
      # string and its assert action wraps a non-list `that` as one
      # condition (`that = [that]`) - issue #2919.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.assert: that="{{ 1 == 1 }}"
        YAML

      task.params["that"].must_equal(%(["{{ 1 == 1 }}"]))
    end

    it "does not drop the whole task when become: is a templated string, not a literal boolean" do
      # become: accepts a templated string, not just a literal YAML
      # boolean; an unresolved value must not raise and drop the task.
      task = single_task(<<-YAML)
        - name: t
          become: "{{ some_var }}"
          ansible.builtin.debug:
            msg: hi
        YAML

      task.name.must_equal("t")
      task.become_kw.value?.must_equal(true)
    end

    it "still parses a literal become: boolean normally" do
      task = single_task(<<-YAML)
        - name: t
          become: false
          ansible.builtin.debug:
            msg: hi
        YAML

      task.become_kw.value?.must_equal(false)
    end

    it "lets a task's explicit become: false override a play-level become: true" do
      # `parse_become_value(...) || play.become` treats an explicit
      # `become: false` identically to absent, since false and nil are both
      # falsy to `||`; honor explicit false over a play-level become: true.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML
        - name: play
          hosts: all
          become: true
          tasks:
            - name: opts out
              become: false
              ansible.builtin.debug:
                msg: hi
            - name: inherits play become
              ansible.builtin.debug:
                msg: hi
        YAML
      )

      tasks = playbook.plays[0].tasks
      tasks[0].become_kw.value?.must_equal(false)
      tasks[1].become_kw.value?.must_equal(true)
    end

    it "applies the command line's -b/--become-user as the base default for plays, blocks and tasks" do
      # Issue #1479: become-family keywords resolve against the play while
      # parsing, so the CLI's become flags are the play's base
      # FieldAttribute default (base.py's
      # `default=context.cliargs_deferred_get('become')`), which any
      # keyword written in the playbook still overrides.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML, default_become: true, default_become_user: "nobody")
        - name: plain
          hosts: all
          tasks:
            - name: inherits
              ansible.builtin.debug: {msg: hi}
            - name: opts out
              become: false
              become_user: root
              ansible.builtin.debug: {msg: hi}
            - block:
                - name: block child
                  ansible.builtin.debug: {msg: hi}
        - name: explicit play
          hosts: all
          become: false
          tasks:
            - name: child of explicit play
              ansible.builtin.debug: {msg: hi}
        YAML

      plain = playbook.plays[0]
      plain.become?.must_equal(true)
      plain.become_user.must_equal("nobody")
      plain.tasks[0].become_kw.value?.must_equal(true)
      plain.tasks[0].become_kw.user.must_equal("nobody")
      plain.tasks[1].become_kw.value?.must_equal(false)
      plain.tasks[1].become_kw.user.must_equal("root")
      block_child = plain.tasks[2].block_tasks.try(&.first) || raise "block child missing"
      block_child.become_kw.value?.must_equal(true)
      block_child.become_kw.user.must_equal("nobody")

      explicit = playbook.plays[1]
      explicit.become?.must_equal(false)
      explicit.tasks[0].become_kw.value?.must_equal(false)
      explicit.tasks[0].become_kw.user.must_equal("nobody")
    end

    it "orders pre_tasks:, roles:, tasks:, and post_tasks: correctly, matching Ansible" do
      # pre_tasks:/post_tasks: are parsed like tasks: and run before/after
      # the play's own tasks.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML
        - name: play
          hosts: all
          pre_tasks:
            - name: pre one
              ansible.builtin.debug:
                msg: pre
          tasks:
            - name: main one
              ansible.builtin.debug:
                msg: main
          post_tasks:
            - name: post one
              ansible.builtin.debug:
                msg: post
        YAML
      )

      play = playbook.plays[0]
      play.tasks.map(&.name).must_equal(["pre one", "main one", "post one"])
    end

    it "recognizes community.general.gem: (Ansible's own FQCN for it), not just the bare gem: short name" do
      # gem is a community.general module; register it there (not as
      # ansible.builtin.gem) so bare and FQCN spellings both resolve.
      playbook = <<-YAML
        - name: Example play
          hosts: all
          gather_facts: false
          tasks:
            - name: install travis
              community.general.gem:
                name: travis
                state: present
        YAML

      result = Krikri::PlaybookParser.parse_string(playbook)

      result.plays[0].tasks.size.must_equal(1)
      result.plays[0].tasks[0].module_name.must_equal("community.general.gem")
    end

    it "refuses the whole playbook when the only play has no hosts field" do
      # Play.post_validate's required-field refusal aborts the load (issue
      # #2781), not a per-play warning ending in "No valid plays found in
      # playbook".
      assert_raises_message(Krikri::PlayHostsRequiredError, /The field 'hosts' is required but was not set/) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - name: No hosts
            tasks: []
          YAML
        )
      end
    end

    it "raises when the top-level document is not a list" do
      assert_raises_message(Krikri::PlaybookNotListError, /A playbook must be a list of plays, got a <class 'ansible.module_utils._internal._datatag._AnsibleTaggedDict'> instead/) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          name: Not a list
          YAML
        )
      end
    end

    it "raises a fatal InvalidRegisterError (aborts the whole playbook) when register: is not a legal identifier" do
      # Ansible validates the RAW register: value as a variable-name
      # identifier at task-load time (never templating it) and refuses the
      # whole run: "Invalid 'register' specified: Invalid variable name ..."
      # (rc=4, no PLAY RECAP).
      ["{{sources_register}}", "123bad", "foo bar", ""].each do |bad|
        assert_raises_message(Krikri::InvalidRegisterError,
          "Invalid 'register' specified: Invalid variable name '#{bad}'. #{REGISTER_RULES}") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - name: bad register
                  ansible.builtin.debug:
                    msg: hi
                  register: '#{bad}'
            YAML
          )
        end
      end
    end

    it "names a non-string register literal's YAML type (issue #2673)" do
      # register: goes through the same validate_variable_name, so
      # `register: 1` refuses "of type 'int'", a bool renders 'True' (the
      # check requires a str), a list drops the name, a projection dict's
      # int key refuses by type, and `register: null` is no register at all.
      {
        "1"        => "Invalid variable name '1' of type 'int'.",
        "true"     => "Invalid variable name 'True' of type 'bool'.",
        "1.5"      => "Invalid variable name '1.5' of type 'float'.",
        "[foo]"    => "Invalid variable name of type 'list'.",
        "{1: bar}" => "Invalid variable name '1' of type 'int'.",
      }.each do |literal, refusal|
        assert_raises_message(Krikri::InvalidRegisterError,
          "Invalid 'register' specified: #{refusal} #{REGISTER_RULES}") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - name: bad register
                  ansible.builtin.debug:
                    msg: hi
                  register: #{literal}
            YAML
          )
        end
      end
      # register: null never refuses - real's _validate_register returns
      # on a None value and the task runs unregistered.
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: null register
              ansible.builtin.debug:
                msg: hi
              register: null
        YAML
      )
    end

    it "renders ansible's [ERROR] + Origin + caused-by block for an invalid register: value" do
      # parse_string has no source file, so the exception carries no
      # render; the Origin block exists only when parsed from a file and
      # the source map has the register VALUE's own position (the opening
      # quote, issue #659).
      root = scratch_dir("playbook_parser_register_origin_spec")
      path = File.join(root, "site.yml")
      # The register: line must sit at line 8 with its quote at column 17
      # for the Origin to match real ansible byte for byte.
      File.write(path, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: register via template
              debug:
                msg: hi
              register: '{{sources_register}}'
        YAML

      ex = assert_raises(Krikri::InvalidRegisterError) do
        Krikri::PlaybookParser.parse(File.expand_path(path))
      end

      playbook_path = File.expand_path(path)
      origin = "Origin: #{playbook_path}:8:17"
      expected = <<-RENDER + "\n"
        [ERROR]: Invalid 'register' specified: Invalid variable name '{{sources_register}}'.

        Invalid 'register' specified.
        #{origin}

        6       debug:
        7         msg: hi
        8       register: '{{sources_register}}'
                          ^ column 17

        <<< caused by >>>

        Invalid variable name '{{sources_register}}'.
        #{origin}

        6       debug:
        7         msg: hi
        8       register: '{{sources_register}}'
                          ^ column 17

        Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores.

        RENDER

      ex.message.must_equal("Invalid 'register' specified: Invalid variable name '{{sources_register}}'. #{REGISTER_RULES}")
      ex.render.as(String).must_equal(expected)
    end

    it "still accepts a legal register: identifier, including underscores and digits after the first character" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: good register
              ansible.builtin.debug:
                msg: hi
              register: result_2
        YAML
      )

      playbook.plays[0].tasks[0].register.must_equal("result_2")
    end

    it "reports an invalid register: value through Python's repr()" do
      # ansible-core's validate_variable_name builds its message from
      # f'name {str(name)!r}', so the rejected name is repr'd: a backslash
      # doubles and a name holding a single quote comes back in double quotes
      # (issue #1218).
      assert_raises_message(Krikri::InvalidRegisterError,
        "Invalid 'register' specified: Invalid variable name 'registration\\\\'. #{REGISTER_RULES}") do
        Krikri::PlaybookParser.validate_register_name("registration\\")
      end

      assert_raises_message(Krikri::InvalidRegisterError,
        "Invalid 'register' specified: Invalid variable name \"foo'\". #{REGISTER_RULES}") do
        Krikri::PlaybookParser.validate_register_name("foo'")
      end

      root = scratch_dir("playbook_parser_register_repr_spec")
      path = File.join(root, "site.yml")
      File.write(path, "- hosts: localhost\n" \
                       "  connection: local\n" \
                       "  gather_facts: false\n" \
                       "  tasks:\n" \
                       "    - name: bad register\n" \
                       "      ansible.builtin.debug:\n" \
                       "        msg: hi\n" \
                       "      register: registration\\\n")

      ex = assert_raises(Krikri::InvalidRegisterError) do
        Krikri::PlaybookParser.parse(File.expand_path(path))
      end
      render = ex.render.as(String)
      render.includes?("[ERROR]: Invalid 'register' specified: Invalid variable name 'registration\\\\'.").must_equal(true)
      render.includes?("\nInvalid variable name 'registration\\\\'.\n").must_equal(true)
    end

    it "aborts the whole playbook parse for a removed ansible.builtin.include: task, not just skips it" do
      # ansible-core removed the `include:` action entirely and refuses to
      # start the run when a playbook uses it (rc=1, zero tasks execute).
      assert_raises_message(Krikri::RemovedActionError,
        "The 'ansible.builtin.include' action plugin has been removed. " \
        "Use include_tasks or import_tasks instead. This feature was " \
        "removed from ansible-core in a release after 2023-05-16.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: legacy include
                ansible.builtin.include:
                  file: something.yml
          YAML
        )
      end
    end

    it "also aborts for the bare (non-FQCN) include: spelling" do
      assert_raises_message(Krikri::RemovedActionError,
        "The 'ansible.builtin.include' action plugin has been removed. " \
        "Use include_tasks or import_tasks instead. This feature was " \
        "removed from ansible-core in a release after 2023-05-16.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: legacy include
                include: something.yml
          YAML
        )
      end
    end

    it "does NOT treat include_vars: (a real, still-valid directive) as the removed include: action" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: real task
              ansible.builtin.include_vars:
                file: something.yml
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "hard-stops the parse for a bare module name removed from ansible-core entirely (ec2_remote_facts)" do
      # A playbook with an `ec2_remote_facts:` task refuses to start
      # (rc=4, no PLAY RECAP) with the couldn't-resolve message even
      # behind a `when:`.
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'ec2_remote_facts'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module
                ec2_remote_facts:
          YAML
        )
      end
    end

    it "hard-stops the parse for the amazon.aws-qualified spelling of the removed module too" do
      assert_raises_message(Krikri::UnresolvedModuleError,
        /couldn't resolve module\/action 'amazon\.aws\.ec2_remote_facts'/) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module
                amazon.aws.ec2_remote_facts:
          YAML
        )
      end
    end

    it "hard-stops the parse for the community.aws-qualified spelling of ec2_elb_facts too" do
      assert_raises_message(Krikri::UnresolvedModuleError,
        /couldn't resolve module\/action 'community\.aws\.ec2_elb_facts'/) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module
                community.aws.ec2_elb_facts:
          YAML
        )
      end
    end

    it "hard-stops at the first unresolvable module, not a later removed include: action (CivicActions.ec2-800-53)" do
      # issue #1665: bare ec2_ami_find (removed from ansible-core in 2.9,
      # never migrated) refuses at load with rc=4 and the couldn't-resolve
      # wording, before a later `include:`.
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'ec2_ami_find'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Check if there is already an encrypted AMI with growpart disabled
                ec2_ami_find:
                  owner: self
                  name: "{{ image }}-{{ root }}gb-encrypted-nogrowpart"
              - name: Create encrypted AMI from unencrypted AMI (if needed)
                include: encrypt-ami.yml
          YAML
        )
      end
    end

    it "hard-stops the parse for a bare ec2_vpc task, before any templating (barraponto.aws-vpc)" do
      # issue #1842: bare ec2_vpc has no builtin-runtime redirect, so real
      # refuses the whole playbook at load (rc=4) before templating the
      # task's name/args.
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'ec2_vpc'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Ready up the {{ aws_vpc_cidr_block }} VPC
                register: aws_vpc_vpc
                ec2_vpc:
                  region: "{{ aws_vpc_region }}"
                  cidr_block: "{{ aws_vpc_cidr_block }}"
          YAML
        )
      end
    end

    it "hard-stops at the FIRST unresolvable module in task order, not a later tombstoned one (Aplyca.deployab)" do
      # issue #1592: the load-time check stops at the FIRST unresolvable
      # name in task order, not a later tombstoned one.
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'ec2_elb_facts'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Fail the play if version was not provided
                fail: msg="No version provided"
                when: version == ""
              - name: Get ELB facts
                ec2_elb_facts:
                  names: demo-a
              - name: Get Instance AMI facts
                ec2_remote_facts:
                  filters: {}
          YAML
        )
      end
    end

    it "hard-stops the parse for a module removed from community.general in v10 (consul_acl)" do
      # community.general's runtime.yml tombstones `consul_acl` (removed in
      # v10.0.0); refuse at load with the collection's own removal message,
      # rc=1.
      assert_raises_message(Krikri::RemovedModuleError,
        "The 'community.general.consul_acl' module has been removed. " \
        "Use community.general.consul_token and/or community.general.consul_policy instead. " \
        "This feature was removed from collection 'community.general' version 10.0.0.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module
                community.general.consul_acl:
          YAML
        )
      end
    end

    it "hard-stops the parse for a module removed from community.general in v2 (docker_service)" do
      # `docker_service` was removed from community.general in v2.0.0; its
      # runtime.yml tombstone carries the collection's own removal message,
      # rc=1.
      assert_raises_message(Krikri::RemovedModuleError,
        "The 'community.general.docker_service' module has been removed. " \
        "Use community.docker.docker_compose instead. " \
        "This feature was removed from collection 'community.general' version 2.0.0.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module
                community.general.docker_service:
          YAML
        )
      end
    end

    it "hard-stops the parse for a bare (unqualified) removed-module name too" do
      # Bare `docker_service:` resolves through ansible_builtin_runtime.yml's
      # redirect onto the tombstoned FQCN and refuses with the same removal
      # message (rc=1), from krikri's baked tables.
      assert_raises_message(Krikri::RemovedModuleError,
        "The 'community.general.docker_service' module has been removed. " \
        "Use community.docker.docker_compose instead. " \
        "This feature was removed from collection 'community.general' version 2.0.0.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module, bare name
                docker_service:
          YAML
        )
      end

      assert_raises_message(Krikri::RemovedModuleError,
        "The 'community.general.consul_acl' module has been removed. " \
        "Use community.general.consul_token and/or community.general.consul_policy instead. " \
        "This feature was removed from collection 'community.general' version 10.0.0.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed module, bare name
                consul_acl:
          YAML
        )
      end
    end

    it "hard-stops the parse for docker_compose (v1), removed from community.docker in v4.0.0, with its own removal message" do
      # `docker_compose` (compose v1) was removed from community.docker in
      # v4.0.0; bare and both collection-qualified spellings resolve through
      # redirects onto that tombstone and refuse with the collection's own
      # removal message (rc=1, no PLAY RECAP).
      removal_message = "The 'community.docker.docker_compose' module has been removed. " \
                        "This module uses docker-compose v1, which is End of Life since July 2022. " \
                        "Please migrate to community.docker.docker_compose_v2. " \
                        "This feature was removed from collection 'community.docker' version 4.0.0."

      ["docker_compose", "community.general.docker_compose", "community.docker.docker_compose"].each do |name|
        assert_raises_message(Krikri::UnresolvedModuleError, removal_message) do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - name: removed compose v1 module
                  #{name}:
                    project_src: /tmp/x
            YAML
          )
        end
      end
    end

    it "still resolves docker_compose_v2 (it is a separate, implemented plugin, not the removed v1)" do
      # Guard for the tombstone above: docker_compose_v2 is a distinct,
      # fully-implemented module - tombstoning docker_compose v1 must
      # not catch it.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: compose v2 stays fine
              community.docker.docker_compose_v2:
                project_src: /tmp/x
        YAML
      )

      playbook.plays[0].tasks.size.must_equal(1)
      playbook.plays[0].tasks[0].unavailable_module.must_be_nil
    end

    it "keeps a module from a capture-recognized collection as unavailable_module, no longer raising" do
      # Ansible resolves a task's module lazily, per task, only once the
      # task is about to run: a module from a recognized collection parses
      # with unavailable_module set and takes the runtime skip path instead
      # of aborting the whole load.
      #
      # A collection the capture RECOGNIZED is undecidable, not a miss:
      # only a collection the capture never saw at all is a definitive miss
      # (issue #1909, below).
      task = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: unported module in a real unported collection
              kubernetes.core.helm_repository:
                repo_name: foo
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("kubernetes.core.helm_repository")
    end

    # Issue #1909: an FQCN under a collection the capture never saw is a
    # definitive miss - real's loader finds no such installed collection
    # and refuses the whole playbook at load (rc=4, couldn't-resolve line
    # plus the task's Origin), even with an undefined var in its name.
    it "refuses an FQCN under a collection the capture never saw, before arg templating (issue #1909)" do
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'nebulon.nebulon_on.neb_npod_info'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Retrieve nPod by name
                nebulon.nebulon_on.neb_npod_info:
                  name: "{{ npod_name }}"
          YAML
        )
      end
    end

    it "does not refuse an FQCN the playbook-adjacent collections tree provides (issue #1909)" do
      # The playbook-adjacent collections tree is play input; real
      # resolves the FQCN there.
      dir = scratch_dir("parser-adjacent-fqcn")
      FileUtils.mkdir_p(File.join(dir, "collections", "ansible_collections", "nebulon", "nebulon_on"))
      playbook = File.join(dir, "playbook.yml")
      File.write(playbook, <<-YAML)
        - hosts: all
          tasks:
            - name: Retrieve nPod by name
              nebulon.nebulon_on.neb_npod_info:
                name: "{{ npod_name }}"
        YAML
      task = Krikri::PlaybookParser.parse(playbook).plays[0].tasks[0]
      task.unavailable_module.must_equal("nebulon.nebulon_on.neb_npod_info")
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end

    it "keeps a not-yet-implemented module from a RECOGNIZED collection as unavailable_module too" do
      # A real builtin spelling krikri hasn't implemented
      # (ansible.builtin.macports, redirected to community.general.macports)
      # and an unimplemented module inside an implemented collection
      # (amazon.aws) both parse through with unavailable_module set. The
      # verdict comes from krikri's baked tables, never the controller's
      # installed collections.
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: unimplemented builtin
                ansible.builtin.macports:
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("ansible.builtin.macports")

      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: unimplemented module in an implemented collection
                amazon.aws.autoscaling_group_info:
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("amazon.aws.autoscaling_group_info")
    end

    # A BARE spelling whose builtin redirect chain ends in a captured miss
    # refuses the whole playbook at load (issue #1986); the graceful
    # unavailable-module flow deliberately does not cover it.
    it "refuses a bare spelling whose builtin redirect chain is a captured miss (issue #1986)" do
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'os_server_facts'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Gather server info
                os_server_facts:
                  cloud: mycloud
          YAML
        )
      end
    end

    # Issue #3087: amazon.aws's real releases ship `aws_s3` as a redirect
    # to `s3_object`, so bare `aws_s3:` and the FQCN both resolve on a
    # controller with amazon.aws installed. The baked amazon.aws tree is
    # empty, so both stay on the graceful skip path instead of refusing.
    it "leaves aws_s3 on the graceful unavailable path (issue #3087)" do
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Copy tar file to s3 bucket
                aws_s3:
                  bucket: mybucket
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("aws_s3")

      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: Copy tar file to s3 bucket
                amazon.aws.aws_s3:
                  bucket: mybucket
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("amazon.aws.aws_s3")
    end

    # Issue #3226: amazon.aws redirects ec2_group to ec2_security_group and
    # krikri implements ec2_security_group natively, so both the bare name
    # (through the builtin runtime then amazon.aws's own routing) and the
    # FQCN resolve onto the plugin real would run.
    it "resolves ec2_group through the full redirect chain (issue #3226)" do
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: create worker security group
                ec2_group:
                  name: k8s-workers
        YAML
      ).plays[0].tasks[0]
      task.module_name.must_equal("amazon.aws.ec2_security_group")
      task.unavailable_module.must_be_nil
      task.action_name.must_equal("ec2_group")

      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: create worker security group
                amazon.aws.ec2_group:
                  name: k8s-workers
        YAML
      ).plays[0].tasks[0]
      task.module_name.must_equal("amazon.aws.ec2_security_group")
      task.unavailable_module.must_be_nil
    end

    it "does not refuse when the playbook-adjacent collections tree provides the redirect target" do
      # The playbook-adjacent collections tree is play input; real
      # resolves the bare spelling there and krikri leaves the task on the
      # graceful skip path.
      dir = scratch_dir("parser-adjacent-collections")
      FileUtils.mkdir_p(File.join(dir, "collections", "ansible_collections", "openstack", "cloud"))
      playbook = File.join(dir, "playbook.yml")
      File.write(playbook, <<-YAML)
        - hosts: all
          tasks:
            - name: Gather server info
              os_server_facts:
                cloud: mycloud
        YAML
      task = Krikri::PlaybookParser.parse(playbook).plays[0].tasks[0]
      task.unavailable_module.must_equal("os_server_facts")
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end

    it "keeps an FQCN and an uncaptured redirect target on the lazy unavailable path" do
      # An FQCN names a collection release krikri cannot pin, so it stays
      # graceful even when the capture kept no tree for that collection.
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: unimplemented module in an implemented collection
                amazon.aws.autoscaling_group_info:
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("amazon.aws.autoscaling_group_info")

      # google.cloud has routing data only, so the builtin redirect into
      # it is undecidable rather than a miss a controller with that
      # collection installed would refuse (issue #1744).
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: create boot-disk
                gcp_compute_disk:
                  name: boot-disk-01
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("gcp_compute_disk")
    end

    # Issue #2895: real resolves every task's action while loading the
    # playbook, so a misspelled `ansible.builtin.<name>` refuses the whole
    # run (rc=4, no PLAY output) even behind `when: false`.
    it "refuses an ansible.builtin module name ansible-core does not ship (issue #2895)" do
      ["ansible.builtin.setupp", "ansible.legacy.frobnicate_xyz"].each do |name|
        assert_raises_message(Krikri::UnresolvedModuleError,
          "couldn't resolve module/action '#{name}'. " \
          "This often indicates a misspelling, missing collection, or incorrect module path.") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - #{name}:
                  when: false
            YAML
          )
        end
      end
    end

    it "refuses a bare module name no captured collection ships (issue #2895)" do
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action 'bogus_module_xyz'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - bogus_module_xyz:
              - debug: msg="never"
          YAML
        )
      end
    end

    it "refuses a bare name only an unscoped collection ships (issue #3131)" do
      # Real's legacy module finder never scans unscoped collections for a
      # bare name, so community.general's git_config_info/btrfs_subvolume
      # cannot resolve without a collections: scope and refuse at load.
      ["git_config_info", "btrfs_subvolume"].each do |name|
        assert_raises_message(Krikri::UnresolvedModuleError,
          "couldn't resolve module/action '#{name}'. " \
          "This often indicates a misspelling, missing collection, or incorrect module path.") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - #{name}:
            YAML
          )
        end
      end
    end

    it "keeps a bare name in the collections: scope on the lazy unavailable path (issue #3131)" do
      task = Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            collections:
              - community.general
            tasks:
              - git_config_info:
        YAML
      ).plays[0].tasks[0]
      task.unavailable_module.must_equal("git_config_info")
    end

    it "does not refuse a bare name the playbook-adjacent collections tree ships (issue #2895)" do
      dir = scratch_dir("parser-adjacent-bare")
      FileUtils.mkdir_p(File.join(dir, "collections", "ansible_collections", "acme", "tools", "plugins", "modules"))
      File.write(File.join(dir, "collections", "ansible_collections", "acme", "tools", "plugins", "modules", "widget_xyz.py"),
        "#!/usr/bin/python\n")
      playbook = File.join(dir, "playbook.yml")
      File.write(playbook, <<-YAML)
        - hosts: all
          tasks:
            - widget_xyz:
        YAML
      task = Krikri::PlaybookParser.parse(playbook).plays[0].tasks[0]
      task.unavailable_module.must_equal("widget_xyz")
    ensure
      FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    end

    # Same required-field refusal as the only-play case above, reached
    # through a play that sets other fields but still no hosts:.
    it "raises the hosts required-field refusal for a play that names no hosts" do
      assert_raises_message(Krikri::PlayHostsRequiredError, /The field 'hosts' is required but was not set/) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - tasks: []
          YAML
        )
      end
    end
  end

  describe "notify: handler-name validation is NOT done at parse time" do
    # An unmatched notify: is Ansible's error only when the notifying task
    # actually fires it at run time: an `ok` or skipped task notifies
    # nothing and completes green even with a nonexistent handler name.
    # The check lives in TaskExecutor#notify_handlers (see cli_spec.cr and
    # HandlerNotFoundError).
    it "parses a bare literal notify: target with no matching handler without raising" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: touch a file
              ansible.builtin.file:
                path: /tmp/x
                state: touch
              notify: restart httpd
          handlers:
            - name: restart apache2
              ansible.builtin.debug:
                msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "does not raise when the notify: target matches a real handler name" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: touch a file
              ansible.builtin.file:
                path: /tmp/x
                state: touch
              notify: restart httpd
          handlers:
            - name: restart httpd
              ansible.builtin.debug:
                msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "does not raise when the notify: target matches a handler's listen: topic" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: touch a file
              ansible.builtin.file:
                path: /tmp/x
                state: touch
              notify: webserver restarted
          handlers:
            - name: restart httpd
              listen: webserver restarted
              ansible.builtin.debug:
                msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "does not raise for a templated notify: target (unresolvable statically)" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: touch a file
              ansible.builtin.file:
                path: /tmp/x
                state: touch
              notify: "{{ some_handler_var }}"
          handlers:
            - name: unrelated handler
              ansible.builtin.debug:
                msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "does not raise for a role-qualified (' : '-shaped) notify: target" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: touch a file
              ansible.builtin.file:
                path: /tmp/x
                state: touch
              notify: "some_role : restart httpd"
          handlers:
            - name: restart httpd
              ansible.builtin.debug:
                msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
    end

    it "parses a play with no handlers:" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: plain task
              ansible.builtin.debug:
                msg: hi
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
      result.plays[0].handlers.size.must_equal(0)
      result.plays[0].tasks[0].notify.must_be_nil
    end

    it "parses a handler nested inside a block:" do
      result = Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - block:
                - name: touch a file
                  ansible.builtin.file:
                    path: /tmp/x
                    state: touch
                  notify: restart httpd
          handlers:
            - block:
                - name: restart httpd
                  ansible.builtin.debug:
                    msg: restarted
        YAML
      )
      result.plays[0].tasks.size.must_equal(1)
      result.plays[0].handlers[0].block_tasks.try(&.[0].name).must_equal("restart httpd")
      block_task = result.plays[0].tasks[0]
      block_task.block_tasks.try(&.[0].notify).must_equal(["restart httpd"])
    end
  end

  describe ".validate" do
    it "warns about plays with no tasks" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML
        - name: Empty play
          hosts: all
        YAML
      )

      warnings = Krikri::PlaybookParser.validate(playbook)
      warnings.any?(&.includes?("has no tasks")).must_equal(true)
    end
  end

  describe ".stats" do
    it "counts plays, tasks, handlers and distinct modules" do
      playbook = Krikri::PlaybookParser.parse_string(VALID_PLAYBOOK)
      stats = Krikri::PlaybookParser.stats(playbook)

      stats["plays"].must_equal(1)
      stats["tasks"].must_equal(1)
      stats["handlers"].must_equal(1)
      stats["modules_used"].must_equal(2)
    end
  end

  describe "loop parsing" do
    it "parses loop: into loop_items" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          loop: [a, b, c]
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["a", "b", "c"])
    end

    it "parses with_items: into loop_items (same as loop:)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_items: [a, b, c]
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["a", "b", "c"])
    end

    it "parses a single-element-array with_items holding a template as a loop template" do
      # `with_items: ["{{ some_list | map(...) | ... }}"]` is the shape roles
      # (dev-sec os_hardening's yum gpg-check) use; Ansible flattens one
      # level so the template (expanding to a list) becomes the items. It
      # must be captured as a runtime-resolved loop template, not treated as
      # one literal item equal to the "{{ ... }}" string.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.file:
            path: "{{ item }}"
            state: absent
          with_items:
            - "{{ my_list | default([]) | map(attribute='path') | list }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_items")
      task.loop_kw.template.must_equal("{{ my_list | default([]) | map(attribute='path') | list }}")
    end

    it "parses a single-element-array with_items whose item merely embeds a template as a literal loop_items entry, not a loop template" do
      # A single LITERAL loop item whose text embeds a template (e.g. a
      # SQL string with `{{ mysql_root_username }}`) is not a
      # list-producing template: only an element that IS one bare `{{ ... }}`
      # expression is.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: '{{ item }}'
          with_items:
            - "DELETE FROM mysql.user WHERE User='{{ mysql_root_username }}' AND Host NOT IN ('localhost')"
        YAML

      task.loop_kw.template_kind.must_be_nil
      task.loop_kw.items.try(&.size).must_equal(1)
      task.loop_kw.items.try(&.first.as_s).must_equal(
        "DELETE FROM mysql.user WHERE User='{{ mysql_root_username }}' AND Host NOT IN ('localhost')"
      )
    end

    it "parses with_list: like loop:, without with_items:'s flatten flag" do
      # with_list: is loop: under its legacy name in Ansible (it is
      # rewritten to the same loop machinery), so its literal value is
      # already the item list - unlike with_items:, which still flattens
      # one level at execution time.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_list: [a, b, c]
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["a", "b", "c"])
      task.loop_kw.items_needs_flatten?.must_equal(false)
    end

    it "parses a scalar with_list: literal as a single loop item" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_list: foo
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["foo"])
    end

    it "parses a single-element-array with_list: holding a template as a loop template" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_list:
            - "{{ my_list }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_list")
      task.loop_kw.template.must_equal("{{ my_list }}")
      task.loop_kw.template_array_wrapped?.must_equal(true)
    end

    it "defers a one-element-array with_nested: source to runtime instead of reading it as a list-producing template" do
      # with_nested:'s value is a list of independent cartesian factors,
      # not an item list, so its one-element array is a single SOURCE
      # resolved by resolve_loop_nested at execution time.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_nested:
            - "{{ users }}"
        YAML

      task.loop_kw.template_kind.must_be_nil
      task.loop_kw.items.must_be_nil
      task.loop_kw.nested_sources.must_equal(["{{ users }}"])
    end

    it "defers a one-element-array with_together: source to runtime instead of reading it as a list-producing template" do
      # with_together: defers to its runtime resolver too, zipping the
      # resolved sources instead of running once with `item` unbound.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_together:
            - "{{ users }}"
        YAML

      task.loop_kw.template_kind.must_be_nil
      task.loop_kw.items.must_be_nil
      task.loop_kw.together_sources.must_equal(["{{ users }}"])
    end

    it "parses loop_control.loop_var onto the task" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.include_tasks: inner.yml
          loop_control:
            loop_var: mount
          loop:
            - { path: /boot }
        YAML

      task.loop_kw.var.must_equal("mount")
    end

    it "leaves loop_var nil when no loop_control is given (defaults to item)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "hi"
          loop: [a, b]
        YAML

      task.loop_kw.var.must_be_nil
    end

    it "parses with_dict: into key/value loop_items" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item.key }}={{ item.value }}"
          with_dict:
            one: "1"
            two: "2"
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      items.size.must_equal(2)
      items.map(&.["key"].as_s).must_equal(["one", "two"])
    end

    it "parses a with_dict: LIST of dicts into per-element key/value loop_items" do
      # A list-form with_dict: takes its terms from the list, each element
      # contributing its own {'key','value'} items.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item.key }}={{ item.value }}"
          with_dict:
            - name: "x"
            - timezone: "y"
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      items.map(&.["key"].as_s).must_equal(["name", "timezone"])
      items.map(&.["value"].as_s).must_equal(["x", "y"])
    end

    it "defers a with_dict: LIST with a non-dictionary term to the executor" do
      # The dict lookup validates every term before producing any item, so
      # the typed refusal is a runtime failure - the parse keeps the raw
      # terms for the executor's LoopLookupError channel.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_dict:
            - name: 1
            - scalar
        YAML

      task.loop_kw.items.must_be_nil
      terms = task.loop_kw.dict_terms.as(JSON::Any).as_a
      terms.size.must_equal(2)
      terms[1].as_s.must_equal("scalar")
    end

    it "parses with_nested: into a cartesian-product loop" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_nested:
            - [a, b]
            - [x, y]
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      items.map(&.as_a.map(&.as_s)).must_equal([["a", "x"], ["a", "y"], ["b", "x"], ["b", "y"]])
    end

    it "defers a with_nested: array with templated scalar sources to runtime" do
      # Each source is a whole-list variable reference, so the cartesian
      # product's factor sizes (including zero) are only knowable at
      # execution time.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_nested:
            - "{{ users }}"
            - "{{ groups }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.nested_sources.must_equal(["{{ users }}", "{{ groups }}"])
    end

    it "parses with_together: into an elementwise-zip loop" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_together:
            - [a, b]
            - [x, y]
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      items.map(&.as_a.map(&.as_s)).must_equal([["a", "x"], ["b", "y"]])
    end

    it "defers a with_together: array with templated scalar sources to runtime" do
      # manala.accounts-shaped: each source is a whole-list variable
      # reference (and may be empty), so the zip's row count is only
      # knowable at execution time - same defer design as with_nested's
      # own templated-source shape above.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_together:
            - "{{ users }}"
            - "{{ groups }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.together_sources.must_equal(["{{ users }}", "{{ groups }}"])
    end

    it "parses with_sequence: into a numeric range" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_sequence: "start=1 end=3"
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["1", "2", "3"])
    end

    it "parses with_sequence: in the plugin's shortcut form" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_sequence: "2-10/2"
        YAML

      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["2", "4", "6", "8", "10"])
    end

    it "defers a templated with_sequence: to runtime instead of dropping the task" do
      # Issue #55 (cloned_interfaces.yml): the spec templates per host at
      # runtime, so defer it like a templated loop:/with_items: source.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_sequence: start=0 end="{{ n | int - 1 }}" format=e%d
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_sequence")
      task.loop_kw.sequence_terms.must_equal([%(start=0 end="{{ n | int - 1 }}" format=e%d)])
    end

    it "defers an unquoted numeric with_sequence: as the plugin's typed-term failure" do
      # Issue #2804: YAML types `3` before the loop source is text, and the
      # plugin's SHORTCUT.match raises TypeError on an int. That is a TASK
      # failure in real, so the parse defers it instead of expanding 1..3.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_sequence: 3
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_sequence")
      task.loop_kw.sequence_type_error.must_equal(
        "unknown error parsing with_sequence arguments: 3. " \
        "Error was: expected string or bytes-like object, got '_AnsibleTaggedInt'")
    end

    it "defers a with_sequence: the plugin's integer coercion refuses" do
      # Issue #2804: the shortcut form accepts 0x-prefixed text but the
      # plugin's config layer parses numbers with Decimal, which refuses
      # it - a task failure, not a parse-time one.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_sequence: "0x10-12"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_sequence")
      task.loop_kw.sequence_terms.must_equal(["0x10-12"])
    end

    it "parses with_indexed_items: into [index, value] pairs" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_indexed_items: [x, y]
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      # Int index - Python enumerate() semantics.
      items.map(&.as_a.map(&.raw)).must_equal([[0, "x"], [1, "y"]])
    end

    it "parses a bare scalar with_nested: source as one term iterated per character (issue #1956)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_nested: cd
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      # One literal lookup term whose characters each form a one-element
      # product.
      items.map(&.as_a.map(&.as_s)).must_equal([["c"], ["d"]])
    end

    it "parses a bare scalar with_together: source as one term iterated per character (issue #1956)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_together: cd
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      items.map(&.as_a.map(&.as_s)).must_equal([["c"], ["d"]])
    end

    it "parses a bare scalar with_indexed_items: source as one enumerated term (issue #1956)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_indexed_items: my_list
        YAML

      items = task.loop_kw.items.as(Array(JSON::Any))
      # The scalar is ONE term, so enumerate() yields exactly one pair.
      items.map(&.as_a.map(&.raw)).must_equal([[0, "my_list"]])
    end

    it "parses with_fileglob: into raw patterns (resolved at execution time)" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          with_fileglob: "/etc/*.conf"
        YAML

      task.loop_kw.fileglob.must_equal(["/etc/*.conf"])
      task.loop_kw.items.must_be_nil
    end

    it "stashes a variable-referenced loop: as a template for the executor to resolve" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          loop: "{{ colors }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("loop")
      task.loop_kw.template.must_equal("{{ colors }}")
    end

    it "stashes a variable-referenced with_dict: as a template for the executor to resolve" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item.key }}={{ item.value }}"
          with_dict: "{{ some_dict }}"
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.template_kind.must_equal("with_dict")
      task.loop_kw.template.must_equal("{{ some_dict }}")
    end

    it "leaves loop_items nil for a task without any loop source" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
        YAML

      task.loop_kw.items.must_be_nil
      task.loop_kw.fileglob.must_be_nil
    end
  end

  describe "until / retries / delay parsing" do
    it "parses until, retries and delay" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          until: result.rc == 0
          retries: 5
          delay: 2
        YAML

      task.until_condition.must_equal("result.rc == 0")
      task.retries.must_equal(5)
      task.delay.must_equal(2)
    end

    it "defaults retries to 3 and delay to 5 when omitted" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          until: result.rc == 0
        YAML

      task.retries.must_equal(3)
      task.delay.must_equal(5)
    end

    # Ansible accepts a LIST of until: clauses (ANDed); do not stringify
    # the list as its literal to_s.
    it "parses a single-clause until: list as the bare clause" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          until:
            - result is succeeded
        YAML

      task.until_condition.must_equal("result is succeeded")
    end

    it "parses a multi-clause until: list as an AND of the clauses" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          until:
            - result is succeeded
            - result.rc == 0
        YAML

      task.until_condition.must_equal("(result is succeeded) and (result.rc == 0)")
    end
  end

  describe "changed_when / failed_when parsing" do
    it "parses changed_when and failed_when as strings" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          changed_when: result.rc != 0
          failed_when: "'ERROR' in result.stdout"
        YAML

      task.changed_when.must_equal("result.rc != 0")
      task.failed_when.must_equal("'ERROR' in result.stdout")
    end

    it "parses a bare boolean changed_when: false into Python text \"False\"" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          changed_when: false
        YAML

      task.changed_when.must_equal("False")
    end

    it "leaves changed_when and failed_when nil when omitted" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
        YAML

      task.changed_when.must_be_nil
      task.failed_when.must_be_nil
    end
  end

  describe "conditional keywords explicitly set to null" do
    # A bare `when:` (YAML null), an empty list, and a list of only nulls
    # all mean "keyword not given" and the task runs; an explicitly empty
    # STRING is refused ("Empty conditional expressions are not allowed",
    # issue #1204).
    it "treats a bare when: as no condition at all" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          when:
        YAML

      task.when_condition.must_be_nil
      task.when_condition_list.must_be_nil
    end

    it "treats an empty when: list, and a list of only nulls, as no condition" do
      empty_list = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          when: []
        YAML

      null_list = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          when:
            -
        YAML

      empty_list.when_condition.must_be_nil
      null_list.when_condition.must_be_nil
    end

    it "keeps an explicitly empty when: string for the evaluator to refuse" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          when: ""
        YAML

      task.when_condition.must_equal("")
    end

    it "treats bare until:/changed_when:/failed_when: as not given" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          register: result
          until:
          changed_when:
          failed_when:
        YAML

      task.until_condition.must_be_nil
      task.changed_when.must_be_nil
      task.failed_when.must_be_nil
    end
  end

  describe "delegate_to / run_once parsing" do
    it "parses delegate_to as a string" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
          delegate_to: localhost
        YAML

      task.delegate_to.must_equal("localhost")
    end

    it "parses a templated delegate_to" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
          delegate_to: "{{ target_host }}"
        YAML

      task.delegate_to.must_equal("{{ target_host }}")
    end

    it "parses run_once: true" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
          run_once: true
        YAML

      task.run_once?.must_equal(true)
    end

    it "defaults run_once to false and delegate_to to nil when omitted" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
        YAML

      task.run_once?.must_equal(false)
      task.delegate_to.must_be_nil
    end
  end

  describe "task-level vars: parsing" do
    # task.vars: is folded into VariableContext#build at highest priority;
    # a plain task's own vars: must be parsed into task.vars for {{ }},
    # when: and assert: that: alike.

    it "parses a task's own vars: into task.vars" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
          vars:
            my_var: 3
        YAML

      task.vars["my_var"]?.try(&.as_i).must_equal(3)
    end

    it "parses vars: listed before the module key without it being mistaken for the module name" do
      # special_keys (used to find "the first key that isn't a keyword,
      # that's the module") must include "vars": a task listing vars:
      # before its module key must not pick "vars" as the module name.
      task = single_task(<<-YAML)
        - name: t
          vars:
            my_var: 3
          ansible.builtin.debug:
            msg: hello
        YAML

      task.module_name.must_equal("ansible.builtin.debug")
      task.vars["my_var"]?.try(&.as_i).must_equal(3)
    end

    it "keeps task-level vars: scoped to that task only, not shared across tasks" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: p
          hosts: all
          tasks:
            - name: t1
              ansible.builtin.debug:
                msg: hello
              vars:
                my_var: 3
            - name: t2
              ansible.builtin.debug:
                msg: hello
        YAML

      playbook.plays[0].tasks[0].vars["my_var"]?.try(&.as_i).must_equal(3)
      playbook.plays[0].tasks[1].vars.has_key?("my_var").must_equal(false)
    end

    it "defaults task.vars to empty when no vars: key is given" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hello
        YAML

      task.vars.must_be_empty
    end
  end

  describe "async / poll parsing" do
    it "parses async and poll as integers" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          async: 30
          poll: 5
        YAML

      task.async_seconds.must_equal(30)
      task.poll_seconds.must_equal(5)
    end

    it "parses poll: 0 (fire-and-forget) as zero, not nil" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
          async: 30
          poll: 0
        YAML

      task.poll_seconds.must_equal(0)
    end

    it "leaves async_seconds and poll_seconds nil when omitted" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /bin/true
        YAML

      task.async_seconds.must_be_nil
      task.poll_seconds.must_be_nil
    end
  end

  describe "block / rescue / always parsing" do
    it "parses block: into block_tasks and marks the task as a block" do
      task = single_task(<<-YAML)
        - name: my block
          block:
            - name: inner one
              ansible.builtin.debug:
                msg: one
            - name: inner two
              ansible.builtin.debug:
                msg: two
        YAML

      task.block?.must_equal(true)
      task.module_name.must_equal("_block")
      block_tasks = task.block_tasks.as(Array(Krikri::Task))
      block_tasks.map(&.name).must_equal(["inner one", "inner two"])
      block_tasks.map(&.module_name).must_equal(["ansible.builtin.debug", "ansible.builtin.debug"])
    end

    it "parses rescue: and always: alongside block:" do
      task = single_task(<<-YAML)
        - name: my block
          block:
            - name: risky
              ansible.builtin.command: /bin/false
          rescue:
            - name: recover
              ansible.builtin.debug:
                msg: recovering
          always:
            - name: cleanup
              ansible.builtin.debug:
                msg: cleaning up
        YAML

      task.block_tasks.as(Array(Krikri::Task)).map(&.name).must_equal(["risky"])
      task.rescue_tasks.as(Array(Krikri::Task)).map(&.name).must_equal(["recover"])
      task.always_tasks.as(Array(Krikri::Task)).map(&.name).must_equal(["cleanup"])
    end

    # `become:`/`become_user:` set at the BLOCK level are inherited by
    # nested tasks with Ansible's precedence (task > block > role > play).
    it "inherits become:/become_user: from an enclosing block onto its child tasks" do
      task = single_task(<<-YAML)
        - name: my block
          become: true
          become_user: dockeruser
          block:
            - name: inner (no become of its own)
              ansible.builtin.debug:
                msg: hi
        YAML

      inner = task.block_tasks.as(Array(Krikri::Task)).first
      inner.become_kw.value?.must_equal(true)
      inner.become_kw.user.must_equal("dockeruser")
    end

    it "lets a child task's own become:/become_user: override the enclosing block's" do
      task = single_task(<<-YAML)
        - name: my block
          become: true
          become_user: dockeruser
          block:
            - name: inner (its own become_user)
              become_user: someoneelse
              ansible.builtin.debug:
                msg: hi
        YAML

      inner = task.block_tasks.as(Array(Krikri::Task)).first
      inner.become_kw.value?.must_equal(true)
      inner.become_kw.user.must_equal("someoneelse")
    end

    # Issue #89: delegate_to: set at the BLOCK level is inherited into every
    # task under block:/rescue:/always:, with the child's own value winning
    # (task > block).
    it "inherits a block-level delegate_to: onto every task nested in block:/rescue:/always:" do
      task = single_task(<<-YAML)
        - name: my block
          delegate_to: localhost
          block:
            - name: inner (no delegate of its own)
              ansible.builtin.debug:
                msg: hi
          rescue:
            - name: rescue (no delegate of its own)
              ansible.builtin.debug:
                msg: recovering
          always:
            - name: always (no delegate of its own)
              ansible.builtin.debug:
                msg: cleaning up
        YAML

      task.delegate_to.must_equal("localhost")
      task.block_tasks.as(Array(Krikri::Task)).first.delegate_to.must_equal("localhost")
      task.rescue_tasks.as(Array(Krikri::Task)).first.delegate_to.must_equal("localhost")
      task.always_tasks.as(Array(Krikri::Task)).first.delegate_to.must_equal("localhost")
    end

    it "lets a child task's own delegate_to: override the enclosing block's, including through nested blocks" do
      task = single_task(<<-YAML)
        - name: my block
          delegate_to: localhost
          block:
            - name: inner (keeps the block's delegate)
              ansible.builtin.debug:
                msg: hi
            - name: inner (its own delegate)
              delegate_to: otherhost
              ansible.builtin.debug:
                msg: hi
            - name: nested block (no delegate of its own)
              block:
                - name: innermost (no delegate of its own)
                  ansible.builtin.debug:
                    msg: hi
        YAML

      children = task.block_tasks.as(Array(Krikri::Task))
      children[0].delegate_to.must_equal("localhost")
      children[1].delegate_to.must_equal("otherhost")
      nested = children[2]
      nested.delegate_to.must_equal("localhost")
      nested.block_tasks.as(Array(Krikri::Task)).first.delegate_to.must_equal("localhost")
    end

    it "leaves rescue_tasks/always_tasks nil when not specified" do
      task = single_task(<<-YAML)
        - name: my block
          block:
            - name: inner
              ansible.builtin.debug:
                msg: hi
        YAML

      task.rescue_tasks.must_be_nil
      task.always_tasks.must_be_nil
    end

    it "parses when:/ignore_errors:/tags: at the block level" do
      task = single_task(<<-YAML)
        - name: my block
          when: some_var == "yes"
          ignore_errors: true
          tags: [risky]
          block:
            - name: inner
              ansible.builtin.debug:
                msg: hi
        YAML

      task.when_condition.must_equal(%(some_var == "yes"))
      task.ignore_errors_kw.value?.must_equal(true)
      task.tags.must_equal(["risky"])
    end

    it "defaults a templated ignore_errors: to true, same heuristic as become:'s own templated-value fix" do
      # ignore_errors: is a plain parse-time Bool; a templated string can't
      # be fully resolved without deferring to runtime, so don't fall
      # through to false for non-literal values.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          ignore_errors: "{{ some_var }}"
        YAML

      task.ignore_errors_kw.value?.must_equal(true)
    end

    it "supports nested blocks inside a block" do
      task = single_task(<<-YAML)
        - name: outer
          block:
            - name: inner block
              block:
                - name: innermost
                  ansible.builtin.debug:
                    msg: hi
        YAML

      outer_children = task.block_tasks.as(Array(Krikri::Task))
      outer_children.size.must_equal(1)
      inner_block = outer_children[0]
      inner_block.block?.must_equal(true)
      inner_block.block_tasks.as(Array(Krikri::Task)).map(&.name).must_equal(["innermost"])
    end

    it "parses a block containing an unimplemented module, keeping it as unavailable_module" do
      task = single_task(<<-YAML)
        - name: my block
          block:
            - name: good
              ansible.builtin.debug:
                msg: hi
            - name: bad
              ansible.builtin.macports: {}
        YAML
      children = task.block_tasks.as(Array(Krikri::Task))
      children[0].unavailable_module.must_be_nil
      children[1].unavailable_module.must_equal("ansible.builtin.macports")
    end
  end

  describe "block/rescue/always in .validate and .stats" do
    it "counts nested block/rescue/always tasks in .stats, not the block pseudo-task itself" do
      stats = Krikri::PlaybookParser.stats(Krikri::PlaybookParser.parse_string(PLAYBOOK_WITH_BLOCK))
      # inner one + inner two + inner three = 3 real tasks, across 2
      # distinct modules (ansible.builtin.debug, ansible.builtin.command).
      stats["tasks"].must_equal(3)
      stats["modules_used"].must_equal(2)
    end

    it "does not flag the block pseudo-module itself as an unimplemented plugin" do
      # Without recursing into block_tasks, .validate would see module_name
      # "_block" directly (it's deliberately not in AVAILABLE_PLUGINS) and
      # spuriously warn "uses unimplemented plugin: _block" on every block.
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: play
          hosts: all
          tasks:
            - name: my block
              block:
                - name: inner
                  ansible.builtin.debug:
                    msg: hi
        YAML

      warnings = Krikri::PlaybookParser.validate(playbook)
      warnings.any?(&.includes?("_block")).must_equal(false)
    end
  end

  describe "roles: wiring" do
    it "runs role tasks before the play's own tasks:, in role list order" do
      root = scratch_dir("playbook_parser_roles_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: role task
          ansible.builtin.debug:
            msg: from role
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
          tasks:
            - name: own task
              ansible.builtin.debug:
                msg: from play
        YAML

      playbook = Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))

      playbook.plays[0].tasks.map(&.name).must_equal(["role task", "own task"])
    end

    it "templates an import_tasks: file path against the role's own defaults/vars" do
      # import_tasks:'s file path is templated against the role's own
      # defaults/vars at parse time.
      root = scratch_dir("playbook_parser_import_tasks_templated_path_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks", "rhel7stig"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
      File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), "stig_version: rhel7\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: import versioned stig tasks
          import_tasks: "{{ stig_version }}stig/main.yml"
        YAML
      File.write(File.join(root, "roles", "myrole", "tasks", "rhel7stig", "main.yml"), <<-YAML)
        - name: stig task
          ansible.builtin.debug:
            msg: stig ran
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      playbook = Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))

      playbook.plays[0].tasks.map(&.name).must_equal(["stig task"])
    end

    it "treats a comment-only import_tasks: target as zero tasks, not an error" do
      # YAML.parse returns nil for a comment-only document, not an empty
      # array; a comment-only tasks file means zero tasks, not "Imported
      # tasks file must be a YAML list".
      root = scratch_dir("playbook_parser_import_tasks_comment_only_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      File.write(File.join(root, "roles", "myrole", "tasks", "empty.yml"), "# intentionally empty\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - name: before hook
          import_tasks: empty.yml
        - name: real task
          ansible.builtin.debug:
            msg: after import
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      playbook = Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))

      playbook.plays[0].tasks.map(&.name).must_equal(["real task"])
    end

    it "raises a fatal StaticImportUndefinedError (aborts the whole playbook) when an import_tasks: path references a fact, not a var/default" do
      # An import_tasks: path referencing a fact, not a var/default, is a
      # hard parse error: Ansible refuses the whole playbook (rc=4) with
      # "Static imports cannot use variables from facts...
      # 'ansible_os_family' is undefined".
      root = scratch_dir("playbook_parser_import_tasks_fact_path_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
      File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), "---\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - import_tasks: "setup-{{ ansible_os_family }}.yml"
        YAML
      File.write(File.join(root, "roles", "myrole", "tasks", "setup-RedHat.yml"), <<-YAML)
        - name: redhat branch
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      assert_raises_message(Krikri::StaticImportUndefinedError, /'ansible_os_family' is undefined/) do
        Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))
      end
    end

    it "still resolves an import_tasks: path templated against a real role default (not a fact)" do
      root = scratch_dir("playbook_parser_import_tasks_default_path_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
      File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), "my_variant: Debian\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - import_tasks: "setup-{{ my_variant }}.yml"
        YAML
      File.write(File.join(root, "roles", "myrole", "tasks", "setup-Debian.yml"), <<-YAML)
        - name: debian branch
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      playbook = Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))

      playbook.plays[0].tasks.map(&.name).must_equal(["debian branch"])
    end

    it "resolves role_path in a static import path inside a role block" do
      # `role_path` resolves in a static import path inside a role block:
      # the block branch of task parsing carries the role-load known-vars
      # context.
      root = scratch_dir("playbook_parser_import_tasks_block_role_path_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "hooks"))
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - block:
          - import_tasks: "{{ hook_build_tasks | default(role_path ~ '/hooks/empty.yml') }}"
        YAML
      File.write(File.join(root, "roles", "myrole", "hooks", "empty.yml"), <<-YAML)
        - name: empty hook task
          ansible.builtin.debug:
            msg: empty hook ran
        YAML
      File.write(File.join(root, "roles", "myrole", "hooks", "build_tasks.yml"), <<-YAML)
        - name: hook task
          ansible.builtin.debug:
            msg: hook ran
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      playbook = Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))

      playbook.plays[0].tasks[0].block_tasks.try(&.[0].name).must_equal("empty hook task")
    end

    it "raises a fatal StaticImportMissingFileError (aborts the whole playbook) when an import_tasks: path resolves to a file that doesn't exist" do
      # An import_tasks: path that templates fine but points at a missing
      # file refuses the whole playbook with "[ERROR]: Unable to retrieve
      # file contents. Could not find or access ..." (no PLAY RECAP).
      root = scratch_dir("playbook_parser_import_tasks_missing_file_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks", "vars"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
      File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), "zimbra_version: 8.8.12\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - import_tasks: "vars/{{ zimbra_version }}.yml"
        YAML
      File.write(File.join(root, "roles", "myrole", "tasks", "vars", "8.8.15.yml"), <<-YAML)
        - name: the version that exists
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      assert_raises_message(Krikri::StaticImportMissingFileError, /Could not find or access '.*vars\/8\.8\.12\.yml' on the Ansible Controller: \[Errno 2\] No such file or directory/) do
        Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))
      end
    end

    it "reports the playbook directory (not the role's tasks dir) as the missing import_tasks path, matching Ansible's DataLoader fallback" do
      # Ansible's DataLoader.path_dwim_relative returns its LAST
      # candidate - the playbook directory joined with the source - when
      # nothing exists, so the error names <playbook_dir>/vars/... even
      # though the import lives in the role's tasks dir.
      root = scratch_dir("playbook_parser_import_tasks_missing_file_playbook_dir_spec")
      Dir.mkdir_p(File.join(root, "roles", "myrole", "tasks", "vars"))
      Dir.mkdir_p(File.join(root, "roles", "myrole", "defaults"))
      File.write(File.join(root, "roles", "myrole", "defaults", "main.yml"), "zimbra_version: 8.8.12\n")
      File.write(File.join(root, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
        - import_tasks: "vars/{{ zimbra_version }}.yml"
        YAML
      File.write(File.join(root, "roles", "myrole", "tasks", "vars", "8.8.15.yml"), <<-YAML)
        - name: the version that exists
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - myrole
        YAML

      missing = File.join(root, "vars", "8.8.12.yml")
      assert_raises_message(Krikri::StaticImportMissingFileError, /Could not find or access '#{Regex.escape(missing)}' on the Ansible Controller: \[Errno 2\] No such file or directory: '#{Regex.escape(missing)}'/) do
        Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))
      end
    end

    it "raises a hard RoleNotFoundError (rc=1 at the top level) when a role can't be found, matching Ansible's own immediate refusal" do
      root = scratch_dir("playbook_parser_missing_role_spec")

      playbook_yaml = <<-YAML
        - name: play
          hosts: all
          roles:
            - does_not_exist
        YAML

      assert_raises_message(Krikri::RoleNotFoundError, /The role 'does_not_exist' was not found in: .*\/roles:/) do
        Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(root, "site.yml"))
      end
    end
  end

  describe "import_playbook: wiring" do
    it "splices an imported playbook's plays in place, in order, alongside the importer's own plays" do
      root = scratch_dir("import_playbook_spec")

      File.write(File.join(root, "webservers.yml"), <<-YAML)
        - name: webservers play
          hosts: all
          tasks:
            - name: webservers task
              ansible.builtin.debug:
                msg: hi
        YAML

      File.write(File.join(root, "site.yml"), <<-YAML)
        - import_playbook: webservers.yml
        - name: main play
          hosts: all
          tasks:
            - name: main task
              ansible.builtin.debug:
                msg: hi
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      playbook.plays.map(&.name).must_equal(["webservers play", "main play"])
    end

    it "resolves the imported path relative to the importing playbook's own directory" do
      root = scratch_dir("import_playbook_nested_spec")
      Dir.mkdir_p(File.join(root, "plays"))

      File.write(File.join(root, "plays", "sub.yml"), <<-YAML)
        - name: sub play
          hosts: all
          tasks: []
        YAML

      File.write(File.join(root, "site.yml"), <<-YAML)
        - import_playbook: plays/sub.yml
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      playbook.plays.map(&.name).must_equal(["sub play"])
    end

    it "refuses the whole run when the imported file doesn't exist" do
      root = scratch_dir("import_playbook_missing_spec")

      File.write(File.join(root, "site.yml"), <<-YAML)
        - import_playbook: does_not_exist.yml
        - name: main play
          hosts: all
          tasks: []
        YAML

      # real's loader refuses the whole run (rc=1) rather than warning and
      # running the rest of the plays - see issue #2759 and the
      # divergence case 2759-import-playbook-missing-file.
      ex = assert_raises(Krikri::ImportedPlaybookFileNotFoundError) do
        Krikri::PlaybookParser.parse(File.join(root, "site.yml"))
      end
      ex.render.must_include("[ERROR]: Unable to retrieve file contents.")
      ex.render.must_include("does_not_exist.yml")
    end

    it "accepts the ansible.builtin.import_playbook spelling as an alias of the bare key" do
      root = scratch_dir("import_playbook_fqcn_spec")

      File.write(File.join(root, "child.yml"), <<-YAML)
        - name: child play
          hosts: all
          tasks:
            - ansible.builtin.debug:
                msg: hi
        YAML

      File.write(File.join(root, "site.yml"), <<-YAML)
        - name: main play
          hosts: all
          tasks:
            - ansible.builtin.debug:
                msg: hi
        - name: Import via FQCN
          ansible.builtin.import_playbook: child.yml
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      # Ansible splices the imported plays in place, so the FQCN entry
      # must not degrade into a "missing 'hosts'" parse warning (which
      # silently dropped the child plays and still exited 0).
      playbook.plays.map(&.name).must_equal(["main play", "child play"])
    end
  end

  describe "import_tasks: wiring" do
    it "splices the imported file's tasks in place (not wrapped in a single pseudo-task)" do
      root = scratch_dir("import_tasks_spec")
      File.write(File.join(root, "common.yml"), <<-YAML)
        - name: imported one
          ansible.builtin.debug:
            msg: hi
        - name: imported two
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook = Krikri::PlaybookParser.parse_string(<<-YAML, File.join(root, "site.yml"))
        - name: play
          hosts: all
          tasks:
            - import_tasks: common.yml
            - name: own task
              ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].tasks.map(&.name).must_equal(["imported one", "imported two", "own task"])
    end

    it "applies the import's own when: to each imported task individually, ANDed with any when: the task already has" do
      common = <<-YAML
        - name: unconditioned
          ansible.builtin.debug:
            msg: hi
        - name: already conditioned
          ansible.builtin.debug:
            msg: hi
          when: other_var == "x"
        YAML
      tasks = import_tasks_playbook("import_tasks_when_spec", common, "      when: foo == \"bar\"\n")
      tasks[0].when_condition.must_equal(%(foo == "bar"))
      # Ansible evaluates `and` left-to-right with short-circuit, so the
      # parent's `when:` is PREPENDED: `(parent) and (child)` skips
      # evaluating the child when the parent gate is false.
      tasks[1].when_condition.must_equal(%((foo == "bar") and (other_var == "x")))
    end

    it "keeps the import's scalar when: in the imported task's when: list alongside the child's own list items" do
      # An import's scalar `when:` combined with a child's list `when:`
      # yields a single-item parent prefix followed by the child's items
      # in when_condition_list (the executor prefers that list over the
      # joined string).
      common = <<-YAML
        - name: list-conditioned child
          ansible.builtin.debug:
            msg: hi
          when:
            - ansible_os_family == "RedHat"
            - not is_fedora
        YAML
      task = import_tasks_playbook("import_tasks_scalar_parent_list_child_spec", common,
        "      when: git_install_from_source | bool\n",
        "  vars:\n    git_install_from_source: false\n")[0]
      # Parent scalar becomes a single-item prefix; the child's own two
      # items follow it, so the false parent gate skips the task.
      task.when_condition_list.must_equal(["git_install_from_source | bool", %q(ansible_os_family == "RedHat"), "not is_fedora"])
      task.when_condition.must_equal(%((git_install_from_source | bool) and ((ansible_os_family == "RedHat") and (not is_fedora))))
    end

    it "applies the import's own tags: to each imported task individually" do
      common = <<-YAML
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      tasks = import_tasks_playbook("import_tasks_tags_spec", common, "      tags: [imported]\n")

      tasks[0].tags.must_equal(["imported"])
    end

    # Issue #391: role entries and import statements accept a SCALAR tags:
    # value (`tags: never` is usual), not just a list.
    it "applies the import's own SCALAR tags: to each imported task individually" do
      common = <<-YAML
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      tasks = import_tasks_playbook("import_tasks_scalar_tags_spec", common, "      tags: never\n")

      tasks[0].tags.must_equal(["never"])
    end

    it "parses a SCALAR tags: on the play itself" do
      playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: play
          hosts: all
          tags: mytag
          tasks:
            - name: t
              ansible.builtin.debug:
                msg: hi
        YAML

      playbook.plays[0].tags.must_equal(["mytag"])
    end

    it "applies the import's own notify: to each imported task individually" do
      # An import line's notify: propagates onto each inlined task (like
      # when:/tags:).
      common = <<-YAML
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      tasks = import_tasks_playbook("import_tasks_notify_spec", common, "      notify: restart thing\n")

      tasks[0].notify.must_equal(["restart thing"])
    end

    it "applies the import's own become:/become_user: to each imported task individually" do
      # An import line's become:/become_user: propagate onto each inlined
      # task.
      common = <<-YAML
        - name: imported one
          ansible.builtin.debug:
            msg: hi
        - name: imported two
          ansible.builtin.debug:
            msg: hi
        YAML
      tasks = import_tasks_playbook("import_tasks_become_spec", common,
        "      become: true\n      become_user: somebody\n")
      tasks[0].become_kw.value?.must_equal(true)
      tasks[0].become_kw.user.must_equal("somebody")
      tasks[1].become_kw.value?.must_equal(true)
      tasks[1].become_kw.user.must_equal("somebody")
    end

    it "lets an imported task's own become:/become_user: override the import line's" do
      # Child wins over parent, same precedence as block: (task > block >
      # play) - so the propagation must be ambient-fallback, not a
      # clobbering iteration over the parsed tasks.
      common = <<-YAML
        - name: plain child
          ansible.builtin.debug:
            msg: hi
        - name: specific child
          ansible.builtin.debug:
            msg: hi
          become: false
          become_user: otheruser
        YAML
      tasks = import_tasks_playbook("import_tasks_become_child_override_spec", common,
        "      become: true\n      become_user: somebody\n")
      tasks[0].become_kw.value?.must_equal(true)
      tasks[0].become_kw.user.must_equal("somebody")
      tasks[1].become_kw.value?.must_equal(false)
      tasks[1].become_kw.user.must_equal("otheruser")
    end

    it "does not leak the import line's become into sibling tasks parsed after it" do
      root = scratch_dir("import_tasks_become_no_leak_spec")
      File.write(File.join(root, "common.yml"), <<-YAML)
        - name: imported task
          ansible.builtin.debug:
            msg: hi
        YAML

      playbook = Krikri::PlaybookParser.parse_string(<<-YAML, File.join(root, "site.yml"))
        - name: play
          hosts: all
          tasks:
            - import_tasks: common.yml
              become: true
              become_user: somebody
            - name: sibling after
              ansible.builtin.debug:
                msg: hi
        YAML

      sibling = playbook.plays[0].tasks[1]
      sibling.become_kw.value?.must_equal(false)
      sibling.become_kw.user.must_be_nil
    end

    it "resolves a nested import_tasks: relative to the file that contains it, not the top-level playbook" do
      root = scratch_dir("import_tasks_nested_spec")
      Dir.mkdir_p(File.join(root, "sub"))
      File.write(File.join(root, "sub", "inner.yml"), <<-YAML)
        - name: innermost task
          ansible.builtin.debug:
            msg: hi
        YAML
      File.write(File.join(root, "sub", "outer.yml"), <<-YAML)
        - import_tasks: inner.yml
        YAML

      playbook = Krikri::PlaybookParser.parse_string(<<-YAML, File.join(root, "site.yml"))
        - name: play
          hosts: all
          tasks:
            - import_tasks: sub/outer.yml
        YAML

      playbook.plays[0].tasks.map(&.name).must_equal(["innermost task"])
    end

    it "hard-fails (not warns) when the imported file doesn't exist" do
      # A missing imported file is fatal: "[ERROR]: Unable to retrieve file
      # contents. Could not find or access ... on the Ansible Controller.",
      # no PLAY RECAP.
      root = scratch_dir("import_tasks_missing_spec")

      assert_raises_message(Krikri::StaticImportMissingFileError, /Could not find or access '.*does_not_exist\.yml'/) do
        Krikri::PlaybookParser.parse_string(<<-YAML, File.join(root, "site.yml"))
          - name: play
            hosts: all
            tasks:
              - import_tasks: does_not_exist.yml
              - name: own task
                ansible.builtin.debug:
                  msg: hi
          YAML
      end
    end

    # A gated import_tasks: whose child task references a `register:` from
    # a task the parent gate skipped: the child's when: is never evaluated
    # and strict-undefined does not raise, because `(parent) and (child)`
    # short-circuits.
    it "parent when: false short-circuits the child's when: (no strict-undef on the child operand)" do
      root = scratch_dir("import_tasks_parent_gate_short_circuits_spec")
      File.write(File.join(root, "inner.yml"), <<-YAML)
        - name: write registered var
          ansible.builtin.set_fact:
            item_stat: {stat: {exists: false}}
        - name: gated by parent AND by self
          ansible.builtin.debug:
            msg: "should be skipped"
          when: not item_stat.stat.exists
        YAML

      playbook = Krikri::PlaybookParser.parse_string(<<-YAML, File.join(root, "site.yml"))
        - name: play
          hosts: all
          gather_facts: false
          tasks:
            - import_tasks: inner.yml
              when: parent_gate | bool
        YAML

      # The child task's when_condition is `(parent) and (child)` -
      # parent FIRST.
      tasks = playbook.plays[0].tasks
      tasks[0].when_condition.must_equal(%(parent_gate | bool))
      tasks[1].when_condition.must_equal(%((parent_gate | bool) and (not item_stat.stat.exists)))
    end

    it "rejects static: on import_tasks: like Ansible (removed pre-2.x attribute)" do
      # `static: no` on import_tasks: is a removed pre-2.x include
      # attribute; modern ansible-core hard-fails the whole run ("'static'
      # is not a valid attribute for a TaskInclude", rc=4, no PLAY RECAP).
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'static' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: play
            hosts: all
            gather_facts: false
            tasks:
              - name: Include prerequisites tasks for VM
                import_tasks: prerequisites.yml
                static: no
          YAML
      end
    end

    it "rejects static: on import_role: like Ansible (IncludeRole inherits TaskInclude's attribute validation)" do
      # Same removal as import_tasks:'s static: - Ansible parses
      # import_role: as an IncludeRole, which inherits TaskInclude's
      # fattributes, and neither class has a static field, so the error
      # there names IncludeRole instead of TaskInclude.
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'static' is not a valid attribute for a IncludeRole/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: play
            hosts: all
            gather_facts: false
            tasks:
              - import_role:
                  name: bogus
                static: no
          YAML
      end
    end
  end

  describe "module name resolution" do
    # Bare community.crypto short names with a builtin-runtime redirect
    # (openssl_privatekey:, openssl_csr:, ...) resolve onto the native
    # community.crypto plugins; x509_certificate has no such redirect and is
    # refused outside a collections: scope (issue #3639).
    describe "community.crypto short names" do
      {% for short_name in %w[openssl_privatekey openssl_csr openssl_pkcs12 openssh_keypair] %}
        {% cname = "resolves bare `" + short_name.id.stringify + ":` to community.crypto." + short_name.id.stringify %}
        it {{ cname }} do
          task = single_task(<<-YAML)
            - name: t
              {{short_name.id}}:
                path: /tmp/x
            YAML
          task.module_name.must_equal("community.crypto.{{short_name.id}}")
        end
      {% end %}

      it "refuses bare `x509_certificate:` without a collections: scope (no builtin-runtime redirect)" do
        assert_raises_message(Krikri::UnresolvedModuleError,
          "couldn't resolve module/action 'x509_certificate'. " \
          "This often indicates a misspelling, missing collection, or incorrect module path.") do
          Krikri::PlaybookParser.parse_string(<<-YAML)
            - hosts: all
              tasks:
                - name: t
                  x509_certificate:
                    path: /tmp/x
            YAML
        end
      end

      it "refuses other bare collection short names lacking a builtin-runtime redirect" do
        %w[podman_container yum_versionlock sudoers mysql_role].each do |name|
          assert_raises_message(Krikri::UnresolvedModuleError,
            "couldn't resolve module/action '#{name}'. " \
            "This often indicates a misspelling, missing collection, or incorrect module path.") do
            Krikri::PlaybookParser.parse_string("- hosts: all\n  tasks:\n    - name: t\n      #{name}:\n        x: 1\n")
          end
        end
      end

      it "does not warn a bare name real refuses outright but warns when scoped" do
        Krikri::PlaybookParser.redirect_deprecation_fqcn("mysql_role").must_be_nil
        Krikri::PlaybookParser.redirect_deprecation_fqcn("mysql_role", ["community.mysql"])
          .must_equal("community.mysql.mysql_role")
      end

      it "prefers the task collections scope over the builtin-runtime redirect hop" do
        Krikri::PlaybookParser.redirect_deprecation_fqcn("mysql_db", ["ansible.mysql"]).must_be_nil
        Krikri::PlaybookParser.redirect_deprecation_fqcn("mysql_db", ["community.general", "ansible.mysql"]).must_be_nil
        Krikri::PlaybookParser.redirect_deprecation_fqcn("mysql_db", ["community.mysql"])
          .must_equal("community.mysql.mysql_db")
        Krikri::PlaybookParser.redirect_deprecation_text("mysql_db", ["ansible.mysql"]).must_be_nil
        Krikri::PlaybookParser.redirect_deprecation_result_entry("mysql_db", ["ansible.mysql"]).must_be_nil
      end

      it "resolves bare x509_certificate through the play's collections: keyword" do
        task = Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              collections:
                - community.crypto
              tasks:
                - name: t
                  x509_certificate:
                    path: /tmp/x
          YAML
        ).plays[0].tasks[0]
        task.module_name.must_equal("community.crypto.x509_certificate")
      end
    end

    # openssl_certificate is x509_certificate's old name; held spellings
    # resolve onto community.crypto.x509_certificate via MODULE_ALIASES. The
    # community.crypto FQCN of the OLD name is tombstoned and refuses the
    # whole load (RemovedModuleError, rc=1, zero tasks).
    describe "openssl_certificate aliases" do
      {% for spelling in %w[openssl_certificate ansible.builtin.openssl_certificate ansible.legacy.openssl_certificate community.general.openssl_certificate] %}
        {% cname = "resolves `" + spelling.id.stringify + ":` to community.crypto.x509_certificate" %}
        it {{ cname }} do
          task = single_task(<<-YAML
            - name: t
              {{spelling.id}}:
                path: /tmp/x
                provider: selfsigned
                csr_path: /tmp/x.csr
            YAML
          )
          task.module_name.must_equal("community.crypto.x509_certificate")
        end
      {% end %}

      it "refuses the community.crypto FQCN spelling of the old name with the collection tombstone (RemovedModuleError)" do
        # community.crypto's runtime.yml tombstones openssl_certificate
        # (removed 2.0.0 in favor of x509_certificate), so the loader aborts
        # after resolving the name.
        assert_raises_message(Krikri::RemovedModuleError,
          "The 'community.crypto.openssl_certificate' module has been removed. " \
          "The 'community.crypto.openssl_certificate' module has been renamed to 'community.crypto.x509_certificate'. " \
          "This feature was removed from collection 'community.crypto' version 2.0.0.") do
          single_task(<<-YAML
            - name: t
              community.crypto.openssl_certificate:
                path: /tmp/x
                provider: selfsigned
                csr_path: /tmp/x.csr
            YAML
          )
        end
      end
    end

    # authorized_key is registered under both spellings real playbooks
    # write: ansible.posix.authorized_key (the implementation's FQCN) and
    # ansible.builtin.authorized_key (a legacy redirect).
    describe "authorized_key builtin alias" do
      it "resolves the FQCN `ansible.posix.authorized_key:` unchanged" do
        task = single_task(<<-YAML)
          - name: t
            ansible.posix.authorized_key:
              user: root
              key: ssh-rsa AAAA test
          YAML
        task.module_name.must_equal("ansible.posix.authorized_key")
      end

      it "resolves the legacy redirect `ansible.builtin.authorized_key:` verbatim" do
        task = single_task(<<-YAML)
          - name: t
            ansible.builtin.authorized_key:
              user: root
              key: ssh-rsa AAAA test
          YAML
        task.module_name.must_equal("ansible.builtin.authorized_key")
      end

      it "dispatches both spellings to the same `authorized_key` plugin binary" do
        Krikri::PluginManager.simple_plugin_name("ansible.posix.authorized_key").must_equal("authorized_key")
        Krikri::PluginManager.simple_plugin_name("ansible.builtin.authorized_key").must_equal("authorized_key")
      end
    end

    # Same legacy-core-FQCN redirect story as authorized_key above, for
    # ansible.builtin.mount, timezone and alternatives: ansible-core's
    # runtime redirects the old builtin spelling, so register the aliases
    # too.
    describe "legacy-core-FQCN redirects for mount/timezone/alternatives" do
      it "resolves ansible.builtin.mount to the ansible.posix.mount plugin" do
        Krikri::PlaybookParser.resolve_module_name("ansible.builtin.mount").must_equal("ansible.builtin.mount")
        Krikri::PluginManager.simple_plugin_name("ansible.builtin.mount").must_equal("mount")
        Krikri::PluginManager.simple_plugin_name("ansible.posix.mount").must_equal("mount")
      end

      it "resolves ansible.builtin.timezone to the community.general.timezone plugin" do
        Krikri::PlaybookParser.resolve_module_name("ansible.builtin.timezone").must_equal("ansible.builtin.timezone")
        Krikri::PluginManager.simple_plugin_name("ansible.builtin.timezone").must_equal("timezone")
        Krikri::PluginManager.simple_plugin_name("community.general.timezone").must_equal("timezone")
      end

      it "resolves ansible.builtin.alternatives to the community.general.alternatives plugin" do
        Krikri::PlaybookParser.resolve_module_name("ansible.builtin.alternatives").must_equal("ansible.builtin.alternatives")
        Krikri::PluginManager.simple_plugin_name("ansible.builtin.alternatives").must_equal("alternatives")
        Krikri::PluginManager.simple_plugin_name("community.general.alternatives").must_equal("alternatives")
      end

      it "resolves ansible.builtin.acl to the ansible.posix.acl plugin" do
        Krikri::PlaybookParser.resolve_module_name("ansible.builtin.acl").must_equal("ansible.builtin.acl")
        Krikri::PluginManager.simple_plugin_name("ansible.builtin.acl").must_equal("acl")
        Krikri::PluginManager.simple_plugin_name("ansible.posix.acl").must_equal("acl")
      end
    end

    # Bare names still resolve through ansible-core's builtin-runtime
    # redirects (apt_key is a native builtin, docker_container a redirect).
    describe "other collection short names (regression)" do
      it "resolves bare `apt_key:` to ansible.builtin.apt_key" do
        task = single_task(<<-YAML)
          - name: t
            apt_key:
              url: https://x
          YAML
        task.module_name.must_equal("ansible.builtin.apt_key")
      end

      it "resolves bare `docker_container:` to community.docker.docker_container" do
        task = single_task(<<-YAML)
          - name: t
            docker_container:
              name: x
          YAML
        task.module_name.must_equal("community.docker.docker_container")
      end
    end

    # issue #3190: community.rabbitmq.rabbitmq_plugin is redirected to
    # from bare `rabbitmq_plugin:` via the builtin runtime.
    describe "community.rabbitmq short names (issue #3190)" do
      it "resolves bare `rabbitmq_plugin:` to community.rabbitmq.rabbitmq_plugin" do
        task = single_task(<<-YAML)
          - name: Install Desired Plug-Ins
            rabbitmq_plugin:
              names: rabbitmq_management
              new_only: yes
              state: enabled
          YAML
        task.module_name.must_equal("community.rabbitmq.rabbitmq_plugin")
        Krikri::PluginManager.simple_plugin_name(task.module_name).must_equal("rabbitmq_plugin")
        task.unavailable_module.must_be_nil
      end
    end

    # issue #1253: an FQCN may carry plugin-type SUBDIR segments
    # (`ns.coll.subdir.resource`); ansible-core runs the collection's
    # RESOURCE module. Resolve the dotted leaf accordingly.
    describe "FQCRs with plugin-type subdir segments (issue #1253)" do
      it "runs the resource module krikri's captured collection resolves, not the dotted leaf" do
        task = single_task(<<-YAML)
          - name: t
            community.general.locale_gen.locale_gen:
              name: en_US.UTF-8
              state: present
          YAML
        task.module_name.must_equal("community.general.locale_gen")
        Krikri::PluginManager.simple_plugin_name(task.module_name).must_equal("locale_gen")
        task.unavailable_module.must_be_nil
        # The banner still echoes the source spelling, as real's does.
        task.action_name.must_equal("community.general.locale_gen.locale_gen")
      end

      # A subdir package path the collection does not carry is a definitive
      # miss: real's loader imports it as a package, finds nothing there and
      # refuses the whole playbook at load (issue #2246).
      it "refuses a dotted leaf whose subdir package the captured collection does not carry" do
        assert_raises_message(Krikri::UnresolvedModuleError,
          "couldn't resolve module/action 'community.general.bogus_subdir.locale_gen'. " \
          "This often indicates a misspelling, missing collection, or incorrect module path.") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - name: bogus subdir segment
                  community.general.bogus_subdir.locale_gen:
                    name: en_US.UTF-8
            YAML
          )
        end
      end

      # Issue #2246: community.general.database.influxdb.influxdb_database
      # has no database/ subdir in the captured collection, so real refuses
      # the whole playbook at load - no `included:` line, no PLAY RECAP.
      it "refuses the influxdb subdir FQCN the captured community.general cannot resolve (issue #2246)" do
        assert_raises_message(Krikri::UnresolvedModuleError,
          "couldn't resolve module/action 'community.general.database.influxdb.influxdb_database'. " \
          "This often indicates a misspelling, missing collection, or incorrect module path.") do
          Krikri::PlaybookParser.parse_string(<<-YAML
            - hosts: all
              tasks:
                - name: config_db | Creating InfluxDB(s)
                  community.general.database.influxdb.influxdb_database:
                    hostname: "{{ item['host'] }}"
                    database_name: "{{ item['name'] }}"
                  loop: "{{ influxdb_databases }}"
            YAML
          )
        end
      end
    end

    # Already-resolved FQCNs and `ansible.builtin.*` short names must
    # still work unchanged.
    describe "FQCNs and ansible.builtin are unchanged" do
      it "leaves an explicit FQCN alone" do
        task = single_task(<<-YAML)
          - name: t
            community.crypto.openssl_privatekey:
              path: /tmp/x
          YAML
        task.module_name.must_equal("community.crypto.openssl_privatekey")
      end

      it "leaves a bare ansible.builtin.* module alone" do
        task = single_task(<<-YAML)
          - name: t
            ansible.builtin.debug:
              msg: hi
          YAML
        task.module_name.must_equal("ansible.builtin.debug")
      end
    end
  end

  describe "include_tasks: parsing" do
    it "parses a bare-string include_tasks: into a single pseudo-task (not spliced at parse time)" do
      task = single_task(<<-YAML)
        - include_tasks: dynamic.yml
        YAML

      task.include_tasks?.must_equal(true)
      task.module_name.must_equal("_include_tasks")
      task.include_file.must_equal("dynamic.yml")
    end

    it "parses the file: sub-key form" do
      task = single_task(<<-YAML)
        - include_tasks:
            file: dynamic.yml
        YAML

      task.include_file.must_equal("dynamic.yml")
    end

    it "parses when:, tags:, and loop: on the include statement itself" do
      task = single_task(<<-YAML)
        - include_tasks: dynamic.yml
          when: some_var == "yes"
          tags: [dynamic]
          loop: [a, b, c]
        YAML

      task.when_condition.must_equal(%(some_var == "yes"))
      task.tags.must_equal(["dynamic"])
      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["a", "b", "c"])
    end

    it "parses with_first_found: on the include statement itself" do
      # include_tasks: accepts with_first_found: candidates too, resolving
      # `item` for the include's own file path.
      task = single_task(<<-YAML)
        - include_tasks:
            file: "{{ item }}"
          with_first_found:
            - "setup-{{ ansible_facts['distribution'] }}.yml"
            - "setup-default.yml"
        YAML

      task.loop_kw.first_found.must_equal(["setup-{{ ansible_facts['distribution'] }}.yml", "setup-default.yml"])
    end

    it "parses with_subelements: on the include statement itself without rejecting it as an invalid TaskInclude attribute" do
      # TASK_INCLUDE_VALID_KEYWORDS includes with_subelements: alongside
      # the other with_* loop variants.
      task = single_task(<<-YAML)
        - include_tasks: move-merge.yaml
          vars:
            app: "{{ item.0.name }}"
          with_subelements:
            - "{{ apps }}"
            - pin
        YAML

      task.include_tasks?.must_equal(true)
      task.loop_kw.subelements_list.must_equal("{{ apps }}")
      task.loop_kw.subelements_key.must_equal("pin")
    end

    it "keeps a with_subelements: inline list first term as its parsed container" do
      # A first term with no template syntax is handed to the subelements
      # lookup unchanged, and a list/dict is legal input there (issue
      # #1957); the string form alone cannot carry that shape.
      task = single_task(<<-YAML)
        - ansible.builtin.debug:
            msg: "{{ item }}"
          with_subelements:
            - - name: alice
                keys:
                  - a
            - keys
        YAML

      task.loop_kw.subelements_key.must_equal("keys")
      entries = task.loop_kw.subelements_literal.as(JSON::Any).as_a
      entries.size.must_equal(1)
      entries.first.as_h["name"].as_s.must_equal("alice")
    end

    it "leaves a bare scalar with_subelements: first term unparsed as a container" do
      task = single_task(<<-YAML)
        - ansible.builtin.debug:
            msg: "{{ item }}"
          with_subelements:
            - my_list
            - keys
        YAML

      task.loop_kw.subelements_list.must_equal("my_list")
      task.loop_kw.subelements_literal.must_be_nil
    end

    it "does not recurse into the included file's tasks at parse time (dynamic, unlike import_tasks)" do
      task = single_task(<<-YAML)
        - include_tasks: does_not_exist_yet.yml
        YAML

      # No error at parse time even though the file doesn't exist - it's
      # only resolved when this task actually executes.
      task.include_tasks?.must_equal(true)
    end

    it "puts vars: into BOTH task.vars (the include's own loop:/when: scope) and task.statement_vars (propagated to the included file)" do
      # task.vars: on the include_tasks: task itself must reach the vars
      # context used to resolve the include's own loop (e.g.
      # `loop: "{{ query('first_found', _params) }}"`).
      task = single_task(<<-YAML)
        - include_tasks: "{{ _loop_var }}"
          loop: "{{ query('first_found', _params) }}"
          loop_control:
            loop_var: _loop_var
          vars:
            _params:
              files: [redhat.yml]
              paths: ["."]
        YAML

      task.vars["_params"]?.wont_be_nil
      task.statement_vars.try(&.["_params"]?).wont_be_nil
    end
  end

  describe "include_role: parsing" do
    it "parses name: into include_role_name (not spliced at parse time)" do
      task = single_task(<<-YAML)
        - include_role:
            name: greeter
        YAML

      task.include_role?.must_equal(true)
      task.module_name.must_equal("_include_role")
      task.include_role_kw.name.must_equal("greeter")
    end

    it "refuses the whole playbook (Ansible's IncludeRole.load, rc=4) for an include_role: with no name:" do
      # IncludeRole.load runs at playbook-load time, so a missing name
      # aborts the run with "'name' is a required field for include_role."
      # + the task's Origin block (rc=4, no play banner).
      assert_raises_message(Krikri::IncludeDirectiveError,
        "'name' is a required field for include_role.") do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: play
            hosts: all
            tasks:
              - include_role:
                  allow_duplicates: true
          YAML
      end
    end

    it "keeps a non-string name: value for the RUN-time abort (real only requires the key at load)" do
      # Real's IncludeRole.load only requires the name/role KEY to exist
      # (role_include.py); the type check happens later, in RoleInclude.
      # load's "Invalid role definition." - for the dynamic form that runs
      # at RUN time, after the task banner has printed (issue #761), so
      # parsing must NOT refuse the playbook here.
      task = single_task(<<-YAML)
        - include_role:
            name: 50
        YAML

      task.include_role?.must_equal(true)
      task.include_role_kw.name.must_be_nil
      task.include_role_kw.nonstring_name.try(&.as_i).must_equal(50)
    end

    it "refuses the whole playbook (Ansible's RoleInclude.load, rc=4) for a static import_role: with a non-string name:" do
      # A static import_role: resolves the role during playbook load, so
      # RoleInclude.load's "Invalid role definition." fires at load time -
      # no play banner (issue #761, rc=4).
      assert_raises_message(Krikri::IncludeDirectiveError,
        "Invalid role definition.") do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: play
            hosts: all
            tasks:
              - ansible.builtin.import_role:
                  name: 50
          YAML
      end
    end

    it "treats vars: as a sibling task keyword, not nested inside include_role: (per ansible-doc)" do
      task = single_task(<<-YAML)
        - include_role:
            name: greeter
          vars:
            target: krikri-playbook
        YAML

      task.include_role_kw.vars.wont_be_nil
      task.include_role_kw.vars.as(Hash(String, JSON::Any))["target"].as_s.must_equal("krikri-playbook")
    end

    it "parses when:, tags:, and loop: on the include_role statement itself" do
      task = single_task(<<-YAML)
        - include_role:
            name: greeter
          when: some_var == "yes"
          tags: [dynamic]
          loop: [a, b]
        YAML

      task.when_condition.must_equal(%(some_var == "yes"))
      task.tags.must_equal(["dynamic"])
      task.loop_kw.items.try(&.map(&.as_s)).must_equal(["a", "b"])
    end
  end

  describe "module param encoding" do
    # A plain list (Ansible's `type: list, elements: str`) rides the
    # lossless list marker as a JSON array (issue #3623); plugins still
    # see its legacy comma-joined plain text after demotion.
    it "encodes a plain scalar list param as a lossless JSON array" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ item }}"
          loop: [a, b]
        YAML

      other_task = single_task(<<-YAML)
        - name: t
          community.docker.docker_container:
            includepkgs: [foo, bar, baz]
        YAML
      other_task.params["includepkgs"].must_equal(Krikri::LIST_PARAM_PREFIX + %(["foo","bar","baz"]))
      task.params["msg"].must_equal("{{ item }}")
    end

    # A list of dicts (Ansible's `type: list, elements: dict`, e.g.
    # docker_container's networks:) can't be comma-joined at all - each
    # element's own Hash#to_json output glued together with commas isn't
    # valid JSON once there's more than one element. It's emitted as a
    # real JSON array instead, decodable via `JSON.parse(json).as_a`.
    it "emits a list of dicts as a real JSON array, not comma-joined Hash blobs" do
      task = single_task(<<-YAML)
        - name: t
          community.docker.docker_container:
            networks:
              - name: net-a
                aliases: [alias-a]
              - name: net-b
        YAML

      parsed = JSON.parse(task.params["networks"]).as_a
      parsed.size.must_equal(2)
      parsed[0]["name"].as_s.must_equal("net-a")
      parsed[0]["aliases"].as_a.map(&.as_s).must_equal(["alias-a"])
      parsed[1]["name"].as_s.must_equal("net-b")
    end

    it "still emits a single-element dict list as valid JSON (not just a bare Hash blob)" do
      task = single_task(<<-YAML)
        - name: t
          community.docker.docker_container:
            networks:
              - name: solo-net
        YAML

      parsed = JSON.parse(task.params["networks"]).as_a
      parsed.size.must_equal(1)
      parsed[0]["name"].as_s.must_equal("solo-net")
    end

    # mysql_query's bound parameters ride the same JSON wire as `query:`:
    # a literal YAML `positional_args: ['']` must stay an empty list, not
    # comma-join to the empty string (issue #455).
    it "JSON-encodes mysql_query positional_args/named_args containers" do
      task = single_task(<<-YAML)
        - name: t
          community.mysql.mysql_query:
            query: SELECT Host FROM mysql.user WHERE User = %s AND Host = %(h)s
            positional_args:
              - ''
              - "{{ item }}"
            named_args:
              h: localhost
        YAML

      positional = JSON.parse(task.params["positional_args"]).as_a
      positional.size.must_equal(2)
      positional[0].as_s.must_equal("")
      positional[1].as_s.must_equal("{{ item }}")
      named = JSON.parse(task.params["named_args"]).as_h
      named["h"].as_s.must_equal("localhost")
    end

    # A literal `query:` list keeps a non-string member's YAML type on the
    # JSON wire (under the parser's member marker), so MysqlQueryPlugin
    # can reject it with real ansible's "the elements in query list must
    # be strings" before connecting instead of stringifying it into SQL.
    it "keeps a non-string mysql_query query list member typed on the wire" do
      task = single_task(<<-YAML)
        - name: t
          community.mysql.mysql_query:
            query:
              - SELECT 1
              - 4
        YAML

      members = JSON.parse(task.params["query"]).as_a
      members[0].as_s.must_equal("SELECT 1")
      Krikri.non_string_member_scalar(members[1].as_s).must_equal(JSON::Any.new(4_i64))
    end

    # A mapping `query:` is not a string or list, so real ansible fails it
    # before connecting; the marker keeps the container reachable for
    # MysqlQueryPlugin#query_type_error instead of collapsing to JSON text
    # that looks like an ordinary SQL string.
    it "marks a mapping mysql_query query as the native container it was" do
      task = single_task(<<-YAML)
        - name: t
          community.mysql.mysql_query:
            query:
              a: 1
        YAML

      Krikri.non_string_scalar(task.params["query"]).must_equal(JSON.parse("{\"a\":1}"))
    end

    # community.docker's env/labels are dict-typed options that
    # Ansible also accepts written as a list of KEY=VALUE strings, and
    # such an element may legitimately contain a comma (a JSON blob, a
    # shell snippet, a CSV value) - on the generic comma-joined wire that
    # one element would arrive plugin-side split in two.
    it "covers docker/podman container list-wire option keys and aliases" do
      docker_keys = Krikri::PlaybookParser::DOCKER_CONTAINER_LIST_KEYS
      %w[comparisons healthcheck pull log_options log_opt exposed_ports expose exposed published_ports ports env labels].each do |key|
        docker_keys.must_include(key)
      end
      podman_keys = Krikri::PlaybookParser::PODMAN_CONTAINER_LIST_KEYS
      %w[env label labels tmpfs sysctl log_opt log_options etc_hosts add_hosts env_merge
        annotation blkio_weight_device cgroup_conf generate_systemd network_alias
        network_aliases volumes volume ports published published_ports].each do |key|
        podman_keys.must_include(key)
      end
    end

    it "wires docker/podman container complex options and aliases for plugin parsing" do
      docker = single_task(<<-YAML)
        - name: d
          community.docker.docker_container:
            name: c
            comparisons: {pull: strict}
            healthcheck: {test: [CMD, true], retries: 2}
            pull: true
            log_opt: {max-size: "10m"}
        YAML
      comparisons = Krikri.non_string_scalar(docker.params["comparisons"]).as(JSON::Any)
      comparisons.as_h["pull"].as_s.must_equal("strict")
      healthcheck = Krikri.non_string_scalar(docker.params["healthcheck"]).as(JSON::Any)
      healthcheck.as_h["test"].as_a[1].as_bool.must_equal(true)
      docker.params["pull"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "true")
      log_opt = Krikri.non_string_scalar(docker.params["log_opt"]).as(JSON::Any)
      log_opt.as_h["max-size"].as_s.must_equal("10m")

      podman = single_task(<<-YAML)
        - name: p
          containers.podman.podman_container:
            name: p
            env: {A: "1"}
            labels: {x: "y"}
            log_options: {max_size: "10m"}
            tmpfs: {/tmp: "size=1m"}
            sysctl: {net.ipv4.ip_forward: 1}
        YAML
      Krikri.non_string_scalar(podman.params["env"]).as(JSON::Any).as_h["A"].as_s.must_equal("1")
      Krikri.non_string_scalar(podman.params["labels"]).as(JSON::Any).as_h["x"].as_s.must_equal("y")
      Krikri.non_string_scalar(podman.params["log_options"]).as(JSON::Any).as_h["max_size"].as_s.must_equal("10m")
      Krikri.non_string_scalar(podman.params["tmpfs"]).as(JSON::Any).as_h["/tmp"].as_s.must_equal("size=1m")
      Krikri.non_string_scalar(podman.params["sysctl"]).as(JSON::Any).as_h["net.ipv4.ip_forward"].as_i64.must_equal(1)

      podman_list = single_task(<<-YAML)
        - name: p
          containers.podman.podman_container:
            name: p
            env: ["A=1"]
            labels: ["x=y"]
            log_opt: ["max_size=10m"]
            tmpfs: ["/tmp:size=1m"]
            sysctl: ["net.ipv4.ip_forward=1"]
        YAML
      %w[env labels log_opt tmpfs sysctl].each do |key|
        podman_list.params[key].starts_with?(Krikri::NON_STRING_PARAM_PREFIX).must_equal(true)
      end
    end

    it "stringifies YAML bool keywords as Python True/False and null as empty" do
      task = single_task(<<-YAML)
        - name: t
          debug: {msg: hi}
          with_subelements:
            - {a: 1}
            - true
        YAML
      task.loop_kw.subelements_key.must_equal("True")

      null_task = single_task(<<-YAML)
        - name: t
          debug: {msg: hi}
          with_subelements:
            - {a: 1}
            - null
        YAML
      null_task.loop_kw.subelements_key.must_equal("")
    end

    it "JSON-encodes a list-form docker_container env:/labels: so a comma survives" do
      task = single_task(<<-YAML)
        - name: t
          community.docker.docker_container:
            name: c
            env:
              - "PLAIN=1"
              - "JSON=one,two"
            labels:
              - "single=one"
              - "pair=a,b"
        YAML

      JSON.parse(task.params["env"]).as_a.must_equal(["PLAIN=1", "JSON=one,two"])
      JSON.parse(task.params["labels"]).as_a.must_equal(["single=one", "pair=a,b"])
    end

    it "recovers the octal digit text for an unquoted mode: value" do
      # YAML 1.1 treats a leading-zero unquoted scalar as octal notation,
      # but Crystal's YAML parser resolves "0770" to decimal 504 rather than
      # preserving the literal digit text Ansible's loader sees; preserve
      # the literal digits so mode: 0770 becomes 0o770, not 0o504.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.file:
            path: /tmp/x
            mode: 0770
        YAML

      task.params["mode"].must_equal("0770")
    end

    it "applies the same octal round-trip to a leading-zero-less mode: too, matching ansible-playbook" do
      # Verified against ansible-playbook directly: `mode: 644`
      # (no leading zero) parses as plain decimal 644, which Ansible's
      # own file module then ALSO reinterprets via octal conversion -
      # producing mode 1204 (a real, if surprising, well-known Ansible
      # gotcha: "always quote your mode or use a leading 0"), not the
      # literal digits 644. This matches that real behavior exactly
      # rather than trying to "fix" it into something more intuitive.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.file:
            path: /tmp/x
            mode: 644
        YAML

      task.params["mode"].must_equal("01204")
    end

    it "prepends a leading zero so copy.cr/template.cr's own starts_with?(\"0\") octal check still fires" do
      # Int#to_s(8) drops the leading zero, but copy.cr and template.cr
      # branch on `mode.starts_with?("0")` to decide octal-vs-decimal; keep
      # the leading zero so 0640 stays octal.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.template:
            src: x.j2
            dest: /tmp/x
            mode: 0640
        YAML

      task.params["mode"].must_equal("0640")
      task.params["mode"].starts_with?("0").must_equal(true)
    end

    it "leaves an explicitly-quoted mode: string untouched" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.file:
            path: /tmp/x
            mode: "0770"
        YAML

      task.params["mode"].must_equal("0770")
    end

    it "does not octal-reformat a mode: int whose module argspec types it str (async_status)" do
      # The YAML-octal rescue is only for permission-style modules
      # (file/copy/template, mode: type raw -> '%04o'); async_status's `mode`
      # is a str-typed choices param and gets the int's DECIMAL text, so its
      # invalid-choice error reads "got: 36" (issue #759). The int keeps its
      # native-typed literal marker for plugins that type-check.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.async_status:
            jid: unxbnm
            mode: 36
        YAML

      task.params["mode"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "36")
    end
  end

  describe "legacy inline key=value module args" do
    # The legacy free-form syntax (`service: "name={{ x }} state=y"`) can
    # contain a Jinja span with internal spaces (`{{ redis_daemon }}`);
    # split_shell_like must treat `{{ }}`/`{% %}` as opaque spans.
    it "keeps a {{ }} expression with internal spaces as one token" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.service: "name={{ redis_daemon }} state=restarted"
        YAML

      task.params["name"].must_equal("{{ redis_daemon }}")
      task.params["state"].must_equal("restarted")
    end

    it "keeps a {% %} statement span with internal spaces as one token" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.debug: "msg={% if x %}yes{% else %}no{% endif %} other=val"
        YAML

      task.params["msg"].must_equal("{% if x %}yes{% else %}no{% endif %}")
      task.params["other"].must_equal("val")
    end
  end

  describe "command:/shell: trailing special params (creates:/removes:/chdir:/executable:)" do
    # Free-form command:/shell: strings accept inline key=value params
    # (creates=, chdir=, ...); strip them out of the command text.
    it "extracts a trailing creates= and leaves the rest of the command untouched" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: iptables -F creates=/etc/firewall.bash
        YAML

      task.params["cmd"].must_equal("iptables -F")
      task.params["creates"].must_equal("/etc/firewall.bash")
    end

    it "extracts multiple trailing special params in any order" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.shell: echo hello chdir=/tmp creates=/tmp/marker
        YAML

      task.params["cmd"].must_equal("echo hello")
      task.params["chdir"].must_equal("/tmp")
      task.params["creates"].must_equal("/tmp/marker")
    end

    it "extracts a trailing special param whose templated value has internal spaces" do
      # `chdir={{ logstash_dir }}` - the near-universal `{{ x }}` spacing
      # style: the value alternation must accept a template span with
      # internal spaces followed by trailing whitespace.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: ./bin/logstash-plugin list chdir={{ logstash_dir }}
        YAML

      task.params["cmd"].must_equal("./bin/logstash-plugin list")
      task.params["chdir"].must_equal("{{ logstash_dir }}")
    end

    it "extracts a trailing special param with a single template block followed by trailing literal text" do
      # A single `{{ }}` block followed by literal text and no second
      # "}}": the value regex must handle exactly one template block.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: /opt/solr/bin/install_solr_service.sh creates={{ solr_install_path }}/bin/solr
        YAML

      task.params["cmd"].must_equal("/opt/solr/bin/install_solr_service.sh")
      task.params["creates"].must_equal("{{ solr_install_path }}/bin/solr")
    end

    it "extracts two separate trailing special params, each with its own template block, without one absorbing the other" do
      # TWO separate key=value params, each with its own `{{ }}` block: the
      # value regex must stop at its own param boundary, not backtrack
      # through the next `creates=` param's braces.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: svnadmin create testrepo chdir={{ svn_repository_home }} creates={{ svn_repository_home }}/testrepo/README.txt
        YAML

      task.params["cmd"].must_equal("svnadmin create testrepo")
      task.params["chdir"].must_equal("{{ svn_repository_home }}")
      task.params["creates"].must_equal("{{ svn_repository_home }}/testrepo/README.txt")
    end

    it "preserves internal newlines in a multi-statement shell: command, not just a trailing chdir/creates" do
      # extract_command_special_params must not rejoin tokens with spaces
      # when no trailing key=value params were stripped: that collapses
      # real newlines in multi-line shell: strings.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.shell: "echo one\\necho two\\n"
        YAML

      task.params["cmd"].must_equal("echo one\necho two\n")
    end

    it "does not corrupt a command containing its own unrelated = text" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: env VAR=1 somecommand
        YAML

      task.params["cmd"].must_equal("env VAR=1 somecommand")
      task.params.has_key?("creates").must_equal(false)
    end

    it "leaves a quoted creates= value's spaces intact" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: touch somefile creates="/path with spaces/marker"
        YAML

      task.params["cmd"].must_equal("touch somefile")
      task.params["creates"].must_equal("/path with spaces/marker")
    end

    it "extracts creates= from inside a whole-command {% if %} block at parse time, leaving the block in cmd (kamaln7.swapfile shape)" do
      # Ansible's parse_kv runs at TASK-PARSE time over every whitespace-
      # delimited token, so a creates= inside `{% if %}...{% endif %}`
      # becomes the module's `creates` param BEFORE templating while the
      # block stays in cmd and renders down to one branch. Key=value that
      # only exists after templating is caught from the rendered text too.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: >
            {% if swapfile_use_dd %}
            dd if=/dev/zero of={{ swapfile_location }} bs=1M count={{ swapfile_size }} creates={{ swapfile_location }}
            {% else %}
            fallocate -l {{ swapfile_size }} {{ swapfile_location }} creates={{ swapfile_location }}
            {% endif %}
        YAML

      # Parse time: the block survives in cmd, both creates= params are
      # extracted (last occurrence wins, as parse_kv's dict assignment
      # does).
      task.params["cmd"].includes?("{% endif %}").must_equal(true)
      task.params["cmd"].includes?("creates=").must_equal(false)
      task.params.has_key?("creates").must_equal(true)
      task.params["creates"].must_equal("{{ swapfile_location }}")

      # Render time: the executor's own call on a flat command line
      # whose last token IS `creates=...` (this is the exact call the
      # executor makes).
      rendered = "fallocate -l 1024 /swapfile creates=/swapfile"
      cmd, special = Krikri::PlaybookParser.extract_command_special_params(rendered)
      cmd.must_equal("fallocate -l 1024 /swapfile")
      special["creates"].must_equal("/swapfile")
    end

    it "extracts a leading special param, keeping the rest of the command byte-for-byte (rzfeeser shape)" do
      # parse_kv strips key=value tokens from ANY position (`chdir=...
      # screen ...`), not just the trailing ones.
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: "chdir=~/minecraft/ screen -S minecraft -d -m /root/minecraft/run.sh"
        YAML

      task.params["cmd"].must_equal("screen -S minecraft -d -m /root/minecraft/run.sh")
      task.params["chdir"].must_equal("~/minecraft/")
    end

    it "extracts a special param from the middle of a command" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.command: echo hi creates=/tmp/marker bye
        YAML

      task.params["cmd"].must_equal("echo hi bye")
      task.params["creates"].must_equal("/tmp/marker")
    end

    it "keeps the newline between the last command token and a trailing stripped special" do
      cmd, special = Krikri::PlaybookParser.extract_command_special_params("echo a\nchdir=/tmp")
      cmd.must_equal("echo a\n")
      special["chdir"].must_equal("/tmp")
    end

    it "strips stdin/warn/strip_empty_ends like parse_kv's own whitelist" do
      cmd, special = Krikri::PlaybookParser.extract_command_special_params("warn=False strip_empty_ends=False echo hi")
      cmd.must_equal("echo hi")
      special["warn"].must_equal("False")
      special["strip_empty_ends"].must_equal("False")
    end

    it "keeps the last value when a special key appears twice" do
      cmd, special = Krikri::PlaybookParser.extract_command_special_params("chdir=/tmp chdir=/var echo hi")
      cmd.must_equal("echo hi")
      special["chdir"].must_equal("/var")
    end
  end

  describe ".strip_line_continuation_tokens (standalone-backslash drop)" do
    # A folded-scalar `shell: >` with trailing `\` continuations: Ansible's
    # controller runs parse_kv -> split_args on the free-form string at
    # parse time and split_args drops every standalone `\` token before the
    # string is templated or handed to bash.
    it "drops standalone backslashes from the folded-scalar shape, preserving internal spacing and the trailing newline" do
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.shell: >
            set -o errexit; \\
            set -o pipefail; \\
            echo first \\
              -second \\
            | cat
          args:
            executable: "/bin/bash"
        YAML

      # ansible-playbook passes bash exactly this string (logged
      # argv: the double space between "first" and "-second" is the
      # more-indented line's leading spaces surviving the drop; the
      # trailing newline is the folded scalar's own final break).
      task.params["cmd"].must_equal("set -o errexit; set -o pipefail; echo first  -second | cat\n")
    end

    it "keeps the transformation lossless for strings without a standalone backslash" do
      Krikri::PlaybookParser.strip_line_continuation_tokens("set -euo pipefail\necho one | wc -l\n").must_equal("set -euo pipefail\necho one | wc -l\n")
      Krikri::PlaybookParser.strip_line_continuation_tokens("echo a  b   c").must_equal("echo a  b   c")
      Krikri::PlaybookParser.strip_line_continuation_tokens("").must_equal("")
    end

    it "collapses a mid-line standalone backslash and its separator to a single space" do
      # Real split_args: token `\` dropped, remaining tokens rejoined by
      # join_args with single spaces.
      Krikri::PlaybookParser.strip_line_continuation_tokens("influx ping \\ --host host.example").must_equal("influx ping --host host.example")
    end

    it "keeps backslashes that are not standalone tokens or that live inside quotes" do
      Krikri::PlaybookParser.strip_line_continuation_tokens(%(find /tmp -exec printf '%s' {} \\;)).must_equal(%(find /tmp -exec printf '%s' {} \\;))
      Krikri::PlaybookParser.strip_line_continuation_tokens(%q(echo "a \ b" end)).must_equal(%q(echo "a \ b" end))
      Krikri::PlaybookParser.strip_line_continuation_tokens("ls path\\to").must_equal("ls path\\to")
    end

    it "suppresses the newline after a continuation line, keeping quoted newlines intact" do
      # `\` at end of line: the drop AND the newline restoration are both
      # real split_args behavior - bash then sees one joined line.
      Krikri::PlaybookParser.strip_line_continuation_tokens("echo one \\\nls\n").must_equal("echo one ls\n")
      # No backslash: real split_args restores every newline verbatim
      # (quote state persists across the split, so a newline INSIDE
      # quotes survives inside the quotes too).
      Krikri::PlaybookParser.strip_line_continuation_tokens("echo \"a\nb\"\n").must_equal("echo \"a\nb\"\n")
    end

    it "does not touch a dict-form cmd: value or post-render text (real split_args only sees parse-time free-form strings)" do
      # Dict-form `shell: {cmd: ...}` bypasses the free-form branch
      # entirely - the backslash survives into cmd, as in Ansible.
      # Escaping is two layers deep here: the Crystal heredoc needs
      # `\\` for one literal backslash in the YAML text, and the YAML
      # must be SINGLE-quoted because in double-quoted YAML `\ ` is the
      # YAML 1.1 escaped-space escape - PyYAML (Ansible's own
      # loader) drops it at load time too. Only the single-quoted form
      # actually exercises "a literal backslash reached the parser and
      # was not stripped".
      task = single_task(<<-YAML)
        - name: t
          ansible.builtin.shell:
            cmd: 'set -o errexit; \\ set -o pipefail; echo done'
        YAML

      task.params["cmd"].must_equal(%q(set -o errexit; \ set -o pipefail; echo done))
    end
  end

  describe "nameless task fallback name" do
    it "uses the as-written action name, not an index-based 'Task N', for a nameless module task" do
      root = scratch_dir("nameless-task-spec")
      File.write(File.join(root, "site.yml"), <<-YAML)
        - hosts: all
          tasks:
            - debug:
                msg: hi
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      playbook.plays.first.tasks.first.name.must_equal("debug")
    ensure
      FileUtils.rm_rf(root) if root
    end

    it "falls back to the directive's own keyword for a nameless include_tasks/block/meta task" do
      root = scratch_dir("nameless-task-directives-spec")
      File.write(File.join(root, "included.yml"), <<-YAML)
        - debug: {msg: hi}
        YAML
      File.write(File.join(root, "site.yml"), <<-YAML)
        - hosts: all
          tasks:
            - include_tasks: included.yml
            - block:
                - debug: {msg: hi}
            - meta: flush_handlers
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      names = playbook.plays.first.tasks.map(&.name)
      names.must_equal(["include_tasks", "block", "meta"])
    ensure
      FileUtils.rm_rf(root) if root
    end

    it "falls back to the AS-WRITTEN meta keyword for a nameless FQCN meta task" do
      # Issue #685: an unnamed `ansible.builtin.meta: end_host` echoes the
      # written spelling in its banner, `TASK [ansible.builtin.meta]`, the
      # same as-written rule every other unnamed task follows.
      root = scratch_dir("nameless-fqcn-meta-spec")
      File.write(File.join(root, "site.yml"), <<-YAML)
        - hosts: all
          tasks:
            - ansible.builtin.meta: end_host
        YAML

      playbook = Krikri::PlaybookParser.parse(File.join(root, "site.yml"))

      playbook.plays.first.tasks.first.name.must_equal("ansible.builtin.meta")
    ensure
      FileUtils.rm_rf(root) if root
    end
  end

  describe ".resolve_include_path" do
    it "falls back to the role root when the target isn't under the including file's own tasks/ dir" do
      # A role-root `include_tasks: includes/init.yaml` targets
      # <role>/includes/init.yaml, a sibling of tasks/, via Ansible's
      # role-root fallback search.
      role_root = scratch_dir("role-root")
      Dir.mkdir_p(File.join(role_root, "tasks"))
      Dir.mkdir_p(File.join(role_root, "includes"))
      File.write(File.join(role_root, "includes", "init.yaml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("includes/init.yaml", File.join(role_root, "tasks"))
      resolved.must_equal(File.join(role_root, "includes", "init.yaml"))
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "falls back to the role's tasks/ root when a nested include's relative path doubles a directory segment" do
      # tasks/configure/main.yml's own `include_tasks:
      # "configure/{{ ansible_os_family | lower }}.yml"` is relative to the
      # role's tasks/ ROOT (every include_tasks: path inside <role>/tasks/**
      # is anchored at tasks/ itself), not the including file's own directory.
      role_root = scratch_dir("role-root-tasks-fallback")
      Dir.mkdir_p(File.join(role_root, "tasks", "configure"))
      File.write(File.join(role_root, "tasks", "configure", "debian.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("configure/debian.yml", File.join(role_root, "tasks", "configure"))
      resolved.must_equal(File.join(role_root, "tasks", "configure", "debian.yml"))
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "falls back to the role's tasks/ root for a handler include" do
      # Issue #3069 (ansible-lockdown.rhel9_stig): handlers/main.yml's
      # `import_tasks: file: warning_facts.yml` targets the role's
      # tasks/warning_facts.yml - Ansible's path_dwim_relative adds the
      # role's tasks/ root as a fallback even for a handler include.
      role_root = scratch_dir("role-handler-tasks-fallback")
      Dir.mkdir_p(File.join(role_root, "handlers"))
      Dir.mkdir_p(File.join(role_root, "tasks"))
      File.write(File.join(role_root, "tasks", "warning_facts.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("warning_facts.yml", File.join(role_root, "handlers"))
      resolved.must_equal(File.join(role_root, "tasks", "warning_facts.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "keeps a literal // in the resolved path when the tasks/ root fallback finds it" do
      # Issue #1515 (diademiemi.syncthing): tasks/setup/always.yml's own
      # `include_tasks: setup/common//configure.yml` only exists under
      # the role's tasks/ root, and Ansible prints that candidate raw -
      # `<role>/tasks/setup/common//configure.yml`, redundant separator
      # and all. File.expand_path collapsed the `//`, which changed the
      # `included:` line's bytes against real ansible.
      role_root = scratch_dir("role-root-double-slash")
      Dir.mkdir_p(File.join(role_root, "tasks", "setup", "common"))
      File.write(File.join(role_root, "tasks", "setup", "common", "configure.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("setup/common//configure.yml", File.join(role_root, "tasks", "setup"))
      resolved.must_equal(File.join(role_root, "tasks", "setup", "common//configure.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "keeps a literal ./ in the resolved path when the direct candidate exists" do
      # Ansible's DataLoader.path_dwim_relative returns its first candidate
      # - os.path.join(path, dirname, source) - raw, without normalisation,
      # so `include_tasks: ./sub_role.yml` prints `included:
      # <role>/tasks/./sub_role.yml` (the `./` survives).
      scratch = scratch_dir("literal-dot-slash")
      role_root = File.join(scratch, "role-root")
      Dir.mkdir_p(File.join(role_root, "tasks"))
      File.write(File.join(role_root, "tasks", "sub_role.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("./sub_role.yml", File.join(role_root, "tasks"))
      resolved.must_equal(File.join(role_root, "tasks", "./sub_role.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(scratch) if scratch
    end

    it "normalises a ./tasks/ source resolved through the role-root fallback" do
      # Issue #3035: `include_tasks: "./tasks/01_...yml"` falls through to
      # real's unfrackpath'd role-root candidate (`<role>/tasks/...`), not
      # the raw-joined `./` form.
      role_root = scratch_dir("role-root-dot-tasks")
      Dir.mkdir_p(File.join(role_root, "tasks"))
      File.write(File.join(role_root, "tasks", "01_install.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("./tasks/01_install.yml", File.join(role_root, "tasks"))
      resolved.must_equal(File.join(role_root, "tasks", "01_install.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "normalises a `..` source from a nested role task file, the way real's abspath candidate does" do
      # Issue #2335: real's RAW candidate is os.path.join(role_path,
      # "tasks", source), anchored at the top of tasks/, which doesn't exist
      # here, so it falls through to an unfrackpath'd candidate ->
      # `included: <role>/tasks/parse_etc_passwd.yml`.
      role_root = scratch_dir("role-root-parent-ascend")
      Dir.mkdir_p(File.join(role_root, "tasks", "Cat2"))
      File.write(File.join(role_root, "tasks", "parse_etc_passwd.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("../parse_etc_passwd.yml", File.join(role_root, "tasks", "Cat2"))
      resolved.must_equal(File.join(role_root, "tasks", "parse_etc_passwd.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "keeps a literal .. in the resolved path when that raw candidate exists" do
      # The mirror of the case above: tasks/main.yml doing `include_tasks:
      # file: ../sibling.yml` for a sibling at the ROLE root prints
      # `included: <role>/tasks/../sibling.yml` - real's raw candidate
      # does exist there, so it is returned untouched.
      role_root = scratch_dir("role-root-parent-raw")
      Dir.mkdir_p(File.join(role_root, "tasks"))
      File.write(File.join(role_root, "sibling.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("../sibling.yml", File.join(role_root, "tasks"))
      resolved.must_equal(File.join(role_root, "tasks", "../sibling.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(role_root) if role_root
    end

    it "falls back to the playbook dir for a non-role include when the target isn't under the including file's own dir" do
      # Issue #690: a non-role include's search ends with the playbook dir
      # (loader.get_basedir() + source) regardless of the including file's
      # own directory.
      pb_root = scratch_dir("playbook-sub")
      Dir.mkdir_p(File.join(pb_root, "sub"))
      File.write(File.join(pb_root, "sub", "b.yml"), "- name: noop\n  ansible.builtin.debug: {msg: hi}\n")

      resolved = Krikri::PlaybookParser.resolve_include_path("sub/b.yml", File.join(pb_root, "sub"), pb_root)
      resolved.must_equal(File.join(pb_root, "sub", "b.yml"))
      File.exists?(resolved).must_equal(true)
    ensure
      FileUtils.rm_rf(pb_root) if pb_root
    end

    it "reports a not-found non-role include against the playbook dir, not the including file's dir" do
      # Ansible's last candidate (loader.path_dwim) is playbook_dir +
      # source, so that's the path its "Could not find or access" error
      # shows even for a non-role include - not the doubled
      # including-file-relative path.
      pb_root = scratch_dir("playbook-missing")
      Dir.mkdir_p(File.join(pb_root, "sub"))

      resolved = Krikri::PlaybookParser.resolve_include_path("sub/b.yml", File.join(pb_root, "sub"), pb_root)
      resolved.must_equal(File.join(pb_root, "sub", "b.yml"))
    ensure
      FileUtils.rm_rf(pb_root) if pb_root
    end
  end

  describe "meta: task vars: parsing" do
    # parse_meta_task must parse a meta: task's own vars: too, for its
    # when: (`vars: {__has_type_pod: ...}`).
    it "parses task-level vars: on a meta: task into task.vars for its own when:" do
      task = single_task(<<-YAML)
        - name: Verify podman version supports Pod quadlets
          meta: end_host
          vars:
            __has_type_pod: "{{ __podman_podman_package | default('') }}"
          when: __has_type_pod
        YAML

      task.meta_action.must_equal("end_host")
      task.vars["__has_type_pod"]?.try(&.as_s).must_equal("{{ __podman_podman_package | default('') }}")
      task.when_condition.must_equal("__has_type_pod")
    end
  end

  describe "with_community.general.filetree: parsing" do
    # `with_community.general.filetree:` is a recognized task key, parsed
    # into loop_filetree.
    it "parses an array of source directories into loop_filetree, raw" do
      task = single_task(<<-YAML)
        - name: Create templates config skeleton
          ansible.builtin.copy:
            src: "{{ item.src }}"
            dest: "{{ item.path }}"
          with_community.general.filetree:
            - "{{ role_path }}/templates/config/"
            - templates/config/
          when: item.state == 'directory'
        YAML

      task.loop_kw.filetree.must_equal(["{{ role_path }}/templates/config/", "templates/config/"])
    end

    it "parses a single scalar source into a one-element loop_filetree" do
      task = single_task(<<-YAML)
        - name: Create templates config skeleton
          ansible.builtin.copy:
            src: "{{ item.src }}"
            dest: "{{ item.path }}"
          with_community.general.filetree: "{{ role_path }}/templates/config/"
        YAML

      task.loop_kw.filetree.must_equal(["{{ role_path }}/templates/config/"])
    end

    it "marks a task with a filetree loop as having a loop source" do
      task = single_task(<<-YAML)
        - name: Create templates config skeleton
          ansible.builtin.copy:
            src: "{{ item.src }}"
            dest: "{{ item.path }}"
          with_community.general.filetree:
            - templates/config/
        YAML

      task.loop_kw.filetree.wont_be_nil
    end
  end

  describe "with_filetree: bare-spelling parsing" do
    # Issue #1137: bare `with_filetree:` resolves to community.general's
    # filetree lookup and parses into loop_filetree.
    it "parses the bare spelling into loop_filetree, raw" do
      task = single_task(<<-YAML)
        - name: Create templates config skeleton
          ansible.builtin.file:
            path: "/etc/xymon/{{ item.path }}"
            state: directory
          with_filetree: "{{ role_path }}/templates/etc/xymon"
          when: item.state == 'directory'
        YAML

      task.loop_kw.filetree.must_equal(["{{ role_path }}/templates/etc/xymon"])
    end
  end

  describe "free-form params vs sibling args:" do
    it "marks only keys from the module string as free-form deprecation ops" do
      command_task = single_task(<<-YAML)
        - name: Extract restic
          command: "bzip2 -d {{ ansible_system }}.bz2"
          args:
            creates: "/tmp/restic_{{ ansible_system }}"
        YAML
      command_task.free_form_param?("cmd").must_equal(true)
      command_task.free_form_param?("creates").must_equal(false)

      kv_task = single_task(<<-YAML)
        - name: free-form key=value args
          debug: msg=hello verbosity=1
        YAML
      kv_task.free_form_param?("msg").must_equal(true)
      kv_task.free_form_param?("verbosity").must_equal(true)
    end
  end
end
