require "../minitest_helper"
require "../../src/krikri/unknown_error_refill"

# Pins ansible-core 2.21.6's refill of a failed result's Python-falsy msg
# (`UnifiedTaskResult.__post_init__`: `str(msg or 'Unknown error.')`, then
# `_create_from_exception`'s refill). Live-verified against real
# ansible-playbook for every falsy shape on `fail:` and for a library
# module's `fail_json(msg="")`; 2.19.11 kept the native falsy value.
describe "Krikri.unknown_error_refill" do
  it "refills every Python-falsy msg shape with the Unknown-error brief" do
    [%({"failed": true, "msg": ""}),
     %({"failed": true, "msg": null}),
     %({"failed": true, "msg": false}),
     %({"failed": true, "msg": 0}),
     %({"failed": true, "msg": 0.0}),
     %({"failed": true, "msg": []}),
     %({"failed": true, "msg": {}}),
     %({"failed": true})].each do |json|
      result = Krikri.unknown_error_refill(JSON.parse(json), action_level: true)
      result["msg"].as_s.must_equal("Task failed: Action failed: Unknown error.")
      result["_ansible_error_detail_plain"].as_s.must_equal("Unknown error.")
    end
  end

  it "keeps every truthy msg untouched" do
    [%({"failed": true, "msg": "boom"}),
     %({"failed": true, "msg": "0"}),
     %({"failed": true, "msg": 50}),
     %({"failed": true, "msg": true}),
     %({"failed": true, "msg": [1, "a"]}),
     %({"failed": true, "msg": {"a": 1}})].each do |json|
      result = Krikri.unknown_error_refill(JSON.parse(json), action_level: true)
      result["msg"].must_equal(JSON.parse(json)["msg"])
      result.as_h.has_key?("_ansible_error_detail_plain").must_equal(false)
    end
  end

  it "uses Module failed. for a module-produced result" do
    result = Krikri.unknown_error_refill(JSON.parse(%({"failed": true, "msg": ""})), action_level: false)
    result["msg"].as_s.must_equal("Task failed: Module failed: Unknown error.")
  end

  # A failed_when: false verdict has already flipped failed to false before
  # this runs, so the original falsy msg must survive (live-verified vs
  # 2.21.6: the registered result keeps {"msg": "", "failed": false}).
  it "leaves non-failed results alone" do
    result = Krikri.unknown_error_refill(JSON.parse(%({"failed": false, "msg": ""})), action_level: true)
    result["msg"].as_s.must_equal("")
    result.as_h.has_key?("_ansible_error_detail_plain").must_equal(false)
    Krikri.unknown_error_refill(JSON.parse(%({"msg": ""})), action_level: true)["msg"].as_s.must_equal("")
  end

  it "ignores non-object results" do
    Krikri.unknown_error_refill(JSON.parse(%([])), action_level: true).to_json.must_equal("[]")
  end
end
