require "../minitest_helper"
require "../../src/krikri/base_plugin"

private class RemoteFileExistsProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false, msg: "probe")
  end

  def exists?(path : String) : Bool
    remote_file_exists?(path)
  end
end

private def remote_file_exists_probe(host_name : String, vars_json : String) : RemoteFileExistsProbe
  config = JSON.parse(%({"host": {"name": "#{host_name}", "user": "root", "port": 22}, "params": {}, "vars": #{vars_json}}))
  RemoteFileExistsProbe.new(config)
end

describe "BasePlugin#remote_file_exists?" do
  it "treats a directory as existing on both the local and ssh branches" do
    dir = PluginSpecHelper.tmp_path("remote-file-exists-dir")
    Dir.mkdir_p(dir)

    local_probe = remote_file_exists_probe("localhost", "{}")
    local_probe.exists?(dir).must_equal(true)
    local_probe.exists?(File.join(dir, "missing")).must_equal(false)

    shim = PluginSpecHelper.tmp_path("remote-file-exists-ssh")
    File.write(shim, <<-SH)
      #!/bin/sh
      for last do :; done
      exec /bin/sh -c "$last"
      SH
    File.chmod(shim, 0o755)
    vars = {
      "ansible_connection"     => "ssh",
      "ansible_host"           => "localhost",
      "ansible_user"           => "root",
      "ansible_ssh_executable" => shim,
    }.to_json
    remote_probe = remote_file_exists_probe("target", vars)

    # Ansible's _remote_file_exists is `test -e`, not `test -f`: a
    # directory exists to it just as it does to the local File.exists?.
    remote_probe.exists?(dir).must_equal(true)
    remote_probe.exists?(File.join(dir, "missing")).must_equal(false)
  end
end
