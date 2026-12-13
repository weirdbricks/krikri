require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Ansible's gather_facts ACTION plugin pops its own `parallel` option and
# hands every other task arg to the ansible.legacy.setup module it runs, so
# a key setup's argument spec does not know fails INSIDE that module and
# comes back as the action's "The following modules failed to execute:
# ansible.legacy.setup." wrapper with the module's failure under
# failed_modules. krikri's gather_facts plugin used to ignore unknown keys
# and report the task ok (issue #933).
#
# Every expected shape below was captured from an ansible-playbook 2.21.6
# run of the same task on a local connection (see the issue's playbook).
describe "Krikri::FactsGatherer unknown-parameter failures (facts_gather_param_validation_test.cr)" do
  # A parallel (async) gather leaves its job file in AsyncJobs.dir, which
  # resolves ANSIBLE_ASYNC_DIR/HOME in-process - so the override cannot go
  # to a child, and a non-serial test would keep reading it (the reason
  # async_jobs_test.cr quiesces too).
  exclusive!

  private def in_temp_async_dir(&)
    original = ENV["ANSIBLE_ASYNC_DIR"]?
    dir = File.join(Dir.tempdir, "krikri-facts-gather-async-#{Random::Secure.hex(4)}")
    ENV["ANSIBLE_ASYNC_DIR"] = dir
    yield dir
  ensure
    original ? (ENV["ANSIBLE_ASYNC_DIR"] = original) : ENV.delete("ANSIBLE_ASYNC_DIR")
    FileUtils.rm_rf(dir) if dir
  end

  # `_first_gather` off keeps interpreter discovery - and the
  # environment-dependent warning and discovered-interpreter fact it
  # stamps - out of these payloads; the failure shape itself is identical
  # either way.
  private def config(params = {} of String => JSON::Any,
                     module_name : String = "ansible.builtin.gather_facts",
                     async : Bool = false,
                     first_gather : Bool = false) : JSON::Any
    values = {} of String => JSON::Any
    values["_first_gather"] = JSON::Any.new(first_gather.to_s)
    values["_module_name"] = JSON::Any.new(module_name)
    values["_ansible_gather_async"] = JSON::Any.new("true") if async
    params.each { |key, value| values[key] = value }
    JSON.parse({
      "host"   => {"name" => "testhost", "user" => "root", "port" => 22},
      "vars"   => {} of String => JSON::Any,
      "params" => values,
    }.to_json)
  end

  private def flag(value : String) : JSON::Any
    JSON::Any.new(value)
  end

  it "wraps a rejected gather_facts task arg the way the action plugin does" do
    result = JSON.parse(Krikri::FactsGatherer.run(config({"parallel_bogus" => flag("true")})))

    message = "Unsupported parameters for (ansible.legacy.setup) module: parallel_bogus. " \
              "Supported parameters include: fact_path, filter, gather_subset, gather_timeout."
    result["msg"].as_s.must_equal("The following modules failed to execute: ansible.legacy.setup.")
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["ansible_facts"].as_h.must_be_empty

    failed = result["failed_modules"].as_h["ansible.legacy.setup"].as_h
    failed["msg"].as_s.must_equal(message)
    failed["failed"].as_bool.must_equal(true)
    failed["changed"].as_bool.must_equal(false)
    failed["exception"].as_s.must_equal("(traceback unavailable)")
    failed["deprecations"].as_a.must_be_empty
    failed["warnings"].as_a.must_be_empty
    # The serial form of the failure runs no async job, so real's module
    # result carries neither the job id nor the async-status `finished`.
    failed.has_key?("ansible_job_id").must_equal(false)
    failed.has_key?("finished").must_equal(false)
  end

  it "adds the async job id and finished flag for a parallel: gather" do
    in_temp_async_dir do
      result = JSON.parse(Krikri::FactsGatherer.run(config({"parallel_bogus" => flag("true")}, async: true)))

      failed = result["failed_modules"].as_h["ansible.legacy.setup"].as_h
      # Real's jid is "j<random digits>.<pid>" (the action plugin's
      # secrets.randbelow plus async_wrapper's pid), so only the shape can be
      # asserted.
      failed["ansible_job_id"].as_s.must_match(/\Aj\d+\.\d+\z/)
      failed["finished"].as_bool.must_equal(true)
    end
  end

  it "fails a direct setup: task with the invoked name and no wrapper" do
    result = JSON.parse(Krikri::FactsGatherer.run(
      config({"bogus" => flag("true")}, module_name: "ansible.builtin.setup")))

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (ansible.builtin.setup) module: bogus. " \
      "Supported parameters include: fact_path, filter, gather_subset, gather_timeout.")
    result.as_h.has_key?("failed_modules").must_equal(false)
  end

  it "stamps the interpreter a direct setup task discovered when it fails" do
    first = JSON.parse(Krikri::FactsGatherer.run(
      config({"bogus" => flag("true")}, module_name: "ansible.builtin.setup", first_gather: true)))

    first["failed"].as_bool.must_equal(true)
    first["changed"].as_bool.must_equal(false)
    first["ansible_facts"].as_h.keys.must_equal(["discovered_interpreter_python"])
    stamp = first["ansible_facts"].as_h["discovered_interpreter_python"].as_s
    stamp.wont_be_empty
    first.as_h.has_key?("failed_modules").must_equal(false)
    # Live-verified vs 2.21.6: a failed direct setup: task whose invocation
    # ran discovery reports the bare discovery note in its `warnings` list
    # (the registered result keeps it) and the doclink-bearing
    # controller-side line on the marker.
    first["warnings"].as_a.map(&.as_s).must_equal([
      "Host 'testhost' is using the discovered Python interpreter at '#{stamp}', " \
      "but future installation of another Python interpreter could cause a different interpreter to be discovered.",
    ])
    first["_ansible_discovery_warning"].as_a.first.as_s.must_include(" See https://")

    # A later setup: task never runs discovery (real caches the discovered
    # interpreter in the host's facts), so its failure carries no stamp.
    later = JSON.parse(Krikri::FactsGatherer.run(
      config({"bogus" => flag("true")}, module_name: "ansible.builtin.setup")))
    later["failed"].as_bool.must_equal(true)
    later.as_h.has_key?("ansible_facts").must_equal(false)
    later.as_h.has_key?("warnings").must_equal(false)
    later.as_h.has_key?("_ansible_discovery_warning").must_equal(false)
  end

  # Real's setup module fails from INSIDE the fact module for a rejected
  # gather_subset token or an unconvertible gather_timeout, so the action
  # wraps those exactly like an argument-spec rejection (issue #2551).
  it "wraps a rejected gather_subset token the way the action plugin does" do
    result = JSON.parse(Krikri::FactsGatherer.run(config({"gather_subset" => JSON.parse(%(["bogus"]))})))

    result["failed"].as_bool.must_equal(true)
    result["ansible_facts"].as_h.must_be_empty
    result["msg"].as_s.must_equal("The following modules failed to execute: ansible.legacy.setup.")
    failed = result["failed_modules"].as_h["ansible.legacy.setup"].as_h
    failed["msg"].as_s.starts_with?("Bad subset 'bogus' given to Ansible.").must_equal(true)
    failed["exception"].as_s.must_equal("(traceback unavailable)")
    failed["failed"].as_bool.must_equal(true)
  end

  it "wraps an unconvertible gather_timeout the way the action plugin does" do
    result = JSON.parse(Krikri::FactsGatherer.run(config({"gather_timeout" => flag("abc")})))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("The following modules failed to execute: ansible.legacy.setup.")
    result["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "argument 'gather_timeout' is of type str and we were unable to convert to int: \"'abc'\" cannot be converted to an int")
  end

  it "reports a non-numeric gather_timeout the way Ansible's int checker does" do
    float = JSON.parse(Krikri::FactsGatherer.run(config({"gather_timeout" => JSON.parse("1.5")})))
    float["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "argument 'gather_timeout' is of type float and we were unable to convert to int: \"1.5\" cannot be converted to an int")

    list = JSON.parse(Krikri::FactsGatherer.run(config({"gather_timeout" => JSON.parse("[1]")})))
    list["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "argument 'gather_timeout' is of type list and we were unable to convert to int: \"[1]\" cannot be converted to an int")

    # A null option never reaches the module through the gather_facts action
    # (it strips Nones), so it gathers; a direct setup: task passes it on.
    null = JSON.parse(Krikri::FactsGatherer.run(config({"gather_timeout" => JSON::Any.new(Krikri::NONE_SENTINEL)})))
    expect(falsey?(null["failed"]?.try(&.as_bool))).must_equal(true)
    direct = JSON.parse(Krikri::FactsGatherer.run(
      config({"gather_timeout" => JSON::Any.new(Krikri::NONE_SENTINEL)}, module_name: "ansible.builtin.setup")))
    direct["msg"].as_s.must_equal(
      "argument 'gather_timeout' is of type NoneType and we were unable to convert to int: \"None\" cannot be converted to an int")
  end

  it "reports a dict gather_subset/filter the way Ansible's list checker does" do
    subset = JSON.parse(Krikri::FactsGatherer.run(config({"gather_subset" => JSON.parse(%({"a": "b"}))})))
    subset["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "argument 'gather_subset' is of type dict and we were unable to convert to list: <class 'dict'> cannot be converted to a list")

    filter = JSON.parse(Krikri::FactsGatherer.run(config({"filter" => JSON.parse(%({"a": "b"}))})))
    filter["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "argument 'filter' is of type dict and we were unable to convert to list: <class 'dict'> cannot be converted to a list")
  end

  it "fails a direct setup task on a rejected subset without the action wrapper" do
    result = JSON.parse(Krikri::FactsGatherer.run(
      config({"gather_subset" => JSON.parse(%(["bogus"]))}, module_name: "ansible.builtin.setup")))

    result["failed"].as_bool.must_equal(true)
    result.as_h.has_key?("failed_modules").must_equal(false)
    result["msg"].as_s.starts_with?("Bad subset 'bogus' given to Ansible.").must_equal(true)
  end

  it "sorts several unknown parameters like Ansible's UnsupportedError" do
    result = JSON.parse(Krikri::FactsGatherer.run(
      config({"zeta" => flag("true"), "alpha" => flag("true")})))

    result["failed_modules"].as_h["ansible.legacy.setup"].as_h["msg"].as_s.must_equal(
      "Unsupported parameters for (ansible.legacy.setup) module: alpha, zeta. " \
      "Supported parameters include: fact_path, filter, gather_subset, gather_timeout.")
  end

  it "never fails on parallel itself - the action consumes it" do
    in_temp_async_dir do
      result = JSON.parse(Krikri::FactsGatherer.run(config({"parallel" => flag("true")}, async: true)))

      expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
      result["ansible_facts"].as_h.wont_be_empty
    end
  end

  it "never fails on a null-valued unknown parameter - the action strips Nones" do
    result = JSON.parse(Krikri::FactsGatherer.run(config({"parallel_bogus" => JSON::Any.new(nil)})))

    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    result["ansible_facts"].as_h.wont_be_empty
  end
end
