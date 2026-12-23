require "../minitest_helper"
require "../../src/krikri/keyword_message"
require "../../src/krikri/task_executor/error_block"

# Every keyword-failure emitter (task keywords, play keywords, role bool
# keywords, gather facts, static import_role, connection keywords) routes
# its wording and chain through these two shared builders instead of
# spelling "Error processing keyword" out per call site.
describe "shared keyword failure wording and chain" do
  it "builds the middle link, collapsed brief and conversion message" do
    Krikri::KeywordMessage.middle("environment").must_equal("Error processing keyword 'environment'.")
    Krikri::KeywordMessage.bare("environment", "'x' is undefined").must_equal("Error processing keyword 'environment': 'x' is undefined")
    Krikri::KeywordMessage.brief("environment", "'x' is undefined").must_equal("Task failed: Error processing keyword 'environment': 'x' is undefined")
    Krikri::KeywordMessage.conversion("'x'", "bool").must_equal("The value 'x' could not be converted to 'bool'.")
  end

  it "builds the two-link keyword chain with per-link origins" do
    chain = Krikri::ErrorBlock.keyword_chain("public", "The value 'x' could not be converted to 'bool'.", "Origin: kw", "Origin: value")
    chain.msg.must_equal("Error processing keyword 'public'.")
    chain.source_context.must_equal("Origin: kw")
    chain.chain.try(&.msg).must_equal("The value 'x' could not be converted to 'bool'.")
    chain.chain.try(&.source_context).must_equal("Origin: value")
  end

  it "builds the collapsed single-link keyword node" do
    node = Krikri::ErrorBlock.keyword_brief_node("port", "The value 'x' could not be converted to 'int'.", "Origin: value")
    node.msg.must_equal("Error processing keyword 'port': The value 'x' could not be converted to 'int'.")
    node.source_context.must_equal("Origin: value")
  end
end
