require "../minitest_helper"
require "../../src/krikri/plugin_failure"
require "../../src/krikri/template_render_failure"

# The one decision point for how a failed template render is reported: the
# template action plugin fills an Observation, Krikri::TemplateRenderFailure
# answers with the ActionResult real ansible's output demands. The plugin
# wrapper's own chain split (wrapper stanza + the cause real's Display walks
# to) lives in Krikri::PluginFailure, shared with the when:/task-arg paths.
describe "Krikri::PluginFailure.split_chain" do
  it "splits the version test's wrapped comparison into ansible's two records" do
    # Issue #1365/#2511: the version test raises its comparison failure from
    # inside its own `except`, so real prints the wrapper and that cause as
    # two separate [ERROR] records.
    wrapper, cause = Krikri::PluginFailure.split_chain(
      "The test plugin 'ansible.builtin.version' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'")
    wrapper.must_equal("The test plugin 'ansible.builtin.version' failed.")
    cause.must_equal("Version comparison failed: '<' not supported between instances of 'str' and 'int'")
  end

  it "keeps a validation error the plugin raised directly on the wrapper's line" do
    # A bad operator is raised by the test itself, not from inside an
    # `except` block: real prints one caused-by record carrying both.
    text = "The test plugin 'ansible.builtin.version' failed: Invalid operator type (bogus)."
    wrapper, cause = Krikri::PluginFailure.split_chain(text)
    wrapper.must_equal(text)
    cause.must_be_nil
  end

  it "splits to_uuid's namespace ValueError into the wrapper and its detail" do
    # Issue #3945: to_uuid raises AnsibleFilterError inside its exception
    # handler, so real prints the wrapper period-terminated and the detail
    # as the next caused-by record.
    wrapper, cause = Krikri::PluginFailure.split_chain(
      "The filter plugin 'ansible.builtin.to_uuid' failed: Invalid value 'abc' for 'namespace': badly formed hexadecimal UUID string")
    wrapper.must_equal("The filter plugin 'ansible.builtin.to_uuid' failed.")
    cause.must_equal("Invalid value 'abc' for 'namespace': badly formed hexadecimal UUID string")
  end

  it "splits the from_json UTF-8 refusal into the wrapper and the help-folded cause" do
    # Issue #3801: ansible raises the decoder's refusal as an
    # AnsibleRuntimeError, so Display shortens the wrapper to bare
    # "failed." and folds the MODULE_STRICT_UTF8_RESPONSE help text onto
    # the Origin-less cause record (live-verified vs 2.21.6).
    wrapper, cause = Krikri::PluginFailure.split_chain(
      "The filter plugin 'ansible.builtin.from_json' failed: Refusing to deserialize an invalid UTF8 string value: 'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed")
    wrapper.must_equal("The filter plugin 'ansible.builtin.from_json' failed.")
    cause.must_equal("Refusing to deserialize an invalid UTF8 string value: 'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed This check can be disabled with the `MODULE_STRICT_UTF8_RESPONSE` setting.")
  end
end

describe "Krikri::TemplateRenderFailure" do
  it "reports a failed test plugin as the crash shape with its cause chained" do
    result = Krikri::TemplateRenderFailure.result(Krikri::TemplateRenderFailure::Observation.new(
      template_path: "/t/x.j2",
      plugin_failure: "The test plugin 'ansible.builtin.version' failed.",
      plugin_cause: "Version comparison failed: '<' not supported between instances of 'str' and 'int'",
    ))
    # The fatal msg and the block's header flatten the chain into one line;
    # the block itself keeps the wrapper stanza and the cause apart.
    result.error_message.must_equal(
      "Task failed: The test plugin 'ansible.builtin.version' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'")
    result.error_detail?.must_equal("The test plugin 'ansible.builtin.version' failed.")
    result.error_origin?.must_equal("/t/x.j2")
    result.error_cause?.must_equal("Version comparison failed: '<' not supported between instances of 'str' and 'int'")
  end

  it "keeps a directly raised plugin failure in one record with no chained cause" do
    text = "The test plugin 'ansible.builtin.version' failed: Invalid operator type (bogus)."
    result = Krikri::TemplateRenderFailure.result(Krikri::TemplateRenderFailure::Observation.new(
      template_path: "/t/x.j2",
      plugin_failure: text,
    ))
    result.error_message.must_equal("Task failed: #{text}")
    result.error_detail?.must_equal(text)
    result.error_cause?.must_be_nil
  end
end
