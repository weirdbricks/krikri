require "../minitest_helper"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/host"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# Issue #684: a play-level `connection: local` was parsed nowhere, so the
# whole play still went over SSH - the eager plugin upload (and every task)
# dialed the host and UNREACHABLEd, where real ansible-playbook runs the
# play on the controller. These run the full binary against an inventory
# host whose ssh connection is refused instantly (127.0.0.1 port 1), so
# "did it go remote" shows up in the recap without any dial-out wait.
private def run_playbook_issue684(playbook_body : String, inventory_line : String = "farhost ansible_host=127.0.0.1 ansible_port=1 ansible_user=root", extra_args : Array(String) = [] of String, env : Hash(String, String)? = nil) : String
  root = PluginSpecHelper.tmp_path("plugin_manager_local_connection_issue684")
  FileUtils.rm_rf(root) if Dir.exists?(root)
  Dir.mkdir_p(root)
  inventory = File.join(root, "inventory.ini")
  File.write(inventory, "#{inventory_line}\n")
  playbook = File.join(root, "site.yml")
  File.write(playbook, playbook_body)
  out_io = IO::Memory.new
  err_io = IO::Memory.new
  Process.run(BINARY, ["-i", inventory] + extra_args + [playbook], output: out_io, error: err_io, env: env)
  out_io.to_s
ensure
  FileUtils.rm_rf(root) if root && Dir.exists?(root)
end

private def issue684_recap(output : String) : String
  output.lines.reverse!.find!(&.includes?("ok="))
end

