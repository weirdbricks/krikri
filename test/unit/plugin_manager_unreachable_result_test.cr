require "../minitest_helper"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/host"

# Issue #3721: ansible-core wraps the action exception in AnsibleTaskError, so
# an unreachable task's stored result (what register:/failed_when: read) has
# "Task failed: " in msg. The console block is recomposed from stderr, which
# is why only the registered value diverged.
#
# Issue #3867: the registered result is ansible-core's UnifiedTaskResult
# shape - changed/exception/failed/msg/unreachable, with the exception
# placeholder and failed:false - and carries no transport stderr key; that
# detail stays on a private key for krikri's own display paths.
describe "Krikri::PluginManager unreachable result msg (plugin_manager_unreachable_result_test.cr)" do
  it "prefixes a connection-failure transfer result with Task failed:" do
    host = Krikri::Host.new("h1")
    host.vars["ansible_host"] = JSON::Any.new("127.0.0.1")
    detail = "ssh: connect to host 127.0.0.1 port 1: Connection refused"
    ex = Krikri::SSHManager::TransferFailureError.new("/in", "/out", "", detail, 255, "scp")

    result = Krikri::PluginManager.transfer_failure_result(ex, host.vars, host)

    result["msg"].as_s.must_equal("Task failed: Failed to connect to the host via scp: #{detail}")
    result["stderr"]?.must_be_nil
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["failed"].as_bool.must_equal(false)
    result["unreachable"].as_bool.must_equal(true)
    Krikri::PluginManager.unreachable_ssh_error(result).must_equal("Failed to connect to the host via scp: #{detail}")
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
    result["stderr"]?.must_be_nil
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["failed"].as_bool.must_equal(false)
    result["unreachable"].as_bool.must_equal(true)
  end

  # Issue #3724: the UNREACHABLE result dict has one owner (the private
  # unreachable_result builder); these pin each public seam's exact shape so
  # the wording and key set cannot drift between the staging verdicts, the
  # transport failure and the executor's inline rescues again.
  it "books a staging-dir refusal with the raw refusal detail under Task failed:" do
    host = Krikri::Host.new("h-staging-refusal")
    detail = "Refusing to use plugin staging dir /tmp/krikri-staging on h-staging-refusal: foreign-owned"
    ex = Krikri::PluginStagingRefusalError.new(detail)

    result = Krikri::PluginManager.staging_refusal_unreachable_result(ex, nil, host)

    result.as_h.keys.must_equal(["changed", "exception", "failed", "msg", "unreachable", "_ansible_ssh_error"])
    result["changed"].as_bool.must_equal(false)
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["failed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: #{detail}")
    result["unreachable"].as_bool.must_equal(true)
    Krikri::PluginManager.unreachable_ssh_error(result).must_equal(detail)
  end

  it "books a remote staging failure with the same shape as the local refusal" do
    host = Krikri::Host.new("h-remote-staging")
    ex = Krikri::SSHManager::RemoteStagingFailureError.new("mkdir: cannot create directory '/tmp/x': Read-only file system")

    result = Krikri::PluginManager.remote_staging_unreachable_result(ex, nil, host)

    result.as_h.keys.must_equal(["changed", "exception", "failed", "msg", "unreachable", "_ansible_ssh_error"])
    result["changed"].as_bool.must_equal(false)
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["failed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: #{ex.message}")
    result["unreachable"].as_bool.must_equal(true)
    Krikri::PluginManager.unreachable_ssh_error(result).must_equal(ex.message)
  end

  it "wraps the executor's inline transport rescues in Task failed: too" do
    host = Krikri::Host.new("h-bare-transport")
    host.vars["ansible_pipelining"] = JSON::Any.new(false)
    detail = "ssh: connect to host 127.0.0.1 port 22: Connection refused"

    result = Krikri::PluginManager.transport_unreachable_result(detail, host.vars, host)

    result.as_h.keys.must_equal(["changed", "exception", "failed", "msg", "unreachable", "_ansible_ssh_error"])
    result["changed"].as_bool.must_equal(false)
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["failed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Failed to connect to the host via ssh: #{detail}")
    result["unreachable"].as_bool.must_equal(true)
    Krikri::PluginManager.unreachable_ssh_error(result).must_equal(detail)
  end

  it "reads the transport detail from the private key or a legacy stderr key" do
    private_key = JSON.parse(%({"unreachable": true, "_ansible_ssh_error": "from private key"}))
    legacy_key = JSON.parse(%({"unreachable": true, "stderr": "from legacy stderr"}))
    neither = JSON.parse(%({"unreachable": true, "msg": "Task failed: no detail"}))

    Krikri::PluginManager.unreachable_ssh_error(private_key).must_equal("from private key")
    Krikri::PluginManager.unreachable_ssh_error(legacy_key).must_equal("from legacy stderr")
    Krikri::PluginManager.unreachable_ssh_error(neither).must_be_nil
  end
end
