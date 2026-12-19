require "../minitest_helper"
require "../../src/krikri/connection_settings"
require "../../src/krikri/ssh_manager"

private def shell_exec_test_stub(dir : String, name : String, consume_stdin : Bool) : {String, String}
  script = File.join(dir, name)
  log = File.join(dir, "#{name}.argv")
  body = "#!/bin/sh\nprintf '%s\\n' \"$@\" > #{log}\n"
  body += "cat >/dev/null\n" if consume_stdin
  File.write(script, body)
  File.chmod(script, 0o755)
  {script, log}
end

private def shell_exec_test_host(shell_executable : String?) : Krikri::ConnectionSettings
  host = Krikri::Host.new("target", "root", 22)
  vars = Hash(String, JSON::Any).new
  if exe = shell_executable
    vars["ansible_shell_executable"] = JSON::Any.new(exe)
    host.vars = vars
  end
  Krikri::ConnectionSettings.resolve(host, vars)
end

describe "SSH remote shell executable (issue #3048)" do
  serial! # pins ANSIBLE_EXECUTABLE for the default-resolution case

  it "wraps remote commands in /bin/sh -c by default like ansible" do
    Krikri::SSHManager.wrap_remote_command("echo hi")
      .must_equal("/bin/sh -c 'echo hi'")
  end

  it "uses ansible_shell_executable for remote command wrapping" do
    dir = PluginSpecHelper.tmp_path("ssh-shell-exec-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    stub, log = shell_exec_test_stub(dir, "ssh", false)
    conn = shell_exec_test_host("/bin/bash")

    result = Krikri::SSHManager.exec(
      "192.0.2.1", "root", "echo hi",
      timeout: 10, fresh_connection: true,
      ssh_executable: stub, connection: conn)

    result[:exit_code].must_equal(0)
    File.read(log).lines.last.must_equal("/bin/bash -c 'echo hi'")
  end

  it "passes a raw command through untouched when the shell wrap is disabled" do
    dir = PluginSpecHelper.tmp_path("ssh-shell-raw-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    stub, log = shell_exec_test_stub(dir, "ssh", false)
    conn = shell_exec_test_host("/bin/bash")

    result = Krikri::SSHManager.exec(
      "192.0.2.1", "root", "echo hi",
      timeout: 10, fresh_connection: true,
      ssh_executable: stub, connection: conn, wrap_command: false)

    result[:exit_code].must_equal(0)
    File.read(log).lines.last.must_equal("echo hi")
  end

  it "runs exec_script through the connection shell with -s" do
    dir = PluginSpecHelper.tmp_path("ssh-shell-script-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    stub, log = shell_exec_test_stub(dir, "ssh", true)
    conn = shell_exec_test_host("/bin/bash")

    result = Krikri::SSHManager.exec_script(
      "192.0.2.1", "root", "echo hi",
      timeout: 10, ssh_executable: stub, connection: conn)

    result[:exit_code].must_equal(0)
    argv = File.read(log).lines
    argv[-2].must_equal("/bin/bash")
    argv[-1].must_equal("-s")
  end

  it "wraps the persistent daemon launch through the shell executable" do
    Krikri::SSHManager.daemon_remote_command("/p/command", nil, false, nil, "/bin/bash")
      .must_equal("/bin/bash -c 'unset PS1; '\\''/p/command'\\'' --daemon'")
  end

  it "resolves ansible_shell_executable over ANSIBLE_EXECUTABLE and /bin/sh" do
    previous = ENV["ANSIBLE_EXECUTABLE"]?
    begin
      ENV["ANSIBLE_EXECUTABLE"] = "/env/shell"
      shell_exec_test_host(nil).shell_executable.must_equal("/env/shell")
      shell_exec_test_host("/bin/bash").shell_executable.must_equal("/bin/bash")

      ENV.delete("ANSIBLE_EXECUTABLE")
      shell_exec_test_host(nil).shell_executable.must_equal("/bin/sh")
    ensure
      previous ? (ENV["ANSIBLE_EXECUTABLE"] = previous) : ENV.delete("ANSIBLE_EXECUTABLE")
    end
  end
end
