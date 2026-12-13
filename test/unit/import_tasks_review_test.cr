require "../minitest_helper"
require "file_utils"
require "../../src/krikri/playbook_parser"

# Regression coverage for the import_tasks review in issue #2594. Each
# expectation below was live-verified against ansible-core 2.21.6; the
# byte-for-byte transcripts live in test/fixtures/divergence/2594-*.
private def import_review_root(name : String) : String
  root = PluginSpecHelper.tmp_path(name)
  FileUtils.rm_rf(root) if Dir.exists?(root)
  Dir.mkdir_p(root)
  root
end

private def parse_import_review(root : String, playbook_yaml : String) : Krikri::Playbook
  # The parse itself works from the string, but origin-labeled errors read
  # the playbook file for their excerpt - so it has to exist on disk.
  path = File.join(root, "site.yml")
  File.write(path, playbook_yaml)
  Krikri::PlaybookParser.parse_string(playbook_yaml, path)
end

describe Krikri::PlaybookParser do
  describe "import_tasks coverage review" do
    it "refuses loop: on import_tasks like ansible-core" do
      root = import_review_root("import_review_loop_spec")
      File.write(File.join(root, "common.yml"), "- debug: {msg: first}\n")

      ex = assert_raises(Krikri::StaticImportLoopError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
                loop: [1, 2]
          YAML
      end

      ex.message.must_equal("You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.")
      ex.render.must_include("Origin: #{File.join(root, "site.yml")}:4:7")
      ex.render.must_include("^ column 7")
    end

    it "refuses every registered with_*: loop form on import_tasks" do
      root = import_review_root("import_review_with_loop_spec")
      File.write(File.join(root, "common.yml"), "- debug: {msg: first}\n")

      ex = assert_raises(Krikri::StaticImportLoopError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
                with_items: [1]
          YAML
      end

      ex.message.must_include("You cannot use loops on 'import_tasks' statements.")
    end

    it "refuses a with_*: loop keyword with no value at the statement (rc=1 class)" do
      root = import_review_root("import_review_null_loop_spec")
      File.write(File.join(root, "common.yml"), "- debug: {msg: first}\n")

      ex = assert_raises(Krikri::StaticImportLoopPreprocessError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
                with_items:
          YAML
      end

      ex.render.must_include("you must specify a value when using with_items")
      ex.render.must_include("Origin: #{File.join(root, "site.yml")}:4:7")
    end

    it "refuses a second loop keyword like real's duplicate-loop check" do
      root = import_review_root("import_review_duplicate_loop_spec")
      File.write(File.join(root, "common.yml"), "- debug: {msg: first}\n")

      ex = assert_raises(Krikri::StaticImportLoopPreprocessError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
                loop: [1]
                with_items: [2]
          YAML
      end

      ex.render.must_include("duplicate loop in task: items")
    end

    it "refuses an unregistered with_*: as an invalid TaskInclude attribute" do
      root = import_review_root("import_review_with_unknown_spec")
      File.write(File.join(root, "common.yml"), "- debug: {msg: first}\n")

      ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
                with_foo: [1]
          YAML
      end

      ex.key.must_equal("with_foo")
      ex.kind.must_equal("TaskInclude")
      render = ex.render || ""
      render.must_include("'with_foo' is not a valid attribute for a TaskInclude")
      render.must_include("Origin: #{File.join(root, "site.yml")}:5:7")
    end

    it "refuses a truthy non-list imported file with real's parser error" do
      root = import_review_root("import_review_not_list_spec")
      File.write(File.join(root, "common.yml"), "name: first\ndebug:\n  msg: first\n")

      ex = assert_raises(Krikri::ImportedTasksNotListError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
          YAML
      end

      path = File.join(root, "common.yml")
      ex.message.must_equal("included task files must contain a list of tasks")
      ex.render.must_equal(
        "[ERROR]: included task files must contain a list of tasks\n" \
        "Origin: #{path}:1:1\n\n" \
        "1 name: first\n" \
        "  ^ column 1\n\n")
    end

    it "refuses a non-mapping entry in an imported list like ansible's malformed block" do
      root = import_review_root("import_review_malformed_list_spec")
      File.write(File.join(root, "common.yml"), "- 1\n- 2\n")

      ex = assert_raises(Krikri::MalformedImportedTasksError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
          YAML
      end

      ex.message.must_equal(
        "A malformed block was encountered while loading block: " \
        "The ds ([1, 2]) should be a dict but was a <class 'list'>")
      ex.render.must_equal(
        "[ERROR]: A malformed block was encountered while loading block: " \
        "The ds ([1, 2]) should be a dict but was a <class 'list'>\n" \
        "Origin: <unknown>\n\n[1, 2]\n\n")
    end

    it "labels a malformed block inside an imported block with that block's Origin" do
      root = import_review_root("import_review_malformed_block_spec")
      File.write(File.join(root, "common.yml"), "- block:\n    - 1\n")

      ex = assert_raises(Krikri::MalformedImportedTasksError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
          YAML
      end

      path = File.join(root, "common.yml")
      ex.message.must_include("The ds ([1]) should be a dict but was a " \
                              "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>")
      ex.render.must_include("Origin: #{path}:1:3")
      ex.render.must_include("^ column 3")
    end

    it "raises the whole-run YAML parser refusal for an invalid imported file" do
      root = import_review_root("import_review_yaml_syntax_spec")
      File.write(File.join(root, "common.yml"), "- name: [unclosed\n")

      ex = assert_raises(Krikri::YamlSyntaxError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: common.yml
          YAML
      end

      ex.path.must_equal(File.join(root, "common.yml"))
    end

    it "keeps a child task's own vars: above the import line's vars:" do
      root = import_review_root("import_review_vars_precedence_spec")
      File.write(File.join(root, "common.yml"), <<-YAML)
        - name: child
          debug: {msg: child}
          vars:
            v: child
        - name: inherited
          set_fact: {y: "{{ v }}"}
        YAML

      playbook = parse_import_review(root, <<-YAML)
        - hosts: all
          gather_facts: false
          vars:
            v: play
          tasks:
            - import_tasks: common.yml
              vars:
                v: import
        YAML

      tasks = playbook.plays[0].tasks
      tasks.map(&.name).must_equal(["child", "inherited"])
      tasks[0].vars["v"].must_equal(JSON::Any.new("child"))
      tasks[1].vars["v"].must_equal(JSON::Any.new("import"))
    end

    it "lets a block's vars: reach an import path nested inside it" do
      root = import_review_root("import_review_block_vars_path_spec")
      File.write(File.join(root, "block.yml"), "- name: from block\n  debug: {msg: block}\n")

      playbook = parse_import_review(root, <<-YAML)
        - hosts: all
          gather_facts: false
          vars:
            f: play
          tasks:
            - block:
                - import_tasks: "{{ f }}.yml"
              vars:
                f: block
        YAML

      tasks = playbook.plays[0].tasks
      tasks.size.must_equal(1)
      tasks[0].block_tasks.try(&.map(&.name)).must_equal(["from block"])
    end

    it "lets an outer import statement's vars: reach a nested import path" do
      root = import_review_root("import_review_nested_vars_path_spec")
      File.write(File.join(root, "nested.yml"), "- name: from nested\n  debug: {msg: nested}\n")
      File.write(File.join(root, "outer.yml"), "- import_tasks: \"{{ f }}.yml\"\n")

      playbook = parse_import_review(root, <<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - import_tasks: outer.yml
              vars:
                f: nested
        YAML

      playbook.plays[0].tasks.map(&.name).must_equal(["from nested"])
    end

    it "resolves import paths from play vars, vars_files, playbook_dir and its own vars:" do
      root = import_review_root("import_review_parse_vars_spec")
      File.write(File.join(root, "vars.yml"), "g: second\n")
      File.write(File.join(root, "common.yml"), "- name: common\n  debug: {msg: common}\n")
      File.write(File.join(root, "second.yml"), "- name: second\n  debug: {msg: second}\n")
      File.write(File.join(root, "third.yml"), "- name: third\n  debug: {msg: third}\n")
      File.write(File.join(root, "own.yml"), "- name: own\n  debug: {msg: own}\n")

      playbook = parse_import_review(root, <<-YAML)
        - hosts: all
          gather_facts: false
          vars:
            f: common
          vars_files: [vars.yml]
          tasks:
            - import_tasks: "{{ f }}.yml"
            - import_tasks: "{{ g }}.yml"
            - import_tasks: "{{ playbook_dir }}/third.yml"
            - import_tasks: "{{ f }}.yml"
              vars:
                f: own
        YAML

      playbook.plays[0].tasks.map(&.name).must_equal(["common", "second", "third", "own"])
    end

    it "resolves a role's import path from the play's vars" do
      root = import_review_root("import_review_role_play_vars_spec")
      tasks_dir = File.join(root, "roles", "r", "tasks")
      Dir.mkdir_p(tasks_dir)
      File.write(File.join(tasks_dir, "main.yml"), "- import_tasks: \"{{ f }}.yml\"\n")
      File.write(File.join(tasks_dir, "other.yml"), "- name: role play var\n  debug: {msg: other}\n")

      playbook = parse_import_review(root, <<-YAML)
        - hosts: all
          gather_facts: false
          vars:
            f: other
          roles: [r]
        YAML

      playbook.plays[0].tasks.map(&.name).must_equal(["role play var"])
    end

    it "raises a parser refusal when the imported target is an unreadable directory" do
      root = import_review_root("import_review_unreadable_spec")
      Dir.mkdir_p(File.join(root, "sub"))

      ex = assert_raises(Krikri::StaticImportUnreadableFileError) do
        parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            tasks:
              - import_tasks: sub
          YAML
      end

      path = File.join(root, "sub")
      ex.render.must_equal(
        "[ERROR]: An error occurred while trying to read the file '#{path}': " \
        "[Errno 21] Is a directory: '#{path}'\n")
    end
  end

  # RunOptions.extra_vars is process-wide; serial! keeps this test from
  # racing any other test that reads or writes it.
  describe "import_tasks parse-time extra vars" do
    serial!

    it "applies -e/--extra-vars above play vars in an import path" do
      root = import_review_root("import_review_extra_vars_spec")
      File.write(File.join(root, "play.yml"), "- name: play file\n  debug: {msg: play}\n")
      File.write(File.join(root, "extra.yml"), "- name: extra file\n  debug: {msg: extra}\n")

      previous = Krikri::RunOptions.extra_vars
      begin
        Krikri::RunOptions.extra_vars = {"f" => JSON::Any.new("extra")}
        playbook = parse_import_review(root, <<-YAML)
          - hosts: all
            gather_facts: false
            vars:
              f: play
            tasks:
              - import_tasks: "{{ f }}.yml"
          YAML
        playbook.plays[0].tasks.map(&.name).must_equal(["extra file"])
      ensure
        Krikri::RunOptions.extra_vars = previous
      end
    end
  end
end
