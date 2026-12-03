require "../minitest_helper"

private MODPROBE_BUILTIN = "/lib/modules/#{File.read("/proc/sys/kernel/osrelease").chomp}/modules.builtin"

private def fake_modprobe_dir : String
  PluginSpecHelper.tmp_path("modprobe-fake-bin")
end

# The module process's own PATH, so the plugin's get_bin_path equivalent
# resolves this shim the way real modprobe.py resolves whatever its PATH
# holds. Logging "$@" is what pins the argv the module built (in
# particular where check mode's -n landed), since a successful modprobe
# result carries no stdout; FAKE_MODPROBE_FAIL makes the shim refuse the
# way a real modprobe refuses, so the failure shape can be asserted
# without depending on the host's kernel.
private def modprobe_env(extra : Hash(String, String) = {} of String => String) : String
  env = {"PATH" => "#{fake_modprobe_dir}:#{ENV["PATH"]?}"}.merge(extra)
  env.to_json
end

# The argv the shim was last called with, for modprobe_env(FAKE_MODPROBE_LOG).
private def modprobe_argv_log : String
  PluginSpecHelper.tmp_path("modprobe-fake-argv")
end

private def logged_modprobe_argv : String
  File.read(modprobe_argv_log).lines.map(&.strip).reject(&.empty?).first
end

private def loaded_module_name : String?
  File.read("/proc/modules").each_line.map { |line| line.split.first? }.to_a.compact.first?
end

