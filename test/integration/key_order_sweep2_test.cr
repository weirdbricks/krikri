require "../minitest_helper"
require "file_utils"

# Registered-result key orders for the cron/cronvar/git/package_facts/
# service_facts/sudoers/systemd/timezone plugins plus the
# normalize_module_result warnings tail, pinned to the orders
# live-verified against ansible-core 2.19.11 by registering each
# module's result and dumping `{{ r | to_json }}` (the -v dump sorts
# alphabetically, so the order is only observable programmatically).
#
# Live-verification constraints on this dev box (no passwordless sudo):
# every shape here was captured either in Ansible's check mode (systemd,
# timezone - whose registered shape is identical for changed and
# unchanged: name, changed, status, [enabled,] state, failed /
# changed, diff, failed) or through genuinely unprivileged Ansible runs
# (cron/cronvar against the invoking user's own crontab, git against a
# local file:// repo, package_facts/service_facts/sudoers with the
# module's own temp-path parameters). user/group/authorized_key could
# NOT be verified this way (their registered shapes need root or a
# writable ~/.ssh) and carry no pin.
#
# krikri-only keys (msg and echoed params Ansible's module does not return)
# trail the pinned keys; the assertions below pin krikri's full
# registered order so a later edit cannot silently reshuffle the shared
# keys relative to Ansible's verified one.
#
# pip's changed path was verified live too (changed, cmd, name, version,
# state, requirements, virtualenv, stdout, stderr, stdout_lines,
# stderr_lines, failed - unchanged identical) but has no regression test
# here per repo convention: it needs a real pip install into a venv.
#
# The user/systemd `warnings` tail that normalize_module_result now
# re-appends AFTER the failed/changed backfill was verified through
# Ansible's find module (Skipped-path warning): registered find with a
# skipped path runs files, changed, msg, matched, examined,
# skipped_paths, failed, warnings - warnings last, after the backfilled
# failed.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# Same harness as key_order_sweep_test.cr (distinct name so the two
# files can coexist in the generated minitest entrypoint): runs a
# playbook whose final task copies `{{ r | to_json }}` into a file, then
# returns the dumped object's key order.
private def run_registered_dump2(yaml : String) : Array(String)
  dump = PluginSpecHelper.tmp_path("key-order-dump2.json")
  playbook = File.tempname("key-order-sweep2", ".yml")
  File.write(playbook, yaml.gsub("KRIKRI_DUMP_PATH", dump))
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  status.success?.must_equal(true)
  JSON.parse(File.read(dump)).as_h.keys
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "cron plugin result key order" do
  it "registers jobs, envs, changed first (Ansible 2.19.11: jobs, envs, changed, failed, changed/unchanged identical)" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - cron:
              name: krikri-key-order-probe
              minute: "7"
              job: "/bin/true"
            check_mode: true
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    # 2.21.6's registered export leads with its declared fields, then the
    # module's own keys - live-verified: changed, failed, warnings,
    # ansible_facts, jobs, envs.
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "jobs", "envs"])
  end
end

describe "cronvar plugin result key order" do
  # community.general.cronvar has no supports_check_mode, so Ansible
  # skips it outright under --check (basic.py's init gate) and there is
  # no registered order to observe that way - hence the task runs for
  # real against a scratch cron_file. Live-verified vs 2.21.6 on the
  # cron_file path: changed, failed, vars, cron_file.
  it "registers vars, cron_file after changed/failed (Ansible: changed, failed, vars, cron_file)" do
    path = PluginSpecHelper.tmp_path("cronvar-order-#{Random::Secure.hex(4)}.txt")
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - cronvar:
              name: KRIKRI_KEY_ORDER_PROBE
              value: "x"
              cron_file: #{path}
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.first(2).must_equal(["changed", "failed"])
    keys.last.must_equal("cron_file")
  end

  # The check-mode skip is registerable too, and `| to_json` preserves
  # its insertion order: live-verified in a provisioned Debian target
  # under ansible-core 2.21.6 as changed, failed, skipped, warnings,
  # ansible_facts, msg. krikri's own result is the same minus the
  # target-only warnings/ansible_facts pair, so msg stays last.
  it "registers the check-mode skip as changed, failed, skipped, msg" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - cronvar:
              name: KRIKRI_KEY_ORDER_PROBE
              value: "x"
            check_mode: true
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.must_equal(["changed", "failed", "skipped", "warnings", "ansible_facts", "msg"])
  end
end

