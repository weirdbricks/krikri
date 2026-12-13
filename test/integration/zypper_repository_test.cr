require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# Pins plugins/zypper_repository.cr's ported surface (issue #2636). The
# controller-side argspec table usually rejects bad arguments before the plugin
# runs, so these go through the plugin binary directly (the same way
# zypper_test.cr covers community.general.zypper), and the end-to-end
# transcripts - including everything behind a successful zypper probe - are
# pinned by test/fixtures/divergence/2636-*.
describe "zypper_repository plugin" do
  # A PATH with no zypper anywhere on it: the module's own get_bin_path
  # probe is the task's whole observable result there.
  private def without_zypper
    %w[/sbin /usr/sbin /usr/local/sbin].each do |dir|
      skip "#{dir}/zypper exists on this host, zypper cannot be hidden" if File::Info.executable?(File.join(dir, "zypper"))
    end
    "/nonexistent-krikri-zypper-path"
  end

  # A fake zypper that answers `--version` and `--xmlout repos` (no repos), so
  # a task gets past the probe and reaches the module's own guards.
  private def fake_zypper_path
    dir = PluginSpecHelper.tmp_path("zypper-repository-fake")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "zypper"), <<-SH)
      #!/bin/sh
      case "$*" in
        *--version*) echo "zypper 1.14.42" ;;
        *--xmlout*) exit 6 ;;
        *) exit 0 ;;
      esac
      SH
    File.chmod(File.join(dir, "zypper"), 0o755)
    dir
  end

  it "skips in check mode with the supports_check_mode=False message" do
    # basic.py's gate, after argument-spec validation and before main() - so
    # never a probe, and the message quotes the task's own spelling.
    result = PluginSpecHelper.run("zypper_repository", {
      "name"                 => "yewxfu",
      "_ansible_check_mode"  => "true",
      "_ansible_action_name" => "community.general.zypper_repository",
    }, env: {"PATH" => without_zypper})

    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "remote module (community.general.zypper_repository) does not support check mode")
    # exit_json(skipped=True, msg=...) carries neither changed nor failed; the
    # controller backfills both on the registered result.
    result.as_h.has_key?("changed").must_equal(false)
    result.as_h.has_key?("failed").must_equal(false)
  end

  it "rejects an unknown parameter with the spec-keys-then-alias wording" do
    result = PluginSpecHelper.run("zypper_repository", {
      "autorefresh"          => "false",
      "auto_ipmort_keys"     => "true",
      "_ansible_action_name" => "community.general.zypper_repository",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (community.general.zypper_repository) module: auto_ipmort_keys. " \
      "Supported parameters include: auto_import_keys, autorefresh, description, disable_gpg_check, " \
      "enabled, name, overwrite_multiple, priority, repo, runrefresh, state (refresh).")
  end

  it "fails an invalid state choice" do
    result = PluginSpecHelper.run("zypper_repository", {"name" => "yewxfu", "state" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, got: banana")
  end

  it "fails a non-empty non-numeric priority like parameters.py" do
    result = PluginSpecHelper.run("zypper_repository", {"name" => "yewxfu", "priority" => "tparwd"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'priority' is of type str and we were unable to convert to int: " \
      "\"'tparwd'\" cannot be converted to an int")
  end

  it "fails a non-boolean enabled like parameters.py" do
    result = PluginSpecHelper.run("zypper_repository", {"name" => "yewxfu", "enabled" => "nmsoro"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "argument 'enabled' is of type str and we were unable to convert to bool: " \
      "The value 'nmsoro' is not a valid boolean. Valid booleans include: ")
  end

  it "reports a bad refresh alias under its canonical autorefresh name" do
    result = PluginSpecHelper.run("zypper_repository", {"name" => "yewxfu", "refresh" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'autorefresh' is of type str")
  end

  it "fails the zypper probe before the module's own repo checks" do
    # main() calls get_zypper_version first, so even a task the module would
    # refuse on its own ("state=present requires repo") reports the missing
    # binary on a host without zypper - live-verified vs 2.21.6.
    result = PluginSpecHelper.run("zypper_repository",
      {"name" => "yewxfu"},
      env: {"PATH" => without_zypper})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "answers the module's own guards once the probe passes" do
    fake = fake_zypper_path
    result = PluginSpecHelper.run("zypper_repository",
      {"name" => "yewxfu"},
      env: {"PATH" => fake})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Module option state=present requires repo")

    absent = PluginSpecHelper.run("zypper_repository",
      {"state" => "absent"},
      env: {"PATH" => fake})

    absent["failed"].as_bool.must_equal(true)
    absent["msg"].as_s.must_equal("Alias or repo parameter required when state=absent")
  end
end
