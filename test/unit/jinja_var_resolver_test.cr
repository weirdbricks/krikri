require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

private def resolver_for(vars : Hash(String, JSON::Any)) : Krikri::VariableSubstitutor::JinjaVarResolver
  Krikri::VariableSubstitutor::JinjaVarResolver.new(vars, Krikri::VarSubstitutor.new(vars: vars))
end

describe Krikri::VariableSubstitutor::JinjaVarResolver do
  it "re-templates a variable whose value is itself a template" do
    resolver = resolver_for({
      "base"    => JSON::Any.new("web"),
      "derived" => JSON::Any.new("{{ base }}-01"),
    })
    resolver.resolve("derived").try(&.raw).must_equal("web-01")
  end

  it "resolves a template bottoming out at an unset name as undefined" do
    resolver = resolver_for({"password" => JSON::Any.new("{{ never_set }}")})
    resolver.resolve("password").try(&.raw).must_be_instance_of(KrikriJinja::Undefined)
  end

  it "supplies omit only when no real variable has that name" do
    resolver_for({} of String => JSON::Any).resolve("omit").try(&.raw).must_equal(Krikri::OMIT_SENTINEL)
    resolver_for({"omit" => JSON::Any.new("mine")}).resolve("omit").try(&.raw).must_equal("mine")
  end

  it "leaves unknown names to the engine" do
    resolver_for({} of String => JSON::Any).resolve("missing").must_be_nil
  end

  it "exposes the scope as vars with exactly one nested copy of itself" do
    vars = resolver_for({"a" => JSON::Any.new(1_i64), "vars" => JSON::Any.new("x")}).resolve("vars")
    vars.wont_be_nil
    hash = vars.not_nil!.raw.as(Hash(String, KrikriJinja::AnyValue))
    # ansible-core 2.21.6: `'vars' in vars` and `vars['vars'] is defined`
    # are both true, while `vars['vars']['vars']` is undefined - so the
    # nested copy is the scope without the key itself (buluma.debug's
    # `debug: var=vars`, #2284).
    hash.keys.must_equal(["a", "vars"])
    hash["vars"].raw.as(Hash(String, KrikriJinja::AnyValue)).keys.must_equal(["a"])
  end

  it "materializes vars from the executor's own snapshot key set" do
    # The executor publishes the dict real's get_vars() produced, which
    # deliberately leaves out a connection magic var only
    # PlayContext.update_vars() fills afterwards - the materialization must
    # not add it back from the raw scope (buluma.debug's `debug: var=vars`,
    # #2290).
    snapshot = {"a" => JSON::Any.new(1_i64)} of String => JSON::Any
    vars = resolver_for({
      "a"                  => JSON::Any.new(1_i64),
      "ansible_connection" => JSON::Any.new("ssh"),
      "vars"               => JSON::Any.new(snapshot),
    }).resolve("vars")
    vars.wont_be_nil
    hash = vars.not_nil!.raw.as(Hash(String, KrikriJinja::AnyValue))
    hash.keys.must_equal(["a", "vars"])
  end

  it "renders user vars through the vars magic var's flatten chain" do
    # kaos2oak.java's own loop source, round 5300002:
    # `{{ vars | flatten(levels=1) | select('match', '^default_java_')
    # | list }}` came back empty in krikri while ansible-playbook 2.19.11
    # iterated the variable names - the real `vars` dict's user-defined
    # entries (`extra_thing` here) must flow through the chain.
    vars = {
      "extra_thing" => JSON.parse(%(["A", "B"])),
      "plain"       => JSON::Any.new("x"),
    }
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.evaluate_value!("vars | flatten(levels=1) | select('match', '^extra_') | list")
      .must_equal(JSON.parse(%(["extra_thing"])))
  end

  it "evaluates structured values through the renderer" do
    vars = {
      "items"  => JSON.parse(%(["a", "{{ omit }}", "b"])),
      "name"   => JSON::Any.new("{{ 'x' ~ suffix }}"),
      "suffix" => JSON::Any.new("1"),
    }
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.evaluate_value!("[1, omit, 3]").must_equal(JSON.parse("[1, 3]"))
    renderer.evaluate_value!("name").must_equal(JSON::Any.new("x1"))
    renderer.evaluate_value!("never_set").must_be_nil
    renderer.evaluate_value!(%q('V\1')).must_equal(JSON::Any.new(%q(V\1)))
    Krikri::VariableSubstitutor::JinjaRenderer.new(vars, true)
      .evaluate_value!(%q('a\nb')).must_equal(JSON::Any.new("a\nb"))
  end

  it "finds an integer-keyed dict entry whether the index is an int or a string" do
    # Real bug found benchmarking robertdebock.tomcat: its vars/main.yml
    # keys `_tomcat_unarchive_urls` by YAML integer (`7:`, `10:`), which
    # the var pipeline's JSON round trip flattens to plain string keys,
    # while `_tomcat_unarchive_urls[instance.version | default(...)]`
    # still indexes with the real integer - the engine's type-preserving
    # key encoding missed and the lookup silently rendered the literal
    # string "undefined", which then went out as a download URL. Real
    # Jinja2 matches dict keys by value, so the integer index must find
    # the entry; the string index keeps working too (it was the only
    # form that worked before), and an integer index must NOT start
    # matching a dict whose keys are genuinely non-numeric strings.
    vars = {
      "d"  => JSON.parse(%({"7": "seven", "10": "ten"})),
      "v"  => JSON::Any.new(10_i64),
      "d2" => JSON.parse(%({"a": "b"})),
    }
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.evaluate_value!("d[v | default(10)]").must_equal(JSON::Any.new("ten"))
    renderer.evaluate_value!("d[10]").must_equal(JSON::Any.new("ten"))
    renderer.evaluate_value!("d['10']").must_equal(JSON::Any.new("ten"))
    renderer.evaluate_value!("d2[10]").must_be_nil
    renderer.evaluate_value!("d2['a']").must_equal(JSON::Any.new("b"))
  end

  it "keeps the Python type a whole-span var's JSON form cannot carry" do
    # ansible hands the reading filter the object its template produced, so
    # a lazy var whose value is `{{ d | dictsort | first }}` stays a TUPLE
    # and `{{ '<b>' | safe }}` a Markup - type_debug and `| string` report
    # them that way (live-verified vs 2.21.6, issue #2890). Only the top
    # level keeps the boxed value: a container's own consumers read its
    # structure, not its Python class.
    resolver = resolver_for({
      "d" => JSON.parse(%({"a": 1})),
      "t" => JSON::Any.new("{{ d | dictsort | first }}"),
      "m" => JSON::Any.new("{{ '<b>' | safe }}"),
      "c" => JSON::Any.new("{{ [1, 2] }}"),
    })
    resolver.resolve("t").not_nil!.raw.must_be_instance_of(KrikriJinja::TupleValue)
    resolver.resolve("m").not_nil!.raw.must_be_instance_of(KrikriJinja::Markup)
    resolver.resolve("c").not_nil!.raw.as(Array(KrikriJinja::AnyValue)).map(&.raw).must_equal([1_i64, 2_i64])
  end
end