describe "modprobe plugin" do
  before_each do
    Dir.mkdir_p(fake_modprobe_dir)
    shim = File.join(fake_modprobe_dir, "modprobe")
    File.write(shim, <<-'SCRIPT')
    #!/bin/sh
    if [ -n "$FAKE_MODPROBE_LOG" ]; then
      printf '%s\n' "$*" >> "$FAKE_MODPROBE_LOG"
    fi
    if [ -n "$FAKE_MODPROBE_FAIL" ]; then
      printf '%s\n' "$FAKE_MODPROBE_FAIL" >&2
      exit 1
    fi
    SCRIPT
    File.chmod(shim, 0o755)
  end
  # AnsibleModule validates the argument spec before anything else
  # (before get_bin_path, before any state check) - verified live against
  # ansible-playbook with the modprobe binary hidden: the state
  # choice error still wins. podman-diff modprobe_edge_cases M2/M3/M9.
  it "fails with Ansible's missing-name arg-spec message" do
    result = PluginSpecHelper.run("modprobe", {"state" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails with Ansible's state choice message for an invalid state" do
    result = PluginSpecHelper.run("modprobe", {"name" => "krikri-notamodule", "state" => "loaded"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: loaded")
  end

  it "finds an already-loaded module via /proc/modules, dash-normalized (check-mode would-unload)" do
    loaded = loaded_module_name
    skip "no loaded modules visible in /proc/modules" unless loaded

    result = PluginSpecHelper.run(
      "modprobe",
      {"name" => loaded, "state" => "absent", "_ansible_check_mode" => "true", "_environment" => modprobe_env}
    )
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)

    dashed = loaded.gsub('_', '-')
    result2 = PluginSpecHelper.run(
      "modprobe",
      {"name" => dashed, "state" => "absent", "_ansible_check_mode" => "true", "_environment" => modprobe_env}
    )
    falsey?(result2["failed"]?.try(&.as_bool)).must_equal(true)
    result2["changed"].as_bool.must_equal(true)
  end

  # Issue #2277: check mode is not "report a change and skip the work".
  # modprobe.py's unload_module() builds `[modprobe_bin, "-r", name]` and
  # only APPENDS "-n" for check mode, so the dry run still runs - and its
  # failure still fails the task. module_loaded() counts a module from
  # modules.builtin as loaded, and a real `modprobe -r -n` on one of those
  # exits 1 with "modprobe: FATAL: Module <name> is builtin.", which is
  # exactly what the estenrye.cis_ubuntu_2004 role's squashfs task hit
  # (ansible fatal, krikri changed). The shim's log pins the argv.
  it "runs the unload dry run in check mode, with -n after the module name" do
    loaded = loaded_module_name
    skip "no loaded modules visible in /proc/modules" unless loaded

    result = PluginSpecHelper.run(
      "modprobe",
      {
        "name"                => loaded,
        "state"               => "absent",
        "_ansible_check_mode" => "true",
        "_environment"        => modprobe_env({"FAKE_MODPROBE_LOG" => modprobe_argv_log}),
      }
    )

    logged_modprobe_argv.must_equal("-r #{loaded} -n")
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails check mode with the dry run's own error instead of reporting changed" do
    loaded = loaded_module_name
    skip "no loaded modules visible in /proc/modules" unless loaded

    refused = "modprobe: FATAL: Module #{loaded} is builtin."
    result = PluginSpecHelper.run(
      "modprobe",
      {
        "name"                => loaded,
        "state"               => "absent",
        "_ansible_check_mode" => "true",
        "_environment"        => modprobe_env({"FAKE_MODPROBE_FAIL" => refused}),
      }
    )

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("#{refused}\n")
    result["rc"].as_i.must_equal(1)
    result["stderr_lines"].as_a.map(&.as_s).must_equal([refused])
    result["name"].as_s.must_equal(loaded)
    result["state"].as_s.must_equal("absent")
  end

  # load_module()'s own check-mode command is
  # `[modprobe_bin, "-n"] + [name] + shlex.split(params)` (the flag goes
  # BEFORE the name here), and a non-zero rc fails the task there too -
  # `modprobe -n <missing>` fails on every host, so krikri answered
  # `changed` for a load real ansible reports as fatal.
  it "runs the load dry run in check mode, with -n between the binary and the name" do
    result = PluginSpecHelper.run(
      "modprobe",
      {
        "name"                => "krikri-notamodule",
        "state"               => "present",
        "params"              => "numdummies=2",
        "_ansible_check_mode" => "true",
        "_environment"        => modprobe_env({"FAKE_MODPROBE_LOG" => modprobe_argv_log}),
      }
    )

    logged_modprobe_argv.must_equal("-n krikri-notamodule numdummies=2")
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails check mode's load with the dry run's own error" do
    refused = "modprobe: FATAL: Module krikri-notamodule not found in directory /lib/modules/test"
    result = PluginSpecHelper.run(
      "modprobe",
      {
        "name"                => "krikri-notamodule",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => modprobe_env({"FAKE_MODPROBE_FAIL" => refused}),
      }
    )

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("#{refused}\n")
    result["state"].as_s.must_equal("present")
  end

  # Real modprobe.py's module_loaded also scans
  # /lib/modules/$(uname -r)/modules.builtin (builtin modules count as
  # loaded); on a host without that file - typical container -
  # Ansible fails with the raw Python OSError text instead, which the
  # plugin reproduces but only on such a host (verified live via
  # podman-diff modprobe_edge_cases M1/M10).
  it "reports a never-loaded module as an absent no-op when modules.builtin exists" do
    skip "no #{MODPROBE_BUILTIN} on this host" unless File.exists?(MODPROBE_BUILTIN)

    result = PluginSpecHelper.run("modprobe", {"name" => "krikri-notamodule", "state" => "absent"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
  end

  # That OSError is raised inside module_loaded(), which real modprobe.py
  # exits through fail_json(msg=f"{e}", exception=traceback.format_exc(),
  # **self.result) - so the failure still carries the result property's
  # name/params/state (live-verified vs ansible-core 2.21.6 in a
  # container without modules.builtin: registered shape is changed,
  # failed, exception, msg, name, params, state). kpg's
  # multi-modprobe-chaos playbooks caught krikri dropping those three
  # keys (issue #1370). The probe-path override reproduces a container
  # without modules.builtin on a host that ships one.
  it "carries name/params/state on the missing modules.builtin OSError failure" do
    modprobe_present = !Process.find_executable("modprobe").nil? ||
                       %w[/sbin /usr/sbin /bin /usr/bin].any? { |dir| File::Info.executable?(File.join(dir, "modprobe")) }
    skip "no modprobe binary on this host" unless modprobe_present

    missing = PluginSpecHelper.tmp_path("modprobe-no-builtin", File.read("/proc/sys/kernel/osrelease").chomp, "modules.builtin")

    result = PluginSpecHelper.run(
      "modprobe",
      {"name" => "krikri-notamodule", "state" => "absent", "params" => "numdummies=2"},
      env: {"KRIKRI_MODPROBE_MODULES_BUILTIN" => missing}
    )

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("[Errno 2] No such file or directory: '#{missing}'")
    result["name"].as_s.must_equal("krikri-notamodule")
    result["params"].as_s.must_equal("numdummies=2")
    result["state"].as_s.must_equal("absent")
  end
end
