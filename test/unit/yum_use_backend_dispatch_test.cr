require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/rpm_package"

# Issue #3119 (kpg yum sweep + the capture round vs ansible-core 2.21.6):
# real's dnf ACTION plugin is the whole use/use_backend dispatch for BOTH
# the `dnf:` and `yum:` spellings (2.21 dropped modules/yum.py; `yum:`
# resolves through the action: yum -> ansible.builtin.dnf redirect), and
# plugins/yum.cr modeled none of it - `use_backend: dnf5` reported ok where
# real dies in dnf5.py's libdnf5 bootstrap, `use:` was ignored, an explicit
# `use_backend: yum` on a fact-less host ran the dnf CLI where real fails
# "Could not find a dnf module backend for ansible.legacy.yum.", and the
# fetched {"pkg_mgr": ...} attach rode results real carries it on only
# inside the action's setup-fallback branch (the addendum's axis - captured
# on the kpg Rocky golden and re-verified there post-fix).
#
# The libdnf5 probe walks absolute interpreter paths a spec cannot shim, so
# the `_libdnf5_probe` seam (never set by real playbooks) forces its answer;
# `_dnf_probe` does the same for the dnf4 ladder. The console transcripts
# are pinned end to end by the corpus cases
# 3119-yum-use-backend-machinery and 3119-yum-argspec-backend-naming.
describe "yum/dnf use/use_backend dispatch (issue 3119)" do
  it "refuses check mode with the libdnf5 message under use_backend: dnf5 on the yum spelling" do
    result = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "dnf5",
       "_ansible_check_mode" => "true", "_libdnf5_probe" => "absent"})

    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_equal(
      "python3-libdnf5 must be installed to use check mode. " \
      "If run normally this module can auto-install it, see the auto_install_module_deps option.")
    # No backend resolution ran for an explicit valid backend, so the
    # result carries no action-level pkg_mgr fact either.
    result["ansible_facts"]?.must_be_nil
  end

  it "dispatches the dnf5 bootstrap for use: dnf5 on the yum spelling too" do
    result = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use" => "dnf5",
       "_ansible_check_mode" => "true", "_libdnf5_probe" => "absent"})

    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_equal(
      "python3-libdnf5 must be installed to use check mode. " \
      "If run normally this module can auto-install it, see the auto_install_module_deps option.")
    result["ansible_facts"]?.must_be_nil
  end

  it "fails use_backend: yum with the missing ansible.legacy.yum backend when no fact is known" do
    ["yum", "dnf"].each do |spelling|
      result = PluginSpecHelper.run(spelling,
        {"name" => "bash", "state" => "present", "use_backend" => "yum"},
        vars: {"ansible_pkg_mgr" => "", "ansible_python_interpreter" => "/usr/bin/python3"})

      result["failed"]?.try(&.as_bool?).must_equal(true)
      result["msg"].as_s.must_equal("Could not find a dnf module backend for ansible.legacy.yum.")
      result["_ansible_action_level"].as_bool.must_equal(true)
      result["_ansible_error_detail"].as_s.must_equal(
        "Action failed: Could not find a dnf module backend for ansible.legacy.yum.")
      # Real fetches no fact on this path (the 'yum' value is already
      # VALID for its dispatch), so nothing attaches.
      result["ansible_facts"]?.must_be_nil
    end
  end

  it "runs the fact's backend for use_backend: yum once the fact answers the lookup" do
    result = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "yum",
       "_ansible_check_mode" => "true", "_dnf_probe" => "absent"},
      vars: {"ansible_pkg_mgr" => "dnf", "ansible_python_interpreter" => "/usr/bin/python3"})

    # The dnf4 module dispatched (its bindings gate answered), and the
    # lookup-resolved backend fetches no fact.
    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_match(/\ACould not import the dnf python module\. /)
    result["ansible_facts"]?.must_be_nil
  end

  it "falls through to the fact fetch for a garbage use: value like use_backend" do
    result = PluginSpecHelper.run("dnf",
      {"name" => "bash", "state" => "present", "use" => "banana"},
      vars: {"ansible_pkg_mgr" => "apt", "ansible_python_interpreter" => "/usr/bin/python3"})

    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_a.map(&.as_s).must_equal(DNF_BACKEND_TUPLE_MSGS)
    result["ansible_facts"].as_h["pkg_mgr"].as_s.must_equal("apt")
  end

  it "raises the use/use_backend conflict before any resolution, with no fact attached" do
    result = PluginSpecHelper.run("dnf",
      {"name" => "bash", "state" => "present", "use" => "banana", "use_backend" => "banana"},
      vars: {"ansible_pkg_mgr" => "apt", "ansible_python_interpreter" => "/usr/bin/python3"})

    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: ('use', 'use_backend')")
    # Real raises before the backend variable exists - no setup fetch, so
    # the fatal carries no ansible_facts even on a fact-less host.
    result["ansible_facts"]?.must_be_nil
  end

  it "names the dnf module and lists its spec for a yum task's argspec error" do
    result = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "yum4", "bogus_param" => "1"},
      vars: {"ansible_python_interpreter" => "/usr/bin/python3"})

    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (ansible.legacy.dnf) module: bogus_param. " \
      "Supported parameters include: allow_downgrade, allowerasing, autoremove, best, bugfix, " \
      "cacheonly, conf_file, disable_excludes, disable_gpg_check, disable_plugin, disablerepo, " \
      "download_dir, download_only, enable_plugin, enablerepo, exclude, install_weak_deps, " \
      "installroot, list, lock_timeout, name, nobest, releasever, security, skip_broken, sslverify, " \
      "state, update_cache, update_only, use_backend, validate_certs (expire-cache, pkg).")
  end

  it "accepts allowerasing on a yum task like the dnf module does" do
    result = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "yum4",
       "allowerasing" => "true", "_ansible_check_mode" => "true", "_dnf_probe" => "absent"},
      vars: {"ansible_python_interpreter" => "/usr/bin/python3"})

    # The parameter passed the dnf argspec (a yum task runs the dnf
    # module), so the failure is the python-dnf bindings gate, not an
    # unsupported-parameter rejection.
    result["failed"]?.try(&.as_bool?).must_equal(true)
    result["msg"].as_s.must_match(/\ACould not import the dnf python module\. /)
    result["msg"].as_s.must_include("(attempted ['/usr/bin/python3', ")
  end

  it "validates auto_install_module_deps as a bool only under the dnf5 backend" do
    under_dnf5 = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "dnf5",
       "auto_install_module_deps" => "sometimes", "_ansible_check_mode" => "true",
       "_libdnf5_probe" => "absent"},
      vars: {"ansible_python_interpreter" => "/usr/bin/python3"})

    under_dnf5["failed"]?.try(&.as_bool?).must_equal(true)
    under_dnf5["msg"].as_s.must_match(/\Aargument 'auto_install_module_deps' is of type \S+ and we were unable to convert to bool/)

    under_dnf4 = PluginSpecHelper.run("yum",
      {"name" => "bash", "state" => "present", "use_backend" => "yum4",
       "auto_install_module_deps" => "sometimes", "_ansible_check_mode" => "true",
       "_dnf_probe" => "absent"},
      vars: {"ansible_python_interpreter" => "/usr/bin/python3"})

    # The dnf4 spec has no such parameter: an unsupported-parameter
    # rejection, never a bool type error.
    under_dnf4["failed"]?.try(&.as_bool?).must_equal(true)
    under_dnf4["msg"].as_s.must_match(/\AUnsupported parameters for \(ansible\.legacy\.dnf\) module: auto_install_module_deps\./)
  end