# Issue #677: the host NAME is never a local-connection vote. Real
# ansible-core (2.19.11, live-verified) runs an inventory-defined
# "localhost"/"127.0.0.1" over plain ssh - `{{ ansible_connection }}`
# renders "ssh" on a bare inventory localhost entry, and one carrying
# connection vars (ansible_port=2299) SSHes to that port. Only the
# IMPLICIT localhost (auto-created when no inventory entry exists) is
# local, and it is local because ansible SETS ansible_connection=local
# on it - this engine mirrors that at both implicit-creation sites
# (InventoryParser's pattern resolver and the unresolvable-delegate
# fallback), so "local localhost" always arrives here through the var.
describe "Krikri::PluginManager (plugin_manager_local_connection_test.cr)" do
  describe ".local_connection?" do
    it "treats an implicit localhost (ansible_connection=local var) as local" do
      # What InventoryParser#single_pattern_hosts and the unresolvable-
      # delegate fallback actually build - `delegate_to: localhost` /
      # `delegate_to: 127.0.0.1` with no inventory entry resolves to one
      # of these (ansible-community.ansible-vault's delegate_to:
      # 127.0.0.1 unarchive idiom).
      implicit = Krikri::Host.new("localhost", "root", 22)
      implicit.vars["ansible_connection"] = JSON::Any.new("local")
      Krikri::PluginManager.local_connection?(implicit, implicit.vars).must_equal(true)

      loopback = Krikri::Host.new("127.0.0.1", "root", 22)
      loopback.vars["ansible_connection"] = JSON::Any.new("local")
      Krikri::PluginManager.local_connection?(loopback, loopback.vars).must_equal(true)
    end

    it "does not treat an inventory-defined bare localhost as local (real: ssh)" do
      # Live-verified vs ansible-playbook 2.19.11: a bare inventory
      # `localhost` line UNREACHABLEs with "ssh: connect to host
      # localhost port 22: Connection refused" - the name alone is not
      # the implicit localhost.
      host = Krikri::Host.new("localhost")
      Krikri::PluginManager.local_connection?(host, host.vars).must_equal(false)
    end

    it "does not treat an inventory localhost with connection vars as local (issue #677)" do
      host = Krikri::Host.new("localhost", "tester", 2299)
      host.vars["ansible_port"] = JSON::Any.new(2299)
      host.vars["ansible_user"] = JSON::Any.new("tester")
      Krikri::PluginManager.local_connection?(host, host.vars).must_equal(false)
    end

    it "does not treat a bare 127.0.0.1 inventory host as local" do
      host = Krikri::Host.new("127.0.0.1")
      Krikri::PluginManager.local_connection?(host, host.vars).must_equal(false)
    end

    it "does not treat an ordinary remote host as local" do
      host = Krikri::Host.new("web1.example.com")
      Krikri::PluginManager.local_connection?(host, host.vars).must_equal(false)
    end

    it "still honors ansible_connection: local for any host name" do
      host = Krikri::Host.new("web1.example.com")
      host.vars["ansible_connection"] = JSON::Any.new("local")
      Krikri::PluginManager.local_connection?(host, host.vars).must_equal(true)
    end

    it "the passed vars decide only when the host's own vars are silent" do
      # Same-host (non-delegate) case: vars is the host's own merged
      # context, so a task-level `connection: local` override lands here.
      host = Krikri::Host.new("web1.example.com")
      vars = {"ansible_connection" => JSON::Any.new("local")}
      Krikri::PluginManager.local_connection?(host, vars).must_equal(true)
    end

    it "context_first lets a -e extra var outrank the host's own inventory connection (issue #1836)" do
      # The implicit gather's vars_context is the exec host's own merged
      # context, and ansible's extra-var layer tops the inventory's
      # ansible_connection there - so `-e ansible_connection=local` must
      # make the decision from vars even when the host's own inventory
      # var says ssh. The default stays host-first: a delegate_to task's
      # vars are a FOREIGN origin context that must keep losing to the
      # target host's own setting (issue #195's crash).
      host = Krikri::Host.new("web1.example.com")
      host.vars["ansible_connection"] = JSON::Any.new("ssh")
      vars = {"ansible_connection" => JSON::Any.new("local")}
      Krikri::PluginManager.local_connection?(host, vars, context_first: true).must_equal(true)
      Krikri::PluginManager.local_connection?(host, vars).must_equal(false)
    end
  end

  describe "play-level connection: local end to end (issue #684)" do
    it "runs a command task locally on an ssh-refusing inventory host" do
      recap = issue684_recap(run_playbook_issue684(<<-YAML))
        - hosts: all
          connection: local
          gather_facts: false
          tasks:
            - ansible.builtin.command: hostname
              changed_when: false
        YAML

      recap.must_include("ok=1")
      recap.must_include("unreachable=0")
      recap.must_include("failed=0")
    end

    it "still gathers facts locally under the play keyword on the same host" do
      recap = issue684_recap(run_playbook_issue684(<<-YAML))
        - hosts: all
          connection: local
          tasks:
            - ansible.builtin.command: hostname
              changed_when: false
        YAML

      recap.must_include("ok=2")
      recap.must_include("unreachable=0")
      recap.must_include("failed=0")
    end

    it "keeps a task-level connection: ssh remote against the play keyword" do
      # The task's own connection: keyword is that task's explicit choice
      # and stays unconditional (live-verified shape vs 2.19: the task
      # goes remote and UNREACHABLEs on the refused port).
      recap = issue684_recap(run_playbook_issue684(<<-YAML))
        - hosts: all
          connection: local
          gather_facts: false
          tasks:
            - ansible.builtin.command: hostname
              connection: ssh
              changed_when: false
        YAML

      recap.must_include("ok=0")
      recap.must_include("unreachable=1")
      recap.must_include("failed=0")
    end

    it "lets a play vars ansible_connection outrank the play keyword" do
      # Live-verified vs ansible-playbook 2.19: the play keyword ranks
      # BELOW play vars too.
      recap = issue684_recap(run_playbook_issue684(<<-YAML))
        - hosts: all
          connection: local
          gather_facts: false
          vars:
            ansible_connection: ssh
          tasks:
            - ansible.builtin.command: hostname
              changed_when: false
        YAML

      recap.must_include("ok=0")
      recap.must_include("unreachable=1")
      recap.must_include("failed=0")
    end

    it "keeps an inventory ansible_connection var above the play keyword" do
      # Ansible's vars-vs-keyword rule: an explicit inventory
      # ansible_connection wins over the play keyword (live-verified vs
      # 2.19: the entry keeps ssh'ing under a play `connection: local`).
      recap = issue684_recap(run_playbook_issue684(<<-YAML, "farhost ansible_host=127.0.0.1 ansible_port=1 ansible_user=root ansible_connection=ssh"))
        - hosts: all
          connection: local
          gather_facts: false
          tasks:
            - ansible.builtin.command: hostname
              changed_when: false
        YAML

      recap.must_include("ok=0")
      recap.must_include("unreachable=1")
      recap.must_include("failed=0")
    end
  end

  describe "a -e ansible_connection extra var reaches the implicit gather (issue #1836)" do
    # Extra vars are ansible's highest-precedence var layer and apply to
    # the implicit setup task exactly like to any other task, so
    # `-e ansible_connection=local` gathers locally even on an
    # ssh-refusing host (live-verified vs 2.21.5: ok=2, not unreachable).
    it "gathers locally under -e ansible_connection=local on an ssh-refusing host" do
      recap = issue684_recap(run_playbook_issue684(<<-YAML, extra_args: ["-e", "ansible_connection=local"]))
        - hosts: all
          gather_facts: true
          tasks:
            - ansible.builtin.ping:
        YAML

      recap.must_include("ok=2")
      recap.must_include("unreachable=0")
    end

    it "lets -e outrank an inventory ansible_connection=ssh for the gather" do
      recap = issue684_recap(run_playbook_issue684(<<-YAML, "farhost ansible_host=127.0.0.1 ansible_port=1 ansible_user=root ansible_connection=ssh", ["-e", "ansible_connection=local"]))
        - hosts: all
          gather_facts: true
          tasks:
            - ansible.builtin.ping:
        YAML

      recap.must_include("ok=2")
      recap.must_include("unreachable=0")
    end
  end
