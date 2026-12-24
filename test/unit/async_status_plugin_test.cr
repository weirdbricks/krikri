require "../minitest_helper"
require "file_utils"

# Pins plugins/async_status.cr's result shapes against
# ansible.builtin.async_status (action plugin + async_status.py) at
# ansible-core 2.21.6, live-verified: the AnsibleModule fixed wording
# "missing required arguments:" (plural, even for one param), the
# not-found fail_json kwargs, the action's bool() coercion of
# started/finished (no schema warning ever - the coercion lands
# first), the module-rules forced finished/started, the unparsable-
# file still-running shape, and the joined-path lookup (a traversal
# or absolute jid resolves exactly where real's join_path puts it).
# Runs the compiled plugin binary via PluginSpecHelper, the same way
# PluginManager invokes it.
#
# The async dir the plugin binary resolves from HOME in its own
# process. Specs that need a home other than the real one pass
# `env: {"HOME" => home}` and compute their paths under that home;
# this process's ENV is never touched (issue #1191).
private def spec_home : String
  ENV["HOME"]? || "/tmp"
end

private def async_dir(home : String) : String
  File.join(home, ".ansible_async")
end

private def status_path(home : String, jid : String) : String
  File.join(async_dir(home), jid)
end

private def config_path(home : String, jid : String) : String
  File.join(async_dir(home), "#{jid}.config.json")
end

# Seeds one job file under a private home and runs the plugin binary
# against it, returning the plugin's JSON result. The private home
# goes to the CHILD only (issue #1191).
private def seeded_case(file_content : String, jid : String = "jseed.1", params : Hash(String, String)? = nil) : JSON::Any
  home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(async_dir(home))
  begin
    File.write(File.join(async_dir(home), jid), file_content)
    PluginSpecHelper.run("async_status", params || {"jid" => jid}, env: {"HOME" => home})
  ensure
    FileUtils.rm_r(home)
  end
end

