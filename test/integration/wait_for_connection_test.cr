require "../minitest_helper"

describe "wait_for_connection plugin" do
  it "succeeds immediately for a local connection, never reports changed" do
    # Real bug found benchmarking robertdebock.test_connection (round
    # 113): entirely unimplemented before, silently dropped.
    result = PluginSpecHelper.run("wait_for_connection", {} of String => String)

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Ansible's module wire carries no changed key (the controller backfills
    # changed: false); never `true` is the contract.
    (result["changed"]?.try(&.as_bool) || false).must_equal(false)
  end

  it "accepts connect_timeout/sleep/timeout params without erroring" do
    result = PluginSpecHelper.run("wait_for_connection", {
      "connect_timeout" => "5", "sleep" => "1", "timeout" => "60",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "skips msg-less under check mode for both spellings" do
    # Issue #2678: real's wait_for_connection action plugin returns
    # dict(skipped=True) under check mode - no msg key for either the
    # bare or the FQCN spelling (verified vs ansible-playbook 2.21.6:
    # registered {changed, failed, skipped}, and `r.msg` is undefined).
    # There is no "remote module (...) does not support check mode" text
    # to spelling-quote here, unlike wait_for; the plugin wire is the
    # bare skipped key with neither _module_name nor
    # _ansible_action_name leaking into a message.
    %w[wait_for_connection ansible.builtin.wait_for_connection].each do |spelling|
      result = PluginSpecHelper.run("wait_for_connection", {
        "_ansible_check_mode"  => "true",
        "_module_name"         => "ansible.builtin.wait_for_connection",
        "_ansible_action_name" => spelling,
        "timeout"              => "5",
      })

      truthy?(result["skipped"]?.try(&.as_bool)).must_equal(true)
      result["msg"]?.must_be_nil
      result.as_h.keys.must_equal(["skipped"])
    end
  end

  it "reports int()'s own ValueError wording for a non-numeric delay" do
    # Ansible's action plugin does int(self._task.args.get('delay')) before
    # any connection attempt, so a non-numeric value raises an uncaught
    # Python ValueError naming the VALUE. The task executor wraps it as
    # "Task failed: <exc>", which is the fatal msg (live-verified vs
    # 2.21.6). Issue #948.
    result = PluginSpecHelper.run("wait_for_connection", {
      "connect_timeout" => "5", "delay" => "oeuxgr", "sleep" => "1",
    })

    truthy?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("Task failed: invalid literal for int() with base 10: 'oeuxgr'")
  end

  # PluginSpecHelper always configures {"host" => {"name" => "localhost",
  # ...}} - and BasePlugin#local_connection? treats the host NAME
  # "localhost" as authoritative over any ansible_connection: var (see
  # its own comment), so every case here is necessarily a LOCAL-
  # connection run; there is no way to exercise this plugin's real SSH
  # retry-until-connect loop through this unit-style helper.
  #
  # Real bug found via GROG.reboot's own "Reboot host" -> "Wait for
  # host" sequence: this plugin used to run the same way every other
  # module does - uploaded to and executed ON the target, over the
  # exact connection it exists to wait for. The instant a real reboot
  # actually took the SSH connection down, the upload itself failed
  # outright ("Plugin execution failed on remote") instead of
  # patiently retrying - defeating the module's entire purpose. Fixed
  # by making it controller-only (plugin_manager.cr's
  # CONTROLLER_ONLY_PLUGINS, also excluded from the play's own
  # up-front batch-upload pass) and retrying the connection attempt
  # itself via BasePlugin#remote_exec - live-verified end to end
  # against a disposable Docker+sshd target: sshd down at task start,
  # brought up mid-wait (succeeds, picks it up on the next retry) and,
  # separately, never brought up at all (fails at the configured
  # timeout:, bounded, not hanging). See ROLES_TESTED.md's GROG.reboot
  # row for the exact timings from that live verification.
end
