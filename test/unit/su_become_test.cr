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
    # Pinned through remote_plugin_target: nil/blank keep the sudo wrapper,
    # "su" routes to su's own line (become_method_name/sudo_become_method?/
    # su_become_method? are private now - issue #3487).
    plugin_dir = Krikri::PluginManager.remote_plugin_dir(nil)
    [nil, "", "  "].each do |method|
      Krikri::PluginManager.remote_plugin_target("command", true, "www-data", nil, nil, nil, nil, nil, method)
        .must_equal("sudo -H -n -u www-data -- #{plugin_dir}/command")
    end
    Krikri::PluginManager.remote_plugin_target("command", true, "www-data", nil, nil, nil, nil, nil, "su")
      .starts_with?("su www-data -c ").must_equal(true)
  end

  it "builds su's own command line instead of sudo's" do
    # ansible's su plugin: `su <flags> <user> -c <command>`, the flags
    # inserted between the executable and the user (they are su's options,
    # never sudo's), and the whole command after -c one quoted word.
    Krikri::PluginManager.become_shell_wrapper("/bin/sh -c 'php occ status'", true, "www-data", nil, nil, "-s /bin/sh", "su")[:command]
      .must_equal("su -s /bin/sh www-data -c #{Krikri::Shell.quote_arg("/bin/sh -c #{Krikri::Shell.quote_arg("/bin/sh -c 'php occ status'")}")}")
    Krikri::PluginManager.become_shell_wrapper("id", true, "deploy", nil, nil, nil, "su")[:command]
      .must_equal("su deploy -c #{Krikri::Shell.quote_arg("/bin/sh -c id")}")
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

  # Issue #3487: local_su_argv/strip_su_become_success/su_become_timeout_result/
  # su_become_password_prompt? are private now, so their shapes are pinned
  # end-to-end through execute_plugin with a fake `su` on PATH instead of
  # direct calls. The fake logs its argv, then evals the -c payload (the
  # `/bin/sh -c 'echo MARKER ; exec <plugin>'` wrapper) so the real plugin
  # runs and its output flows back through the strip.
  describe "local su dispatch" do
    serial! # PATH is process-wide

    private def with_fake_su(body : String, &)
      shim_dir = PluginSpecHelper.tmp_path("fake-su")
      argv_log = File.join(shim_dir, "argv")
      FileUtils.rm_rf(shim_dir) if Dir.exists?(shim_dir)
      Dir.mkdir_p(shim_dir)
      File.write(File.join(shim_dir, "su"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> #{Krikri::Shell.single_quote(argv_log)}\n#{body}\n")
      File.chmod(File.join(shim_dir, "su"), 0o755)
      old_path = ENV["PATH"]?
      begin
        ENV["PATH"] = "#{shim_dir}:#{old_path}"
        yield argv_log
      ensure
        old_path ? (ENV["PATH"] = old_path) : ENV.delete("PATH")
        FileUtils.rm_rf(shim_dir)
      end
    end

    private def local_su_result(become_password : String? = nil) : JSON::Any
      host = Krikri::Host.new("localhost", "root", 22)
      host.vars["ansible_connection"] = JSON::Any.new("local")
      vars = {} of String => JSON::Any
      # www-data need not exist on this host: a non-admin list keeps the
      # local _fixup_perms2 pre-check (become_chown_failure_local) out.
      vars["ansible_admin_users"] = JSON::Any.new([JSON::Any.new("krikri-noadmin")])
      vars["ansible_become_password"] = JSON::Any.new(become_password) if become_password
      Krikri::PluginManager.execute_plugin(
        "ping", %({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {"data": "pong"}}), host, vars,
        true, "www-data", nil, "-s /bin/sh", nil, become_method: "su")
    end

    it "spawns the local plugin under su with the BECOME-SUCCESS wrapper and strips the preamble" do
      skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "ping"))
      result = nil.as(JSON::Any?)
      argv_line = ""
      with_fake_su(%(eval "$5")) do |argv_log|
        result = local_su_result
        argv_line = File.read(argv_log).strip
      end
      # Flags first (su's own option), then the user, then -c, then the
      # BecomeBase success wrapper: /bin/sh -c 'echo <marker> ; exec <plugin>'.
      argv_line.starts_with?("-s /bin/sh www-data -c /bin/sh -c ").must_equal(true)
      argv_line.includes?("echo BECOME-SUCCESS-").must_equal(true)
      argv_line.includes?(" ; exec ").must_equal(true)
      # The marker line was stripped: the result is the plugin's own JSON.
      r = result.as(JSON::Any)
      r["failed"]?.try(&.as_bool?).wont_equal(true)
    end

    it "words an expired become wait the way ansible's local connection does" do
      skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "ping"))
      result = nil.as(JSON::Any?)
      with_fake_su(%(printf 'started'; printf 'Password:' >&2; exec sleep 20)) do |_argv_log|
        result = local_su_result
      end
      r = result.as(JSON::Any)
      r["unreachable"].as_bool.must_equal(true)
      r["msg"].as_s.must_equal("Task failed: Timed out waiting for become success.\n>>> Standard Output\nstarted\n>>> Standard Error\nPassword:")
    end

    it "recognizes su's localized password prompt and sends the password once" do
      skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "ping"))
      result = nil.as(JSON::Any?)
      # Prompt (localized), consume one password line, then eval the wrapper.
      body = %(printf 'Mot de passe :' >&2; IFS= read -r _pw; eval "$5")
      with_fake_su(body) do |_argv_log|
        result = local_su_result("hunter2")
      end
      r = result.as(JSON::Any)
      r["ping"].as_s?.must_equal("pong")
    end
  end

  it "keeps a non-sudo become task off the sudo-spawned daemon" do
    Krikri::PluginManager.daemon_eligible?("command", true).must_equal(true)
    Krikri::PluginManager.daemon_eligible?("command", true, nil, "sudo").must_equal(true)
    Krikri::PluginManager.daemon_eligible?("command", true, nil, "su").must_equal(false)
  end
end
