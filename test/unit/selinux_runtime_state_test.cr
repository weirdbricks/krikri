require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# Pins plugins/selinux.cr's runtime-state branch against
# ansible.posix.selinux: with the runtime DISABLED, a state of
# enforcing/permissive can reach the kernel only on the next boot, so
# real warns "Reboot is required to set SELinux state to '<state>'" -
# which the controller prints as "[WARNING]: ..." after the PLAY RECAP -
# and exits with reboot_required=true (issue #340: os_hardening-style
# state: permissive tasks on SELinux-runtime-disabled hosts are silent
# in krikri while real prints the warning). Every success exit also
# carries `reboot_required`, false when no reboot is pending.
#
# The libselinux import gate is satisfied the same way real's respawn
# would be: this suite's host carries python3-libselinux, but a host
# without it (CI images, containers) would stop every case at the gate
# before the runtime branch - real respawns onto a system interpreter
# there, so the plugin must not fail on the gate alone. Point the
# gate's interpreter probe at a stub python that imports cleanly.
private def selinux_gate_stub_dir : String
  scratch = File.join(Dir.tempdir, "krikri-selinux-gate-#{Process.pid}")
  Dir.mkdir_p(scratch)
  # Discovery walks INTERPRETER_FALLBACK in order and picks python3.13
  # first, so shadowing only `python3` still reaches a real versioned
  # interpreter on hosts where that interpreter lacks the bindings.
  %w[python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python3].each do |name|
    stub = File.join(scratch, name)
    File.write(stub, "#!/bin/sh\nexit 0\n") unless File.exists?(stub)
    File.chmod(stub, 0o755)
  end
  scratch
end

private def selinux_gate_env : Hash(String, String)
  return {} of String => String if selinux_bindings_importable?
  {"PATH" => "#{selinux_gate_stub_dir}:#{ENV["PATH"]? || "/usr/bin:/bin"}"}
end

# A PATH override in a test (grubby absent/present) replaces the stubbed
# PATH discovery would read, so pin the gate's interpreter through the
# task vars too.
private def selinux_gate_vars : Hash(String, String)
  return {} of String => String if selinux_bindings_importable?
  {"ansible_python_interpreter" => File.join(selinux_gate_stub_dir, "python3.13")}
end

# Both probe paths ride the plugin's env overrides, so each scenario
# points the plugin at its own scratch config/flag files (sandboxes
# without /etc/selinux/config or /sys/fs/selinux can otherwise never
# reach the branch). The libselinux import gate still sits ahead of it,
# which is why the tests skip on a host where importing the bindings
# fails - the kpg34 sweep pins that gate itself.
private def selinux_bindings_importable? : Bool
  # Same first-hit order as the plugin's own interpreter discovery
  # (python_lib_gate's INTERPRETER_FALLBACK), trimmed to the entries
  # that differ on common dev machines.
  ["python3.13", "python3", "/usr/bin/python3"].each do |name|
    next unless resolved = Process.find_executable(name)
    status = Process.run(resolved, {"-c", "import selinux"},
      output: Process::Redirect::Close, error: Process::Redirect::Close)
    return status.success?
  end
  false
end

