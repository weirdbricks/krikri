require "../minitest_helper"
require "file_utils"
require "../../src/krikri/role_loader"
require "../../src/krikri/tag_filter"

private def roles_root : String
  PluginSpecHelper.tmp_path("role_loader_spec")
end

private def write(path : String, content : String)
  Dir.mkdir_p(File.dirname(path))
  File.write(path, content)
end

private def build_role(name : String, root : String = roles_root, & : RoleBuilder ->)
  role_dir = File.join(root, "roles", name)
  Dir.mkdir_p(role_dir)
  yield RoleBuilder.new(role_dir)
end

private class RoleBuilder
  getter role_dir : String

  def initialize(@role_dir : String)
  end

  def tasks(content : String)
    write(File.join(@role_dir, "tasks", "main.yml"), content)
  end

  def handlers(content : String)
    write(File.join(@role_dir, "handlers", "main.yml"), content)
  end

  def defaults(content : String)
    write(File.join(@role_dir, "defaults", "main.yml"), content)
  end

  def vars(content : String)
    write(File.join(@role_dir, "vars", "main.yml"), content)
  end

  def meta(content : String)
    write(File.join(@role_dir, "meta", "main.yml"), content)
  end

  def file(name : String, content : String)
    write(File.join(@role_dir, "files", name), content)
  end

  def template_dir
    Dir.mkdir_p(File.join(@role_dir, "templates"))
  end
end

private def roles_yaml(source : String) : Array(YAML::Any)
  YAML.parse(source).as_a
end

private def fresh_play : Krikri::Play
  Krikri::Play.new("test play", "all")
end

