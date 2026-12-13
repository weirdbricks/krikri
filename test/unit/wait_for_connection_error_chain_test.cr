require "../minitest_helper"
require "../../src/krikri/task_executor/result_display"

# wait_for_connection's numeric args are converted with int() inside its
# controller-side action plugin before anything else, so a non-numeric
# value raises an uncaught Python ValueError that the task executor wraps
# as "Task failed: <exc>" - the fatal msg keeps that prefix while the
# [ERROR] block is the single collapsed "Task failed: <inner>" line, with
# no middle segment (live-verified vs ansible-core 2.21.6, issue #948).
# Its timeout failure is different: the action plugin CATCHES
# TimedOutException and returns a failed action result, which real's
# error chain renders with an "Action failed." middle segment (issue
# #2567, live-verified against 2.21.6 on a dead ssh transport and on a
# local ping-module failure alike).
describe "wait_for_connection task_error_chain shapes" do
  INT_ERROR_MSG = "Task failed: invalid literal for int() with base 10: 'oeuxgr'"

  it "collapses to a single Task-failed segment for the int() ValueError" do
    chain = Krikri::ResultDisplay.task_error_chain("ansible.builtin.wait_for_connection", INT_ERROR_MSG, "Origin: /pb.yml:6")

    chain.msg.must_equal("Task failed.")
    cause = chain.chain.as(Krikri::ErrorBlock::Node)
    cause.msg.must_equal("invalid literal for int() with base 10: 'oeuxgr'")
    cause.chain.must_be_nil
    Krikri::ErrorBlock.brief_message(chain).must_equal(INT_ERROR_MSG)
  end

  it "uses the action-failed chain for the timeout msg" do
    msg = "timed out waiting for ping module test: ping test failed"
    chain = Krikri::ResultDisplay.task_error_chain("ansible.builtin.wait_for_connection", msg, "Origin: /pb.yml:6")

    Krikri::ErrorBlock.brief_message(chain).must_equal("Task failed: Action failed: " + msg)
  end

  it "renders a sleep failure raised after a probe failure with the caused-by section" do
    # time.sleep runs inside the retry helper's except handler, so the
    # task executor wraps the ValueError as CAUSED BY the action's own
    # error event: the header brief folds the exception text in, while
    # the block keeps the bare root plus a "<<< caused by >>>" section
    # (live-verified vs 2.21.6 on a dead ssh transport, issue #2567).
    msg = "Task failed: sleep length must be non-negative"
    chain = Krikri::ResultDisplay.task_error_chain("ansible.builtin.wait_for_connection", msg,
      "Origin: /pb.yml:6", handling_context: "sleep length must be non-negative")

    Krikri::ErrorBlock.brief_message(chain).must_equal(msg)
    Krikri::ErrorBlock.format_event(chain).must_equal(
      "Task failed: sleep length must be non-negative\n\n" \
      "Task failed.\nOrigin: /pb.yml:6\n\n" \
      "<<< caused by >>>\n\n" \
      "sleep length must be non-negative\n\n"
    )
  end

  it "collapses every other escaping exception to its single Task-failed segment" do
    # int(): a native bool turns into 1, but an explicit null is int(None)'s
    # TypeError; time.sleep: a negative delay; a non-positive timeout: the
    # helper's UnboundLocalError. All four register the same collapsed
    # chain (live-verified vs 2.21.6, issue #2567).
    {
      "Task failed: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'" => "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'",
      "Task failed: sleep length must be non-negative"                                                     => "sleep length must be non-negative",
      "Task failed: cannot access local variable 'error' where it is not associated with a value"          => "cannot access local variable 'error' where it is not associated with a value",
    }.each do |msg, inner|
      chain = Krikri::ResultDisplay.task_error_chain("ansible.builtin.wait_for_connection", msg, "Origin: /pb.yml:6")
      cause = chain.chain.as(Krikri::ErrorBlock::Node)
      cause.msg.must_equal(inner)
      cause.chain.must_be_nil
      Krikri::ErrorBlock.brief_message(chain).must_equal("Task failed: " + inner)
    end
  end
end
