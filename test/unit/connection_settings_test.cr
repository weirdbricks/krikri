require "../minitest_helper"
require "../../src/krikri/connection_settings"
require "../../src/krikri/task_batcher"
require "../../src/krikri/playbook_parser"

private def conn_host(name : String, user : String? = nil, port : Int32? = nil,
                      vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new) : Krikri::Host
  host = Krikri::Host.new(name, user, port)
  host.vars = vars
  host
end

private def jv(value : String) : JSON::Any
  JSON::Any.new(value)
end

# Pins the two config-env connection settings (the ANSIBLE_REMOTE_USER /
# ANSIBLE_PRIVATE_KEY_FILE forms of ansible's DEFAULT_REMOTE_USER /
# PRIVATE_KEY_FILE) to the given values for the duration of the block,
# restoring the surrounding environment afterwards. Empty means unset,
# exactly as ansible's ssh plugin treats it (`if self.user:` /
# `elif key := self.get_option('private_key_file')`).
private def with_config_env(remote_user : String, private_key_file : String, &)
  previous_user = ENV["ANSIBLE_REMOTE_USER"]?
  previous_key = ENV["ANSIBLE_PRIVATE_KEY_FILE"]?
  ENV["ANSIBLE_REMOTE_USER"] = remote_user
  ENV["ANSIBLE_PRIVATE_KEY_FILE"] = private_key_file
  begin
    yield
  ensure
    if previous_user
      ENV["ANSIBLE_REMOTE_USER"] = previous_user
    else
      ENV.delete("ANSIBLE_REMOTE_USER")
    end
    if previous_key
      ENV["ANSIBLE_PRIVATE_KEY_FILE"] = previous_key
    else
      ENV.delete("ANSIBLE_PRIVATE_KEY_FILE")
    end
  end
end