end

# The action-level tuple messages, shared with the round-5310001 specs'
# wording (the stray `})` is upstream's own typo).
DNF_BACKEND_TUPLE_MSGS = [
  "Could not detect which major revision of dnf is in use, which is required to determine module backend.",
  "You should manually specify use_backend to tell the module whether to use the dnf4 or dnf5 backend})",
]

# The addendum's axis on the wire: the setup-fallback branch's fetched fact
# rides EVERY result it touches - including one whose garbage use_backend
# then resolved and SUCCEEDED - while a backend resolved from a valid
# explicit value or an ansible_facts.pkg_mgr lookup carries none. The
# harness mirrors test/unit/dnf_failed_result_pkg_mgr_fact_test.cr's: the
# fact fetch cannot be stubbed through a vars-pinned PluginSpecHelper.run,
# so the fact is seeded as fetched (from_vars false) and the interpreter
# pinned to keep the payload fact-replacement branch deterministic.
private class UseBackendAttachHarness
  include Krikri::PluginHelpers::RpmPackage

  def initialize(params : Hash(String, String), vars : Hash(String, JSON::Any))
    @params = params
    @vars = vars
    @pkg_mgr_fact = "dnf"
    @pkg_mgr_fact_from_vars = false
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    {exit_code: 0, stdout: "fact:dnf", stderr: ""}
  end

  def pkg_manager_binary : String
    "dnf"
  end

  def finalized(result : Krikri::PluginResult) : Krikri::PluginResult
    finalize_result(result)
  end
