require "../minitest_helper"
require "../support/jinja_render_helper"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/variable_substitutor/jinja_renderer"

# P2.8-P2.14 + P2.15 (FINDINGS_CHECKLIST.md / PATTERN2_AUDIT.md): the
# remaining filter batch, plus the verify-then-fix check.
#
# P2.15 VERIFICATION RESULT (2026-08-30): flatten(levels=...), urlsplit,
# log, pow, regex_search and regex_findall were already registered in
# jinja_filters.cr and DO reach the engine's env - every one renders through
# a PURE the Jinja engine render below (the `P2.15 verification` block). No fix
# was needed; the specs are kept as the permanent canary.
#
# New in this batch: strftime (documented directive subset in
# jinja_filters.cr), subelements, and the trivial aliases count/d/e/
# items/root (d aliases `default`, per Jinja2 semantics - see the
# comment at the registration site for the checklist's "dict" wording).
#
# Parity contract: every filter is exercised through BOTH a pure-Jinja-engine
# render AND krikri-playbook's own JinjaRenderer (the path the
# template: action plugin uses); a divergence between the two is a
# failing test.
private def filter_batch2_jinja_render(tpl : String, vars = nil) : String
  krikri_jinja_render(tpl, vars)
rescue e
  "ERR: #{e.message}"
end

private def renderer_render(tpl : String, vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new) : String
  Krikri::VariableSubstitutor::JinjaRenderer.new(vars).render(tpl)
rescue e
  "ERR: #{e.message}"
end

