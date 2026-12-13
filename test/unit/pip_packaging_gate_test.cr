require "../minitest_helper"
require "file_utils"

# ansible.builtin.pip imports `Requirement` from packaging.requirements at
# module scope and falls back to setuptools' pkg_resources; when neither
# import works, main() fails through missing_required_lib before it reads a
# single parameter. This plugin is native Crystal and needs neither library,
# so on a target whose interpreter has neither it used to carry on and
# install where real stopped (issues #2094 and #2095:
# stackhpc.os_openstacksdk's install task, then stackhpc.os-openstackclient:
# ansible failed=1, krikri changed/ok).
#
# The interpreter is pinned at a shim so the spec decides which imports
# succeed, whatever the host running the suite has installed.
private def with_python_import_shim(packaging_requirement : Bool, pkg_resources_requirement : Bool,
                                    pkg_resources_namespace : Bool = false, &)
  dir = PluginSpecHelper.tmp_path("pip-packaging-gate")
  Dir.mkdir_p(dir)
  shim = File.join(dir, "python")
  File.write(shim, <<-SH)
    #!/bin/sh
    case "$*" in
      *"import sys; print(sys.executable)"*) echo /usr/bin/python3 ;;
      *"from packaging.requirements import Requirement"*) #{packaging_requirement ? "exit 0" : "echo \"ModuleNotFoundError: No module named 'packaging'\" >&2; exit 1"} ;;
      *"from pkg_resources import Requirement"*) #{pkg_resources_requirement ? "exit 0" : "echo \"ImportError: cannot import name 'Requirement' from 'pkg_resources' (unknown location)\" >&2; exit 1"} ;;
      *"import pkg_resources"*) #{pkg_resources_namespace ? "exit 0" : "exit 7"} ;;
      *) exit 7 ;;
    esac
    SH
  File.chmod(shim, 0o755)
  begin
    yield shim
  ensure
    FileUtils.rm_rf(dir)
  end
end

# A fake pip that reports the requested package as already absent, so the
# task's own outcome (not a real install) decides the assertions.
private def with_gate_fake_pip(&)
  dir = PluginSpecHelper.tmp_path("pip-packaging-gate-pip")
  Dir.mkdir_p(dir)
  script = File.join(dir, "fakepip")
  File.write(script, "#!/bin/sh\necho \"WARNING: Skipping krikri-no-such-package-zzz as it is not installed.\"\nexit 0\n")
  File.chmod(script, 0o755)
  begin
    yield script
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "pip: packaging import gate" do
  it "fails with Ansible's missing_required_lib wording when packaging and pkg_resources are both missing" do
    with_python_import_shim(packaging_requirement: false, pkg_resources_requirement: false) do |shim|
      result = PluginSpecHelper.run("pip", {
        "name"  => "python-openstackclient",
        "state" => "present",
      }, {"ansible_python_interpreter" => shim})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to import the required Python library (packaging) on #{System.hostname}'s Python /usr/bin/python3. " \
        "Please read the module documentation and install it in the appropriate location. " \
        "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
        "please consult the documentation on ansible_python_interpreter")
    end
  end

  it "carries the packaging ImportError in the error detail like Ansible's exception=" do
    with_python_import_shim(packaging_requirement: false, pkg_resources_requirement: false) do |shim|
      result = PluginSpecHelper.run("pip", {
        "name"  => "python-openstackclient",
        "state" => "present",
      }, {"ansible_python_interpreter" => shim})

      result["_ansible_error_detail"].as_s.must_match(/: No module named 'packaging'\z/)
    end
  end

  # pip's upgrade of setuptools removes the distro copy's files but can
  # leave the pkg_resources DIRECTORY behind, so a bare `import
  # pkg_resources` succeeds as an empty namespace package while pip.py's
  # `from pkg_resources import Requirement` raises - exactly the Rocky 9
  # shape of issue #2095.
  it "fails when pkg_resources is only an empty namespace package" do
    with_python_import_shim(packaging_requirement: false, pkg_resources_requirement: false,
      pkg_resources_namespace: true) do |shim|
      result = PluginSpecHelper.run("pip", {
        "name"  => "python-openstackclient",
        "state" => "present",
      }, {"ansible_python_interpreter" => shim})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\AFailed to import the required Python library \(packaging\) on /)
    end
  end

  it "lets the task run when setuptools' pkg_resources Requirement is importable instead" do
    with_python_import_shim(packaging_requirement: false, pkg_resources_requirement: true) do |shim|
      with_gate_fake_pip do |pip|
        result = PluginSpecHelper.run("pip", {
          "name"       => "krikri-no-such-package-zzz",
          "state"      => "absent",
          "executable" => pip,
        }, {"ansible_python_interpreter" => shim})

        (result["failed"]?.try(&.as_bool) || false).must_equal(false)
        result["changed"].as_bool.must_equal(false)
      end
    end
  end
end
