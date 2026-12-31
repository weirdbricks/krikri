require "../minitest_helper"
require "file_utils"

# Real ansible runs async_wrapper through the local connection's become
# escalation, so ~/.ansible_async resolves in the become user's home and a
# later async_status task (also run as the become user) finds the job there.
# The fake sudo mirrors sudo -H's HOME switch without changing uid, which is
# enough to observe which home the launch and poll actually use.
private LOCAL_ASYNC_BECOME_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private LOCAL_ASYNC_BECOME_BINARY       = File.join(LOCAL_ASYNC_BECOME_PROJECT_ROOT, "bin", "krikri-playbook")

raise "bin/krikri-playbook and bin/plugins/ missing - run ./build.sh first" unless File.exists?(LOCAL_ASYNC_BECOME_BINARY) && Dir.exists?(File.join(LOCAL_ASYNC_BECOME_PROJECT_ROOT, "bin", "plugins"))

private def run_local_become_async_playbook(name : String, playbook_body : String) : {Bool, String, String, String, String}
  base = PluginSpecHelper.tmp_path("local-async-become-#{name}-#{Random::Secure.hex(4)}")
  login_home = File.join(base, "admin")
  root_home = File.join(base, "root")
  fake_bin = File.join(base, "bin")
  Dir.mkdir_p(login_home)
  Dir.mkdir_p(root_home)
  Dir.mkdir_p(fake_bin)
  sudo = File.join(fake_bin, "sudo")
  File.write(sudo, <<-SH)
    #!/bin/sh
    user=root
    while [ $# -gt 0 ]; do
      case "$1" in
        -u) user="$2"; shift 2 ;;
        -p) shift 2 ;;
        --) shift; break ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    if [ "$user" = "root" ]; then
      export HOME=#{root_home}
    fi
    exec "$@"
    SH
  File.chmod(sudo, 0o755)
  inventory = File.join(base, "inventory.ini")
  File.write(inventory, "localhost ansible_connection=local\n")
  playbook = File.join(base, "playbook.yml")
  File.write(playbook, playbook_body)
  output = IO::Memory.new
  status = Process.run(LOCAL_ASYNC_BECOME_BINARY, ["-i", inventory, playbook],
    output: output, error: output, chdir: LOCAL_ASYNC_BECOME_PROJECT_ROOT,
    env: {"PATH" => "#{fake_bin}:#{ENV["PATH"]?}", "HOME" => login_home, "LANG" => "C.UTF-8"})
  {status.success?, output.to_s, login_home, root_home, base}
end

describe "local async under become" do
  it "launches a poll: 0 job in the become user's home where async_status finds it" do
    success, output, login_home, root_home, base = run_local_become_async_playbook("poll0", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        become: true
        become_method: sudo
        become_user: root
        tasks:
          - name: launch without waiting
            ansible.builtin.command: "echo LOCAL-BECOME-DONE"
            async: 30
            poll: 0
            register: job
          - name: wait for the job
            ansible.builtin.async_status:
              jid: "{{ job.ansible_job_id }}"
            register: res
            until: res.finished
            retries: 30
            delay: 1
          - name: show the job output
            ansible.builtin.debug:
              msg: "{{ res.stdout }}"
      YAML

    assert success, output
    assert_includes output, "LOCAL-BECOME-DONE"
    assert_includes output, "ok=3"
    refute_empty Dir.glob(File.join(root_home, ".ansible_async", "j*")),
      "the job file should be under the become user's home: #{output}"
    assert_empty Dir.glob(File.join(login_home, ".ansible_async", "j*")),
      "the job file must not be under the login user's home"
  ensure
    FileUtils.rm_rf(base) if base
  end

  it "polls an inline poll > 0 job through the become user's home" do
    success, output, login_home, root_home, base = run_local_become_async_playbook("inline", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        become: true
        become_method: sudo
        become_user: root
        tasks:
          - name: run with inline poll
            ansible.builtin.command: "echo POLL-DONE"
            async: 30
            poll: 1
            register: job
          - name: show the job output
            ansible.builtin.debug:
              msg: "{{ job.stdout }}"
      YAML

    assert success, output
    assert_includes output, "POLL-DONE"
    assert_includes output, "ok=2"
    assert Dir.exists?(File.join(root_home, ".ansible_async")),
      "the launch should create the async dir in the become user's home: #{output}"
    refute Dir.exists?(File.join(login_home, ".ansible_async")),
      "the launch must not create the async dir in the login user's home"
  ensure
    FileUtils.rm_rf(base) if base
  end
end