end

# Issue #1109: /var/tmp gets swept mid-run (systemd-tmpfiles on
# long-lived hosts), taking an already-staged become plugin binary with
# it. The engine trusted its per-process staging memo blindly and the
# next become task failed outright with
# "Error executing process: '/var/tmp/.krikri-playbook-.../plugins/command':
# No such file or directory" - while ansible-playbook, which stages a
# fresh copy for every task, runs the same playbook fine. The wipe task
# removes the SHARED per-user staging dir other tests' local become
# children exec from, a genuinely host-visible mutation, hence
# exclusive! (like the PATH-blanking specs).
#
# The wipe is scoped to THIS user's per-user dir on purpose. `exclusive!`
# quiesces only this process's test fibers; the sibling shards are separate
# OS processes, and an aws_ssm host stages its plugin binaries under
# /var/tmp/.krikri-playbook-ssm-user-<hash> - which a
# `/var/tmp/.krikri-playbook-*` wildcard deletes too. A detached async
# worker execs its plugin ~1-2s after launch, so a wildcard wipe that lands
# in that window makes the worker report
# "exec: /var/tmp/.../plugins/shell: not found" into its job file, and the
# polling controller (which only accepts a JSON status) runs the whole
# async budget and reports "Timeout exceeded" - the flake that hit the
# aws_ssm async become-password spec.
describe "a local become staging dir wiped mid-run (issue #1109)" do
  exclusive!
  # exclusive! quiesces only this process. The wipe below also runs under
  # the cross-process staging lock (taken by the become spec that asserts
  # on this same tree), so it cannot land between that spec's staging copy
  # and its exec/assert in a sibling shard (issue #2681).
  # State shared with after_all must be class level: the two hooks run on
  # different spec instances (lib/minitest spec.cr).
  @@ssm_staging_locked = false

  before_all do
    PluginSpecHelper.acquire_ssm_staging_lock
    @@ssm_staging_locked = true
  end
  after_all do
    if @@ssm_staging_locked
      @@ssm_staging_locked = false
      PluginSpecHelper.release_ssm_staging_lock
    end
  end

  it "re-stages the plugin binary and completes the run instead of failing the task" do
    # become_user is pinned to the invoking user (what the issue's repro
    # resolves via lookup('env', 'USER') - interpolated here so the test
    # never depends on $USER being set) and become_flags: '--login' pins
    # the one-shot local exec path, the only local path that stages.
    #
    # A unique username (through the same getpass env order krikri reads,
    # with become_user matching it so no sudo is needed) puts this run's
    # staging tree at a private /var/tmp/.krikri-playbook-<tag> path. The
    # wipe below is destructive: with the shared real user's tree it deleted
    # the plugins a sibling shard's ssh upload was writing, making rsync
    # fail mid-transfer and the scp fallback report an empty ssh transport
    # failure (issue #3594).
    user = PluginSpecHelper.unique_remote_user("k1109")
    env = {"LOGNAME" => user, "USER" => user, "LNAME" => user, "USERNAME" => user}
    staging_base = PluginSpecHelper.remote_staging_base(user)
    recap = issue684_recap(run_playbook_issue684(<<-YAML, "localhost ansible_connection=local", env: env))
      - hosts: all
        gather_facts: false
        tasks:
          - name: become run stages the plugin binary
            command: echo staged
            become: true
            become_user: '#{user}'
            become_flags: '--login'

          - name: target plugin cache is wiped
            shell: rm -rf /var/tmp/.krikri-playbook-#{Krikri::PluginManager.staging_dir_tag(user)}
            register: wipe
            until: wipe is success
            retries: 5
            delay: 1

          - name: become run after the cache is gone
            command: echo again
            become: true
            become_user: '#{user}'
            become_flags: '--login'
      YAML

    recap.must_include("ok=3")
    recap.must_include("changed=3")
    recap.must_include("unreachable=0")
    recap.must_include("failed=0")
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
  end
