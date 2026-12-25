require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# Issue #3301: task_param_substitute_wrapped used to decide whether an
# undefined-variable error already carried its param-level wrapper
# ("Error while resolving value for 'KEY': ...") by sniffing the message
# prefix. The typed marker replaces that so wording changes cannot re-route
# an already-wrapped failure.
describe "UndefinedVariableError value-resolution marker (#3301)" do
  it "defaults to unwrapped and can be set on the wrapper" do
    error = Krikri::UndefinedVariableError.new("Error while resolving value for 'x': 'y' is undefined")
    error.value_resolution_wrapped?.must_equal(false)
    error.value_resolution_wrapped = true
    error.value_resolution_wrapped?.must_equal(true)
  end

  it "is inherited by the param-wrapper subclasses" do
    error = Krikri::FilterPluginCauseError.new(
      "Error while resolving value for 'x': The filter plugin 'f' failed", "cause")
    error.value_resolution_wrapped?.must_equal(false)
    error.value_resolution_wrapped = true
    error.value_resolution_wrapped?.must_equal(true)
  end

  it "is independent of the message wording" do
    wrapped = Krikri::UndefinedVariableError.new("some other wording")
    wrapped.value_resolution_wrapped = true
    wrapped.value_resolution_wrapped?.must_equal(true)
    prefixed = Krikri::UndefinedVariableError.new("Error while resolving value for 'x': other")
    prefixed.value_resolution_wrapped?.must_equal(false)
  end
end
