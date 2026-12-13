require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# Pins plugins/osx_defaults.cr's ported surface (issue #2238,
# ayltai.macos_setup on rocky): community.general.osx_defaults' AnsibleModule
# argument validation and OSXDefaults.__init__'s get_bin_path("defaults")
# probe. Real executes the module, so on a host without the macOS `defaults`
# binary that probe is the task's whole observable result - the engine used to
# answer with a graceful unavailable-module "skipping:" plus exit 4 instead.
describe "osx_defaults plugin argument validation" do
  it "fails state=present without a value" do
    result = PluginSpecHelper.run("osx_defaults", {"domain" => "com.apple.dock", "key" => "springboard-columns"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("state is present but all of the following are missing: value")
  end

  # required_if sits after the type/value checks and the unsupported-parameter
  # error is appended last, so a task carrying both a typo and no value: fails
  # the required_if check.
  it "rejects a missing value ahead of an unsupported parameter" do
    result = PluginSpecHelper.run("osx_defaults", {
      "key"   => "springboard-columns",
      "bogus" => "1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("state is present but all of the following are missing: value")
  end

  it "fails an invalid type choice" do
    result = PluginSpecHelper.run("osx_defaults",
      {"key" => "springboard-columns", "type" => "banana", "value" => "4"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "value of type must be one of: array, bool, boolean, date, dict, float, int, integer, string, got: banana")
  end

  it "fails an invalid state choice" do
    result = PluginSpecHelper.run("osx_defaults",
      {"key" => "springboard-columns", "state" => "banana", "value" => "4"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, list, present, got: banana")
  end

  it "fails an invalid dict_mode choice" do
    result = PluginSpecHelper.run("osx_defaults",
      {"key" => "panes", "type" => "dict", "dict_mode" => "banana", "value" => "{}"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of dict_mode must be one of: replace, add, got: banana")
  end

  it "fails a non-boolean check_type with parameters.py wording" do
    result = PluginSpecHelper.run("osx_defaults",
      {"key" => "springboard-columns", "value" => "4", "check_type" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "argument 'check_type' is of type str and we were unable to convert to bool: " \
      "The value 'banana' is not a valid boolean. Valid booleans include: ")
  end

  # state=list returns the current value through `defaults read`, so the
  # value: requirement does not apply to it.
  it "does not require a value for state=list" do
    result = PluginSpecHelper.run("osx_defaults", {
      "key"                  => "springboard-columns",
      "state"                => "list",
      "bogus"                => "1",
      "_ansible_action_name" => "osx_defaults",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported parameters for (osx_defaults) module: bogus.")
  end

  it "rejects an unknown parameter with the spec-keys wording" do
    result = PluginSpecHelper.run("osx_defaults", {
      "key"                  => "springboard-columns",
      "value"                => "4",
      "bogus"                => "1",
      "_ansible_action_name" => "osx_defaults",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (osx_defaults) module: bogus. Supported parameters include: " \
      "array_add, check_type, dict_mode, domain, host, key, path, state, type, value.")
  end

  it "names an FQCN task's module by the spelling the task wrote" do
    result = PluginSpecHelper.run("osx_defaults", {
      "key"                  => "springboard-columns",
      "value"                => "4",
      "_ansible_action_name" => "community.general.osx_defaults",
      "_module_name"         => "community.general.osx_defaults",
      "bogus"                => "1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "Unsupported parameters for (community.general.osx_defaults) module: bogus.")
  end
end

describe "osx_defaults executable probe" do
  it "fails the defaults probe like real (issue #2238)" do
    scratch = PluginSpecHelper.tmp_path("osx-defaults-no-defaults")
    Dir.mkdir_p(scratch)
    %w[/usr/bin /usr/local/bin /sbin /usr/sbin /usr/local/sbin].each do |dir|
      if File::Info.executable?(File.join(dir, "defaults"))
        skip "#{dir}/defaults exists on this host, it cannot be hidden"
      end
    end

    result = PluginSpecHelper.run("osx_defaults",
      {"domain" => "com.apple.dock", "key" => "springboard-columns", "type" => "int", "value" => "4"},
      env: {"PATH" => "#{scratch}:/nonexistent-krikri-osx-defaults-path"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Unable to locate defaults executable.")
  end

  it "answers ok when defaults is on the module's path" do
    scratch = PluginSpecHelper.tmp_path("osx-defaults-with-defaults")
    Dir.mkdir_p(scratch)
    binary = File.join(scratch, "defaults")
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(binary, 0o755)

    result = PluginSpecHelper.run("osx_defaults",
      {"domain" => "com.apple.dock", "key" => "springboard-columns", "type" => "int",
       "value" => "4", "path" => scratch},
      env: {"PATH" => "/nonexistent-krikri-osx-defaults-path"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(false)
  end

  # __init__ only probes plutil when the type needs it, and that probe comes
  # after the defaults one.
  it "fails a dict value whose plutil is missing with the module's own message" do
    scratch = PluginSpecHelper.tmp_path("osx-defaults-no-plutil")
    Dir.mkdir_p(scratch)
    binary = File.join(scratch, "defaults")
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(binary, 0o755)
    %w[/usr/bin /usr/local/bin /sbin /usr/sbin /usr/local/sbin].each do |dir|
      if File::Info.executable?(File.join(dir, "plutil"))
        skip "#{dir}/plutil exists on this host, it cannot be hidden"
      end
    end

    result = PluginSpecHelper.run("osx_defaults",
      {"domain" => "com.apple.finder", "key" => "FXInfoPanesExpanded", "type" => "dict",
       "value" => "{\"General\": true}", "path" => scratch},
      env: {"PATH" => "/nonexistent-krikri-osx-defaults-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to locate plutil executable (required for dict type).")
  end
end

describe "osx_defaults resolution" do
  it "resolves the bare and FQCN spellings to a real plugin" do
    playbook = Krikri::PlaybookParser.parse_string(
      "- name: issue 2238 repro play\n" \
      "  hosts: all\n" \
      "  tasks:\n" \
      "    - name: changes Launchpad grid columns\n" \
      "      osx_defaults:\n" \
      "        domain: com.apple.dock\n" \
      "        key: springboard-columns\n" \
      "        type: int\n" \
      "        value: \"4\"\n" \
      "    - name: qualified spelling\n" \
      "      community.general.osx_defaults:\n" \
      "        key: springboard-rows\n" \
      "        value: \"3\"\n"
    )
    playbook.plays[0].tasks.each do |task|
      task.unavailable_module.must_equal(nil)
    end
    # parse-time validate() is the source of the "uses unimplemented
    # plugin" console warning - a ported module must not appear there.
    Krikri::PlaybookParser.validate(playbook).must_equal([] of String)
  end
end
