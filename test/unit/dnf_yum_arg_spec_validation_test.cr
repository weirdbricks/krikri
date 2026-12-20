require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Regression for the podman-diff dnf_edge_cases N2/N6 findings:
# ansible-core's dnf module rejects parameters outside its argument_spec
# (message live-verified against bookworm's ansible-core 2.14) and
# fails bool-typed params on non-boolean strings, before any module
# code runs. This engine silently ignored unknown keys and accepted
# any string as a bool, proceeding to the backend.
#
# The harness pins ansible_pkg_mgr: dnf in vars - real never runs the
# dnf MODULE without the action plugin having resolved a backend first
# (explicit use_backend or the pkg_mgr fact, fetched on demand when
# missing), so every test here simulates the post-resolution context
# of a dnf host. The fact-LESS path has its own test below.
#
# The module's stderr is kept out of the parsed stream: real ansible's
# connection captures a module's stderr separately and drops it once the
# result parses, and the dnf/yum modules really do write there - dnf.py's
# python-dnf interpreter probe leaves a traceback per failing candidate
# (issue #2122).
private def run_plugin_result(binary : String, config : String) : JSON::Any
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(binary, input: IO::Memory.new(config), output: stdout, error: stderr)
  JSON.parse(stdout.to_s)
rescue ex : JSON::ParseException
  raise "#{binary} did not print a JSON result (#{ex.message}); its stderr was: #{stderr}"
end

