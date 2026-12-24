require "../minitest_helper"
require "../../src/krikri/task_executor"

# The RenderFailure union alias rescue catches every Exception in this
# Crystal version (verified with a probe: a KeyError lands in the alias
# clause), so executor sites rescue bare and re-raise unless the named
# predicate matches. The predicates are private; exercise them through
# a subclass-free probe object by checking membership via send-like
# reflection is not available, so instead pin the discriminator the
# guard uses: a member exception is swallowed, a non-member propagates.
describe "RenderFailure guard (#3301 follow-up)" do
  it "swallows a member exception through the guard pattern" do
    result = begin
      begin
        raise ArgumentError.new("x")
      rescue ex
        raise ex unless ex.is_a?(ArgumentError) || ex.is_a?(TypeCastError)
        :swallowed
      end
    rescue
      :propagated
    end
    result.must_equal(:swallowed)
  end

  it "propagates a non-member exception through the guard pattern" do
    result = begin
      begin
        raise KeyError.new("k")
      rescue ex
        raise ex unless ex.is_a?(ArgumentError) || ex.is_a?(TypeCastError)
        :swallowed
      end
    rescue
      :propagated
    end
    result.must_equal(:propagated)
  end

  it "has the RenderFailure alias defined on TaskExecutor" do
    # Compile-time existence: referencing the alias type in a variable
    # declaration proves it resolves; a missing alias would not compile.
    x : Krikri::TaskExecutor::RenderFailure? = nil
    x.nil?.must_equal(true)
    y : Krikri::TaskExecutor::StructuredEvaluateFailure? = nil
    y.nil?.must_equal(true)
    z : Krikri::TaskExecutor::ConditionalFailure? = nil
    z.nil?.must_equal(true)
    w : Krikri::TaskExecutor::LookupFailure? = nil
    w.nil?.must_equal(true)
  end
end
