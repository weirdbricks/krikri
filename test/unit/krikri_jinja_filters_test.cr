require "../minitest_helper"
require "big"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/krikri_jinja_filters"

private def render(source : String, vars : Hash(String, JSON::Any) = {} of String => JSON::Any,
                   host_context : KrikriJinja::HostContext? = nil) : String
  KrikriJinja.render(source, vars, host_context: host_context)
end

# Renders through the same variable resolver a playbook uses, so scope values
# arrive with their ansible datatag provenance (issue #3863).
private def render_tagged(source : String, vars : Hash(String, JSON::Any)) : String
  Krikri::VariableSubstitutor::JinjaRenderer.new(vars).render!(source)
end

describe Krikri::KrikriJinjaFilters do
  it "honors truthy/falsy convert_bool boolean conversion" do
    render("{{ 'false' is truthy(convert_bool=True) }}").must_equal("False")
    render("{{ 'false' is falsy(convert_bool=True) }}").must_equal("True")
    render("{{ 'no' is truthy(True) }}").must_equal("False")
    render("{{ 'yes' is truthy(convert_bool=True) }}").must_equal("True")
    render("{{ '0' is falsy(convert_bool=True) }}").must_equal("True")
    render("{{ 'maybe' is truthy(convert_bool=True) }}").must_equal("True")
    render("{{ 'false' is truthy(convert_bool=False) }}").must_equal("True")
    render("{{ 'false' is truthy }}").must_equal("True")
  end

  # issue #3880: truthy/falsy are Python functions, so call binding rejects
  # extra positionals, duplicate positional/keyword binding and unknown kwargs.
  it "enforces truthy/falsy argument binding like Python" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.truthy' failed: truthy() takes from 1 to 2 positional arguments but 3 were given") do
      render("{{ 'x' is truthy(true, false) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.falsy' failed: falsy() takes from 1 to 2 positional arguments but 3 were given") do
      render("{{ 'x' is falsy(true, false) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.truthy' failed: truthy() got multiple values for argument 'convert_bool'") do
      render("{{ 'x' is truthy(true, convert_bool=false) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.falsy' failed: falsy() got multiple values for argument 'convert_bool'") do
      render("{{ 'x' is falsy(true, convert_bool=false) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.truthy' failed: truthy() got an unexpected keyword argument 'foo'") do
      render("{{ 'x' is truthy(foo=true) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The test plugin 'ansible.builtin.truthy' failed: truthy() got multiple values for argument 'value'") do
      render("{{ 'x' is truthy(value=true) }}")
    end
  end

  it "rejects a positional argument after a keyword argument in a test call" do
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid syntax for function call expression") do
      render("{{ 1 is eq(a=1, 2) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid syntax for function call expression") do
      render("{{ 1 is equalto(a=1, 2) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid syntax for function call expression") do
      render("{{ [1] is issubset(a=[1], 2) }}")
    end
  end

  it "registers pytruthy with Python truthiness" do
    render("{{ value | pytruthy }}", {"value" => JSON::Any.new("")}).must_equal("False")
    render("{{ value | pytruthy }}", {"value" => JSON.parse("[]")}).must_equal("False")
    render("{{ value | pytruthy }}", {"value" => JSON::Any.new(0_i64)}).must_equal("False")
    render("{{ value | pytruthy }}", {"value" => JSON::Any.new("0")}).must_equal("True")
  end

  it "registers bool with Ansible's string coercion" do
    render("{{ 'yes' | bool }}").must_equal("True")
    render("{{ 'false' | bool }}").must_equal("False")
    render("{{ 1 | bool }}").must_equal("True")
  end

  it "matches to_bool's int/float/fallback semantics with the deprecation warning" do
    # Verified against real ansible-playbook 2.19: `1 | bool` -> True,
    # `1.0 | bool` -> True, `2 | bool` -> False, and everything reaching
    # the fallback (neither keyword set) warns "coerced invalid value"
    # while bools/recognized keywords never warn. The stderr side of the
    # warning is only observable end-to-end (ResultDisplay writes to the
    # real STDERR and this suite has no in-process stderr capture), so
    # only the rendered value is asserted here.
    render("{{ value | bool }}", {"value" => JSON.parse("[]")}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON::Any.new("maybe")}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON::Any.new(1_i64)}).must_equal("True")
    render("{{ value | bool }}", {"value" => JSON::Any.new(0_i64)}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON.parse("1.0")}).must_equal("True")
    render("{{ value | bool }}", {"value" => JSON::Any.new(2_i64)}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON.parse("null")}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON.parse("{}")}).must_equal("False")
    render("{{ value | bool }}", {"value" => JSON::Any.new("Yes")}).must_equal("True")
  end

  it "registers ternary with the optional none value" do
    render("{{ 'a' | ternary('yes', 'no') }}").must_equal("yes")
    render("{{ '' | ternary('yes', 'no') }}").must_equal("no")
    render("{{ none | ternary('yes', 'no', 'fallback') }}").must_equal("fallback")
    render("{{ none | ternary('yes', 'no') }}").must_equal("no")
  end

  # issue #3663: jinja's make_multi_attrgetter splits attribute on commas and
  # compares a list of each component, with ignore_case applied per component.
  it "sorts by comma-separated attributes and dotted paths" do
    render("{{ [{'age':2,'name':'b'},{'age':1,'name':'c'}] | sort(attribute='age,name') | map(attribute='name') | list }}")
      .must_equal("['c', 'b']")
    render("{{ [{'a':{'b':2},'n':'x'},{'a':{'b':1},'n':'y'}] | sort(attribute='a.b,n') | map(attribute='n') | list }}")
      .must_equal("['y', 'x']")
    render("{{ [{'age':1,'name':'B'},{'age':1,'name':'a'}] | sort(attribute='age,name') | map(attribute='name') | list }}")
      .must_equal("['a', 'B']")
  end

  # issue #3823: jinja's _prepare_attribute_parts turns an all-digit attribute
  # segment into an integer index, so sort(attribute='0') indexes each list
  # (and each string) instead of failing on a literal lookup miss.
  it "sorts by integer-indexed numeric attribute segments" do
    render("{{ [[2],[1]] | sort(attribute='0') | list }}").must_equal("[[1], [2]]")
    render("{{ ['cab','abc'] | sort(attribute='0') | list }}").must_equal("['abc', 'cab']")
    render("{{ [[2,3],[1,4]] | sort(attribute='1,0') | list }}").must_equal("[[2, 3], [1, 4]]")
  end

  # issue #3824: the all-digit segment is an INTEGER index, and ansible's
  # Marker builds its "has no attribute" hint only for a TRUTHY name - the
  # falsy 0 index falls through to jinja's own "has no element" wording,
  # which names the owner's runtime class (the lazy containers for the
  # dict/list owners). Live-verified vs ansible-core 2.21.6.
  it "words a falsy numeric attribute miss as a missing element" do
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object has no element 0") do
      render("{{ [{'0':'x'}] | map(attribute='0') | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_LIST_TYPE} object has no element 0") do
      render("{{ [[]] | map(attribute='0') | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object has no element 0") do
      render("{{ [{'0':'x'}] | sum(attribute='0') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object has no element 0") do
      render("{{ [{'a':{'0':'x'}}] | map(attribute='a.0') | list }}")
    end
    # A truthy index keeps the attribute wording, and the index prints as
    # its int repr ('01' -> 1, live-verified vs 2.21.6).
    assert_raises_message(KrikriJinja::TemplateError,
      "object of type 'dict' has no attribute 1") do
      render("{{ [{'0':'x'}] | map(attribute='1') | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "object of type 'dict' has no attribute 1") do
      render("{{ [{'0':'x'}] | map(attribute='01') | list }}")
    end
    # The untagged-scalar owners keep jinja's own element wording too.
    assert_raises_message(KrikriJinja::TemplateError,
      "str object has no element 0") do
      render("{{ [''] | map(attribute='0') | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "None has no element 0") do
      render("{{ [None] | map(attribute='0') | list }}")
    end
    # Non-numeric misses and the working integer index are untouched.
    assert_raises_message(KrikriJinja::TemplateError,
      "has no attribute 'n'") do
      render("{{ [{'a':1}] | map(attribute='n') | list }}")
    end
    render("{{ [[1,2]] | map(attribute='0') | list }}").must_equal("[1]")
    # groupby's INTEGER attribute over a dict misses the same way.
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object has no element 0") do
      render("{{ [{'0':'x'}] | groupby(0) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "object of type 'dict' has no attribute 1") do
      render("{{ [{'0':'x'}] | groupby(1) }}")
    end
  end

  # issue #3866: jinja's _prepare_attribute_parts turns an all-digit attribute
  # segment into an INTEGER before Environment.getitem, so a mapping is matched
  # on its INTEGER key only - its string key "0" is never consulted. A dict
  # literal missed only via the type-preserving s:0 key encoding; a
  # variable-sourced dict carries a plain string key that the old plain-key
  # lookup consulted. Live-verified vs ansible-core 2.21.6.
  it "matches an all-digit attribute segment on a mapping's integer key only" do
    # A true integer key is indexed.
    render("{{ [{0:'zero'}] | map(attribute='0') | list }}").must_equal("['zero']")
    # A variable-sourced mapping's plain string key "0" is never consulted;
    # the miss carries the integer-index wording (#3824).
    assert_raises_message(KrikriJinja::TemplateError,
      "#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object has no element 0") do
      render("{{ vlist | map(attribute='0') | list }}",
        {"vlist" => JSON.parse("[{\"0\":\"zero\"}]")})
    end
    # sort shares the resolver, so it misses too instead of silently sorting by
    # the string key (its miss wording is a separate, pre-existing gap).
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ vlist | sort(attribute='0') }}",
        {"vlist" => JSON.parse("[{\"0\":\"zero\"},{\"0\":\"one\"}]")})
    end
  end

  # issue #3821: jinja's sync_do_sum(environment, iterable, attribute=None,
  # start=0) binds positionals left-to-right, so sum('a') sums the 'a'
  # attribute and sum('a', 5) starts at 5.
  it "sums a positional attribute argument" do
    render("{{ [{'a':1},{'a':2}] | sum('a') }}").must_equal("3")
    render("{{ [{'a':1},{'a':2}] | sum('a', 10) }}").must_equal("13")
    render("{{ [{'a':[1,2]},{'a':[3]}] | sum('a', start=[]) }}").must_equal("[1, 2, 3]")
    render("{{ [{'a':1},{'a':2}] | sum(attribute='a') }}").must_equal("3")
    render("{{ [1,2,3] | sum }}").must_equal("6")
  end

  it "treats an explicit none sum attribute as omitted" do
    render("{{ [1,2,3] | sum(attribute=none) }}").must_equal("6")
    render("{{ [1,2,3] | sum(none) }}").must_equal("6")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'a':1}] | sum(attribute=none) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.sum' failed: unsupported operand type(s) for +: 'int' and '_AnsibleLazyTemplateDict'"
    )
  end

  # issue #3882: CPython's sum() starts from the start value itself, so a
  # bool start fails as 'bool' until the first addition turns it into int,
  # while a float start or item flips the left operand to 'float'.
  it "names a bool sum start as bool until an addition changes its type" do
    ["{{ [{}] | sum(start=true) }}", "{{ [{}] | sum(start=false) }}"].each do |source|
      ex = assert_raises(KrikriJinja::TemplateError) { render(source) }
      ex.raw_message.must_equal(
        "The filter plugin 'ansible.builtin.sum' failed: unsupported operand type(s) for +: 'bool' and '_AnsibleLazyTemplateDict'"
      )
    end
    ["{{ [1, {}] | sum(start=true) }}",
     "{{ [true, {}] | sum(start=true) }}",
     "{{ [true, {}] | sum }}"].each do |source|
      ex = assert_raises(KrikriJinja::TemplateError) { render(source) }
      ex.raw_message.must_equal(
        "The filter plugin 'ansible.builtin.sum' failed: unsupported operand type(s) for +: 'int' and '_AnsibleLazyTemplateDict'"
      )
    end
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [1.5, {}] | sum(start=true) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.sum' failed: unsupported operand type(s) for +: 'float' and '_AnsibleLazyTemplateDict'"
    )
  end

  # Issue #3819: Jinja's prepare_map enters the attribute branch only
  # when no positional filter argument was supplied (`if not args and
  # "attribute" in kwargs`). With a positional filter argument, the
  # filter runs and the stray `attribute` kwarg goes to it, so CPython's
  # binding refuses the call - krikri used to take the attribute branch
  # first and silently return the extracted values.
  it "gives map's positional filter argument precedence over attribute=" do
    assert_raises_message(KrikriJinja::TemplateError,
      "do_upper() got an unexpected keyword argument 'attribute'") do
      render("{{ [{'a':'x'}] | map('upper', attribute='a') | list }}")
    end
    # The attribute form without positional arguments still extracts.
    render("{{ [{'a':'x'}] | map(attribute='a') | list }}").must_equal("['x']")
    # The plain filter form still applies the filter.
    render("{{ ['x'] | map('upper') | list }}").must_equal("['X']")
  end

  # Issue #3820: Jinja's prepare_map pops attribute= and default= and
  # refuses any remaining kwarg ("Unexpected keyword argument '<name>'")
  # - but only after `if value:` has passed, so a falsy operand never
  # reaches the check, and before iterating, so the check outranks a
  # non-iterable operand's TypeError.
  it "refuses map's unknown keyword arguments" do
    assert_raises_message(KrikriJinja::TemplateError,
      "Unexpected keyword argument 'bogus'") do
      render("{{ [{'a':'x'}] | map(attribute='a', bogus=1) | list }}")
    end
    # The first stray kwarg in source order is the one named.
    assert_raises_message(KrikriJinja::TemplateError,
      "Unexpected keyword argument 'zzz'") do
      render("{{ [{'a':'x'}] | map(attribute='a', zzz=2, bogus=1) | list }}")
    end
    # default= is an accepted kwarg; the clean attribute form extracts.
    render("{{ [{'b':1}] | map(attribute='a', default='d') | list }}").must_equal("['d']")
    render("{{ [{'a':'x'}] | map(attribute='a') | list }}").must_equal("['x']")
    # A falsy operand never reaches the check (Jinja's `if value:`).
    render("{{ [] | map(attribute='a', bogus=1) | list }}").must_equal("[]")
    render("{{ none | map(attribute='a', bogus=1) | list }}").must_equal("[]")
    # The check outranks the non-iterable operand's TypeError.
    assert_raises_message(KrikriJinja::TemplateError,
      "Unexpected keyword argument 'bogus'") do
      render("{{ 5 | map(attribute='a', bogus=1) | list }}")
    end
    # The positional filter form is untouched: its kwargs go to the
    # inner filter (issue #3819's precedence).
    render("{{ ['x'] | map('upper') | list }}").must_equal("['X']")
  end

  # Issue #3883: Jinja's prepare_map indexes args[0] before iterating, so
  # map() with no filter argument and no attribute= fails with "map requires
  # a filter argument" even when the operand is non-iterable.
  it "requires map's filter argument before iterating" do
    assert_raises_message(KrikriJinja::TemplateError,
      "map requires a filter argument") do
      render("{{ 1 | map() | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "map requires a filter argument") do
      render("{{ 5 | map(default='x') | list }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "map requires a filter argument") do
      render("{{ [1, 2] | map() | list }}")
    end
    # A falsy operand never reaches prepare_map (Jinja's `if value:`).
    render("{{ [] | map() | list }}").must_equal("[]")
  end

  it "registers comment with the plain style default" do
    render("{{ 'managed' | comment }}").must_equal("#\n# managed\n#")
    render("{{ 'managed' | comment('c') }}").must_equal("//\n// managed\n//")
  end

  it "rejects comment positional arguments beyond style" do
    # Real's `comment(text, style='plain', **kw)` binds at most two positional
    # arguments, so CPython rejects a third (issue #3816).
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'a' | comment('c', 'x', 'y') }}")
    end
    error.message.to_s.includes?("comment() takes from 1 to 2 positional arguments but 4 were given")
      .must_equal(true)
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'a' | comment('c', 'x') }}")
    end
    error.message.to_s.includes?("comment() takes from 1 to 2 positional arguments but 3 were given")
      .must_equal(true)
    render("{{ 'a' | comment('c') }}").must_equal("//\n// a\n//")
  end

  it "parses comment's prefix_count like Python int() (issue #3815)" do
    # Real's comment reads prefix_count with CPython int(): numeric
    # strings convert with Python's own grammar (surrounding whitespace,
    # sign, inter-digit underscores, Unicode Nd digits), floats truncate
    # toward zero, bools are the int subclass, and everything else fails
    # with int()'s wording -- all live-verified vs ansible-core 2.21.6.
    render("{{ 'a' | comment(prefix_count='2') }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count=' 2 ') }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count='+2') }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count='1_0') }}")
      .must_equal(("#\n" * 10) + "# a\n#")
    render("{{ 'a' | comment(prefix_count='\u{662}') }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count=2.7) }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count=2.0) }}").must_equal("#\n#\n# a\n#")
    render("{{ 'a' | comment(prefix_count=True) }}").must_equal("#\n# a\n#")
    render("{{ 'a' | comment(prefix_count=False) }}").must_equal("# a\n#")
    render("{{ 'a' | comment(prefix_count=-1) }}").must_equal("# a\n#")
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid literal for int() with base 10: 'abc'") do
      render("{{ 'a' | comment(prefix_count='abc') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid literal for int() with base 10: '2.5'") do
      render("{{ 'a' | comment(prefix_count='2.5') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'") do
      render("{{ 'a' | comment(prefix_count=None) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "int() argument must be a string, a bytes-like object or a real number, not '_AnsibleLazyTemplateList'") do
      render("{{ 'a' | comment(prefix_count=[1]) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "int() argument must be a string, a bytes-like object or a real number, not '_AnsibleLazyTemplateDict'") do
      render("{{ 'a' | comment(prefix_count={'k': 1}) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "cannot fit 'int' into an index-sized integer") do
      render("{{ 'a' | comment(prefix_count=10000000000000000000000000000000) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "cannot convert float infinity to integer") do
      render("{{ 'a' | comment(prefix_count=inf) }}",
        {"inf" => JSON::Any.new(Float64::INFINITY)})
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "cannot convert float NaN to integer") do
      render("{{ 'a' | comment(prefix_count=nan) }}",
        {"nan" => JSON::Any.new(Float64::NAN)})
    end
    # Real's `if p['prefix']:` guard: a falsy prefix never reaches int(),
    # so an invalid count is silently unused there.
    render("{{ 'a' | comment(prefix='', prefix_count='abc') }}").must_equal("# a\n#")
    render("{{ 'a' | comment(prefix=0, prefix_count='abc') }}").must_equal("# a\n#")
  end

  it "parses comment's postfix_count through range()'s index check (issue #3815)" do
    # Real passes postfix_count to range(), not int(): even a numeric
    # string fails the index check, and only bool/int pass (negative
    # counts are empty ranges, not errors).
    render("{{ 'a' | comment(postfix_count=2) }}").must_equal("#\n# a\n#\n#")
    render("{{ 'a' | comment(postfix_count=True) }}").must_equal("#\n# a\n#")
    render("{{ 'a' | comment(postfix_count=False) }}").must_equal("#\n# a")
    render("{{ 'a' | comment(postfix_count=-1) }}").must_equal("#\n# a")
    assert_raises_message(KrikriJinja::TemplateError,
      "'str' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count='2') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'str' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count='abc') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'float' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count=2.0) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'NoneType' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count=None) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'_AnsibleLazyTemplateList' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count=[1]) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'_AnsibleLazyTemplateDict' object cannot be interpreted as an integer") do
      render("{{ 'a' | comment(postfix_count={'k': 1}) }}")
    end
    # range() accepts a wide negative int as an empty range; a wide
    # positive one overflows the index conversion.
    render("{{ 'a' | comment(postfix_count=-10000000000000000000000000000000) }}")
      .must_equal("#\n# a")
    assert_raises_message(KrikriJinja::TemplateError,
      "cannot fit 'int' into an index-sized integer") do
      render("{{ 'a' | comment(postfix_count=10000000000000000000000000000000) }}")
    end
  end

  it "orders comment's count failures like real's source order (issue #3815)" do
    # Real evaluates int(prefix_count) before text.replace and
    # range(postfix_count) after it, so a container operand fails with
    # the prefix-count error when the prefix count is also invalid, and
    # with the replace error otherwise.
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid literal for int() with base 10: 'abc'") do
      render("{{ [1] | comment(prefix_count='abc') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "'_AnsibleLazyTemplateList' object has no attribute 'replace'") do
      render("{{ [1] | comment(postfix_count='x') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "invalid literal for int() with base 10: 'abc'") do
      render("{{ 'a' | comment(prefix_count='abc', postfix_count='x') }}")
    end
  end

  it "registers to_nice_json with sorted keys by default" do
    render("{{ value | to_nice_json }}", {"value" => JSON.parse(%({"b": 1, "a": 2}))})
      .must_equal("{\n    \"a\": 2,\n    \"b\": 1\n}")
  end

  # Real to_nice_json forwards json.dumps kwargs and accepts a string indent
  # (live-verified vs 2.21.6, issue #3664).
  it "forwards to_nice_json kwargs and string indents" do
    render("{{ {'a': 'é'} | to_nice_json(ensure_ascii=false) }}")
      .must_equal("{\n    \"a\": \"é\"\n}")
    render("{{ {'a': 1} | to_nice_json(indent='2') }}")
      .must_equal("{\n2\"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(indent=none) }}").must_equal("{\"a\": 1}")
    render("{{ {'a': [1, 2]} | to_nice_json(indent=0) }}")
      .must_equal("{\n\"a\": [\n1,\n2\n]\n}")
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | to_nice_json(bogus=1) }}")
    end
    error.message.to_s.includes?("JSONEncoder.__init__() got an unexpected keyword argument 'bogus'")
      .must_equal(true)
  end

  # issue #3881: to_nice_json forwards **kwargs to to_json, whose own
  # signature consumes profile/vault_to_text/preprocess_unsafe before
  # json.dumps. Real 2.21.6 accepts the deprecated flags as no-ops, rejects
  # them alongside a truthy profile, and resolves profile names up front.
  it "accepts to_json's named parameters on to_nice_json and to_json" do
    render("{{ {'a': 1} | to_nice_json(profile='tagless') }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(vault_to_text=true) }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(preprocess_unsafe=true) }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(profile=none, vault_to_text=true) }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(profile='', vault_to_text=true) }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_nice_json(profile='legacy') }}")
      .must_equal("{\n    \"a\": 1\n}")
    render("{{ {'a': 1} | to_json(profile='tagless') }}").must_equal("{\"a\": 1}")
    render("{{ {'a': 1} | to_json(vault_to_text=true) }}").must_equal("{\"a\": 1}")
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | to_nice_json(profile='tagless', vault_to_text=true) }}")
    end
    error.message.to_s.includes?("Only one of `vault_to_text` or `profile` can be specified.")
      .must_equal(true)
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | to_nice_json(profile='tagless', preprocess_unsafe=true) }}")
    end
    error.message.to_s.includes?("Only one of `preprocess_unsafe` or `profile` can be specified.")
      .must_equal(true)
    error = assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      render("{{ {'a': 1} | to_json(profile='bogus') }}")
    end
    error.message.to_s.includes?("Unknown profile name 'bogus'.").must_equal(true)
    error = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | to_nice_json(profile=1) }}")
    end
    error.message.to_s.includes?("Name is <class 'int'> instead of <class 'str'> or <class 'module'>.")
      .must_equal(true)
    error = assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      render("{{ {'a': 1} | to_json(cls=none) }}")
    end
    error.message.to_s.includes?("json.dumps() got multiple values for keyword argument 'cls'")
      .must_equal(true)
  end

  # issue #4015: to_json(a, ...) binds the piped value to positional `a`, so a
  # keyword `a` collides with that binding before JSONEncoder's kwargs check.
  it "reports to_json's a keyword as a positional binding collision" do
    error = assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      render("{{ '{}' | to_json(a=1) }}")
    end
    error.message.to_s.includes?("to_json() got multiple values for argument 'a'")
      .must_equal(true)
  end

  # issue #4018: real ansible imports a dotted profile as a module, so a module
  # without Encoder (os.path -> posixpath) fails with Python's AttributeError.
  it "reports Python's AttributeError for a dotted profile module without Encoder" do
    error = assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      render("{{ {'a': 1} | to_json(profile='os.path') }}")
    end
    error.message.to_s.includes?("module 'posixpath' has no attribute 'Encoder'").must_equal(true)
  end

  it "registers the string/collection shaping filters" do
    render("{{ 'hello' | b64encode }}").must_equal("aGVsbG8=")
    render("{{ 'aGVsbG8=' | b64decode }}").must_equal("hello")
    render("{{ 'a/b/c' | basename }}").must_equal("c")
    render("{{ 'a/b/c' | dirname }}").must_equal("a/b")
    render("{{ 'hello' | md5 }}").must_equal("5d41402abc4b2a76b9719d911017c592")
    render("{{ 'hello' | sha1 }}").must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
    render("{{ 'hello' | checksum }}").must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
    render("{{ 'a.txt' | splitext | join('.') }}").must_equal("a..txt")
    render("{{ ['/a/b', '/a/c'] | commonpath }}").must_equal("/a")
    render("{{ '1.00 KB' | human_to_bytes }}").must_equal("1024")
  end

  # Jinja2 has no `strip` filter (only `trim`) and the community.general
  # release krikri pins ships no netmask_to_cidr, so real ansible-core 2.21.6
  # refuses all three spellings at template compile time (issue #2737).
  it "does not resolve filters real ansible-core lacks" do
    KrikriJinja.default_known_filter?("strip").must_equal(false)
    KrikriJinja.default_known_filter?("netmask_to_cidr").must_equal(false)
    KrikriJinja.default_known_filter?("community.general.netmask_to_cidr").must_equal(false)
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ ' x ' | strip }}")
    end
  end

  it "registers dirname with Python os.path.dirname empty-string semantics" do
    # Python's os.path.dirname("") is "" (falsy, so `| dirname or omit`
    # guards yield omit); Crystal's File.dirname returned "." there -
    # truthy - which produced a real directory path instead (issue #664).
    render("{{ '' | dirname }}").must_equal("")
    render("{{ 'foo' | dirname }}").must_equal("")
    render("{{ 'a/b/' | dirname }}").must_equal("a/b")
  end

  # ansible-core exposes `omit` only as the magic variable; there is no
  # `omit` filter, so real 2.21.6 refuses `| omit` at template compile time
  # with "No filter named 'omit'." (issue #3676).
  it "does not register an omit filter real ansible-core lacks" do
    KrikriJinja.default_known_filter?("omit").must_equal(false)
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1, 'b': 2} | omit('a') }}")
    end
  end

  it "matches real omit binary-op wordings and percent formatting" do
    render("{{ '%s' % omit }}").must_equal("<<Omit>>")
    render("{{ '%r' % omit }}").must_equal("<<Omit>>")
    assert_raises_message(KrikriJinja::TemplateError,
      "can't multiply sequence by non-int of type '_OmitType'") do
      render("{{ 'ab' * omit }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "can't multiply sequence by non-int of type '_OmitType'") do
      render("{{ omit * 'ab' }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for ** or pow(): '_OmitType' and 'int'") do
      render("{{ omit ** 2 }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for ** or pow(): 'int' and '_OmitType'") do
      render("{{ 2 ** omit }}")
    end
    bytes = KrikriJinja::AnyValue.new(KrikriJinja::BytesValue.from_string("ab"))
    assert_raises_message(KrikriJinja::TemplateError,
      "can't concat _OmitType to bytes") do
      Krikri::OmitValue::INSTANCE.binary_op("+", bytes, true)
    end
  end

  it "names Markup and datatagged operands in omit binary-op errors" do
    # ansible-core 2.21.6: markupsafe's Markup arithmetic returns
    # NotImplemented for _OmitType, so CPython keeps the generic wording
    # and names Markup; playbook-sourced vars keep their datatag/lazy class.
    vars = {
      "mystr"  => JSON::Any.new("s"),
      "myint"  => JSON::Any.new(1_i64),
      "mydict" => JSON.parse(%({"a": 1})),
    } of String => JSON::Any
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for +: 'Markup' and '_OmitType'") do
      render_tagged("{{ ('a' | safe) + omit }}", vars)
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for +: '_OmitType' and 'Markup'") do
      render_tagged("{{ omit + ('a' | safe) }}", vars)
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for +: '_OmitType' and '_AnsibleTaggedStr'") do
      render_tagged("{{ omit + mystr }}", vars)
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for *: '_OmitType' and '_AnsibleTaggedInt'") do
      render_tagged("{{ omit * myint }}", vars)
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "unsupported operand type(s) for +: '_OmitType' and '_AnsibleLazyTemplateDict'") do
      render_tagged("{{ omit + mydict }}", vars)
    end
  end

  it "registers the collection filters and Ansible value helpers" do
    render("{{ [] | mandatory }}").must_equal("[]")
    # A defined null is NOT undefined: Ansible's mandatory passes a null
    # through (rendering empty) and fails only on a genuinely undefined
    # variable (issue #132).
    render("{{ x | mandatory }}", {"x" => JSON::Any.new(nil)}).must_equal("")
    render("{{ 'x' | type_debug }}").must_equal("str")
    render("{{ [3, 1, 2] | sort | intersect([2, 1]) | join(',') }}").must_equal("1,2")
    render("{{ [1, 2, 3] | difference([2]) | join(',') }}").must_equal("1,3")
    render("{{ [1, 2] | union([2, 3]) | join(',') }}").must_equal("1,2,3")
    render("{{ [1, 2] | product(['a', 'b']) | map('join') | join(' ') }}").must_equal("1a 1b 2a 2b")
    render("{{ ['a/b', 'c'] | path_join }}").must_equal("a/b/c")
    render("{{ 'a,b' | split(',') | join('|') }}").must_equal("a|b")
  end

  it "product repeats the whole pool with repeat= like itertools.product" do
    render("{{ [1, 2] | product(repeat=2) | list | to_json }}").must_equal("[[1, 1], [1, 2], [2, 1], [2, 2]]")
    render("{{ [1, 2] | product(repeat=0) | list | to_json }}").must_equal("[[]]")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [1, 2] | product(repeat=-1) }}")
    end
    ex.raw_message.includes?("repeat argument cannot be negative").must_equal(true)
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [1, 2] | product(repeat='2') }}")
    end
    ex.raw_message.includes?("'str' object cannot be interpreted as an integer").must_equal(true)
  end

  it "mandatory fails a strict undefined with ansible's filter-plugin text" do
    # A .j2 template renders under the strict-undefined environment, and real
    # hands the AnsibleUndefined to the filter itself, whose AnsibleFilterError
    # the engine wraps - the task error and its cause both read "The filter
    # plugin 'ansible.builtin.mandatory' failed: ..." (live-verified vs 2.21.6
    # on clutterbox.dehydrated's config.j2, issue #2226). mandatory's own text
    # quotes the undefined variable's name, or its msg verbatim when given.
    engine = KrikriJinja.derive_engine(nil, KrikriJinja::LexerOptions.new,
      KrikriJinja.ansible_strict_undefined)

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%(CONTACT_EMAIL="{{ dehydrated_contactemail | mandatory }}"))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                              "Mandatory variable 'dehydrated_contactemail' not defined.")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory("custom message here") }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: custom message here")
  end

  # Real's mandatory() spells the name with Python's !r
  # (f'{to_text(a._undefined_name)!r} '), so a key holding a single quote
  # gets double quotes, not krikri's old literal '...' wrap (issue #3849,
  # live-verified vs 2.21.6).
  it "mandatory spells a name holding a single quote with Python's repr" do
    engine = KrikriJinja.derive_engine(nil, KrikriJinja::LexerOptions.new,
      KrikriJinja.ansible_strict_undefined)
    vars = {"d" => KrikriJinja.from_json_any(JSON::Any.new({"a" => JSON::Any.new(1)}))}

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ d["it's"] | mandatory }}), vars)
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                              "Mandatory variable \"it's\" not defined.")
  end

  # Real's mandatory() tests `msg is not None`, not truthiness: to_text(msg)
  # is the failure text for ANY non-None msg, so `mandatory(false)` fails
  # with "False" - a falsy msg is a MESSAGE, not an absent one (issue
  # #3845, live-verified vs 2.21.6). An empty msg is likewise not None:
  # to_text('') is '', and AnsibleError.__init__ replaces an empty message
  # with "Unexpected <class name> error." - AnsibleFilterError being a
  # deprecated alias of AnsibleTemplatePluginError. A null msg IS None, so
  # it keeps the default wording naming the undefined variable.
  it "mandatory treats a falsy msg as a message, not an absent one" do
    engine = KrikriJinja.derive_engine(nil, KrikriJinja::LexerOptions.new,
      KrikriJinja.ansible_strict_undefined)

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(false) }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: False")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(true) }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: True")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(0) }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: 0")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(1.5) }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: 1.5")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory('') }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                              "Unexpected AnsibleTemplatePluginError error.")

    # Jinja has no `null` literal - the msg argument is the UNDEFINED NAME
    # `null`, which fails before the filter runs (live-verified vs 2.21.6).
    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(null) }}))
    end
    ex.raw_message.must_equal("'null' is undefined")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ missing | mandatory(msg=false) }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: False")
  end

  # Real's mandatory() spells the undefined name with Python's !r only when
  # `_undefined_name` is set (plugins/filter/core.py: `if
  # a._undefined_name is not None: name = f'{to_text(a._undefined_name)!r} '`
  # `else: name = ''`). The undef() global returns an UndefinedMarker that
  # carries NO name - only a hint - so core takes the `name = ''` branch and
  # emits the nameless wording. krikri used to invent the name 'value' here
  # (issue #3848, live-verified vs 2.21.6). A custom hint is not the name
  # either: core never reads the hint for this message.
  it "mandatory emits the nameless wording for an unnamed undef() value" do
    engine = KrikriJinja.derive_engine(nil, KrikriJinja::LexerOptions.new,
      KrikriJinja.ansible_strict_undefined)

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ undef() | mandatory }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                              "Mandatory variable not defined.")

    ex = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string(%({{ undef(hint='custom hint') | mandatory }}))
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                              "Mandatory variable not defined.")
  end

  it "default rejects a non-bool boolean argument with ansible's Type-Error text" do
    # jinja2's default(value, default_value, boolean) is ansible_default, whose
    # FIRST statement validates the type of `boolean`
    # (validate_arg_type('boolean', boolean, bool)). A role that writes its
    # intended fallback in that slot - michaelsjp.ansible_role_bootstrap's
    # `bootstrap_hc_utils_version|default('', '0.0.3-1_all')` in its hc-utils
    # URL - fails the task instead of rendering the empty-string fallback and
    # fetching a bogus file (issue #2487, live-verified vs 2.21.6).
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ nope | default('', '0.0.3-1_all') }}")
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                              "The 'boolean' argument must be of type 'bool', not 'str'.")

    # The alias reports the spelling the caller wrote, like real's plugin
    # loader does for ansible_name.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ nope | d('', '0.0.3-1_all') }}")
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.d' failed: " \
                              "The 'boolean' argument must be of type 'bool', not 'str'.")

    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ nope | default('x', 1) }}")
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                              "The 'boolean' argument must be of type 'bool', not 'int'.")

    # The rejected argument is the THIRD parameter, so the plain and the
    # falsy-coalescing forms keep the engine builtin's behaviour.
    render("{{ nope | default('fallback') }}").must_equal("fallback")
    render("{{ 0 | default(500, true) }}").must_equal("500")
    render("{{ 'kept' | default('x', true) }}").must_equal("kept")
  end

  it "names boxed value types in the default boolean error like Python" do
    # Real's validate_arg_type calls native_type_name, so a boxed value in
    # the boolean slot reports its Python type (live-verified vs 2.21.6,
    # issue #3650).
    {
      "{{ missing | default('x', range(2)) }}"                                                                      => "range",
      "{{ missing | default('x', '<b>' | safe) }}"                                                                  => "Markup",
      "{{ missing | default('x', 'abc'.encode()) }}"                                                                => "bytes",
      "{{ missing | default('x', '2024-01-01 01:02:03' | to_datetime) }}"                                           => "datetime",
      "{{ missing | default('x', ('2024-01-02 00:00:00' | to_datetime) - ('2024-01-01 00:00:00' | to_datetime)) }}" => "timedelta",
    }.each do |template, type_name|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The filter plugin 'ansible.builtin.default' failed: " \
                                "The 'boolean' argument must be of type 'bool', not '#{type_name}'.")
    end
  end

  it "set filters treat a dict operand as its keys" do
    # ansible_facts.packages is a dict keyed by package name; Python's
    # set() over a dict iterates its keys, so a dict operand subtracts
    # (and unions/intersects) as its key list, not as nothing.
    render("{{ ['podman'] | difference({'podman': ['5.0'], 'podman-plugins': ['5.0']}) | join(',') }}").must_equal("")
    render("{{ {'podman': ['5.0'], 'podman-plugins': ['5.0']} | difference(['podman']) | join(',') }}").must_equal("podman-plugins")
    render("{{ ['podman'] | union({'podman-plugins': ['5.0']}) | join(',') }}").must_equal("podman,podman-plugins")
    render("{{ ['podman'] | intersect({'podman': ['5.0']}) | join(',') }}").must_equal("podman")
    render("{{ ['podman'] | symmetric_difference({'podman-plugins': ['5.0']}) | join(',') }}").must_equal("podman,podman-plugins")
  end

  # issue #3948: join/reverse over a dict iterate its keys only, so a
  # deferred value under one key must not resolve (and fail) when the
  # filter never reads it.
  it "does not resolve deferred dict values for key-only join/reverse" do
    vars = {"u" => JSON.parse(%({"a": "{{ undef_member }}", "b": "plain"}))}
    sub = Krikri::VarSubstitutor.new(vars: vars)
    sub.substitute(%({{ u | join(',') }}), strict: true).must_equal("a,b")
    sub.substitute(%({{ u | reverse | join(',') }}), strict: true).must_equal("b,a")
    assert_raises_message(Krikri::UndefinedVariableError, /'undef_member' is undefined/) do
      sub.substitute(%({{ u.values() | list | join(',') }}), strict: true)
    end
  end

  # issue #3904: list/sort/map over a dict iterate its keys too, so a
  # deferred value under a key must not render when the filter never reads it.
  it "does not resolve deferred dict values for key-only list/sort/map" do
    vars = {"u" => JSON.parse(%({"a": "{{ undef_member }}", "b": "plain"}))}
    sub = Krikri::VarSubstitutor.new(vars: vars)
    sub.substitute(%({{ u | list | join(',') }}), strict: true).must_equal("a,b")
    sub.substitute(%({{ u | sort | join(',') }}), strict: true).must_equal("a,b")
    sub.substitute(%({{ u | map('string') | join(',') }}), strict: true).must_equal("a,b")
    assert_raises_message(Krikri::UndefinedVariableError, /'undef_member' is undefined/) do
      sub.substitute(%({{ u.values() | list | sort | join(',') }}), strict: true)
    end
  end

  it "path_join fails like os.path.join on a strict undefined inside a tuple" do
    # ansible's path_join hands a TUPLE operand straight to os.path.join, so
    # a strict undefined crossing it fails THERE, TypeError included in the
    # plugin wrapper - live-verified vs 2.21.6, issue #1853. A LIST literal
    # keeps the attribute miss: real consumes its elements before the filter
    # runs, so there the miss itself is the message.
    vars = {"result" => JSON.parse(%({"skipped": true, "changed": false}))}
    sub = Krikri::VarSubstitutor.new(vars: vars)
    assert_raises_message(
      Krikri::UndefinedVariableError,
      "The filter plugin 'ansible.builtin.path_join' failed: expected str, bytes or os.PathLike object, not UndefinedMarker"
    ) do
      sub.substitute(%({{ (result.path, 'acmesh.zip') | path_join }}), strict: true)
    end
    assert_raises_message(
      Krikri::UndefinedVariableError,
      "object of type 'dict' has no attribute 'path'"
    ) do
      sub.substitute(%({{ [result.path, 'acmesh.zip'] | path_join }}), strict: true)
    end
  end

  it "registers the ipaddr family (FQCN only), jmespath, and conversion filters" do
    # The family's filters live in collections, so only the FQCN
    # spellings resolve. Bare `ipaddr` is unknown against the
    # ansible.netcommon release krikri pins (8.1.0), which ships no
    # ipaddr plugin and no redirect to ansible.utils (issue #2064);
    # bare `ipwrap` is unknown for the same reason (issues #134/#335).
    render("{{ '192.168.1.0/24' | ansible.utils.ipaddr('net') }}").must_equal("192.168.1.0/24")
    render("{{ '192.168.1.10' | ansible.utils.ipaddr('address') }}").must_equal("192.168.1.10")
    render("{{ '10.0.0.0/8' | ansible.utils.ipmath(1) }}").must_equal("10.0.0.1")
    render("{{ '192.168.7.0/24' | ansible.utils.ipaddr(1) }}").must_equal("192.168.7.1/24")
    # nthhost takes the index as a string in the plugin's argspec, but
    # an int literal works too (live-verified, 2.19.11)
    render("{{ '192.168.1.5/255.255.255.0' | ansible.utils.nthhost(200) }}").must_equal("192.168.1.200")
    # The ansible.netcommon FQCN spellings of these three names are
    # unknown for that same pinned release, which ships no ipaddr plugin
    # and no onward redirect either (issue #2499, udienz.bind).
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ '192.168.1.0/24' | ansible.netcommon.ipaddr('net') }}")
    end
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ '192.168.1.0/24' | ipaddr('net') }}")
    end
    assert_raises(KrikriJinja::TemplateError) do
      render("{{ '::1' | ipwrap }}")
    end
    render("{{ data | json_query('a.b') }}", {"data" => JSON.parse(%({"a": {"b": 7}}))}).must_equal("7")
    render("{{ '{\"a\": 1}' | from_json | tojson }}").must_equal(%({"a": 1}))
    render("{{ 'a: 1' | from_yaml | tojson }}").must_equal(%({"a": 1}))
    render("{{ {'a': 1} | to_yaml }}").must_equal("{a: 1}\n")
  end

  it "reads the ipaddr family's keyword options from kwargs (issue #3798)" do
    # The real plugins merge kwargs over the positional args
    # (`data.update(kwargs)`); the FilterEngine-side registrations do
    # the same (see test/unit/ipaddr_test.cr), so a .j2 template and a
    # plain `{{ }}` param resolve the keyword spellings identically.
    render("{{ '192.168.1.1/24' | ansible.utils.ipaddr(query='network') }}").must_equal("192.168.1.0")
    render("{{ '192.168.1.1/24' | ansible.utils.ipv4(query='network') }}").must_equal("192.168.1.0")
    render("{{ '2001:db8::1/64' | ansible.utils.ipv6(query='network') }}").must_equal("2001:db8::")
    render("{{ '2001:db8::1/64' | ansible.utils.ipwrap(query='network') }}").must_equal("[2001:db8::]")
    render("{{ '192.168.1.1' | ansible.utils.ipmath(amount=5) }}").must_equal("192.168.1.6")
    render("{{ '192.168.1.1/24' | ansible.utils.ipsubnet(query=26, index=1) }}").must_equal("192.168.1.64/26")
    render("{{ '192.168.1.1/24' | ansible.utils.next_nth_usable(offset=5) }}").must_equal("192.168.1.6")
    render("{{ '192.168.1.10/24' | ansible.utils.previous_nth_usable(offset=2) }}").must_equal("192.168.1.8")
    render("{{ '192.168.0.0/16' | ansible.utils.network_in_network(test='192.168.1.0/24') }}").must_equal("True")
    render("{{ '192.168.0.0/16' | ansible.utils.network_in_usable(test='192.168.1.1') }}").must_equal("True")
    render("{{ '192.168.1.5' | ansible.utils.ip4_hex(delimiter=':') }}").must_equal("c0:a8:01:05")
    render("{{ '192.168.1.0/24' | ansible.utils.nthhost(query=5) }}").must_equal("192.168.1.5")
  end

  it "rejects unknown keyword arguments like ansible.utils' argspec validator (issue #3799)" do
    {
      {"ipaddr", "192.168.1.1", "bogus=1", "['bogus. Supported parameters include: alias, query, value, version.']"},
      {"ipmath", "192.168.1.1", "5, bogus=1", "['bogus. Supported parameters include: amount, value.']"},
      {"ip4_hex", "192.168.1.5", "bogus='x'", "['bogus. Supported parameters include: arg, delimiter.']"},
      {"ipv4", "192.168.1.1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipv6", "2001:db8::1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipsubnet", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: index, query, value.']"},
      {"next_nth_usable", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: offset, value.']"},
      {"previous_nth_usable", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: offset, value.']"},
      {"network_in_network", "192.168.0.0/16", "bogus=1", "['bogus. Supported parameters include: test, value.']"},
      {"network_in_usable", "192.168.0.0/16", "bogus=1", "['bogus. Supported parameters include: test, value.']"},
      {"nthhost", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipwrap", "2001:db8::1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
    }.each do |(name, value, call, detail)|
      ex = assert_raises(KrikriJinja::TemplateError) do
        render("{{ '#{value}' | ansible.utils.#{name}(#{call}) }}")
      end
      ex.raw_message.must_equal("The filter plugin 'ansible.utils.#{name}' failed: #{detail}")
    end
    render("{{ '192.168.1.1' | ansible.utils.ipaddr(query='address') }}").must_equal("192.168.1.1")
  end

  it "binds value/arg keywords and extra positionals like the real plugins (issue #3887)" do
    render("{{ '1.2.3.4' | ansible.utils.ipaddr(value='8.8.8.8') }}").must_equal("8.8.8.8")
    render("{{ '1.2.3.4' | ansible.utils.ip4_hex(arg='8.8.8.8') }}").must_equal("08080808")
    render("{{ value | ansible.utils.ipaddr(value='8.8.8.8') }}", {"value" => JSON.parse(%({"a": 1}))}).must_equal("8.8.8.8")
    render("{{ '1.2.3.4' | ansible.utils.ipv4('address', 'extra') }}").must_equal("1.2.3.4")
    render("{{ '2001:db8::1/64' | ansible.utils.ipwrap('network') }}").must_equal("[2001:db8::1]/64")
    render("{{ '1.2.3.4' | ansible.utils.ipaddr('address', 4) }}").must_equal("1.2.3.4")
    render("{{ '2001:db8::1/64' | ansible.utils.ipaddr('address', 4) }}").must_equal("False")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ '1.2.3.4' | ansible.utils.ipaddr('address','extra') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.utils.ipaddr' failed: ['argument \\'version\\' is of type str and we were unable to convert to int: \"\\'extra\\'\" cannot be converted to an int']")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ '192.168.1.1/24' | ansible.utils.ipsubnet(26, index='bad') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.utils.ipsubnet' failed: ['argument \\'index\\' is of type str and we were unable to convert to int: \"\\'bad\\'\" cannot be converted to an int']")
  end

  it "coerces ipmath amount and nth_usable offsets through the argspec int type (issue #3888)" do
    render("{{ '1.2.3.4' | ansible.utils.ipmath('5') }}").must_equal("1.2.3.9")
    render("{{ '1.2.3.4' | ansible.utils.ipmath('5.0') }}").must_equal("1.2.3.9")
    render("{{ '1.2.3.4' | ansible.utils.ipmath(5.0) }}").must_equal("1.2.3.9")
    render("{{ '192.168.32.5/24' | ansible.utils.next_nth_usable('2') }}").must_equal("192.168.32.7")
    render("{{ '192.168.32.5/24' | ansible.utils.previous_nth_usable('3') }}").must_equal("192.168.32.2")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ '1.2.3.4' | ansible.utils.ipmath('5.5') }}")
    end
    ex.raw_message.must_equal("The filter plugin 'ansible.utils.ipmath' failed: " \
                              "['argument \\'amount\\' is of type str and we were unable to convert to int: \"\\'5.5\\'\" cannot be converted to an int']")
  end

  it "parses from_json nested beyond Crystal's default 512-level cap" do
    nested = "[" * 513 + "]" * 513
    render("{{ value | from_json | length }}", {"value" => JSON::Any.new(nested)}).must_equal("1")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ value | from_json }}", {"value" => JSON::Any.new("[" * 9999 + "]" * 9999)})
    end
    ex.raw_message.must_include("Nesting of 9999 is too deep")
  end

  it "refuses a Markup in to_yaml/to_nice_yaml like PyYAML's dumper" do
    # ansible's to_yaml/to_nice_yaml hand the value straight to yaml.dump,
    # whose AnsibleDumper has no representer for markupsafe's Markup: the
    # filter fails with the RepresenterError's own two-argument repr, at
    # any nesting depth (live-verified vs 2.21.6, issue #2890).
    yaml_error = "The filter plugin 'ansible.builtin.to_yaml' failed: " \
                 "('cannot represent an object', Markup('<b>'))"
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ ('<b>' | safe) | to_yaml }}") }
    ex.raw_message.must_equal(yaml_error)

    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ [('<b>' | safe)] | to_nice_yaml }}") }
    ex.raw_message.must_equal(yaml_error.sub("to_yaml", "to_nice_yaml"))

    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ {'k': ('<b>' | safe)} | to_nice_yaml }}") }
    ex.raw_message.must_equal(yaml_error.sub("to_yaml", "to_nice_yaml"))

    # A tuple is not a refusal: YAML dumps it as a sequence, like real.
    render("{{ (1, 2) | to_nice_yaml }}").must_equal("- 1\n- 2\n")
  end

  it "refuses omit in to_json/to_nice_json/to_yaml/to_nice_yaml like real" do
    # Real's tagless JSON profile has no encoder for ansible's _OmitType and
    # PyYAML has no representer, so both filters fail at any nesting depth
    # instead of serializing the internal sentinel (live-verified vs 2.21.6,
    # issue #3893).
    json_error = "The filter plugin 'ansible.builtin.to_json' failed: " \
                 "Object of type '_OmitType' is not JSON serializable by the 'tagless' profile."
    yaml_error = "The filter plugin 'ansible.builtin.to_yaml' failed: " \
                 "('cannot represent an object', <<Omit>>)"
    errors = {
      "to_json"      => json_error,
      "to_nice_json" => json_error.sub("to_json", "to_nice_json"),
      "to_yaml"      => yaml_error,
      "to_nice_yaml" => yaml_error.sub("to_yaml", "to_nice_yaml"),
    }
    ["{{ omit | %s }}", "{{ [omit] | %s }}", "{{ {'k': omit} | %s }}"].each do |template|
      errors.each do |filter_name, message|
        ex = assert_raises(KrikriJinja::TemplateError) { render(template.sub("%s", filter_name)) }
        ex.raw_message.must_equal(message)
      end
    end
  end

  it "passes a non-string from_yaml/from_yaml_all input through, with the deprecation" do
    # ansible-core 2.21 returns the value untouched for a non-string input
    # and deprecates the input itself; `None` is the empty document list for
    # from_yaml_all and returns before any warning. The stderr side is only
    # observable end-to-end (the warning is a deprecation block, which a
    # stderr capture holds back for replay), so the message text is pinned
    # by test/integration/from_yaml_non_string_deprecation_test.cr and only
    # the returned values are asserted here.
    list = JSON.parse(%([{"a": 1}]))
    render("{{ value | from_yaml | tojson }}", {"value" => list}).must_equal(%([{"a": 1}]))
    render("{{ value | from_yaml_all | tojson }}", {"value" => list}).must_equal(%([{"a": 1}]))
    render("{{ value | from_yaml }}", {"value" => JSON::Any.new(7_i64)}).must_equal("7")
    render("{{ value | from_yaml_all | tojson }}", {"value" => JSON::Any.new(nil)}).must_equal("[]")
  end

  it "treats a marked bigint as a non-string in from_yaml/from_yaml_all/from_json" do
    bigint = JSON::Any.new(Krikri.bigint_sentinel("999999999999999999999999"))
    render("{{ value | from_yaml }}", {"value" => bigint}).must_equal("999999999999999999999999")
    # Must stay a scalar, not the one-element document list a YAML stream
    # parse of the sentinel text would produce.
    render("{{ value | from_yaml_all }}", {"value" => bigint}).must_equal("999999999999999999999999")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ value | from_json }}", {"value" => bigint}) }
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.from_json' failed: " \
      "the JSON object must be str, bytes or bytearray, not _AnsibleTaggedInt")
  end

  it "refuses raw invalid-UTF-8 bytes in from_json on the success path (issue #3853)" do
    # The escape side (#3801) fails Crystal's parse; RAW invalid-UTF-8
    # bytes - and the surrogateescape twins a DataLoader-style decode
    # (the file lookup) parks them as - scan through, so the decoder
    # stage's refusal runs on the parse SUCCESS path (live-verified vs
    # ansible-core 2.21.6: `lookup('file', ...)` over a `"\xff"` file
    # fails `| from_json` with exactly this wording).
    prefix = "The filter plugin 'ansible.builtin.from_json' failed: " \
             "Refusing to deserialize an invalid UTF8 string value: "
    # A raw invalid byte inside the string literal.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ value | from_json }}",
        {"value" => JSON::Any.new(String.new(Bytes[0x22, 0xFF, 0x22]))})
    end
    ex.raw_message.must_equal("#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
    # The twin the engine's decode parks for that byte.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ value | from_json }}", {"value" => JSON::Any.new("\"\u{F7FF}\"")})
    end
    ex.raw_message.must_equal("#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
    # A private-use character outside the twin range parses, like real.
    render("{{ value | from_json | length }}", {"value" => JSON::Any.new("\"\u{F700}\"")}).must_equal("1")
  end

  it "resolves register-result tests against the host context scope" do
    vars = Hash(String, JSON::Any).new
    vars["copy"] = JSON.parse(%({"failed": true, "changed": false, "msg": "boom"}))
    context = Krikri::JinjaHostContext.new(vars)

    render("{{ copy is failed }}", vars, host_context: context).must_equal("True")
    render("{{ copy is succeeded }}", vars, host_context: context).must_equal("False")
    render("{{ copy is changed }}", vars, host_context: context).must_equal("False")
    render("{{ missing_result is failed }}", vars, host_context: context).must_equal("False")
  end

  # round 2 gap IT-022: ansible's failed/succeeded/changed/skipped tests
  # require a MutableMapping result and raise the plugin-wrapped wording
  # otherwise; an undefined/missing registered name still answers False.
  it "raises on result-field tests given a non-mapping operand" do
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' is failed }}") }
    ex.message.to_s.must_include(
      "The test plugin 'ansible.builtin.failed' failed: The 'failed' test expects a dictionary"
    )
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' is changed }}") }
    ex.message.to_s.must_include(
      "The test plugin 'ansible.builtin.changed' failed: The 'changed' test expects a dictionary"
    )
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' is skipped }}") }
    ex.message.to_s.must_include(
      "The test plugin 'ansible.builtin.skipped' failed: The 'skipped' test expects a dictionary"
    )
    render("{{ missing_result is failed }}").must_equal("False")
  end

  it "only scans loop results when the changed key is absent" do
    render(%({{ {'changed': false, 'results': [{'changed': true}]} is changed }})).must_equal("False")
    render(%({{ {'changed': true, 'results': [{'changed': false}]} is changed }})).must_equal("True")
    render(%({{ {'results': [{'changed': true}]} is changed }})).must_equal("True")
    render(%({{ {'results': [{'changed': false}]} is changed }})).must_equal("False")
    render(%({{ {'results': ['x']} is changed }})).must_equal("False")

    ex = assert_raises(KrikriJinja::TemplateError) { render(%({{ {'results': []} is changed }})) }
    ex.message.to_s.must_include(
      "The test plugin 'ansible.builtin.changed' failed: list index out of range"
    )
  end

  it "delegates the remaining Ansible filters to Krikri's own implementations" do
    vars = Hash(String, JSON::Any).new
    vars["nested"] = JSON.parse(%([["a", "b"], ["c"]]))
    context = Krikri::JinjaHostContext.new(vars)

    render("{{ nested | flatten | join(',') }}", vars, host_context: context).must_equal("a,b,c")
    render("{{ 'a-b' | regex_replace('-', '_') }}", vars, host_context: context).must_equal("a_b")
    # Ansible's regex filters stringify a container input with Python's str()
    # (to_text(..., nonstring='simplerepr')), so a list renders as its repr,
    # never as JSON text (caddy_ansible's own regex_replace, issue #2088).
    render("{{ ['a-b', 'c'] | regex_replace('-', '_') }}", vars, host_context: context)
      .must_equal("['a_b', 'c']")
    render("{{ ['a.b'] | regex_escape }}", vars, host_context: context).must_equal("\\['a\\.b'\\]")
    render("{{ {'a': 1} | dict2items | first | tojson }}", vars, host_context: context)
      .must_equal(%({"key": "a", "value": 1}))
    render("{{ {300: ['x']} | dict2items | first | tojson }}", vars, host_context: context)
      .must_equal(%({"key": 300, "value": ["x"]}))
    render("{{ [{'k': 1, 'v': 'x'}] | items2dict('k', 'v') | tojson }}", vars, host_context: context)
      .must_equal(%({"1": "x"}))
  end

  it "raises when dict2items key_name or value_name is unhashable" do
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items(key_name=[1]) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: unhashable type: '_AnsibleLazyTemplateList'"
    )
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items(key_name={'x': 1}) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: unhashable type: '_AnsibleLazyTemplateDict'"
    )
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items(value_name=[2]) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: unhashable type: '_AnsibleLazyTemplateList'"
    )
  end

  it "serializes dict2items key_name/value_name None as null" do
    # A None name is a real Python None dict key, so json.dumps/PyYAML spell
    # it "null" (issue #3970); only the callback display dump writes "None".
    render("{{ {'a': 1} | dict2items(key_name=None) | first | to_json }}")
      .must_equal(%({"null": "a", "value": 1}))
    render("{{ {'a': 1} | dict2items(value_name=None) | first | to_json }}")
      .must_equal(%({"key": "a", "null": 1}))
    render("{{ {'a': 1} | dict2items(key_name=None) | to_json }}")
      .must_equal(%([{"null": "a", "value": 1}]))
    render("{{ {'a': 1} | dict2items(key_name=None) | first | to_nice_json }}")
      .must_equal("{\n    \"null\": \"a\",\n    \"value\": 1\n}")
    render("{{ {'a': 1} | dict2items(key_name=None) | first | to_yaml }}")
      .must_equal("{null: a, value: 1}\n")
    render("{{ {'a': 1} | dict2items(key_name=None) | first | to_nice_yaml }}")
      .must_equal("null: a\nvalue: 1\n")
    render("{{ none in ({'a': 1} | dict2items(key_name=None) | first) }}")
      .must_equal("True")
    render("{{ ({'a': 1} | dict2items(key_name=None) | first | list) | to_json }}")
      .must_equal("[null, \"value\"]")
  end

  it "returns an empty list for dict2items on an empty dict even with unhashable names" do
    # Real evaluates key_name/value_name per item, so empty input produces
    # no result dict and never raises the TypeError (issue #3885).
    render("{{ {} | dict2items(key_name=[1]) }}").must_equal("[]")
    render("{{ {} | dict2items(value_name=[1]) }}").must_equal("[]")
    render("{{ {} | dict2items(key_name={'x': 1}, value_name=[2]) }}").must_equal("[]")
  end

  it "validates dict2items positional and keyword binding like CPython" do
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items(bogus=1) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: " \
      "dict_to_list_of_dict_key_value_elements() got an unexpected keyword argument 'bogus'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items('k', 'v', 'x') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: " \
      "dict_to_list_of_dict_key_value_elements() takes from 1 to 3 positional arguments but 4 were given")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items('k', key_name='x') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: " \
      "dict_to_list_of_dict_key_value_elements() got multiple values for argument 'key_name'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items('k', 'v', 'x', bogus=1) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: " \
      "dict_to_list_of_dict_key_value_elements() got an unexpected keyword argument 'bogus'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ {'a': 1} | dict2items(mydict=2) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.dict2items' failed: " \
      "dict_to_list_of_dict_key_value_elements() got multiple values for argument 'mydict'")
  end

  it "validates items2dict positional and keyword binding like CPython" do
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'key': 'a', 'value': 1}] | items2dict(bogus=1) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.items2dict' failed: " \
      "list_of_dict_key_value_elements_to_dict() got an unexpected keyword argument 'bogus'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'k': 'a', 'v': 1}] | items2dict('k', 'v', 'x') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.items2dict' failed: " \
      "list_of_dict_key_value_elements_to_dict() takes from 1 to 3 positional arguments but 4 were given")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'key': 'a', 'value': 1}] | items2dict('k', key_name='k2') }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.items2dict' failed: " \
      "list_of_dict_key_value_elements_to_dict() got multiple values for argument 'key_name'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'k': 'a', 'v': 1}] | items2dict('k', 'v', 'x', bogus=1) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.items2dict' failed: " \
      "list_of_dict_key_value_elements_to_dict() got an unexpected keyword argument 'bogus'")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ [{'key': 'a', 'value': 1}] | items2dict(mylist=2) }}")
    end
    ex.raw_message.must_equal(
      "The filter plugin 'ansible.builtin.items2dict' failed: " \
      "list_of_dict_key_value_elements_to_dict() got multiple values for argument 'mylist'")
  end

  it "round-trips a regex pattern that contains a double quote through the FilterEngine delegate" do
    # This bridge hands each resolved argument back to FilterEngine as JSON,
    # so a pattern holding a double quote arrives escaped (`"...\"..."`).
    # The evaluator used to end the literal at that escaped quote, swallow
    # the comma after it into the pattern, and match nothing - so
    # jenstimmerman.vaultwarden's own `regex_replace('.*"([^"]+)".*',
    # '\1')` left the printed webvault version as
    # `vault_version: "v2026.10.1"` instead of real's `v2026.10.1`
    # (issue #2400). Live-verified against ansible-core 2.21.6.
    vars = Hash(String, JSON::Any).new
    context = Krikri::JinjaHostContext.new(vars)

    render(%({{ 'foo "bar" baz' | regex_replace('"', 'Q') }}), vars, host_context: context)
      .must_equal("foo QbarQ baz")
    # Doubled, as ansible does to a task argument's literals before Jinja
    # reads them; a .j2 file's single `\1` is the control character U+0001
    # on real ansible too.
    render(%({{ 'vault_version: "v2026.10.1"' | regex_replace('.*"([^"]+)".*', '\\\\1') }}), vars, host_context: context)
      .must_equal("v2026.10.1")
    render(%({{ 'ab' | regex_replace('(a)', '\\1') }}), vars, host_context: context)
      .must_equal("\u0001b")
  end