describe "async_status plugin result shapes" do
  serial! # mutates process-global state (ENV / engine settings)

  it "phrases a missing jid like AnsibleModule's fixed wording (plural 'arguments')" do
    result = PluginSpecHelper.run("async_status", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: jid")
  end

  it "matches Ansible's exact not-found result shape" do
    jid = "#{Time.utc.to_unix}.#{Random::Secure.hex(6)}"
    begin
      result = PluginSpecHelper.run("async_status", {"jid" => jid})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("could not find job")
      result["ansible_job_id"].as_s.must_equal(jid)
      result["started"].as_bool.must_equal(true)
      result["finished"].as_bool.must_equal(true)
      result["results_file"].as_s.must_equal(status_path(spec_home, jid))
    ensure
      File.delete?(status_path(spec_home, jid))
      File.delete?(config_path(spec_home, jid))
    end
  end

  # The async_status ACTION plugin pre-seeds the result with the
  # job-file path before calling the module, using `results_file` in
  # status mode but `erased` in cleanup mode; the module's not-found
  # fail_json merges over that, so cleanup on a jid that never ran
  # reports `erased`, never `results_file` - live-verified 2.21.6.
  it "reports erased (not results_file) for a cleanup on a never-started jid" do
    jid = "#{Time.utc.to_unix}.#{Random::Secure.hex(6)}"
    begin
      result = PluginSpecHelper.run("async_status", {"jid" => jid, "mode" => "cleanup"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("could not find job")
      result["ansible_job_id"].as_s.must_equal(jid)
      result["started"].as_bool.must_equal(true)
      result["finished"].as_bool.must_equal(true)
      result["erased"].as_s.must_equal(status_path(spec_home, jid))
      result["results_file"]?.must_be_nil
    ensure
      File.delete?(status_path(spec_home, jid))
      File.delete?(config_path(spec_home, jid))
    end
  end

  # async_status.py declares supports_check_mode=True yet unlinks the
  # job file for mode=cleanup with no check-mode gate, so real
  # deletes it under --check too (issue #1804, live-verified 2.21.6).
  it "deletes a cleanup job's file even under --check, as ansible's module does" do
    jid = "#{Time.utc.to_unix}.#{Random::Secure.hex(6)}"
    home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(async_dir(home))
    begin
      File.write(status_path(home, jid), {"ansible_job_id" => jid, "started" => 1, "finished" => 1}.to_json)

      result = PluginSpecHelper.run("async_status",
        {"jid" => jid, "mode" => "cleanup", "_ansible_check_mode" => "true"},
        env: {"HOME" => home})

      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["ansible_job_id"].as_s.must_equal(jid)
      result["erased"].as_s.must_equal(status_path(home, jid))
      result["started"].as_bool.must_equal(false)
      result["finished"].as_bool.must_equal(false)
      File.exists?(status_path(home, jid)).must_equal(false)
    ensure
      FileUtils.rm_r(home)
    end
  end

  # Real joins the jid onto the async dir with no validity gate (the
  # shell's join_path / os.path.join): a traversal jid that misses is
  # a not-found at the joined path, an absolute jid reads that very
  # file, and an empty jid names the dir itself (still-running).
  # Live-verified vs 2.21.6 for all three.
  it "joins a traversal jid onto the async dir instead of rejecting it" do
    # A private home keeps the joined path inside the temp tree (the
    # real /etc/passwd would resolve and read as still-running).
    home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(async_dir(home))
    begin
      result = PluginSpecHelper.run("async_status",
        {"jid" => "../../../../etc/passwd"}, env: {"HOME" => home})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("could not find job")
      result["ansible_job_id"].as_s.must_equal("../../../../etc/passwd")
      result["results_file"].as_s.must_equal(
        File.join(async_dir(home), "../../../../etc/passwd"))
    ensure
      FileUtils.rm_r(home)
    end
  end

  it "reads an absolute jid as that very file, and deletes it in cleanup mode" do
    home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(async_dir(home))
    absjob = File.join(home, "absjob-#{Random::Secure.hex(4)}")
    File.write(absjob, {"changed" => true, "rc" => 0, "msg" => ""}.to_json)
    begin
      result = PluginSpecHelper.run("async_status", {"jid" => absjob}, env: {"HOME" => home})
      result["failed"]?.must_be_nil
      result["finished"].as_bool.must_equal(true)
      result["results_file"].as_s.must_equal(absjob)

      cleaned = PluginSpecHelper.run("async_status",
        {"jid" => absjob, "mode" => "cleanup"}, env: {"HOME" => home})
      cleaned["erased"].as_s.must_equal(absjob)
      File.exists?(absjob).must_equal(false)
    ensure
      FileUtils.rm_r(home)
    end
  end

  it "cleans only krikri-marked job sidecars in cleanup mode, leaving seeded files alone" do
    home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(async_dir(home))
    begin
      jid = "jseed.1"
      File.write(status_path(home, jid), "{}")
      File.write(config_path(home, jid), "cfg")
      File.write(File.join(async_dir(home), "#{jid}.err"), "err")
      File.write(File.join(async_dir(home), "#{jid}.run"), "run")
      File.write(File.join(async_dir(home), "#{jid}.tmp"), "tmp")

      PluginSpecHelper.run("async_status", {"jid" => jid, "mode" => "cleanup"}, env: {"HOME" => home})
      File.exists?(status_path(home, jid)).must_equal(false)
      File.exists?(config_path(home, jid)).must_equal(true)
      File.exists?(File.join(async_dir(home), "#{jid}.err")).must_equal(true)

      marked = "jseed.2"
      File.write(status_path(home, marked), "{}")
      File.write(config_path(home, marked), %({"__krikri_async_sidecar":true}))
      File.write(File.join(async_dir(home), "#{marked}.err"), "err")
      File.write(File.join(async_dir(home), "#{marked}.run"), "run")
      PluginSpecHelper.run("async_status", {"jid" => marked, "mode" => "cleanup"}, env: {"HOME" => home})
      File.exists?(status_path(home, marked)).must_equal(false)
      File.exists?(config_path(home, marked)).must_equal(false)
      File.exists?(File.join(async_dir(home), "#{marked}.err")).must_equal(false)
      File.exists?(File.join(async_dir(home), "#{marked}.run")).must_equal(false)
    ensure
      FileUtils.rm_r(home)
    end
  end

  it "answers an empty jid with the still-running shape at the dir path" do
    # Without the directory the answer is "could not find job" instead.
    Dir.mkdir_p(File.join(spec_home, ".ansible_async"))
    result = PluginSpecHelper.run("async_status", {"jid" => ""})

    result["failed"]?.must_be_nil
    result["ansible_job_id"].as_s.must_equal("")
    result["started"].as_bool.must_equal(true)
    result["finished"].as_bool.must_equal(false)
    result["results_file"].as_s.must_equal(File.join(spec_home, ".ansible_async") + "/")
  end

  it "still reports a finished job's own result in status mode" do
    result = seeded_case({"finished" => 1, "changed" => true, "rc" => 0}.to_json)

    result["failed"]?.must_be_nil
    result["finished"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(0)
  end

  it "carries changed:false on a failed job file that lacks it" do
    # async_wrapper's Timeout exceeded record has no changed key, yet
    # UnifiedTaskResult exports changed:false to callbacks and registers.
    result = seeded_case({"msg" => "Timeout exceeded", "failed" => true, "child_pid" => 1234}.to_json)

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Timeout exceeded")
    result["child_pid"].as_i64.must_equal(1234)
  end

  # The controller converts the merged action result's fields
  # (live-verified vs 2.21.6): a non-bool finished reads by Python
  # truthiness AND warns the one-line conversion text in the result's
  # warnings list; a null finished exports false silently.
  it "coerces finished by Python truthiness with the conversion warning" do
    {
      {"finished" => 1} => true,
      {"finished" => 0} => false,
      {"finished" => "yes"} => true,
      {"finished" => "no"} => true,
      {"finished" => 1.5} => true,
      {"finished" => 0.0} => false,
      {"finished" => ""} => false,
      {"finished" => [] of Int32} => false,
    }.each do |file, expected|
      result = seeded_case("{\"started\": 1, \"finished\": #{file["finished"].to_json}}")
      result["finished"].as_bool.must_equal(expected)
      result["warnings"].as_a[0].as_s.must_match(/was converted to bool\./)
    end
    null_case = seeded_case({"started" => 1, "finished" => nil}.to_json)
    null_case["finished"].as_bool.must_equal(false)
    null_case["warnings"]?.must_be_nil
  end

  # The module only returns the file's own finished when BOTH keys
  # exist: no `started` forces finished (and overwrites the jid echo),
  # `started` without `finished` forces not-finished (live-verified).
  it "forces finished by the module's started-key rules" do
    no_started = seeded_case({"finished" => 0, "ansible_job_id" => "DIFFERENT"}.to_json)
    no_started["finished"].as_bool.must_equal(true)
    no_started["ansible_job_id"].as_s.must_equal("jseed.1")

    started_only = seeded_case({"started" => 1, "rc" => 0}.to_json)
    started_only["finished"].as_bool.must_equal(false)
    started_only["started"].as_bool.must_equal(true)
  end

  # An unparsable job file (garbage, empty) reads as still running -
  # async_status.py's read-failure exit over the seeded base dict.
  it "answers an unparsable job file with the still-running shape" do
    ["not json at all", ""].each do |content|
      result = seeded_case(content)
      result["failed"]?.must_be_nil
      result["started"].as_bool.must_equal(true)
      result["finished"].as_bool.must_equal(false)
    end
  end

  # A directory at the job path also reads still-running in status
  # mode, but cleanup dies unlinking it with the OS error verbatim.
  it "dies unlinking a directory job path in cleanup mode" do
    home = File.join(Dir.tempdir, "krikri-async-status-spec-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(File.join(async_dir(home), "jseed.1"))
    begin
      result = PluginSpecHelper.run("async_status",
        {"jid" => "jseed.1", "mode" => "cleanup"}, env: {"HOME" => home})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/Is a directory/)
      result["erased"].as_s.must_equal(status_path(home, "jseed.1"))
    ensure
      FileUtils.rm_r(home)
    end
  end

  # A non-dict job file crashes the module's key handling with the
  # exact exception wordings real prints (live-verified 2.21.6).
  it "crashes a non-dict job file with the module's key-handling wording" do
    {
      "123"       => "argument of type 'int' is not iterable",
      "null"      => "argument of type 'NoneType' is not iterable",
      "true"      => "argument of type 'bool' is not iterable",
      "1.5"       => "argument of type 'float' is not iterable",
      "\"hello\"" => "'str' object does not support item assignment",
      "[1,2,3]"   => "list indices must be integers or slices, not str",
    }.each do |content, detail|
      result = seeded_case(content)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: #{detail}")
      result["finished"].as_bool.must_equal(false)
    end
  end

  # The one print that never becomes a module result (both key names
  # as substrings, no '{' line) dies at deserialization instead.
  it "reports the module_stdout deserialization failure for the both-keys print" do
    result = seeded_case("[\"started\",\"finished\"]")
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Module result deserialization failed: No start of json char found")
    result["module_stdout"].as_s.must_equal("\n[\"started\", \"finished\"]\n")
    result["rc"].as_i.must_equal(0)
  end

  # The task-result verdict: an explicit failed wins by truthiness,
  # a missing/null failed falls to the CONVERTED rc != 0 (rc "0"
  # converts to 0 and passes, rc "2" fails, 0.0/False pass -
  # live-verified vs 2.21.6).
  it "reads the failed verdict by truthiness then native rc" do
    {
      {"rc" => 2} => true,
      {"rc" => "0"} => false,
      {"rc" => 0.0} => false,
      {"rc" => 2, "failed" => 0} => false,
      {"rc" => 2, "failed" => nil} => true,
      {"rc" => 0, "failed" => "yes"} => true,
      {"rc" => 0, "failed" => ""} => false,
    }.each do |file, expected_failed|
      result = seeded_case(file.to_json)
      if expected_failed
        # The wire carries the converted verdict: bool failed, or a
        # truthy non-bool converted to bool true with its warning.
        result["failed"].as_bool.must_equal(true)
      else
        result["failed"]?.must_be_nil
      end
    end
  end

  # A truthy non-string stdout with no stdout_lines companion dies in
  # the controller's splitlines derivation (stdout first, live-
  # verified); a falsy one, or any companion, rides verbatim.
  it "dies on a truthy non-string stdout with no lines companion" do
    result = seeded_case({"stdout" => 123, "changed" => false}.to_json)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: 'int' object has no attribute 'splitlines'")

    ok = seeded_case({"stdout" => 123, "stdout_lines" => ["a"], "changed" => false}.to_json)
    ok["failed"]?.must_be_nil
    ok["stdout"].as_i.must_equal(123)
  end

  # warnings/deprecations conversion: non-list truthy discards with
  # its own warning, list items stringify, a dict deprecation item
  # that converts dies hashing (the bare unhashable failure), a
  # non-dict item warns and rides raw in the warnings list.
  it "converts warnings and deprecations the controller way" do
    non_list = seeded_case({"warnings" => "oops"}.to_json)
    non_list["warnings"].as_a[0].as_s.must_equal(
      "Task result `warnings` was str instead of list and has been discarded.")
    non_list["warnings"].as_a[1].as_s.must_equal(
      "Value for result key 'warnings' of type str was converted to list.")

    items = seeded_case({"warnings" => [123, true, nil]}.to_json)
    items["warnings"].as_a.map(&.as_s).must_equal(["123", "True", "None"])

    # A dict deprecation item that fails conversion dies hashing in
    # the capture: the whole field is replaced with None (its warning
    # rides after the invalid-item warning) and the task still passes.
    replaced = seeded_case({"deprecations" => [{"msg" => "m", "collection_name" => "c1"}]}.to_json)
    replaced["failed"]?.must_be_nil
    replaced["deprecations"]?.must_be_nil

    raw_item = seeded_case({"deprecations" => [123]}.to_json)
    raw_item["failed"]?.must_be_nil
    raw_item["warnings"].as_a[0].as_s.must_match(/invalid item/)
    raw_item["warnings"].as_a[1].as_i.must_equal(123)
  end

  it "leaves a null rc unwarned and absent" do
    result = seeded_case({"started" => true, "finished" => true, "rc" => nil}.to_json)
    result["rc"]?.must_be_nil
    result["warnings"]?.must_be_nil
  end

  it "parses rc strings with Python's int literal grammar and keeps wide ints" do
    {"_1", "1__2", "1_", "1.0", "true"}.each do |bad|
      result = seeded_case({"started" => true, "finished" => true, "rc" => bad}.to_json)
      result["rc"]?.must_be_nil
      result["warnings"].as_a[0].as_s.must_equal(
        "Value for result key 'rc' of type str was replaced with None.")
    end

    ok = seeded_case({"started" => true, "finished" => true, "rc" => " 1_2 "}.to_json)
    ok["rc"].as_i64.must_equal(12)
    ok["warnings"].as_a[0].as_s.must_equal(
      "Value for result key 'rc' of type str was converted to int.")

    wide = seeded_case({"started" => true, "finished" => true, "rc" => "999999999999999999999999999999"}.to_json)
    wide["failed"].as_bool.must_equal(true)
    wide["warnings"].as_a[0].as_s.must_equal(
      "Value for result key 'rc' of type str was converted to int.")
    (Krikri.bigint_digits(wide["rc"]?) == "999999999999999999999999999999").must_equal(true)
  end

  it "parses Python json nonfinite values and wide integer literals" do
    nan = seeded_case(%({"started": true, "finished": true, "rc": NaN}))
    nan["finished"].as_bool.must_equal(true)
    nan["rc"]?.must_be_nil
    nan["failed"]?.must_be_nil
    nan["warnings"].as_a.map(&.as_s).must_include(
      "Value for result key 'rc' of type float was replaced with None.")

    inf = seeded_case(%({"started": true, "finished": true, "x": Infinity}))
    inf["finished"].as_bool.must_equal(true)
    inf["x"].as_f.infinite?.must_equal(1)

    wide = seeded_case(%({"started": true, "finished": true, "rc": 999999999999999999999999999999}))
    wide["finished"].as_bool.must_equal(true)
    wide["failed"].as_bool.must_equal(true)
    wide["warnings"]?.must_be_nil
    (Krikri.bigint_digits(wide["rc"]?) == "999999999999999999999999999999").must_equal(true)
  end

  it "keeps invalid deprecation raw items before the stringified tail and marks them raw" do
    result = seeded_case({"deprecations" => [123, "str"]}.to_json)
    warnings = result["warnings"].as_a
    warnings[0].as_s.must_match(/invalid item: 'int' object has no attribute 'pop'/)
    warnings[1].as_i64.must_equal(123)
    warnings[2].as_s.must_match(/invalid item: 'str' object has no attribute 'pop'/)
    warnings[3].as_s.must_equal("str")
    warnings[4].as_s.must_equal("123")
    warnings[5].as_s.must_equal("str")
    result["_ansible_warning_raw_indices"].as_a.map(&.as_i64).must_equal([1_i64, 3_i64])
  end

  it "mirrors the in-place deprecation mutation in the replaced warning obj" do
    result = seeded_case({"deprecations" => [{"msg" => "m", "collection_name" => "c1"}]}.to_json)
    obj = result["_ansible_conversion_obj"].as_h
    text = "Value for result key 'deprecations' of type list was replaced with None."
    obj[text].to_json.must_equal(%([{"msg":"m"}]))

    badmsg = seeded_case({"deprecations" => [{"msg" => 123, "collection_name" => "ansible.builtin"}]}.to_json)
    obj2 = badmsg["_ansible_conversion_obj"].as_h
    obj2[text].to_json.must_equal(
      %([{"deprecator":{"__krikri_plugin_info__":{"resolved_name":"ansible.builtin","type":null}}}]))
  end
end