end

private def attach_test_result : Krikri::PluginResult
  Krikri::PluginResult.new(
    changed: false,
    failed: true,
    msg: "Failed to install some of the specified packages",
    include_empty_msg: true,
    failures: ["No package no-such-package-xyz available."],
    results: [] of String,
    rc: 1,
    key_order: Krikri::PluginHelpers::RpmPackage::DNF_FAILURE_ORDER
  )
end

describe "yum/dnf fetched pkg_mgr attach placement (issue 3119 addendum)" do
  it "attaches the fetched fact for a garbage use_backend even when the task fails" do
    vars = {"ansible_python_interpreter" => JSON::Any.new("/usr/bin/python3")} of String => JSON::Any
    out = UseBackendAttachHarness.new({"use_backend" => "nonsense"} of String => String, vars)
      .finalized(attach_test_result)
    out.extra["ansible_facts"].as_h["pkg_mgr"].as_s.must_equal("dnf")
  end

  it "attaches the fetched fact for a garbage use_backend on a successful result too" do
    vars = {"ansible_python_interpreter" => JSON::Any.new("/usr/bin/python3")} of String => JSON::Any
    ok = Krikri::PluginResult.new(
      changed: false, failed: false, msg: "Nothing to do", include_empty_msg: true,
      results: [] of String, rc: 0,
      key_order: Krikri::PluginHelpers::RpmPackage::DNF_TRANSACTION_ORDER)
    out = UseBackendAttachHarness.new({"use_backend" => "nonsense"} of String => String, vars)
      .finalized(ok)
    out.extra["ansible_facts"].as_h["pkg_mgr"].as_s.must_equal("dnf")
  end

  it "attaches nothing for an explicit valid backend" do
    vars = {"ansible_python_interpreter" => JSON::Any.new("/usr/bin/python3")} of String => JSON::Any
    out = UseBackendAttachHarness.new({"use_backend" => "dnf"} of String => String, vars)
      .finalized(attach_test_result)
    out.extra["ansible_facts"]?.must_be_nil
  end

  it "attaches nothing once the merged ansible_facts lookup answers with a valid backend" do
    vars = {
      "ansible_python_interpreter" => JSON::Any.new("/usr/bin/python3"),
      "ansible_facts"              => JSON::Any.new({"pkg_mgr" => JSON::Any.new("dnf")}),
    } of String => JSON::Any
    out = UseBackendAttachHarness.new({"use_backend" => "auto"} of String => String, vars)
      .finalized(attach_test_result)
    out.extra["ansible_facts"]?.must_be_nil
  end
end
