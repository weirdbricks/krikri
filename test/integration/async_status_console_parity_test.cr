require "../minitest_helper"

# Byte-level console parity coverage for async_status job-file result
# shapes that diverged from ansible-core 2.21.6: deserialization output
# formatting and error chains, non-string failure messages, splitlines
# crashes, raw deprecation-item callback aborts, deprecation wording,
# cleanup of a symlink job path, async refusal and polled async cleanup
# and interpreter-discovery warning behavior.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_parity_playbook(playbook_body : String, seeds : Hash(String, String))
  root = PluginSpecHelper.tmp_path("async-status-parity")
  async_dir = File.join(root, "async")
  home = File.join(root, "home")
  Dir.mkdir_p(async_dir)
  Dir.mkdir_p(home)
  seeds.each { |jid, content| File.write(File.join(async_dir, jid), content) }
  playbook = File.join(root, "playbook.yml")
  File.write(playbook, playbook_body)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output,
    env: {"HOME" => home, "ANSIBLE_ASYNC_DIR" => async_dir})
  {status, output.to_s, async_dir}
end

describe "async_status console parity" do
  it "matches ansible's error blocks, deprecation rendering and raw-warning callback abort" do
    playbook = <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: deser list both keys
            ansible.builtin.async_status:
              jid: deser
            ignore_errors: true
            register: r_deser
          - ansible.builtin.debug: {var: r_deser}
          - name: splitlines stdout
            ansible.builtin.async_status:
              jid: splitlines
            ignore_errors: true
            register: r_split
          - ansible.builtin.debug: {var: r_split}
          - name: failed int msg
            ansible.builtin.async_status:
              jid: intmsg
            ignore_errors: true
            register: r_msg
          - ansible.builtin.debug: {var: r_msg}
          - name: deprecations raw item
            ansible.builtin.async_status:
              jid: depraw
            register: r_dep
          - ansible.builtin.debug: {var: r_dep}
          - name: deprecation valid
            ansible.builtin.async_status:
              jid: depvalid
            register: r_depv
          - ansible.builtin.debug: {var: r_depv}
          - name: deprecation mutated obj
            ansible.builtin.async_status:
              jid: depmut
            register: r_depm
          - ansible.builtin.debug: {var: r_depm}
      YAML
    seeds = {
      "deser"      => "[\"started\",\"finished\"]",
      "splitlines" => %({"started":true,"finished":true,"changed":false,"stdout":123}),
      "intmsg"     => %({"started":true,"finished":true,"changed":false,"failed":true,"msg":42}),
      "depraw"     => %({"started":true,"finished":true,"deprecations":[123,"str"]}),
      "depvalid"   => %({"started":true,"finished":true,"deprecations":[{"msg":"old thing","collection_name":"ansible.builtin","version":"9.99"}]}),
      "depmut"     => %({"started":true,"finished":true,"deprecations":[{"msg":"m","collection_name":"c1"}]}),
    }
    status, output, _ = run_parity_playbook(playbook, seeds)

    status.success?.must_equal(true, output)
    output.must_include("[ERROR]: Task failed: Action failed: Module result deserialization failed: No start of json char found\n\nTask failed: Action failed.\n")
    output.must_include("Module result deserialization failed: No start of json char found See stdout/stderr for the returned output.")
    output.must_include(%("module_stdout": "\\n[\\"started\\", \\"finished\\"]\\n"))
    output.must_include("[ERROR]: Task failed: 'int' object has no attribute 'splitlines'")
    output.wont_include("Module failed: 'int' object has no attribute 'splitlines'")
    output.must_include("[ERROR]: Task failed: Module failed: 42")
    output.must_include("[WARNING]: Callback dispatch 'v2_runner_on_ok' failed for plugin 'default': 'int' object has no attribute 'event'")
    output.must_include("[DEPRECATION WARNING]: old thing. This feature will be removed from ansible-core version 9.99.")
    output.wont_include("ansible-core API version 9.99")
    output.must_include("[{'msg': 'm'}]")
    output.wont_include("[{'msg': 'm', 'collection_name': 'c1'}]")
    raw_section = output[/TASK \[deprecations raw item\].*?(?=TASK \[)/m] || ""
    raw_section.wont_include("ok: [localhost]")
  end

  it "cleans up a symlink job path and refuses async_status async like the action plugin" do
    playbook = <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          adir: "{{ lookup('env', 'ANSIBLE_ASYNC_DIR') }}"
        tasks:
          - name: make target dir
            ansible.builtin.file:
              path: "{{ adir }}/realdir"
              state: directory
          - name: make symlink job name
            ansible.builtin.file:
              src: "{{ adir }}/realdir"
              dest: "{{ adir }}/linkjob"
              state: link
          - name: cleanup symlink
            ansible.builtin.async_status:
              jid: linkjob
              mode: cleanup
            register: cleaned
          - ansible.builtin.debug: {var: cleaned}
          - name: check symlink removed
            ansible.builtin.stat:
              path: "{{ adir }}/linkjob"
            register: st
          - ansible.builtin.debug:
              msg: "exists={{ st.stat.exists }}"
          - name: async_status with async
            ansible.builtin.async_status:
              jid: nojob
            async: 5
            poll: 1
            ignore_errors: true
            register: refused
          - ansible.builtin.debug: {var: refused}
      YAML
    status, output, _ = run_parity_playbook(playbook, {} of String => String)

    status.success?.must_equal(true, output)
    output.must_include("exists=False")
    output.wont_include("exists=True")
    output.must_include("[ERROR]: Task failed: This action (ansible.builtin.async_status) does not support async.")
    output.must_include(%("msg": "This action (ansible.builtin.async_status) does not support async."))
  end

  it "removes finished polled jobs, keeps discovery warnings per async task and uses boolean launch stubs" do
    playbook = <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: first polled
            ansible.builtin.command: /bin/echo one
            async: 30
            poll: 1
            register: r1
          - name: second polled
            ansible.builtin.command: /bin/echo two
            async: 30
            poll: 1
            register: r2
          - ansible.builtin.debug:
              msg: "{{ r1.warnings | to_json }}|{{ r2.warnings | to_json }}"
          - name: launch running stub
            ansible.builtin.command: /bin/sleep 5
            async: 2
            poll: 0
            register: bg
          - name: read running stub
            ansible.builtin.async_status:
              jid: "{{ bg.ansible_job_id }}"
            register: running
          - ansible.builtin.debug: {var: running}
      YAML
    status, output, async_dir = run_parity_playbook(playbook, {} of String => String)

    status.success?.must_equal(true, output)
    output.scan("is using the discovered Python interpreter").size.must_equal(3)
    output.wont_include("Value for result key 'finished' of type int was converted to bool.")
    # Only the poll: 0 job's status file remains; both completed polled jobs
    # were cleaned up like ansible's synthetic cleanup task.
    Dir.children(async_dir).count { |name| !name.ends_with?(".config.json") }.must_equal(1)
  end
end
