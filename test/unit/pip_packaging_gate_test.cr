require "../minitest_helper"
require "file_utils"

# Regression spec for issue #2094 (stackhpc.ansible-role-os-networks /
# stackhpc.os_openstacksdk): real ansible-core's pip.py imports
# packaging.requirements at module level (pkg_resources is the older
# fallback) and main() fails the task with
# missing_required_lib("packaging") when neither is importable. krikri's
# pip is native, imports neither, and so ran pip itself where Ansible
# stopped - on the issue's target the role's own `setuptools: latest`
# step had removed pkg_resources, after which Ansible failed the
# openstacksdk install task while krikri went ahead and installed it.
describe "pip: the module's packaging/pkg_resources import gate" do
  it "fails with Ansible's missing-library message when neither imports" do
    dir = PluginSpecHelper.tmp_path("pip-packaging-gate")
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    interpreter = File.join(dir, "python3.13")
    write_pip_gate_interpreter(interpreter, packaging: false, pkg_resources: false)

    begin
      result = PluginSpecHelper.run("pip", {
        "name"  => "openstacksdk",
        "state" => "present",
      }, {"ansible_python_interpreter" => interpreter})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Failed to import the required Python library (packaging) on #{System.hostname}'s " \
        "Python #{interpreter}. Please read the module documentation and install it in the " \
        "appropriate location. If the required library is installed, but Ansible is using " \
        "the wrong Python interpreter, please consult the documentation on ansible_python_interpreter")
      # The gate fires before pip is ever resolved or run.
      result["cmd"]?.must_be_nil
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "keeps going when only the pkg_resources fallback imports" do
    dir = PluginSpecHelper.tmp_path("pip-packaging-fallback")
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    interpreter = File.join(dir, "python3.13")
    write_pip_gate_interpreter(interpreter, packaging: false, pkg_resources: true)
    pip_bin = File.join(dir, "fakepip")
    File.write(pip_bin, %(#!/bin/sh\necho "error: no matching distribution" >&2\nexit 1\n))
    File.chmod(pip_bin, 0o755)

    begin
      result = PluginSpecHelper.run("pip", {
        "name"       => "openstacksdk",
        "state"      => "present",
        "executable" => pip_bin,
      }, {"ansible_python_interpreter" => interpreter})

      result["msg"].as_s.must_equal("\n:stderr: error: no matching distribution\n")
      result["cmd"].as_a.map(&.as_s).must_equal([pip_bin, "install", "openstacksdk"])
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end

# An interpreter that answers the two probes pip.py makes at import time
# (and its own sys.executable, which the failure message names). The
# pkg_resources probe is turned on/off per case because pip.py only
# passes the gate when that fallback imports.
private def write_pip_gate_interpreter(path : String, *,
                                       packaging : Bool, pkg_resources : Bool) : Nil
  missing = ->(library : String) do
    %(    echo "ModuleNotFoundError: No module named '#{library}'" >&2\n) +
    "    exit 1\n"
  end
  shim = String.build do |script|
    script << "#!/bin/sh\n"
    script << "case \"$*\" in\n"
    script << "  *\"print(sys.executable)\"*) echo \"#{path}\" ;;\n"
    script << "  *\"import packaging.requirements\"*)\n"
    script << (packaging ? "    exit 0\n" : missing.call("packaging"))
    script << "    ;;\n"
    script << "  *\"import pkg_resources\"*)\n"
    script << (pkg_resources ? "    exit 0\n" : missing.call("pkg_resources"))
    script << "    ;;\n"
    script << "  *) exit 0 ;;\n"
    script << "esac\n"
  end
  File.write(path, shim)
  File.chmod(path, 0o755)
end