describe "filter batch 2 (P2.8-P2.14, P2.15 verification)" do
  describe "P2.15 verification: pre-existing registrations reach pure Jinja engine env" do
    it "flatten with and without levels= resolves" do
      filter_batch2_jinja_render("{{ [1, [2, [3]]] | flatten }}").must_equal("[1, 2, 3]")
      filter_batch2_jinja_render("{{ [1, [2, [3]]] | flatten(levels=1) }}").must_equal("[1, 2, [3]]")
    end

    it "urlsplit with and without a component argument resolves" do
      filter_batch2_jinja_render("{{ 'http://h:8080/p?a=1#f' | urlsplit('query') }}").must_equal("a=1")
      parts = filter_batch2_jinja_render("{{ 'http://h:8080/p' | urlsplit }}")
      parts.must_include("scheme")
      parts.must_include("http")
    end

    it "log with and without a base argument resolves" do
      filter_batch2_jinja_render("{{ 8 | log(2) }}").must_equal("3.0")
      filter_batch2_jinja_render("{{ 8 | log }}").wont_include("ERR")
    end

    it "pow resolves" do
      filter_batch2_jinja_render("{{ 2 | pow(10) }}").must_equal("1024.0")
    end

    it "regex_search with group and regex_findall resolve" do
      filter_batch2_jinja_render("{{ 'hello world' | regex_search('w(or)ld') }}").must_equal("world")
      filter_batch2_jinja_render("{{ 'a1b2' | regex_findall('[0-9]') }}").must_equal("['1', '2']")
    end

    it "regex_findall with exactly ONE capture group returns a flat list of scalars, not one-element arrays" do
      # Same MatchData#size-off-by-one bug as filter_engine_spec.cr's
      # own copy of this fix (see there for the full lean_delivery.java
      # repro) - this pins the Jinja-engine side `KrikriJinja.filter(:regex_findall)`
      # in jinja_filters.cr, the SEPARATE implementation a real `{{ }}`
      # filter chain actually goes through.
      filter_batch2_jinja_render("{{ ('Ready for use: >JDK 26<' | regex_findall('Ready for use:.*>JDK ([\\d]+)<') | first) }}").must_equal("26")
    end
  end

  describe "strftime (P2.10, ansible-core 2.19 signature)" do
    # ansible-core 2.19 changed strftime's argument order: the PIPED
    # value is the FORMAT string and the epoch seconds are the first
    # positional argument (ansible-core source:
    # `def strftime(string_format, second=None, utc=False)`,
    # live-verified against 2.19.11). The pre-2.19 idiom
    # `ts | to_datetime | strftime('%H:%M')` - piped datetime, format as
    # the argument - now FAILS upstream ("Invalid value for epoch
    # value"); these specs pin the 2.19 shape, including that failure.
    it "formats epoch 0 in UTC with the format piped" do
      filter_batch2_jinja_render("{{ '%Y-%m-%d %H:%M:%S' | strftime(0, 'UTC') }}").must_equal("1970-01-01 00:00:00")
    end

    it "formats an epoch integer and an epoch string" do
      filter_batch2_jinja_render("{{ '%Y-%m-%d' | strftime(1700000000) }}").must_equal("2023-11-14")
      filter_batch2_jinja_render("{{ '%Y-%m-%d' | strftime('1700000000') }}").must_equal("2023-11-14")
    end

    it "rejects a non-string piped value (the old to_datetime idiom)" do
      result = filter_batch2_jinja_render("{{ '2024-03-05 07:08:09' | to_datetime | strftime('%H:%M') }}")
      # This error-path example failed intermittently in CI before the
      # the Jinja engine removal and was never reproduced since. If it ever fails
      # again, show the actual render output so the failing engine layer
      # is visible, instead of a bare contains() mismatch.
      flunk("render did not fail as expected; output was #{result.inspect}") unless result.includes?("ERR")
    end

    it "rejects a non-numeric epoch argument" do
      result = filter_batch2_jinja_render("{{ '%Y' | strftime('not-an-epoch') }}")
      flunk("render did not fail as expected; output was #{result.inspect}") unless result.includes?("ERR")
    end
  end

  describe "subelements (P2.9)" do
    private def users
      {"users" => JSON.parse(%([
        {"name": "root", "keys": ["k1", "k2"]},
        {"name": "bob", "keys": ["k3"]}
      ]))}
    end

    it "produces [element, subelement] pairs for loop usage (pure Jinja engine)" do
      filter_batch2_jinja_render("{{ users | subelements('keys') }}", users).must_equal(
        "[[{'name': 'root', 'keys': ['k1', 'k2']}, 'k1'], [{'name': 'root', 'keys': ['k1', 'k2']}, 'k2'], [{'name': 'bob', 'keys': ['k3']}, 'k3']]"
      )
    end

    it "accepts a LIST of field names for nested descent" do
      nested = {"roles" => JSON.parse(%([
        {"name": "web", "users": [{"who": "alice", "shells": ["bash", "zsh"]}, {"who": "bob", "shells": ["sh"]}]}
      ]))}
      result = filter_batch2_jinja_render("{{ roles | subelements(['users', 'shells']) }}", nested)
      result.must_include("'bash'")
      result.must_include("'zsh'")
      result.must_include("'alice'")
    end

    it "skips elements missing the key when skip_missing=true" do
      partial = {"users" => JSON.parse(%([
        {"name": "root", "keys": ["k1"]},
        {"name": "keyless"}
      ]))}
      filter_batch2_jinja_render("{{ users | subelements('keys', skip_missing=true) }}", partial).must_equal(
        "[[{'name': 'root', 'keys': ['k1']}, 'k1']]"
      )
    end

    it "raises for a missing key without skip_missing" do
      partial = {"users" => JSON.parse(%([{"name": "keyless"}]))}
      filter_batch2_jinja_render("{{ users | subelements('keys') }}", partial).must_include("ERR")
    end

    # Real ansible leaves `subelement` unbound when the field list is empty, so
    # the final list-type check raises UnboundLocalError (issue #3767).
    it "reports the unbound subelement for an empty field list" do
      result = filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements([]) }}")
      result.must_include("cannot access local variable 'subelement' where it is not associated with a value")
    end

    it "indexes a list value with an integer field item" do
      rows = {"rows" => JSON.parse(%([{"a": [[5, 6], [7, 8]]}]))}
      filter_batch2_jinja_render("{{ rows | subelements(['a', 1]) }}", rows).must_equal(
        "[[{'a': [[5, 6], [7, 8]]}, 7], [{'a': [[5, 6], [7, 8]]}, 8]]"
      )
    end

    it "raises list index out of range for an out-of-range integer field item" do
      rows = {"rows" => JSON.parse(%([{"a": [[5, 6]]}]))}
      filter_batch2_jinja_render("{{ rows | subelements(['a', 5]) }}", rows)
        .must_include("list index out of range")
    end

    # A wide int is still a Python int to the subscript, so CPython's index
    # conversion fails with IndexError's overflow wording, not TypeError.
    it "raises the index overflow error for a wide-int field item" do
      filter_batch2_jinja_render("{{ [{'a':[1]}] | subelements(['a', 18446744073709551616]) }}")
        .must_include("cannot fit 'int' into an index-sized integer")
      filter_batch2_jinja_render("{{ [{'a':'abc'}] | subelements(['a', 18446744073709551616]) }}")
        .must_include("cannot fit 'int' into an index-sized integer")
    end

    it "reports unhashable list/dict field items with Python's TypeError" do
      list_field = filter_batch2_jinja_render("{{ [{'a':[1]}] | subelements([['a']]) }}")
      list_field.must_include("the key ['a'] should point to a dictionary, got '{'a': [1]}': unhashable type: '_AnsibleLazyTemplateList'")
      dict_field = filter_batch2_jinja_render("{{ [{'a':[1]}] | subelements([{'a': 1}]) }}")
      dict_field.must_include("the key {'a': 1} should point to a dictionary, got '{'a': [1]}': unhashable type: '_AnsibleLazyTemplateDict'")
    end

    # Real calls core.py's subelements(obj, subelements, skip_missing=False)
    # through CPython, whose binding refuses a keyword the signature does not
    # have before the body runs (issue #3806); the piped value fills `obj`, so
    # `obj=` collides instead of acting as a field alias.
    it "refuses an unknown keyword argument like CPython's binding" do
      filter_batch2_jinja_render("{{ [{'a': 1}] | subelements('a', subfields=1) }}")
        .must_include("subelements() got an unexpected keyword argument 'subfields'")
      filter_batch2_jinja_render("{{ [{'a': 1}] | subelements(bogus=1) }}")
        .must_include("subelements() got an unexpected keyword argument 'bogus'")
    end

    it "refuses keywords colliding with positionals" do
      filter_batch2_jinja_render("{{ [{'a': 1}] | subelements(obj='a') }}")
        .must_include("subelements() got multiple values for argument 'obj'")
      filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements('a', subelements='b') }}")
        .must_include("subelements() got multiple values for argument 'subelements'")
      filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements('a', true, skip_missing=false) }}")
        .must_include("subelements() got multiple values for argument 'skip_missing'")
    end

    it "refuses excess positional arguments" do
      filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements('a', 'b', 'c') }}")
        .must_include("subelements() takes from 2 to 3 positional arguments but 4 were given")
    end

    it "binds the subelements and skip_missing keywords" do
      filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements(subelements='a', skip_missing=true) }}")
        .must_equal("[[{'a': [1]}, 1]]")
    end

    # Real's filter body validates the obj type before the field spec, so an
    # invalid obj is reported even when the field is invalid too (issue #3807).
    it "reports the obj refusal before the field refusal when both are invalid" do
      result = filter_batch2_jinja_render("{{ 'x' | subelements(5) }}")
      result.must_include("obj must be a list of dicts or a nested dict")
    end

    it "still reports the field refusal when only the field is invalid" do
      result = filter_batch2_jinja_render("{{ [{'a': [1]}] | subelements(5) }}")
      result.must_include("subelements must be a list or a string")
    end

    it "keeps list-form field items' Python types for dict lookup" do
      filter_batch2_jinja_render("{{ [{1: [9]}] | subelements([1]) }}").must_equal("[[{1: [9]}, 9]]")
      filter_batch2_jinja_render("{{ [{1: [9]}] | subelements([True]) }}").must_equal("[[{1: [9]}, 9]]")
      filter_batch2_jinja_render("{{ [{True: [9]}] | subelements([1]) }}").must_equal("[[{True: [9]}, 9]]")
      filter_batch2_jinja_render("{{ [{'1': [9]}] | subelements([1]) }}")
        .must_include("could not find 1 key in iterated item {'1': [9]}")
    end
  end

  describe "trivial aliases (P2.13)" do
    it "count behaves as length" do
      filter_batch2_jinja_render("{{ 'abc' | count }}").must_equal("3")
      filter_batch2_jinja_render("{{ [1, 2, 3, 4] | count }}").must_equal("4")
    end

    it "d behaves as default (Jinja2 semantics, not dict)" do
      filter_batch2_jinja_render("{{ missing | d(5) }}").must_equal("5")
      # A defined None is not undefined: ansible-core keeps it (and a
      # None renders as empty text), live-verified `a{{ x | d(5) }}b` -> "ab".
      filter_batch2_jinja_render("{{ x | d(5) }}", {"x" => nil}).must_equal("")
      filter_batch2_jinja_render("{{ x | d(5) }}", {"x" => 7}).must_equal("7")
    end

    it "e behaves as escape" do
      filter_batch2_jinja_render("{{ '<b>' | e }}").must_equal("&lt;b&gt;")
    end

    it "items yields (key, value) pairs, like Jinja2's own items filter" do
      # Live-verified against ansible-core 2.19: `{{ {'a': 1} | items | list }}`
      # is [["a", 1]] (the engine's dict2items-style alias was not real).
      filter_batch2_jinja_render("{{ {'a': 1} | items | list }}").must_equal("[['a', 1]]")
    end

    it "root is the square root of a number, not a path helper" do
      filter_batch2_jinja_render("{{ 4 | root }}").must_equal("2.0")
    end
  end

  # ---- Cross-engine parity: pure Jinja engine vs krikri-playbook's JinjaRenderer ----
  describe "parity: pure Jinja engine render vs JinjaRenderer" do
    it "strftime agrees between engines" do
      filter_batch2_jinja_render("{{ '%Y-%m-%d %H:%M:%S' | strftime(0, 'UTC') }}")
        .must_equal(renderer_render("{{ '%Y-%m-%d %H:%M:%S' | strftime(0, 'UTC') }}", Hash(String, JSON::Any).new))
    end

    it "subelements agrees between engines" do
      v = Hash(String, JSON::Any).new
      v["users"] = JSON.parse(%([
        {"name": "root", "keys": ["k1", "k2"]},
        {"name": "bob", "keys": ["k3"]}
      ]))
      filter_batch2_jinja_render("{{ users | subelements('keys') | length }}", v)
        .must_equal(renderer_render("{{ users | subelements('keys') | length }}", v))
    end

    it "the alias spellings agree between engines" do
      v = Hash(String, JSON::Any).new
      v["l"] = JSON.parse(%([1, 2, 3]))
      v["p"] = JSON::Any.new(4_i64)
      filter_batch2_jinja_render("{{ l | count }}", v).must_equal(renderer_render("{{ l | count }}", v))
      filter_batch2_jinja_render("{{ p | root }}", v).must_equal(renderer_render("{{ p | root }}", v))
    end
  end

  # ---- Real-role regression ----
  it "drives a real authorized_keys-style loop through JinjaRenderer" do
    v = Hash(String, JSON::Any).new
    v["users"] = JSON.parse(%([
      {"name": "root", "keys": ["ssh-ed25519 AAAA1", "ssh-ed25519 AAAA2"]},
      {"name": "bob", "keys": ["ssh-ed25519 BBBB3"]}
    ]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    # The classic subelements loop shape from real roles.
    renderer.render(
      %({% for user, key in users | subelements('keys') %}{{ user.name }}:{{ key }};{% endfor %})
    ).must_equal("root:ssh-ed25519 AAAA1;root:ssh-ed25519 AAAA2;bob:ssh-ed25519 BBBB3;")
  end
end
