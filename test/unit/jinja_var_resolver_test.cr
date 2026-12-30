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
    omit = resolver_for({} of String => JSON::Any).resolve("omit").try(&.raw)
    omit.must_be_instance_of(Krikri::OmitValue)
    omit.as(Krikri::OmitValue).python_type_name.must_equal("_OmitType")
    omit.as(Krikri::OmitValue).to_json_any.raw.must_equal(Krikri::OMIT_SENTINEL)
    resolver_for({"omit" => JSON::Any.new("mine")}).resolve("omit").try(&.raw).must_equal("mine")
  end

  it "treats omit as Ansible's _OmitType object rather than a sentinel string" do
    # ansible-core 2.21.6: `'a' ~ omit` renders "a<<Omit>>" (str of the
    # object), `'a' + omit` raises TypeError, and a bare output node still
    # drops out of a rendered template.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.render!("{% set x = 'a' ~ omit %}{{ x }}").must_equal("a<<Omit>>")
    renderer.render!("{{ omit | string }}").must_equal("<<Omit>>")
    renderer.render!("{{ omit == omit }}").must_equal("True")
    error = assert_raises(KrikriJinja::TemplateError) do
      renderer.render!("{{ 'a' + omit }}")
    end
    error.raw_message.must_equal(%(can only concatenate str (not "_OmitType") to str))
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

  it "finds a YAML integer-keyed dict entry by its typed key only" do
    # Real bug found benchmarking robertdebock.tomcat: its vars/main.yml
    # keys `_tomcat_unarchive_urls` by YAML integer (`7:`, `10:`), and
    # `_tomcat_unarchive_urls[instance.version | default(...)]` indexes
    # with the real integer. The var pipeline keeps those keys typed
    # (Vault.yaml_value_to_json typed_keys encoding, issue #25): an int
    # index finds the entry, while a string index does not match the int
    # key, matching ansible-core 2.21.6.
    vars = {
      "d"  => Krikri::Vault.yaml_value_to_json(YAML.parse("7: seven\n10: ten"), typed_keys: true),
      "v"  => JSON::Any.new(10_i64),
      "d2" => JSON.parse(%({"a": "b"})),
    }
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.evaluate_value!("d[v | default(10)]").must_equal(JSON::Any.new("ten"))
    renderer.evaluate_value!("d[10]").must_equal(JSON::Any.new("ten"))
    renderer.evaluate_value!("d['10']").must_be_nil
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