end

# Issue #1584: ansible starts its local module through `sh -c`, and a shell
# resets PWD to the working directory it inherits. krikri execs the plugin
# binary directly, so it has to hand the child the same PWD itself.
describe "Krikri::PluginManager.local_plugin_env" do
  serial! # mutates process-global ENV

  it "replaces a stale inherited PWD with the process's own working directory" do
    original = ENV["PWD"]?
    begin
      ENV["PWD"] = "/nonexistent-stale-directory"
      Krikri::PluginManager.local_plugin_env["PWD"].must_equal(Dir.current)
    ensure
      if original
        ENV["PWD"] = original
      else
        ENV.delete("PWD")
      end
    end
  end

  # Issue #1834: the same `sh -c` launch drops PS1 (bash, macOS's /bin/sh,
  # removes it from a non-interactive shell's environment), so ansible's
  # local module process never sees the controller's prompt.
  it "drops an inherited PS1 like ansible's shell launch does" do
    original = ENV["PS1"]?
    begin
      ENV["PS1"] = "x> "
      Krikri::PluginManager.local_plugin_env["PS1"].must_be_nil
    ensure
      if original
        ENV["PS1"] = original
      else
        ENV.delete("PS1")
      end
    end
  end
end

# Issue #3720: ansible-core's ssh plugin lists its host option vars as
# [inventory_hostname, ansible_host, ansible_ssh_host] and keeps the LAST
# entry found, so ansible_ssh_host outranks ansible_host and a null/non-string
# value must fall through instead of crashing the reboot dial.
describe "Krikri::PluginManager.get_connection_host" do
  it "prefers ansible_ssh_host over ansible_host" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_host"] = JSON::Any.new("192.0.2.1")
    host.vars["ansible_ssh_host"] = JSON::Any.new("127.0.0.1")
    Krikri::PluginManager.get_connection_host(host, host.vars).must_equal("127.0.0.1")
  end

  it "uses ansible_host when ansible_ssh_host is absent" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_host"] = JSON::Any.new("192.0.2.1")
    Krikri::PluginManager.get_connection_host(host, host.vars).must_equal("192.0.2.1")
  end

  it "falls back past a null, integer or empty ansible_host" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_ssh_host"] = JSON::Any.new("127.0.0.1")
    host.vars["ansible_host"] = JSON::Any.new(nil)
    Krikri::PluginManager.get_connection_host(host, host.vars).must_equal("127.0.0.1")

    host.vars["ansible_host"] = JSON::Any.new(12345_i64)
    Krikri::PluginManager.get_connection_host(host, host.vars).must_equal("127.0.0.1")

    host.vars["ansible_ssh_host"] = JSON::Any.new("")
    host.vars["ansible_host"] = JSON::Any.new(nil)
    Krikri::PluginManager.get_connection_host(host, host.vars).must_equal("h1")
  end

  it "reads host.vars when the passed context has no connection host" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_host"] = JSON::Any.new("192.0.2.1")
    host.vars["ansible_ssh_host"] = JSON::Any.new("127.0.0.1")
    Krikri::PluginManager.get_connection_host(host, Hash(String, JSON::Any).new).must_equal("127.0.0.1")
  end
end
