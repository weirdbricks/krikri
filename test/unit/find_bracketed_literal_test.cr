require "../minitest_helper"
require "json"

# Issue #3760: a JSON-looking (bracketed) string given to find's list
# options is a literal string in ansible-core - check_type_list only
# comma-splits it, so '["/tmp/x"]' is ONE path member that is not a
# directory, never a decoded array. The plugin used to run a legacy
# bracketed-JSON decode on unmarked values, which matched the decoded
# directory under both the alias (path) and the canonical (paths)
# spelling. Live-verified against ansible-core 2.21.6.
private def run_find_3760(params : Hash(String, String)) : JSON::Any
  config = {
    "params" => params,
    "vars"   => Hash(String, JSON::Any).new,
    "host"   => {"name" => "localhost", "vars" => Hash(String, JSON::Any).new},
  }.to_json
  stdout = IO::Memory.new
  Process.run("bin/plugins/find", input: IO::Memory.new(config), output: stdout, error: stdout)
  JSON.parse(stdout.to_s)
end

describe "find: bracketed JSON-looking list string stays literal" do
  it "keeps a bracketed string under the canonical paths spelling as one literal member" do
    result = run_find_3760({"paths" => "[\"/tmp/krikri-issue-3760-no-such-dir\"]"})
    result["matched"].as_i.must_equal(0)
    result["warnings"].as_a.any? { |warning| warning.as_s.includes?("is not a directory") }.must_equal(true)
  end

  it "keeps a bracketed string under the path alias spelling as one literal member" do
    result = run_find_3760({"path" => "[\"/tmp/krikri-issue-3760-no-such-dir\"]"})
    result["matched"].as_i.must_equal(0)
    result["warnings"].as_a.any? { |warning| warning.as_s.includes?("is not a directory") }.must_equal(true)
  end

  it "still comma-splits a plain multi-path string" do
    result = run_find_3760({"paths" => "/tmp/krikri-issue-3760-no-such-dir,/tmp/krikri-issue-3760-no-such-dir-2"})
    result["matched"].as_i.must_equal(0)
  end
end
