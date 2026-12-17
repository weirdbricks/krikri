require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# Issue #2983: ansible's ssh connection plugin gives ssh a local pty on
# stdin for every command that pipelines no data (`pty.openpty()`,
# `stdin=slave`), so `-tt` copies the local termios (OPOST/ONLCR, ECHO,
# ICANON, ISIG, baud) into the remote pty request. Without it isatty(0) is
# false and ssh sends an empty mode list, leaving the remote pty at speed 0
# with all those flags off.
describe "Krikri::SSHManager local stdin pty (issue #2983)" do
  it "gives ssh a local pty on stdin with cooked termios modes" do
    dir = PluginSpecHelper.tmp_path("ssh-stdin-pty-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    stub = File.join(dir, "report-tty")
    File.write(stub, <<-SCRIPT)
      #!/bin/sh
      if [ -t 0 ]; then
        echo "stdin=tty"
        stty -a <&0
      else
        echo "stdin=pipe"
      fi
      SCRIPT
    File.chmod(stub, 0o755)

    result = Krikri::SSHManager.exec(
      "192.0.2.1", "root", "true",
      timeout: 10, extra_args: ["-tt"], ssh_executable: stub)

    result[:exit_code].must_equal(0)
    result[:stdout].must_include("stdin=tty")
    result[:stdout].must_include("isig icanon")
    result[:stdout].must_include("onlcr")
  end

  it "keeps exec_script's stdin a plain pipe because the script travels there" do
    dir = PluginSpecHelper.tmp_path("ssh-script-pipe-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    stub = File.join(dir, "report-tty")
    File.write(stub, <<-SCRIPT)
      #!/bin/sh
      if [ -t 0 ]; then
        echo "stdin=tty"
      else
        echo "stdin=pipe"
      fi
      cat >/dev/null
      SCRIPT
    File.chmod(stub, 0o755)

    result = Krikri::SSHManager.exec_script(
      "192.0.2.1", "root", "echo hi",
      timeout: 10, ssh_executable: stub)

    result[:exit_code].must_equal(0)
    result[:stdout].must_include("stdin=pipe")
  end
end