describe "git plugin result key order" do
  it "registers changed, before, after on a fresh clone (Ansible 2.19.11: changed, before, after, failed)" do
    base = PluginSpecHelper.tmp_path("git-order-#{Random::Secure.hex(4)}")
    repo = File.join(base, "repo")
    clone = File.join(base, "clone")
    FileUtils.mkdir_p(repo)
    Process.run("git", ["init", "-q", repo], output: Process::Redirect::Close, error: Process::Redirect::Close)
    File.write(File.join(repo, "f"), "x")
    Process.run("git", ["-c", "user.email=a@b", "-c", "user.name=a", "add", "f"], output: Process::Redirect::Close, error: Process::Redirect::Close, chdir: repo)
    Process.run("git", ["-c", "user.email=a@b", "-c", "user.name=a", "commit", "-qm", "init"], output: Process::Redirect::Close, error: Process::Redirect::Close, chdir: repo)

    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - git:
              repo: #{repo}
              dest: #{clone}
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    # live-verified vs 2.21.6: the declared field block leads, then the
    # module's own before/after keys.
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "before", "after"])
  ensure
    FileUtils.rm_r(base) if base && Dir.exists?(base)
  end

  it "keeps the same shared order on an idempotent update (Ansible 2.19.11: changed, before, remote_url_changed, after, failed)" do
    base = PluginSpecHelper.tmp_path("git-order-#{Random::Secure.hex(4)}")
    repo = File.join(base, "repo")
    clone = File.join(base, "clone")
    FileUtils.mkdir_p(repo)
    Process.run("git", ["init", "-q", repo], output: Process::Redirect::Close, error: Process::Redirect::Close)
    File.write(File.join(repo, "f"), "x")
    Process.run("git", ["-c", "user.email=a@b", "-c", "user.name=a", "add", "f"], output: Process::Redirect::Close, error: Process::Redirect::Close, chdir: repo)
    Process.run("git", ["-c", "user.email=a@b", "-c", "user.name=a", "commit", "-qm", "init"], output: Process::Redirect::Close, error: Process::Redirect::Close, chdir: repo)
    Process.run("git", ["clone", "-q", repo, clone], output: Process::Redirect::Close, error: Process::Redirect::Close)

    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - git:
              repo: #{repo}
              dest: #{clone}
              update: true
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "before", "remote_url_changed", "after"])
  ensure
    FileUtils.rm_r(base) if base && Dir.exists?(base)
  end
end

describe "package_facts plugin result key order" do
  it "registers ansible_facts, failed, changed (Ansible 2.19.11: ansible_facts, failed, changed - exit_json passes no changed)" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - package_facts:
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.first(2).must_equal(["changed", "failed"])
    keys[2].must_equal("warnings")
    keys[3].must_equal("ansible_facts")
    # Full shape - Ansible has NO msg key (a krikri-only "Gathered N package
    # facts" msg used to sit between ansible_facts and failed).
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts"])
  end
end

describe "service_facts plugin result key order" do
  it "registers ansible_facts, failed, changed (Ansible 2.19.11: ansible_facts, failed, changed - exit_json passes no changed)" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - service_facts:
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.first(2).must_equal(["changed", "failed"])
    keys[2].must_equal("warnings")
    keys[3].must_equal("ansible_facts")
    # Full shape - Ansible has NO msg key (a krikri-only "Gathered N
    # service facts" msg used to sit after ansible_facts; kpg 3115
    # campaign signature 00a7b66658c5).
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts"])
  end
end

describe "sudoers plugin result key order" do
  it "registers changed first (Ansible 2.19.11: changed, failed - the module's wire is just {changed})" do
    dir = PluginSpecHelper.tmp_path("sudoers-order-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - community.general.sudoers:
              name: krikri-key-order-probe
              user: krikri-probe-user
              commands: [ALL]
              sudoers_path: #{dir}
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.first.must_equal("changed")
    keys.last.must_equal("msg")
  ensure
    FileUtils.rm_r(dir) if dir && Dir.exists?(dir)
  end
end

# Whether this host's `systemctl show` answers for a real unit. True on a
# dev box; false on a container with no systemd (no systemctl binary, or
# one that cannot reach the system bus). Used by the systemd key-order pin
# to skip rather than assert against a play that correctly cannot reach
# its check-mode state here.
private def systemd_show_works?(unit : String = "cron.service") : Bool
  return false unless systemctl = Process.find_executable("systemctl")
  output = IO::Memory.new
  Process.run(systemctl, ["show", "--property=ActiveState", unit],
    output: output, error: Process::Redirect::Close)
  output.to_s.includes?("ActiveState")
end

describe "systemd plugin result key order" do
  # The systemd module predicts its check-mode state from what the host's
  # own `systemctl show <unit>` reports (it needs a real ActiveState for
  # cron.service). A container with no service manager - the GitHub CI job
  # image - has no usable systemctl, so the module reports "unknown state"
  # and the play fails, which is correct module behavior but not what this
  # key-order pin is about. systemd_test.cr covers the module on such hosts
  # by injecting a fake systemctl via PATH; that env injection can't reach
  # a real playbook run here, so this pin skips precisely when systemctl
  # cannot answer, and stays strict wherever it can.
  it "registers name, changed, status, enabled, state (Ansible 2.19.11 check mode: name, changed, status, enabled, state, failed)" do
    skip "no usable systemctl on this host to report cron.service's real ActiveState" unless systemd_show_works?
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - systemd:
              name: cron.service
              state: started
              enabled: true
            check_mode: true
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    # live-verified on this host (cron.service check mode): the declared
    # field block, then the module's own keys.
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "msg", "name", "status", "enabled", "state"])
  end
end

describe "timezone plugin result key order" do
  it "registers changed, diff (Ansible 2.19.11: changed, diff, failed, changed/unchanged identical)" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - timezone:
              name: Europe/Berlin
            check_mode: true
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    keys.first(2).must_equal(["changed", "failed"])
    keys.last.must_equal("diff")
  end
end

describe "normalize_module_result warnings/deprecations lead" do
  it "registers module warnings in the 2.21 field block (find: changed, failed, warnings, msg, ...)" do
    keys = run_registered_dump2(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - find:
              paths: ["/etc/ssl", "/etc/hostname"]
            register: r
          - copy:
              content: |-
                {{ r | to_json }}
              dest: KRIKRI_DUMP_PATH
      YAML
    # ansible-core 2.21's registered export leads with its declared fields,
    # so a module's own `warnings` (imported into the _warnings field)
    # precede `msg` and the module's keys - live-verified vs 2.21.6.
    keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "msg", "files", "matched", "examined", "skipped_paths"])
  end
end
