require "../minitest_helper"
require "file_utils"

# Round 2 gap LM-013/LM-014: ansible's task_executor publishes
# ansible_loop_var (the loop variable's name, default "item") and, when
# loop_control.index_var is set, ansible_index_var, in the per-item task
# vars alongside the loop variable itself. krikri bound only item/
# loop_var/index_var/ansible_loop in the templating context, so a task
# referencing ansible_loop_var or ansible_index_var failed undefined.
private def round2_run_loop_play(playbook_yaml : String) : {Bool, String}
  dir = PluginSpecHelper.tmp_path("round2-loop-meta-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_yaml)
  binary = File.join(File.expand_path("../..", __DIR__), "bin", "krikri-playbook")
  output = IO::Memory.new
  status = Process.run(binary, ["-i", "localhost,", playbook], output: output, error: output, chdir: dir)
  {status.success?, output.to_s}
end

describe "loop_control ansible_loop_var/ansible_index_var metadata (round 2)" do
  it "binds index_var and ansible_index_var in task msg templating" do
    ok, output = round2_run_loop_play(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: loop with index_var
            ansible.builtin.debug:
              msg: "{{ item }}:{{ idx }}:{{ ansible_index_var }}"
            loop: [a, b]
            loop_control:
              index_var: idx
      YAML
    ok.must_equal(true, output)
    output.must_include(%("msg": "a:0:idx"))
    output.must_include(%("msg": "b:1:idx"))
  end

  it "binds loop_var and ansible_loop_var in task msg templating" do
    ok, output = round2_run_loop_play(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: loop with custom loop_var
            ansible.builtin.debug:
              msg: "{{ x }}:{{ ansible_loop_var }}:{{ item is defined }}"
            loop: [a, b]
            loop_control:
              loop_var: x
      YAML
    ok.must_equal(true, output)
    output.must_include(%("msg": "a:x:False"))
    output.must_include(%("msg": "b:x:False"))
  end

  it "exposes ansible_loop_var as item for the default loop variable" do
    ok, output = round2_run_loop_play(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: default loop variable
            ansible.builtin.debug:
              msg: "{{ item }}:{{ ansible_loop_var }}"
            loop: [a]
      YAML
    ok.must_equal(true, output)
    output.must_include(%("msg": "a:item"))
  end
end
