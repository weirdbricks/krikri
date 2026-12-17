require "../minitest_helper"

# Issue #2122: the dnf4 module's python-dnf interpreter probe (see
# PluginHelpers::PythonDnfProbe) must leave every failing candidate's
# traceback on the plugin process's OWN stderr - that is the stream ansible's
# async_wrapper folds into an async result's `stderr`, and the only place the
# probe's output is ever observable. A sync run discards it, exactly like
# real ansible drops a module's stderr, so the plugin's own result JSON must
# NOT grow a stderr key.
#
# Running the plugin binary directly (rather than PluginSpecHelper.run, which
# inherits stderr into the suite's own log) is what lets the spec read the
# stream. The pinned interpreter keeps the assertion independent of the spec
# host's pythons: it is always the first candidate dnf.py probes.
private DNF_PROBE_NOISE = "probe shim noise"

private def dnf_probe_script(dir : String, name : String, body : String) : String
  path = File.join(dir, name)
  File.write(path, "#!/bin/sh\n#{body}\n")
  File.chmod(path, 0o755)
  path
end

private def run_rpm_plugin(name : String, vars : Hash(String, String), params : Hash(String, String) = {"name" => "foo", "state" => "present"}) : {JSON::Any, String}
  binary = File.join(PluginSpecHelper::PLUGINS_DIR, name)
  raise "Plugin binary not found: #{binary} (run ./build.sh first)" unless File.exists?(binary)
  config = {
    "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
    "params" => params,
    "vars"   => vars,
  }
  output = IO::Memory.new
  err = IO::Memory.new
  Process.run(binary, input: IO::Memory.new(config.to_json), output: output, error: err).success?.must_equal(true)
  {Krikri::BigJson.parse(output.to_s), err.to_s}
end

describe "python-dnf interpreter probe" do
  it "leaves a failed candidate's output on the plugin's own stderr" do
    dir = PluginSpecHelper.tmp_path("dnf-probe-fail")
    Dir.mkdir_p(dir)
    shim = dnf_probe_script(dir, "failing-python", "echo '#{DNF_PROBE_NOISE}' >&2\nexit 1")

    result, stderr = run_rpm_plugin("dnf", {"ansible_python_interpreter" => shim},
      {"name" => "foo", "state" => "present", "use_backend" => "dnf4"})

    # The shim is sys.executable's stand-in, so its line is the first thing
    # the module's stderr carries; whichever later candidates this host has
    # add their own tracebacks after it.
    stderr.starts_with?("#{DNF_PROBE_NOISE}\n").must_equal(true, stderr)
    # The module's own result has no stderr key (real's sync dnf result does
    # not either - only async_wrapper's job file gains one).
    result.as_h.has_key?("stderr").must_equal(false)
  end

  it "stops the ladder at the first candidate that imports dnf" do
    dir = PluginSpecHelper.tmp_path("dnf-probe-ok")
    Dir.mkdir_p(dir)
    shim = dnf_probe_script(dir, "ok-python", "exit 0")

    _, stderr = run_rpm_plugin("dnf", {"ansible_python_interpreter" => shim},
      {"name" => "foo", "state" => "present", "use_backend" => "dnf4"})

    stderr.must_equal("")
  end

  it "probes for a yum task too, which redirects to the dnf module" do
    dir = PluginSpecHelper.tmp_path("yum-probe-fail")
    Dir.mkdir_p(dir)
    shim = dnf_probe_script(dir, "failing-python", "echo '#{DNF_PROBE_NOISE}' >&2\nexit 1")

    _, stderr = run_rpm_plugin("yum", {"ansible_python_interpreter" => shim, "ansible_pkg_mgr" => "dnf"})

    stderr.starts_with?("#{DNF_PROBE_NOISE}\n").must_equal(true, stderr)
  end

  it "probes from the package module's own dnf dispatch (the pacifica task)" do
    dir = PluginSpecHelper.tmp_path("package-probe-fail")
    Dir.mkdir_p(dir)
    shim = dnf_probe_script(dir, "failing-python", "echo '#{DNF_PROBE_NOISE}' >&2\nexit 1")

    _, stderr = run_rpm_plugin("package", {"ansible_python_interpreter" => shim},
      {"name" => "foo", "state" => "present", "use" => "dnf"})

    stderr.starts_with?("#{DNF_PROBE_NOISE}\n").must_equal(true, stderr)
  end

  # Issue #2973: real's AnsibleModule.__init__ runs _check_locale before the
  # dnf module probes interpreters, so the probe child inherits a usable
  # locale instead of the task's ungenerated LANG/LC_ALL. Without the
  # fallback libdnf's own locale warning leaked onto the module's stderr.
  it "runs the probe under a usable locale for dnf, yum and package" do
    params_by_plugin = {
      "dnf"     => {"name" => "foo", "state" => "present", "use_backend" => "dnf4"},
      "yum"     => {"name" => "foo", "state" => "present"},
      "package" => {"name" => "foo", "state" => "present", "use" => "dnf"},
    }
    vars_by_plugin = {
      "dnf"     => {} of String => String,
      "yum"     => {"ansible_pkg_mgr" => "dnf"},
      "package" => {} of String => String,
    }
    params_by_plugin.each do |plugin, params|
      dir = PluginSpecHelper.tmp_path("dnf-probe-locale-#{plugin}")
      Dir.mkdir_p(dir)
      shim = dnf_probe_script(dir, "locale-python",
        "if [ \"$LC_ALL\" = \"zz_ZZ.UTF-8\" ]; then echo 'Failed to set locale, defaulting to C.UTF-8' >&2; fi\nexit 1")
      env = {"LANG" => "zz_ZZ.UTF-8", "LC_ALL" => "zz_ZZ.UTF-8", "LANGUAGE" => "zz_ZZ.UTF-8"}
      vars = vars_by_plugin[plugin].merge({"ansible_python_interpreter" => shim})

      _, stderr = run_rpm_plugin(plugin, vars, params.merge({"_environment" => env.to_json}))

      stderr.includes?("Failed to set locale").must_equal(false, "#{plugin}: #{stderr}")
    end
  end
end