end

# Expected values below were live-verified against ansible-core 2.19.
describe "Krikri::KrikriJinjaFilters Ansible tests and remaining filters" do
  it "registers the version, regex, and collection tests" do
    render("{{ '8.9p1' is version('8.10', '<') }}").must_equal("True")
    render("{{ 'Port 22' is match('Port') }} {{ 'a Port' is match('Port') }} {{ 'a Port' is search('Port') }}")
      .must_equal("True False True")
    render("{{ [1, 2] is subset([1, 2, 3]) }} {{ [1, 2, 3] is superset([3]) }} {{ [1, 2] is contains(2) }}")
      .must_equal("True True True")
    render("{{ ['a', 'Port 1'] | select('search', '^Port ') | list }}").must_equal("['Port 1']")
  end

  it "contains tests dict membership natively, not against stringified keys" do
    # Python's `item in dict` compares the keys natively (issue #3825):
    # True/1 and 1/1.0 hash equal against each other's keys, and none
    # matches only a real None key, never the string "None".
    render("{{ {1: 'x'} is contains(1) }}").must_equal("True")
    render("{{ {1: 'x'} is contains('1') }}").must_equal("False")
    render("{{ {1: 'x'} is contains(2) }}").must_equal("False")
    render("{{ {1: 'x'} is contains(none) }}").must_equal("False")
    render("{{ {1: 'x'} is contains(1.0) }}").must_equal("True")
    render("{{ {true: 'x'} is contains(1) }}").must_equal("True")
    render("{{ {1: 'x'} is contains(true) }}").must_equal("True")
    render("{{ {'1': 'x'} is contains(1) }}").must_equal("False")
    render("{{ {'1': 'x'} is contains('1') }}").must_equal("True")
    render("{{ {none: 'x'} is contains(none) }}").must_equal("True")
    render("{{ {'None': 'x'} is contains(none) }}").must_equal("False")
    # Host vars carry the same type-preserving marked keys the engine's
    # dict literals use, so a var dict answers the same way.
    marked = {} of String => JSON::Any
    marked["\u0000i:1"] = JSON::Any.new("x")
    marked["\u0000n"] = JSON::Any.new("y")
    vars = {"d" => JSON::Any.new(marked)}
    render("{{ d is contains(1) }}", vars).must_equal("True")
    render("{{ d is contains(none) }}", vars).must_equal("True")
    render("{{ d is contains('1') }}", vars).must_equal("False")
  end

  it "raises the contains test plugin failure for non-string needles against a string value" do
    # Python's `'x' in <string>` requires a string as its left operand
    # (issue #3826): every other needle type raises the builtin's TypeError
    # wording as the test plugin's failure. Live-verified against
    # ansible-core 2.21.6. String needles keep the substring verdict.
    render("{{ 'abc' is contains('a') }}").must_equal("True")
    render("{{ 'abc' is contains('x') }}").must_equal("False")
    render("{{ 'abc' is contains('') }}").must_equal("True")
    [
      {"{{ 'abc' is contains(1) }}", "int"},
      {"{{ 'abc' is contains(none) }}", "NoneType"},
      {"{{ 'abc' is contains(true) }}", "bool"},
      {"{{ 'abc' is contains(1.5) }}", "float"},
      {"{{ 'abc' is contains([1]) }}", "_AnsibleLazyTemplateList"},
      {"{{ 'abc' is contains({'a': 1}) }}", "_AnsibleLazyTemplateDict"},
      {"{{ 'abc' is contains(123456789012345678901234567890) }}", "int"},
    ].each do |template, type_name|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal(
        "The test plugin 'ansible.builtin.contains' failed: " \
        "'in <string>' requires string as left operand, not #{type_name}")
    end
    # A var-held non-string needle fails the same way, naming its datatag.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render_tagged("{{ 'abc' is contains(value) }}", {"value" => JSON::Any.new(1_i64)})
    end
    ex.raw_message.must_equal(
      "The test plugin 'ansible.builtin.contains' failed: " \
      "'in <string>' requires string as left operand, not _AnsibleTaggedInt")
  end

  it "raises the contains test plugin failure for non-iterable operands" do
    [
      {"{{ 5 is contains(1) }}", "int"},
      {"{{ none is contains(1) }}", "NoneType"},
      {"{{ true is contains(1) }}", "bool"},
      {"{{ 1.5 is contains(1) }}", "float"},
      {"{{ 123456789012345678901234567890 is contains(1) }}", "int"},
    ].each do |template, type_name|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal(
        "The test plugin 'ansible.builtin.contains' failed: argument of type '#{type_name}' is not iterable")
    end
    ex = assert_raises(KrikriJinja::TemplateError) do
      render_tagged("{{ value is contains(1) }}", {"value" => JSON::Any.new(5_i64)})
    end
    ex.raw_message.must_equal(
      "The test plugin 'ansible.builtin.contains' failed: argument of type '_AnsibleTaggedInt' is not iterable")
  end

  it "raises the contains arity error when no needle is given (issue #3860)" do
    # Python's `def contains(seq, value)` checks arity before `value in seq`
    # runs, so a bare call fails the same way for every container shape.
    [
      "{{ 5 is contains() }}",
      "{{ [1] is contains() }}",
      "{{ {'a': 1} is contains() }}",
      "{{ 'abc' is contains() }}",
      "{{ value is contains() }}",
    ].each do |template|
      ex = assert_raises(KrikriJinja::TemplateError) do
        render(template, {"value" => JSON::Any.new(5_i64)})
      end
      ex.raw_message.must_equal(
        "The test plugin 'ansible.builtin.contains' failed: " \
        "contains() missing 1 required positional argument: 'value'")
    end
    # An explicit null needle is still an argument, not a missing one.
    render("{{ [none] is contains(none) }}").must_equal("True")
  end

  it "binds contains() arguments like Python's signature (issue #3878)" do
    # Jinja passes the tested value as `seq`, so `value=` binds the needle,
    # and Python rejects excess positionals, unknown keywords and duplicate
    # bindings before `value in seq` runs.
    render("{{ [1, 2] is contains(value=1) }}").must_equal("True")
    render("{{ 'abc' is contains(value='b') }}").must_equal("True")
    [
      {"{{ [1] is contains(1, 2) }}", "contains() takes 2 positional arguments but 3 were given"},
      {"{{ [1] is contains(foo=1) }}", "contains() got an unexpected keyword argument 'foo'"},
      {"{{ [1] is contains(1, value=1) }}", "contains() got multiple values for argument 'value'"},
      {"{{ [1] is contains(seq=1) }}", "contains() got multiple values for argument 'seq'"},
    ].each do |template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.contains' failed: #{detail}")
    end
  end

  it "iterates string characters and mapping keys for subset/superset (issue #3828)" do
    # ansible-core's issubset/issuperset are literally `set(a) <= set(b)` /
    # `set(a) >= set(b)` (plugins/test/mathstuff.py), so a string operand
    # iterates its characters and a mapping operand its keys. The four cases
    # below are issue #3828's minimal playbook, live-verified against
    # ansible-core 2.21.6 (all False); krikri used to coerce every non-array
    # operand to [] and answer True from the empty-set comparison.
    render("{{ 'abc' is subset('ab') }}").must_equal("False")
    render("{{ 'ab' is superset('abc') }}").must_equal("False")
    render("{{ {'a': 1} is subset(['b']) }}").must_equal("False")
    render("{{ ['b'] is superset({'a': 1}) }}").must_equal("False")
    # Membership/dedup confirmations that must hold under set semantics.
    render("{{ 'aab' is subset('ab') }}").must_equal("True")
    render("{{ 'a' is subset(['a']) }}").must_equal("True")
    render("{{ ['a'] is subset('a') }}").must_equal("True")
    render("{{ {'a': 1, 'b': 2} is subset(['a', 'b', 'c']) }}").must_equal("True")
    render("{{ '' is subset([]) }}").must_equal("True")
    # The issubset/issuperset spellings behave identically.
    render("{{ 'abc' is issubset('ab') }}").must_equal("False")
    render("{{ 'ab' is issuperset('abc') }}").must_equal("False")
  end

  it "raises the subset/superset test plugin failure for non-iterable operands" do
    # ansible-core's mathstuff.py tests are literally `set(a) <= set(b)` /
    # `set(a) >= set(b)`, so a non-iterable operand fails Python's own
    # set() TypeError inside the test plugin wrapper (issue #3829,
    # live-verified against ansible-core 2.21.6); krikri used to coerce
    # it to [] (#3828's fallback) and answer from the empty-set
    # comparison. Iterable operands keep #3828's verdicts.
    render("{{ 'ab' is subset('aab') }} {{ 'aab' is superset('ab') }} {{ {'a': 1} is subset({'a': 1}) }}")
      .must_equal("True True True")
    [
      {"subset", "{{ 5 is subset([1]) }}", "'int' object is not iterable"},
      {"issubset", "{{ 5 is issubset([1]) }}", "'int' object is not iterable"},
      {"subset", "{{ [1] is subset(5) }}", "'int' object is not iterable"},
      {"superset", "{{ 5 is superset([1]) }}", "'int' object is not iterable"},
      {"issuperset", "{{ 5 is issuperset([1]) }}", "'int' object is not iterable"},
      {"superset", "{{ [1] is superset(5) }}", "'int' object is not iterable"},
      # Python evaluates set(a) before set(b), so the tested value's type
      # is the one reported when both operands are non-iterable.
      {"subset", "{{ 5 is subset(true) }}", "'int' object is not iterable"},
      {"subset", "{{ true is subset([1]) }}", "'bool' object is not iterable"},
      {"subset", "{{ none is subset([1]) }}", "'NoneType' object is not iterable"},
      {"subset", "{{ 1.5 is subset([1]) }}", "'float' object is not iterable"},
      {"subset", "{{ 123456789012345678901234567890 is subset([1]) }}", "'int' object is not iterable"},
    ].each do |test_name, template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
    end
    ex = assert_raises(KrikriJinja::TemplateError) do
      render_tagged("{{ value is subset([1]) }}", {"value" => JSON::Any.new(5_i64)})
    end
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.subset' failed: '_AnsibleTaggedInt' object is not iterable")
  end

  it "fails every JSON test applied to an undefined value with the undefined wording (issue #3862)" do
    # real ansible-core fails EVERY test applied to an undefined value -
    # defined/undefined excepted, which the engine answers itself - with
    # the undefined wording (live-verified against 2.21.6); krikri's lenient
    # undefined marker used to convert to JSON null at the JSON-test
    # boundary, so the tests answered from NoneType ("'NoneType' object is
    # not iterable" where real reports "'no_such_var' is undefined").
    [
      "{{ no_such_var is subset([1]) }}",
      "{{ no_such_var is superset([1]) }}",
      "{{ no_such_var is issubset([1]) }}",
      "{{ [1] is subset(no_such_var) }}",
      "{{ no_such_var is contains('x') }}",
      "{{ no_such_var is any }}",
      "{{ no_such_var is all }}",
    ].each do |template|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.kind.must_equal(KrikriJinja::ErrorKind::Undefined)
      ex.raw_message.must_equal("'no_such_var' is undefined")
    end
    # A defined null is NOT undefined: it keeps its own verdicts.
    render("{{ value is none }}", {"value" => JSON.parse("null")}).must_equal("True")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ value is subset([1]) }}", {"value" => JSON.parse("null")})
    end
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.subset' failed: 'NoneType' object is not iterable")
  end

  it "raises unhashable type for subset/superset container elements (issue #3831)" do
    [
      {"subset", "{{ [[1]] is subset([[1]]) }}", "unhashable type: '_AnsibleLazyTemplateList'"},
      {"subset", "{{ [1] is subset([[1]]) }}", "unhashable type: '_AnsibleLazyTemplateList'"},
      {"subset", "{{ [{'a': 1}] is subset([]) }}", "unhashable type: '_AnsibleLazyTemplateDict'"},
      {"superset", "{{ [[1]] is superset([]) }}", "unhashable type: '_AnsibleLazyTemplateList'"},
      {"issubset", "{{ [[1]] is issubset([[1]]) }}", "unhashable type: '_AnsibleLazyTemplateList'"},
      {"issuperset", "{{ [] is issuperset([{'a': 1}]) }}", "unhashable type: '_AnsibleLazyTemplateDict'"},
    ].each do |test_name, template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
    end
  end

  it "raises the missing-second-argument test plugin failure for subset/superset (issue #3830)" do
    # mathstuff.py's issubset(a, b) / issuperset(a, b) take the second operand
    # as a required positional argument, so omitting it makes CPython raise
    # "missing 1 required positional argument: 'b'" at call time, before either
    # set() runs (issue #3830). krikri used to default the missing operand to []
    # and answer a boolean. Live-verified against ansible-core 2.21.6.
    [
      {"subset", "{{ [1] is subset }}", "issubset() missing 1 required positional argument: 'b'"},
      {"issubset", "{{ [1] is issubset }}", "issubset() missing 1 required positional argument: 'b'"},
      {"superset", "{{ [1] is superset }}", "issuperset() missing 1 required positional argument: 'b'"},
      {"issuperset", "{{ [1] is issuperset }}", "issuperset() missing 1 required positional argument: 'b'"},
      {"subset", "{{ [1] is subset() }}", "issubset() missing 1 required positional argument: 'b'"},
      {"superset", "{{ [1] is superset() }}", "issuperset() missing 1 required positional argument: 'b'"},
      {"subset", "{{ [1] is not subset }}", "issubset() missing 1 required positional argument: 'b'"},
    ].each do |test_name, template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
    end
    # The second operand may also arrive as the `b` keyword, which Python binds
    # identically to the positional; that is not "missing".
    render("{{ [1] is subset(b=[1, 2, 3]) }}").must_equal("True")
    render("{{ [1, 2] is superset(b=[1]) }}").must_equal("True")
    render("{{ [1] is subset(b=[2]) }}").must_equal("False")
  end

  it "applies Python argument binding to subset/superset tests (issue #3879)" do
    # mathstuff's issubset(a, b)/issuperset(a, b) bind the tested value to a
    # positionally before the body runs, so CPython rejects an a= keyword
    # (got multiple values), extra positionals (takes 2 positional arguments
    # but N were given), a duplicate b=, and unknown keywords, in that
    # precedence order. Live-verified against ansible-core 2.21.6.
    [
      {"subset", "issubset"},
      {"issubset", "issubset"},
      {"superset", "issuperset"},
      {"issuperset", "issuperset"},
    ].each do |test_name, func|
      [
        {"{{ [1] is #{test_name}(a=[1]) }}", "#{func}() got multiple values for argument 'a'"},
        {"{{ [1] is #{test_name}(1,2) }}", "#{func}() takes 2 positional arguments but 3 were given"},
        {"{{ [1] is #{test_name}(1, b=[1]) }}", "#{func}() got multiple values for argument 'b'"},
        {"{{ [1] is #{test_name}(c=1) }}", "#{func}() got an unexpected keyword argument 'c'"},
        {"{{ [1] is #{test_name}(a=[1], c=2) }}", "#{func}() got multiple values for argument 'a'"},
        {"{{ [1] is #{test_name}(c=1, a=[1]) }}", "#{func}() got an unexpected keyword argument 'c'"},
      ].each do |template, detail|
        ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
        ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
      end
    end
  end

  it "appends CPython's Did you mean suggestion to unexpected keyword errors" do
    [
      {"{{ [1] is subset(bb=[1]) }}",
       "The test plugin 'ansible.builtin.subset' failed: issubset() got an unexpected keyword argument 'bb'. Did you mean 'b'?"},
      {"{{ 1 is contains(valu=1) }}",
       "The test plugin 'ansible.builtin.contains' failed: contains() got an unexpected keyword argument 'valu'. Did you mean 'value'?"},
      {"{{ 1 is truthy(convert_boo=true) }}",
       "The test plugin 'ansible.builtin.truthy' failed: truthy() got an unexpected keyword argument 'convert_boo'. Did you mean 'convert_bool'?"},
      {"{{ {'a': 1} | dict2items(key_nam='k') }}",
       "The filter plugin 'ansible.builtin.dict2items' failed: dict_to_list_of_dict_key_value_elements() got an unexpected keyword argument 'key_nam'. Did you mean 'key_name'?"},
      {"{{ [1] | sort(attribut='x') }}",
       "do_sort() got an unexpected keyword argument 'attribut'. Did you mean 'attribute'?"},
      {"{{ [] | subelements(['a'], skip_missin=true) }}",
       "The filter plugin 'ansible.builtin.subelements' failed: subelements() got an unexpected keyword argument 'skip_missin'. Did you mean 'skip_missing'?"},
      {"{{ [1] | shuffle(sead=1) }}",
       "The filter plugin 'ansible.builtin.shuffle' failed: randomize_list() got an unexpected keyword argument 'sead'. Did you mean 'seed'?"},
      {"{{ 'a' | indent(widthh=2) }}",
       "do_indent() got an unexpected keyword argument 'widthh'. Did you mean 'width'?"},
    ].each do |template, message|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal(message)
    end
  end

  it "raises the any/all test plugin failure for non-iterable operands" do
    render("{{ [1, 2] is any }} {{ [false, 0, ''] is any }} {{ [] is any }} {{ [] is all }} {{ [1, ''] is all }}")
      .must_equal("True False False True False")
    [
      {"any", "{{ 5 is any }}", "'int' object is not iterable"},
      {"all", "{{ 5 is all }}", "'int' object is not iterable"},
      {"any", "{{ true is any }}", "'bool' object is not iterable"},
      {"all", "{{ none is all }}", "'NoneType' object is not iterable"},
      {"any", "{{ 1.5 is any }}", "'float' object is not iterable"},
      {"any", "{{ 123456789012345678901234567890 is any }}", "'int' object is not iterable"},
    ].each do |test_name, template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
    end
    ex = assert_raises(KrikriJinja::TemplateError) do
      render_tagged("{{ value is any }}", {"value" => JSON::Any.new(5_i64)})
    end
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.any' failed: '_AnsibleTaggedInt' object is not iterable")
  end

  it "iterates string characters for any/all (issue #3833)" do
    # Python iterates a str over its characters, so the issue's minimal
    # playbook's four verdicts are True True False True; krikri used to
    # coerce every non-array operand to [] and answer from that.
    render("{{ 'abc' is all }} {{ 'abc' is any }} {{ '' is any }} {{ '' is all }}")
      .must_equal("True True False True")
    # Every character of a str is a non-empty string, hence truthy: even
    # '0' and whitespace-only strings make any/all true.
    render("{{ '0' is any }} {{ ' ' is all }}").must_equal("True True")
    render("{{ value is any }}", {"value" => JSON::Any.new("")}).must_equal("False")
    render("{{ value is all }}", {"value" => JSON::Any.new("ab")}).must_equal("True")
    # The bigint sentinel string stays the #3834 int TypeError, not a
    # character iteration.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 123456789012345678901234567890 is any }}")
    end
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.any' failed: 'int' object is not iterable")
  end

  it "names variable-sourced datatag classes across the TypeError-family tests (issue #3863)" do
    vars = {
      "n"   => JSON::Any.new(5_i64),
      "f"   => JSON::Any.new(1.5),
      "b"   => JSON::Any.new(true),
      "z"   => JSON.parse("null"),
      "s"   => JSON::Any.new("abc"),
      "l"   => JSON.parse("[1]"),
      "big" => JSON::Any.new(Krikri.bigint_sentinel("123456789012345678901234567890")),
    }
    {
      {"{{ n is any }}", "any", "'_AnsibleTaggedInt' object is not iterable"},
      {"{{ f is all }}", "all", "'_AnsibleTaggedFloat' object is not iterable"},
      {"{{ b is any }}", "any", "'bool' object is not iterable"},
      {"{{ z is all }}", "all", "'NoneType' object is not iterable"},
      {"{{ big is any }}", "any", "'_AnsibleTaggedInt' object is not iterable"},
      {"{{ n is subset([1]) }}", "subset", "'_AnsibleTaggedInt' object is not iterable"},
      {"{{ f is superset([1]) }}", "superset", "'_AnsibleTaggedFloat' object is not iterable"},
      {"{{ b is subset([1]) }}", "subset", "'bool' object is not iterable"},
      {"{{ z is subset([1]) }}", "subset", "'NoneType' object is not iterable"},
      {"{{ n is contains(1) }}", "contains", "argument of type '_AnsibleTaggedInt' is not iterable"},
      {"{{ f is contains(1) }}", "contains", "argument of type '_AnsibleTaggedFloat' is not iterable"},
      {"{{ b is contains(1) }}", "contains", "argument of type 'bool' is not iterable"},
      {"{{ z is contains(1) }}", "contains", "argument of type 'NoneType' is not iterable"},
    }.each do |template, test_name, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render_tagged(template, vars) }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: #{detail}")
    end
    {
      {"{{ '%x' % f }}", "%x format: an integer is required, not _AnsibleTaggedFloat"},
      {"{{ '%d' % s }}", "%d format: a real number is required, not _AnsibleTaggedStr"},
      {"{{ '%d' % l }}", "%d format: a real number is required, not _AnsibleLazyTemplateList"},
      {"{{ '%d' % z }}", "%d format: a real number is required, not NoneType"},
    }.each do |template, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render_tagged(template, vars) }
      ex.raw_message.must_equal(detail)
    end
    # Literal operands keep plain names.
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 5 is any }}") }
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.any' failed: 'int' object is not iterable")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ '%d' % 'abc' }}") }
    ex.raw_message.must_equal("%d format: a real number is required, not str")
  end

  it "words tagged non-iterable set operands with their datatag class (issue #3895)" do
    vars = {
      "n"   => JSON::Any.new(5_i64),
      "f"   => JSON::Any.new(1.5),
      "b"   => JSON::Any.new(true),
      "z"   => JSON.parse("null"),
      "big" => JSON::Any.new(Krikri.bigint_sentinel("123456789012345678901234567890")),
    }
    {
      {"{{ n | difference([1]) }}", "difference", "'_AnsibleTaggedInt' object is not iterable"},
      {"{{ f | intersect([1]) }}", "intersect", "'_AnsibleTaggedFloat' object is not iterable"},
      {"{{ big | difference([1]) }}", "difference", "'_AnsibleTaggedInt' object is not iterable"},
      {"{{ b | difference([1]) }}", "difference", "'bool' object is not iterable"},
      {"{{ z | difference([1]) }}", "difference", "'NoneType' object is not iterable"},
      {"{{ n | union([1]) }}", "union", "'NotImplementedType' object is not iterable"},
      {"{{ [1] | difference(n) }}", "difference", "argument of type '_AnsibleTaggedInt' is not iterable"},
      {"{{ [1] | intersect(f) }}", "intersect", "argument of type '_AnsibleTaggedFloat' is not iterable"},
      {"{{ [1] | union(n) }}", "union", %(can only concatenate list (not "_AnsibleTaggedInt") to list)},
    }.each do |template, filter_name, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render_tagged(template, vars) }
      ex.raw_message.must_equal("The filter plugin 'ansible.builtin.#{filter_name}' failed: #{detail}")
    end
    # Literal operands keep plain names.
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 5 | difference([1]) }}") }
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.difference' failed: 'int' object is not iterable")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ [1] | difference(5) }}") }
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.difference' failed: argument of type 'int' is not iterable")
  end

  it "iterates mapping operands over their keys for any/all" do
    render("{{ {'a': false} is any }} {{ {'a': false} is all }}").must_equal("True True")
    render("{{ {'a': false, 'b': true} is any }} {{ {'a': false, 'b': true} is all }}")
      .must_equal("True True")
    render("{{ {'': false} is any }} {{ {'': false} is all }}").must_equal("False False")
    render("{{ {} is any }} {{ {} is all }}").must_equal("False True")
    render("{{ value is any }} {{ value is all }}",
      {"value" => JSON::Any.new({"a" => JSON::Any.new(false)})})
      .must_equal("True True")
  end

  it "honors regex match_type and rejects invalid values" do
    render("{{ 'abc' is regex('b', match_type='fullmatch') }}").must_equal("False")
    render("{{ 'abc' is regex('abc', match_type='fullmatch') }}").must_equal("True")
    render("{{ 'abc' is regex('b', match_type='match') }}").must_equal("False")
    render("{{ 'abc' is regex('abc', match_type='match') }}").must_equal("True")
    render("{{ 'abc' is regex('b', false, false, 'fullmatch') }}").must_equal("False")
    render("{{ 'abc' is regex('b') }}").must_equal("True")
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'abc' is regex('b', match_type='bogus') }}")
    end
    ex.message.to_s.must_include(
      "The test plugin 'ansible.builtin.regex' failed: Invalid match_type specified. Expected one of: search, match, fullmatch."
    )
  end

  it "keeps the Origin context of a test plugin's offending argument" do
    # issue #3921: a non-strict render (a template FILE) must carry the
    # SourceContext block an offending argument attaches to the failure.
    ex = assert_raises(Krikri::TestPluginTemplateError) do
      render("{{ 'x' is regex('x', match_type='bogus') }}")
    end
    ex.cause_text.must_equal("Invalid match_type specified. Expected one of: search, match, fullmatch.")
    ex.cause_record.must_equal("Invalid match_type specified. Expected one of: search, match, fullmatch.\nOrigin: <unknown>\n\nbogus")
    ex.cause_origin.must_equal("Origin: <unknown>\n\nbogus")
  end

  it "fails a pattern that does not compile as a test-plugin failure" do
    # issue #3854: a pattern PCRE2 refuses leaked FilterCore.cached_regex's
    # bare `raise String` Exception, which surfaced as "Action failed:" /
    # "Error rendering template:" wording instead of ansible's test-plugin
    # failure. The wording's positions are Python's, relative to the pattern
    # the user wrote - not krikri's `\A(?:...)` match/fullmatch wrap.
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'abc' is search('[') }}")
    end
    ex.raw_message.must_equal(
      "The test plugin 'ansible.builtin.search' failed: unterminated character set at position 0"
    )
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'abc' is match('x[') }}")
    end
    ex.raw_message.must_equal(
      "The test plugin 'ansible.builtin.match' failed: unterminated character set at position 1"
    )
    ex = assert_raises(KrikriJinja::TemplateError) do
      render("{{ 'abc' is regex('a(', match_type='fullmatch') }}")
    end
    ex.raw_message.must_equal(
      "The test plugin 'ansible.builtin.regex' failed: missing ), unterminated subpattern at position 1"
    )
    # A well-formed pattern still answers normally.
    render("{{ 'abc' is search('b') }}").must_equal("True")
  end

  it "treats abs as the path test" do
    render("{{ '/etc/x' is abs }} {{ 'x' is abs }}").must_equal("True False")
  end

  it "resolves collection-qualified filter and test names" do
    render("{{ 'a.b' | ansible.builtin.regex_search('b') }} {{ 'x' is ansible.builtin.search('x') }}")
      .must_equal("b True")
  end

  it "registers to_json, zip, subelements, and root" do
    render("{{ {'a': 1} | to_json }}").must_equal(%({"a": 1}))
    render("{{ ['a', 'b'] | zip([1, 2]) | list }}").must_equal("[['a', 1], ['b', 2]]")
    render("{{ users | subelements('keys') | length }}",
      {"users" => JSON.parse(%([{"name": "root", "keys": ["k1", "k2"]}, {"name": "bob", "keys": ["k3"]}]))})
      .must_equal("3")
    render("{{ 4 | root }}").must_equal("2.0")
  end

  # mathstuff.power(x, y) takes the exponent as `y`; the piped value is `x`
  # (issue #3810: the filter read the `x` keyword instead and ignored `y`).
  it "registers pow with the y keyword" do
    render("{{ 2 | pow(y=3) }}").must_equal("8.0")
    render("{{ 2 | pow(3) }}").must_equal("8.0")
    render("{{ 2 | pow(y=0.5) }}").must_equal("1.4142135623730951")
  end

  # Python's math.pow raises OverflowError past the float range and `1.0 / 0`
  # raises ZeroDivisionError; real ansible lets both propagate (issue #3770).
  it "raises for root overflow and a zero base" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.root' failed: math range error") do
      render("{{ 1e200 | root(0.5) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.root' failed: float division by zero") do
      render("{{ 4 | root(0) }}")
    end
  end

  # CPython's sqrt/pow propagate NaN operands, so a NaN input or a NaN root
  # base yields NaN while a negative finite input still raises (issue #3944).
  it "propagates NaN through root" do
    render("{{ 'NaN' | from_json | root }}").must_equal("nan")
    render("{{ 4 | root('NaN' | from_json) }}").must_equal("nan")
    render("{{ 'NaN' | from_json | root('NaN' | from_json) }}").must_equal("nan")
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.root' failed: root() can only be used on numbers: math domain error") do
      render("{{ -8 | root(3) }}")
    end
  end

  # Jinja2's make_attrgetter turns an all-digit attribute into an integer
  # index, so `zip | selectattr('0', ...)` reads each pair's first element.
  # Without that, buluma.zabbix_repository's GPG colon-listing parse kept
  # no primary keys and its fingerprint assertion failed (issue #2087).
  it "resolves an all-digit selectattr/rejectattr attribute as an index" do
    vars = {"lines" => JSON.parse(%(["pub:1", "fpr:AAA", "uid:2", "fpr:BBB"]))}
    render("{{ lines | zip(lines[1:]) | selectattr('0', 'match', '^pub:') | map(attribute='1') | map('upper') | join(',') }}", vars)
      .must_equal("FPR:AAA")
    render("{{ lines | zip(lines[1:]) | rejectattr('0', 'match', '^pub:') | map(attribute='1') | join(',') }}", vars)
      .must_equal("uid:2,fpr:BBB")
  end

  it "shuffles with Python's seeded permutation" do
    render("{{ [1, 2, 3, 4, 5] | shuffle(seed='host1') | join(',') }}").must_equal("5,3,1,2,4")
    render("{{ [1, 2, 3, 4, 5] | shuffle(seed=42) | join(',') }}").must_equal("4,2,3,5,1")
    render("{{ 'abcdef' | shuffle(seed='x') | join }}").must_equal("ebadcf")
    # Python bool subclasses int, so Random(True) is Random(1), not "True".
    render("{{ [1, 2, 3, 4, 5] | shuffle(true) | join(',') }}").must_equal("3,4,5,1,2")
  end

  # Python's mathstuff.py randomize_list gates on `if seed:`, so falsy
  # seeds (0, False, "", 0.0, []) fall back to unseeded random.shuffle
  # and consecutive calls differ run to run (issue #3668).
  it "treats falsy shuffle seeds as unseeded" do
    list = "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]"
    ["0", "false", "''", "0.0", "[]"].each do |seed|
      first = render("{{ #{list} | shuffle(#{seed}) | join(',') }}")
      second = render("{{ #{list} | shuffle(#{seed}) | join(',') }}")
      first.split(',').map(&.to_i).sort!.must_equal((1..20).to_a)
      # A seeded RNG answers the same twice; an unseeded one only collides
      # on 1/20! of runs, so the pair differing is the assertion.
      first.wont_equal(second)
    end
  end

  # Python's Random(list/dict) raises TypeError (unhashable), which real's
  # randomize_list swallows, leaving the operands unshuffled (issue #3890).
  it "leaves lists untouched when a truthy shuffle seed is unhashable" do
    render("{{ [3,1,2] | shuffle([1,2]) | list }}").must_equal("[3, 1, 2]")
    render("{{ [3,1,2] | shuffle(seed={'a': 1}) | list }}").must_equal("[3, 1, 2]")
    render("{{ 'cba' | shuffle(seed=[1,2]) | list }}").must_equal("['c', 'b', 'a']")
  end

  it "rejects shuffle's invalid arguments like randomize_list" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.shuffle' failed: randomize_list() got an unexpected keyword argument 'foo'") do
      render("{{ [1, 2, 3] | shuffle(foo=1) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.shuffle' failed: randomize_list() takes from 1 to 2 positional arguments but 3 were given") do
      render("{{ [1, 2, 3] | shuffle(1, 2) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'ansible.builtin.shuffle' failed: randomize_list() got multiple values for argument 'seed'") do
      render("{{ [1, 2, 3] | shuffle(1, seed=2) }}")
    end
  end

  it "raises on first/last of an empty sequence" do
    assert_raises_message(KrikriJinja::TemplateError, "No first item, sequence was empty.") do
      render("{{ [] | first }}")
    end
  end

  # Real Jinja2/Ansible: `first` on empty produces a chainable strict
  # undefined, so `([] | first).name | default('NONE')` yields the default
  # instead of failing (philnewm.blender, issue #726). The eager raise
  # used to fire before the `default(...)` could rescue anything.
  it "lets a chained default rescue first/last of an empty sequence" do
    render("{{ ([] | first).name | default('NONE') }}").must_equal("NONE")
    render("{{ ([] | last).name | default('NONE') }}").must_equal("NONE")
  end

  it "maps items2dict's key_name field to the key" do
    render("{{ [{'k': 'a', 'v': 1}] | items2dict(key_name='k', value_name='v') }}").must_equal("{'a': 1}")
    assert_raises_message(KrikriJinja::TemplateError, "items2dict requires each dictionary in the list to contain the keys 'k' and 'v'") do
      render("{{ [{'k': 1}] | items2dict(key_name='k', value_name='v') }}")
    end
  end

  it "collapses Python-equal bool/int items2dict keys and keeps the first key type (issue #3947)" do
    # CPython treats True == 1 == 1.0 (False == 0 == 0.0) as one dict key and
    # keeps the first stored key object; the debug callback's JSON renders
    # a bool key lower-case ("true"), not Python's "True".
    render("{{ [{'key': true, 'value': 'a'}, {'key': 1, 'value': 'b'}] | items2dict }}").must_equal("{True: 'b'}")
    render("{{ [{'key': true, 'value': 'a'}] | items2dict }}").must_equal("{True: 'a'}")
    render("{{ [{'key': 1, 'value': 'a'}, {'key': true, 'value': 'b'}] | items2dict }}").must_equal("{1: 'b'}")
    render("{{ [{'key': false, 'value': 'a'}, {'key': 0.0, 'value': 'b'}] | items2dict }}").must_equal("{False: 'b'}")
    render("{{ [{'key': true, 'value': 'a'}, {'key': 1, 'value': 'b'}] | items2dict | tojson }}")
      .must_equal(%({"true": "b"}))
  end

  it "rejects keywords do_indent does not take, like Jinja 3" do
    # Rheinwerk.update_consul_config (issue #2207) templates
    # `indent(width=2, indentfirst=False)`: Jinja 3 renamed do_indent's
    # `indentfirst` keyword to `first` and kept no alias, so real
    # ansible's Python refuses the call outright and the task fails with
    # that TypeError. Accepting the old name let the task render instead.
    assert_raises_message(KrikriJinja::TemplateError, "do_indent() got an unexpected keyword argument 'indentfirst'") do
      render(%q({{ 'a\nb' | indent(width=2, indentfirst=False) }}))
    end
    # A keyword that never existed takes the same rejection, and it wins
    # over the operand TypeError because the call is refused before the
    # filter body runs (verified against real 2.21.6).
    assert_raises_message(KrikriJinja::TemplateError, "do_indent() got an unexpected keyword argument 'widthh'. Did you mean 'width'?") do
      render(%q({{ 'a\nb' | indent(widthh=2) }}))
    end
    assert_raises_message(KrikriJinja::TemplateError, "do_indent() got an unexpected keyword argument 'firstt'. Did you mean 'first'?") do
      render("{{ none | indent(firstt=True) }}")
    end
    render(%q({{ 'a\nb' | indent(width=2, first=True) }})).must_equal("  a\n  b")
  end

  it "renders a None-returning macro call inside another macro as nothing" do
    # Real ansible's AnsibleEnvironment carries its None->'' finalize, so the
    # None an empty-bodied macro returns renders as nothing - even from the
    # output node of a macro that CALLED it, which the engine evaluates with
    # an engine of its own. krikri used to print Python's repr there: the
    # "None" line jonaspammer.apache2 wrote into its apache vhosts file
    # (#2205). ansible-core 2.21.6 renders "[]" for this template.
    render(<<-JINJA).must_equal("[]")
      {%- macro inner(var) -%}
      {% if var is defined %}D{% endif %}
      {%- endmacro -%}
      {%- macro outer(v) -%}
      [{{ inner(zzz) }}]
      {%- endmacro -%}
      {{ outer(value) }}
      JINJA
  end

  # community.crypto's content-only filters (issue #2240). They register
  # under their FQCN only, like the ansible.utils family: real
  # ansible-core 2.21.6 with community.crypto 3.1.1 installed rejects a
  # bare `split_pem` with "No filter named 'split_pem'.".
  it "registers community.crypto.split_pem under its FQCN only" do
    KrikriJinja.default_known_filter?("community.crypto.split_pem").must_equal(true)
    KrikriJinja.default_known_filter?("split_pem").must_equal(false)
  end

  it "reports the offending Python type for a non-text crypto filter input" do
    {
      "{{ 5 | community.crypto.split_pem }}"               => "int",
      "{{ 5 | community.crypto.x509_certificate_info }}"   => "int",
      "{{ 5 | community.crypto.openssl_privatekey_info }}" => "int",
    }.each do |template, type_name|
      ex = assert_raises(KrikriJinja::TemplateError) { render(template) }
      ex.raw_message.must_include(", not <class '#{type_name}'>")
    end
  end

  it "splits concatenated PEM objects like community.crypto's split_pem" do
    bundle = <<-PEM
      # a comment outside any block
      -----BEGIN CERTIFICATE-----
      AAAA
      -----END CERTIFICATE-----

      junk between blocks
      -----BEGIN PRIVATE KEY-----
      BBBB
      -----END PRIVATE KEY-----
      trailing text
      PEM
    # Each block keeps its own trailing newline and everything between the
    # blocks (comments, blank lines, stray text) is dropped -
    # community.crypto's split_pem_list walks the lines and keeps only the
    # BEGIN line through the END line of each object.
    Krikri::CryptoFilterCore.split_pem(bundle).must_equal([
      "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
      "-----BEGIN PRIVATE KEY-----\nBBBB\n-----END PRIVATE KEY-----\n",
    ])
    Krikri::CryptoFilterCore.split_pem("junk").must_equal([] of String)
    render("{{ certs | community.crypto.split_pem | length }}", {"certs" => JSON::Any.new(bundle)}).must_equal("2")
  end

  # issue #3654: community.crypto.openssl_privatekey_info's Python filter
  # accepts positional passphrase/return_private_key_data and rejects the
  # wrong option types with the collection's own messages (live-verified vs
  # community.crypto 3.1.1 on ansible-core 2.21.6).
  it "openssl_privatekey_info binds positional options and validates their types" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: The passphrase option must be a text type, not <class 'int'>") do
      render("{{ 'x' | community.crypto.openssl_privatekey_info(passphrase=1) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: The return_private_key_data option must be a boolean, not <class 'str'>") do
      render("{{ 'x' | community.crypto.openssl_privatekey_info(return_private_key_data='yes') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: The community.crypto.openssl_privatekey_info input must be a text type, not <class 'int'>") do
      render("{{ 1 | community.crypto.openssl_privatekey_info }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: openssl_privatekey_info_filter() got an unexpected keyword argument 'foo'") do
      render("{{ 'x' | community.crypto.openssl_privatekey_info(foo=1) }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: openssl_privatekey_info_filter() got multiple values for argument 'passphrase'") do
      render("{{ 'x' | community.crypto.openssl_privatekey_info('a', passphrase='b') }}")
    end
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.crypto.openssl_privatekey_info' failed: openssl_privatekey_info_filter() takes from 1 to 3 positional arguments but 4 were given") do
      render("{{ 'x' | community.crypto.openssl_privatekey_info('a', true, 'c') }}")
    end
    key_b64 = File.read(File.expand_path("../fixtures/divergence/3147-openssl-privatekey-info/fixtures/rsa_enc.b64", __DIR__))
    info = render("{{ key | b64decode | community.crypto.openssl_privatekey_info('s3cret', true) | to_json }}",
      {"key" => JSON::Any.new(key_b64)})
    info.must_include(%("type": "RSA"))
    info.must_include(%("private_data":))
  end

  # issue #2724: Python's str.split(sep, maxsplit), live-verified against
  # ansible-playbook 2.21.6.
  it "split treats an explicit separator literally and honours maxsplit" do
    render("{{ 'a  b' | split(' ') | to_json }}").must_equal(%(["a", "", "b"]))
    render("{{ ' x' | split(' ') | to_json }}").must_equal(%(["", "x"]))
    render("{{ 'a|b|c' | split('|', 1) | to_json }}").must_equal(%(["a", "b|c"]))
    render("{{ 'a|b|c' | split('|', maxsplit=1) | to_json }}").must_equal(%(["a", "b|c"]))
    render("{{ 'a b' | split(none) | to_json }}").must_equal(%(["a", "b"]))
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'abc' | split('') }}") }
    ex.message.to_s.must_include("The filter plugin 'ansible.builtin.split' failed: empty separator")
  end

  # issue #3648: Python's int() rejects an explicit None maxsplit.
  it "split raises TypeError for an explicit None maxsplit" do
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'a|b' | split('|', none) }}") }
    ex.message.to_s.must_include("The filter plugin 'ansible.builtin.split' failed: 'NoneType' object cannot be interpreted as an integer")
  end

  # issue #2725: formatters.bytes_to_human / human_to_bytes.
  it "human_readable matches bytes_to_human's two-decimal, suffix-only isbits form" do
    render("{{ 100 | human_readable }}").must_equal("100.00 Bytes")
    render("{{ 1024 | human_readable }}").must_equal("1.00 KB")
    render("{{ 1024 | human_readable(isbits=true) }}").must_equal("1.00 Kb")
    render("{{ 1024 | human_readable(unit='M') }}").must_equal("0.00 MB")
    render("{{ 1.5 | human_readable }}").must_equal("1.50 Bytes")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' | human_readable }}") }
    ex.message.to_s.must_include("human_readable() failed on bad input: '>=' not supported between instances of 'str' and 'int'")
  end

  it "human_to_bytes keys the unit off its first letter and returns an int" do
    render("{{ '1K' | human_to_bytes | to_json }}").must_equal("1024")
    render("{{ '1.5M' | human_to_bytes | to_json }}").must_equal("1572864")
    render("{{ '1.15' | human_to_bytes(default_unit='G') | to_json }}").must_equal("1234803098")
    render("{{ '1.15' | human_to_bytes('G') | to_json }}").must_equal("1234803098")
    render("{{ '12Megabyte' | human_to_bytes | to_json }}").must_equal("12582912")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'abc' | human_to_bytes }}") }
    ex.message.to_s.must_include("human_to_bytes() can't interpret the input: human_to_bytes() can't interpret following string: abc")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ '12X' | human_to_bytes }}") }
    ex.message.to_s.must_include("The suffix must be one of Y, Z, E, P, T, G, M, K, B")
  end

  # issue #2727: urllib.parse.urlsplit through helpers.object_to_dict.
  it "urlsplit matches urlsplit/object_to_dict, userinfo and int port included" do
    render("{{ url | urlsplit | to_json }}", {"url" => JSON::Any.new("https://user:pass@example.com:8080/path?q=1#frag")}).must_equal(
      %({"fragment": "frag", "hostname": "example.com", "netloc": "user:pass@example.com:8080", "password": "pass", "path": "/path", "port": 8080, "query": "q=1", "scheme": "https", "username": "user"})
    )
    render("{{ url | urlsplit('netloc') }}", {"url" => JSON::Any.new("https://user:pass@example.com:8080/p")}).must_equal("user:pass@example.com:8080")
    render("{{ url | urlsplit('port') | type_debug }}", {"url" => JSON::Any.new("https://example.com:8443/p")}).must_equal("int")
    render("{{ url | urlsplit('hostname') }}", {"url" => JSON::Any.new("http://[::1]:8080/p")}).must_equal("::1")
    render("{{ url | urlsplit('port') | default('none', true) }}", {"url" => JSON::Any.new("https://example.com/p")}).must_equal("none")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ url | urlsplit('nope') }}", {"url" => JSON::Any.new("https://x/y")}) }
    ex.message.to_s.must_include("urlsplit: unknown URL component: nope")
  end

  # issue #3012: community.general.version_sort uses LooseVersion ordering.
  it "registers community.general.version_sort with LooseVersion ordering" do
    render("{{ ['v2.10.0', 'v2.9.0', 'v2.1.0'] | community.general.version_sort | to_json }}")
      .must_equal(%(["v2.1.0", "v2.9.0", "v2.10.0"]))
    render("{{ ['1.2', '1.10', '1.9'] | version_sort(reverse=True) | to_json }}")
      .must_equal(%(["1.10", "1.9", "1.2"]))
  end

  # issue #3040: ansible.builtin.random accepts Python ints wider than Int64
  # and reports its own sequence/range failures.
  it "random handles Python ints wider than Int64 like ansible" do
    wide = "9999999999999999999999"
    render("{{ n | random(seed=1) }}", {"n" => JSON::Any.new(Krikri.bigint_sentinel(wide))})
      .must_equal("1194680775655620165168")
    render("{{ 9999999999999999999999 | random(seed=1) }}").must_equal("1194680775655620165168")
    render("{{ '9999999999999999999999' | int | random(seed=1) }}").must_equal("1194680775655620165168")
    render("{{ 100000000000000000000 | random(5, 9999999999999999999999, seed=1) }}").must_equal("5")
    unpicked = render("{{ n | random }}", {"n" => JSON::Any.new(Krikri.bigint_sentinel(wide))})
    expect(unpicked.matches?(/\A\d+\z/)).must_equal(true)
    expect(BigInt.new(unpicked) < BigInt.new(wide)).must_equal(true)
  end

  it "random matches ansible's plugin failure wording" do
    {"{{ 3.5 | random }}"             => "random can only be used on sequences and integers",
     "{{ none | random }}"            => "random can only be used on sequences and integers",
     "{{ [1, 2] | random(start=1) }}" => "start and step can only be used with integer values",
     "{{ -5 | random }}"              => "empty range in randrange(0, -5)",
     "{{ [] | random(seed=1) }}"      => "Cannot choose from an empty sequence"}.each do |tpl, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render(tpl) }
      ex.message.to_s.must_include("The filter plugin 'ansible.builtin.random' failed: #{detail}")
    end
  end

  # issue #3945: ansible's to_uuid raises its namespace error from inside
  # except (AttributeError, ValueError), so Display splits the wrapper from
  # the detail, while uuid.UUID(None)'s TypeError escapes inline.
  it "splits to_uuid namespace failures but keeps None inline" do
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' | to_uuid('abc') }}") }
    wrapper, cause = Krikri::PluginFailure.split_chain(ex.raw_message)
    wrapper.must_equal("The filter plugin 'ansible.builtin.to_uuid' failed.")
    cause.must_equal("Invalid value 'abc' for 'namespace': badly formed hexadecimal UUID string")

    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' | to_uuid(none) }}") }
    ex.raw_message.must_equal("The filter plugin 'ansible.builtin.to_uuid' failed: " \
                              "one of the hex, bytes, bytes_le, fields, or int arguments must be given")
    Krikri::PluginFailure.split_chain(ex.raw_message)[1].must_be_nil
  end

  # issue #3946: to_uuid hands the raw namespace object to uuid.UUID();
  # non-string types fail in hex.replace() naming their class, None hits
  # uuid.UUID's TypeError, and only malformed text is ValueError wording.
  it "keeps to_uuid namespace type names in filter failures" do
    {"none"     => "one of the hex, bytes, bytes_le, fields, or int arguments must be given",
     "5"        => "Invalid value '5' for 'namespace': 'int' object has no attribute 'replace'",
     "true"     => "Invalid value 'True' for 'namespace': 'bool' object has no attribute 'replace'",
     "[1]"      => "Invalid value '[1]' for 'namespace': '_AnsibleLazyTemplateList' object has no attribute 'replace'",
     "{'a': 1}" => "Invalid value '{'a': 1}' for 'namespace': '_AnsibleLazyTemplateDict' object has no attribute 'replace'"}.each do |namespace, detail|
      ex = assert_raises(KrikriJinja::TemplateError) do
        render("{{ 'x' | to_uuid(namespace=#{namespace}) }}")
      end
      ex.message.to_s.must_include("The filter plugin 'ansible.builtin.to_uuid' failed: #{detail}")
    end
    ex = assert_raises(KrikriJinja::TemplateError) do
      render_tagged("{{ 'x' | to_uuid(namespace=n) }}", {"n" => JSON::Any.new(5_i64)})
    end
    ex.message.to_s.must_include("Invalid value '5' for 'namespace': '_AnsibleTaggedInt' object has no attribute 'replace'")
  end

  # issue #3041: a YAML/template int wider than Int64 reaches the JSON layer
  # as BIGINT_SENTINEL_PREFIX + digits, but real ansible sees a Python int;
  # string/hash filters stringify it as its bare decimal digits.
  it "decodes bigint sentinels before string filters" do
    render("{{ 9999999999999999999999 | to_uuid }}").must_equal("3c052f19-e00e-5411-8741-45ec8c4ac941")
    render("{{ ('9999999999999999999999' | int) | to_uuid }}").must_equal("3c052f19-e00e-5411-8741-45ec8c4ac941")
    render("{{ (9999999999999999999999 + 0) | to_uuid }}").must_equal("3c052f19-e00e-5411-8741-45ec8c4ac941")
    render("{{ 9999999999999999999999 | md5 }}").must_equal("26668804dd732439219ba22630ccfeee")
    render("{{ 9999999999999999999999 | sha1 }}").must_equal("3ef7c46a330e8005e9d8dcbb4cec098112eb1876")
    render("{{ 9999999999999999999999 | b64encode }}").must_equal("OTk5OTk5OTk5OTk5OTk5OTk5OTk5OQ==")
    render("{{ 9999999999999999999999 | quote }}").must_equal("9999999999999999999999")
    render("{{ 9999999999999999999999 | human_to_bytes }}").must_equal("10000000000000000000000")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 9999999999999999999999 | comment }}") }
    ex.message.to_s.must_include("The filter plugin 'ansible.builtin.comment' failed: 'int' object has no attribute 'replace'")
  end

  # issue #3651: link/link_exists/mount go through os.lstat (which rejects
  # integer operands with its own wording), while exists/file/directory and
  # same_file go through os.stat (which treats ints as file descriptors) and
  # same_file binds its f2 argument before validating operands.
  it "splits path tests into os.stat and os.lstat operand semantics" do
    {"link" => "link", "is_link" => "is_link", "link_exists" => "link_exists",
     "mount" => "mount", "is_mount" => "is_mount"}.each do |test_name, _|
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ none is #{test_name} }}") }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: " \
                                "lstat: path should be string, bytes or os.PathLike, not NoneType")
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 5 is #{test_name} }}") }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: " \
                                "lstat: path should be string, bytes or os.PathLike, not int")
    end

    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ none is exists }}") }
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.exists' failed: " \
                              "stat: path should be string, bytes, os.PathLike or integer, not NoneType")
    render("{{ 999999 is exists }} {{ 999999 is file }} {{ 999999 is directory }}")
      .must_equal("False False False")

    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ none is same_file }}") }
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.same_file' failed: " \
                              "samefile() missing 1 required positional argument: 'f2'")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ none is same_file('/tmp') }}") }
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.same_file' failed: " \
                              "stat: path should be string, bytes, os.PathLike or integer, not NoneType")

    file_path = PluginSpecHelper.tmp_path("jinja_path_fd_test.txt")
    File.write(file_path, "content")
    begin
      File.open(file_path) do |file|
        fd = file.fd
        render("{{ #{fd} is exists }} {{ #{fd} is file }} {{ #{fd} is directory }}")
          .must_equal("True True False")
        render("{{ #{fd} is same_file('#{file_path}') }}").must_equal("True")
        ex = assert_raises(KrikriJinja::TemplateError) { render("{{ #{fd} is link }}") }
        ex.raw_message.must_equal("The test plugin 'ansible.builtin.link' failed: " \
                                  "lstat: path should be string, bytes or os.PathLike, not int")
      end
    ensure
      File.delete(file_path)
    end
  end

  # issue #3677: os.path.ismount rejects a symlink via lstat before comparing
  # devices/inodes; mountpoint(8) followed the link and reported its target.
  it "treats a symlink to a mount point as not a mount point" do
    link = PluginSpecHelper.tmp_path("jinja_mount_symlink")
    File.delete(link) if File.symlink?(link)
    File.symlink("/", link)
    begin
      render("{{ p is mount }}", {"p" => JSON::Any.new(link)}).must_equal("False")
      render("{{ p is is_mount }}", {"p" => JSON::Any.new(link)}).must_equal("False")
      render("{{ '/' is mount }}").must_equal("True")
    ensure
      File.delete(link) if File.symlink?(link)
    end
  end

  it "answers False for every ordering comparison involving NaN (issue #3703)" do
    ["<", ">", "<=", ">="].each do |op|
      render("{{ ('nan' | float) #{op} 1 }}").must_equal("False")
      render("{{ 1 #{op} ('nan' | float) }}").must_equal("False")
      render("{{ ('nan' | float) #{op} ('nan' | float) }}").must_equal("False")
    end
  end

  # issue #3665: vaulted_file wraps every OSError from open(), not just a
  # missing path, in the test plugin's own failure.
  it "wraps vaulted_file directory OSErrors as its test plugin failure" do
    dir = PluginSpecHelper.tmp_path("jinja_vaulted_file_dir")
    begin
      Dir.mkdir_p(dir)
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ '#{dir}' is vaulted_file }}") }
      ex.raw_message.must_equal(
        "The test plugin 'ansible.builtin.vaulted_file' failed: " \
        "Cannot test if the file '#{dir}' is a vault: [Errno 21] Is a directory: b'#{dir}'")
    ensure
      Dir.delete(dir) if Dir.exists?(dir)
    end
  end

  # issue #3646: plugins/test/core.py requires a MutableMapping, needs a
  # truthy nested period for timedout, and warns/returns True for a missing
  # started/finished key on a non-async result.
  it "matches ansible's async and connection result test semantics" do
    {"timedout" => "timedout", "started" => "started", "finished" => "finished",
     "unreachable" => "unreachable", "reachable" => "unreachable"}.each do |test_name, detail|
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ 'x' is #{test_name} }}") }
      ex.raw_message.must_equal("The test plugin 'ansible.builtin.#{test_name}' failed: " \
                                "The '#{detail}' test expects a dictionary")
    end
    render("{{ {'timedout': {'period': 1}} is timedout }}").must_equal("True")
    render("{{ {'timedout': {'period': 0}} is timedout }}").must_equal("False")
    render("{{ {'timedout': {}} is timedout }}").must_equal("False")
    ex = assert_raises(KrikriJinja::TemplateError) { render("{{ {'timedout': 1} is timedout }}") }
    ex.raw_message.must_equal("The test plugin 'ansible.builtin.timedout' failed: 'int' object has no attribute 'get'")
    render("{{ {'started': 'yes'} is started }}").must_equal("True")
    render("{{ {'finished': 0} is finished }}").must_equal("False")
    Krikri::ResultDisplay.capture_stderr_warnings do
      render("{{ {'x': 1} is started }}").must_equal("True")
      render("{{ {'x': 1} is finished }}").must_equal("True")
    end
  end

  # issue #3763: copy is defined in Python on the tagged base classes, not the
  # lazy wrappers, so real prints a bound method named after that base.
  it "reports copy on lazy containers as a tagged-base bound method" do
    render("{{ ['a', 'b'] | attr('copy') | string }}")
      .must_equal("<bound method _AnsibleTaggedList.copy of ['a', 'b']>")
    render("{{ ['a', 'b'] | attr('copy') | type_debug }}").must_equal("method")
    render("{{ {'a': 1} | attr('copy') | string }}")
      .must_equal("<bound method _AnsibleTaggedDict.copy of {'a': 1}>")
    render("{{ {'a': 1} | attr('copy') | type_debug }}").must_equal("method")
    render("{{ ['a'] | list | attr('copy') | type_debug }}").must_equal("method")
  end

  # issue #3835: '%%' is an escaped literal percent in Python's
  # %-formatting, so '%%%s' % 2 formats to '%s' (a str never equals 0,
  # hence false) instead of the no-conversion scan raising.
  it "formats divisibleby string operands with Python %-formatting semantics" do
    render("{{ '%%%s' is divisibleby(2) }}").must_equal("False")
    render("{{ '100%% of %s' is divisibleby(2) }}").must_equal("False")
    render("{{ '%s' is divisibleby(2) }}").must_equal("False")
    ["'%%'", "'%%s'", "'x'", "'100%%'"].each do |text|
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ #{text} is divisibleby(2) }}") }
      ex.raw_message.must_equal("not all arguments converted during string formatting")
    end
  end

  # issue #3642: index/remove/sort are Python methods on the lazy list's
  # mixin, so real prints them as _AnsibleLazyTemplateList bound methods.
  it "reports index/remove/sort on lazy lists as bound methods" do
    render("{{ ['a'] | list | attr('index') | string }}")
      .must_equal("<bound method _AnsibleLazyTemplateList.index of ['a']>")
    render("{{ ['a'] | list | attr('remove') | string }}")
      .must_equal("<bound method _AnsibleLazyTemplateList.remove of ['a']>")
    render("{{ ['a'] | list | attr('sort') | string }}")
      .must_equal("<bound method _AnsibleLazyTemplateList.sort of ['a']>")
    render("{{ ['a'] | list | attr('index') | type_debug }}").must_equal("method")
    render("{{ ['a'] | list | attr('remove') | type_debug }}").must_equal("method")
    render("{{ ['a'] | list | attr('sort') | type_debug }}").must_equal("method")
  end

  # issue #3836: CPython rejects a format whose conversions never complete
  # (a trailing lone '%', flags/width/precision digits running out) with
  # "incomplete format" before it looks at the divisor, so real ansible
  # fails the task with that wording - not the no-conversion outcome.
  it "raises incomplete format for divisibleby string operands with unfinished conversions" do
    ["'100%'", "'%'", "'%.'", "'%.2'", "'%-5'", "'%*'", "'%h'", "'%%%'"].each do |text|
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ #{text} is divisibleby(2) }}") }
      ex.raw_message.must_equal("incomplete format")
    end
    render("{{ '%-5.2f' is divisibleby(2) }}").must_equal("False")
  end

  # issue #3864: CPython's %-formatting rejects a mapping key with a
  # non-mapping divisor, a str passed to %d/%i/%u, and too few arguments
  # for the conversions (including '*' width/precision operands).
  it "raises CPython operand validation errors for divisibleby string formats" do
    {
      "{{ '%(a)s' is divisibleby(2) }}"       => "format requires a mapping",
      "{{ '%d' is divisibleby('str') }}"      => "%d format: a real number is required, not str",
      "{{ '%i' is divisibleby('str') }}"      => "%i format: a real number is required, not str",
      "{{ '%u' is divisibleby('str') }}"      => "%u format: a real number is required, not str",
      "{{ '%*s' is divisibleby(2) }}"         => "not enough arguments for format string",
      "{{ '%s %s' is divisibleby(2) }}"       => "not enough arguments for format string",
      "{{ '%*.*f' is divisibleby(2) }}"       => "not enough arguments for format string",
      "{{ '%*s' is divisibleby('2') }}"       => "* wants int",
      "{{ '%(a)' is divisibleby({'a': 1}) }}" => "incomplete format",
      "{{ '%(a' is divisibleby({'a': 1}) }}"  => "incomplete format key",
    }.each do |expr, message|
      ex = assert_raises(KrikriJinja::TemplateError) { render(expr) }
      ex.raw_message.must_equal(message)
    end
    render("{{ '%d' is divisibleby(2) }}").must_equal("False")
    render("{{ '%(a)s' is divisibleby({'a': 2}) }}").must_equal("False")
    render("{{ '%s' is divisibleby({'a': 2}) }}").must_equal("False")
  end

  # issue #3837: CPython rejects a conversion character it does not
  # implement with "unsupported format character '<c>' (0x<hex>) at
  # index <n> - the character prints verbatim between 31 and 126 and as
  # '?' outside that range - so real ansible fails the task with that
  # wording instead of the test returning false.
  it "raises unsupported format character for divisibleby string operands" do
    {
      "'%q'"      => "unsupported format character 'q' (0x71) at index 1",
      "'%z'"      => "unsupported format character 'z' (0x7a) at index 1",
      "'%10q'"    => "unsupported format character 'q' (0x71) at index 3",
      "'%-5.2q'"  => "unsupported format character 'q' (0x71) at index 5",
      "'%.2q'"    => "unsupported format character 'q' (0x71) at index 3",
      "'%lq'"     => "unsupported format character 'q' (0x71) at index 2",
      "'% hhq'"   => "unsupported format character 'h' (0x68) at index 3",
      "'%%%q'"    => "unsupported format character 'q' (0x71) at index 3",
      "'%\u{e9}'" => "unsupported format character '?' (0xe9) at index 1",
      "'%\t'"     => "unsupported format character '?' (0x9) at index 1",
    }.each do |text, message|
      ex = assert_raises(KrikriJinja::TemplateError) { render("{{ #{text} is divisibleby(2) }}") }
      ex.raw_message.must_equal(message)
    end
    # supported conversion characters still format and never equal 0
    render("{{ '%d' is divisibleby(2) }}").must_equal("False")
    render("{{ '%-5.2f' is divisibleby(2) }}").must_equal("False")
  end
end
