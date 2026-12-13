require "../minitest_helper"

describe "ping plugin" do
  it "returns ping: pong by default" do
    result = PluginSpecHelper.run("ping", {} of String => String)

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Ansible's ping module wire carries ONLY {ping} - no changed (exit_json
    # passes none; the task executor backfills failed, changed onto the
    # registered result).
    result["changed"]?.must_equal(nil)
    result["ping"].as_s.must_equal("pong")
  end

  it "echoes a custom data: value" do
    result = PluginSpecHelper.run("ping", {"data" => "hello"})

    result["ping"].as_s.must_equal("hello")
  end

  it "fails with data: crash, Ansible's own deliberate-failure test path" do
    result = PluginSpecHelper.run("ping", {"data" => "crash"})

    result["failed"].as_bool.must_equal(true)
    # `data: crash` raises out of the module body, so real's AnsibleModule
    # top-level handler reports a module CRASH: the "Task failed: Module
    # failed: <str(exc)>" chain in msg, exception on the result, and a
    # backfilled changed (live-verified vs 2.21.6 through the registered
    # result; see test/fixtures/divergence/2626-ping-crash-result-shape).
    result["changed"].as_bool.must_equal(false)
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["msg"].as_s.must_equal("Task failed: Module failed: boom")
  end
end
