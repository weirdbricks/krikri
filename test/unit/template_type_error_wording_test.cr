require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# The single decision point for "does ansible-core word this krikri-jinja
# render failure as Python's own TypeError, and with what text": every
# template-side emitter (the template: action plugin's crash shape, the
# `lookup('template', ...)` render) asks Krikri.template_type_error_wording
# instead of re-deriving the wording.
describe "Krikri.template_type_error_wording" do
  it "words a for-loop iteration TypeError in ansible's NoneType shape" do
    # Issue #274: `{% for x in null %}` - the engine raises
    # "Nil is not iterable", real reports Python's own TypeError.
    Krikri.template_type_error_wording("Nil is not iterable")
      .must_equal("Error rendering template: 'NoneType' object is not iterable")
  end

  it "words a membership TypeError over a null container in ansible's shape" do
    # Issue #2427: `{% if 'Port' in sshd_config %}` over a null role
    # default - the engine raises "argument of type Nil is not iterable",
    # real reports "argument of type 'NoneType' is not iterable".
    Krikri.template_type_error_wording("argument of type Nil is not iterable")
      .must_equal("Error rendering template: argument of type 'NoneType' is not iterable")
  end

  it "maps every live-verified scalar class for both iteration TypeErrors" do
    {
      "Nil"                      => "NoneType",
      "Bool"                     => "bool",
      "Int64"                    => "_AnsibleTaggedInt",
      "Float64"                  => "_AnsibleTaggedFloat",
      "KrikriJinja::BigIntValue" => "int",
      "Krikri::DateTime"         => "datetime.datetime",
      "Krikri::TimeDelta"        => "datetime.timedelta",
    }.each do |cls, py_type|
      Krikri.template_type_error_wording("#{cls} is not iterable")
        .must_equal("Error rendering template: '#{py_type}' object is not iterable")
      Krikri.template_type_error_wording("argument of type #{cls} is not iterable")
        .must_equal("Error rendering template: argument of type '#{py_type}' is not iterable")
    end
  end

  it "words a str divided by an int in ansible's TypeError shape" do
    # Issue #435 (bodsch.rspamd's macros.j2): the engine reports no operand
    # types for this shape, only str-by-int is live-verified.
    Krikri.template_type_error_wording("unsupported operand for /")
      .must_equal("Error rendering template: unsupported operand type(s) for /: 'str' and 'int'")
  end

  it "keeps the indent filter plugin's own failure wording" do
    # Issue #1603: a runtime TypeError inside the filter plugin is worded as
    # the plugin's failure, not as a bare render TypeError.
    Krikri.template_type_error_wording("unsupported operand type(s) for +=: 'NoneType' and 'str'")
      .must_equal("The filter plugin 'ansible.builtin.indent' failed: unsupported operand type(s) for +=: 'NoneType' and 'str'")
  end

  it "declines a type name no parity run has pinned for this path" do
    # A Python Markup is a str and would NOT fail iteration, so claiming
    # Python's wording for the engine's internal class would be a lie; the
    # caller keeps the generic "Failed to render template" wording.
    Krikri.template_type_error_wording("KrikriJinja::Markup is not iterable").must_be_nil
    Krikri.template_type_error_wording("argument of type KrikriJinja::Callable is not iterable").must_be_nil
  end

  it "words a quoted Python container type from the engine's exact TypeError" do
    # Live-verified against ansible-playbook 2.21.6 on `{% if 'a' in 1 %}`:
    # real reports "argument of type 'int' is not iterable".
    Krikri.template_type_error_wording("argument of type 'int' is not iterable")
      .must_equal("Error rendering template: argument of type 'int' is not iterable")
  end

  it "declines every message that is not a TypeError shape" do
    Krikri.template_type_error_wording("'xs' is undefined").must_be_nil
    Krikri.template_type_error_wording("expected \"],\" got \"x\"").must_be_nil
    Krikri.template_type_error_wording("").must_be_nil
  end
end
