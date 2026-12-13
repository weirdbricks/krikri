require "../minitest_helper"
require "../../src/krikri/plugin_manager"

# Issue #2509: `become_method` picks ansible's become PLUGIN, and that
# plugin builds the whole escalation command line. krikri only ever built
# sudo's, so aalaesar.backup_nextcloud's su task
#
#   become_method: su
#   become_user: www-data
#   become_flags: -s /bin/sh
#
# ran as `sudo -s /bin/sh -u www-data -- <plugin>`: sudo read that as "run
# the shell /bin/sh with the arguments -u www-data", and the task died in
# the transport ("/bin/sh: 0: cannot open www-data") where ansible
# escalated with su and ran the module as www-data.
describe "su become method" do
  it "defaults an unset or blank become_method to ansible's sudo" do
    Krikri::PluginManager.become_method_name(nil).must_equal("sudo")
    Krikri::PluginManager.become_method_name("").must_equal("sudo")
    Krikri::PluginManager.become_method_name("  ").must_equal("sudo")
    Krikri::PluginManager.sudo_become_method?(nil).must_equal(true)
    Krikri::PluginManager.su_become_method?("su").must_equal(true)
    Krikri::PluginManager.sudo_become_method?("su").must_equal(false)
  end

  it "builds su's own command line instead of sudo's" do
    # ansible's su plugin: `su <flags> <user> -c <command>`, the flags
    # inserted between the executable and the user (they are su's options,
    # never sudo's), and the whole command after -c one quoted word.
    Krikri::PluginManager.su_become_command("www-data", "/bin/sh -c 'php occ status'", "-s /bin/sh")
      .must_equal("su -s /bin/sh www-data -c #{Krikri::Shell.quote_arg("/bin/sh -c 'php occ status'")}")
    Krikri::PluginManager.su_become_command("deploy", "id", nil)
      .must_equal("su deploy -c id")
  end

  it "routes a remote su task through su, not through the sudo wrapper" do
    plugin_dir = Krikri::PluginManager.remote_plugin_dir(nil)
    target = Krikri::PluginManager.remote_plugin_target("command", true, "www-data", nil, nil, "-s /bin/sh", nil, nil, "su")
    target.starts_with?("su -s /bin/sh www-data -c ").must_equal(true)
    target.includes?("sudo").must_equal(false)
    target.includes?("#{plugin_dir}/command").must_equal(true)
    # The default method keeps the sudo wrapper it always had.
    Krikri::PluginManager.remote_plugin_target("command", true, "www-data", nil, nil, nil, nil, nil, "sudo")
      .must_equal("sudo -H -n -u www-data -- #{plugin_dir}/command")
  end

  it "escalates a plain command through su without sudo's -u/-- grammar" do
    wrapper = Krikri::PluginManager.become_shell_wrapper("true", true, "www-data", nil, nil, "-s /bin/sh", "su")
    wrapper[:via_stdin].must_equal(false)
    wrapper[:command].starts_with?("su -s /bin/sh www-data -c ").must_equal(true)
    wrapper[:command].includes?("sudo").must_equal(false)
  end

  it "spawns the local plugin under su with the BECOME-SUCCESS wrapper" do
    argv = Krikri::PluginManager.local_su_argv("www-data", "/opt/krikri/bin/plugins/command", "-s /bin/sh", "BECOME-SUCCESS-abc")
    # Flags first (su's own option), then the user, then -c.
    argv[0].must_equal("-s")
    argv[1].must_equal("/bin/sh")
    argv[2].must_equal("www-data")
    argv[3].must_equal("-c")
    # ansible's BecomeBase#_build_success_command shape: a /bin/sh -c that
    # echoes the marker before exec'ing the module.
    argv[4].must_equal("/bin/sh -c #{Krikri::Shell.quote_arg("echo BECOME-SUCCESS-abc ; exec /opt/krikri/bin/plugins/command")}")
  end

  it "strips only the become preamble from the plugin's output" do
    output = "BECOME-SUCCESS-abcdef\n{\"changed\": false}\n"
    Krikri::PluginManager.strip_su_become_success(output, "BECOME-SUCCESS-abcdef")
      .must_equal("{\"changed\": false}\n")
    # No marker (a plain plugin run) leaves the payload untouched.
    Krikri::PluginManager.strip_su_become_success("{\"changed\": false}", "BECOME-SUCCESS-abcdef")
      .must_equal("{\"changed\": false}")
  end

  it "words an expired become wait the way ansible's local connection does" do
    result = Krikri::PluginManager.su_become_timeout_result("", "Password:", nil)
    result["unreachable"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Timed out waiting for become success.\n>>> Standard Error\nPassword:")
    # A configured-but-unsent password adds ansible's own tail, and stdout
    # is reported first when there is any.
    with_password = Krikri::PluginManager.su_become_timeout_result("started", "Password:", "hunter2")
    with_password["msg"].as_s.must_equal(
      "Task failed: Timed out waiting for become success or become password prompt.\n>>> Standard Output\nstarted\n>>> Standard Error\nPassword:"
    )
  end

  it "recognizes su's localized password prompt" do
    Krikri::PluginManager.su_become_password_prompt?("Password:").must_equal(true)
    Krikri::PluginManager.su_become_password_prompt?("Password: ").must_equal(true)
    Krikri::PluginManager.su_become_password_prompt?("Mot de passe :").must_equal(true)
    Krikri::PluginManager.su_become_password_prompt?("密码：").must_equal(true)
    Krikri::PluginManager.su_become_password_prompt?("su: user www-data does not exist").must_equal(false)
  end

  it "keeps a non-sudo become task off the sudo-spawned daemon" do
    Krikri::PluginManager.daemon_eligible?("command", true).must_equal(true)
    Krikri::PluginManager.daemon_eligible?("command", true, nil, "sudo").must_equal(true)
    Krikri::PluginManager.daemon_eligible?("command", true, nil, "su").must_equal(false)
  end
end
