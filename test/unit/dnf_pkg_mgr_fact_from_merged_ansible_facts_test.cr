require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/rpm_package"

# Issue #3107 (amtega.tomcat's dnf loop, and the package:/dnf: repros): a
# dnf task whose PREDECESSOR's result carried `ansible_facts: {pkg_mgr:
# ...}` had that fact merged into the host's vars by the executor, and
# real's dnf action plugin resolves `ansible_facts.pkg_mgr` (the NESTED
# spelling) before it ever fetches: the resolved backend is VALID, so no
# setup fetch runs and the result carries NO `result['ansible_facts'] =
# {'pkg_mgr': ...}` attach. Live-verified vs ansible-core 2.21.6 on Rocky
# 9 - a two-task dnf play showed `{"pkg_mgr": "dnf"}` on the FIRST task's
# fatal only, where krikri attached it on every task because its lookup
# read just the top-level `ansible_pkg_mgr` fact injection and re-probed
# (and re-attached) whenever that spelling was absent.
#
# The probe stub answers "dnf5" here so a lookup that misses the merged
# fact is visible in the asserted value rather than passing by accident.
private class MergedFactHarness
  include Krikri::PluginHelpers::RpmPackage

  def initialize(vars : Hash(String, JSON::Any))
    @params = {"use_backend" => "auto"} of String => String
    @vars = vars
    @pkg_mgr_fact = nil
    @pkg_mgr_fact_from_vars = false
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    {exit_code: 0, stdout: "fact:dnf5", stderr: ""}
  end

  def pkg_manager_binary : String
    "dnf"
  end

  def probed_fact : String
    pkg_mgr_fact
  end

  def fact_fetched? : Bool
    pkg_mgr_fact_fetched?
  end

  def finalized(result : Krikri::PluginResult) : Krikri::PluginResult
    finalize_result(result)
  end
end

private def pinned_interpreter(vars : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
  vars["ansible_python_interpreter"] = JSON::Any.new("/usr/bin/python3")
  vars
end

describe "dnf: pkg_mgr fact from merged ansible_facts (issue 3107)" do
  it "resolves the nested ansible_facts.pkg_mgr instead of probing" do
    vars = pinned_interpreter({
      "ansible_facts" => JSON::Any.new({"pkg_mgr" => JSON::Any.new("dnf")}),
    })
    harness = MergedFactHarness.new(vars)
    harness.probed_fact.must_equal("dnf")
    harness.fact_fetched?.must_equal(false)
  end

  it "attaches no pkg_mgr fact once the merged fact answers the lookup" do
    vars = pinned_interpreter({
      "ansible_facts" => JSON::Any.new({"pkg_mgr" => JSON::Any.new("dnf")}),
    })
    failed = Krikri::PluginResult.new(
      changed: false,
      failed: true,
      msg: "Failed to install some of the specified packages",
      include_empty_msg: true,
      failures: ["No package no-such-package-xyz available."],
      results: [] of String,
      rc: 1,
      key_order: Krikri::PluginHelpers::RpmPackage::DNF_FAILURE_ORDER
    )
    out = MergedFactHarness.new(vars).finalized(failed)
    out.extra["ansible_facts"]?.must_be_nil
  end

  it "keeps the top-level ansible_pkg_mgr spelling as a secondary source" do
    vars = pinned_interpreter({
      "ansible_pkg_mgr" => JSON::Any.new("dnf"),
    })
    harness = MergedFactHarness.new(vars)
    harness.probed_fact.must_equal("dnf")
    harness.fact_fetched?.must_equal(false)
  end

  it "still probes (and reports the fetch) when no fact is known" do
    harness = MergedFactHarness.new(pinned_interpreter({} of String => JSON::Any))
    harness.probed_fact.must_equal("dnf5")
    harness.fact_fetched?.must_equal(true)
  end

  it "treats a merged 'auto' fact as unknown, matching the action's own fallback" do
    vars = pinned_interpreter({
      "ansible_facts" => JSON::Any.new({"pkg_mgr" => JSON::Any.new("auto")}),
    })
    harness = MergedFactHarness.new(vars)
    harness.probed_fact.must_equal("dnf5")
    harness.fact_fetched?.must_equal(true)
  end
end
