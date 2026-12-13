require "file_utils"
require "../minitest_helper"

# A looped include_role: whose per-item `when:` is false must recap the whole
# looped task ONCE, like Ansible recaps any looped task - not once per skipped
# item - and must close the loop with the aggregate `skipping: [host]` line
# Ansible's loop finisher reports ("All items skipped" at -v). The include_role:
# path never got the aggregation its include_tasks: sibling already had: it
# booked one skipped per item and printed no trailing line. Found by
# itnok.install_ros_ubuntu (round logs___1796838774, issue #2495): its
# `Install ROS '{{ install_ros_distro }}'` task loops two {os_release, snake}
# items that both skip off a bionic/focal host, and the round's compare showed
# ansible's three `skipping:` lines (two items + the aggregate) against
# krikri's two, with the recap one skipped short.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

private def run_include_role_loop_playbook(files : Hash(String, String), flags : Array(String) = [] of String)
  dir = File.tempname("include-role-loop-when-skip")
  Dir.mkdir(dir)
  playbook = File.join(dir, "site.yml")
  files.each do |rel, content|
    path = File.join(dir, rel)
    File.dirname(path).tap { |parent| Dir.mkdir_p(parent) }
    File.write(path, content)
  end
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY] + flags + [playbook], output: output, error: output)
  {status, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && File.exists?(dir)
end

private INCLUDE_ROLE_LOOP_DUMMY_ROLE = <<-YAML
  - name: dummy role task
    ansible.builtin.debug:
      msg: in role
  YAML

describe "a looped include_role: whose when: is false recaps once, not per item" do
  it "recaps skipped=1 (not one per skipped item) when every item's when: is false" do
    status, output = run_include_role_loop_playbook({
      "roles/dummyrole/tasks/main.yml" => INCLUDE_ROLE_LOOP_DUMMY_ROLE,
      "site.yml"                       => <<-YAML,
      - name: target
        hosts: localhost
        connection: local
        gather_facts: false
        vars:
          items: [a, b, c]
        tasks:
          - name: looped include all skipped
            ansible.builtin.include_role:
              name: dummyrole
            loop: "{{ items }}"
            when: item == 'nope'
      YAML
    })

    status.success?.must_equal true
    # One recap entry for the whole looped task, like Ansible.
    output.must_include("skipped=1")
    output.wont_include("skipped=2")
    output.wont_include("skipped=3")
    # The per-item skipping lines are still displayed, one per item, plus
    # the bare trailing line Ansible prints for the all-skipped shape.
    output.must_include("skipping: [localhost] => (item=a) ")
    output.must_include("skipping: [localhost] => (item=b) ")
    output.must_include("skipping: [localhost] => (item=c) ")
    output.must_include("\nskipping: [localhost]\n")
    # Nothing from the role ever ran.
    output.wont_include("included:")
    output.wont_include("dummy role task")
  end

  it "carries the All items skipped dump on that trailing line at -v" do
    status, output = run_include_role_loop_playbook({
      "roles/dummyrole/tasks/main.yml" => INCLUDE_ROLE_LOOP_DUMMY_ROLE,
      "site.yml"                       => <<-YAML,
      - name: target
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped include all skipped
            ansible.builtin.include_role:
              name: dummyrole
            loop: [a, b]
            when: item == 'nope'
      YAML
    }, ["-v"])

    status.success?.must_equal true
    output.must_include(%(skipping: [localhost] => {"changed": false, "msg": "All items skipped"}))
    output.must_include("skipped=1")
  end

  it "recaps skipped=0 once any iteration actually ran (mixed when: verdicts)" do
    status, output = run_include_role_loop_playbook({
      "roles/dummyrole/tasks/main.yml" => INCLUDE_ROLE_LOOP_DUMMY_ROLE,
      "site.yml"                       => <<-YAML,
      - name: target
        hosts: localhost
        connection: local
        gather_facts: false
        vars:
          items: [a, b]
        tasks:
          - name: looped include mixed
            ansible.builtin.include_role:
              name: dummyrole
            loop: "{{ items }}"
            when: item == 'b'
      YAML
    })

    status.success?.must_equal true
    # The executed iteration recaps as ok (the include plus the role's own
    # task), and the skipped item must add NO skipped= entry.
    output.must_include("ok=2")
    output.must_include("skipped=0")
    output.must_include("skipping: [localhost] => (item=a) ")
    output.must_include("dummy role task")
  end

  it "still recaps skipped=1 for a plain (non-looped) when:-skipped include_role:" do
    status, output = run_include_role_loop_playbook({
      "roles/dummyrole/tasks/main.yml" => INCLUDE_ROLE_LOOP_DUMMY_ROLE,
      "site.yml"                       => <<-YAML,
      - name: target
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain include skipped
            ansible.builtin.include_role:
              name: dummyrole
            when: false
      YAML
    })

    status.success?.must_equal true
    output.must_include("skipped=1")
    output.must_include("skipping: [localhost]")
  end
end
