require "../minitest_helper"
require "file_utils"

# ansible-core applies an import/include statement's `delegate_to:` to every
# task the statement loads - the statement is their implicit parent Block, and
# delegate_to is a parent-inherited attribute. The parser flattens a STATIC
# import's own file with that inheritance at parse time, but a file reached
# through a dynamic `include_tasks:`, and a role loaded by an `import_role:`,
# are only parsed when the statement runs, so the executor has to pass the
# value down itself.
#
# Round nl2go.hetzner_firewall hit the gap: its tasks/main.yml imports
# templates/main.yml with `delegate_to: localhost`, and that file reaches
# read.yml through its own include_tasks:. The uri task inside read.yml then
# ran on `testhost` instead of the controller, which is why krikri's fatal line
# read `fatal: [testhost]` where real ansible printed
# `fatal: [testhost -> localhost]` (issue #2327).
private INCLUDE_DELEGATE_BINARY =
  File.expand_path("../../bin/krikri-playbook", __DIR__)

# The play runs one host over a local connection but is NOT named localhost:
# the `[host -> delegate]` label only shows up when the host and the delegate
# are distinguishable.
private INCLUDE_DELEGATE_INVENTORY = <<-INI
  [target]
  testhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3
  INI

private INCLUDE_DELEGATE_PLAYBOOK = <<-YAML
  - hosts: target
    gather_facts: false
    tasks:
      - import_tasks: outer.yml
        delegate_to: localhost
        run_once: yes
  YAML

private INCLUDE_DELEGATE_OUTER = <<-YAML
  - include_tasks: inner.yml
  YAML

private def include_delegate_run(inner : String, playbook : String = INCLUDE_DELEGATE_PLAYBOOK,
                                 extra : Hash(String, String) = {} of String => String) : String
  dir = PluginSpecHelper.tmp_path("include-delegate-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "inventory.ini"), INCLUDE_DELEGATE_INVENTORY)
  File.write(File.join(dir, "playbook.yml"), playbook)
  File.write(File.join(dir, "outer.yml"), INCLUDE_DELEGATE_OUTER)
  File.write(File.join(dir, "inner.yml"), inner)
  extra.each do |name, body|
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  output = IO::Memory.new
  # One pipe for both streams: two pipes make the drain order racy.
  Process.run("sh", ["-c", "exec \"$0\" \"$@\" 2>&1",
                     INCLUDE_DELEGATE_BINARY, "-i", File.join(dir, "inventory.ini"),
                     File.join(dir, "playbook.yml")],
    output: output, input: IO::Memory.new, chdir: dir)
  output.to_s
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "delegate_to: inherited through a dynamic include_tasks" do
  it "runs the tasks a delegated import's own include_tasks: loads on the delegate" do
    output = include_delegate_run(<<-YAML)
      - name: nested task
        ansible.builtin.debug:
          msg: hi
      YAML

    output.must_include("ok: [testhost -> localhost]")
    output.includes?("ok: [testhost]").must_equal(false)
  end

  it "keeps an included task's own delegate_to: over the statement's" do
    output = include_delegate_run(<<-YAML)
      - name: nested task with its own delegate
        delegate_to: testhost
        ansible.builtin.debug:
          msg: hi
      YAML

    output.must_include("ok: [testhost]")
    output.includes?("testhost -> testhost").must_equal(false)
  end

  it "runs an import_role:'s tasks on its delegate too" do
    playbook = <<-YAML
      - hosts: target
        gather_facts: false
        tasks:
          - import_role:
              name: r1
            delegate_to: localhost
            run_once: yes
      YAML
    role = <<-YAML
      - name: role task
        ansible.builtin.debug:
          msg: hi
      YAML

    output = include_delegate_run("", playbook, {"roles/r1/tasks/main.yml" => role})
    output.must_include("ok: [testhost -> localhost]")
    output.includes?("ok: [testhost]").must_equal(false)
  end
end