describe Krikri::ConnectionSettings do
  # Several tests here pin/inspect the ANSIBLE_REMOTE_USER /
  # ANSIBLE_PRIVATE_KEY_FILE environment (process-wide state).
  serial!

  it "falls back to the host's inventory identity when no connection vars are set" do
    with_config_env("", "") do
      host = conn_host("web1", "admin", 2222)
      conn = Krikri::ConnectionSettings.resolve(host, nil)
      conn.user.must_equal("admin")
      conn.port.must_equal(2222)
      conn.conn_host.must_equal("web1")
      conn.identity_file.must_be_nil
      conn.password.must_be_nil
      conn.common_args.must_equal([] of String)
      conn.extra_args.must_equal([] of String)
    end
  end

  it "falls back to the local user, not root, when no user is set anywhere (issue #679)" do
    host = conn_host("web1")
    conn = Krikri::ConnectionSettings.resolve(host, nil)
    conn.user.must_equal(Krikri::ConnectionSettings.default_connection_user)
    conn.user.wont_equal("root") unless Krikri::ConnectionSettings.default_connection_user == "root"
  end

  it "separates the local-user fallback from an explicit remote_user option" do
    with_config_env("", "") do
      fallback = Krikri::ConnectionSettings.resolve(conn_host("web1"), nil)
      fallback.user_is_explicit?.must_equal(false)
      fallback.explicit_user.must_be_nil

      explicit = Krikri::ConnectionSettings.resolve(
        conn_host("web1"), {"ansible_user" => jv("root")} of String => JSON::Any)
      explicit.user_is_explicit?.must_equal(true)
      explicit.explicit_user.must_equal("root")
    end
  end

  it "resolves the default connection user from the process's own uid" do
    with_config_env("", "") do
      expected = System::User.find_by?(id: LibC.getuid.to_s).try(&.username) ||
                 ENV["USER"]? || "root"
      Krikri::ConnectionSettings.default_connection_user.must_equal(expected)
    end
  end

  it "takes user/port/host/key/password/args from the task's vars first" do
    vars = {
      "ansible_user"                 => jv("invuser"),
      "ansible_port"                 => JSON::Any.new(2223),
      "ansible_host"                 => jv("10.9.8.7"),
      "ansible_ssh_private_key_file" => jv("/inv/id_rsa"),
      "ansible_ssh_pass"             => jv("invpass"),
      "ansible_ssh_common_args"      => jv("-o A=1"),
      "ansible_ssh_extra_args"       => jv("-o B=2"),
    } of String => JSON::Any
    host = conn_host("web1", "admin", 2222, vars)
    task_vars = {
      "ansible_user"                 => jv("taskuser"),
      "ansible_port"                 => JSON::Any.new(2202),
      "ansible_host"                 => jv("10.0.0.9"),
      "ansible_ssh_private_key_file" => jv("/task/id_ed25519"),
      "ansible_ssh_pass"             => jv("taskpass"),
      "ansible_ssh_common_args"      => jv("-o PubkeyAuthentication=no -o C='x y'"),
      "ansible_ssh_extra_args"       => jv("-o D=4"),
    } of String => JSON::Any
    conn = Krikri::ConnectionSettings.resolve(host, task_vars)
    conn.user.must_equal("taskuser")
    conn.port.must_equal(2202)
    conn.conn_host.must_equal("10.0.0.9")
    conn.identity_file.must_equal("/task/id_ed25519")
    conn.password.must_equal("taskpass")
    conn.common_args.must_equal(["-o", "PubkeyAuthentication=no", "-o", "C=x y"])
    conn.extra_args.must_equal(["-o", "D=4"])
    _ = vars
  end

  it "honors the deprecated ansible_ssh_* spellings when the canonical names are absent" do
    host = conn_host("web1", "invuser", 2222)
    conn = Krikri::ConnectionSettings.resolve(host, {
      "ansible_ssh_user" => jv("legacyuser"),
      "ansible_ssh_port" => JSON::Any.new(2203),
      "ansible_ssh_host" => jv("10.0.0.8"),
    } of String => JSON::Any)
    conn.user.must_equal("legacyuser")
    conn.port.must_equal(2203)
    conn.conn_host.must_equal("10.0.0.8")
  end

  # Ansible resolves each connection option with a last-entry-wins loop
  # (ConfigManager._loop_entries) over the plugin's flat vars name list
  # [canonical, deprecated] against one merged task-vars dict, so the
  # deprecated spelling wins whenever it is present at all - even from a
  # LOWEST-precedence source (role defaults) against a canonical name from
  # the inventory or the play vars. tyranron.coreos_bootstrap's
  # `ansible_ssh_user: core` default is exactly that shape (issue #887):
  # ansible dialed core@ and went UNREACHABLE while this engine dialed the
  # inventory user and got further.
  it "lets the deprecated ansible_ssh_* spelling beat the canonical name from any tier (issue #887)" do
    host = conn_host("web1", "invuser", 2222, {
      "ansible_user"     => jv("invuser"),
      "ansible_host"     => jv("10.0.0.1"),
      "ansible_port"     => JSON::Any.new(2222),
      "ansible_ssh_user" => jv("core"),
      "ansible_ssh_host" => jv("10.0.0.8"),
      "ansible_ssh_port" => JSON::Any.new(2203),
    } of String => JSON::Any)
    conn = Krikri::ConnectionSettings.resolve(host, {
      "ansible_user" => jv("taskuser"),
      "ansible_port" => JSON::Any.new(2202),
      "ansible_host" => jv("10.0.0.9"),
    } of String => JSON::Any)
    conn.user.must_equal("core")
    conn.conn_host.must_equal("10.0.0.8")
    conn.port.must_equal(2203)
  end

  it "still prefers a task-tier canonical var over nothing but yields to a host-tier alias (issue #887)" do
    host = conn_host("web1", "invuser", 2222, {"ansible_ssh_user" => jv("core")} of String => JSON::Any)
    conn = Krikri::ConnectionSettings.resolve(host, {"ansible_user" => jv("taskuser")} of String => JSON::Any)
    conn.user.must_equal("core")
  end

  it "ignores unrendered template values (the pre-pass's raw-vars view)" do
    host = conn_host("web1", "invuser", 2222)
    conn = Krikri::ConnectionSettings.resolve(host, {
      "ansible_user" => jv("{{ deploy_user }}"),
      "ansible_port" => jv("{{ deploy_port }}"),
    } of String => JSON::Any)
    conn.user.must_equal("invuser")
    conn.port.must_equal(2222)
  end

  it "keys the spec on (user, host, port) the way the upload/daemon caches do" do
    host = conn_host("web1", "invuser", 2222, {"ansible_host" => jv("10.0.0.9")} of String => JSON::Any)
    conn = Krikri::ConnectionSettings.resolve(host, {"ansible_user" => jv("taskuser")} of String => JSON::Any)
    conn.spec_key.must_equal("taskuser@10.0.0.9:2222")
  end

  it "fingerprints differ whenever any connection option differs" do
    host = conn_host("web1", "invuser", 2222)
    a = Krikri::ConnectionSettings.resolve(host, {"ansible_ssh_pass" => jv("pw")} of String => JSON::Any)
    b = Krikri::ConnectionSettings.resolve(host, {"ansible_ssh_pass" => jv("pw"), "ansible_ssh_common_args" => jv("-o X=1")} of String => JSON::Any)
    c = Krikri::ConnectionSettings.resolve(host, {"ansible_ssh_private_key_file" => jv("/k")} of String => JSON::Any)
    a.fingerprint.wont_equal(b.fingerprint)
    a.fingerprint.wont_equal(c.fingerprint)
  end

  # ANSIBLE_REMOTE_USER / ANSIBLE_PRIVATE_KEY_FILE (issue #1067) - the
  # env forms of ansible's DEFAULT_REMOTE_USER / PRIVATE_KEY_FILE. They
  # sit BELOW every user/key variable and ABOVE the ssh defaults:
  # ConfigManager resolves an option's vars tier before its env tier
  # (verified 2.21.6 - an inventory ansible_user still wins over
  # ANSIBLE_REMOTE_USER), and with nothing anywhere ssh picks its own
  # default user/identities, so an env value is what gets used then.
  describe "config env settings (issue #1067)" do
    it "falls back to ANSIBLE_REMOTE_USER only when no user variable is set" do
      with_config_env("envuser", "") do
        conn = Krikri::ConnectionSettings.resolve(conn_host("web1"), nil)
        conn.user.must_equal("envuser")
        Krikri::ConnectionSettings.default_connection_user.must_equal("envuser")

        host = conn_host("web1", nil, nil, {"ansible_user" => jv("invuser")} of String => JSON::Any)
        Krikri::ConnectionSettings.resolve(host, nil).user.must_equal("invuser")

        conn = Krikri::ConnectionSettings.resolve(conn_host("web1"),
          {"ansible_ssh_user" => jv("taskuser")} of String => JSON::Any)
        conn.user.must_equal("taskuser")
      end
    end

    it "falls back to ANSIBLE_PRIVATE_KEY_FILE only when no key variable is set" do
      with_config_env("", "/env/id_ed25519") do
        Krikri::ConnectionSettings.resolve(conn_host("web1"), nil)
          .identity_file.must_equal("/env/id_ed25519")

        host = conn_host("web1", nil, nil, {"ansible_private_key_file" => jv("/inv/id_ecdsa")} of String => JSON::Any)
        Krikri::ConnectionSettings.resolve(host, nil).identity_file.must_equal("/inv/id_ecdsa")

        conn = Krikri::ConnectionSettings.resolve(conn_host("web1"),
          {"ansible_ssh_private_key_file" => jv("/task/id_rsa")} of String => JSON::Any)
        conn.identity_file.must_equal("/task/id_rsa")
      end
    end

    it "honors the canonical ansible_private_key_file spelling, with the deprecated one beating it" do
      with_config_env("", "") do
        canonical = conn_host("web1", nil, nil, {"ansible_private_key_file" => jv("/inv/id_ecdsa")} of String => JSON::Any)
        Krikri::ConnectionSettings.resolve(canonical, nil).identity_file.must_equal("/inv/id_ecdsa")

        # ssh.py's vars list is [ansible_private_key_file,
        # ansible_ssh_private_key_file] with last-entry-wins, so the
        # deprecated spelling outranks the canonical one.
        both = conn_host("web1", nil, nil, {
          "ansible_private_key_file"     => jv("/inv/id_ecdsa"),
          "ansible_ssh_private_key_file" => jv("/inv/id_rsa"),
        } of String => JSON::Any)
        Krikri::ConnectionSettings.resolve(both, nil).identity_file.must_equal("/inv/id_rsa")
      end
    end
  end

  describe "resolve_play" do
    it "lets play vars outrank inventory host vars for the connection keys" do
      host = conn_host("web1", "invuser", 2222,
        {
          "ansible_user"  => jv("invuser"),
          "ansible_host"  => jv("10.0.0.1"),
          "ansible_port"  => JSON::Any.new(2222),
          "unrelated_var" => jv("keep"),
        } of String => JSON::Any)
      play_vars = {
        "ansible_user" => jv("playuser"),
        "ansible_port" => JSON::Any.new(2204),
      } of String => JSON::Any
      conn = Krikri::ConnectionSettings.resolve_play(host, play_vars)
      conn.user.must_equal("playuser")
      conn.port.must_equal(2204)
      # The play set no ansible_host - the inventory's must survive.
      conn.conn_host.must_equal("10.0.0.1")
    end

    it "keeps the inventory identity when the play sets nothing" do
      host = conn_host("web1", "invuser", 2222, {"ansible_host" => jv("10.0.0.1")} of String => JSON::Any)
      conn = Krikri::ConnectionSettings.resolve_play(host, {"unrelated" => jv("x")} of String => JSON::Any)
      conn.user.must_equal("invuser")
      conn.port.must_equal(2222)
      conn.conn_host.must_equal("10.0.0.1")
    end

    # Issue #3543: the play-start upload pre-pass resolves connection vars
    # before any task's vars context exists, so a templated inventory
    # ansible_host/ansible_port (lookup('env', ...)) must render here.
    it "renders templated inventory connection vars" do
      previous = ENV["KRIKRI_TEST_OPS_NODE_IP"]?
      ENV["KRIKRI_TEST_OPS_NODE_IP"] = "127.0.0.1"
      begin
        host = conn_host("dirless-ops", "root", nil,
          {
            "ansible_host" => jv("{{ lookup('env', 'KRIKRI_TEST_OPS_NODE_IP') }}"),
            "ansible_port" => jv("{{ 39124 }}"),
          } of String => JSON::Any)
        conn = Krikri::ConnectionSettings.resolve_play(host, nil)
        conn.conn_host.must_equal("127.0.0.1")
        conn.port.must_equal(39124)
      ensure
        if previous
          ENV["KRIKRI_TEST_OPS_NODE_IP"] = previous
        else
          ENV.delete("KRIKRI_TEST_OPS_NODE_IP")
        end
      end
    end
  end

  describe "connection_sig" do
    it "is empty when no options are set" do
      Krikri::SSHManager.connection_sig(nil, [] of String, nil).must_equal("")
    end

    it "differs when the identity file, args, or password presence differ" do
      base = Krikri::SSHManager.connection_sig(nil, [] of String, nil)
      with_key = Krikri::SSHManager.connection_sig("/k", [] of String, nil)
      with_args = Krikri::SSHManager.connection_sig(nil, ["-o", "BatchMode=yes"], nil)
      with_pw = Krikri::SSHManager.connection_sig(nil, [] of String, "pw")
      base.wont_equal(with_key)
      base.wont_equal(with_args)
      base.wont_equal(with_pw)
      Krikri::SSHManager.connection_sig("/k", [] of String, nil)
        .must_equal(Krikri::SSHManager.connection_sig("/k", [] of String, nil))
    end

    # Issue #1483: a different ssh client is a different connection path,
    # so an existing ControlMaster (and a resident daemon keyed on the
    # same signature) must not be reused after a task switches it.
    it "differs when the ssh executable differs" do
      base = Krikri::SSHManager.connection_sig(nil, [] of String, nil)
      with_exe = Krikri::SSHManager.connection_sig(nil, [] of String, nil, "/opt/wrap/ssh")
      base.wont_equal(with_exe)
      Krikri::SSHManager.connection_sig(nil, [] of String, nil, "/opt/wrap/ssh")
        .must_equal(Krikri::SSHManager.connection_sig(nil, [] of String, nil, "/opt/wrap/ssh"))
    end

    # Issue #2984: raw passes -tt per exec; ansible's control path is created
    # from host/port/user and appends -tt to the command separately, so raw
    # must ride the master gather_facts opened rather than start a second
    # one (whose first-contact known_hosts warning would land in raw's stderr).
    it "ignores per-session pseudo-tty flags" do
      base = Krikri::SSHManager.connection_sig(nil, [] of String, nil)
      Krikri::SSHManager.connection_sig(nil, ["-tt"], nil).must_equal(base)
      Krikri::SSHManager.connection_sig(nil, ["-t"], nil).must_equal(base)
      Krikri::SSHManager.connection_sig(nil, ["-T"], nil).must_equal(base)
      Krikri::SSHManager.connection_sig(nil, ["-tt", "-o", "BatchMode=yes"], nil)
        .must_equal(Krikri::SSHManager.connection_sig(nil, ["-o", "BatchMode=yes"], nil))
    end
  end

  describe "split_ssh_args" do
    it "splits plain words and keeps quoted spans (including spaces) intact" do
      Krikri::ConnectionSettings.split_ssh_args("-o A=1 -o 'B=x y' -o \"C=z w\"").must_equal(
        ["-o", "A=1", "-o", "B=x y", "-o", "C=z w"])
    end

    it "handles backslash escapes and empty input" do
      Krikri::ConnectionSettings.split_ssh_args("a\\ b").must_equal(["a b"])
      Krikri::ConnectionSettings.split_ssh_args(nil).must_equal([] of String)
      Krikri::ConnectionSettings.split_ssh_args("").must_equal([] of String)
    end

    it "returns a fresh array per call (no shared-state leaks)" do
      a = Krikri::ConnectionSettings.split_ssh_args("-o X=1")
      b = Krikri::ConnectionSettings.split_ssh_args("-o X=1")
      a.must_equal(b)
      a.wont_be_same_as(b)
    end
  end

  it "lets a play-level connection password outrank the inventory's" do
    host = conn_host("web1", "invuser", 2222,
      {"ansible_ssh_pass" => jv("invpass")} of String => JSON::Any)
    conn = Krikri::ConnectionSettings.resolve_play(host, {"ansible_ssh_pass" => jv("playpass")} of String => JSON::Any)
    conn.password.must_equal("playpass")
  end

  it "fingerprints differ when common_args or extra_args differ" do
    host = conn_host("web1", "invuser", 2222)
    base = Krikri::ConnectionSettings.resolve(host, nil)
    with_common = Krikri::ConnectionSettings.resolve(host, {"ansible_ssh_common_args" => jv("-o X=1")} of String => JSON::Any)
    with_extra = Krikri::ConnectionSettings.resolve(host, {"ansible_ssh_extra_args" => jv("-o Y=2")} of String => JSON::Any)
    base.fingerprint.wont_equal(with_common.fingerprint)
    base.fingerprint.wont_equal(with_extra.fingerprint)
    with_common.fingerprint.wont_equal(with_extra.fingerprint)
  end

  # Issue #1483: ansible's ssh plugin spawns whatever
  # ansible_ssh_executable names (a jump-host wrapper in the reported
  # case) instead of the `ssh` on PATH, so it is a per-task connection
  # option like the user/key/args above - not a process-wide default.
  it "resolves ansible_ssh_executable from the task vars, then the inventory" do
    previous = ENV["ANSIBLE_SSH_EXECUTABLE"]?
    ENV.delete("ANSIBLE_SSH_EXECUTABLE")
    begin
      host = conn_host("web1", nil, nil,
        {"ansible_ssh_executable" => jv("/inv/ssh-wrapper")} of String => JSON::Any)
      Krikri::ConnectionSettings.resolve(host, nil).ssh_executable.must_equal("/inv/ssh-wrapper")

      task_vars = {"ansible_ssh_executable" => jv("/task/ssh-wrapper")} of String => JSON::Any
      Krikri::ConnectionSettings.resolve(host, task_vars).ssh_executable.must_equal("/task/ssh-wrapper")

      # No variable anywhere leaves ansible's own default (bare `ssh`),
      # represented as nil so the spawn sites keep using PATH.
      Krikri::ConnectionSettings.resolve(conn_host("web1"), nil).ssh_executable.must_be_nil
    ensure
      ENV["ANSIBLE_SSH_EXECUTABLE"] = previous if previous
    end
  end

  it "falls back to ANSIBLE_SSH_EXECUTABLE only when no variable is set" do
    previous = ENV["ANSIBLE_SSH_EXECUTABLE"]?
    ENV["ANSIBLE_SSH_EXECUTABLE"] = "/env/ssh-wrapper"
    begin
      Krikri::ConnectionSettings.resolve(conn_host("web1"), nil)
        .ssh_executable.must_equal("/env/ssh-wrapper")

      host = conn_host("web1", nil, nil,
        {"ansible_ssh_executable" => jv("/inv/ssh-wrapper")} of String => JSON::Any)
      Krikri::ConnectionSettings.resolve(host, nil).ssh_executable.must_equal("/inv/ssh-wrapper")
    ensure
      if previous
        ENV["ANSIBLE_SSH_EXECUTABLE"] = previous
      else
        ENV.delete("ANSIBLE_SSH_EXECUTABLE")
      end
    end
  end

  it "fingerprints differ when the ssh executable differs" do
    host = conn_host("web1", "invuser", 2222)
    base = Krikri::ConnectionSettings.resolve(host, nil)
    with_exe = Krikri::ConnectionSettings.resolve(host,
      {"ansible_ssh_executable" => jv("/opt/wrapper/ssh")} of String => JSON::Any)
    base.fingerprint.wont_equal(with_exe.fingerprint)
  end
