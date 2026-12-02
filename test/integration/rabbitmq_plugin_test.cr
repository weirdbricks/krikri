require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# Pins plugins/rabbitmq_plugin.cr's ported surface (issue #2228,
# mrlesmithjr.rabbitmq on rocky): community.rabbitmq.rabbitmq_plugin's
# AnsibleModule argument validation and main()'s
# get_bin_path("rabbitmq-plugins", required=True) probe. Real executes the
# module, so on a host without a RabbitMQ install that probe is the task's
# whole observable result - the engine used to answer with a graceful
# unavailable-module "skipping:" plus exit 4 instead.
describe "rabbitmq_plugin plugin argument validation" do
  it "fails without names" do
    result = PluginSpecHelper.run("rabbitmq_plugin", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: names")
  end

  it "fails an invalid state choice" do
    result = PluginSpecHelper.run("rabbitmq_plugin", {"names" => "rabbitmq_management", "state" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "value of state must be one of: enabled, disabled, got: banana")
  end

  it "fails an invalid broker_state choice" do
    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management", "broker_state" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "value of broker_state must be one of: online, offline, got: banana")
  end

  it "rejects an unknown parameter with the spec-keys-then-aliases wording" do
    result = PluginSpecHelper.run("rabbitmq_plugin", {
      "names"                => "rabbitmq_management",
      "bogus"                => "1",
      "_ansible_action_name" => "rabbitmq_plugin",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (rabbitmq_plugin) module: bogus. Supported parameters include: " \
      "broker_state, names, new_only, prefix, state (name).")
  end

  it "names an FQCN task's module by the spelling the task wrote" do
    result = PluginSpecHelper.run("rabbitmq_plugin", {
      "names"                => "rabbitmq_management",
      "_ansible_action_name" => "community.rabbitmq.rabbitmq_plugin",
      "_module_name"         => "community.rabbitmq.rabbitmq_plugin",
      "bogus"                => "1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "Unsupported parameters for (community.rabbitmq.rabbitmq_plugin) module: bogus.")
  end

  # AnsibleModule runs its required-argument check before the type/value
  # checks and appends UnsupportedError last, so a task carrying both a typo'd
  # key and no `names:` fails the required check.
  it "rejects a missing names ahead of an unsupported parameter" do
    result = PluginSpecHelper.run("rabbitmq_plugin", {"state" => "enabled", "bogus" => "1"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: names")
  end

  it "fails a non-boolean new_only with parameters.py wording" do
    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management", "new_only" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "argument 'new_only' is of type str and we were unable to convert to bool: " \
      "The value 'banana' is not a valid boolean. Valid booleans include: ")
  end
end

describe "rabbitmq_plugin executable probe" do
  it "fails the rabbitmq-plugins probe like real (issue #2228)" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-no-rabbitmq-plugins")
    Dir.mkdir_p(scratch)
    %w[/sbin /usr/sbin /usr/local/sbin].each do |dir|
      if File::Info.executable?(File.join(dir, "rabbitmq-plugins"))
        skip "#{dir}/rabbitmq-plugins exists on this host, it cannot be hidden"
      end
    end

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"name" => "rabbitmq_management"},
      env: {"PATH" => "#{scratch}:/nonexistent-krikri-rabbitmq-path"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_match(/\AFailed to find required executable "rabbitmq-plugins" in paths: /)
  end

  it "answers ok when rabbitmq-plugins is on PATH" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-with-rabbitmq-plugins")
    Dir.mkdir_p(scratch)
    binary = File.join(scratch, "rabbitmq-plugins")
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(binary, 0o755)

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management"},
      env: {"PATH" => "#{scratch}:/usr/bin:/bin"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(false)
  end

  # RabbitMqPlugins.__init__'s prefix branch never calls get_bin_path, so a
  # tree with a bin/ or sbin/ directory answers without consulting PATH.
  it "accepts a prefix with an sbin directory without probing PATH" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-prefix-sbin")
    prefix = File.join(scratch, "rabbitmq")
    Dir.mkdir_p(File.join(prefix, "sbin"))

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management", "prefix" => prefix},
      env: {"PATH" => "/nonexistent-krikri-rabbitmq-path"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(false)
  end

  it "fails a prefix with no bin or sbin directory with the module's own message" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-prefix-empty")
    prefix = File.join(scratch, "rabbitmq")
    Dir.mkdir_p(prefix)

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management", "prefix" => prefix},
      env: {"PATH" => "/nonexistent-krikri-rabbitmq-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("No binary folder in prefix #{prefix}")
  end
end

describe "rabbitmq_plugin resolution" do
  it "resolves the FQCN spelling to a real plugin" do
    playbook = Krikri::PlaybookParser.parse_string(
      "- name: issue 2228 repro play\n" \
      "  hosts: all\n" \
      "  tasks:\n" \
      "    - name: plugins\n" \
      "      community.rabbitmq.rabbitmq_plugin:\n" \
      "        name: rabbitmq_management\n"
    )
    playbook.plays[0].tasks.each do |task|
      task.unavailable_module.must_equal(nil)
    end
    # parse-time validate() is the source of the "uses unimplemented
    # plugin" console warning - a ported module must not appear there.
    Krikri::PlaybookParser.validate(playbook).must_equal([] of String)
  end
end