describe Krikri::RoleLoader do
  serial! # mutates process-global state (ENV / engine settings)

  before_each do
    FileUtils.rm_rf(roles_root) if Dir.exists?(roles_root)
    Dir.mkdir_p(roles_root)
  end

  it "loads tasks/main.yml for a bare role name" do
    build_role("simple") { |role| role.tasks(<<-YAML) }
      - name: hello
        ansible.builtin.debug:
          msg: hi
      YAML

    tasks, handlers = Krikri::RoleLoader.load_roles(roles_yaml("- simple"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["hello"])
    handlers.must_be_empty
  end

  it "loads handlers/main.yml alongside tasks" do
    build_role("with_handler") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.handlers(<<-YAML)
        - name: restart thing
          ansible.builtin.debug:
            msg: restarted
        YAML
    end

    _, handlers = Krikri::RoleLoader.load_roles(roles_yaml("- with_handler"), fresh_play, roles_root)

    handlers.map(&.name).must_equal(["restart thing"])
  end

  it "sets role_defaults from defaults/main.yml on every task" do
    build_role("defaulted") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.defaults("port: 8080\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- defaulted"), fresh_play, roles_root)

    tasks[0].role_defaults.as(Hash(String, JSON::Any))["port"].as_i.must_equal(8080)
  end

  it "loads a defaults/main.yml dict keyed by a bare YAML boolean without crashing (Ansible/Jinja2 idiom: dict[some_bool])" do
    build_role("bool_keyed") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.defaults(<<-YAML)
        my_dict:
          true: "when true"
          false: "when false"
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- bool_keyed"), fresh_play, roles_root)

    defaults = tasks[0].role_defaults.as(Hash(String, JSON::Any))
    inner = defaults["my_dict"].as_h
    # A YAML boolean key keeps its Python type through the engine as its key
    # marker (the same encoding dict2items/dumps decode), so the stored key
    # is the marked form rather than the text "true" (issue #2801).
    truthy = KrikriJinja.dict_key(KrikriJinja.from_json_any(JSON.parse("true")))
    falsy = KrikriJinja.dict_key(KrikriJinja.from_json_any(JSON.parse("false")))
    inner[truthy].as_s.must_equal("when true")
    inner[falsy].as_s.must_equal("when false")
  end

  it "sets role_vars from vars/main.yml, and invocation vars win over it" do
    build_role("varred") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.vars("env: from-vars-file\nregion: us-east\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(
      roles_yaml("- role: varred\n  vars:\n    env: from-invocation\n"),
      fresh_play,
      roles_root
    )

    role_vars = tasks[0].role_vars.as(Hash(String, JSON::Any))
    role_vars["env"].as_s.must_equal("from-invocation")
    role_vars["region"].as_s.must_equal("us-east")
  end

  it "treats inline keys on a role entry as vars too (besides role/name/vars/tags)" do
    build_role("inline_vars") { |role| role.tasks(<<-YAML) }
      - name: t
        ansible.builtin.debug:
          msg: hi
      YAML

    tasks, _ = Krikri::RoleLoader.load_roles(
      roles_yaml("- role: inline_vars\n  port: 9090\n"),
      fresh_play,
      roles_root
    )

    tasks[0].role_vars.as(Hash(String, JSON::Any))["port"].as_i.must_equal(9090)
  end

  it "sets role_files_dir/role_templates_dir only when those directories exist" do
    build_role("with_files") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.file("hello.txt", "hi\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- with_files"), fresh_play, roles_root)

    tasks[0].role_files_dir.must_equal(File.join(roles_root, "roles", "with_files", "files"))
    tasks[0].role_templates_dir.must_be_nil
  end

  it "sets role_path (and the derived role_files_dir/role_templates_dir/role_vars_dir) to an ABSOLUTE path even when playbook_dir is given as relative" do
    # Real bug found benchmarking linux-system-roles.timesync (round
    # 158): resolve_role_dir's own search dirs can be relative (a bare
    # "roles" search root, or a relative ANSIBLE_ROLES_PATH entry), and
    # that relative-ness leaked straight into task.role_path - but
    # Ansible's own role_path magic var is documented as always
    # absolute. The role's own `paths: ["{{ role_path }}/vars"]`
    # first_found idiom (a Ansible convention, since role_path is
    # supposed to always be absolute already) relies on
    # resolve_first_found_root's `return path if path.starts_with?("/")`
    # early return - with a relative role_path, that never fired, so it
    # went on to prepend role_path a SECOND time on top of the already-
    # role_path-prefixed string Jinja had just substituted, producing a
    # doubled, nonexistent path - every first_found candidate "not
    # found", silently resolving to "undefined" instead of the real
    # vars file. Only reproduced against a genuinely relative
    # playbook_dir (a real remote-host benchmark run's own working
    # directory setup) - this spec's own roles_root fixture is already
    # absolute, which is exactly why this class of bug survived
    # undetected here until now.
    build_role("with_files") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
      role.file("hello.txt", "hi\n")
    end

    relative_dir = Path.new(roles_root).relative_to(Dir.current).to_s
    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- with_files"), fresh_play, relative_dir)

    role_path = (tasks[0].role_path || raise "unexpected nil")
    expect(str_starts_with?(role_path, "/")).must_equal(true)
    role_path.must_equal(File.join(roles_root, "roles", "with_files"))
    expect(str_starts_with?((tasks[0].role_files_dir || raise "unexpected nil"), "/")).must_equal(true)
  end

  it "resolves role_path inside an import_tasks: path (known at parse time, not just execution time)" do
    # Real bug found benchmarking infOpen.openjdk-jre's own
    # `import_tasks: "{{ role_path }}/tasks/manage_variables.yml"` - a
    # real, if unusual, pattern for a role to make its own static-import
    # target independent of wherever it's vendored under. known_vars
    # (what a static import's own path template may reference, per
    # try_parse_import_tasks in playbook_parser.cr) never included
    # role_path at all, even though it's just this role's own directory
    # and trivially known as soon as parsing begins - ansible-core
    # resolves it immediately. Without it, this raised
    # StaticImportUndefinedError ("'role_path' is undefined") and
    # refused to even start the whole play.
    build_role("with_role_path_import") do |role|
      role.tasks(<<-YAML)
        - import_tasks: "{{ role_path }}/tasks/other.yml"
        YAML
      write(File.join(role.role_dir, "tasks", "other.yml"), <<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- with_role_path_import"), fresh_play, roles_root)

    tasks.map(&.name).must_include("t")
  end

  it "resolves a nested role include's `..` source from the top of the tasks tree, the path real prints" do
    # Issue #2334 (ansible-lockdown.rhel9_stig): the role's own
    # tasks/main.yml -> tasks/Cat2/main.yml -> tasks/Cat2/RHEL-09-411xxx.yml
    # chain ends in an include_tasks: whose `file: ../parse_etc_passwd.yml`
    # climbs out of Cat2/. Real prints the collapsed
    # `included: <role>/tasks/parse_etc_passwd.yml` because its raw
    # candidate is anchored at the top of the role's tasks/ tree, and only
    # a candidate that does not exist falls through to an unfrackpath'd
    # (abspath) one; joining the ascent onto the including file's own
    # directory printed `<role>/tasks/Cat2/../parse_etc_passwd.yml`
    # instead.
    build_role("stig_tasks") do |role|
      role.tasks(<<-YAML)
        - name: PRELIM | Run Cat 2 tasks
          ansible.builtin.import_tasks: Cat2/main.yml
        YAML
      write(File.join(role.role_dir, "tasks", "Cat2", "main.yml"), <<-YAML)
        - name: Run Cat 2 STIG 411xxx User - Account tasks
          ansible.builtin.import_tasks: RHEL-09-411xxx.yml
        YAML
      write(File.join(role.role_dir, "tasks", "Cat2", "RHEL-09-411xxx.yml"), <<-YAML)
        - name: Re-parse passwd file
          ansible.builtin.include_tasks:
            file: ../parse_etc_passwd.yml
        YAML
      write(File.join(role.role_dir, "tasks", "parse_etc_passwd.yml"), <<-YAML)
        - name: PRELIM | Parse /etc/passwd
          ansible.builtin.debug:
            msg: parsed
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- stig_tasks"), fresh_play, roles_root)
    reparse = tasks.find(&.name.==("Re-parse passwd file")) || raise "nested include task was not parsed"
    # The include's own directory is the Cat2 file it was written in - that
    # is what makes the ascent collapse instead of being joined onto it.
    reparse.include_file.must_equal("../parse_etc_passwd.yml")
    reparse.include_file_dir.must_equal(File.join(roles_root, "roles", "stig_tasks", "tasks", "Cat2"))
    resolved = Krikri::PlaybookParser.resolve_include_path(reparse.include_file.as(String), reparse.include_file_dir.as(String))
    resolved.must_equal(File.join(roles_root, "roles", "stig_tasks", "tasks", "parse_etc_passwd.yml"))
  end

  it "runs meta/main.yml dependencies before the role's own tasks" do
    build_role("base") { |role| role.tasks(<<-YAML) }
      - name: base task
        ansible.builtin.debug:
          msg: base
      YAML

    build_role("dependent") do |role|
      role.tasks(<<-YAML)
        - name: dependent task
          ansible.builtin.debug:
            msg: dependent
        YAML
      role.meta("dependencies:\n  - base\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dependent"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["base task", "dependent task"])
  end

  # Real bug found benchmarking abims_sbr.sequenceserver (issue #391): its
  # meta/main.yml writes every dependency as `- role: nginxinc.nginx, tags: never`
  # - the scalar tag form. Only the list form (`tags: [never]`) was read, so
  # the `never` was silently dropped and the dependency roles' whole task
  # trees RAN on a plain no-`--tags` invocation, where real Ansible skips
  # them entirely (tag-excluded tasks print nothing at all - no banners,
  # no skipping lines - so the output diverged from the first dependency
  # task header onward).
  it "applies a meta dependency's SCALAR tags: to the dependency's tasks" do
    build_role("base") { |role| role.tasks(<<-YAML) }
      - name: base task
        ansible.builtin.debug:
          msg: base
      YAML

    build_role("dependent") do |role|
      role.tasks(<<-YAML)
        - name: dependent task
          ansible.builtin.debug:
            msg: dependent
        YAML
      role.meta("dependencies:\n  - role: base\n    tags: never\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dependent"), fresh_play, roles_root)

    base_task = tasks.first
    base_task.name.must_equal("base task")
    base_task.tags.must_include("never")

    # The tag is not decorative: on an ordinary no-`--tags` run the
    # dependency's task tree is filtered out entirely (exactly what real
    # Ansible does with a `tags: never` role dependency), while an
    # explicit `--tags never` asks for it and runs it.
    kept = Krikri::TagFilter.apply(tasks, [] of String, [] of String)
    kept.map(&.name).must_equal(["dependent task"])

    asked = Krikri::TagFilter.apply(tasks, ["never"], [] of String)
    # The untagged parent task stays out under --tags never - real Ansible
    # (live-verified) runs ONLY the never-tagged dependency task there.
    asked.map(&.name).must_equal(["base task"])
  end

  it "applies a play roles: entry's SCALAR tags: to the role's tasks" do
    build_role("tagged_role") do |role|
      role.tasks(<<-YAML)
        - name: tagged role task
          ansible.builtin.debug:
            msg: hi
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- role: tagged_role\n  tags: mytag\n"), fresh_play, roles_root)

    tasks.first.tags.must_include("mytag")
    kept = Krikri::TagFilter.apply(tasks, ["mytag"], [] of String)
    kept.map(&.name).must_equal(["tagged role task"])
  end

  # A bare `when:` on a roles: entry is YAML null, which ansible treats as
  # the keyword being absent (verified against ansible-playbook 2.19) -
  # the role's tasks must stay ungated rather than inherit an empty
  # condition the evaluator fails on (issue #1204).
  it "leaves a role's tasks ungated when the roles: entry has a bare when:" do
    build_role("null_gated") do |role|
      role.tasks(<<-YAML)
        - name: ungated task
          ansible.builtin.debug:
            msg: hi
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- role: null_gated\n  when:\n"), fresh_play, roles_root)

    tasks.first.when_condition.must_be_nil
    tasks.first.when_condition_list.must_be_nil
  end

  it "puts a dependency's when: ahead of a dependency task's own multi-item when: list" do
    build_role("guarded_dep") { |role| role.tasks(<<-YAML) }
      - name: probe
        ansible.builtin.debug:
          msg: nope
        when:
          - first_item
          - pkg.rc != 0
      YAML

    build_role("guarded_top") do |role|
      role.tasks("- ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - { role: guarded_dep, when: dep_gate }\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- guarded_top"), fresh_play, roles_root)

    tasks.first.when_condition_list.must_equal(["dep_gate", "first_item", "pkg.rc != 0"])
  end

  # Real ansible tags each item of a role entry's `when:` list with its own
  # scalar token (past the `- `), not with the sequence's dash; a fact read
  # while that clause evaluates deprecates at that item's column (verified
  # live against ansible-core 2.21.6, issue #3008).
  it "points each item of a list-form dependency when: at its own scalar token" do
    build_role("list_guarded_dep") { |role| role.tasks(<<-YAML) }
      - name: probe
        ansible.builtin.debug:
          msg: nope
      YAML

    build_role("list_guarded_top") do |role|
      role.tasks("- ansible.builtin.debug:\n    msg: top\n")
      role.meta(<<-YAML)
        dependencies:
          - role: list_guarded_dep
            when:
              - ansible_distribution_major_version|int <= 7
              - dep_second
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- list_guarded_top"), fresh_play, roles_root)

    tasks.first.when_condition_list.must_equal(
      ["ansible_distribution_major_version|int <= 7", "dep_second"])
    origins = tasks.first.role_when_origins || raise "expected role_when_origins"
    meta = File.expand_path(File.join(roles_root, "roles", "list_guarded_top", "meta", "main.yml"))
    origins["ansible_distribution_major_version|int <= 7"].must_equal({meta, 4, 9})
    origins["dep_second"].must_equal({meta, 5, 9})
  end

  # Real bug found benchmarking andrewrothstein.github-release (0.9.622):
  # `src:` is Ansible's own `RoleRequirement` key, used both for a
  # `requirements.yml` entry AND for a role's `meta/main.yml` dependency
  # (`- src: some.role, version: v1.0.0` - the galaxy-requirements
  # convention, copied verbatim into many real published roles' own meta
  # dependencies). Only "role"/"name" were recognized as the dependency's
  # name key - a `src:`-keyed dependency raised "Role entry missing
  # 'role' or 'name'" and aborted parsing the WHOLE PLAYBOOK (not just
  # that one dependency), even though Ansible resolves and installs
  # it completely normally.
  it "resolves a meta dependency written with 'src:' (Ansible's own RoleRequirement key), not just 'role:'/'name:'" do
    build_role("base") { |role| role.tasks(<<-YAML) }
      - name: base task
        ansible.builtin.debug:
          msg: base
      YAML

    build_role("dependent") do |role|
      role.tasks(<<-YAML)
        - name: dependent task
          ansible.builtin.debug:
            msg: dependent
        YAML
      role.meta("dependencies:\n  - src: base\n    version: v1.0.0\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dependent"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["base task", "dependent task"])
  end

  it "keeps a meta dependency's defaults in scope for the role that declares it" do
    # Ansible loads a dependency first and leaves its defaults
    # visible to the dependent role - the shape buluma.phpmyadmin uses
    # to read `mysql_root_password` out of its buluma.mysql dependency.
    # Previously a dependency's defaults were used for that dependency's
    # own tasks and then discarded.
    build_role("dep_defaults_base") do |role|
      role.tasks("- name: base task\n  ansible.builtin.debug:\n    msg: base\n")
      role.defaults("mysql_root_password: s3Cur31t4.\n")
    end

    build_role("dep_defaults_user") do |role|
      role.tasks("- name: user task\n  ansible.builtin.debug:\n    msg: user\n")
      role.defaults("pma_password: \"{{ mysql_root_password }}\"\n")
      role.meta("dependencies:\n  - dep_defaults_base\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dep_defaults_user"), fresh_play, roles_root)

    user_task = tasks.find! { |task| task.name == "user task" }
    (user_task.role_defaults || raise "unexpected nil")["mysql_root_password"].as_s.must_equal("s3Cur31t4.")
  end

  it "lets the declaring role's own defaults win over a dependency's" do
    build_role("dep_defaults_base2") do |role|
      role.tasks("- name: base2 task\n  ansible.builtin.debug:\n    msg: base\n")
      role.defaults("shared_name: from_dependency\n")
    end

    build_role("dep_defaults_user2") do |role|
      role.tasks("- name: user2 task\n  ansible.builtin.debug:\n    msg: user\n")
      role.defaults("shared_name: from_self\n")
      role.meta("dependencies:\n  - dep_defaults_base2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dep_defaults_user2"), fresh_play, roles_root)

    user_task = tasks.find! { |task| task.name == "user2 task" }
    (user_task.role_defaults || raise "unexpected nil")["shared_name"].as_s.must_equal("from_self")
  end

  # Real's dedup decision for a reached-again identical dependency is
  # RUN-time and per host (issue #320) - the loader now loads every
  # occurrence and tags it, leaving the skip to the executor's tally. So
  # a role listed at play level AND pulled in as a dependency contributes
  # its task stream twice at LOAD level (two distinct occurrences), each
  # carrying the same dedup identity under a different occurrence id;
  # the executor then silently skips whichever reach is a re-run after a
  # non-skipped earlier one for that host.
  it "loads a role listed directly and pulled in as a dependency as two tagged occurrences" do
    build_role("shared") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("depends_on_shared") do |role|
      role.tasks(<<-YAML)
        - name: dependent task
          ansible.builtin.debug:
            msg: dependent
        YAML
      role.meta("dependencies:\n  - shared\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- shared\n- depends_on_shared\n"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["shared task", "shared task", "dependent task"])
    # Both occurrences carry the same identity; only the occurrence id
    # distinguishes owner from re-run for the executor.
    tasks[0].role_dedup_key.must_equal(tasks[1].role_dedup_key)
    tasks[0].role_dedup_key.wont_be_nil
    tasks[0].role_occurrence_id.wont_be_nil
    tasks[1].role_occurrence_id.wont_be_nil
    tasks[0].role_occurrence_id.wont_equal(tasks[1].role_occurrence_id)
  end

  # Real divergence found via andrewrothstein.kafka-consumer's dependency
  # graph: it reaches andrewrothstein.unarchive-deps TWICE (once via
  # andrewrothstein.kafka, once via andrewrothstein.openjdk) with two
  # different `version:` pins (v1.0.13 vs v1.0.12). Ansible
  # (ansible-core 2.19.11, probe-verified) deduplicates a dependency only
  # when the WHOLE invocation identity matches - name + version: pin +
  # inline vars - so a shared dependency declared with different
  # params/version runs once per distinct declaration, not once per name.
  # Deduping by bare name silently dropped the second run.
  it "runs a shared dependency twice when the two declarations differ only in version: pin (kafka-consumer shape)" do
    build_role("shared_pin") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("mid_pin1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - role: shared_pin\n    version: v1.0.13\n")
    end

    build_role("mid_pin2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_pin\n    version: v1.0.12\n")
    end

    build_role("top_pin") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_pin1\n  - mid_pin2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_pin"), fresh_play, roles_root)

    tasks.map(&.name).count("shared task").must_equal(2)
  end

  it "runs a shared dependency twice when the two declarations differ only in inline vars" do
    build_role("shared_vars") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("mid_vars1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - role: shared_vars\n    probe_var: alpha\n")
    end

    build_role("mid_vars2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_vars\n    probe_var: beta\n")
    end

    build_role("top_vars") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_vars1\n  - mid_vars2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_vars"), fresh_play, roles_root)

    tasks.map(&.name).count("shared task").must_equal(2)
  end

  # Issue #2944: a dependency's dedup identity is its OWN declared params
  # only - ansible hashes Role#_get_hash_dict -> get_role_params() with no
  # dep chain, which never folds in the declaring role's params. Two
  # parents reached with different params therefore still share one
  # identity for a dependency they declare identically, and real runs it
  # once. The declaring role's params DO reach the dependency's variables
  # (asserted below), they just do not split its identity.
  it "gives a shared dependency one dedup identity when only its parents' params differ" do
    build_role("shared_parentparams") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("mid_pp1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - role: shared_parentparams\n    vars:\n      tag: C\n")
    end

    build_role("mid_pp2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_parentparams\n    vars:\n      tag: C\n")
    end

    build_role("top_pp") do |role|
      role.tasks(<<-YAML)
        - name: top task
          ansible.builtin.debug:
            msg: top
        YAML
      role.meta("dependencies:\n  - role: mid_pp1\n    vars:\n      midvar: uno\n  - role: mid_pp2\n    vars:\n      midvar: dos\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_pp"), fresh_play, roles_root)

    shared_streams = tasks.select(&.name.==("shared task"))
    shared_streams.size.must_equal(2)
    shared_streams[0].role_dedup_key.must_equal(shared_streams[1].role_dedup_key)
    shared_streams[0].role_occurrence_id.wont_equal(shared_streams[1].role_occurrence_id)
    # Variable visibility is the half the identity must not disturb: each
    # occurrence still sees the params of the parent that declared it.
    shared_streams[0].role_vars.as(Hash(String, JSON::Any))["midvar"].as_s.must_equal("uno")
    shared_streams[1].role_vars.as(Hash(String, JSON::Any))["midvar"].as_s.must_equal("dos")
  end

  # Ansible hashes an entry's `vars:` mapping and its top-level role params
  # as separate Role attributes (Role#_get_hash_dict), so a dependency
  # declared with the same values under `vars:` in one parent and as a
  # top-level key in another is two distinct invocations that both run.
  it "runs a shared dependency twice when one declaration uses vars: and the other a top-level param" do
    build_role("shared_varsform") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: "d={{ check_platform_distributions | default('none') }}"
      YAML

    build_role("mid_form1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - role: shared_varsform\n    vars:\n      check_platform_distributions:\n        centos: 6\n")
    end

    build_role("mid_form2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_varsform\n    check_platform_distributions:\n      centos: 6\n")
    end

    build_role("top_form") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_form1\n  - mid_form2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_form"), fresh_play, roles_root)

    shared_streams = tasks.select(&.name.==("shared task"))
    shared_streams.size.must_equal(2)
    shared_streams[0].role_dedup_key.wont_equal(shared_streams[1].role_dedup_key)
  end

  # Issue #2446 (naftulikay.vagrant-base): real turns every non-keyword key
  # of a role entry into a role PARAM and dedupes on the params, so
  # `- src: shared` and `- role: shared` - the same role, one entry
  # spelling the galaxy key - are two distinct invocations that both run.
  it "runs a shared dependency twice when one declaration spells it src: and the other role:" do
    build_role("shared_src") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("mid_src1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - src: shared_src\n")
    end

    build_role("mid_src2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_src\n")
    end

    build_role("top_src") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_src1\n  - mid_src2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_src"), fresh_play, roles_root)

    tasks.map(&.name).count("shared task").must_equal(2)
  end

  # Issue #320: the loader no longer collapses an identical re-declared
  # dependency - both occurrences load (tagged with the same dedup
  # identity, distinct occurrence ids) and the "runs once" outcome is
  # the EXECUTOR's per-host decision (a non-skipped earlier occurrence
  # makes later ones silently skipped). See the integration spec in
  # role_dependency_runtime_dedup_test.cr for the end-to-end behaviour.
  it "loads two identical declarations as two tagged occurrences; dedup is the executor's call" do
    build_role("shared_same") { |role| role.tasks(<<-YAML) }
      - name: shared task
        ansible.builtin.debug:
          msg: shared
      YAML

    build_role("mid_same1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - role: shared_same\n    version: v1.0.13\n")
    end

    build_role("mid_same2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - role: shared_same\n    version: v1.0.13\n")
    end

    build_role("top_same") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_same1\n  - mid_same2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_same"), fresh_play, roles_root)

    tasks.map(&.name).count("shared task").must_equal(2)
    shared_streams = tasks.select(&.name.==("shared task"))
    shared_streams[0].role_dedup_key.must_equal(shared_streams[1].role_dedup_key)
    shared_streams[0].role_occurrence_id.wont_equal(shared_streams[1].role_occurrence_id)
  end

  # Ansible's escape hatch (probe-verified): allow_duplicates: true
  # in the SHARED dependency's own meta/main.yml opts it out of
  # deduplication entirely - even two identical invocations both run.
  it "runs identical declarations twice when the shared dependency's own meta declares allow_duplicates: true" do
    build_role("shared_allow") do |role|
      role.tasks("- name: shared task\n  ansible.builtin.debug:\n    msg: shared\n")
      role.meta("allow_duplicates: true\n")
    end

    build_role("mid_allow1") do |role|
      role.tasks("- name: mid1 task\n  ansible.builtin.debug:\n    msg: mid1\n")
      role.meta("dependencies:\n  - shared_allow\n")
    end

    build_role("mid_allow2") do |role|
      role.tasks("- name: mid2 task\n  ansible.builtin.debug:\n    msg: mid2\n")
      role.meta("dependencies:\n  - shared_allow\n")
    end

    build_role("top_allow") do |role|
      role.tasks("- name: top task\n  ansible.builtin.debug:\n    msg: top\n")
      role.meta("dependencies:\n  - mid_allow1\n  - mid_allow2\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- top_allow"), fresh_play, roles_root)

    tasks.map(&.name).count("shared task").must_equal(2)
  end

  # ansible-core has no meta-dependency cycle check: Role.load loads
  # dependencies eagerly and recursively, and the recursion error aborts
  # the whole run whatever allow_duplicates says (live-verified vs
  # 2.19.11, issue #235: ngotnghet.httpd's meta/main.yml listed itself).
  # Krikri's seen-set dedup used to swallow the cycle as the ordinary
  # already-loaded case and exit 0.
  it "raises Ansible's recursion error for a role whose meta lists itself as a dependency" do
    build_role("self_cycle") do |role|
      role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
      role.meta("dependencies:\n  - self_cycle\n")
    end

    error = assert_raises(Krikri::RoleDependencyCycleError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- self_cycle"), fresh_play, roles_root)
    end
    (error.message || "").must_equal(
      "A recursion loop was detected with the roles specified. Make sure child roles do not have dependencies on parent roles: maximum recursion depth exceeded")
    (error.render || "").includes?("Origin: ").must_equal(true)
    (error.render || "").includes?("self_cycle/meta/main.yml").must_equal(true)
  end

  it "raises Ansible's recursion error for an A->B->A dependency cycle" do
    build_role("cycle_a") do |role|
      role.tasks("- name: a task\n  ansible.builtin.debug:\n    msg: a\n")
      role.meta("dependencies:\n  - cycle_b\n")
    end

    build_role("cycle_b") do |role|
      role.tasks("- name: b task\n  ansible.builtin.debug:\n    msg: b\n")
      role.meta("dependencies:\n  - cycle_a\n")
    end

    error = assert_raises(Krikri::RoleDependencyCycleError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- cycle_a"), fresh_play, roles_root)
    end
    (error.message || "").must_equal(
      "A recursion loop was detected with the roles specified. Make sure child roles do not have dependencies on parent roles: maximum recursion depth exceeded")
    # The Origin belongs to the meta entry that CLOSED the loop - cycle_b
    # re-declaring cycle_a - not to the play-level entry that started it.
    (error.render || "").includes?("cycle_b/meta/main.yml").must_equal(true)
  end

  it "raises with a clear message when the role directory can't be found" do
    # Ansible 2.21.6's message names the full search-path list it looked
    # through (definition.py's "The role '<name>' was not found in:
    # <paths>").
    assert_raises_message(Exception, /The role 'nonexistent' was not found in: #{roles_root}\/roles:/) do
      Krikri::RoleLoader.load_roles(roles_yaml("- nonexistent"), fresh_play, roles_root)
    end
  end

  it "applies the role invocation's tags: to every task the role contributes" do
    build_role("tagged") { |role| role.tasks(<<-YAML) }
      - name: t
        ansible.builtin.debug:
          msg: hi
      YAML

    tasks, _ = Krikri::RoleLoader.load_roles(
      roles_yaml("- role: tagged\n  tags: [deploy]\n"),
      fresh_play,
      roles_root
    )

    tasks[0].tags.must_equal(["deploy"])
  end

  it "resolves a namespace.collection.role FQCN via ANSIBLE_COLLECTIONS_PATH" do
    # Real bug found benchmarking prometheus.prometheus.node_exporter (a
    # Ansible Collection, distinct from a plain Galaxy role install)
    # - resolve_role_dir only ever looked under a playbook's own roles:/
    # directory, so any collection-shipped role failed outright ("Role
    # not found"), entirely missing functionality.
    collections_root = File.join(roles_root, "my_collections")
    role_dir = File.join(collections_root, "ansible_collections", "acme", "widgets", "roles", "installer")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "tasks", "main.yml"), <<-YAML)
      - name: from collection
        ansible.builtin.debug:
          msg: hi
      YAML

    ENV["ANSIBLE_COLLECTIONS_PATH"] = collections_root
    begin
      tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- acme.widgets.installer"), fresh_play, roles_root)
      tasks.map(&.name).must_equal(["from collection"])
    ensure
      ENV.delete("ANSIBLE_COLLECTIONS_PATH")
    end
  end

  it "expands the default '~/.ansible/collections' collection path to the real user home, not cwd-relative literal-~" do
    # Real bug found live-verifying round 24 role 2 (dev-sec.
    # hardening.mysql_hardening FQCN, see KNOWN_MISSING.md 0.9.348):
    # the default `~/.ansible/collections` fallback in
    # collections_paths was using `File.expand_path` which does NOT
    # expand a leading `~` - it treats `~` as a literal directory
    # name and joins it to the CWD, producing `/tmp/~/.ansible/
    # collections` when the binary is run from `/tmp` (or anywhere
    # other than `$HOME`). The collection path lookup silently never
    # found anything there, the FQCN `devsec.hardening.mysql_hardening`
    # fell through to the bare-roles search (also missing), and the
    # whole role failed with a misleading "Role not found: ...
    # (looked under ./roles/... and roles/...)" error that didn't
    # mention collections at all. Same tilde-expansion bug already
    # fixed in plugin_helpers/mysql_connection.cr's
    # resolve_option_file_path (KNOWN_MISSING.md 0.9.346) and in
    # BasePlugin#expand_tilde (used by every plugin's path-type arg);
    # this test pins the role_loader's own copy. (The original repro
    # Dir.cd'd this process to /tmp; that's gone - the suite process's
    # cwd is shared by every concurrent test, and a regression joins `~`
    # to WHATEVER cwd the suite runs from, where the literal-~ path
    # never exists, so the not-found failure is caught either way.)
    #
    # The fix uses System::User.find_by? to find the home dir (not
    # ENV["HOME"], which can be overridden by env stubs or
    # chrooted environments; the passwd-database lookup is the
    # canonical source of truth for the user's actual home). This
    # is why the test uses a REAL collection under a REAL home
    # directory - the dev-sec.hardening collection already installed
    # at `~/.ansible/collections/` from the round-24 devsec_mysql
    # benchmark is the natural test fixture, and anywhere it isn't
    # installed (CI) a minimal stand-in with the same FQCN is created
    # under the same path and removed afterward.
    ENV.delete("ANSIBLE_COLLECTIONS_PATH")
    ENV.delete("ANSIBLE_COLLECTIONS_PATHS")

    # The loader resolves `~` through the passwd database (the real home),
    # so a temp HOME can't redirect it - the fixture has to live under the
    # actual `~/.ansible/collections/`. The devsec.hardening collection
    # installed by the round-24 devsec_mysql benchmark is the fixture when
    # present (mysql_hardening is the smallest role there); anywhere else
    # (CI), create a minimal stand-in collection with the same FQCN and
    # shape and remove it afterward.
    # NOTE: the fixture home must be resolved EXACTLY like the loader
    # resolves it - ENV["HOME"] first (Ansible's `os.path.expanduser` order,
    # which the loader's own `expand_home_path` mirrors), then the passwd
    # database - because the two can disagree: GitHub Actions container
    # jobs set HOME=/github/home while root's passwd home is /root, and a
    # fixture placed in the wrong one is silently never found. (And it
    # must not be File.expand_path("~", ...), which does NOT expand a
    # leading tilde in Crystal - the very bug this spec pins.)
    fixture_home = ENV["HOME"]? || System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory) || Path.home.to_s
    collection_dir = File.join(fixture_home, ".ansible/collections/ansible_collections/devsec/hardening")
    role_dir = File.join(collection_dir, "roles", "mysql_hardening")
    fixture_created = false
    unless Dir.exists?(role_dir)
      tasks_dir = File.join(role_dir, "tasks")
      Dir.mkdir_p(tasks_dir)
      # First task name matches the real role's arg-spec validation entry,
      # so the sanity assertion below holds for both fixture flavors.
      File.write(File.join(tasks_dir, "main.yml"),
        "---\n- name: Validating arguments (fixture)\n  ansible.builtin.debug:\n    msg: role_loader tilde-expansion fixture\n")
      fixture_created = true
    end

    begin
      tasks, _ = Krikri::RoleLoader.load_roles(
        roles_yaml("- devsec.hardening.mysql_hardening"),
        fresh_play,
        roles_root,
      )
      tasks.wont_be_empty
      # Sanity: confirm it actually loaded the role (not a stub from
      # some other path). The role's main.yml has a "Validating
      # arguments" task as its first entry (arg-spec validation).
      tasks[0].name.must_include("Validating arguments")
    ensure
      FileUtils.rm_rf(File.join(collection_dir, "roles", "mysql_hardening")) if fixture_created
    end
  end

  it "tasks_from: loads tasks/<name>.yml instead of tasks/main.yml" do
    build_role("multi_entry") do |role|
      role.tasks(<<-YAML)
        - name: main entry
          ansible.builtin.debug:
            msg: main
        YAML
      write(File.join(roles_root, "roles", "multi_entry", "tasks", "install.yml"), <<-YAML)
        - name: install entry
          ansible.builtin.debug:
            msg: install
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_single_role(
      "multi_entry", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root, "install.yml"
    )

    tasks.map(&.name).must_equal(["install entry"])
  end

  it "refuses a role tasks file that is not a list, naming the role and file like ansible" do
    build_role("scalar_tasks") do |role|
      role.tasks("hello\n")
    end

    error = assert_raises(Krikri::RoleTasksNotListError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- scalar_tasks"), fresh_play, roles_root)
    end
    error.render.starts_with?(
      "[ERROR]: The tasks/main.yml file for role 'scalar_tasks' must contain a list of tasks: " \
      "hello should be a list or None but is <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>\n"
    ).must_equal(true)
    error.render.includes?("Origin: #{File.expand_path(File.join(roles_root, "roles", "scalar_tasks", "tasks", "main.yml"))}:1:1").must_equal(true)
    error.render.includes?("1 hello").must_equal(true)
  end

  it "refuses a role handlers file that is not a list, naming handlers/main.yml" do
    build_role("scalar_handlers") do |role|
      role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
      role.handlers("hello\n")
    end

    error = assert_raises(Krikri::RoleTasksNotListError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- scalar_handlers"), fresh_play, roles_root)
    end
    error.render.includes?(
      "The handlers/main.yml file for role 'scalar_handlers' must contain a list of tasks: hello"
    ).must_equal(true)
  end

  it "names tasks/main.yml in a tasks_from: refusal but points Origin at the loaded file" do
    build_role("multi_entry_scalar") do |role|
      role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
      write(File.join(roles_root, "roles", "multi_entry_scalar", "tasks", "other.yml"), "hello\n")
    end

    error = assert_raises(Krikri::RoleTasksNotListError) do
      Krikri::RoleLoader.load_single_role(
        "multi_entry_scalar", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root, "other.yml"
      )
    end
    error.render.includes?("The tasks/main.yml file for role 'multi_entry_scalar' must contain a list of tasks: hello").must_equal(true)
    error.render.includes?("Origin: #{File.expand_path(File.join(roles_root, "roles", "multi_entry_scalar", "tasks", "other.yml"))}:1:1").must_equal(true)
  end

  it "keeps accepting a falsy role tasks document, which real skips" do
    build_role("zero_tasks") do |role|
      role.tasks("0\n")
    end

    tasks, handlers = Krikri::RoleLoader.load_roles(roles_yaml("- zero_tasks"), fresh_play, roles_root)

    tasks.must_be_empty
    handlers.must_be_empty
  end

  it "refuses a removed include: behind a STATIC import_role: chain at parse time, when:-guarded or not" do
    # Real ansible compiles the whole static import tree at playbook load
    # time, ignoring when:, so a removed bare `include:` inside a role
    # reached through a static import_role: chain aborts the run (rc=1)
    # before any output. This used to defer the role load to runtime
    # ("Failed to load role", rc=2) - or never surface it at all when a
    # false `when:` skipped the import (issue #598, ovirt.infra).
    build_role("outer") do |role|
      role.tasks(<<-YAML)
        - name: static import of inner
          import_role:
            name: inner
        YAML
    end
    build_role("inner") do |role|
      role.tasks(<<-YAML)
        - name: legacy include
          include: vm_pools.yml
        YAML
    end

    # The nested import resolves from the IMPORTING role's own tasks dir,
    # whose bare-name search falls back to a CWD-relative roles/ entry -
    # pin the search path so the test holds wherever the suite runs.
    saved_roles_path = ENV["ANSIBLE_ROLES_PATH"]?
    ENV["ANSIBLE_ROLES_PATH"] = File.join(roles_root, "roles")
    begin
      [false, true].each do |guarded|
        when_clause = guarded ? "\n      when: false" : ""
        playbook_yaml = <<-YAML
          - hosts: all
            tasks:
              - name: import outer
                import_role:
                  name: outer#{when_clause}
          YAML

        assert_raises_message(Krikri::RemovedActionError,
          "The 'ansible.builtin.include' action plugin has been removed. " \
          "Use include_tasks or import_tasks instead. This feature was " \
          "removed from ansible-core in a release after 2023-05-16.") do
          Krikri::PlaybookParser.parse_string(playbook_yaml, File.join(roles_root, "site.yml"))
        end
      end
    ensure
      if saved_roles_path
        ENV["ANSIBLE_ROLES_PATH"] = saved_roles_path
      else
        ENV.delete("ANSIBLE_ROLES_PATH")
      end
    end
  end

  it "tasks_from: accepts a bare name without the .yml extension too" do
    build_role("multi_entry2") do |role|
      role.tasks("- name: main\n  ansible.builtin.debug:\n    msg: hi\n")
      write(File.join(roles_root, "roles", "multi_entry2", "tasks", "install.yml"), <<-YAML)
        - name: install entry
          ansible.builtin.debug:
            msg: install
        YAML
    end

    tasks, _ = Krikri::RoleLoader.load_single_role(
      "multi_entry2", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root, "install"
    )

    tasks.map(&.name).must_equal(["install entry"])
  end

  it "vars_from: loads vars/<name>.yml instead of vars/main.yml" do
    build_role("vars_from_role") do |role|
      role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
      role.vars("krikri_flag: \"false\"\n")
      write(File.join(roles_root, "roles", "vars_from_role", "vars", "alt.yml"), "krikri_flag: \"true\"\n")
    end

    tasks, _ = Krikri::RoleLoader.load_single_role(
      "vars_from_role", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root, nil, vars_from: "alt"
    )

    tasks[0].role_vars.as(Hash(String, JSON::Any))["krikri_flag"].as_s.must_equal("true")
  end

  it "vars_from: without the keyword the role still loads vars/main.yml" do
    build_role("vars_default") do |role|
      role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
      role.vars("krikri_flag: \"default-value\"\n")
      write(File.join(roles_root, "roles", "vars_default", "vars", "alt.yml"), "krikri_flag: alt-value\n")
    end

    tasks, _ = Krikri::RoleLoader.load_single_role(
      "vars_default", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root
    )

    tasks[0].role_vars.as(Hash(String, JSON::Any))["krikri_flag"].as_s.must_equal("default-value")
  end

  it "a static import_role's vars_from vars reach the play-wide role-vars layer at parse time" do
    # Real compiles a static import_role's Role - vars_from: file included -
    # into the play's per-role vars cache at playbook load, BEFORE any task
    # runs. So a role that both meta-depends on X and statically import_roles
    # X with vars_from: has its dependency's `when:` evaluate against the
    # vars_from values even though the dependency's tasks run first (issue
    # #742: sgaunet.devbox's meta dependency on sgaunet.gh_role_installer
    # fatally failed `'gh_role_installer_release_is_archive' is undefined`
    # in krikri where real ran the task). Krikri resolves the static chain
    # at parse time, so the preload is where that cache fill belongs; the
    # runtime load path sees a throwaway play and cannot reach the layer.
    build_role("dep_inner") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
          when: krikri_dep_flag
        YAML
      role.vars("krikri_dep_flag: \"from-vars-main\"\n")
      write(File.join(roles_root, "roles", "dep_inner", "vars", "alt.yml"), "krikri_dep_flag: \"from-vars-alt\"\n")
    end
    build_role("dep_parent") do |role|
      role.meta("dependencies:\n  - role: dep_inner\n")
      role.tasks(<<-YAML)
        - name: import inner
          import_role:
            name: dep_inner
            vars_from: alt
        YAML
    end

    playbook = <<-YAML
      - hosts: all
        gather_facts: false
        tasks:
          - name: import outer
            import_role:
              name: dep_parent
      YAML
    play = Krikri::PlaybookParser.parse_string(playbook, File.join(roles_root, "site.yml")).plays[0]

    play.all_role_vars["krikri_dep_flag"].as_s.must_equal("from-vars-alt")
  end

  it "a task-file import_role with tasks_from does not falsely refuse when the role only resolves from the playbook dir" do
    # The playbook-dir fallback that fixed #742's vars_from preload opens
    # a false-refusal window for an explicit tasks_from:: the parse-time
    # missing-file check must only fire when the tasks file is missing
    # under EVERY root the role resolves from, not just the parsed file's
    # own directory. Play-level task files are where this raise actually
    # surfaces (nested role-file imports are swallowed by the preload's
    # blanket rescue and left to the runtime load).
    build_role("tf_inner") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
    end
    write(File.join(roles_root, "sub", "inner.yml"), <<-YAML)
      - name: import inner
        import_role:
          name: tf_inner
          tasks_from: main
      YAML

    playbook = <<-YAML
      - hosts: all
        gather_facts: false
        tasks:
          - name: import tasks file
            import_tasks: sub/inner.yml
      YAML
    play = Krikri::PlaybookParser.parse_string(playbook, File.join(roles_root, "site.yml")).plays[0]

    play.tasks.empty?.must_equal(false)
  end

  it "a task-file import_role with a bogus tasks_from still refuses when only the playbook dir resolves the role" do
    build_role("btf_inner") do |role|
      role.tasks(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: hi
        YAML
    end
    write(File.join(roles_root, "sub", "inner.yml"), <<-YAML)
      - name: import inner
        import_role:
          name: btf_inner
          tasks_from: nope
      YAML

    playbook = <<-YAML
      - hosts: all
        gather_facts: false
        tasks:
          - name: import tasks file
            import_tasks: sub/inner.yml
      YAML
    assert_raises(Krikri::RoleTasksFromFileError) do
      Krikri::PlaybookParser.parse_string(playbook, File.join(roles_root, "site.yml"))
    end
  end

  it "sets role_parent_names from load_single_role's own parent_names argument" do
    # ansible_parent_role_names - the ancestor role-name chain leading to
    # an include_role: call. Several real collections (prometheus.
    # prometheus's own `_common` shared-logic role) guard against direct
    # invocation with `ansible_parent_role_names is defined and
    # ansible_parent_role_names | length > 0`.
    build_role("nested") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }

    tasks, _ = Krikri::RoleLoader.load_single_role(
      "nested", Hash(String, JSON::Any).new, [] of String, fresh_play, roles_root, nil, ["outer", "inner"]
    )

    tasks[0].role_parent_names.must_equal(["outer", "inner"])
  end

  it "a plain roles: entry gets an empty (not nil) role_parent_names" do
    build_role("toplevel") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- toplevel"), fresh_play, roles_root)

    tasks[0].role_parent_names.must_equal([] of String)
  end

  it "sets ansible_collection_name only when the role was invoked via its namespace.collection.role FQCN" do
    # Real bug found benchmarking prometheus.prometheus.node_exporter:
    # ansible_collection_name (the invoking role's own `namespace.
    # collection`) was entirely unimplemented - several real collections
    # use it to strip their own namespace prefix back off ansible_
    # parent_role_names (prometheus.prometheus._common's own
    # `regex_replace(ansible_collection_name ~ '.', '')`, computing a
    # short service name from the FQCN). Undefined for a plain bare-name
    # role, since that isn't a real collection role at all.
    # Uses its own namespace/collection (acme.gadgets.installer, not the
    # acme.widgets.installer the FQCN-resolution test above uses):
    # RoleLoader's parsed-YAML cache is keyed by file path with no
    # invalidation, so two tests writing the same
    # tasks/main.yml path made whichever ran second read the first
    # test's cached task list under minitest's randomized order.
    collections_root = File.join(roles_root, "my_collections")
    role_dir = File.join(collections_root, "ansible_collections", "acme", "gadgets", "roles", "installer")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "tasks", "main.yml"), "- name: t\n  ansible.builtin.debug:\n    msg: hi\n")

    ENV["ANSIBLE_COLLECTIONS_PATH"] = collections_root
    begin
      tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- acme.gadgets.installer"), fresh_play, roles_root)
      tasks[0].ansible_collection_name.must_equal("acme.gadgets")
    ensure
      ENV.delete("ANSIBLE_COLLECTIONS_PATH")
    end

    build_role("bare_role") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }
    bare_tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- bare_role"), fresh_play, roles_root)
    bare_tasks[0].ansible_collection_name.must_be_nil
  end

  it "loads defaults/main/*.yml (a directory of files) the same as a single defaults/main.yml" do
    # Real bug found benchmarking kyl191.openvpn (round 160): its own
    # `defaults/main/openvpn.yml` (no `defaults/main.yml` at all - the
    # `main/` directory form is a real, documented Ansible convention,
    # same as `tasks/main/`) was never read at all -
    # RoleLoader#load_vars_file only ever looked for exactly
    # `defaults/main.yml`, so a role using the directory form got NONE
    # of its own defaults, tripping validation checks that depend on
    # them being set.
    role_dir = File.join(roles_root, "roles", "dir_defaults_role")
    write(File.join(role_dir, "defaults", "main", "network.yml"), "my_network: 10.9.0.0\n")
    write(File.join(role_dir, "defaults", "main", "other.yml"), "my_other: hello\n")
    write(File.join(role_dir, "tasks", "main.yml"), "- name: t\n  ansible.builtin.debug:\n    msg: hi\n")

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- dir_defaults_role"), fresh_play, roles_root)
    defaults = (tasks[0].role_defaults || raise "unexpected nil")
    defaults["my_network"]?.try(&.as_s).must_equal("10.9.0.0")
    defaults["my_other"]?.try(&.as_s).must_equal("hello")
  end

  it "loads defaults from nested subdirectories of defaults/main/ (ansible walks the tree)" do
    # Issue #1593: dorancemc.ansible_nagioscore keeps `install_pnp4nagios`
    # in defaults/main/nagios/vars.yaml, one level below defaults/main/.
    # Ansible's DataLoader#_get_dir_vars_files walks the main/ tree
    # recursively, so the var is a plain role default there; only the
    # top level used to be read here, and the role's own
    # `when: install_pnp4nagios | bool` then failed with "'install_pnp4nagios'
    # is undefined" (exit 2 against ansible's 0).
    role_dir = File.join(roles_root, "roles", "nested_defaults_role")
    write(File.join(role_dir, "defaults", "main", "main.yml"), "time_zone: America/Bogota\n")
    write(File.join(role_dir, "defaults", "main", "nagios", "vars.yaml"), "install_pnp4nagios: true\n")
    write(File.join(role_dir, "defaults", "main", "nagios", "deeper", "more.yml"), "deep_var: deep\n")
    write(File.join(role_dir, "tasks", "main.yml"), "- name: t\n  ansible.builtin.debug:\n    msg: hi\n")

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- nested_defaults_role"), fresh_play, roles_root)
    defaults = (tasks[0].role_defaults || raise "unexpected nil")
    defaults["time_zone"]?.try(&.as_s).must_equal("America/Bogota")
    defaults["install_pnp4nagios"]?.try(&.as_bool).must_equal(true)
    defaults["deep_var"]?.try(&.as_s).must_equal("deep")
  end

  it "loads defaults/main/ subdirectories recursively, in sorted walk order" do
    # Issue #1606: dorancemc.ansible_nagioscore ships its defaults as
    # defaults/main/nagios/vars.yaml + defaults/main/nrdp/vars.yaml next to
    # a defaults/main/main.yml. Real ansible's DataLoader walks a role's
    # main/ directory recursively, so `install_pnp4nagios` (and nagios.* /
    # apache.*) resolved there; the flat glob krikri used left them
    # undefined, failing the role's own `when: install_pnp4nagios | bool`
    # where real ansible proceeded. The sort matters too: ansible descends
    # into a subdirectory at its sorted position, so a file inside the
    # earlier-named aaa/ is overridden by the later main.yml.
    role_dir = File.join(roles_root, "roles", "nested_main_order_role")
    write(File.join(role_dir, "defaults", "main", "main.yml"), "top_level: from_main\n")
    write(File.join(role_dir, "defaults", "main", "nagios", "vars.yaml"), "here: here_value\n")
    write(File.join(role_dir, "defaults", "main", "nagios", "deep", "deeper.yml"), "deep_value: deep\n")
    # ansible also reads extensionless files and skips hidden/backup ones;
    # `aaa/` comes before main.yml in the sorted walk, so its top_level loses.
    write(File.join(role_dir, "defaults", "main", "aaa", "noext"), "noext_value: hello\ntop_level: from_aaa\n")
    write(File.join(role_dir, "defaults", "main", ".hidden.yml"), "hidden_value: nope\n")
    write(File.join(role_dir, "defaults", "main", "zzz.yml~"), "backup_value: nope\n")
    # A directory whose name carries an extension (`nagios.d/`) is a real
    # ansible skip - `_get_dir_vars_files` only descends when splitext()
    # found no extension - so its vars must stay undefined.
    write(File.join(role_dir, "defaults", "main", "nagios.d", "vars.yml"), "dotted_value: nope\n")
    write(File.join(role_dir, "tasks", "main.yml"), "- name: t\n  ansible.builtin.debug:\n    msg: hi\n")

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- nested_main_order_role"), fresh_play, roles_root)
    defaults = (tasks[0].role_defaults || raise "unexpected nil")
    defaults["top_level"]?.try(&.as_s).must_equal("from_main")
    defaults["here"]?.try(&.as_s).must_equal("here_value")
    defaults["deep_value"]?.try(&.as_s).must_equal("deep")
    defaults["noext_value"]?.try(&.as_s).must_equal("hello")
    defaults["hidden_value"]?.must_be_nil
    defaults["backup_value"]?.must_be_nil
    defaults["dotted_value"]?.must_be_nil
  end

  it "resolves a slash-containing role name joined under the roles search path (Galaxy sub-role chain)" do
    # CiscoUcs.ucs (round 5410000): a Galaxy role whose tasks/main.yml
    # does `include_role: name: CiscoUcs.ucs/admin` - admin/ is a full
    # sub-role dir (own tasks/, meta/, defaults/) INSIDE the installed
    # CiscoUcs.ucs checkout. Ansible joins the whole slash-containing
    # name under each role search path (definition.py _load_role_path),
    # and the banner keeps the name as written; krikri previously
    # treated the whole string as one bare name and failed with "the
    # role 'CiscoUcs.ucs/admin' was not found".
    build_role("CiscoUcs.ucs") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }
    build_role("CiscoUcs.ucs/admin") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }
    build_role("CiscoUcs.ucs/admin/timezone") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- CiscoUcs.ucs/admin"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["t"])
    tasks[0].role_name.must_equal("CiscoUcs.ucs/admin")
    tasks[0].role_path.must_equal(File.join(roles_root, "roles", "CiscoUcs.ucs", "admin"))
    tasks[0].ansible_collection_name.must_be_nil

    nested, _ = Krikri::RoleLoader.load_roles(roles_yaml("- CiscoUcs.ucs/admin/timezone"), fresh_play, roles_root)
    nested[0].role_name.must_equal("CiscoUcs.ucs/admin/timezone")
    nested[0].role_path.must_equal(File.join(roles_root, "roles", "CiscoUcs.ucs", "admin", "timezone"))
  end

  it "resolves a slash-containing name whose full join fails but whose prefix resolves through a collection (subdir walk fallback)" do
    # The walk: resolve the role-name prefix with the SAME machinery a
    # bare name gets (here: collection role dirs), then require the
    # loader's own role marker (tasks/main.yml) at the final subdirectory.
    collection_dir = File.join(roles_root, "collections", "ansible_collections", "acme", "gadgets", "roles", "installer")
    write(File.join(collection_dir, "tasks", "main.yml"), "- name: t\n  ansible.builtin.debug:\n    msg: hi\n")
    write(File.join(collection_dir, "sub", "tasks", "main.yml"), "- name: sub t\n  ansible.builtin.debug:\n    msg: hi\n")

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- acme.gadgets.installer/sub"), fresh_play, roles_root)

    tasks.map(&.name).must_equal(["sub t"])
    tasks[0].role_name.must_equal("acme.gadgets.installer/sub")
    tasks[0].role_path.must_equal(File.join(collection_dir, "sub"))
  end

  it "keeps the not-found error unchanged for a genuinely missing subdirectory" do
    # Live-verified vs 2.21.6: include_role: name: CiscoUcs.ucs/admin/nope
    # reports the same "was not found in: <search paths>" message, with
    # the slash-containing name verbatim.
    build_role("outer") { |role| role.tasks("- name: t\n  ansible.builtin.debug:\n    msg: hi\n") }

    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- outer/nope"), fresh_play, roles_root)
    end
    (error.message || "").must_equal(
      Krikri::RoleLoader.role_not_found_message("outer/nope", roles_root))
  end

  it "prefixes the not-found search list with the play's collections" do
    # Live-verified vs 2.19.11: when the play declares `collections:`,
    # the reported list starts with those collection names followed by
    # "ansible.legacy" before the usual directory paths.
    play = fresh_play
    play.collections = ["community.general", "ansible.posix"]

    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- nonexistent_role_xyz"), play, roles_root)
    end
    (error.message || "").must_equal(
      Krikri::RoleLoader.role_not_found_message("nonexistent_role_xyz", roles_root, play.collections))
    (error.message || "").includes?("community.general:ansible.posix:ansible.legacy:").must_equal(true)
  end

  it "records the role's meta collections on its include_role tasks" do
    # Live-verified vs 2.19.11 (vbotka.ansible): an include_role: inside a
    # role whose meta/main.yml sets `collections:` reports those names, not
    # the play's, as the not-found search-list prefix.
    build_role("metacoll") do |role|
      role.meta("collections:\n  - community.general\n")
      role.tasks("- ansible.builtin.include_role:\n    name: nonexistent_role_xyz\n")
    end

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- metacoll"), fresh_play, roles_root)
    include_task = tasks.find! { |task| task.include_role_name == "nonexistent_role_xyz" }
    include_task.include_role_collections.must_equal(["community.general"])
  end

  it "records an empty collection scope for an include_role in a role that declares none" do
    # ansible-core 2.21.6 resets a role's collection list to the role's OWN
    # meta/main.yml declaration, so a meta-less role's tasks report NO
    # collections prefix even when the play sets `collections:` - the
    # play's list does not leak into the role.
    build_role("metacoll_less") do |role|
      role.tasks("- ansible.builtin.include_role:\n    name: nonexistent_role_xyz\n")
    end
    play = fresh_play
    play.collections = ["community.crypto"]

    tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- metacoll_less"), play, roles_root)
    include_task = tasks.find! { |task| task.include_role_name == "nonexistent_role_xyz" }
    include_task.include_role_collections.must_equal([] of String)
  end

  it "reports a static import_role inside a role with the role's meta collections prefix" do
    # ansible-core 2.21.6's RoleDefinition._load_role_path prefixes the
    # not-found list with the IMPORTING task's collection list, and a
    # role's tasks carry the role's meta/main.yml `collections:` (plus the
    # legacy suffix) - live-verified with ansibleguy.sw_awx, whose meta
    # declares community.general and whose tasks/main.yml statically
    # imports a role nobody installed (issue #2417).
    build_role("metacoll_import") do |role|
      role.meta("collections:\n  - community.general\n")
      role.tasks("- ansible.builtin.import_role:\n    name: nonexistent_role_xyz\n")
    end

    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- metacoll_import"), fresh_play, roles_root)
    end
    (error.message || "").must_include(
      "The role 'nonexistent_role_xyz' was not found in: community.general:ansible.legacy:")
  end

  it "keeps the not-found search list without a prefix when the play has no collections" do
    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- nonexistent_role_xyz"), fresh_play, roles_root)
    end
    (error.message || "").must_equal(
      Krikri::RoleLoader.role_not_found_message("nonexistent_role_xyz", roles_root))
    (error.message || "").includes?("ansible.legacy:").must_equal(false)
  end

  it "reports a missing meta dependency with ansible's capitalised 'in:' wording" do
    # ansible-core 2.21.6 raises this from RoleDefinition._load_role_path
    # as "The role %r was not found in: %s" - capital "The" and a colon
    # after "in" - for EVERY role-resolution failure, meta/main.yml
    # dependencies included (live-verified: jtyr.waagent's own
    # `dependencies: [config_encoder_filters]`, issue #991).
    build_role("declarer") { |role| role.meta("dependencies:\n  - nope_dep\n") }

    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- declarer"), fresh_play, roles_root)
    end
    (error.message || "").must_equal(
      Krikri::RoleLoader.role_not_found_message("nope_dep", roles_root,
        dependency_declaring_dir: File.join(roles_root, "roles", "declarer")))
  end

  it "formats the role name the way Python's repr does" do
    # RoleDefinition raises "The role %r was not found in: %s", so a name
    # holding a quote or a backslash is re-quoted/doubled by Python's repr
    # instead of being spliced between two single quotes (live-verified vs
    # 2.21.6: "it's" prints in double quotes, back\slash as back\\slash).
    quoted = Krikri::RoleLoader.role_not_found_message("it's", "/pb")
    quoted.must_include(%(The role "it's" was not found in: ))
    quoted.wont_include("The role 'it's'")
    Krikri::RoleLoader.role_not_found_message("back\\slash", "/pb").must_include(
      "The role 'back\\\\slash' was not found in: ")
  end

  it "builds the same message for a caller whose run has a different roles_path" do
    # krikri-lint reports ansible-lint's own syntax-check line, which
    # ansible-playbook produced with ANSIBLE_ROLES_PATH pointing at the
    # project: the caller hands that list in, and only the search roots,
    # the collection prefix and the wording come from the shared builder
    # (live-verified against ansible-lint 25.2.1 + ansible-core 2.21.6 -
    # "The role 'nosuchrole' was not found in:
    #  community.general:ansible.legacy:<pb>/roles:<project>/.ansible/roles:
    #  <home>/.ansible/roles:/usr/share/ansible/roles:/etc/ansible/roles:<pb>").
    Krikri::RoleLoader.role_not_found_message("nosuchrole", "/pb",
      ["community.general"],
      effective_roles_paths: ["/project/.ansible/roles", "/home/.ansible/roles"]).must_equal(
      "The role 'nosuchrole' was not found in: community.general:ansible.legacy:" \
      "/pb/roles:/project/.ansible/roles:/home/.ansible/roles:/pb")
  end

  it "prefixes a collection-hosted role's dependency list with its collection" do
    # ansible-core's RoleMetadata._load_dependencies puts the DECLARING
    # role's own collection in front of the dependency search list, and
    # "ansible.legacy" after it; a legacy role's list starts at
    # "ansible.legacy" instead, and neither the play's collections: nor the
    # declaring role's own meta/main.yml ones reach it (live-verified vs
    # 2.21.6 on the same role under ansible_collections/verify/testcol/
    # roles/ and under roles/, with and without play collections - issue
    # #2417).
    collection_role = File.join(roles_root, "collections", "ansible_collections",
      "verify", "testcol", "roles", "declarer")
    legacy_role = File.join(roles_root, "roles", "legacy_declarer")

    (Krikri::RoleLoader.role_not_found_message("nope_dep", roles_root,
      ["community.general"],
      dependency_declaring_dir: collection_role)).must_include(
      "The role 'nope_dep' was not found in: verify.testcol:ansible.legacy:")
    (Krikri::RoleLoader.role_not_found_message("nope_dep", roles_root,
      ["community.general"],
      dependency_declaring_dir: legacy_role)).must_include(
      "The role 'nope_dep' was not found in: ansible.legacy:")
    # The declaring role's parent dir is still an extra search root, right
    # before the playbook dir.
    (Krikri::RoleLoader.role_not_found_message("nope_dep", roles_root,
      dependency_declaring_dir: collection_role)).must_include(
      "#{File.join(roles_root, "collections", "ansible_collections", "verify", "testcol", "roles")}:#{roles_root}")
  end

  it "reports a collection-hosted role's missing dependency with its collection prefix" do
    # The end-to-end shape the driver's verification caught: the raise comes
    # from the declaring role's meta/main.yml load, so the prefix is built
    # from the DECLARING role's dir, not from the play (issue #2417).
    collection_role_dir = File.join(roles_root, "collections", "ansible_collections",
      "verify", "testcol", "roles", "declarer")
    write(File.join(collection_role_dir, "meta", "main.yml"), "dependencies:\n  - nope_dep\n")
    write(File.join(collection_role_dir, "tasks", "main.yml"), "- ansible.builtin.debug:\n    msg: hi\n")

    error = assert_raises(Krikri::RoleNotFoundError) do
      Krikri::RoleLoader.load_roles(roles_yaml("- verify.testcol.declarer"), fresh_play, roles_root)
    end
    (error.message || "").must_include(
      "The role 'nope_dep' was not found in: verify.testcol:ansible.legacy:")
    (error.render || "").must_include("Origin: #{File.join(collection_role_dir, "meta", "main.yml")}:2:5")
  end
end