end

describe Krikri::SSHManager do
  it "keys daemon unavailability per connection signature, not just (host, user, port, become)" do
    host = "192.0.2.11"
    Krikri::SSHManager.daemon_unavailable?(host, "root", 22, nil, "sigA").must_equal(false)
    Krikri::SSHManager.daemon_unavailable?(host, "root", 22, nil, "sigB").must_equal(false)
    # Marking one signature unavailable must not poison the other.
    process = Process.new("sleep", ["30"])
    Krikri::SSHManager.seed_daemon_process_for_spec(host, "root", 22, nil, process, "sigA")
    Krikri::SSHManager.clear_daemon_for_spec(host, "root", 22, nil, "sigA")
    Krikri::SSHManager.daemon_unavailable?(host, "root", 22, nil, "sigB").must_equal(false)
    Krikri::SSHManager.clear_daemon_for_spec(host, "root", 22, nil, "sigB")
  end
end

describe Krikri::TaskBatcher do
  it "solos a task whose own vars set connection variables" do
    tasks_yaml = <<-YAML
      - name: a
        ansible.builtin.command: echo one
      - name: switch
        ansible.builtin.command: echo two
        vars:
          ansible_user: other
      - name: c
        ansible.builtin.command: echo three
      YAML
    playbook = Krikri::PlaybookParser.parse_string("- hosts: x\n  tasks:\n" + tasks_yaml.split("\n").map { |line| "  #{line}" }.join("\n"))
    groups = Krikri::TaskBatcher.plan(playbook.plays[0].tasks)
    groups.any? { |group| group.map(&.name).includes?("switch") && group.size > 1 }.must_equal(false)
  end
