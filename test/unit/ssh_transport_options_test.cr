require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ansible_config"
require "../../src/krikri/cli_options"
require "../../src/krikri/connection_settings"
require "../../src/krikri/ssh_manager"

# The ssh connection option sources ansible-core 2.21.6's ssh.py resolves
# outside the per-host variables: timeout (ansible_ssh_timeout/
# ansible_timeout, explicit -T, ANSIBLE_TIMEOUT/[defaults] timeout),
# ssh_args (ansible_ssh_args), ssh_common_args/ssh_extra_args and
# scp_extra_args env/ini layers, control_path/control_path_dir,
# scp_executable, and use_tty. Every argv is pure construction - no ssh
# process is dialled here.
private TRANSPORT_ENV_KEYS = %w[
  ANSIBLE_CONFIG
  ANSIBLE_TIMEOUT
  ANSIBLE_SSH_TIMEOUT
  ANSIBLE_SSH_ARGS
  ANSIBLE_SSH_COMMON_ARGS
  ANSIBLE_SSH_EXTRA_ARGS
  ANSIBLE_SCP_EXTRA_ARGS
  ANSIBLE_SCP_EXECUTABLE
  ANSIBLE_SSH_EXECUTABLE
  ANSIBLE_SSH_CONTROL_PATH
  ANSIBLE_SSH_CONTROL_PATH_DIR
  ANSIBLE_SSH_USETTY
]

