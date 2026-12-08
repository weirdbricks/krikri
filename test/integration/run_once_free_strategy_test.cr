require "../minitest_helper"

# Real's free strategy - and host_pinned, which subclasses it - does not
# honor run_once: at all. It warns and queues the task for EVERY host in the
# inventory list, so each host executes it and registers its own result
# (plugins/strategy/free.py:167-173, live-verified vs ansible-core 2.21.6,
# issue #2459). krikri's election is linear-only for exactly that reason.
#
# A divergence-corpus case cannot cover this: the free strategy interleaves
# hosts as they race, so the transcript's line order is nondeterministic
# (real printed `changed: [third]` before `changed: [first]` in one run).
# This asserts the behavior a byte-comparison cannot.
private RUN_ONCE_FREE_BINARY = File.expand_path("../../bin/krikri-playbook", __DIR__)

private RUN_ONCE_FREE_MESSAGE = "Using run_once with the free strategy is not currently supported. " \
                                "This task will still be executed for every host in the inventory list."

private def run_once_free(yaml : String, hosts : Array(String) = ["h1", "h2"]) : {Int32, String, String}
  dir = PluginSpecHelper.tmp_path("run-once-free.yml")
  Dir.mkdir_p(dir)
  inventory = File.join(dir, "inv.ini")
  File.write(inventory, String.build do |io|
    io << "[g]\n"
    hosts.each { |host| io << "#{host} ansible_connection=local\n" }
  end)
  playbook = File.join(dir, "pb.yml")
  File.write(playbook, yaml)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(RUN_ONCE_FREE_BINARY, ["-i", inventory, playbook],
    output: stdout, error: stderr, chdir: dir)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

private RUN_ONCE_FREE_PLAYBOOK = <<-YAML
  ---
  - name: run_once on a free play
    hosts: g
    gather_facts: false
    strategy: %s
    tasks:
      - name: register once
        ansible.builtin.command: echo "executed-on {{ inventory_hostname }}"
        run_once: true
        register: r
      - name: read it back
        ansible.builtin.debug:
          msg: "{{ r.stdout }}"
  YAML

describe "run_once: under the free strategy" do
  it "runs the task on every host and registers each host's own result" do
    code, stdout, stderr = run_once_free(RUN_ONCE_FREE_PLAYBOOK % "free")

    code.must_equal(0, stderr)
    # Each host executed the task itself instead of copying one host's
    # register, so each one's own stdout came back under its own debug.
    stdout.scan(/changed: \[h1\]/).size.must_equal(1, stdout)
    stdout.scan(/changed: \[h2\]/).size.must_equal(1, stdout)
    stdout.scan(/"msg": "executed-on h1"/).size.must_equal(1, stdout)
    stdout.scan(/"msg": "executed-on h2"/).size.must_equal(1, stdout)
    stdout.wont_include("undefined")
    stdout.must_include("h1                         : ok=2    changed=1")
    stdout.must_include("h2                         : ok=2    changed=1")
  end

  it "warns once per run, however many hosts or run_once tasks" do
    code, _stdout, stderr = run_once_free(<<-YAML)
      ---
      - name: two run_once tasks on a free play
        hosts: g
        gather_facts: false
        strategy: free
        tasks:
          - name: first
            ansible.builtin.command: /bin/true
            run_once: true
          - name: second
            ansible.builtin.command: /bin/true
            run_once: true
          - name: third
            ansible.builtin.command: /bin/true
            run_once: true
      YAML

    code.must_equal(0, stderr)
    stderr.scan(Regex.new("\\[WARNING\\]: #{Regex.escape(RUN_ONCE_FREE_MESSAGE)}")).size.must_equal(1, stderr)
  end

  it "treats host_pinned the same way" do
    code, stdout, stderr = run_once_free(RUN_ONCE_FREE_PLAYBOOK % "host_pinned")

    code.must_equal(0, stderr)
    stdout.scan(/"msg": "executed-on h1"/).size.must_equal(1, stdout)
    stdout.scan(/"msg": "executed-on h2"/).size.must_equal(1, stdout)
    stderr.scan(Regex.new("\\[WARNING\\]: #{Regex.escape(RUN_ONCE_FREE_MESSAGE)}")).size.must_equal(1, stderr)
  end

  it "keeps the linear strategy's single election" do
    code, stdout, stderr = run_once_free(<<-YAML)
      ---
      - name: run_once on a linear play
        hosts: g
        gather_facts: false
        tasks:
          - name: register once
            ansible.builtin.command: echo "executed-on {{ inventory_hostname }}"
            run_once: true
            register: r
          - name: read it back
            ansible.builtin.debug:
              msg: "{{ r.stdout }}"
      YAML

    code.must_equal(0, stderr)
    stdout.must_include("changed: [h1]")
    stdout.wont_include("changed: [h2]")
    # Both hosts see the ELECTED host's value, and only it.
    stdout.scan(/"msg": "executed-on h1"/).size.must_equal(2, stdout)
    stdout.wont_include("executed-on h2")
    stderr.wont_include(RUN_ONCE_FREE_MESSAGE)
  end

  it "refuses a notified run_once handler's single-host election too" do
    code, stdout, stderr = run_once_free(<<-YAML)
      ---
      - name: run_once handler on a free play
        hosts: g
        gather_facts: false
        strategy: free
        tasks:
          - name: notify it
            ansible.builtin.command: /bin/true
            changed_when: true
            notify: h
        handlers:
          - name: h
            ansible.builtin.command: echo "handler-on {{ inventory_hostname }}"
            run_once: true
      YAML

    code.must_equal(0, stderr)
    stdout.must_include("RUNNING HANDLER [h]")
    stdout.scan(/changed: \[h1\]/).size.must_equal(2, stdout)
    stdout.scan(/changed: \[h2\]/).size.must_equal(2, stdout)
    stderr.scan(Regex.new("\\[WARNING\\]: #{Regex.escape(RUN_ONCE_FREE_MESSAGE)}")).size.must_equal(1, stderr)
  end
end
