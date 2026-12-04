require "../minitest_helper"

# task_executor.py (_check_loop_control, ansible-core 2.21.6): a looped task
# whose loop_var (default "item") is already in the task's variables warns
# - the shape real roles hit when an include_tasks: loop's item is threaded
# into the included tasks and one of them loops on the default "item" again
# (softasap.sa_prometheus_exporters, issue #629). The warning is the
# Display.warning(obj=loop_var) block - Origin: <unknown>, the loop_var,
# then the loop_control hint - deduped like every Display warning, and
# silent whenever the name is genuinely free.
#
# 2.21.6 calls that check from _run_loop alone, and _execute only hands
# _run_loop a loop whose item list is non-empty, so a zero-item loop binds
# nothing and warns nothing at all (issue #2336: gwerlas.system's empty
# with_subelements: inside a looped include_tasks:).

private PROJECT_ROOT      = File.expand_path("../..", __DIR__)
private BINARY            = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY         = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")
private COLLISION_WARNING = "[WARNING]: The variable 'item' is already in use.\n" \
                            "Origin: <unknown>\n\n" \
                            "item\n\n" \
                            "You should set the `loop_var` value in the `loop_control` option for the task to something else to avoid variable collisions and unexpected behavior."

private def run_loop_playbook(pb : String)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, pb], output: stdout, error: stderr)
  {stdout.to_s, stderr.to_s}
end

# A looped include whose included file carries `body`, so the include's own
# `item` is in the included task's variables. Returns the case's directory
# and its playbook.
private def write_nested_loop_case(dir_name : String, body : String)
  dir = PluginSpecHelper.tmp_path(dir_name)
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "sub.yml"), body)
  pb = File.join(dir, "pb.yml")
  File.write(pb, <<-YAML)
    ---
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: Outer include
          include_tasks: sub.yml
          loop:
            - a
            - b
    YAML
  {dir, pb}
end

describe "loop variable collision warning" do
  it "warns when a nested looped task sees the outer include's item" do
    _dir, pb = write_nested_loop_case("loopvar-collision",
      "- name: Inner loop\n  debug:\n    msg: \"{{ item }}\"\n  loop:\n    - one\n    - two\n")

    stdout, stderr = run_loop_playbook(pb)
    stderr.must_include(COLLISION_WARNING)
    # Real 2.21.6 emits no blank line before the warning (its stderr starts
    # directly with "[WARNING]:") but multi-line warnings end with a blank
    # line (format_event appends "\n\n") - byte-verified against 2.21.6.
    stderr.starts_with?("[WARNING]: The variable 'item' is already in use.\n").must_equal(true)
    stderr.must_include("behavior.\n\n")
    # Display's dedup: the outer include runs twice, the inner loop four
    # times - still one warning.
    stderr.scan("The variable 'item' is already in use.").size.must_equal(1)
    # The nested loop still runs with the inner item.
    stdout.must_include("\"msg\": \"one\"")
    stdout.must_include("\"msg\": \"two\"")
  end

  it "stays silent for a zero-item loop, renders and all" do
    # The gwerlas.system shape: an empty with_subelements: inside a looped
    # include, its vars: naming an ansible.utils filter, and a later
    # filter-bearing template compile - the compile that used to surface the
    # collection's deprecated-import block real never printed (issue #2336).
    dir, pb = write_nested_loop_case("loopvar-empty-loop",
      "- name: Sources list\n" \
      "  vars:\n" \
      "    options: \"{{ item.0 | ansible.utils.remove_keys(target=['name']) }}\"\n" \
      "  debug:\n" \
      "    msg: \"{{ options }}\"\n" \
      "  with_subelements:\n" \
      "    - []\n" \
      "    - suites\n" \
      "\n" \
      "- name: Config from template\n" \
      "  template:\n" \
      "    src: simple.j2\n" \
      "    dest: \"{{ playbook_dir }}/rendered.conf\"\n")
    File.write(File.join(dir, "simple.j2"), "{{ 'managed' | upper }}\n")

    stdout, stderr = run_loop_playbook(pb)
    stderr.wont_include("already in use")
    stderr.wont_include("_collections_compat")
    stderr.wont_include("Importing 'to_text'")
    # The empty loop is one skip, printed twice (the include ran for two
    # outer items), and the template still rendered.
    stdout.scan("skipping: [localhost]").size.must_equal(2)
    stdout.must_include("changed: [localhost]")
    File.exists?(File.join(dir, "rendered.conf")).must_equal(true)
  end

  it "does not warn when the loop var name is free of a collision" do
    _dir, pb = write_nested_loop_case("loopvar-no-collision",
      "- name: Inner loop\n  debug:\n    msg: \"{{ sub }}\"\n  loop:\n    - one\n  loop_control:\n    loop_var: sub\n")

    _stdout, stderr = run_loop_playbook(pb)
    stderr.wont_include("already in use")
  end

  it "stays silent for a loop that never runs" do
    # Real's check lives inside _run_loop (task_executor.py's run()), so it
    # only fires for a loop that is about to iterate: an empty list is
    # skipped straight out of run(), and a loop source that cannot template
    # routes to the non-loop path - neither reaches _run_loop, so neither
    # warns even with the loop var already bound by the throwing include.
    # macunha1.confluent_kafka hit the second shape (issue #2337): its
    # `when: item.group is defined` read the include's threaded `item`,
    # skipped the whole task, and real printed nothing where krikri warned.
    dir = PluginSpecHelper.tmp_path("loopvar-never-runs")
    FileUtils.mkdir_p(dir)
    sub = File.join(dir, "services.yml")
    pb = File.join(dir, "pb.yml")
    File.write(sub, <<-YAML)
      - name: Group-gated environment file
        debug:
          msg: "{{ item.template }}"
        loop:
          - template: "kafka-env.sh.j2"
            group: "{{ groups['kafka'] }}"
        when:
          - item.group is defined
          - inventory_hostname in item.group

      - name: Empty loop
        debug:
          msg: "{{ item }}"
        loop: []
      YAML
    File.write(pb, <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Outer include
            include_tasks: "{{ item }}"
            loop:
              - services.yml
      YAML

    stdout, stderr = run_loop_playbook(pb)
    # Both tasks are skips in real too - only the warning must be gone.
    stdout.must_include("TASK [Group-gated environment file]")
    stdout.must_include("TASK [Empty loop]")
    stdout.scan(/skipping: \[localhost\]/).size.must_equal(2)
    stderr.wont_include("already in use")
  end
end
