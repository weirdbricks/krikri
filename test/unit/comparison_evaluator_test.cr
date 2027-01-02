require "../minitest_helper"
require "../../src/krikri/variable_substitutor/comparison_evaluator"

private def vars(hash : Hash(String, JSON::Any::Type)) : Hash(String, JSON::Any)
  result = Hash(String, JSON::Any).new
  hash.each { |k, v| result[k] = JSON::Any.new(v) }
  result
end

describe Krikri::VariableSubstitutor::ComparisonEvaluator do
  it "evaluates == against a variable and a literal" do
    v = vars({"rc" => 0_i64} of String => JSON::Any::Type)
    evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
    evaluator.evaluate("rc == 0").must_equal("true")
  end

  it "evaluates numeric < across variables" do
    v = vars({"count" => 3_i64} of String => JSON::Any::Type)
    evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
    evaluator.evaluate("count < 5").must_equal("true")
  end

  it "evaluates nested variable access (result.rc)" do
    v = Hash(String, JSON::Any).new
    v["result"] = JSON.parse(%({"rc": 1}))
    evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
    evaluator.evaluate("result.rc == 1").must_equal("true")
  end

  it "returns false when neither side is a recognized operator" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
    evaluator.evaluate("no operator here").must_equal("false")
  end

  describe "strict ordering comparisons (differential-fuzz fix)" do
    # The hand-rolled evaluator used to stringify both operands and
    # compare the texts, silently answering ordering comparisons real
    # Jinja2/Python raises TypeError on (and ansible-playbook fails
    # the task) - found by bin/differential_fuzz against the krikri-jinja
    # engine, which already raises exactly what Jinja2 3.1.6 raises.
    # Deliberately KEPT lenient: two raw strings compare, but always
    # LEXICOGRAPHICALLY like Python's own str-vs-str ordering (module
    # stdout values are strings in real roles) - the old numeric-first
    # cascade answered `'24.04' >= '6.4'` numerically (True) where real
    # ansible's assert fails it because '2' < '6' (issue #1136,
    # fogartyp.ora-host). A string is never parsed as a number against
    # a real-number operand either: ansible fails a role default
    # `'10' >= 1` (issue #219) the way Python does.

    it "raises on a container vs number ordering comparison" do
      v = Hash(String, JSON::Any).new
      v["dict_simple"] = JSON.parse(%({"a": 1}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'<=' not supported between instances of 'dict' and 'float'/) do
        evaluator.evaluate("dict_simple <= 6.6")
      end
    end

    it "orders two numeric strings lexicographically like Python str-vs-str" do
      # Real ansible fails fogartyp.ora-host's version gate
      # `ansible_distribution_version >= '6.4'` on ubuntu 24.04: Jinja
      # compares the two strings by text ('2' < '6'), never numerically
      # (issue #1136) - the old numeric-first cascade answered True and
      # ran tasks ansible's assert stops.
      v = Hash(String, JSON::Any).new
      v["ansible_distribution_version"] = JSON::Any.new("24.04")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("ansible_distribution_version >= '6.4'").must_equal("false")
      v["ver"] = JSON::Any.new("7")
      evaluator.evaluate("ver >= '6.4'").must_equal("true")
    end

    it "raises on an ordering comparison against an undefined variable" do
      v = Hash(String, JSON::Any).new
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises(Krikri::VariableSubstitutor::ComparisonTypeError) do
        evaluator.evaluate("missing_var < '17'")
      end
    end

    it "finds the operator after a quoted literal with an escaped quote" do
      v = Hash(String, JSON::Any).new
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'<' not supported between instances of 'str' and 'int'/) do
        evaluator.evaluate(%q('a\'b' < 3))
      end
      evaluator.evaluate(%q('a\'b' == 'a\'b')).must_equal("true")
    end

    it "raises on an ordering comparison against a real None" do
      v = Hash(String, JSON::Any).new
      v["none_var"] = JSON::Any.new(nil)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'<' not supported between instances of 'NoneType' and 'int'/) do
        evaluator.evaluate("none_var < 3")
      end
    end

    it "raises on a non-numeric string vs number ordering comparison" do
      v = Hash(String, JSON::Any).new
      v["str_plain"] = JSON::Any.new("hello")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises(Krikri::VariableSubstitutor::ComparisonTypeError) do
        evaluator.evaluate("str_plain < 20")
      end
    end

    it "raises on a numeric string vs real-number ordering comparison" do
      v = Hash(String, JSON::Any).new
      v["str_num"] = JSON::Any.new("17")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'<' not supported between instances of '_AnsibleTaggedStr' and 'int'/) do
        evaluator.evaluate("str_num < 20")
      end
    end

    it "raises on a real-number vs numeric string ordering comparison" do
      v = Hash(String, JSON::Any).new
      v["str_num"] = JSON::Any.new("10")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'>' not supported between instances of 'int' and '_AnsibleTaggedStr'/) do
        evaluator.evaluate("20 > str_num")
      end
    end

    # ansible tags only the strings it read from yaml files (role
    # defaults, vars, task-arg literals), so a fact-sourced string is
    # reported as plain 'str' in the TypeError (issue
    # #344) - reporting '_AnsibleTaggedStr' there named a type the real
    # ansible never printed.
    it "reports a fact operand's string as plain 'str' (issue #344)" do
      v = Hash(String, JSON::Any).new
      v["ansible_distribution_version"] = JSON::Any.new("7.9")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'>=' not supported between instances of 'str' and 'int'/) do
        evaluator.evaluate("ansible_distribution_version >= 7")
      end
    end

    it "reports an ansible_facts subscript operand's string as plain 'str' too" do
      v = Hash(String, JSON::Any).new
      v["ansible_facts"] = JSON.parse(%({"distribution_version": "7.9"}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'>=' not supported between instances of 'str' and 'int'/) do
        evaluator.evaluate("ansible_facts['distribution_version'] >= 7")
      end
    end

    it "keeps '_AnsibleTaggedStr' for a non-fact variable next to the fact case" do
      v = Hash(String, JSON::Any).new
      v["my_variable"] = JSON::Any.new("7.9")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /'>=' not supported between instances of '_AnsibleTaggedStr' and 'int'/) do
        evaluator.evaluate("my_variable >= 7")
      end
    end

    it "still compares two strings lexicographically" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new("abc")
      v["b"] = JSON::Any.new("abd")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("a < b").must_equal("true")
    end

    it "orders Bools numerically like Python's int subclass" do
      v = Hash(String, JSON::Any).new
      v["t"] = JSON::Any.new(true)
      v["f"] = JSON::Any.new(false)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("t > f").must_equal("true")
    end

    it "compares float literals (which the old resolver looked up as variable names)" do
      v = Hash(String, JSON::Any).new
      v["count"] = JSON::Any.new(2_i64)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("count > 1.5").must_equal("true")
    end

    it "raises when the right operand is a bare boolean keyword (Jinja syntax error)" do
      v = Hash(String, JSON::Any).new
      v["list_strs"] = JSON.parse(%(["b", "a"]))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError, /unexpected token 'not'/) do
        evaluator.evaluate("list_strs < not False")
      end
    end

    it "keeps equality type-lenient across classes (real Python answers False, never errors)" do
      v = Hash(String, JSON::Any).new
      v["dict_simple"] = JSON.parse(%({"a": 1}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("dict_simple == 6").must_equal("false")
    end

    it "answers False for every ordering comparison involving NaN (issue #3703)" do
      v = Hash(String, JSON::Any).new
      v["nan"] = JSON::Any.new(Float64::NAN)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      ["<", ">", "<=", ">="].each do |op|
        evaluator.evaluate("nan #{op} 1").must_equal("false")
        evaluator.evaluate("1 #{op} nan").must_equal("false")
        evaluator.evaluate("nan #{op} nan").must_equal("false")
      end
    end
  end

  describe "filter chains as comparison operands" do
    # Real, previously-shipped bug: a comparison operator was detected
    # before any `|` filter check, so `{{ mylist | length > 0 }}` (used
    # directly in a template, not just when:) always evaluated "false" -
    # the filter-chain text on the left was treated as a literal
    # (undefined) variable name instead of being resolved and filtered.

    it "evaluates a filter chain on the left side of a comparison" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b"), JSON::Any.new("c")])
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("mylist | length > 0").must_equal("true")
    end

    it "evaluates false when the filtered value doesn't satisfy the comparison" do
      v = Hash(String, JSON::Any).new
      v["mylist"] = JSON::Any.new([] of JSON::Any)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("mylist | length > 0").must_equal("false")
    end

    it "evaluates a filter chain on a dotted (nested) operand" do
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"stdout": "  hello  "}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate(%(result.stdout | trim == "hello")).must_equal("true")
    end

    it "evaluates a `~`-concatenated operand on the right side of a comparison" do
      # Real bug found benchmarking ansible-community.ansible-vault's own
      # `installed_vault_version.stdout != vault_version~('+ent' if
      # vault_enterprise)` - the right operand has no `|` and doesn't
      # start with `(`, so it fell through to a plain (always-undefined)
      # variable lookup on the whole literal "vault_version~(...)" text,
      # never equal to anything.
      v = Hash(String, JSON::Any).new
      v["installed"] = JSON::Any.new("2.0.3")
      v["vault_version"] = JSON::Any.new("2.0.3")
      v["vault_enterprise"] = JSON::Any.new(false)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("installed != vault_version~('+ent' if vault_enterprise)").must_equal("false")
    end

    it "re-templates a bare comparison operand when its raw value is still unrendered Jinja" do
      # Real bug found alongside the `~` one above, on the exact same
      # role: `installed_vault_version.stdout != vault_version` alone
      # (no `~` at all) ALSO always evaluated true, because
      # vault_version's own raw value was itself unrendered Jinja (`{{
      # lookup('env', 'VAULT_VERSION') | default('2.0.3', true) }}`) -
      # lookup_simple_variable's plain-lookup fallback for a bare
      # comparison operand (no `|`, no `(`, no `~`, no `.`) returned
      # that raw template text unchanged rather than rendering it, so it
      # never matched the real (rendered) value on the other side. `{{
      # vault_version }}` alone rendered correctly elsewhere (a
      # different code path), masking this for a long time.
      v = Hash(String, JSON::Any).new
      v["installed"] = JSON.parse(%({"stdout": "2.0.3"}))
      v["vault_version"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_CMP_ENV_TEST') | default('2.0.3', true) }}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("installed.stdout != vault_version").must_equal("false")
    end

    it "audit pass: re-templates a DOTTED comparison operand's own unrendered value" do
      # Proactive audit (2026-08-11): lookup_simple_variable (the BARE-
      # identifier case, fixed above) had this guard; lookup_nested_
      # variable and resolve_json (the DOTTED-path counterparts, used
      # for `outer.inner == ...` and dotted filter-chain heads) didn't -
      # found by grepping every remaining plain-lookup fallback in the
      # engine after rounds 2-3 turned up 5 independent copies of this
      # bug class.
      v = Hash(String, JSON::Any).new
      v["outer"] = JSON.parse(%({"inner": "{{ real_val }}"}))
      v["real_val"] = JSON::Any.new("resolved")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("outer.inner == 'resolved'").must_equal("true")
    end
  end

  describe "strict equality by type (Python str != int)" do
    # Real Ansible/Jinja2 semantics, live-verified against
    # ansible-playbook (issue #116): Python answers `'9' == 9` False,
    # so `when: dmv == 9` with dmv: "9" must skip the task - the old
    # numeric-string fallback in values_equal? answered true and ran
    # it (arikkert.nrpe's distribution_major_version check on RHEL9).
    it "answers false for a string variable compared to an integer literal" do
      v = vars({"dmv" => "9"} of String => JSON::Any::Type)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("dmv == 9").must_equal("false")
    end

    it "answers true for an integer variable compared to the same integer literal" do
      v = vars({"dmv" => 9_i64} of String => JSON::Any::Type)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("dmv == 9").must_equal("true")
    end

    it "mirrors != across a string and an integer" do
      v = vars({"dmv" => "9"} of String => JSON::Any::Type)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("dmv != 9").must_equal("true")
      v["dmv"] = JSON::Any.new(9_i64)
      evaluator.evaluate("dmv != 9").must_equal("false")
    end

    it "keeps a trimmed numeric stdout a string so str-vs-str still compares equal" do
      # dev-sec os_hardening's own `(expiry_warndays.stdout | trim) ==
      # '7'`: the trim result is a str in real Jinja, and the old
      # numeric-string fallback existed only to paper over krikri's own
      # render-then-parse round trip re-typing it as Int64. With the
      # typing recovered at that source, the comparison is str-vs-str
      # and stays true without the fallback.
      v = Hash(String, JSON::Any).new
      v["result"] = JSON.parse(%({"stdout": "  7\\n"}))
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("result.stdout | trim == '7'").must_equal("true")
      evaluator.evaluate("result.stdout | trim == 7").must_equal("false")
    end

    it "treats a bool operand as Python's int subclass (True == 1)" do
      v = vars({"flag" => true} of String => JSON::Any::Type)
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      evaluator.evaluate("flag == 1").must_equal("true")
      evaluator.evaluate("flag == 2").must_equal("false")
    end

    it "propagates a filter plugin failure from the structured operand retype probe" do
      v = Hash(String, JSON::Any).new
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(v)
      assert_raises_message(Krikri::FilterPluginError, /The filter plugin 'ansible.builtin.length' failed: object of type 'bool' has no len\(\)/) do
        evaluator.evaluate("((true) | length) == 1")
      end
    end

    it "evaluates a side-effecting operand once instead of probing it again" do
      counter = PluginSpecHelper.tmp_path("comparison-retype-side-effect")
      evaluator = Krikri::VariableSubstitutor::ComparisonEvaluator.new(Hash(String, JSON::Any).new)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError,
        /'<' not supported between instances of/) do
        evaluator.evaluate("(lookup('pipe', 'echo x >> #{counter}; echo 7') | trim) < 10")
      end
      File.read_lines(counter).size.must_equal(1)
    end
  end
end