end

describe "Krikri::ConnectionSettings (aws_ssm)" do
  serial!

  it "resolves the SSM settings, raw connection name and staging identity" do
    host = conn_host("web1", "admin")
    host.vars["ansible_connection"] = jv("amazon.aws.aws_ssm")
    host.vars["ansible_aws_ssm_instance_id"] = jv("i-0123456789")
    host.vars["ansible_aws_ssm_region"] = jv("us-east-2")

    conn = Krikri::ConnectionSettings.resolve(host, nil)

    conn.ssm?.must_equal(true)
    conn.connection_type.must_equal("amazon.aws.aws_ssm")
    conn.host_name.must_equal("web1")
    conn.staging_user.must_equal("ssm-user")
    ssm = conn.ssm || raise "expected SSM settings"
    ssm.target.must_equal("i-0123456789")
    ssm.region.must_equal("us-east-2")
  end

  it "leaves an ordinary ssh host on its own staging identity" do
    conn = Krikri::ConnectionSettings.resolve(conn_host("web1", "admin"), nil)

    conn.ssm?.must_equal(false)
    conn.connection_type.must_be_nil
    conn.staging_user.must_equal("admin")
    conn.ssm.must_be_nil
  end

  it "uses the controller username as the SSM become baseline, not ansible_user" do
    settings = Krikri::SsmSettings.new("i-0123456789")
    conn = Krikri::ConnectionSettings.new(
      "i-0123456789", "root", nil, nil, nil, [] of String, [] of String,
      host_name: "web1", connection_type: "aws_ssm", ssm: settings)
    conn.become_baseline_user.must_equal(Krikri::ConnectionSettings.controller_username)
    conn.become_baseline_user.wont_equal("root") unless Krikri::ConnectionSettings.controller_username == "root"

    ssh = Krikri::ConnectionSettings.new(
      "host", "deploy", nil, nil, nil, [] of String, [] of String)
    ssh.become_baseline_user.must_equal("deploy")
  end

  it "sees -e extra vars in the play-level pre-pass resolution" do
    previous = Krikri::RunOptions.extra_vars
    begin
      Krikri::RunOptions.extra_vars = {
        "ansible_connection" => jv("amazon.aws.aws_ssm"),
      } of String => JSON::Any
      host = conn_host("web1", "admin")
      host.vars["ansible_aws_ssm_instance_id"] = jv("i-0123456789")

      conn = Krikri::ConnectionSettings.resolve_play(host, nil)

      conn.ssm?.must_equal(true)
      conn.connection_type.must_equal("amazon.aws.aws_ssm")
      ssm = conn.ssm || raise "expected SSM settings"
      ssm.target.must_equal("i-0123456789")
    ensure
      Krikri::RunOptions.extra_vars = previous
    end
  end

  it "lets -e outrank a play-level ansible_connection var" do
    previous = Krikri::RunOptions.extra_vars
    begin
      Krikri::RunOptions.extra_vars = {
        "ansible_connection" => jv("local"),
      } of String => JSON::Any
      host = conn_host("web1", "admin")
      play_vars = {"ansible_connection" => jv("ssh")} of String => JSON::Any

      conn = Krikri::ConnectionSettings.resolve_play(host, play_vars)

      conn.connection_type.must_equal("local")
    ensure
      Krikri::RunOptions.extra_vars = previous
    end
  end
end

describe "Krikri::TaskBatcher (aws_ssm)" do
  it "solos a task whose own vars flip ansible_connection to SSM" do
    tasks_yaml = <<-YAML
      - name: a
        ansible.builtin.command: echo one
      - name: switch
        ansible.builtin.command: echo two
        vars:
          ansible_connection: amazon.aws.aws_ssm
      - name: c
        ansible.builtin.command: echo three
      YAML
    playbook = Krikri::PlaybookParser.parse_string("- hosts: x\n  tasks:\n" + tasks_yaml.split("\n").map { |line| "  #{line}" }.join("\n"))
    groups = Krikri::TaskBatcher.plan(playbook.plays[0].tasks)
    groups.any? { |group| group.map(&.name).includes?("switch") && group.size > 1 }.must_equal(false)
  end
end
