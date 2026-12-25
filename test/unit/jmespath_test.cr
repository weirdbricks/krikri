require "../minitest_helper"
require "../support/jinja_render_helper"
require "../../src/krikri/jmespath"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/krikri_jinja_filters"

# Regression spec for the `json_query` filter's JMESPath engine
# (src/krikri/jmespath.cr). Found unimplemented via itigoag.packages'
# own `packages_var_lower | json_query(packages_var_query)` task -
# "No filter named 'json_query'" failed the task outright (round 300
# Kata campaign, 0.9.735).

private def j(text : String) : JSON::Any
  JSON.parse(text)
end

describe Krikri::JMESPath do
  describe "field access" do
    it "resolves a top-level identifier" do
      Krikri::JMESPath.evaluate("foo", j(%({"foo": "bar"}))).as_s.must_equal("bar")
    end

    it "resolves a nested path" do
      Krikri::JMESPath.evaluate("a.b.c", j(%({"a": {"b": {"c": 7}}}))).as_i.must_equal(7)
    end

    it "resolves a quoted identifier" do
      Krikri::JMESPath.evaluate(%("weird-key"), j(%({"weird-key": 1}))).as_i.must_equal(1)
    end

    it "yields null for a missing field" do
      Krikri::JMESPath.evaluate("missing", j(%({"foo": 1}))).raw.must_be_nil
    end
  end

  describe "indices, slices and wildcards" do
    private def data
      j(%([0, 1, 2, 3, 4, 5]))
    end

    it "indexes positively and negatively" do
      Krikri::JMESPath.evaluate("[1]", data).as_i.must_equal(1)
      Krikri::JMESPath.evaluate("[-1]", data).as_i.must_equal(5)
      Krikri::JMESPath.evaluate("[10]", data).raw.must_be_nil
    end

    it "slices with start:stop:step" do
      Krikri::JMESPath.evaluate("[1:4]", data).as_a.map(&.as_i).must_equal([1, 2, 3])
      Krikri::JMESPath.evaluate("[::2]", data).as_a.map(&.as_i).must_equal([0, 2, 4])
      Krikri::JMESPath.evaluate("[::-1]", data).as_a.map(&.as_i).must_equal([5, 4, 3, 2, 1, 0])
    end

    it "projects a wildcard over an array" do
      result = Krikri::JMESPath.evaluate("[*].name", j(%([{"name": "a"}, {"name": "b"}, {"other": 1}])))
      result.as_a.map(&.as_s).must_equal(["a", "b"])
    end

    it "projects a hash wildcard over its values" do
      result = Krikri::JMESPath.evaluate("*.port", j(%({"web": {"port": 80}, "db": {"port": 5432}})))
      result.as_a.map(&.as_i).sort!.must_equal([80, 5432])
    end

    it "flattens nested arrays with []" do
      result = Krikri::JMESPath.evaluate("[]", j(%([[1, 2], [3], [], [4]])))
      result.as_a.map(&.as_i).must_equal([1, 2, 3, 4])
    end
  end

  describe "filters and multiselects" do
    it "filters array elements with [?expr]" do
      data = j(%([{"name": "a", "on": true}, {"name": "b", "on": false}, {"name": "c", "on": true}]))
      result = Krikri::JMESPath.evaluate("[?on].name", data)
      result.as_a.map(&.as_s).must_equal(["a", "c"])
    end

    it "supports comparisons inside a filter" do
      data = j(%([{"n": "x", "v": 1}, {"n": "y", "v": 5}]))
      result = Krikri::JMESPath.evaluate("[?v > `3`].n", data)
      result.as_a.map(&.as_s).must_equal(["y"])
    end

    it "builds a multi-select list" do
      result = Krikri::JMESPath.evaluate("[a, b]", j(%({"a": 1, "b": 2})))
      result.as_a.map(&.as_i).must_equal([1, 2])
    end

    it "builds a multi-select hash" do
      result = Krikri::JMESPath.evaluate("{x: a, y: b}", j(%({"a": 1, "b": 2})))
      result.as_h["x"].as_i.must_equal(1)
      result.as_h["y"].as_i.must_equal(2)
    end

    it "builds a multi-select hash after a dot and after a projection" do
      data = j(%({"assets": [{"name": "a.tar.gz", "browser_download_url": "u1"}, {"name": "b.zip", "browser_download_url": "u2"}]}))
      result = Krikri::JMESPath.evaluate("assets[].{name: name, url: browser_download_url}", data)
      result.as_a.size.must_equal(2)
      result.as_a[0].as_h["url"].as_s.must_equal("u1")
      Krikri::JMESPath.evaluate("outer.{x: inner}", j(%({"outer": {"inner": 1}}))).as_h["x"].as_i.must_equal(1)
    end

    it "builds a multi-select list after a dot" do
      result = Krikri::JMESPath.evaluate("foo.[a, b]", j(%({"foo": {"a": 1, "b": 2, "c": 3}})))
      result.as_a.map(&.as_i).must_equal([1, 2])
    end

    it "filters with ends_with and projects through a multi-select hash (issue #9)" do
      data = j(%({"assets": [{"name": "geckodriver-v0.35.0-linux-arm64.tar.gz", "browser_download_url": "u-arm"}, {"name": "geckodriver-v0.35.0-linux-x64.tar.gz", "browser_download_url": "u-x64"}, {"name": "something-else.zip", "browser_download_url": "u-other"}]}))
      query = %q(assets[?ends_with(name, 'linux-x64.tar.gz')].{name: name, url: browser_download_url})
      result = Krikri::JMESPath.evaluate(query, data)
      result.as_a.size.must_equal(1)
      result.as_a[0].as_h["url"].as_s.must_equal("u-x64")
      result.as_a[0].as_h["name"].as_s.must_equal("geckodriver-v0.35.0-linux-x64.tar.gz")
    end
  end

  describe "pipes, logic and the current node" do
    it "pipes results into the next expression" do
      result = Krikri::JMESPath.evaluate("items[*].v | [0]", j(%({"items": [{"v": 9}, {"v": 8}]})))
      result.as_i.must_equal(9)
    end

    it "supports && / || / !" do
      data = j(%({"a": true, "b": false}))
      expect(falsey?(Krikri::JMESPath.evaluate("a && b", data).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("a || b", data).raw)).must_equal(true)
      expect(falsey?(Krikri::JMESPath.evaluate("!a", data).raw)).must_equal(true)
    end

    it "applies the current node in a function argument" do
      result = Krikri::JMESPath.evaluate("length(@)", j(%([1, 2, 3])))
      result.as_i.must_equal(3)
    end

    it "evaluates backtick literals" do
      Krikri::JMESPath.evaluate("`42`", j(%({"a": 1}))).as_i.must_equal(42)
      Krikri::JMESPath.evaluate("`\"s\"`", j(%({"a": 1}))).as_s.must_equal("s")
    end
  end

  describe "functions" do
    it "chains a function call after an expression" do
      # ansible's json_query sees `x.join(sep, @)` as a function call
      # whose `@` receives the chained left result - the shape
      # brainstone.user_management's defaults use to build
      # `network/netmask` strings from interface facts.
      data = j(<<-JSON
        [
          {"key": "eth0", "value": {"ipv4": {"network": "192.168.1.0", "netmask": "255.255.255.0"}}},
          {"key": "eth1", "value": {"ipv4": {"network": "10.0.0.0", "netmask": "255.0.0.0"}}}
        ]
        JSON
      )
      result = Krikri::JMESPath.evaluate("[].value.ipv4.[network, netmask].join(`/`, @)", data)
      result.as_a.map(&.as_s).must_equal(["192.168.1.0/255.255.255.0", "10.0.0.0/255.0.0.0"])
    end

    it "length/keys/values/type" do
      data = j(%({"a": 1, "b": 2}))
      Krikri::JMESPath.evaluate("keys(@)", data).as_a.map(&.as_s).sort!.must_equal(["a", "b"])
      Krikri::JMESPath.evaluate("values(@)", data).as_a.map(&.as_i).sort!.must_equal([1, 2])
      Krikri::JMESPath.evaluate("type(@)", data).as_s.must_equal("object")
      Krikri::JMESPath.evaluate("type('x')", data).as_s.must_equal("string")
      Krikri::JMESPath.evaluate("length('hello')", data).as_i.must_equal(5)
    end

    it "sort/sort_by/min/max/min_by/max_by/reverse" do
      data = j(%([3, 1, 2]))
      Krikri::JMESPath.evaluate("sort(@)", data).as_a.map(&.as_i).must_equal([1, 2, 3])
      Krikri::JMESPath.evaluate("reverse(@)", data).as_a.map(&.as_i).must_equal([2, 1, 3])
      Krikri::JMESPath.evaluate("min(@)", data).as_i.must_equal(1)
      Krikri::JMESPath.evaluate("max(@)", data).as_i.must_equal(3)
      items = j(%([{"n": "b", "v": 2}, {"n": "a", "v": 1}]))
      Krikri::JMESPath.evaluate("sort_by(@, &v)[0].n", items).as_s.must_equal("a")
      Krikri::JMESPath.evaluate("min_by(@, &v).n", items).as_s.must_equal("a")
      Krikri::JMESPath.evaluate("max_by(@, &v).n", items).as_s.must_equal("b")
      Krikri::JMESPath.evaluate("map(&n, @)", items).as_a.map(&.as_s).must_equal(["b", "a"])
    end

    it "join/contains/starts_with/ends_with/sum/avg/to_string/to_number/not_null/merge" do
      Krikri::JMESPath.evaluate("join(', ', @)", j(%(["a", "b"]))).as_s.must_equal("a, b")
      expect(truthy?(Krikri::JMESPath.evaluate("contains(@, `2`)", j(%([1, 2, 3]))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("contains(@, 'ell')", j(%("hello"))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("starts_with(@, 'he')", j(%("hello"))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("ends_with(@, 'lo')", j(%("hello"))).raw)).must_equal(true)
      Krikri::JMESPath.evaluate("sum(@)", j(%([1, 2, 3]))).as_i.must_equal(6)
      Krikri::JMESPath.evaluate("avg(@)", j(%([2, 4]))).as_f.must_equal(3.0)
      Krikri::JMESPath.evaluate("to_string(@)", j(%({"a": 1}))).as_s.must_equal(%({"a":1}))
      Krikri::JMESPath.evaluate("to_number(@)", j("12")).as_i.must_equal(12)
      Krikri::JMESPath.evaluate("not_null(a, b)", j(%({"b": 5}))).as_i.must_equal(5)
      merged = Krikri::JMESPath.evaluate("merge(`{\"a\": 1}`, `{\"b\": 2}`)", j(%({})))
      merged.as_h.size.must_equal(2)
    end
  end

  describe "to_number / values / keys / contains (issue #3511)" do
    # jmespath.py 1.0.1's _func_to_number tries int() then float() on a
    # string; bool/list/dict/null become null, never a JSON re-parse.
    it "returns null for a bool, list, object, null and non-numeric strings" do
      [%(true), %([1, 2]), %({"a": 1}), %(null)].each do |text|
        Krikri::JMESPath.evaluate("to_number(@)", j(text)).raw.must_be_nil
      end
      ["true", "[1,2]", "0x10", "", "hello", "12a"].each do |text|
        Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": #{text.to_json}}))).raw.must_be_nil
      end
    end

    it "parses numbers the way Python int()/float() do" do
      int_cases = [{"012", 12_i64}, {" 12 ", 12_i64}, {"+5", 5_i64}, {"1_000", 1000_i64}, {"00", 0_i64}]
      int_cases.each do |text, expected|
        result = Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": #{text.to_json}})))
        result.as_i.must_equal(expected)
      end
      float_cases = [{"1e3", 1000.0}, {"1.5", 1.5}, {".5", 0.5}, {"5.", 5.0}]
      float_cases.each do |text, expected|
        result = Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": #{text.to_json}})))
        result.as_f.must_equal(expected)
      end
      Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": "nan"}))).as_f.nan?.must_equal(true)
      Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": "inf"}))).as_f.infinite?.must_equal(1)
      Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": "1_0.5"}))).as_f.must_equal(10.5)
      Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": "1__000"}))).raw.must_be_nil
      Krikri::JMESPath.evaluate("to_number(val)", j(%({"val": "_100"}))).raw.must_be_nil
      # numbers pass through unchanged
      Krikri::JMESPath.evaluate("to_number(@)", j("12")).as_i.must_equal(12)
      Krikri::JMESPath.evaluate("to_number(@)", j("1.5")).as_f.must_equal(1.5)
    end

    it "rejects values()/keys() on non-objects with jmespath.py's type error" do
      # A value read from the json_query input is ansible-tagged (vars and
      # playbook data), so jmespath.py names its type "unknown" and prints
      # no "Invalid jmespath expression:" prefix (real ansible-core 2.21.6
      # with community.general 12.5.0, probed for issue #3511).
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("values(val)", j(%({"val": [1, 2]})))
      end
      (error.message || "").must_equal(%(JMESPathError in json_query filter plugin:\nIn function values(), invalid type for value: [1, 2], expected one of: ['object'], received: "unknown"))
      # The same value written as a literal in the expression is untagged.
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("values(`[1, 2]`)", j(%({})))
      end
      (error.message || "").must_equal(%(JMESPathError in json_query filter plugin:\nIn function values(), invalid type for value: [1, 2], expected one of: ['object'], received: "array"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("keys(val)", j(%({"val": [1, 2]})))
      end
      (error.message || "").must_include(%(In function keys(), invalid type for value: [1, 2], expected one of: ['object'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("values(val)", j(%({"val": "abc"})))
      end
      (error.message || "").must_include(%(In function values(), invalid type for value: abc, expected one of: ['object'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("length(val)", j(%({"val": 12})))
      end
      (error.message || "").must_include(%(In function length(), invalid type for value: 12, expected one of: ['string', 'array', 'object'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("length(`12`)", j(%({})))
      end
      (error.message || "").must_equal(%(JMESPathError in json_query filter plugin:\nIn function length(), invalid type for value: 12, expected one of: ['string', 'array', 'object'], received: "number"))
    end

    it "fails contains() on a string subject with a non-string needle" do
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val, needle)", j(%({"val": "hello1", "needle": 1})))
      end
      (error.message || "").must_equal(%(Error in jmespath.search in json_query filter plugin:\n'in <string>' requires string as left operand, not _AnsibleTaggedInt))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val, `1`)", j(%({"val": "hello1"})))
      end
      (error.message || "").must_equal(%(Error in jmespath.search in json_query filter plugin:\n'in <string>' requires string as left operand, not int))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val, needle)", j(%({"val": "hello", "needle": true})))
      end
      (error.message || "").must_include(%('in <string>' requires string as left operand, not bool))
      # array subjects keep working with any needle type
      expect(truthy?(Krikri::JMESPath.evaluate("contains(val, needle)", j(%({"val": [1, 2], "needle": 1}))).raw)).must_equal(true)
      expect(falsey?(Krikri::JMESPath.evaluate("contains(val, needle)", j(%({"val": [1, 2], "needle": "1"}))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("contains(val, needle)", j(%({"val": "hello", "needle": "ell"}))).raw)).must_equal(true)
    end

    it "fails contains() on a non-string non-array subject" do
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val, 'x')", j(%({"val": 12})))
      end
      (error.message || "").must_include(%(In function contains(), invalid type for value: 12, expected one of: ['array', 'string'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val, 'x')", j(%({"val": null})))
      end
      (error.message || "").must_include(%(In function contains(), invalid type for value: None, expected one of: ['array', 'string'], received: "null"))
    end

    it "fails unknown functions and wrong argument counts with jmespath.py's wording" do
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("foo(val)", j(%({"val": "x"})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nUnknown function: foo()))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("length(val, val)", j(%({"val": "x"})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nExpected 1 argument for function length(), received 2))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("length()", j(%({})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nExpected 1 argument for function length(), received 0))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("not_null()", j(%({})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nExpected at least 1 argument for function not_null(), received 0))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(val)", j(%({"val": [1]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nExpected 2 arguments for function contains(), received 1))
    end

    it "types sort/sort_by/min_by/max_by errors like jmespath.py" do
      # Default json_query input is vars data: every scalar leaf is tagged,
      # so numeric functions/subtypes reject it the way jmespath.py does.
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort_by(val, &@)", j(%({"val": [2, 1]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort_by(), invalid type for value: 2, expected one of: ['string', 'number'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort(val)", j(%({"val": [2, 1]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort(), invalid type for value: 2, expected one of: ['array-string', 'array-number'], received: "_AnsibleTaggedInt"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("max(val)", j(%({"val": [2, 1]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function max(), invalid type for value: 2, expected one of: ['array-number', 'array-string'], received: "_AnsibleTaggedInt"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("max_by(val, &a).a", j(%({"val": [{"a": 1}, {"a": 3}]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function max_by(), invalid type for value: 1, expected one of: ['number', 'string'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort_by(`[[1], [2]]`, &@)", j(%({})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort_by(), invalid type for value: [1], expected one of: ['string', 'number'], received: "array"))
      # Untagged data (from_json/literal/filter result) keeps plain classes.
      Krikri::JMESPath.evaluate_json_query("sort_by(val, &@)", j(%({"val": [2, 1]})), root_tagged: false).as_a.map(&.as_i).must_equal([1, 2])
      Krikri::JMESPath.evaluate_json_query("sort(val)", j(%({"val": [2, 1]})), root_tagged: false).as_a.map(&.as_i).must_equal([1, 2])
      Krikri::JMESPath.evaluate_json_query("max(val)", j(%({"val": [2, 1]})), root_tagged: false).as_i.must_equal(2)
      Krikri::JMESPath.evaluate_json_query("max_by(val, &a).a", j(%({"val": [{"a": 1}, {"a": 3}]})), root_tagged: false).as_i.must_equal(3)
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("max_by(val, &@)", j(%({"val": [{"a": 1}]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function max_by(), invalid type for value: {'a': 1}, expected one of: ['number', 'string'], received: "unknown"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("max_by(val, &@)", j(%({"val": [{"a": 1}]})), root_tagged: false)
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function max_by(), invalid type for value: {'a': 1}, expected one of: ['number', 'string'], received: "object"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("min_by(val, &zz)", j(%({"val": [{"a": 1}]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function min_by(), invalid type for value: None, expected one of: ['number', 'string'], received: "null"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort(val)", j(%({"val": ["a", 1]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort(), invalid type for value: 1, expected one of: ['array-string', 'array-number'], received: "_AnsibleTaggedInt"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort(val)", j(%({"val": ["a", 1]})), root_tagged: false)
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort(), invalid type for value: 1, expected one of: ['array-string', 'array-number'], received: "int"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort(`[\"a\", 1]`)", j(%({})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort(), invalid type for value: 1, expected one of: ['array-string', 'array-number'], received: "int"))
      # sort_by takes any list expression as its first argument, and the
      # ordering is the key's, with ties kept in their original order.
      Krikri::JMESPath.evaluate("sort_by(people, &a)[0].a", j(%({"people": [{"a": 2}, {"a": 1}]}))).as_i.must_equal(1)
      Krikri::JMESPath.evaluate("min_by(`[{\"a\": 3}, {\"a\": 1}]`, &a).a", j(%({}))).as_i.must_equal(1)
      Krikri::JMESPath.evaluate("max_by(`[{\"n\": \"x\", \"k\": 1}, {\"n\": \"y\", \"k\": 1}]`, &k).n", j(%({}))).as_s.must_equal("x")
    end

    it "rejects tagged numeric arguments and accepts tagged strings for json_query" do
      # ansible tags YAML scalars; community.general patches only the string
      # and container type maps, so numeric signatures/subtypes reject tagged
      # numbers while string arrays still accept _AnsibleTaggedStr.
      prefix = "JMESPathError in json_query filter plugin:\n"
      check = ->(expr : String, data : String, expected : String) do
        error = assert_raises(Krikri::JMESPath::QueryError) do
          Krikri::JMESPath.evaluate_json_query(expr, j(data))
        end
        (error.message || "").must_equal(prefix + expected)
      end
      check.call("abs(n)", %({"n": 12}), %(In function abs(), invalid type for value: 12, expected one of: ['number'], received: "unknown"))
      check.call("ceil(f)", %({"f": 1.5}), %(In function ceil(), invalid type for value: 1.5, expected one of: ['number'], received: "unknown"))
      check.call("floor(n)", %({"n": 12}), %(In function floor(), invalid type for value: 12, expected one of: ['number'], received: "unknown"))
      check.call("sum(l)", %({"l": [1, 2]}), %(In function sum(), invalid type for value: 1, expected one of: ['array-number'], received: "_AnsibleTaggedInt"))
      check.call("avg(l)", %({"l": [1, 2]}), %(In function avg(), invalid type for value: 1, expected one of: ['array-number'], received: "_AnsibleTaggedInt"))
      check.call("join(',', l)", %({"l": ["a", 1]}), %(In function join(), invalid type for value: 1, expected one of: ['array-string'], received: "_AnsibleTaggedInt"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("contains(s, n)", j(%({"s": "hello", "n": 1})))
      end
      error.message.must_equal(%(Error in jmespath.search in json_query filter plugin:\n'in <string>' requires string as left operand, not _AnsibleTaggedInt))
      # Tagged strings are accepted by string signatures/subtypes.
      Krikri::JMESPath.evaluate_json_query("join(',', names)", j(%({"names": ["a", "b"]}))).as_s.must_equal("a,b")
      Krikri::JMESPath.evaluate_json_query("sort(names)", j(%({"names": ["b", "a"]}))).as_a.map(&.as_s).must_equal(["a", "b"])
      # A plain scalar (root_tagged: false) reports its Python type, the
      # plain-scalar root wording real from_json/literal data has.
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("length(n)", j(%({"n": 12})), root_tagged: false)
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function length(), invalid type for value: 12, expected one of: ['string', 'array', 'object'], received: "number"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("values(s)", j(%({"s": "hello"})), root_tagged: false)
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function values(), invalid type for value: hello, expected one of: ['object'], received: "string"))

      # to_string() returns a string argument unchanged in jmespath.py, so a
      # tagged string stays tagged for sort_by's dynamic key check.
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort_by(val, &to_string(a))", j(%({"val": [{"a": "b"}, {"a": "a"}]})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort_by(), invalid type for value: {'a': 'b'}, expected one of: ['string', 'number'], received: "unknown"))
      Krikri::JMESPath.evaluate_json_query("sort_by(val, &to_string(a))[*].a", j(%({"val": [{"a": "b"}, {"a": "a"}]})), root_tagged: false).as_a.map(&.as_s).must_equal(["a", "b"])

      # keys() of vars data yields tagged key strings; literal/from_json dict
      # keys stay plain str and sort_by accepts them.
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("sort_by(keys(@), &@)", j(%({"b": 1, "a": 2})))
      end
      error.message.must_equal(%(JMESPathError in json_query filter plugin:\nIn function sort_by(), invalid type for value: b, expected one of: ['string', 'number'], received: "unknown"))
      Krikri::JMESPath.evaluate_json_query("sort_by(keys(@), &@)", j(%({"b": 1, "a": 2})), root_tagged: false).as_a.map(&.as_s).must_equal(["a", "b"])
    end

    it "words remaining function type errors like jmespath.py" do
      prefix = "JMESPathError in json_query filter plugin:\n"
      check = ->(expr : String, expected : String) do
        error = assert_raises(Krikri::JMESPath::QueryError) do
          Krikri::JMESPath.evaluate_json_query(expr, j(%({})))
        end
        (error.message || "").must_equal(prefix + expected)
      end
      check.call(%(abs(`"x"`)), %(In function abs(), invalid type for value: x, expected one of: ['number'], received: "string"))
      check.call(%(ceil(`"x"`)), %(In function ceil(), invalid type for value: x, expected one of: ['number'], received: "string"))
      check.call(%(floor(`"x"`)), %(In function floor(), invalid type for value: x, expected one of: ['number'], received: "string"))
      check.call(%(avg(`"x"`)), %(In function avg(), invalid type for value: x, expected one of: ['array-number'], received: "string"))
      check.call(%(avg(`["a"]`)), %(In function avg(), invalid type for value: a, expected one of: ['array-number'], received: "str"))
      check.call(%(sum(`"x"`)), %(In function sum(), invalid type for value: x, expected one of: ['array-number'], received: "string"))
      check.call(%(sum(`["a"]`)), %(In function sum(), invalid type for value: a, expected one of: ['array-number'], received: "str"))
      check.call(%(join(`1`, `["a"]`)), %(In function join(), invalid type for value: 1, expected one of: ['string'], received: "number"))
      check.call(%(join(`,`, `["a", 1]`)), %(In function join(), invalid type for value: 1, expected one of: ['array-string'], received: "int"))
      check.call(%(reverse(`{"a": 1}`)), %(In function reverse(), invalid type for value: {'a': 1}, expected one of: ['array', 'string'], received: "object"))
      check.call(%(starts_with(`"abc"`, `1`)), %(In function starts_with(), invalid type for value: 1, expected one of: ['string'], received: "number"))
      check.call(%(ends_with(`1`, `"a"`)), %(In function ends_with(), invalid type for value: 1, expected one of: ['string'], received: "number"))
      check.call(%(merge(`[1]`)), %(In function merge(), invalid type for value: [1], expected one of: ['object'], received: "array"))
      check.call(%(map(`1`, `[]`)), %(In function map(), invalid type for value: 1, expected one of: ['expref'], received: "number"))
      check.call(%(map(&a, `1`)), %(In function map(), invalid type for value: 1, expected one of: ['array'], received: "number"))
      check.call(%(sort_by(`[]`, a)), %(In function sort_by(), invalid type for value: None, expected one of: ['expref'], received: "null"))
      check.call(%(min_by(`[]`, a)), %(In function min_by(), invalid type for value: None, expected one of: ['expref'], received: "null"))
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query("merge(`{}`, `1`)", j(%({})))
      end
      error.message.must_equal(%(Error in jmespath.search in json_query filter plugin:\n'int' object is not iterable))
    end

    it "returns arrays unchanged from to_array and serializes like json.dumps" do
      arr = Krikri::JMESPath.evaluate("to_array(`[1, 2]`)", j(%({})))
      arr.as_a.map(&.as_i).must_equal([1, 2])
      Krikri::JMESPath.evaluate("to_array(`1`)", j(%({}))).as_a.map(&.as_i).must_equal([1])
      Krikri::JMESPath.evaluate("to_array(`null`)", j(%({}))).as_a.map(&.raw).must_equal([nil])
      # json.dumps uses compact separators and ensure_ascii=True.
      Krikri::JMESPath.evaluate(%(to_string(`["é"]`)), j(%({}))).as_s.must_equal(%(["\\u00e9"]))
      Krikri::JMESPath.evaluate(%(to_string(`{"a": 1, "b": true}`)), j(%({}))).as_s.must_equal(%({"a":1,"b":true}))
      Krikri::JMESPath.evaluate(%(to_string(`"é"`)), j(%({}))).as_s.must_equal("é")
    end

    it "keeps to_number's wide integer as an arbitrary-precision int" do
      result = Krikri::JMESPath.evaluate_json_query(%(to_number(`"123456789012345678901234567890"`)), j(%({})))
      Krikri.bigint_digits(result).must_equal("123456789012345678901234567890")
      Krikri::JMESPath.evaluate(%(type(`"123456789012345678901234567890"`)), j(%({}))).as_s.must_equal("string")
      Krikri::JMESPath.evaluate(%(type(to_number(`"123456789012345678901234567890"`))), j(%({}))).as_s.must_equal("number")
      Krikri::JMESPath.evaluate(%(to_number(`"-012"`)), j(%({}))).as_i.must_equal(-12)
    end

    it "accepts slices with omitted bounds and step like jmespath.py" do
      data = j(%({"foo": [1, 2, 3, 4, 5]}))
      Krikri::JMESPath.evaluate("foo[1:2:]", data).as_a.map(&.as_i).must_equal([2])
      Krikri::JMESPath.evaluate("foo[::]", data).as_a.map(&.as_i).must_equal([1, 2, 3, 4, 5])
      Krikri::JMESPath.evaluate("foo[::2]", data).as_a.map(&.as_i).must_equal([1, 3, 5])
    end

    it "handles empty avg and preserves sum's number type" do
      Krikri::JMESPath.evaluate("avg(`[]`)", j(%({}))).raw.must_be_nil
      Krikri::JMESPath.evaluate("sum(`[1.0, 2]`)", j(%({}))).as_f.must_equal(3.0)
    end

    it "uses Python equality for contains() and nested comparisons" do
      expect(truthy?(Krikri::JMESPath.evaluate("contains(`[true]`, `1`)", j(%({}))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("contains(`[false]`, `0`)", j(%({}))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("contains(`[[true]]`, `[1]`)", j(%({}))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("contains(`[{\"a\": true}]`, `{\"a\": 1}`)", j(%({}))).raw)).must_equal(true)
      expect(falsey?(Krikri::JMESPath.evaluate("contains(`[[true]]`, `[2]`)", j(%({}))).raw)).must_equal(true)
      expect(falsey?(Krikri::JMESPath.evaluate("`true` == `1`", j(%({}))).raw)).must_equal(true)
      expect(truthy?(Krikri::JMESPath.evaluate("`[true]` == `[1]`", j(%({}))).raw)).must_equal(true)
    end
  end

  it "raises JMESPath::Error on a syntactically invalid expression" do
    assert_raises(Krikri::JMESPath::Error) do
      Krikri::JMESPath.evaluate("foo..", j(%({"foo": 1})))
    end
  end

  it "raises JMESPath::Error (not a crash) on a non-integer index or slice number" do
    # jmespath.py tokenizes `1.5` as NUMBER DOT NUMBER, so the parse fails at
    # the dot with its own ParseError wording, not an ArgumentError.
    error = assert_raises(Krikri::JMESPath::QueryError) do
      Krikri::JMESPath.evaluate_json_query("foo[1.5]", j(%({"foo": [1, 2]})))
    end
    (error.message || "").must_equal(
      %(JMESPathError in json_query filter plugin:\nExpecting: rbracket, got: dot: Parse error at column 5, token "." (DOT), for expression:\n"foo[1.5]"\n      ^))
  end

  it "raises JMESPath::Error (not a crash) on a non-string function argument" do
    # jmespath.py raises JMESPathTypeError ("invalid type for value: 1,
    # expected one of: ['string']"); the old `as_s` here escaped as an
    # uncaught JSON::Any::TypeCastError.
    [%(starts_with(@, 'he')), %(ends_with(@, 'he')), %(join(',', `1`))].each do |expr|
      error = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query(expr, j(%(1)))
      end
      (error.message || "").must_include("JMESPathError in json_query filter plugin:")
      (error.message || "").must_include("invalid type for value:")
      (error.message || "").must_include("expected one of:")
    end
  end

  it "rejects a bare multi-select list after an expression, like jmespath.py" do
    # `foo[a, b]` is a parse error in jmespath.py; only `.` puts a
    # multi-select list after an expression (foo.[a, b]).
    assert_raises(Krikri::JMESPath::Error) do
      Krikri::JMESPath.evaluate("foo[a, b]", j(%({"a": 1, "b": 2})))
    end
  end
end

describe "json_query filter (FilterEngine / the Jinja engine)" do
  private def engine
    Krikri::VariableSubstitutor::FilterEngine.new
  end

  it "is registered in the hand-rolled FilterEngine" do
    data = JSON.parse(%([{"name": "nginx"}, {"name": "vim"}]))
    result = engine.apply(data, %(json_query('[*].name')))
    result.as_a.map(&.as_s).must_equal(["nginx", "vim"])
  end

  it "resolves a bare variable argument to the JMESPath expression (issue #1671)" do
    # Ansible/Jinja evaluates a filter's arguments before the filter runs, so
    # `json_query(query)` receives the text `query` holds. Treating the bare
    # name as the expression made the engine look up a field called `query`,
    # return null, and let a following `first` succeed where ansible fails
    # on the empty match (islander.alacritty's deb/yml URL tasks).
    vars = Hash(String, JSON::Any).new
    vars["query"] = JSON::Any.new("assets[?ends_with(name, `amd64.deb`)].browser_download_url")
    scoped_engine = Krikri::VariableSubstitutor::FilterEngine.new(vars)
    data = JSON.parse(%({"assets": [{"name": "alacritty.1.gz", "browser_download_url": "man"}, {"name": "alacritty_0.17.0_amd64.deb", "browser_download_url": "deb"}]}))

    scoped_engine.apply(data, %(json_query(query))).as_a.map(&.as_s).must_equal(["deb"])
  end

  it "is registered as a template filter too (the itigoag.packages shape)" do
    rendered = krikri_jinja_render(%({{ packages | json_query(query) }}), {
      "packages" => [{"name" => "htop", "state" => "present"}, {"name" => "curl", "state" => "absent"}],
      "query"    => "[?state == 'present'].name",
    })
    rendered.strip.must_equal(%(['htop']))
  end

  it "fails the template on an invalid expression, like Ansible" do
    assert_raises_message(Exception, /json_query/) do
      krikri_jinja_render(%({{ packages | json_query('..') }}), {"packages" => [1]})
    end
  end

  it "words an incomplete expression like jmespath.py (UF-004)" do
    err = assert_raises(Krikri::JMESPath::QueryError) do
      Krikri::JMESPath.evaluate_json_query("[", JSON.parse("{}"))
    end
    err.message.must_equal(%(JMESPathError in json_query filter plugin:\nInvalid jmespath expression: Incomplete expression:\n"["\n  ^))
    # A dot right-hand side reports EOF as a ParseError, not an incomplete
    # expression, matching jmespath.py's _parse_dot_rhs.
    dot = assert_raises(Krikri::JMESPath::QueryError) do
      Krikri::JMESPath.evaluate_json_query("foo.", JSON.parse("{}"))
    end
    dot.message.must_equal(%(JMESPathError in json_query filter plugin:\nExpecting: ['quoted_identifier', 'unquoted_identifier', 'lbracket', 'lbrace'], got: eof: Parse error at column 4, token "" (EOF), for expression:\n"foo."\n     ^))
    empty = assert_raises(Krikri::JMESPath::QueryError) do
      Krikri::JMESPath.evaluate_json_query("", JSON.parse("{}"))
    end
    empty.message.must_equal(%(JMESPathError in json_query filter plugin:\nInvalid JMESPath expression: cannot be empty.))
  end

  it "words lexer and parser failures like jmespath.py" do
    prefix = "JMESPathError in json_query filter plugin:\n"
    check = ->(expr : String, expected : String) do
      err = assert_raises(Krikri::JMESPath::QueryError) do
        Krikri::JMESPath.evaluate_json_query(expr, JSON.parse("{}"))
      end
      err.message.must_equal(prefix + expected)
    end
    check.call("foo..", %{Expecting: ['quoted_identifier', 'unquoted_identifier', 'lbracket', 'lbrace'], got: dot: Parse error at column 4, token "." (DOT), for expression:\n"foo.."\n     ^})
    check.call("foo)", %{Unexpected token: ): Parse error at column 3, token ")" (RPAREN), for expression:\n"foo)"\n    ^})
    check.call("1", %{invalid token: Parse error at column 0, token "1" (NUMBER), for expression:\n"1"\n ^})
    check.call("a b", %{Unexpected token: b: Parse error at column 2, token "b" (UNQUOTED_IDENTIFIER), for expression:\n"a b"\n   ^})
    check.call("foo[?]", %{invalid token: Parse error at column 5, token "]" (RBRACKET), for expression:\n"foo[?]"\n      ^})
    check.call("foo[1:2:3:4]", %{syntax error: Parse error at column 9, token ":" (COLON), for expression:\n"foo[1:2:3:4]"\n          ^})
    check.call("=", %{Bad jmespath expression: Unknown token '=':\n=\n^})
    check.call("\"unterminated", %{Bad jmespath expression: Unclosed " delimiter:\n"unterminated\n^})
  end

  it "attributes a failing json_query to community.general" do
    err = assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      engine.apply(JSON.parse(%({"a": 1})), %(json_query('[')))
    end
    (err.message || "").must_include("The filter plugin 'community.general.json_query' failed: JMESPathError in json_query filter plugin:")
  end
end