private def run_dnf(params : Hash(String, String)) : JSON::Any
  config = {
    "params" => params,
    # The pkg_mgr fact is pinned so the dnf ACTION plugin's backend
    # resolution passes and the arg-spec validation - this file's actual
    # subject - is what the plugin reports (on a non-dnf dev host a
    # fact-less run now fails at the resolution first, like real).
    "vars" => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
    "host" => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  run_plugin_result("bin/plugins/dnf", config)
end

# Same harness but taking the raw params JSON, so a spec can send an
# EXPLICIT JSON null for a param - the wire shape BasePlugin's
# null-bookkeeping (NONE_SENTINEL / JSON null) exists to detect.
private def run_dnf_raw(params_json : String) : JSON::Any
  config = {
    "params" => JSON.parse(params_json),
    "vars"   => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
    "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  run_plugin_result("bin/plugins/dnf", config)
end

private def run_yum_raw(params_json : String) : JSON::Any
  config = {
    "params" => JSON.parse(params_json),
    "vars"   => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
    "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  run_plugin_result("bin/plugins/yum", config)
end

describe "dnf: argument-spec validation" do
  # The message's module name is the BACKEND module's, not the task's:
  # real's dnf ACTION plugin rewrites the delegation target to
  # 'ansible.legacy.' + backend (plugins/action/dnf.py) before executing
  # it, so the argspec error names ansible.legacy.dnf no matter how the
  # task spelled `dnf:` (live-verified vs 2.19.11: bare,
  # ansible.builtin.- and ansible.legacy.-qualified spellings all print
  # ansible.legacy.dnf). Found by kpg:dnf chaos round #768, where the
  # hardcoded ansible.builtin.dnf diverged from real on podman.
  it "rejects an out-of-spec parameter with Ansible's message" do
    result = run_dnf({"name" => "bash", "state" => "present", "krikri_not_a_dnf_param" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported parameters for (ansible.legacy.dnf) module: krikri_not_a_dnf_param")
    result["msg"].as_s.must_include("(expire-cache, pkg)")
  end

  # 2.19.11's dnf backend module accepts use_backend in its own spec, so
  # the supported-params list carries it (between update_only and
  # validate_certs) - the pre-fix list omitted it and diverged from real
  # byte for byte even with the module name corrected.
  it "lists use_backend among the supported parameters" do
    result = run_dnf({"name" => "bash", "state" => "present", "use_backend" => "dnf4", "krikri_bogus" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported parameters for (ansible.legacy.dnf) module: krikri_bogus")
    result["msg"].as_s.must_include("update_only, use_backend, validate_certs (expire-cache, pkg).")
  end

  # Under use_backend: dnf5 the action plugin delegates to the dnf5
  # module with use_backend stripped, so the error names
  # (ansible.legacy.dnf5) with dnf5's own list (auto_install_module_deps
  # in, use_backend out) - live-verified vs 2.19.11.
  it "reports the dnf5 backend's own name and list under use_backend dnf5" do
    result = run_dnf({"name" => "bash", "state" => "present", "use_backend" => "dnf5", "krikri_bogus" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported parameters for (ansible.legacy.dnf5) module: krikri_bogus")
    result["msg"].as_s.must_include("auto_install_module_deps")
    result["msg"].as_s.wont_include("use_backend")
  end

  # A fact-less host still gets a pkg_mgr verdict: real's action plugin
  # runs `setup` on demand (filter=ansible_pkg_mgr) and a non-dnf verdict
  # fails with the backend-detection tuple CARRYING ansible_facts
  # (gather_facts: false Debian container, issue #768 - real fatal:
  # {"ansible_facts": {"pkg_mgr": "apt"}, "msg": [...]}). krikri re-uses
  # the facts gatherer's detection, so the expected shape follows THIS
  # machine's own package manager.
  it "resolves a missing pkg_mgr fact on demand like real's action plugin" do
    detected = Krikri::FactsGatherer.detect_pkg_mgr
    config = {
      "params" => {"name" => "bash", "state" => "present", "krikri_bogus" => "true"},
      "vars"   => Hash(String, JSON::Any).new,
      "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
    }.to_json
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run("bin/plugins/dnf", input: IO::Memory.new(config), output: stdout, error: stderr)
    result = JSON.parse(stdout.to_s)
    if {"dnf", "dnf4", "dnf5", "yum", "yum4"}.includes?(detected)
      result["msg"].as_s.must_include("krikri_bogus")
      result["msg"].as_s.must_include("Unsupported parameters")
    else
      result["failed"].as_bool.must_equal(true)
      result["ansible_facts"]["pkg_mgr"].as_s.must_equal(detected)
      result["msg"].as_a.size.must_equal(2)
      result["msg"][0].as_s.must_include("Could not detect which major revision of dnf is in use")
    end
  end

  it "rejects a non-boolean value for a bool-typed param" do
    result = run_dnf({"name" => "bash", "state" => "present", "disable_gpg_check" => "sometimes"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'disable_gpg_check' is of type str")
    result["msg"].as_s.must_include("The value 'sometimes' is not a valid boolean")
  end

  # kpg:dnf chaos #42: a bad bool plus typo'd params - real reports the
  # bool-type error, not the unsupported-params one (unsupported is
  # collected but reported last in Ansible's check order).
  it "reports a bad bool before unsupported parameters" do
    result = run_dnf({"name" => "gzip", "install_weak_deps" => "ksjyws", "escurity" => "false", "sttae" => "present", "use_backend" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'install_weak_deps' is of type str")
    result["msg"].as_s.must_include("The value 'ksjyws' is not a valid boolean")
    result["msg"].as_s.wont_include("Unsupported parameters")
  end

  # kpg:dnf chaos #950: an out-of-choices `state` (given as a YAML int, so
  # demoted to "99") alongside a typo'd param - real reports the state
  # choices error, not the unsupported-params one, because argument_spec
  # choices are validated before the collected unsupported error is
  # appended (arg_spec.py appends UnsupportedError last).
  it "reports an invalid state choice before unsupported parameters" do
    result = run_dnf_raw(%({"name": "bash", "state": 99, "cacheonly_bogus": true}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, installed, latest, present, removed, got: 99")
    result["msg"].as_s.wont_include("Unsupported parameters")
  end

  it "still accepts all documented params including use_backend choices" do
    result = run_dnf({"name" => "bash", "state" => "present-nowhere", "use_backend" => "auto", "disable_gpg_check" => "yes"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("value of state must be one of: absent, installed, latest, present, removed, got: present-nowhere")
  end

  # ansible-core 2.19.11, live-verified (use_backend: yum4 forced on
  # a Debian host to reach argspec validation): each of dnf's four
  # `type: list` params given an explicit YAML null fails with the
  # generic NoneType list-conversion message, while an empty string and
  # an omitted param both coerce to an empty list and pass. Round 900905
  # officel.httpd: this engine used to silently drop the null and
  # install the packages where ansible-playbook failed the task.
  {% for param in {"name", "enablerepo", "disablerepo", "exclude"} %}
    it "rejects an explicit null {{param.id}} with Ansible's NoneType message" do
      params = {{param}} == "name" ? {"state" => "present"} : {"name" => "bash", "state" => "present"}
      result = run_dnf_raw(params.to_json.sub("}", ", \"{{param.id}}\":null}"))
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("argument '{{param.id}}' is of type NoneType and we were unable to convert to list: " \
                                   "<class 'NoneType'> cannot be converted to a list")
    end
  {% end %}

  it "does not reject an empty-string list param (real argspec coerces it to an empty list)" do
    result = run_dnf({"name" => "bash", "state" => "present", "enablerepo" => ""})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("NoneType")
  end

  # Issue #776: the dnf5-backend branch used to return before the shared
  # checks, so a use_backend: dnf5 task skipped the explicit-null list
  # validation and ran the transaction on the empty-string name. dnf5.py
  # shares yumdnf's argument_spec with dnf.py, so real fails it with the
  # same NoneType message (live-verified vs 2.19.11).
  it "rejects an explicit null name under use_backend dnf5 too" do
    result = run_dnf_raw({"state" => "present", "use_backend" => "dnf5"}.to_json.sub("}", ", \"name\":null}"))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type NoneType and we were unable to convert to list: " \
                                  "<class 'NoneType'> cannot be converted to a list")
  end
end

describe "yum: argument-spec validation" do
  it "rejects an out-of-spec parameter with the dnf module's own message" do
    config = {
      "params" => {"name" => "bash", "state" => "present", "krikri_not_a_yum_param" => "true"},
      "vars"   => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
      "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
    }.to_json
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run("bin/plugins/yum", input: IO::Memory.new(config), output: stdout, error: stderr)
    result = JSON.parse(stdout.to_s)
    result["failed"].as_bool.must_equal(true)
    # ansible-core 2.21.6 has no modules/yum.py: the `yum:` spelling runs
    # the dnf MODULE through the action: yum -> ansible.builtin.dnf
    # redirect, so the argspec error names the dispatched backend and
    # lists dnf's spec (live-captured vs 2.21.6, issue #3119 - the old
    # (ansible.builtin.yum) spelling here was the 2.19-era modules/yum.py
    # shape, pinned end to end by the 3119-yum-argspec-backend-naming
    # corpus case).
    result["msg"].as_s.must_include("Unsupported parameters for (ansible.legacy.dnf) module: krikri_not_a_yum_param")
  end

  it "rejects a non-boolean value for a bool-typed param" do
    config = {
      "params" => {"name" => "bash", "state" => "present", "disable_gpg_check" => "sometimes"},
      "vars"   => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
      "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
    }.to_json
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run("bin/plugins/yum", input: IO::Memory.new(config), output: stdout, error: stderr)
    result = JSON.parse(stdout.to_s)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("The value 'sometimes' is not a valid boolean")
  end

  # Same live-verified NoneType argspec behavior as dnf's block above -
  # yum.py shares yumdnf's argument_spec for all four `type: list`
  # params (round 900905 officel.httpd's `enablerepo: ~` loop default
  # made ansible-playbook fail where this engine installed on).
  {% for param in {"name", "enablerepo", "disablerepo", "exclude"} %}
    it "rejects an explicit null {{param.id}} with Ansible's NoneType message" do
      params = {{param}} == "name" ? {"state" => "present"} : {"name" => "bash", "state" => "present"}
      result = run_yum_raw(params.to_json.sub("}", ", \"{{param.id}}\":null}"))
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("argument '{{param.id}}' is of type NoneType and we were unable to convert to list: " \
                                   "<class 'NoneType'> cannot be converted to a list")
    end
  {% end %}

  it "does not reject an empty-string list param (real argspec coerces it to an empty list)" do
    config = {
      "params" => {"name" => "bash", "state" => "present", "enablerepo" => ""},
      "vars"   => {"ansible_pkg_mgr" => JSON::Any.new("dnf")} of String => JSON::Any,
      "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
    }.to_json
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run("bin/plugins/yum", input: IO::Memory.new(config), output: stdout, error: stderr)
    result = JSON.parse(stdout.to_s)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("NoneType")
  end
end

# Issue #743: `yum: {autoremove: true}` with no `name:` is dnf.py's own
# documented nameless-autoremove usage (a yum: task redirects to the dnf
# action plugin) - real ansible runs the transaction (ok/changed on Rocky 9,
# live-verified) while this engine failed with "Missing required parameter:
# name" before the dnf.cr/dnf5.cr-shaped short-circuit was added.
describe "yum: nameless autoremove" do
  it "runs the autoremove transaction instead of a missing-name error (state omitted)" do
    result = run_yum_raw({"autoremove" => "true"}.to_json)
    msg = result["msg"]?.try(&.as_s) || ""
    refute(msg.includes?("Missing required parameter: name"))
  end

  it "runs the autoremove transaction instead of a missing-name error (state absent)" do
    result = run_yum_raw({"autoremove" => "true", "state" => "absent"}.to_json)
    msg = result["msg"]?.try(&.as_s) || ""
    refute(msg.includes?("Missing required parameter: name"))
  end
end

describe "dnf: yumdnf mutual exclusion + autoremove sanity" do
  it "rejects name together with list (presence-based, even for empty-string list)" do
    result = run_dnf({"name" => "gzip", "list" => ""})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: name|list")
  end

  it "counts the pkg alias as name for the name|list collision" do
    result = run_dnf({"pkg" => "gzip", "list" => "installed"})
    result["msg"].as_s.must_equal("parameters are mutually exclusive: name|list")
  end

  it "collides on best:false + nobest:false (presence, not truthiness)" do
    result = run_dnf({"name" => "gzip", "best" => "false", "nobest" => "false"})
    result["msg"].as_s.must_equal("parameters are mutually exclusive: best|nobest")
  end

  it "reports every colliding group in one message" do
    result = run_dnf({"name" => "gzip", "list" => "installed", "best" => "true", "nobest" => "true"})
    result["msg"].as_s.must_equal("parameters are mutually exclusive: name|list, best|nobest")
  end

  it "fires mutual exclusion before bool conversion (live-verified 2.19 order)" do
    result = run_dnf({"name" => "gzip", "list" => "installed", "disable_gpg_check" => "notabool"})
    result["msg"].as_s.must_equal("parameters are mutually exclusive: name|list")
  end

  it "does not collide when only one member of each group is present" do
    result = run_dnf({"name" => "gzip", "state" => "present"})
    # the plugin proceeds past validation into the (failing, dnf-less test
    # host) transaction - the assertion is that argspec never rejected it
    refute(result["msg"]?.try(&.as_s).try(&.includes?("mutually exclusive")))
  end

  it "fails autoremove with an explicit contradicting state" do
    result = run_dnf({"autoremove" => "true", "state" => "present"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Autoremove should be used alone or with state=absent")
  end

  it "carries the empty results list on the autoremove rejection" do
    # yumdnf.py's fail_json passes results=[], and the registered result
    # keeps the fail_json kwargs first, before failed/msg and the
    # controller's changed (live-verified vs ansible-core 2.14.18).
    result = run_dnf({"autoremove" => "true", "state" => "present"})
    result["results"].as_a.must_equal([] of JSON::Any)
    result.as_h.keys.must_equal(["results", "failed", "msg", "changed", "exception"])
  end

  it "fails autoremove with an explicit contradicting state even without name" do
    result = run_dnf({"autoremove" => "true", "state" => "present"})
    result["msg"].as_s.must_equal("Autoremove should be used alone or with state=absent")
  end

  it "runs the autoremove transaction instead of a missing-name error (state absent)" do
    result = run_dnf({"autoremove" => "true", "state" => "absent"})
    msg = result["msg"]?.try(&.as_s) || ""
    refute(msg.includes?("Missing required parameter: name"))
    refute(msg.includes?("Autoremove should be used alone"))
  end

  it "runs the autoremove transaction instead of a missing-name error (state omitted)" do
    result = run_dnf({"autoremove" => "true"})
    msg = result["msg"]?.try(&.as_s) || ""
    refute(msg.includes?("Missing required parameter: name"))
  end

  it "reports a bad explicit state before list queries run" do
    result = run_dnf({"name" => "gzip", "state" => "bogusstate"})
    result["msg"].as_s.must_equal("value of state must be one of: absent, installed, latest, present, removed, got: bogusstate")
  end
end

# Issue #2538 (live-verified vs ansible-core 2.21.6 on a Debian host):
# lock_timeout's check_type_int, the dict-name list conversion, the
# Python-str() rendering of non-string state choices, yumdnf's
# space-separated-name sanity check, the name/pkg alias both-set
# warning, and the dnf ACTION plugin's use/use_backend conflict.
describe "dnf: issue 2538 validation shapes" do
  it "rejects a non-integer lock_timeout string" do
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": "abc", "use_backend": "dnf"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(argument 'lock_timeout' is of type str and we were unable to convert to int: "'abc'" cannot be converted to an int))
  end

  it "rejects a fractional lock_timeout float" do
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": 1.5, "use_backend": "dnf"}))
    result["msg"].as_s.must_equal(%(argument 'lock_timeout' is of type float and we were unable to convert to int: "1.5" cannot be converted to an int))
  end

  it "rejects a container lock_timeout with the python repr" do
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": [30], "use_backend": "dnf"}))
    result["msg"].as_s.must_equal(%(argument 'lock_timeout' is of type list and we were unable to convert to int: "[30]" cannot be converted to an int))
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": {"a": "b"}, "use_backend": "dnf"}))
    result["msg"].as_s.must_equal(%(argument 'lock_timeout' is of type dict and we were unable to convert to int: "{'a': 'b'}" cannot be converted to an int))
  end

  it "rejects an explicit null lock_timeout" do
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": null, "use_backend": "dnf"}))
    result["msg"].as_s.must_equal(%(argument 'lock_timeout' is of type NoneType and we were unable to convert to int: "None" cannot be converted to an int))
  end

  it "accepts integral and bool lock_timeout values to the bindings gate" do
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": 45.0, "use_backend": "dnf", "_dnf_probe": "absent"}))
    result["msg"].as_s.must_include("Could not import the dnf python module")
    result = run_dnf_raw(%({"name": "bash", "lock_timeout": true, "use_backend": "dnf", "_dnf_probe": "absent"}))
    result["msg"].as_s.must_include("Could not import the dnf python module")
  end

  it "rejects a dict name with the list-conversion message" do
    result = run_dnf_raw(%({"name": {"a": "b"}, "state": "present", "use_backend": "dnf"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type dict and we were unable to convert to list: <class 'dict'> cannot be converted to a list")
  end

  it "renders non-string state choices the python way" do
    result = run_dnf_raw(%({"name": "bash", "state": ["present"], "use_backend": "dnf"}))
    result["msg"].as_s.must_equal("value of state must be one of: absent, installed, latest, present, removed, got: ['present']")
    result = run_dnf_raw(%({"name": "bash", "state": null, "use_backend": "dnf"}))
    result["msg"].as_s.must_equal("value of state must be one of: absent, installed, latest, present, removed, got: None")
    result = run_dnf_raw(%({"name": "bash", "state": true, "use_backend": "dnf"}))
    result["msg"].as_s.must_equal("value of state must be one of: absent, installed, latest, present, removed, got: True")
  end

  it "fails a space-separated name before the bindings probe" do
    result = run_dnf_raw(%({"name": "bash vim", "state": "present", "use_backend": "dnf", "_dnf_probe": "absent"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("It appears that a space separated string of packages was passed in as an argument. To operate on several packages, pass a comma separated string of packages or a list of packages.")
    result["results"]?.must_be_nil
  end

  it "carries the alias both-set warning onto the failure result" do
    result = run_dnf_raw(%({"pkg": "bash", "name": "vim", "state": "present", "use_backend": "dnf", "_dnf_probe": "absent"}))
    result["failed"].as_bool.must_equal(true)
    result["warnings"].as_a.map(&.as_s).must_include("Both option name and its alias pkg are set.")
  end

  it "fails use together with use_backend at the action level" do
    result = run_dnf({"name" => "bash", "use" => "dnf", "use_backend" => "dnf"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: ('use', 'use_backend')")
    result["_ansible_action_level"]?.try(&.as_bool?).must_equal(true)
  end

  it "fails with the bindings-probe shape (msg/results, no rc) when dnf cannot import" do
    result = run_dnf_raw(%({"name": "bash", "state": "present", "use_backend": "dnf", "_dnf_probe": "absent"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Could not import the dnf python module. Please install `python3-dnf` package. (attempted [")
    result["results"].as_a.must_equal([] of JSON::Any)
    result["rc"]?.must_be_nil
  end
end
