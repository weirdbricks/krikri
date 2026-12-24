require "../minitest_helper"

# Pins plugins/seboolean.cr's library gate against
# ansible.posix.seboolean 2.19.11: the Ansible module binds libselinux and
# libsemanage at import time and fails through missing_required_lib()
# when either is absent - before the SELinux-enabled check and before
# any parameter's runtime use, so on a host without those Python bindings
# EVERY seboolean task fails, whatever ignore_selinux_state says. Found
# via the kpg32 generator sweep, where all 15 seboolean playbooks reported
# this failure while this plugin reported an unchanged success.
#
# The gate probes the TARGET's own python3 for the same two modules, so
# the expectation below depends on what the test host actually has.
describe "seboolean plugin python library gate" do
  def python_probe : Tuple(String, Bool, Bool)?
    ["python3", "python"].each do |interpreter|
      next unless Process.find_executable(interpreter)
      script = <<-PYTHON
        import os, sys
        print("exe=" + os.path.realpath(sys.executable))
        for name in ("selinux", "semanage"):
            try:
                __import__(name)
                print(name + "=yes")
            except Exception:
                print(name + "=no")
        PYTHON
      output = IO::Memory.new
      status = Process.run(interpreter, {"-c", script}, output: output, error: Process::Redirect::Close)
      next unless status.success?

      found = {} of String => String
      output.to_s.each_line do |line|
        key, _, value = line.strip.partition("=")
        found[key] = value unless key.empty?
      end
      return {found["exe"]? || interpreter, found["selinux"]? == "yes", found["semanage"]? == "yes"}
    end
    nil
  end

  def missing_library_message(library : String, python : String) : String
    "Failed to import the required Python library (#{library}) on #{System.hostname}'s Python #{python}. " \
    "Please read the module documentation and install it in the appropriate location. " \
    "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
    "please consult the documentation on ansible_python_interpreter"
  end

  it "fails with Ansible's missing_required_lib wording when a binding is absent" do
    probe = python_probe
    skip "host has no python to probe with" unless probe
    python, has_selinux, has_semanage = probe

    result = PluginSpecHelper.run("seboolean", {
      "name"                 => "krikri_no_such_boolean",
      "state"                => "false",
      "ignore_selinux_state" => "true",
    })

    if !has_selinux
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(missing_library_message("libselinux-python", python))
    elsif !has_semanage
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(missing_library_message("libsemanage-python or python3-libsemanage", python))
    else
      # Both bindings are importable, so the gate is transparent and the
      # task proceeds to the SELinux-state handling instead.
      skip "host has both SELinux python bindings installed"
    end
  end

  it "validates arguments before probing for the SELinux bindings" do
    result = PluginSpecHelper.run("seboolean", {"name" => "krikri_no_such_boolean"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: state")
  end

  it "rejects a state that is not boolean-ish" do
    result = PluginSpecHelper.run("seboolean", {"name" => "krikri_no_such_boolean", "state" => "krikri_maybe"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'state' is of type str and we were unable to convert to bool: " \
      "The value 'krikri_maybe' is not a valid boolean. Valid booleans include: 'off', 1, 'true', 'y', 0, 'false', 'on', 'no', '1', 'yes', '0', 'n', 'f', 't'")
  end

  # getenforce/getsebool/setsebool shims plus a python3 that reports both
  # SELinux bindings importable: the boolean failure branches only run on
  # a host where the library gate and the SELinux-enabled check both pass,
  # which no CI host guarantees, so the CLI tools are faked instead.
  private def with_seboolean_shims(getsebool_exit : Int32, getsebool_output : String,
                                   setsebool_exit : Int32, &)
    bin_dir = PluginSpecHelper.tmp_path("seboolean-shims")
    Dir.mkdir_p(bin_dir)
    scripts = {
      "getenforce" => "#!/bin/sh\necho Enforcing\n",
      "getsebool"  => "#!/bin/sh\necho '#{getsebool_output}'\nexit #{getsebool_exit}\n",
      "setsebool"  => "#!/bin/sh\nexit #{setsebool_exit}\n",
      "python3"    => "#!/bin/sh\nfor a in \"$@\"; do case \"$a\" in *semanage_bool_exists*) echo off; exit 0;; *\"print(sys.executable)\"*) printf '/usr/bin/python3\\n'; exit 0;; *selinux*) echo 'selinux=yes'; echo 'semanage=yes'; exit 0;; esac; done; exit 42\n",
    }
    scripts.each do |name, body|
      path = File.join(bin_dir, name)
      File.write(path, body)
      File.chmod(path, 0o755)
    end
    %w[python3.14 python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python].each do |alias_name|
      File.symlink("python3", File.join(bin_dir, alias_name))
    end
    yield bin_dir
  end

  # Ansible's get_boolean_value failure calls fail_json(msg=...) without
  # the name/persistent/state result dict, so a failed task registers only
  # failed/msg/changed/exception (run against ansible.posix 2.1.0 on
  # ansible-core 2.21.6). krikri used to leak those three extras through the
  # failed result.
  it "fails with Ansible's bare fail_json shape when getsebool cannot resolve the boolean" do
    with_seboolean_shims(1, "enqrie: boolean not found", 0) do |bin_dir|
      result = PluginSpecHelper.run("seboolean", {
        "name"       => "enqrie",
        "state"      => "false",
        "persistent" => "false",
      }, env: {"PATH" => "#{bin_dir}:/usr/bin:/bin"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to determine current state for boolean enqrie")
      keys = result.as_h.keys
      ["name", "persistent", "state"].each { |key| keys.includes?(key).must_equal(false) }
    end
  end

  it "reports a setsebool failure with Ansible's bool wording and no extras" do
    with_seboolean_shims(0, "enqrie --> off", 1) do |bin_dir|
      result = PluginSpecHelper.run("seboolean", {
        "name"       => "enqrie",
        "state"      => "true",
        "persistent" => "false",
      }, env: {"PATH" => "#{bin_dir}:/usr/bin:/bin"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to set boolean enqrie to True")
      keys = result.as_h.keys
      ["name", "persistent", "state"].each { |key| keys.includes?(key).must_equal(false) }
    end
  end
end

# The persistent branch asks the semanage policy store whether the
# boolean exists before touching the running kernel, so a name the
# policy does not define gets real's message and real's failure shape
# (fail_json drops the exit_json name/persistent/state dict). The stub
# python3 answers both probes the plugin makes: the library gate and
# the store probe (the name as the last argv).
describe "seboolean plugin persistent policy check" do
  it "reports a persistent boolean missing from the policy store like Ansible" do
    fake_bin = PluginSpecHelper.tmp_path("seboolean-persistent-store-bin")
    FileUtils.rm_rf(fake_bin)
    FileUtils.mkdir_p(fake_bin)
    python3 = File.join(fake_bin, "python3")
    File.write(python3, <<-SH)
      #!/bin/sh
      for a in "$@"; do
        case "$a" in
          *semanage_bool_exists*) echo undefined; exit 0;;
          *"print(sys.executable)"*) echo '/usr/bin/python3'; exit 0;;
          *selinux*) echo 'selinux=yes'; echo 'semanage=yes'; exit 0;;
        esac
      done
      exit 42
      SH
    File.chmod(python3, 0o755)
    %w[python3.14 python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python].each do |alias_name|
      File.symlink("python3", File.join(fake_bin, alias_name))
    end

    result = PluginSpecHelper.run("seboolean", {
      "name"                 => "girroy",
      "state"                => "false",
      "persistent"           => "true",
      "ignore_selinux_state" => "true",
    }, env: {"PATH" => "#{fake_bin}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("SELinux boolean girroy is not defined in persistent policy")
    result.as_h.has_key?("name").must_equal(false)
    result.as_h.has_key?("persistent").must_equal(false)
    result.as_h.has_key?("state").must_equal(false)
  end

  # The other side of the same probe: a policy-defined boolean whose
  # stored value already matches must not short-circuit the task, and
  # a no-change success still carries the exit_json extras.
  it "keeps going when the policy store defines the persistent boolean" do
    fake_bin = PluginSpecHelper.tmp_path("seboolean-persistent-defined-bin")
    FileUtils.rm_rf(fake_bin)
    FileUtils.mkdir_p(fake_bin)
    scripts = {
      "python3"    => "#!/bin/sh\nfor a in \"$@\"; do case \"$a\" in *semanage_bool_exists*) echo on; exit 0;; *\"print(sys.executable)\"*) printf '/usr/bin/python3\\n'; exit 0;; *selinux*) echo 'selinux=yes'; echo 'semanage=yes'; exit 0;; esac; done; exit 42\n",
      "getenforce" => "#!/bin/sh\necho Enforcing\n",
      "getsebool"  => "#!/bin/sh\necho 'httpd_can_network_connect --> on'\n",
      "setsebool"  => "#!/bin/sh\nexit 0\n",
    }
    scripts.each do |name, body|
      path = File.join(fake_bin, name)
      File.write(path, body)
      File.chmod(path, 0o755)
    end
    %w[python3.14 python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python].each do |alias_name|
      File.symlink("python3", File.join(fake_bin, alias_name))
    end

    result = PluginSpecHelper.run("seboolean", {
      "name"       => "httpd_can_network_connect",
      "state"      => "true",
      "persistent" => "true",
    }, env: {"PATH" => "#{fake_bin}:/usr/bin:/bin"})

    result.as_h.has_key?("failed").must_equal(false)
    result["changed"].as_bool.must_equal(false)
    result["name"].as_s.must_equal("httpd_can_network_connect")
    result["persistent"].as_bool.must_equal(true)
    result["state"].as_bool.must_equal(true)
  end
end

# Issue #2536: behaviours live-verified against ansible.posix.seboolean
# 2.1.0 on ansible-core 2.21.6 with stub selinux/semanage python
# packages (the real module's own code paths, file-backed stores).
# The stubs below answer the plugin's interpreter probes from the same
# file-backed policy/active stores, so stored-vs-active divergence and
# check mode are exercised the way real exercises them.
describe "seboolean plugin issue 2536 parity" do
  # A stub python3 whose gate probe and store probe are answered from
  # the given stored value; records every setsebool argv to `log`.
  private def write_policy_shims(dir : String, stored : String, log : String) : Nil
    FileUtils.mkdir_p(dir)
    python3 = File.join(dir, "python3")
    File.write(python3, <<-SH)
      #!/bin/sh
      for a in "$@"; do
        case "$a" in
          *semanage_bool_exists*) echo #{stored}; exit 0;;
          *"print(sys.executable)"*) printf '/usr/bin/python3\\n'; exit 0;;
          *selinux*) echo 'selinux=yes'; echo 'semanage=yes'; exit 0;;
        esac
      done
      exit 42
      SH
    File.chmod(python3, 0o755)
    %w[python3.14 python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python].each do |alias_name|
      File.symlink("python3", File.join(dir, alias_name))
    end
    getenforce = File.join(dir, "getenforce")
    File.write(getenforce, "#!/bin/sh\necho Enforcing\n")
    File.chmod(getenforce, 0o755)
    getsebool = File.join(dir, "getsebool")
    File.write(getsebool, "#!/bin/sh\necho 'httpd_can_network_connect --> on'\n")
    File.chmod(getsebool, 0o755)
    setsebool = File.join(dir, "setsebool")
    File.write(setsebool, "#!/bin/sh\necho \"$@\" >> #{log}\nexit 0\n")
    File.chmod(setsebool, 0o755)
  end

  it "compares the persistent branch against the stored value, not the active one" do
    dir = PluginSpecHelper.tmp_path("sebool-2536-stored")
    log = File.join(dir, "setsebool.log")
    write_policy_shims(dir, "off", log)

    # Stored off, active on, desired off: real's semanage read says
    # unchanged even though the running value already matches too -
    # and the reverse (stored off, desired on) must report changed
    # and write -P, where the active read alone would have said
    # unchanged.
    result = PluginSpecHelper.run("seboolean", {
      "name"       => "httpd_can_network_connect",
      "state"      => "true",
      "persistent" => "true",
    }, env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    File.read(log).must_include("-P httpd_can_network_connect on")
  end

  it "reports unchanged when the stored value already matches, even if the active differs" do
    dir = PluginSpecHelper.tmp_path("sebool-2536-stored-same")
    log = File.join(dir, "setsebool.log")
    write_policy_shims(dir, "off", log)

    result = PluginSpecHelper.run("seboolean", {
      "name"       => "httpd_can_network_connect",
      "state"      => "false",
      "persistent" => "true",
    }, env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(false)
    File.exists?(log).must_equal(false)
  end

  it "honors check mode: reports changed from the read alone and never writes" do
    dir = PluginSpecHelper.tmp_path("sebool-2536-check")
    log = File.join(dir, "setsebool.log")
    # The shim's getsebool reports on; desired off differs, so real's
    # --check answer is changed with no write.
    write_policy_shims(dir, "off", log)

    result = PluginSpecHelper.run("seboolean", {
      "name"                => "httpd_can_network_connect",
      "state"               => "false",
      "_ansible_check_mode" => "true",
    }, env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["changed"].as_bool.must_equal(true)
    result["state"].as_bool.must_equal(false)
    File.exists?(log).must_equal(false)
  end

  it "accepts Ansible's t/f bool spellings" do
    dir = PluginSpecHelper.tmp_path("sebool-2536-tf")
    log = File.join(dir, "setsebool.log")
    write_policy_shims(dir, "off", log)

    result = PluginSpecHelper.run("seboolean", {
      "name"  => "httpd_can_network_connect",
      "state" => "t",
    }, env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result.as_h.has_key?("failed").must_equal(false)
    result["state"].as_bool.must_equal(true)
  end

  it "validates bools in argument_spec order before the library gate" do
    dir = PluginSpecHelper.tmp_path("sebool-2536-order")
    log = File.join(dir, "setsebool.log")
    write_policy_shims(dir, "off", log)

    # ignore_selinux_state is declared before persistent in real's
    # argument_spec, so its violation surfaces first - and neither
    # surfaces the missing-library failure the gate would produce on
    # this host (real validates at module setup, before its body).
    result = PluginSpecHelper.run("seboolean", {
      "name"                 => "x",
      "state"                => "true",
      "persistent"           => "krikri_maybe",
      "ignore_selinux_state" => "krikri_maybe2",
    }, env: {"PATH" => "#{dir}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'ignore_selinux_state' is of type str")
  end

  it "fails a list-valued bool with the shared list wording on the raw wire" do
    result = PluginSpecHelper.run_raw("seboolean", {
      "name"  => JSON::Any.new("x"),
      "state" => JSON.parse("[\"a\"]"),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'state' is of type list and we were unable to convert to bool: " \
      "<class 'list'> cannot be converted to a bool")
  end

  it "names the pinned interpreter in the missing-library failure" do
    result = PluginSpecHelper.run("seboolean", {
      "name"  => "x",
      "state" => "false",
    }, vars: {"ansible_python_interpreter" => "/usr/bin/python3"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("on #{System.hostname}'s Python /usr/bin/python3.")
    result["msg"].as_s.must_include("(libsemanage-python or python3-libsemanage)")
  end
end
