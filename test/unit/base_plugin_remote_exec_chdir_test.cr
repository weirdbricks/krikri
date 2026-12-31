require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "file_utils"

# Issue #3758: the SSH transport rebuilds an argv request into a shell string
# and applies chdir there, but a plain command string plus chdir used to drop
# the directory change and run in the remote login directory.
private class RemoteExecChdirProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  def run(command : String, chdir : String? = nil, argv : Array(String)? = nil) : String
    remote_exec(command, chdir: chdir, argv: argv)[:stdout]
  end
end

private def remote_exec_chdir_probe(ssh_executable : String) : RemoteExecChdirProbe
  host = {"name" => "remote-3758", "user" => "root", "port" => 22}
  vars = {
    "ansible_connection"     => "ssh",
    "ansible_ssh_executable" => ssh_executable,
  }
  config = JSON.parse({host: host, params: {} of String => String, vars: vars}.to_json)
  RemoteExecChdirProbe.new(config)
end

describe "BasePlugin#remote_exec chdir on the SSH string-command path" do
  it "runs a string command in the requested directory like the argv path" do
    fake_ssh = PluginSpecHelper.tmp_path("ssh-3758")
    File.write(fake_ssh, "#!/bin/sh\nfor last; do :; done\nexec /bin/sh -c \"$last\"\n")
    File.chmod(fake_ssh, 0o755)
    dir = PluginSpecHelper.tmp_path("chdir with space's")
    FileUtils.mkdir_p(dir)

    probe = remote_exec_chdir_probe(fake_ssh)
    probe.run("pwd", chdir: dir).strip.must_equal(File.realpath(dir))
  end
end
