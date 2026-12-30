require "file_utils"
require "../minitest_helper"

# An unreachable host must be REPORTED and skipped, not fatal. This used
# to kill the whole process with a raw Crystal stack trace ("Unhandled
# exception: Failed to upload ... Could not resolve hostname"), print no
# recap at all, discard every reachable host's results, and exit 1.
#
# ansible-playbook (2.19.4) reports the host UNREACHABLE!, keeps
# going for the others, recaps it as unreachable=1, and exits 4 - which
# it returns whenever any host was unreachable, ahead of a failed host's
# 2. Verified for all-unreachable, mixed-with-ok and mixed-with-failed.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_inventory(inventory : String)
  dir = File.tempname("unreachable")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "inv.ini"), inventory)
  File.write(File.join(dir, "pb.yml"), <<-YAML)
    - hosts: all
      gather_facts: false
      tasks:
        - name: t
          ansible.builtin.command: /bin/true
    YAML

  stdout_io = IO::Memory.new
  status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
    output: stdout_io, error: stdout_io, chdir: dir)
  {status, stdout_io.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

private UNREACHABLE = "bogus ansible_host=no-such-host.invalid ansible_user=nobody\n"
private REACHABLE   = "good ansible_connection=local\n"

describe "unreachable hosts" do
  it "reports an unreachable host and exits 4 instead of crashing" do
    status, output = run_inventory(UNREACHABLE)

    status.exit_code.must_equal(4)
    output.wont_include("Unhandled exception")
    output.must_include("UNREACHABLE!")
    output.must_match(/bogus\s+: ok=0\s+changed=0\s+unreachable=1/)
  end

  # The regression that mattered most: one dead host used to take the
  # whole run down with it.
  it "still runs, and still reports, every reachable host" do
    status, output = run_inventory(REACHABLE + UNREACHABLE)

    status.exit_code.must_equal(4)
    output.wont_include("Unhandled exception")
    output.must_match(/good\s+: ok=1/)
    output.must_match(/bogus\s+: ok=0\s+changed=0\s+unreachable=1/)
  end

  it "recaps hosts in sorted order, as Ansible does" do
    _, output = run_inventory(REACHABLE + UNREACHABLE)
    bogus_at = output.index("bogus  ")
    good_at = output.index("good  ")
    (bogus_at && good_at && bogus_at < good_at).must_equal(true)
  end
end

describe "unreachable host with gather_facts:" do
  # GROG.reboot went DIVERGENT in a real batch round against a dead kata
  # VM: ansible-playbook recapped `unreachable=1 failed=0` (a single
  # connection failure, inside the implicit Gathering Facts task, halts
  # the host before any other task runs), but krikri-playbook recapped
  # `unreachable=1 failed=1` - gather_facts_for_all_hosts didn't know the
  # pre-upload pass had already marked this host unreachable, so it tried
  # the SSH connection AGAIN, booked that second failure as "failed", and
  # then run_task_batch's own @unreachable_hosts check booked "unreachable"
  # too on top of it for the first real task. Same host, one real
  # connection failure, double-counted.
  it "counts the host unreachable once, not unreachable AND failed" do
    dir = File.tempname("unreachable-gather-facts")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), UNREACHABLE)
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        tasks:
          - name: t
            ansible.builtin.command: /bin/true
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(4)
      output.must_match(/bogus\s+: ok=0\s+changed=0\s+unreachable=1\s+failed=0/)
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end
end

