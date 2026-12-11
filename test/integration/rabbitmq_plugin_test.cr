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

  # A binary on PATH is only the START of the module: the enabled-plugin
  # listing decides what changes, and an empty listing means every name in
  # `names:` gets enabled.
  it "enables a missing plugin once rabbitmq-plugins is on PATH" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-with-rabbitmq-plugins")
    Dir.mkdir_p(scratch)
    binary = File.join(scratch, "rabbitmq-plugins")
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(binary, 0o755)

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management"},
      env: {"PATH" => "#{scratch}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    result["enabled"].as_a.map(&.as_s).must_equal(["rabbitmq_management"])
    result["disabled"].as_a.must_be_empty
  end

  # RabbitMqPlugins.__init__'s prefix branch never calls get_bin_path, so a
  # tree with a bin/ or sbin/ directory is used as-is - and with no
  # rabbitmq-plugins inside it, run_command's own OSError branch is the
  # result (never a shell's "not found", and never a plain ok).
  it "runs the sbin binary of a prefix tree without probing PATH" do
    scratch = PluginSpecHelper.tmp_path("rabbitmq-prefix-sbin")
    prefix = File.join(scratch, "rabbitmq")
    Dir.mkdir_p(File.join(prefix, "sbin"))

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management", "prefix" => prefix},
      env: {"PATH" => "/nonexistent-krikri-rabbitmq-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Error executing command.")
    result["rc"].as_i.must_equal(2)
    result["cmd"].as_s.must_equal("#{prefix}/sbin/rabbitmq-plugins list -E -m")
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

# The module BODY (issue #2631)

# The module BODY (issue #2631): what community.rabbitmq.rabbitmq_plugin does
# once rabbitmq-plugins is found. The end-to-end transcripts against real
# ansible - every argv, result and failure shape - are pinned by
# test/fixtures/divergence/2631-rabbitmq-plugin-*, so these go through the
# plugin binary directly and assert the same decisions in isolation.
describe "rabbitmq_plugin plugin" do
  # A fake rabbitmq-plugins answering the three subcommands the module drives:
  # `list -E -m` prints the listing the test asked for, `enable`/`disable`
  # exit with the code it asked for. Every invocation is logged with each argv
  # element bracketed, so a test can assert the module's argument order, the
  # --<broker_state> flag, and that an empty plugin name stays its own element.
  private def fake_binary(listing : String, enable_rc : Int32 = 0, disable_rc : Int32 = 0) : {String, String}
    dir = PluginSpecHelper.tmp_path("rabbitmq-plugin-fake-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(dir)
    log = File.join(dir, "argv.log")
    binary = File.join(dir, "rabbitmq-plugins")
    File.write(binary, <<-SH)
      #!/bin/sh
      recorded=""
      for arg in "$@"; do
        recorded="$recorded [$arg]"
      done
      printf '%s\n' "$recorded" >> #{log}
      case "$1" in
        list) printf '#{listing}' ;;
        enable)
          if [ #{enable_rc} -ne 0 ]; then
            echo "enable refused" >&2
            exit #{enable_rc}
          fi
          ;;
        disable)
          if [ #{disable_rc} -ne 0 ]; then
            echo "disable refused" >&2
            exit #{disable_rc}
          fi
          ;;
      esac
      exit 0
      SH
    File.chmod(binary, 0o755)
    {dir, log}
  end

  private def argv_log(log : String) : Array(String)
    File.exists?(log) ? File.read_lines(log) : [] of String
  end

  it "disables the enabled plugins the names list leaves out, then enables the rest" do
    dir, log = fake_binary("rabbitmq_management\\nrabbitmq_shovel\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management,rabbitmq_peer_discovery_aws"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    result["enabled"].as_a.map(&.as_s).must_equal(["rabbitmq_peer_discovery_aws"])
    result["disabled"].as_a.map(&.as_s).must_equal(["rabbitmq_shovel"])
    argv_log(log).must_equal([
      " [list] [-E] [-m]",
      " [disable] [--online] [rabbitmq_shovel]",
      " [enable] [--online] [rabbitmq_peer_discovery_aws]",
    ])
  end

  it "leaves the other enabled plugins alone under new_only" do
    dir, log = fake_binary("rabbitmq_management\\nrabbitmq_shovel\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_shovel,rabbitmq_web_dispatch", "new_only" => "true"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    result["enabled"].as_a.map(&.as_s).must_equal(["rabbitmq_web_dispatch"])
    result["disabled"].as_a.must_be_empty
    argv_log(log).must_equal([" [list] [-E] [-m]", " [enable] [--online] [rabbitmq_web_dispatch]"])
  end

  # state=disabled has no " " guard (that one only keeps the enable pass from
  # disabling detail lines), so a listed name matching a detail line IS
  # disabled - verbatim, spaces and all.
  it "disables exactly the listed entries under state=disabled" do
    dir, log = fake_binary("rabbitmq_management\\nrabbitmq_shovel 3.12.0\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management,rabbitmq_shovel 3.12.0", "state" => "disabled"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    result["enabled"].as_a.must_be_empty
    result["disabled"].as_a.map(&.as_s).must_equal(["rabbitmq_management", "rabbitmq_shovel 3.12.0"])
    argv_log(log).must_equal([
      " [list] [-E] [-m]",
      " [disable] [--online] [rabbitmq_management]",
      " [disable] [--online] [rabbitmq_shovel 3.12.0]",
    ])
  end

  # The enable pass's own " " guard: a detail line in the listing is never
  # disabled just because the names list does not mention it.
  it "never disables a spaced detail line in the enable pass" do
    dir, log = fake_binary("rabbitmq_management\\nrabbitmq_shovel 3.12.0\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(false)
    result["enabled"].as_a.must_be_empty
    result["disabled"].as_a.must_be_empty
    argv_log(log).must_equal([" [list] [-E] [-m]"])
  end

  it "carries broker_state into the enable/disable flag" do
    dir, log = fake_binary("")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_peer_discovery_aws", "broker_state" => "offline"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    argv_log(log).must_equal([" [list] [-E] [-m]", " [enable] [--offline] [rabbitmq_peer_discovery_aws]"])
  end

  # RabbitMqPlugins._exec's force_exec_in_check_mode: only get_all's listing
  # runs under --check, but `enabled`/`disabled` (and changed) still report
  # what WOULD change.
  it "runs only the listing under --check" do
    dir, log = fake_binary("rabbitmq_shovel\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {
        "names"               => "rabbitmq_management",
        "_ansible_check_mode" => "true",
      },
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    result["enabled"].as_a.map(&.as_s).must_equal(["rabbitmq_management"])
    result["disabled"].as_a.map(&.as_s).must_equal(["rabbitmq_shovel"])
    argv_log(log).must_equal([" [list] [-E] [-m]"])
  end

  # get_all's `break if not plugin`: nothing after a blank line is part of the
  # listing at all.
  it "stops reading the listing at a blank line" do
    dir, log = fake_binary("rabbitmq_management\\n\\nrabbitmq_shovel\\n")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_shovel", "state" => "disabled"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(false)
    result["disabled"].as_a.must_be_empty
    argv_log(log).must_equal([" [list] [-E] [-m]"])
  end

  # names.split(',') keeps the trailing empty member (Python's own split), so
  # an empty plugin name is enabled as its own element.
  it "keeps a trailing empty name and the space after a comma" do
    dir, log = fake_binary("")

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_a, rabbitmq_b,"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["enabled"].as_a.map(&.as_s).must_equal(["rabbitmq_a", " rabbitmq_b", ""])
    argv_log(log).must_equal([
      " [list] [-E] [-m]",
      " [enable] [--online] [rabbitmq_a]",
      " [enable] [--online] [ rabbitmq_b]",
      " [enable] [--online] []",
    ])
  end

  # run_command(check_rc=True): a non-zero enable is a fail_json with the
  # stub's stderr as msg plus cmd/rc/stdout/stderr.
  it "reports a non-zero enable with run_command's failure shape" do
    dir, _log = fake_binary("", enable_rc: 3)

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_peer_discovery_aws"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("enable refused")
    result["rc"].as_i.must_equal(3)
    result["cmd"].as_s.must_equal("#{dir}/rabbitmq-plugins enable --online rabbitmq_peer_discovery_aws")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("enable refused\n")
  end

  it "reports a non-zero disable the same way" do
    dir, _log = fake_binary("rabbitmq_shovel\\n", disable_rc: 4)

    result = PluginSpecHelper.run("rabbitmq_plugin",
      {"names" => "rabbitmq_management"},
      env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("disable refused")
    result["rc"].as_i.must_equal(4)
    result["cmd"].as_s.must_equal("#{dir}/rabbitmq-plugins disable --online rabbitmq_shovel")
  end
end
