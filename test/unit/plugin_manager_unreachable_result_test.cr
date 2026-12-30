require "../minitest_helper"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/host"

# Issue #3721: ansible-core wraps the action exception in AnsibleTaskError, so
# an unreachable task's stored result (what register:/failed_when: read) has
# "Task failed: " in msg. The console block is recomposed from stderr, which
# is why only the registered value diverged.
describe "Krikri::PluginManager unreachable result msg (plugin_manager_unreachable_result_test.cr)" do
  it "prefixes a connection-failure transfer result with Task failed:" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_host"] = JSON::Any.new("127.0.0.1")
    detail = "ssh: connect to host 127.0.0.1 port 1: Connection refused"
    ex = Krikri::SSHManager::TransferFailureError.new("/in", "/out", "", detail, 255, "scp")

    result = Krikri::PluginManager.transfer_failure_result(ex, host.vars, host)

    result["msg"].as_s.must_equal("Task failed: Failed to connect to the host via scp: #{detail}")
    result["stderr"].as_s.must_equal("Failed to connect to the host via scp: #{detail}")
    result["unreachable"].as_bool.must_equal(true)
  end

  it "prefixes the generic transport rescue's msg too" do
    skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "command"))
    shim = PluginSpecHelper.tmp_path("unreachable-result-fake-ssh")
    File.write(shim, "#!/bin/sh\necho 'ssh: connect to host 127.0.0.1 port 1: Connection refused' >&2\nexit 255\n")
    File.chmod(shim, 0o755)

    host = Krikri::Host.new("unreachable-#{Random::Secure.hex(4)}.invalid", "root", 2222)
    host.vars = {
      "ansible_host"               => JSON::Any.new("127.0.0.1"),
      "ansible_ssh_executable"     => JSON::Any.new(shim),
      "ansible_python_interpreter" => JSON::Any.new("/usr/bin/python3"),
    } of String => JSON::Any
    result = Krikri::PluginManager.execute_remote_plugin(
      "command", %({"params": {"_raw_params": "true"}}), host, host.vars, false, nil)
    result["msg"].as_s.must_equal("Task failed: Failed to connect to the host via ssh: ssh: connect to host 127.0.0.1 port 1: Connection refused")
    result["stderr"].as_s.must_equal("ssh: connect to host 127.0.0.1 port 1: Connection refused")
    result["unreachable"].as_bool.must_equal(true)
  end
end