describe "ignore_unreachable:" do
  # Ansible attempts the task, reports UNREACHABLE!, counts it as
  # ok AND ignored, and lets the host CARRY ON - the next task without
  # the flag then fails unreachable normally. Verified against
  # ansible-core 2.19.4: bogus recaps
  # `ok=1 unreachable=1 ignored=1`, good `ok=2 changed=2`.
  it "tolerates an unreachable host for that task and continues" do
    dir = File.tempname("ignore-unreachable")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), REACHABLE + UNREACHABLE)
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: unreachable but tolerated
            ansible.builtin.command: /bin/true
            ignore_unreachable: true
          - name: later task
            ansible.builtin.command: echo LATER
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(4)
      output.must_match(/bogus\s+: ok=1\s+changed=0\s+unreachable=1\s+failed=0\s+skipped=0\s+rescued=0\s+ignored=1/)
      output.must_match(/good\s+: ok=2\s+changed=2/)
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  # Play-level ignore_unreachable: is an inherited FieldAttribute in
  # ansible (play -> block -> task), so every task without its own value
  # tolerates the dead host and the run exits 0. Live-verified vs
  # ansible-core 2.21.5: bogus recaps `ok=2 unreachable=0 ignored=2`,
  # good `ok=2 changed=2`, rc 0 (issue #1480).
  it "applies a play-level ignore_unreachable: to every task" do
    dir = File.tempname("play-ignore-unreachable")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), REACHABLE + UNREACHABLE)
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        ignore_unreachable: true
        tasks:
          - ansible.builtin.command: /bin/true
          - ansible.builtin.command: /bin/true
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(0)
      output.must_match(/bogus\s+: ok=2\s+changed=0\s+unreachable=0\s+failed=0\s+skipped=0\s+rescued=0\s+ignored=2/)
      output.must_match(/good\s+: ok=2\s+changed=2/)
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  # An ignored unreachable must leave the host IN the play: ansible only
  # marks a host unreachable for a fatal result, so the next task retries
  # the connection - and a controller-side task (debug: needs no
  # connection at all) then succeeds. Live-verified vs ansible-core
  # 2.21.6: bogus recaps `ok=2 unreachable=0 ignored=1`, rc 0; this used
  # to book the debug as a second unreachable and exit 4 (issue #1680).
  it "keeps an ignored unreachable host in the play" do
    dir = File.tempname("ignore-unreachable-stays-in-play")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), UNREACHABLE)
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: unreachable but tolerated
            ansible.builtin.ping:
            ignore_unreachable: true
          - name: controller-side task
            ansible.builtin.debug:
              msg: still-here
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(0)
      output.must_match(/bogus\s+: ok=2\s+changed=0\s+unreachable=0\s+failed=0\s+skipped=0\s+rescued=0\s+ignored=1/)
      output.must_include("still-here")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  # The implicit Gathering Facts task inherits the play's
  # ignore_unreachable: (an inherited FieldAttribute, exactly like a real
  # task), so the dead host's single connection failure is reported
  # `...ignoring` and counted ok+ignored instead of halting it before any
  # task runs. Live-verified vs ansible-core 2.21.6: bogus recaps
  # `ok=2 unreachable=0 ignored=1`, rc 0 (issue #1680).
  it "applies a play-level ignore_unreachable: to the implicit gather" do
    dir = File.tempname("play-ignore-unreachable-gather")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), UNREACHABLE)
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: true
        ignore_unreachable: true
        tasks:
          - ansible.builtin.debug:
              msg: still-here
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(0)
      output.must_match(/bogus\s+: ok=2\s+changed=0\s+unreachable=0\s+failed=0\s+skipped=0\s+rescued=0\s+ignored=1/)
      output.must_include("still-here")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  # The eager pre-upload pass books an unreachable host before execute_task
  # runs; ansible's TaskExecutor builds the result from
  # AnsibleConnectionFailure and the strategy registers it even when
  # ignore_unreachable: keeps the host in the play. The pre-upload booking
  # skipped the register, so a later debug saw the variable undefined
  # (issue #3771).
  it "registers the result of an ignored pre-upload unreachable" do
    dir = File.tempname("ignore-unreachable-register")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"),
      "bogus ansible_connection=ssh ansible_host=127.0.0.1 ansible_port=1 ansible_user=foo ansible_python_interpreter=/usr/bin/python3\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: unreachable but tolerated
            ansible.builtin.ping:
            ignore_unreachable: true
            register: r
          - name: show
            ansible.builtin.debug:
              var: r
      YAML

    begin
      stdout_io = IO::Memory.new
      status = Process.run(BINARY, ["-i", "inv.ini", "-T", "5", "pb.yml"],
        output: stdout_io, error: stdout_io, chdir: dir)
      output = stdout_io.to_s

      status.exit_code.must_equal(0)
      output.wont_include("'r' is undefined")
      output.must_include(%("changed": false))
      output.must_include(%("exception": "(traceback unavailable)"))
      output.must_include(%("failed": false))
      output.must_include(%("unreachable": true))
      output.must_include("Task failed: Failed to connect to the host via ssh:")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end
end