private def with_transport_cfg(content : String, & : String ->)
  dir = PluginSpecHelper.tmp_path("ssh-transport-unit-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "ansible.cfg"), content)

  saved = {} of String => String
  TRANSPORT_ENV_KEYS.each do |key|
    saved[key] = ENV[key] if ENV.has_key?(key)
    ENV.delete(key)
  end
  saved_cli_timeout = Krikri::CliOptions.cli_timeout
  Krikri::CliOptions.cli_timeout = nil
  ENV["ANSIBLE_CONFIG"] = File.join(dir, "ansible.cfg")

  begin
    Krikri::AnsibleConfig.base_dir = dir
    yield dir
  ensure
    Krikri::CliOptions.cli_timeout = saved_cli_timeout
    Krikri::AnsibleConfig.base_dir = Dir.current
    TRANSPORT_ENV_KEYS.each do |key|
      if value = saved[key]?
        ENV[key] = value
      else
        ENV.delete(key)
      end
    end
  end
end

private def transport_host(vars : Hash(String, String) = {} of String => String) : Krikri::Host
  host = Krikri::Host.new("web1", "root", 22)
  host.vars = vars.transform_values { |value| JSON::Any.new(value) }
  host
end

describe "ssh transport option resolution" do
  exclusive!

  it "resolves ansible_timeout and ansible_ssh_timeout into ConnectTimeout" do
    with_transport_cfg("[defaults]\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host,
        {"ansible_timeout" => JSON::Any.new(7_i64)} of String => JSON::Any)
      conn.timeout.must_equal(7)
      argv = Krikri::SSHManager.ssh_argv("/cp", nil, 22, "root", "h", ["true"], timeout: conn.timeout)
      argv.join(' ').includes?("ConnectTimeout=7").must_equal(true)

      # ansible_ssh_timeout outranks ansible_timeout (playbook magic list order).
      conn2 = Krikri::ConnectionSettings.resolve(transport_host,
        {"ansible_ssh_timeout" => JSON::Any.new("5"), "ansible_timeout" => JSON::Any.new(7_i64)} of String => JSON::Any)
      conn2.timeout.must_equal(5)
    end
  end

  it "falls back to ANSIBLE_TIMEOUT and [defaults] timeout below the variables" do
    with_transport_cfg("[defaults]\ntimeout = 4\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      conn.timeout.must_equal(4)
      ENV["ANSIBLE_TIMEOUT"] = "8"
      Krikri::ConnectionSettings.resolve(transport_host, nil).timeout.must_equal(8)
      # ansible_ssh_timeout env is ignored by 2.21.6 (PlayContext keyword
      # preempts the plugin's env/ini layers); it must not override.
      ENV.delete("ANSIBLE_TIMEOUT")
      ENV["ANSIBLE_SSH_TIMEOUT"] = "9"
      Krikri::ConnectionSettings.resolve(transport_host, nil).timeout.must_equal(4)
    end
  end

  it "uses ansible_ssh_args to replace the default ssh_args" do
    with_transport_cfg("[defaults]\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host,
        {"ansible_ssh_args" => JSON::Any.new("-o KrikriArg=1")} of String => JSON::Any)
      conn.ssh_args.must_equal("-o KrikriArg=1")
      argv = Krikri::SSHManager.ssh_argv("/cp", nil, 22, "root", "h", ["true"], ssh_args: conn.ssh_args)
      argv.join(' ').includes?("-o KrikriArg=1").must_equal(true)
      argv.join(' ').includes?("ControlPersist=60s").must_equal(false)
    end
  end

  it "resolves ssh_common_args/ssh_extra_args/scp_extra_args from env and ini" do
    with_transport_cfg("[ssh_connection]\nssh_common_args = -o CommonIni=1\nssh_extra_args = -o ExtraIni=2\nscp_extra_args = -o ScpIni=3\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      conn.ssh_extra_options.must_equal(["-o", "CommonIni=1", "-o", "ExtraIni=2"])
      conn.scp_extra_options.must_equal(["-o", "CommonIni=1", "-o", "ScpIni=3"])
    end
    with_transport_cfg("[ssh_connection]\nssh_common_args = -o CommonIni=1\n") do
      ENV["ANSIBLE_SSH_COMMON_ARGS"] = "-o CommonEnv=4"
      ENV["ANSIBLE_SSH_EXTRA_ARGS"] = "-o ExtraEnv=5"
      ENV["ANSIBLE_SCP_EXTRA_ARGS"] = "-o ScpEnv=6"
      conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      conn.ssh_extra_options.must_equal(["-o", "CommonEnv=4", "-o", "ExtraEnv=5"])
      conn.scp_extra_options.must_equal(["-o", "CommonEnv=4", "-o", "ScpEnv=6"])
    end
  end

  it "keeps ssh_extra_args out of scp unless it is scp_extra_args" do
    conn = Krikri::ConnectionSettings.resolve(transport_host,
      {"ansible_ssh_common_args" => JSON::Any.new("-o Common=1"),
       "ansible_ssh_extra_args"  => JSON::Any.new("-o Extra=2"),
       "ansible_scp_extra_args"  => JSON::Any.new("-o Scp=3")} of String => JSON::Any)
    conn.ssh_extra_options.must_equal(["-o", "Common=1", "-o", "Extra=2"])
    conn.scp_extra_options.must_equal(["-o", "Common=1", "-o", "Scp=3"])
  end

  it "resolves control_path and control_path_dir from vars/env/ini" do
    with_transport_cfg("[ssh_connection]\ncontrol_path = /tmp/ini-cp\ncontrol_path_dir = /tmp/ini-cpd\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      conn.control_path.must_equal("/tmp/ini-cp")
      conn.control_path_dir.must_equal("/tmp/ini-cpd")
      vars_conn = Krikri::ConnectionSettings.resolve(transport_host,
        {"ansible_control_path"     => JSON::Any.new("/tmp/var-cp"),
         "ansible_control_path_dir" => JSON::Any.new("/tmp/var-cpd")} of String => JSON::Any)
      vars_conn.control_path.must_equal("/tmp/var-cp")
      vars_conn.control_path_dir.must_equal("/tmp/var-cpd")
      ENV["ANSIBLE_SSH_CONTROL_PATH"] = "/tmp/env-cp"
      ENV["ANSIBLE_SSH_CONTROL_PATH_DIR"] = "/tmp/env-cpd"
      env_conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      env_conn.control_path.must_equal("/tmp/env-cp")
      env_conn.control_path_dir.must_equal("/tmp/env-cpd")
    end
  end

  it "resolves scp_executable and omits -S when it is configured" do
    with_transport_cfg("[ssh_connection]\nscp_executable = /opt/bin/scp\n") do
      conn = Krikri::ConnectionSettings.resolve(transport_host, nil)
      conn.scp_executable.must_equal("/opt/bin/scp")
      argv = Krikri::SSHManager.scp_argv("/cp", nil, 22, "root", "h", ["/l", "[h]:/r"],
        ssh_executable: "/opt/bin/ssh", scp_executable: conn.scp_executable)
      argv.first.must_equal("/opt/bin/scp")
      argv.includes?("-S").must_equal(false)
    end
  end

  it "brackets every scp host and shell-quotes the remote path" do
    Krikri::SSHManager.scp_remote_target("::1", "/tmp/a b").must_equal("[::1]:'/tmp/a b'")
    Krikri::SSHManager.scp_remote_target("127.0.0.1", "/tmp/plain").must_equal("[127.0.0.1]:/tmp/plain")
  end

  it "resolves use_tty from var/env/ini with a true default" do
    with_transport_cfg("[ssh_connection]\nusetty = False\n") do
      Krikri::ConnectionSettings.resolve(transport_host, nil).use_tty?.must_equal(false)
      ENV["ANSIBLE_SSH_USETTY"] = "True"
      Krikri::ConnectionSettings.resolve(transport_host, nil).use_tty?.must_equal(true)
      var_conn = Krikri::ConnectionSettings.resolve(transport_host,
        {"ansible_ssh_use_tty" => JSON::Any.new("false")} of String => JSON::Any)
      var_conn.use_tty?.must_equal(false)
    end
  end
end
