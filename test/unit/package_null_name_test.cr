require "../minitest_helper"
require "../../src/krikri/param_sentinels"

# Issue #776 (etam.ipfs, round 29895333): `package: name:
# "{{ ipfs_dep_python3_yaml }}"` whose `{%- if -%}` chain matches no
# os_family natively resolves to Python None, and the backend MODULE's
# own argspec decides what that means: apt's `package` param is neither
# required nor defaulted, so _validate_argument_types skips the None and
# the module runs nameless (ok, changed: false - live-verified vs
# 2.19.11), while dnf/yum's `name` has default=[], so the None reaches
# check_type_list and fails the task with the generic NoneType
# list-conversion message (live-verified vs 2.19.11 with use_backend
# forced on a Debian host). krikri used to run the null as an empty
# string and fail every backend with "No package matching '' is
# available". The sentinel demotes to "" in @params either way, so these
# specs replay the None through the plugin binary's own null bookkeeping.
describe "package: an explicit-None name is backend-specific" do
  it "fails the dnf backend with Ansible's NoneType message" do
    result = PluginSpecHelper.run("package",
      {"name" => Krikri::NONE_SENTINEL, "state" => "present", "use" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type NoneType and we were unable to convert to list: " \
                                  "<class 'NoneType'> cannot be converted to a list")
  end

  it "fails the yum backend with Ansible's NoneType message" do
    result = PluginSpecHelper.run("package",
      {"name" => Krikri::NONE_SENTINEL, "state" => "present", "use" => "yum"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type NoneType and we were unable to convert to list: " \
                                  "<class 'NoneType'> cannot be converted to a list")
  end

  it "reports the canonical name even when the null rode the pkg: alias" do
    result = PluginSpecHelper.run("package",
      {"pkg" => Krikri::NONE_SENTINEL, "state" => "present", "use" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type NoneType and we were unable to convert to list: " \
                                  "<class 'NoneType'> cannot be converted to a list")
  end

  # apt's argspec skips the None entirely - the module runs nameless and
  # reports install()'s bare changed=False plus main()'s cache keys, like
  # every other nameless apt invocation (live-verified vs 2.21.6, issue
  # #2614: no "Nothing to do" msg, which was this engine's own).
  it "runs the apt backend nameless like real's argspec skip" do
    result = PluginSpecHelper.run("package",
      {"name" => Krikri::NONE_SENTINEL, "state" => "present", "use" => "apt"})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result.as_h.has_key?("msg").must_equal(false)
    result["cache_updated"].as_bool.must_equal(false)
    result.as_h.has_key?("cache_update_time").must_equal(true)
  end

  it "still routes an apt None name with deb: into the deb install" do
    # A real deb: dispatch is exercised live only (no dpkg mutation in
    # unit specs); here just pin that the None gate hands a deb: task to
    # the deb path - which, without a deb reachable, fails inside the deb
    # handling rather than reporting the NoneType message or "Nothing to
    # do" above it.
    result = PluginSpecHelper.run("package",
      {"name" => Krikri::NONE_SENTINEL, "deb" => "/tmp/krikri-no-such-776.deb", "use" => "apt"})
    result["msg"].as_s.includes?("NoneType").must_equal(false)
  end

  # The empty STRING name is NOT a None: both backends' argspec coerce it
  # to a one-element list (""). What that means is backend-specific, and
  # the collapse below is the pre-#776 behavior the explicit-null gate
  # must not relax.
  #
  # ansible/module_utils/yumdnf.py's listify_comma_sep_strings_in_list ends
  # with `if some_list == [""]: return []`, so the dnf/yum/dnf5 modules
  # treat a request that is exactly one empty name as no request at all -
  # the nameless no-op (issue #2469, sfromm.postgresql's `package: name={{
  # postgresql_yum_repo_url }}` over its role default `""`). Live-verified
  # vs ansible-core 2.21.6 on Rocky 9: `package: {name: ""}` and
  # `dnf: {name: ""}` both answer {"msg": "Nothing to do", "changed":
  # false, "results": [], "rc": 0}.
  it "runs the dnf backend nameless for a genuinely empty-string name" do
    result = PluginSpecHelper.run("package",
      {"name" => "", "state" => "present", "use" => "dnf"})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
  end

  it "runs the yum backend nameless for a genuinely empty-string name" do
    result = PluginSpecHelper.run("package",
      {"name" => "", "state" => "present", "use" => "yum"})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
  end

  # apt has no yumdnf helper: an empty string is ONE invalid package name
  # and fails the install (live-verified).
  it "keeps failing a genuinely empty-string name on the apt backend" do
    result = PluginSpecHelper.run("package",
      {"name" => "", "state" => "present", "use" => "apt"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("No package matching '' is available")
  end

  # The collapse lives in yumdnf's module constructor, so it applies to
  # every state - `dnf: {name: "", state: absent}` is the nameless no-op
  # too (live-verified vs ansible-core 2.21.6 on Rocky 9).
  it "runs the dnf backend nameless for an empty-string name with state absent" do
    result = PluginSpecHelper.run("package",
      {"name" => "", "state" => "absent", "use" => "dnf"})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Nothing to do")
  end

  # The collapse is the exactly-[""] request only. Two empty segments are
  # a request dnf really tries to install, and the module fails it with
  # one " No match for argument" per empty spec before any transaction
  # resolves (live-verified vs ansible-core 2.21.6 on Rocky 9: `dnf:
  # {name: ","}` => msg "Failed to install some of the specified
  # packages", failures [" No match for argument", " No match for
  # argument"], results [], rc 1).
  it "fails a multi-empty-segment name with dnf's install-failure shape" do
    result = PluginSpecHelper.run("package",
      {"name" => ",", "state" => "present", "use" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to install some of the specified packages")
    result["failures"].as_a.map(&.as_s).must_equal([" No match for argument", " No match for argument"])
    result["results"].as_a.must_be_empty
    result["rc"].as_i.must_equal(1)
  end

  # Same shape for one empty segment beside an installed name, the case
  # live-verified on Rocky 9 (`dnf: {name: "bash,"}`; bash is installed
  # there, so only the empty spec fails).
  it "fails a trailing empty segment without touching the resolvable name" do
    result = PluginSpecHelper.run("package",
      {"name" => "bash,", "state" => "present", "use" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to install some of the specified packages")
    result["failures"].as_a.map(&.as_s).must_equal([" No match for argument"])
  end
end
