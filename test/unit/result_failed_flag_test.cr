require "../minitest_helper"
require "../../src/krikri/task_executor/result_display"

# Pins Krikri::result_failed_flag against ansible-core's async
# fire-and-forget launch result, which puts INTEGER 0 (not false) in the
# "failed" key - Python truthiness makes that falsy, but a hard
# JSON::Any#as_bool cast crashes the executor on it. Confirmed via the
# podman-diff async_status cases (D3/D8).
describe "Krikri.result_failed_flag" do
  it "reads a JSON bool verbatim" do
    Krikri.result_failed_flag(JSON.parse(%({"failed": true}))).must_equal(true)
    Krikri.result_failed_flag(JSON.parse(%({"failed": false}))).must_equal(false)
  end

  it "treats integer 0/1 the way Python truthiness does" do
    Krikri.result_failed_flag(JSON.parse(%({"failed": 0}))).must_equal(false)
    Krikri.result_failed_flag(JSON.parse(%({"failed": 1}))).must_equal(true)
  end

  it "absent or null values mean not failed" do
    Krikri.result_failed_flag(JSON.parse(%({}))).must_equal(false)
    Krikri.result_failed_flag(JSON.parse(%({"failed": null}))).must_equal(false)
  end

  # The controller reads `failed` through Python truthiness
  # (live-verified vs 2.21.6 on async_status job files): any non-empty
  # string - even "0" - fails; only empty containers/strings pass.
  it "reads other JSON types by Python truthiness" do
    Krikri.result_failed_flag(JSON.parse(%({"failed": "0"}))).must_equal(true)
    Krikri.result_failed_flag(JSON.parse(%({"failed": "yes"}))).must_equal(true)
    Krikri.result_failed_flag(JSON.parse(%({"failed": ""}))).must_equal(false)
    Krikri.result_failed_flag(JSON.parse(%({"failed": 0.0}))).must_equal(false)
    Krikri.result_failed_flag(JSON.parse(%({"failed": 2.5}))).must_equal(true)
    Krikri.result_failed_flag(JSON.parse(%({"failed": []}))).must_equal(false)
    Krikri.result_failed_flag(JSON.parse(%({"failed": [1]}))).must_equal(true)
    Krikri.result_failed_flag(JSON.parse(%({"failed": {}}))).must_equal(false)
  end
end
