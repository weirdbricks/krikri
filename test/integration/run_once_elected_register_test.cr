require "../minitest_helper"
require "file_utils"

# Regression fixture for the run_once: register copy. Only the elected host
# runs a run_once: task, and every other host copies whatever it registered
# - from the ELECTED host, which is the first host to reach the task, not
# the literal first inventory host. With the first inventory host dropped
# (meta: end_host) before that task, copying from @hosts.first handed the
# later hosts nothing at all, so their `once.stdout` was undefined.
private RUN_ONCE_ROOT   = File.expand_path("../..", __DIR__)
private RUN_ONCE_BINARY = File.join(RUN_ONCE_ROOT, "bin", "krikri-playbook")

describe "run_once: register copied from the elected host" do
  it "hands a later host the value registered on the first ACTIVE host" do
    dir = File.tempname("run-once-elected")
    Dir.mkdir_p(dir)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "h1 ansible_connection=local\nh2 ansible_connection=local\nh3 ansible_connection=local\n")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: drop the first inventory host
            ansible.builtin.meta: end_host
            when: inventory_hostname == 'h1'
          - name: register once
            ansible.builtin.command: echo hello
            run_once: true
            register: once
          - name: read the copy
            ansible.builtin.debug:
              msg: "once={{ once.stdout }}"
      YAML

    output = IO::Memory.new
    status = Process.run(RUN_ONCE_BINARY, ["-i", inventory, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true, text)
    text.wont_include("undefined")
    text.scan(/"msg": "once=hello"/).size.must_equal(2, text)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
