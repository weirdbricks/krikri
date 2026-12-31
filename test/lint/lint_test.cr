require "../minitest_helper"
require "file_utils"
require "../../src/krikri_lint/lint"

module Krikri::Lint
  describe PositionedFile do
    it "parses a valid file and exposes position data" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- name: x\n  apt:\n    state: present\n")
      begin
        file = PositionedFile.load(path)
        file.parse_error.must_be_nil
        root = file.root.as(YAML::Nodes::Node)
        root.must_be_instance_of(YAML::Nodes::Sequence)
        first = root.as(YAML::Nodes::Sequence).nodes.first
        NodeUtil.line(first).must_equal(2)
        NodeUtil.column(first).must_equal(3)
      ensure
        File.delete(path)
      end
    end

    it "captures parse errors with line/column" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "tasks:\n  - name: bad\n  [oops\n")
      begin
        file = PositionedFile.load(path)
        file.root.must_be_nil
        err = file.parse_error.as(PositionedFile::ParseErrorInfo)
        expect((err.line) > (0)).must_equal(true)
      ensure
        File.delete(path)
      end
    end

    it "classifies role file types from path" do
      FileType.from_path("roles/foo/tasks/main.yml").must_equal(FileType::TASKS)
      FileType.from_path("roles/foo/handlers/main.yml").must_equal(FileType::HANDLERS)
      FileType.from_path("roles/foo/meta/main.yml").must_equal(FileType::META)
      FileType.from_path("site.yml").must_equal(FileType::PLAYBOOK)
    end

    it "leaves a path no kind pattern matches unknown" do
      # ansible-lint's kind_from_path returns an empty kind here and
      # runs no rules on the lintable.
      FileType.from_path("playbook").must_equal(FileType::UNKNOWN)
      FileType.from_path("notes.txt").must_equal(FileType::UNKNOWN)
    end

    it "prepends a config's kinds to the default patterns" do
      kinds = [KindPattern.new("tasks", "**/custom.yml")]
      FileType.from_path("roles/foo/custom.yml", kinds).must_equal(FileType::TASKS)
      # The project pattern wins even where a role subdirectory would
      # otherwise decide the kind.
      FileType.from_path("roles/foo/tasks/custom.yml", kinds).must_equal(FileType::TASKS)
      FileType.from_path("other.yml", kinds).must_equal(FileType::PLAYBOOK)
    end

    it "keeps a kind it has no rules for unknown" do
      kinds = [KindPattern.new("python", "**/*.py")]
      FileType.from_path("library/module.py", kinds).must_equal(FileType::UNKNOWN)
    end

    it "only gives a text/yaml base kind to yaml file names" do
      # Upstream assigns the base kind from the name alone; it gates the
      # yaml/task rule dispatch independently of the explicit kind.
      PositionedFile.new("site.yml", FileType::PLAYBOOK, nil, nil).base_yaml?.must_equal(true)
      PositionedFile.new("demo.play", FileType::PLAYBOOK, nil, nil).base_yaml?.must_equal(false)
    end
  end

  describe NodeUtil do
    it "iterates mapping entries from the flat node list" do
      parsed = YAML::Nodes.parse("a: 1\nb: two\n")
      mapping = parsed.nodes.first.as(YAML::Nodes::Mapping)
      keys = [] of String
      NodeUtil.each_entry(mapping) do |k, v|
        keys << "#{NodeUtil.scalar_value(k)}=#{NodeUtil.scalar_value(v)}"
      end
      keys.must_equal(["a=1", "b=two"])
    end

    it "finds an entry by key" do
      parsed = YAML::Nodes.parse("name: hello\napt: {}\n")
      mapping = parsed.nodes.first.as(YAML::Nodes::Mapping)
      found = NodeUtil.entry(mapping, "name").as({YAML::Nodes::Node, YAML::Nodes::Node})
      NodeUtil.scalar_value(found[1]).must_equal("hello")
      NodeUtil.entry(mapping, "missing").must_be_nil
    end
  end

  describe FileDiscovery do
    it "finds yaml files recursively, skipping non-lintable dirs" do
      dir = File.tempname("lintdisc")
      Dir.mkdir(dir)
      Dir.mkdir(File.join(dir, "tasks"))
      Dir.mkdir(File.join(dir, "files"))
      File.write(File.join(dir, "play.yml"), "---\n")
      File.write(File.join(dir, "tasks", "main.yaml"), "---\n")
      File.write(File.join(dir, "files", "skip.yml"), "---\n")
      File.write(File.join(dir, "ignored.txt"), "x")
      begin
        FileDiscovery.discover([dir]).sort.must_equal([
          File.join(dir, "play.yml"),
          File.join(dir, "tasks", "main.yaml"),
        ])
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "accepts a single file target as-is" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n")
      begin
        FileDiscovery.discover([path]).must_equal([path])
      ensure
        File.delete(path)
      end
    end

    it "reports a missing target instead of exiting" do
      dir = File.tempname("lintdisc")
      Dir.mkdir(dir)
      begin
        missing = FileDiscovery.missing_targets([File.join(dir, "gone.yml")])
        missing.must_equal([File.join(dir, "gone.yml")])
        FileDiscovery.discover([File.join(dir, "gone.yml")]).must_be_empty
        FileDiscovery.missing_targets([dir]).must_be_empty
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  end

  describe LoadFailureRule do
    private def rule
      LoadFailureRule.new
    end

    it "reports a parse failure as a warning-level load-failure on line 1" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "tasks:\n  - name: bad\n  [oops\n")
      begin
        file = PositionedFile.load(path)
        violations = [] of Violation
        rule.check(file, violations)
        violations.size.must_equal(1)
        v = violations.first
        v.rule_id.must_equal("load-failure[runtimeerror]")
        v.line.must_equal(1)
        v.column.must_equal(0)
        v.level.must_equal("warning")
        v.warning?.must_equal(false) # still counts as a failure
        v.message.must_equal("Failed to load YAML file: #{File.expand_path(path)}")
      ensure
        File.delete(path)
      end
    end

    it "stays silent on a clean or empty file" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "")
      begin
        file = PositionedFile.load(path)
        violations = [] of Violation
        rule.check(file, violations)
        violations.must_be_empty
      ensure
        File.delete(path)
      end
    end
  end

  describe Outcome do
    it "breaks same-position ties by rule id, like upstream" do
      a = Violation.new("p.yml", 9, 0, "no-changed-when", Severity::HIGH, "m")
      b = Violation.new("p.yml", 9, 0, "name[missing]", Severity::MEDIUM, "m")
      c = Violation.new("p.yml", 9, 0, "command-instead-of-shell", Severity::HIGH, "m")
      Outcome.sort([a, b, c]).map(&.rule_id).must_equal([
        "command-instead-of-shell", "name[missing]", "no-changed-when",
      ])
    end

    it "keeps a missing target's load-failure pair in upstream order" do
      a = Violation.new("gone.yml", 1, 0, "load-failure[filenotfounderror]", Severity::VERY_HIGH, "m", nil, false, "None", "warning")
      b = Violation.new("gone.yml", 1, 0, "load-failure[not-found]", Severity::VERY_HIGH, "m", nil, false, "", "warning")
      Outcome.sort([a, b]).map(&.rule_id).must_equal([
        "load-failure[not-found]", "load-failure[filenotfounderror]",
      ])
    end

    it "only reports skippable rules as printable ignore-docs targets" do
      registry = RuleRegistry.default
      load_failure = [Violation.new("gone.yml", 1, 0, "load-failure[not-found]",
        Severity::VERY_HIGH, "m", nil, false, "", "warning")]
      Outcome.skippable?(load_failure, registry).must_equal(false)
      yaml = [Violation.new("a.yml", 1, 0, "yaml[colons]", Severity::LOW, "m")]
      Outcome.skippable?(yaml, registry).must_equal(true)
    end
  end

  describe RuleRegistry do
    it "lists rules with ids" do
      registry = RuleRegistry.default
      registry.find("load-failure").wont_be_nil
      registry.find("nope").must_be_nil
    end
  end

  describe Runner do
    it "collects violations across targets" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "  [broken\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        violations.size.must_equal(1)
      ensure
        File.delete(path)
      end
    end

    it "reports nothing for an explicitly named file with an unknown kind" do
      # ansible-lint lints an extensionless playbook target but its
      # kind resolution leaves it with no kind, so no rule applies.
      path = File.tempname("lintspec")
      File.write(path, "---\n- name: extension demo\n  hosts: localhost\n  tasks:\n" \
                        + "    - name: say hello\n      ansible.builtin.debug:\n" \
                           + "        msg: hello\n")
      begin
        Runner.new(RuleRegistry.default).run([path]).must_be_empty
      ensure
        File.delete(path)
      end
    end

    it "describes a task-scoped match with its task, like upstream" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- name: Play\n  hosts: localhost\n  tasks:\n" \
                        + "    - name: Install pkg\n      ansible.builtin.apt:\n" \
                           + "        name: nginx\n        state: latest\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        latest = violations.find { |v| v.rule_id == "package-latest" }
        raise "no package-latest violation" unless latest
        latest.details.must_equal("Task/Handler: Install pkg")
      ensure
        File.delete(path)
      end
    end

    it "leaves file-level matches without a task detail" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- name:  Play\n  hosts: localhost\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        yaml_match = violations.find { |v| v.rule_id == "yaml[colons]" }
        raise "no yaml[colons] violation" unless yaml_match
        yaml_match.details.must_equal("")
      ensure
        File.delete(path)
      end
    end

    it "falls back to the module and free-form args for an unnamed task" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: localhost\n  tasks:\n    - import_tasks: tasks/x.yml\n")
      begin
        file = PositionedFile.load(path)
        task = TaskWalker.collect_tasks(file).first
        raise "no task found" unless task
        task.display_name.must_equal("import_tasks tasks/x.yml")
      ensure
        File.delete(path)
      end
    end

    it "renders an argumentless unnamed task with upstream's trailing space" do
      # Upstream joins f"{module} {' '.join(args)}", so the space after
      # the module stays even with no arguments. Verified against
      # ansible-lint 25.2.1: "Task/Handler: ping ".
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: localhost\n  tasks:\n    - ping:\n")
      begin
        file = PositionedFile.load(path)
        task = TaskWalker.collect_tasks(file).first
        raise "no task found" unless task
        task.display_name.must_equal("ping ")
      ensure
        File.delete(path)
      end
    end

    it "attaches the trailing-space detail to an unnamed task's matches" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: localhost\n  tasks:\n    - ansible.builtin.ping:\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        missing = violations.find { |v| v.rule_id == "name[missing]" }
        raise "no name[missing] violation" unless missing
        missing.details.must_equal("Task/Handler: ping ")
      ensure
        File.delete(path)
      end
    end

    it "reports only the syntax-check match on a file whose module the controller cannot resolve" do
      # Upstream runs no rules at all on a file whose
      # `ansible-playbook --syntax-check` fails: an unnamed play around
      # an unresolvable module reports only syntax-check[unknown-module]
      # from ansible-lint 25.2.1 - no name[play], no name[missing], no
      # yaml[*], nothing else.
      dir = PluginSpecHelper.tmp_path("lint_syntax_gate")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      krikri_lint_unknown_mod:\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[unknown-module]"])
    end

    it "does not flag krikri's own json_file extension module as unknown" do
      # json_file is not an Ansible module, so the captured reference tables
      # cannot place it - but krikri-playbook runs it, so lint must not
      # refuse the playbook ansible-playbook would (issue #1835).
      dir = PluginSpecHelper.tmp_path("lint_syntax_extension")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- name: Play one\n  hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      json_file:\n        path: /tmp/x.json\n        key: a\n        value: 1\n        mode: \"0644\"\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal([] of String)
    end

    it "does not flag krikri's own github_release_install extension module as unknown" do
      # github_release_install is not an Ansible module, so the captured
      # reference tables cannot place it - but krikri-playbook runs it,
      # so lint must not refuse the playbook ansible-playbook would
      # (issue #3790). Both registered spellings must stay lintable.
      dir = PluginSpecHelper.tmp_path("lint_syntax_extension_gri")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- name: Play one\n  hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      github_release_install:\n        repo: cli/cli\n        symlink: /usr/local/bin/gh\n        asset: \"gh_*_linux_amd64.tar.gz\"\n" \
                           + "    - name: P2\n      krikri.github_release_install:\n        repo: cli/cli\n        symlink: /usr/local/bin/gh\n        asset: \"gh_*_linux_amd64.tar.gz\"\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal([] of String)
    end

    it "reports syntax-check[unknown-module] where ansible's own error points" do
      # ansible-playbook --syntax-check names the first task whose module
      # it cannot resolve: the task mapping's position (an unnamed task
      # points at its module key, a named one at `name`, column 7 here)
      # and the name exactly as written.
      dir = PluginSpecHelper.tmp_path("lint_syntax_match")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      krikri_lint_missing_mod:\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.size.must_equal(1)
      match = violations.first
      match.rule_id.must_equal("syntax-check[unknown-module]")
      {match.line, match.column}.must_equal({4, 7})
      match.message.must_equal("couldn't resolve module/action " \
                               "'krikri_lint_missing_mod'. This often indicates a misspelling, " \
                               "missing collection, or incorrect module path.")
    end

    it "registers the syntax-check rule" do
      # The runner's gate reports the match, but the rule still has to
      # be registered for --list-rules and the profile/skip lookups.
      rule = RuleRegistry.default.find("syntax-check")
      raise "syntax-check is not registered" unless rule
      rule.tags.must_equal(["core", "unskippable"])
    end

    it "keeps linting when the module resolves from the playbook's library/ dir" do
      # The same play around a module the controller CAN resolve - a
      # playbook-private library/ source is part of the load-time
      # lookup - reports name[play] from ansible-lint 25.2.1, so the
      # syntax-check gate must not fire on it.
      dir = PluginSpecHelper.tmp_path("lint_library_gate")
      FileUtils.mkdir_p(File.join(dir, "library"))
      File.write(File.join(dir, "library", "my_custom_mod.py"), "# fixture\n")
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      my_custom_mod:\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      play_match = violations.find { |v| v.rule_id == "name[play]" }
      raise "no name[play] violation" unless play_match
    end

    it "keeps linting a playbook whose module is in an empty-captured collection" do
      # ansible-lint 25.2.1 resolves amazon.aws.ec2_ami_info on a controller
      # that has the collection, so an unnamed play around it reports
      # name[play]. The baked amazon.aws record carries an empty tree, which
      # must not read as "no such module" (issue #2014).
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      amazon.aws.ec2_ami_info:\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        violations.map(&.rule_id).must_equal(["name[play]"])
      ensure
        File.delete(path)
      end
    end

    it "reports only-builtins for a task in an empty-captured collection" do
      # ansible-lint 25.2.1 resolves amazon.aws.ec2_ami_info on a controller
      # that has the collection, so only-builtins reports the task. The baked
      # amazon.aws record carries an empty tree, which must not read as "no
      # such module" and suppress every task rule (issue #2016).
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - name: P1\n      amazon.aws.ec2_ami_info:\n" \
                           + "        owners:\n          - self\n")
      begin
        violations = Runner.new(RuleRegistry.default,
          LintConfig.new(enable_list: ["only-builtins"])).run([path])
        ids = violations.map(&.rule_id)
        ids.wont_include("syntax-check[unknown-module]")
        ids.must_include("only-builtins")
      ensure
        File.delete(path)
      end
    end

    it "validates an empty-captured collection's module args instead of refusing the task" do
      # ansible-lint's controller had amazon.aws installed, so its syntax
      # check resolved these tasks and its args rule reported the invalid
      # ones; krikri's empty baked tree must not turn them into unknown
      # modules (issue #2015).
      dir = PluginSpecHelper.tmp_path("lint_amazon_aws_args")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- name: AWS play\n  hosts: all\n  tasks:\n" \
                        + "    - name: K1 missing required name\n      amazon.aws.ec2_key:\n" \
                           + "    - name: K2 force non-bool\n      amazon.aws.ec2_key:\n" \
                              + "        name: k\n        force: notabool\n")
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).wont_include("syntax-check[unknown-module]")
      violations.select { |v| v.rule_id == "args[module]" }.map(&.line).must_equal([5, 7])
    end

    it "reports only the syntax-check match on a playbook whose module names the controller cannot resolve" do
      # Upstream: the unresolvable `krikri_ok` fails ansible's playbook
      # syntax check (syntax-check[unknown-module]) and no other rule
      # runs on the file - verified against ansible-lint 25.2.1.
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: localhost\n  tasks:\n" \
                        + "    - krikri_ok:\n" \
                           + "    - ansible.builtin.debug:\n        msg: hi\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        violations.map(&.rule_id).must_equal(["syntax-check[unknown-module]"])
      ensure
        File.delete(path)
      end
    end

    it "still reports a playbook whose module names resolve" do
      path = File.tempname("lintspec", ".yml")
      File.write(path, "---\n- hosts: localhost\n  tasks:\n" \
                        + "    - ansible.builtin.ping:\n" \
                           + "    - ansible.builtin.debug:\n        msg: hi\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([path])
        violations.count { |v| v.rule_id == "name[missing]" }.must_equal(2)
      ensure
        File.delete(path)
      end
    end

    it "reports only the syntax-check match on role files a targeted role's syntax check walks" do
      dir = File.tempname("lintrole")
      tasks_dir = File.join(dir, "roles", "myrole", "tasks")
      Dir.mkdir_p(tasks_dir)
      path = File.join(tasks_dir, "main.yml")
      File.write(path, "---\n- krikri_ok:\n- ansible.builtin.debug:\n    msg: hi\n")
      begin
        violations = Runner.new(RuleRegistry.default)
          .run([path], [File.join(dir, "roles", "myrole")])
        violations.map(&.rule_id).must_equal(["syntax-check[unknown-module]"])
        violations.first.path.must_equal(path)
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "keeps reporting role files that no syntax check walks" do
      # A sibling of main.yml loads only if main.yml imports it, so
      # upstream's role syntax check never names it - verified against
      # ansible-lint 25.2.1.
      dir = File.tempname("lintrole")
      tasks_dir = File.join(dir, "roles", "myrole", "tasks")
      Dir.mkdir_p(tasks_dir)
      path = File.join(tasks_dir, "extra.yml")
      File.write(path, "---\n- krikri_ok:\n- ansible.builtin.debug:\n    msg: hi\n")
      begin
        violations = Runner.new(RuleRegistry.default)
          .run([path], [File.join(dir, "roles", "myrole")])
        violations.count { |v| v.rule_id == "name[missing]" }.must_equal(2)
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "keeps reporting an imported task file outside a role" do
      # Upstream's check names the imported file but its failed-file
      # marking misses imported task files outside a role, so the file
      # (and the playbook importing it) keep reporting - verified
      # against ansible-lint 25.2.1.
      dir = File.tempname("lintimp")
      Dir.mkdir(dir)
      Dir.mkdir(File.join(dir, "tasks"))
      path = File.join(dir, "tasks", "bad.yml")
      File.write(path, "---\n- krikri_ok:\n- ansible.builtin.debug:\n    msg: hi\n")
      play = File.join(dir, "site.yml")
      File.write(play, "---\n- hosts: localhost\n  tasks:\n" \
                        + "    - ansible.builtin.import_tasks: tasks/bad.yml\n")
      begin
        violations = Runner.new(RuleRegistry.default).run([play, path], [dir])
        violations.count { |v| v.rule_id == "name[missing]" && v.path == path }
          .must_equal(2)
        violations.any? { |v| v.rule_id == "name[play]" && v.path == play }
          .must_equal(true)
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "reports a play role no search path holds and drops what it loads" do
      # The playbook's own directory is named like the role it lists, so
      # krikri's wider role-file lookup still finds that directory's
      # tasks while ansible's search paths (the playbook's roles/ dir,
      # roles_path, the playbook's dir) hold no `<dir>/kop_probe_role`.
      # ansible aborts the load with "The role 'kop_probe_role' was not
      # found in: ..." at the entry (line 5, column 7 - verified against
      # ansible-lint 25.2.1), which also stops it from walking the
      # playbook's children, so its tasks report nothing.
      dir = PluginSpecHelper.tmp_path("lint_missing_role")
      playbook_dir = File.join(dir, "kop_probe_role")
      FileUtils.mkdir_p(File.join(playbook_dir, "tasks"))
      File.write(File.join(playbook_dir, "tasks", "main.yml"),
        "---\n- ansible.builtin.debug:\n    msg: hi\n")
      path = File.join(playbook_dir, "play.yml")
      File.write(path, "---\n- name: Play\n  hosts: localhost\n  roles:\n" \
                        + "    - role: kop_probe_role\n")
      begin
        violations = Runner.new(RuleRegistry.default).run(Imports.expand([path]), [path])
        violations.size.must_equal(1)
        violation = violations.first
        violation.rule_id.must_equal("syntax-check[specific]")
        violation.path.must_equal(Imports.relative(path))
        violation.line.must_equal(5)
        violation.column.must_equal(7)
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "prefixes a missing play role's search list with the play's collections" do
      # ansible-lint parses this line out of `ansible-playbook
      # --syntax-check`, so it carries ansible-core's own collection
      # prefix - the play's `collections:` names plus "ansible.legacy"
      # ahead of the search roots (live-verified against ansible-lint
      # 25.2.1 + ansible-core 2.21.6).
      dir = PluginSpecHelper.tmp_path("lint_missing_role_collections")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - name: Play
          hosts: localhost
          collections:
            - community.general
          roles:
            - kop_probe_missing_role
        YAML
      begin
        violations = Runner.new(RuleRegistry.default).run(Imports.expand([path]), [path])
        violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
        violations.first.message.must_include(
          "The role 'kop_probe_missing_role' was not found in: community.general:ansible.legacy:")
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "still lints a role a playbook resolves through its roles/ dir" do
      dir = PluginSpecHelper.tmp_path("lint_found_role")
      playbook_dir = File.join(dir, "site")
      role_tasks = File.join(playbook_dir, "roles", "probe_role", "tasks")
      FileUtils.mkdir_p(role_tasks)
      File.write(File.join(role_tasks, "main.yml"),
        "---\n- ansible.builtin.debug:\n    msg: hi\n")
      path = File.join(playbook_dir, "play.yml")
      File.write(path, "---\n- name: Play\n  hosts: localhost\n  roles:\n" \
                        + "    - probe_role\n")
      begin
        violations = Runner.new(RuleRegistry.default).run(Imports.expand([path]), [path])
        violations.map(&.rule_id).must_equal(["name[missing]"])
        violations.first.path.must_equal(Imports.relative(File.join(role_tasks, "main.yml")))
      ensure
        FileUtils.rm_rf(dir)
      end
    end

    it "reports only syntax-check[specific] on a task with no action at all" do
      # ansible's load refuses a task that carries only task keywords
      # ("no module/action detected in task."), and ansible-lint runs no
      # other rule on the file - verified against ansible-lint 25.2.1: an
      # unnamed play around the task reports only syntax-check[specific],
      # at the task mapping's first key (line 5, column 7).
      dir = PluginSpecHelper.tmp_path("lint_syntax_no_action")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          tasks:
            - name: no action at all
              become: true
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      match = violations.first
      {match.line, match.column}.must_equal({5, 7})
      match.message.must_equal("no module/action detected in task.")
    end

    it "reports a second action statement as syntax-check[specific]" do
      # With skip_action_validation every non-attribute key is an action
      # candidate, so two module keys abort the load. ansible-lint 25.2.1
      # reports only "conflicting action statements: <first>, <second>"
      # (task-key order, names as written) and no name[...] or
      # no-changed-when beside it.
      dir = PluginSpecHelper.tmp_path("lint_syntax_conflict")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          tasks:
            - name: two actions
              ansible.builtin.command: echo one
              ansible.builtin.shell: echo two
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      match = violations.first
      {match.line, match.column}.must_equal({5, 7})
      match.message.must_equal("conflicting action statements: " \
                               "ansible.builtin.command, ansible.builtin.shell")
    end

    it "gates a task with no action inside a block's task list" do
      # A `block:` statement itself never reaches ModuleArgsParser, so the
      # block's own keywords are not a failure; its nested tasks are
      # parsed like any other and the one without an action fails the
      # check (ansible-lint 25.2.1 reports only syntax-check[specific]).
      dir = PluginSpecHelper.tmp_path("lint_syntax_block_child")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          tasks:
            - name: A block with a bad child
              block:
                - name: child without action
                  when: true
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      match = violations.first
      {match.line, match.column}.must_equal({6, 11})
      match.message.must_equal("no module/action detected in task.")
    end

    it "reports a non-string action value the way ModuleArgsParser does" do
      # `sudo:` is no Task attribute, so ansible takes it as the action
      # and refuses its bool value before it reaches the `command:` key:
      # ansible-lint 25.2.1 reports the type error, not a conflict pair.
      dir = PluginSpecHelper.tmp_path("lint_syntax_type")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          tasks:
            - name: legacy key
              sudo: true
              ansible.builtin.command: echo hi
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      violations.first.message.must_equal(
        "unexpected parameter type in action: <class 'bool'>")
    end

    it "reports a null action: directive value as a type error" do
      # _normalize_old_style_args takes only a string or a mapping, so a
      # null directive value is refused as NoneType (ansible-lint
      # 25.2.1) - unlike a module key's null value, which stands for a
      # module taking no params and does not fail the load.
      dir = PluginSpecHelper.tmp_path("lint_syntax_directive_null")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          tasks:
            - name: null action
              action:
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      match = violations.first
      {match.line, match.column}.must_equal({5, 7})
      match.message.must_equal(
        "unexpected parameter type in action: <class 'NoneType'>")
    end

    it "reports the handler list's failure before the task list's" do
      # Base.load_data walks a play's lists by FieldAttribute priority;
      # handlers, pre_tasks, post_tasks and tasks all share one priority,
      # so class order decides and handlers load first. The first failure
      # the load hits is therefore the handler's (verified against
      # ansible-lint 25.2.1), not the task's.
      dir = PluginSpecHelper.tmp_path("lint_syntax_handler_first")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          handlers:
            - name: broken handler
              become: true
          tasks:
            - name: two actions
              ansible.builtin.command: echo one
              ansible.builtin.shell: echo two
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["syntax-check[specific]"])
      match = violations.first
      {match.line, match.column}.must_equal({5, 7})
      match.message.must_equal("no module/action detected in task.")
    end

    it "does not gate a task whose action: directive names its module" do
      # An `action:` directive is a task attribute to ModuleArgsParser and
      # is normalized into the action itself, so the task parses: upstream
      # keeps reporting the ordinary rules (verified against ansible-lint
      # 25.2.1).
      dir = PluginSpecHelper.tmp_path("lint_syntax_action_directive")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          tasks:
            - name: old style action
              action: ping
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).wont_include("syntax-check[specific]")
      violations.any? { |v| v.rule_id == "name[play]" }.must_equal(true)
    end

    it "keeps the action shapes ModuleArgsParser accepts permissive" do
      # A module key may be left null (a module taking no params), and
      # PyYAML's bool resolver spells whole words only, so a bare `y` is a
      # string: neither fails the load (verified against ansible-lint
      # 25.2.1, which reports the ordinary rules instead).
      dir = PluginSpecHelper.tmp_path("lint_syntax_accepted_shapes")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - hosts: localhost
          tasks:
            - name: no params
              ansible.builtin.ping:
            - name: bare y
              ansible.builtin.command: y
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).wont_include("syntax-check[specific]")
    end

    it "reports internal-error at line 1 and gates a playbook whose vars_files cannot be read" do
      # `vars_files: ['.']` resolves to the playbook's own directory, so
      # get_vars' read raises IsADirectoryError and `ansible-playbook
      # --syntax-check` exits 4 with an "An error occurred while trying to
      # read the file ..." message that carries no Origin line. No
      # OUTPUT_PATTERNS entry matches it, so ansible-lint 25.2.1 reports
      # its catch-all internal-error at the file's first line with no
      # column and runs nothing else on the file - not the name[missing]
      # or no-changed-when the command task below would otherwise get.
      dir = PluginSpecHelper.tmp_path("lint_internal_error")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - name: Internal error play
          hosts: localhost
          connection: local
          gather_facts: false
          vars_files:
            - .
          tasks:
            - ansible.builtin.command: /bin/true
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).must_equal(["internal-error"])
      match = violations.first
      {match.line, match.column}.must_equal({1, 0})
      match.level.must_equal("warning")
      match.warning?.must_equal(false)
      match.message.must_equal("An error occurred while trying to read the file " \
                               "'#{File.expand_path(dir)}': [Errno 21] Is a directory: " \
                               "'#{File.expand_path(dir)}'")
    end

    it "keeps linting a playbook whose vars_files loads, is missing or is templated" do
      # Only a vars_files path the loader FINDS but cannot read falls
      # through to internal-error: a readable file loads, a missing one
      # raises AnsibleFileNotFound ("Unable to retrieve file contents",
      # which upstream's missing-file pattern does match) and a templated
      # entry cannot be resolved statically at all.
      dir = PluginSpecHelper.tmp_path("lint_vars_files_readable")
      FileUtils.mkdir_p(File.join(dir, "vars"))
      File.write(File.join(dir, "vars", "probe.yml"), "---\nprobe: one\n")
      path = File.join(dir, "play.yml")
      File.write(path, <<-YAML)
        ---
        - name: Play
          hosts: localhost
          vars_files:
            - probe.yml
            - missing.yml
            - "{{ lookup('env', 'PROBE') }}"
            - [ fallback.yml, probe.yml ]
          tasks:
            - ansible.builtin.command: /bin/true
        YAML
      violations = Runner.new(RuleRegistry.default).run([path])
      violations.map(&.rule_id).wont_include("internal-error")
      violations.any? { |v| v.rule_id == "no-changed-when" }.must_equal(true)
    end

    it "registers the internal-error catch-all for --list-rules and the min profile" do
      # The runner's syntax-check gate reports the match, but the rule
      # still has to be registered for --list-rules and the profile/skip
      # lookups.
      rule = RuleRegistry.default.find("internal-error")
      raise "internal-error is not registered" unless rule
      rule.severity.must_equal(Severity::VERY_HIGH)
      rule.tags.must_equal(["core"])
      Profile.of("internal-error").must_equal("min")
    end
  end

  describe "Runner against a collection krikri's tables do not know" do
    # The unknown-module rule answers from krikri's OWN baked tables now
    # (a captured collection's file tree), never from an installed
    # collections tree - so a collection the capture never saw stays
    # UNDECIDED (permissive) however the collection env is pointed, and no
    # syntax-check gate fires on it. serial! because the spec pokes ENV.
    serial!

    it "stays permissive for a name outside the captured tables, whatever the collection env says" do
      dir = PluginSpecHelper.tmp_path("lint_uncaptured_collection")
      later = File.join(dir, "later")
      FileUtils.mkdir_p(File.join(dir, "first", "ansible_collections", "testns", "dup"))
      FileUtils.mkdir_p(File.join(later, "ansible_collections", "testns", "dup", "plugins", "modules"))
      File.write(File.join(later, "ansible_collections", "testns", "dup", "plugins", "modules", "shadowed.py"),
        "# fixture module\n")
      path = File.join(dir, "play.yml")
      File.write(path, "---\n- hosts: all\n  tasks:\n" \
                        + "    - testns.dup.shadowed:\n" \
                           + "    - ansible.builtin.debug:\n        msg: hi\n")
      begin
        plain = Runner.new(RuleRegistry.default).run([path]).map(&.rule_id)

        ENV["ANSIBLE_COLLECTIONS_PATH"] = "#{File.join(dir, "first")}:#{later}"
        Krikri::CollectionIndex.reset!
        with_env = Runner.new(RuleRegistry.default).run([path]).map(&.rule_id)

        with_env.must_equal(plain)
        # Undecided means no syntax-check gate: the ordinary rules keep
        # running (the unnamed tasks get name[missing]).
        plain.wont_include("syntax-check[unknown-module]")
        plain.count { |id| id == "name[missing]" }.must_equal(2)
      ensure
        ENV.delete("ANSIBLE_COLLECTIONS_PATH")
        Krikri::CollectionIndex.reset!
      end
    end
  end
end