describe "selinux plugin runtime-state warning" do
  private def run_selinux(scratch : String, config_content : String,
                          params : Hash(String, String), enforce_content : String? = nil) : JSON::Any
    config_file = File.join(scratch, "config")
    File.write(config_file, config_content)
    enforce_file = File.join(scratch, "enforce")
    File.write(enforce_file, enforce_content) if enforce_content

    PluginSpecHelper.run("selinux", params,
      vars: selinux_gate_vars,
      env: selinux_gate_env.merge({"KRIKRI_SELINUX_CONFIG_PATH"    => config_file,
                                   "KRIKRI_SELINUX_ENFORCE_PATH"   => enforce_file,
                                   "KRIKRI_SELINUX_RUNTIME_POLICY" => "targeted"}))
  end

  it "warns and asks for a reboot when the runtime is disabled and the state differs" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-warn")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=permissive\nSELINUXTYPE=targeted\n",
      {"state" => "permissive", "policy" => "targeted"})

    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.map(&.as_s).must_equal(["Reboot is required to set SELinux state to 'permissive'"])
    result["reboot_required"].as_bool.must_equal(true)
    # The config already says permissive, so the runtime-side branch is
    # the only one that applies - and unlike its setenforce paths it
    # must not flip `changed` (selinux.py only warns there).
    result["changed"].as_bool.must_equal(false)
  end

  it "still warns and writes the config when the config state differs" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-write")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "permissive", "policy" => "targeted"})

    result["changed"].as_bool.must_equal(true)
    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.map(&.as_s).must_equal(["Reboot is required to set SELinux state to 'permissive'"])
    result["reboot_required"].as_bool.must_equal(true)
    File.read(File.join(scratch, "config")).strip
      .must_equal("SELINUX=permissive\nSELINUXTYPE=targeted")
  end

  it "warns in check mode too, with the config write only predicted" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-check")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "permissive", "policy" => "targeted", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.map(&.as_s).must_equal(["Reboot is required to set SELinux state to 'permissive'"])
    result["reboot_required"].as_bool.must_equal(true)
    File.read(File.join(scratch, "config")).strip
      .must_equal("SELINUX=enforcing\nSELINUXTYPE=targeted")
  end

  it "runtime enforcing (flag file '1'): no warning and no reboot" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-enforcing")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"}, enforce_content: "1\n")

    result["warnings"]?.must_be_nil
    result["reboot_required"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
  end

  it "runtime permissive (flag file '0'): a matching state stays silent" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-permissive")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=permissive\nSELINUXTYPE=targeted\n",
      {"state" => "permissive", "policy" => "targeted"}, enforce_content: "0\n")

    result["warnings"]?.must_be_nil
    result["reboot_required"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
  end

  it "state=disabled against a disabled runtime needs no reboot and no warning" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-disabled")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "disabled"})

    result["warnings"]?.must_be_nil
    result["reboot_required"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
  end

  # Issue #1520's check-phase shape: the role's cold run dropped the
  # runtime to permissive but the host was never rebooted, so its check
  # run sees SELINUX=disabled in the config beside a PERMISSIVE runtime.
  # Real warns that the next boot is what applies it (its check_ansible
  # output carries that [WARNING] line); krikri treated the runtime-
  # enabled half of the block as unimplemented and printed nothing.
  it "warns that the next reboot applies it when a disabled runtime is permissive (issue #1520)" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-perm-disabled")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "disabled", "_ansible_check_mode" => "true"}, enforce_content: "0\n")

    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.map(&.as_s).must_equal(["SELinux state change will take effect next reboot"])
    result["reboot_required"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
  end

  # The cold-phase counterpart of the same block: an enforcing runtime
  # is dropped to permissive for the rest of the boot, which real
  # reports as changed (the runtime changed, even though the config file
  # already says disabled) plus its own warning. Check mode predicts it
  # and must leave the flag file alone.
  it "predicts the temporary permissive drop on an enforcing runtime in check mode" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-enf-disabled-check")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "disabled", "_ansible_check_mode" => "true"}, enforce_content: "1\n")

    warnings = result["warnings"]?.try(&.as_a?) || [] of JSON::Any
    warnings.map(&.as_s).must_equal(["SELinux state temporarily changed from 'enforcing' to 'permissive'. State change will take effect next reboot."])
    result["reboot_required"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(scratch, "enforce")).must_equal("1\n")
  end

  it "drops an enforcing runtime to permissive when not in check mode" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-enf-disabled-real")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "disabled"}, enforce_content: "1\n")

    result["reboot_required"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(scratch, "enforce")).must_equal("0")
  end

  # Both directions of the setenforce path: real applies the requested
  # runtime state immediately and reports changed on every run whose
  # runtime differs (selinux.py skips the write in check mode only).
  it "flips a permissive runtime to enforcing and reports changed" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-set-enforcing")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"}, enforce_content: "0\n")

    result["warnings"]?.must_be_nil
    result["reboot_required"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(scratch, "enforce")).must_equal("1")
  end

  it "keeps a permissive runtime untouched in check mode while reporting the change" do
    scratch = PluginSpecHelper.tmp_path("selinux-runtime-set-enforcing-check")
    Dir.mkdir_p(scratch)

    result = run_selinux(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted", "_ansible_check_mode" => "true"}, enforce_content: "0\n")

    result["warnings"]?.must_be_nil
    result["reboot_required"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(scratch, "enforce")).must_equal("0\n")
  end

  # ansible.posix.selinux's `configfile` (aliases conf/file) picks the
  # file every check and rewrite uses. Ignoring it made a `configfile:
  # jssvzf` task fall through to /etc/selinux/config and fail with the
  # policy-store error real only reaches much later - real fails the
  # config-file check first, with the literal path in the message.
  it "honors configfile: for the config-file existence check" do
    scratch = PluginSpecHelper.tmp_path("selinux-configfile-missing")
    Dir.mkdir_p(scratch)
    absent = File.join(scratch, "absent-config")

    result = PluginSpecHelper.run("selinux",
      {"state" => "permissive", "policy" => "sikvti", "configfile" => absent},
      vars: selinux_gate_vars,
      env: selinux_gate_env.merge({"KRIKRI_SELINUX_ENFORCE_PATH" => File.join(scratch, "enforce"), "KRIKRI_SELINUX_RUNTIME_POLICY" => "targeted"}))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to find file #{absent}")
    result["details"].as_s
      .must_equal("Please install SELinux-policy package, if this package is not installed previously.")
  end

  it "reads and rewrites the file named by configfile:, not /etc/selinux/config" do
    scratch = PluginSpecHelper.tmp_path("selinux-configfile-write")
    Dir.mkdir_p(scratch)
    custom_config = File.join(scratch, "custom-config")
    File.write(custom_config, "SELINUX=enforcing\nSELINUXTYPE=targeted\n")

    result = PluginSpecHelper.run("selinux",
      {"state" => "permissive", "policy" => "targeted", "configfile" => custom_config},
      vars: selinux_gate_vars,
      env: selinux_gate_env.merge({"KRIKRI_SELINUX_ENFORCE_PATH" => File.join(scratch, "enforce"), "KRIKRI_SELINUX_RUNTIME_POLICY" => "targeted"}))

    result["changed"].as_bool.must_equal(true)
    File.read(custom_config).strip
      .must_equal("SELINUX=permissive\nSELINUXTYPE=targeted")
  end

  it "treats a present conf:/file: alias as overriding configfile:" do
    scratch = PluginSpecHelper.tmp_path("selinux-configfile-alias")
    Dir.mkdir_p(scratch)
    alias_path = File.join(scratch, "alias-config")

    result = PluginSpecHelper.run("selinux",
      {"state" => "permissive", "policy" => "sikvti", "conf" => alias_path,
       "configfile" => File.join(scratch, "ignored-config")},
      vars: selinux_gate_vars,
      env: selinux_gate_env.merge({"KRIKRI_SELINUX_ENFORCE_PATH" => File.join(scratch, "enforce"), "KRIKRI_SELINUX_RUNTIME_POLICY" => "targeted"}))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to find file #{alias_path}")
  end
end

# Found via kpg 000029 (ansible.posix.selinux with configfile: ppaslc):
# the config-file check runs before the policy-required rule and names
# the requested file, so a missing `configfile:` alongside state=enforcing
# and no policy: fails with "Unable to find file ppaslc" - not
# "Policy is required if state is not 'disabled'".
describe "selinux plugin configfile argument (kpg 000029)" do
  it "names the requested configfile before the policy-required rule" do
    result = PluginSpecHelper.run("selinux",
      {"configfile" => "kpg-000029-nosuch-config", "state" => "enforcing", "update_kernel_param" => "true"},
      vars: selinux_gate_vars)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to find file kpg-000029-nosuch-config")
    result["details"].as_s.must_equal("Please install SELinux-policy package, if this package is not installed previously.")
  end
end

# Issue #2572: real's result echoes, message texts, the runtime-policy
# branch, the config setters' append/replace behaviour and the
# update_kernel_param/grubby branch - all live-verified against
# ansible.posix.selinux 2.1.0 on a fake libselinux (there is no SELinux
# host here; the corpus case 2572-runtime-policy-and-kernel pins the
# same shapes at playbook level).
describe "selinux plugin result shape and policy branches (issue 2572)" do
  private def run2572(scratch : String, config_content : String?, params : Hash(String, String),
                      enforce_content : String? = nil, runtime_policy : String = "targeted",
                      extra_env : Hash(String, String) = {} of String => String) : JSON::Any
    env = selinux_gate_env.merge({
      "KRIKRI_SELINUX_ENFORCE_PATH"   => File.join(scratch, "enforce"),
      "KRIKRI_SELINUX_RUNTIME_POLICY" => runtime_policy,
    }.merge(extra_env))
    if config_content
      config_file = File.join(scratch, "config")
      File.write(config_file, config_content)
      env["KRIKRI_SELINUX_CONFIG_PATH"] = config_file
    end
    File.write(File.join(scratch, "enforce"), enforce_content) if enforce_content
    PluginSpecHelper.run("selinux", params, vars: selinux_gate_vars, env: env)
  end

  private def scratch2572(name : String) : String
    scratch = PluginSpecHelper.tmp_path(name)
    Dir.mkdir_p(scratch)
    scratch
  end

  it "echoes configfile/policy/state/reboot_required and an empty msg on a no-op" do
    scratch = scratch2572("selinux-2572-noop")
    result = run2572(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"}, enforce_content: "1\n")
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    result["configfile"].as_s.must_equal(File.join(scratch, "config"))
    result["policy"].as_s.must_equal("targeted")
    result["state"].as_s.must_equal("enforcing")
    result["reboot_required"].as_bool.must_equal(false)
  end

  it "reports the runtime-policy change and the config-state change with real's wording" do
    scratch = scratch2572("selinux-2572-runtime-policy")
    result = run2572(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"}, runtime_policy: "default")
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Running SELinux policy changed from 'default' to 'targeted', " \
      "Config SELinux state changed from 'disabled' to 'enforcing'")
    result["reboot_required"].as_bool.must_equal(true)
  end

  it "exits bare changed=true in check mode when only the runtime policy differs" do
    scratch = scratch2572("selinux-2572-check-runtime")
    result = run2572(scratch, "SELINUX=disabled\nSELINUXTYPE=targeted\n",
      {"state" => "disabled", "policy" => "targeted", "_ansible_check_mode" => "true"},
      runtime_policy: "default")
    result["changed"].as_bool.must_equal(true)
    result["configfile"]?.must_be_nil
    result["msg"]?.must_be_nil
  end

  it "appends a missing SELINUX= line and renders the old state as None" do
    scratch = scratch2572("selinux-2572-append")
    result = run2572(scratch, "SELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"})
    result["msg"].as_s.must_include("Config SELinux state changed from 'None' to 'enforcing'")
    File.read(File.join(scratch, "config")).must_equal("SELINUXTYPE=targeted\nSELINUX=enforcing\n")
  end

  it "replaces every duplicated assignment line" do
    scratch = scratch2572("selinux-2572-dup")
    result = run2572(scratch, "SELINUX=disabled\nSELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "permissive", "policy" => "targeted"}, enforce_content: "0\n")
    result["failed"]?.must_be_nil
    File.read(File.join(scratch, "config")).must_equal("SELINUX=permissive\nSELINUX=permissive\nSELINUXTYPE=targeted\n")
  end

  it "keeps quoted config values quoted (real does not unquote)" do
    scratch = scratch2572("selinux-2572-quoted")
    result = run2572(scratch, "SELINUX=\"enforcing\"\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted"}, enforce_content: "1\n")
    result["msg"].as_s.must_include("Config SELinux state changed from '\"enforcing\"' to 'enforcing'")
  end

  it "fails update_kernel_param when grubby is absent, before the policy-required rule" do
    scratch = scratch2572("selinux-2572-nogrubby")
    result = run2572(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "update_kernel_param" => "true"},
      extra_env: {"PATH" => "/nonexistent-2572-path"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("'grubby' command not found on host")
    result["details"].as_s.must_include("grubby package")
  end

  it "runs grubby --info/--update-kernel for an inconsistent kernel state" do
    scratch = scratch2572("selinux-2572-grubby")
    fakebin = File.join(scratch, "fakebin")
    Dir.mkdir_p(fakebin)
    grubby = File.join(fakebin, "grubby")
    log = File.join(scratch, "grubby.log")
    File.write(grubby, "#!/bin/sh\necho \"$@\" >> #{log}\ncase \"$1\" in\n--info=ALL) printf 'args=\"ro selinux=0\"\nargs=\"ro\"\n';;\nesac\nexit 0\n")
    File.chmod(grubby, 0o755)
    result = run2572(scratch, "SELINUX=enforcing\nSELINUXTYPE=targeted\n",
      {"state" => "enforcing", "policy" => "targeted", "update_kernel_param" => "true"},
      enforce_content: "1\n", extra_env: {"PATH" => "#{fakebin}:/usr/bin:/bin"})
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Kernel SELinux state changed from '<inconsistent>' to 'enabled'")
    File.read(log).must_include("--update-kernel=ALL --remove-args selinux=0")
  end
end

# Issue #2909: selinux.py hands fail_json SELINUX_IMP_ERR, a
# traceback.format_exc() STRING. Real's display hides a string exception from
# the [ERROR] header, so the block carries the bare missing_required_lib msg
# (only an exception OBJECT composes "<msg>: <str(exc)>", issue #384). The gate
# used to forward the ImportError tail through the result's `exception` extra,
# which ResultDisplay concatenated on top of the msg - the header repeated the
# whole message and then printed the tail.
describe "selinux plugin libselinux import gate (issue 2909)" do
  it "keeps the traceback-string tail out of the exception detail" do
    scratch = PluginSpecHelper.tmp_path("selinux-2909-gate")
    Dir.mkdir_p(scratch)
    shim = File.join(scratch, "python3")
    File.write(shim, <<-SHIM)
      #!/bin/sh
      case "$*" in
        *"print(sys.executable)"*) echo "/opt/krikri-2909/python3" ;;
        *) echo "ModuleNotFoundError: No module named 'selinux'" >&2; exit 1 ;;
      esac
      SHIM
    File.chmod(shim, 0o755)

    result = PluginSpecHelper.run("selinux",
      {"state" => "permissive", "policy" => "targeted"},
      vars: {"ansible_python_interpreter" => shim},
      env: {"KRIKRI_SELINUX_RESPAWN_INTERPRETERS" => "/nonexistent-2909"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      Krikri.missing_required_lib_message("libselinux-python", "/opt/krikri-2909/python3"))
    # base_plugin backfills real's registered placeholder. The ImportError
    # tail must NOT ride the `exception` extra: ResultDisplay would compose
    # it onto the msg and repeat the whole message in the [ERROR] header.
    result["exception"].as_s.must_equal("(traceback unavailable)")
  end
end
