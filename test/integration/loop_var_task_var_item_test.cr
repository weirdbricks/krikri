require "../minitest_helper"
require "file_utils"

# loop_control.loop_var REPLACES the automatic `item` binding, so a task's
# own `vars: {item: ...}` is an ordinary task var and must reach the executed
# arguments. The loop paths dropped such a var unconditionally (the label
# path only did so for the default loop_var), leaving `item` undefined in the
# task's args while the per-item label rendered fine.
private LOOP_VAR_ROOT   = File.expand_path("../..", __DIR__)
private LOOP_VAR_BINARY = File.join(LOOP_VAR_ROOT, "bin", "krikri-playbook")

describe "a task vars: item: under a custom loop_var" do
  it "binds the task's own item: for the executed arguments" do
    dir = File.tempname("loop-var-task-var")
    Dir.mkdir_p(dir)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "localhost ansible_connection=local\n")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: "RUN item={{ item }}"
            loop: [a, b]
            loop_control:
              loop_var: x
            vars:
              item: "taskvar-{{ x }}"
      YAML

    output = IO::Memory.new
    status = Process.run(LOOP_VAR_BINARY, ["-i", inventory, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true, text)
    text.wont_include("undefined")
    text.must_include(%("msg": "RUN item=taskvar-a"), text)
    text.must_include(%("msg": "RUN item=taskvar-b"), text)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
