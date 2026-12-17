require "../minitest_helper"
require "../../src/krikri/template_syntax_error_text"

# ansible-core's "Syntax error in template: " wording was spelled at every
# raise site, compare and stripper that carried a Jinja compile failure
# around, so the same class of divergence was fixed three times at three
# call sites (issues #119, #871, #335/#827) before issue #2467 found a
# fourth. These pin the one shared spelling every one of them now uses.
describe "template syntax error text" do
  it "wraps a bare jinja detail with ansible's one prefix" do
    Krikri::TemplateSyntaxErrorText.wrap("No filter named 'x'.")
      .must_equal("Syntax error in template: No filter named 'x'.")
  end

  it "recognizes only the wrapped form, not the expression wording" do
    Krikri::TemplateSyntaxErrorText.prefixed?("Syntax error in template: unexpected '}'").must_equal(true)
    Krikri::TemplateSyntaxErrorText.prefixed?("Syntax error in expression: unexpected '}'").must_equal(false)
    Krikri::TemplateSyntaxErrorText.prefixed?("'x' is undefined").must_equal(false)
  end

  it "round-trips a message's detail" do
    message = Krikri::TemplateSyntaxErrorText.wrap("No test named 'x'.")
    Krikri::TemplateSyntaxErrorText.detail(message).must_equal("No test named 'x'.")
    Krikri::TemplateSyntaxErrorText.detail("'x' is undefined").must_equal("'x' is undefined")
  end

  it "names the filter or test an already-wrapped compile failure names" do
    Krikri::TemplateSyntaxErrorText.unknown_filter_name("Syntax error in template: No filter named 'a.b'.").must_equal("a.b")
    Krikri::TemplateSyntaxErrorText.unknown_test_name("Syntax error in template: No test named 'c'.").must_equal("c")
  end

  it "maps postfix access after a filter/test chain to Jinja's expected-token wording" do
    detail = Krikri::TemplateSyntaxErrorText
    detail.template_parse_detail(%(unexpected token "[" after filter expression))
      .must_equal("expected token 'end of print statement', got '['")
    detail.template_parse_detail(%(unexpected token "." after filter expression))
      .must_equal("expected token 'end of print statement', got '.'")
    detail.template_parse_detail(%(unexpected token "[" after test expression))
      .must_equal("expected token 'end of print statement', got '['")
    detail.template_parse_detail(%(unexpected token "." after test expression))
      .must_equal("expected token 'end of print statement', got '.'")
  end

  it "claims no name for an unwrapped or differently-classed failure" do
    Krikri::TemplateSyntaxErrorText.unknown_filter_name("Syntax error in expression: No filter named 'a'.").must_be_nil
    Krikri::TemplateSyntaxErrorText.unknown_test_name("Syntax error in template: No filter named 'a'.").must_be_nil
    Krikri::TemplateSyntaxErrorText.unknown_filter_name("No filter named 'a'.").must_be_nil
  end
end
