require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/facts_gatherer"
require "../../src/krikri/in_process_module_dispatch"

# The gather_facts ACTION's FACTS_MODULES dispatch (issue #3117): every
# entry runs and the results merge, failed entries collect into the
# failed_modules wrapper "The following modules failed to execute: ...",
# and the PARALLEL form's failed payloads carry the async copy's job id and
# `finished` flag where the serial form's carry neither. The parallel
# payload shape cannot live in the divergence corpus: its `ansible_job_id`
# is a fresh random `j<digits>.<pid>` on every run (real's
# async_wrapper's), so no recorded transcript can pin it - this asserts
# the shape and the jid FORMAT instead (the same contract
# AsyncJobs.generate_jid documents for the ASYNC POLL lines).
describe "Krikri::FactsGatherer FACTS_MODULES dispatch (facts_multi_module_dispatch_test.cr)" do
  # InProcessModuleDispatch.handler is process-global and
  # ANSIBLE_ASYNC_DIR resolves in-process (the async job files land there).
  exclusive!

  private def module_entry(name : String, plugin : String = "",
                           warnings : Array(String) = [] of String,
                           params : Hash(String, String) = {} of String => String) : JSON::Any
    JSON.parse({
      "name"     => name,
      "kind"     => "module",
      "plugin"   => plugin.empty? ? name : plugin,
      "warnings" => warnings,
      "params"   => params,
    }.to_json)
  end

  private def gather_config(entries : Array(JSON::Any), async : Bool = false) : JSON::Any
    values = {} of String => JSON::Any
    values["_module_name"] = JSON::Any.new("ansible.builtin.gather_facts")
    values["_facts_action_call"] = JSON::Any.new("true")
    # The plan rides the strings-only param wire as JSON text, exactly
    # like the dispatch sites send it.
    values["_facts_modules"] = JSON::Any.new(entries.to_json)
    values["_ansible_gather_async"] = JSON::Any.new(async.to_s)
    JSON.parse({
      "host"   => {"name" => "testhost", "user" => "root", "port" => 22},
      "vars"   => {} of String => JSON::Any,
      "params" => values,
    }.to_json)
  end

  private def with_async_dir(&)
    original = ENV["ANSIBLE_ASYNC_DIR"]?
    dir = File.join(Dir.tempdir, "krikri-facts-multi-async-#{Random::Secure.hex(4)}")
    ENV["ANSIBLE_ASYNC_DIR"] = dir
    yield
  ensure
    original ? (ENV["ANSIBLE_ASYNC_DIR"] = original) : ENV.delete("ANSIBLE_ASYNC_DIR")
    FileUtils.rm_rf(dir) if dir
    Krikri::InProcessModuleDispatch.handler = nil
  end

  it "runs every entry and merges the facts like _combine_task_result" do
    with_async_dir do
      seen = [] of String
      Krikri::InProcessModuleDispatch.handler = ->(name : String, _config : JSON::Any) : String? {
        seen << name
        case name
        when "first"
          {"changed" => false, "failed" => false, "ansible_facts" => {"a" => 1, "nested" => {"x" => 1}}}.to_json
        else
          {"changed" => false, "failed" => false, "ansible_facts" => {"a" => 2, "b" => 3, "nested" => {"y" => 2}}}.to_json
        end
      }
      result = JSON.parse(Krikri::FactsGatherer.run(gather_config([module_entry("first"), module_entry("second")])))

      seen.must_equal(["first", "second"])
      facts = result["ansible_facts"].as_h
      # The later module wins a scalar conflict; nested dicts deep-merge.
      facts["a"].as_i.must_equal(2)
      facts["b"].as_i.must_equal(3)
      facts["nested"].as_h.keys.sort!.must_equal(["x", "y"])
    end
  end

  it "books failed entries under failed_modules with one payload per entry" do
    with_async_dir do
      Krikri::InProcessModuleDispatch.handler = ->(name : String, _config : JSON::Any) : String? {
        {"changed" => false, "failed" => true, "msg" => "#{name} exploded"}.to_json
      }
      result = JSON.parse(Krikri::FactsGatherer.run(gather_config([module_entry("first"), module_entry("second")])))

      result["msg"].as_s.must_equal("The following modules failed to execute: first, second.")
      failed = result["failed_modules"].as_h
      failed.keys.must_equal(["first", "second"])
      payload = failed["first"].as_h
      payload["msg"].as_s.must_equal("first exploded")
      payload["failed"].as_bool.must_equal(true)
      payload["exception"].as_s.must_equal("(traceback unavailable)")
      # The serial form carries no async keys at all.
      payload.has_key?("ansible_job_id").must_equal(false)
      payload.has_key?("finished").must_equal(false)
    end
  end

  it "keeps the async copy's job id and finished flag on parallel failed payloads" do
    with_async_dir do
      Krikri::InProcessModuleDispatch.handler = ->(name : String, _config : JSON::Any) : String? {
        {"changed" => false, "failed" => true, "msg" => "#{name} exploded"}.to_json
      }
      result = JSON.parse(Krikri::FactsGatherer.run(gather_config([module_entry("first"), module_entry("second")], async: true)))

      failed = result["failed_modules"].as_h
      jids = ["first", "second"].map do |name|
        payload = failed[name].as_h
        payload["finished"].as_bool.must_equal(true)
        payload["msg"].as_s.must_equal("#{name} exploded")
        jid = payload["ansible_job_id"]?.try(&.as_s?)
        jid.wont_be_nil
        jid.to_s.must_match(/\Aj\d+\.\d+\z/)
        jid.to_s
      end
      # One async job per entry (each FACTS_MODULES name is its own
      # async_wrapper job in real), so the two jids differ - and the job
      # file each one names holds the module's own result.
      jids.uniq.size.must_equal(2)
      jids.each do |jid|
        File.exists?(File.join(ENV["ANSIBLE_ASYNC_DIR"].to_s, jid)).must_equal(true)
      end
    end
  end

  it "collects skipped entries into the skipped_modules wrapper" do
    with_async_dir do
      Krikri::InProcessModuleDispatch.handler = ->(name : String, _config : JSON::Any) : String? {
        {"changed" => false, "failed" => false, "skipped" => true, "msg" => "#{name} skipped"}.to_json
      }
      result = JSON.parse(Krikri::FactsGatherer.run(gather_config([module_entry("first"), module_entry("second")])))

      result["msg"].as_s.must_equal("The following modules were skipped: first, second.")
      result["skipped"].as_bool.must_equal(true)
      skipped = result["skipped_modules"].as_h
      skipped.keys.must_equal(["first", "second"])
      skipped["first"].as_h["msg"].as_s.must_equal("first skipped")
    end
  end

  it "rides each entry's pop warnings onto its payload and the merged result" do
    with_async_dir do
      Krikri::InProcessModuleDispatch.handler = ->(name : String, _config : JSON::Any) : String? {
        {"changed" => false, "failed" => true, "msg" => "#{name} exploded"}.to_json
      }
      entries = [
        module_entry("first", warnings: ["Not passing subset(min) to first"]),
        module_entry("second", warnings: ["Not passing filter(hostname) to second"]),
      ]
      result = JSON.parse(Krikri::FactsGatherer.run(gather_config(entries)))

      expected = ["Not passing subset(min) to first", "Not passing filter(hostname) to second"]
      result["warnings"].as_a.map(&.as_s).must_equal(expected)
      result["failed_modules"].as_h["first"].as_h["warnings"].as_a.map(&.as_s).must_equal(expected)
      result["failed_modules"].as_h["second"].as_h["warnings"].as_a.map(&.as_s).must_equal(expected)
    end
  end
end
