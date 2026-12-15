require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "file_utils"

# Round 194 regression cover (andrewrothstein.java-oracle / -jre):
# a sub-include with `become:` / `become_user:` on the include
# statement itself. ansible-core 2.19's TaskInclude/IncludeRole
# parsers validate against a fixed allowlist (TaskInclude's
# VALID_INCLUDE_KEYWORDS frozenset) and reject become:/become_user:
# with
#   "'X' is not a valid attribute for a TaskInclude/IncludeRole"
# at parse time, aborting the whole play (rc=4). Crystal previously
# accepted become:/become_user: on include_tasks:/include_role: -
# parse succeeded, the include ran, then a downstream task failed
# (rc=2, different error), so the two engines diverged on what should
# be an exact same-failure. The andrewrothstein.java-oracle role's
# alpine-glibc-shim dependency has exactly this pattern.
# import_tasks:/import_role: are intentionally NOT validated this way
# (Ansible's ImportRole inherits the full Task fattributes and
# accepts them).
describe "Krikri::PlaybookParser (playbook_parser_include_strict_test.cr)" do
  describe "include: directive strict attribute allowlist (round 194)" do
    it "rejects become_user: on include_tasks: like Ansible" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'become_user' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: bad include
                become_user: root
                include_tasks: /dev/null
          YAML
      end
    end

    it "rejects become: on include_tasks: like Ansible" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'become' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: bad include
                become: yes
                include_tasks: /dev/null
          YAML
      end
    end

    it "names become_user: when a line carries both become: and become_user: (issue #2161)" do
      # Ansible raises on the first member of
      # `set(ds.keys()).difference(VALID_INCLUDE_KEYWORDS)` in Python set
      # iteration order, not on the playbook's first offending key: with
      # PYTHONHASHSEED=0 (what the benchmark rounds pin) that is
      # `become_user`, even though `become:` is written first. The role's
      # andrewrothstein.alpine-glibc-shim dependency has exactly this line.
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'become_user' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: fix alpine
                when: ansible_os_family == 'Alpine'
                become: yes
                become_user: root
                include_tasks: alpine.yml
          YAML
      end
    end

    it "rejects become_user: on include_role: like Ansible" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'become_user' is not a valid attribute for a IncludeRole/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: bad include_role
                become_user: root
                include_role:
                  name: bogus
          YAML
      end
    end

    it "rejects become: on include_role: like Ansible" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'become' is not a valid attribute for a IncludeRole/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: bad include_role
                become: yes
                include_role:
                  name: bogus
          YAML
      end
    end

    it "accepts allowed attrs on include_tasks: (when:/tags:/loop:/vars:/register:)" do
      # These are all on Ansible's VALID_INCLUDE_KEYWORDS, and
      # crystal's existing parser was already happy with them - this
      # test pins that the new allowlist didn't break the common shape.
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - name: good include
              when: ansible_os_family == 'Debian'
              tags: [setup, base]
              loop: ["a.yml", "b.yml"]
              vars: {x: 1}
              register: r
              include_tasks: "{{ item }}"
        YAML
      task = pb.plays[0].tasks[0]
      task.module_name.must_equal("_include_tasks")
    end

    it "still accepts become:/become_user: on import_tasks: (Ansible does too)" do
      # Negative case: the allowlist fix must NOT touch import_tasks:
      # - Ansible's ImportPlaybook/ImportRole inherit the full
      # Task fattributes and accept these keys. The patch deliberately
      # scopes the new validation to include_tasks:/include_role: only.
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - name: import with become
              become: yes
              become_user: root
              import_tasks: /dev/null
        YAML
      # parse_string returned without raising - that's the assertion.
      # (import_tasks:'s tasks don't actually run since /dev/null is
      # empty; parse-time splice is what we care about here.)
      pb.plays.size.must_equal(1)
    end

    it "rejects notify: on include_tasks: like Ansible" do
      # notify: was on TASK_INCLUDE_VALID_KEYWORDS until
      # juju4.ansible_role_mattermost's own `include_tasks: selinux.yml`
      # with a notify: on the include line itself (RHEL-family round
      # 60113) turned out to hit exactly this predicted gap live -
      # ansible-core's actual VALID_INCLUDE_KEYWORDS (verified
      # directly, not assumed) does not include it. A task's own
      # notify: elsewhere (on an ordinary task, including one inside
      # an included file) is unaffected - only the include directive
      # line itself notifying anything is invalid.
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'notify' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - include_tasks: /dev/null
                notify: restart something
          YAML
      end
    end

    it "renders the Origin block at the task's position for a disallowed include key" do
      # issue #156: ansible-core prints the full [ERROR]/Origin block for
      # a disallowed include attribute, with the Origin at the TASK's
      # mapping start (line 5, column 7 = the `- name:` key of the task
      # dict in the playbook below, live-verified vs 2.19.11) - not at
      # the offending key's own column, and without the
      # "This error can be suppressed..." line that the `static:`
      # refusal carries (that line only appears for the static: case).
      # The allowlist path used to raise with no render at all, so
      # krikri printed only the [ERROR] line. parse_string can't carry
      # a source map, so write a real playbook file like
      # include_directive_args_test.cr does.
      root = PluginSpecHelper.tmp_path("include_strict_origin")
      FileUtils.rm_rf(root) if Dir.exists?(root)
      Dir.mkdir_p(root)
      path = File.join(root, "site.yml")
      File.write(path, <<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - name: bad include
              become: yes
              include_tasks: /dev/null
        YAML

      ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
        Krikri::PlaybookParser.parse(File.expand_path(path))
      end
      render = ex.render.as(String)
      render.must_include("[ERROR]: 'become' is not a valid attribute for a TaskInclude\n")
      render.must_include("Origin: #{File.expand_path(path)}:5:7\n")
      render.must_include("^ column 7\n")
      render.wont_include("This error can be suppressed")
    end
  end

  describe "listen: on a block wrapper is refused (issue #807)" do
    it "rejects listen: on a handlers block like Ansible (Block has no listen attribute)" do
      # Real bug found benchmarking anylinq.systemupdates (issue #807):
      # the role's handlers/main.yml puts `listen:` on the block
      # wrapper itself
      #   - name: Check and notify for reboot
      #     listen: "Check if reboot is required"
      #     block: ...
      # which ansible-core 2.19 refuses at LOAD time - Block declares
      # no listen attribute (only Handler does), so Base's attribute
      # validation fatally rejects the whole run ("'listen' is not a
      # valid attribute for a Block", rc=4, before any play banner,
      # live-verified vs 2.19.11 for both a handler block and a tasks:
      # block). Krikri accepted the key and ran the play (rc=2, dying
      # later on a downstream undefined variable), a completely
      # different failure. Unlike the include-family refusals above,
      # the Origin points at the `listen:` KEY's own column
      # (live-verified), so the render here pins line 7 column 7.
      root = PluginSpecHelper.tmp_path("block_listen_origin")
      FileUtils.rm_rf(root) if Dir.exists?(root)
      Dir.mkdir_p(root)
      path = File.join(root, "site.yml")
      File.write(path, <<-YAML)
        ---
        - name: t
          hosts: all
          gather_facts: false
          handlers:
            - name: Check and notify for reboot
              listen: "Check if reboot is required"
              block:
                - name: inner
                  ansible.builtin.debug:
                    msg: hi
          tasks:
            - name: t1
              ansible.builtin.debug:
                msg: hi
        YAML

      ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
        Krikri::PlaybookParser.parse(File.expand_path(path))
      end
      ex.message.must_equal("'listen' is not a valid attribute for a Block")
      render = ex.render.as(String)
      render.must_include("[ERROR]: 'listen' is not a valid attribute for a Block\n")
      render.must_include("Origin: #{File.expand_path(path)}:7:7\n")
      render.must_include("^ column 7\n")
      render.wont_include("This error can be suppressed")
    end

    it "rejects listen: on a tasks block with the same Block error" do
      # Same refusal outside handlers - Block itself has no listen
      # attribute anywhere (live-verified vs 2.19.11: a tasks: block
      # with `listen: foo` fails with the identical rc=4 error).
      ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - name: block with listen
                listen: foo
                block:
                  - name: hello
                    ansible.builtin.debug:
                      msg: hi
          YAML
      end
      ex.message.must_equal("'listen' is not a valid attribute for a Block")
    end

    it "still accepts listen: on a PLAIN handler and on a block without listen" do
      # Negative cases the refusal must not break: a plain handler
      # entry's listen: is Handler's OWN attribute (fully valid - this
      # is the common notify-topic idiom), and a block-wrapped handler
      # WITHOUT listen: (robertdebock.rsyslog's rescue-wrapped handler)
      # keeps parsing exactly as before - only the wrapper-level
      # listen: is refused.
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          handlers:
            - name: plain handler
              listen: topic one
              ansible.builtin.debug:
                msg: hi
            - name: block handler
              block:
                - name: inner handler
                  ansible.builtin.debug:
                    msg: hi
          tasks:
            - name: t1
              ansible.builtin.debug:
                msg: hi
        YAML
      pb.plays[0].handlers[0].listen.must_equal(["topic one"])
      pb.plays[0].handlers[1].block_tasks.try(&.size).must_equal(1)
    end
  end

  # Issue #2893: the allowlist had grown 17 keywords past ansible-core's
  # TaskInclude.VALID_INCLUDE_KEYWORDS, so an include line carrying one of
  # them ran where real aborts the whole run at load time (rc=4).
  describe "include-family allowlist matches ansible-core (issue #2893)" do
    it "rejects every plain-task keyword real's TaskInclude allowlist omits" do
      %w[listen environment changed_when failed_when until retries delay
        check_mode diff delegate_to delegate_facts connection
        ignore_unreachable throttle remote_user module_defaults port].each do |key|
        assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'#{key}' is not a valid attribute for a TaskInclude/) do
          Krikri::PlaybookParser.parse_string(<<-YAML)
            - name: t
              hosts: all
              gather_facts: false
              tasks:
                - include_tasks: /dev/null
                  #{key}: x
            YAML
        end
      end
    end

    it "still accepts a resolvable with_<lookup>: loop keyword" do
      # real rewrites any with_* the lookup loader can resolve into
      # loop:/loop_with: during Task.preprocess_data, before the include
      # allowlist is consulted, so it never appears in the set difference.
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - include_tasks: "{{ item }}"
              with_items: [a.yml, b.yml]
        YAML
      pb.plays[0].tasks[0].module_name.must_equal("_include_tasks")
    end

    it "keeps listen: valid on a handler's include_tasks: only" do
      # HandlerTaskInclude.VALID_INCLUDE_KEYWORDS is TaskInclude's union
      # ('listen',), so a handler include may be notified by topic.
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          handlers:
            - include_tasks: /dev/null
              listen: topic one
          tasks:
            - ansible.builtin.debug: {msg: hi}
        YAML
      pb.plays[0].handlers.size.must_equal(1)

      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'listen' is not a valid attribute for a TaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - include_tasks: /dev/null
                listen: topic one
          YAML
      end
    end

    it "names HandlerTaskInclude for a disallowed key on a handler include_tasks:" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /'delegate_to' is not a valid attribute for a HandlerTaskInclude/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            handlers:
              - include_tasks: /dev/null
                delegate_to: localhost
            tasks:
              - ansible.builtin.debug: {msg: hi}
          YAML
      end
    end

    it "refuses a list loop_with: on include_tasks: with real's type error" do
      # loop_with: is on real's include allowlist but declared
      # isa='string' (the legacy `loop_with: <lookup>` spelling), so a
      # container value fails Base.validate at load time.
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /The field 'loop_with' is supposed to be a string type, however the incoming data structure is a <class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - include_tasks: /dev/null
                loop_with: [1]
          YAML
      end
    end

    it "refuses a dict loop_with: on include_role: and on import_tasks:" do
      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /_AnsibleTaggedDict/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - include_role:
                  name: bogus
                loop_with: {a: b}
          YAML
      end

      assert_raises_message(Krikri::PlaybookParser::InvalidIncludeAttributeError, /_AnsibleTaggedList/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - import_tasks: /dev/null
                loop_with: [1]
          YAML
      end
    end

    it "still accepts the scalar loop_with: spelling (it names a lookup)" do
      pb = Krikri::PlaybookParser.parse_string(<<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - include_tasks: /dev/null
              loop_with: items
        YAML
      pb.plays[0].tasks[0].module_name.must_equal("_include_tasks")
    end

    it "reports an invalid vars: before the loop_with: type, like real's loaders" do
      # Base.validate runs after every field loader, so a non-mapping
      # vars: on the same line wins (live-verified vs 2.21.6).
      assert_raises_message(Krikri::PlaybookParser::NonDictVarsError, /Vars in a TaskInclude must be specified as a dictionary/) do
        Krikri::PlaybookParser.parse_string(<<-YAML)
          - name: t
            hosts: all
            gather_facts: false
            tasks:
              - include_tasks: /dev/null
                vars: [1]
                loop_with: [1]
          YAML
      end
    end

    it "renders the type refusal's Origin at the loop_with: value" do
      # real points at the VALUE (the list's own token), not the key -
      # live-verified vs 2.21.6, unlike the attribute refusal's
      # task-start Origin.
      root = PluginSpecHelper.tmp_path("include_loop_with_type_origin")
      FileUtils.rm_rf(root) if Dir.exists?(root)
      Dir.mkdir_p(root)
      path = File.join(root, "site.yml")
      File.write(path, <<-YAML)
        - name: t
          hosts: all
          gather_facts: false
          tasks:
            - include_tasks: a.yml
              loop_with: [1]
        YAML

      ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
        Krikri::PlaybookParser.parse(File.expand_path(path))
      end
      render = ex.render.as(String)
      render.must_include("[ERROR]: The field 'loop_with' is supposed to be a string type")
      render.must_include("Origin: #{File.expand_path(path)}:6:18\n")
      render.must_include("^ column 18\n")
    end
  end
end
