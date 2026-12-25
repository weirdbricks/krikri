require "../minitest_helper"
require "big"
require "../support/jinja_render_helper"
require "../../src/krikri/py_random"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/variable_substitutor/expression_evaluator"

# Regression specs for the two filters found missing in a real-host
# benchmark round (lean_delivery.jenkins_slave's `65534 | random(seed=
# inventory_hostname)` password generation and nephelaiio.packetbeat's
# `hosts | map('map_format', '%s:' + port) | list` output-host building).
private def s(value : String) : JSON::Any
  JSON::Any.new(value)
end

private def jinja_render(tpl : String, vars = nil) : String
  krikri_jinja_render(tpl, vars)
rescue e
  "ERR: #{e.message}"
end

describe Krikri::PyRandom do
  # Pinned against real CPython 3.13.5's random.Random (randrange goes
  # through _randbelow_with_getrandbits, identical across Python versions;
  # choice is the 3.11+ seq[_randbelow(len)] form) - these pin BIT-EXACT
  # parity with ansible-playbook, not merely internal determinism.
  it "reproduces CPython's randrange for string seeds" do
    Krikri::PyRandom.new("host1").randrange(65534).must_equal(31863)
    Krikri::PyRandom.new("host2").randrange(65534).must_equal(58734)
  end

  it "reproduces CPython's randrange for integer seeds" do
    Krikri::PyRandom.new(12345).randrange(65534).must_equal(27303)
  end

  it "reproduces CPython's choice for a string seed" do
    hosts = ["es1.example.com", "es2.example.com", "es3.example.com"]
    Krikri::PyRandom.new("host1").choice(hosts).must_equal("es2.example.com")
  end

  it "reproduces CPython's arbitrary-precision getrandbits and randbelow" do
    Krikri::PyRandom.new(1).getrandbits_big(74).to_s.must_equal("16003827070037846766069")
    Krikri::PyRandom.new(1).randbelow_big(BigInt.new("9999999999999999999999")).to_s
      .must_equal("1194680775655620165168")
  end

  it "seeds negative and wide integer seeds like CPython" do
    Krikri::PyRandom.new(-5).randbelow(1000).must_equal(637)
    Krikri::PyRandom.new(BigInt.new("9999999999999999999999")).randbelow(1000).must_equal(58)
  end
end

describe "Krikri::VariableSubstitutor::FilterEngine (py_random_filter_test.cr)" do
  private def engine
    Krikri::VariableSubstitutor::FilterEngine.new
  end

  private def scoped
    Krikri::VariableSubstitutor::FilterEngine.new({
      "inventory_hostname" => JSON::Any.new("host1"),
    } of String => JSON::Any)
  end

  describe "random" do
    it "is a known filter name (the when: pre-pass must resolve it)" do
      Krikri::VariableSubstitutor::FilterEngine.known_filter_name?("random").must_equal(true)
    end

    it "matches Ansible for 65534 | random(seed=inventory_hostname)" do
      # lean_delivery.jenkins_slave's own password-generation idiom - the
      # seed is a VARIABLE reference (unquoted kwarg), not a literal.
      scoped.apply(JSON::Any.new(65534_i64), "random(seed=inventory_hostname)").as_i.must_equal(31863)
    end

    it "matches Ansible for a quoted string seed" do
      engine.apply(JSON::Any.new(65534_i64), "random(seed='host1')").as_i.must_equal(31863)
    end

    it "is deterministic per seed (same seed twice -> same result)" do
      first = scoped.apply(JSON::Any.new(65534_i64), "random(seed=inventory_hostname)").as_i
      second = scoped.apply(JSON::Any.new(65534_i64), "random(seed=inventory_hostname)").as_i
      first.must_equal(second)
    end

    it "gives different results for different seeds" do
      a = engine.apply(JSON::Any.new(65534_i64), "random(seed='host1')").as_i
      b = engine.apply(JSON::Any.new(65534_i64), "random(seed='host2')").as_i
      a.wont_equal(b)
    end

    it "returns an in-range int without a seed" do
      result = engine.apply(JSON::Any.new(65534_i64), "random").as_i
      expect(result >= 0).must_equal(true)
      expect(result < 65534).must_equal(true)
    end

    it "picks a list element deterministically per seed" do
      hosts = JSON::Any.new(["es1.example.com", "es2.example.com", "es3.example.com"].map { |host| JSON::Any.new(host) })
      first = engine.apply(hosts, "random(seed='host1')").as_s
      first.must_equal("es2.example.com")
      engine.apply(hosts, "random(seed='host1')").as_s.must_equal(first)
    end

    it "picks an unseeded list element from the list itself" do
      hosts = JSON::Any.new(["es1.example.com", "es2.example.com", "es3.example.com"].map { |host| JSON::Any.new(host) })
      picked = engine.apply(hosts, "random").as_s
      ["es1.example.com", "es2.example.com", "es3.example.com"].must_include(picked)
    end

    it "fails an empty sequence with ansible's filter-plugin wording" do
      ex = assert_raises(KrikriJinja::TemplateError) do
        engine.apply(JSON::Any.new([] of JSON::Any), "random(seed='host1')")
      end
      ex.message.to_s.must_include("The filter plugin 'ansible.builtin.random' failed: Cannot choose from an empty sequence")
    end
  end

  describe "map_format" do
    it "is a known filter name (the when: pre-pass must resolve it)" do
      Krikri::VariableSubstitutor::FilterEngine.known_filter_name?("map_format").must_equal(true)
    end

    it "substitutes %s with the value" do
      engine.apply(s("host1"), %(map_format('%s:9200'))).as_s.must_equal("host1:9200")
    end

    it "substitutes every %s occurrence with the value" do
      engine.apply(s("hello"), %(map_format('%s - %s'))).as_s.must_equal("hello - hello")
    end

    it "honors Python's %% escape" do
      engine.apply(s("x"), %(map_format('100%% %s'))).as_s.must_equal("100% x")
    end

    it "works through map() the way the packetbeat role calls it" do
      hosts = JSON::Any.new(["es1", "es2"].map { |host| JSON::Any.new(host) })
      result = engine.apply_chain(hosts, %(map('map_format', '%s:9200') | list))
      result.as_a.map(&.as_s).must_equal(["es1:9200", "es2:9200"])
    end

    it "stringifies a dict item (the real plugin's % operator on a non-mapping value)" do
      # The real plugin does `pattern % tuple([value] * count)` - a dict
      # item is NOT a mapping lookup, it is one str()'d value. krikri's
      # str() convention for containers is JSON repr (FilterEngine#as_string).
      item = JSON::Any.new({"host" => s("es1")} of String => JSON::Any)
      engine.apply(item, %(map_format('%s='))).as_s.must_equal(%({"host":"es1"}=))
      # and a %{key}-placeholder pattern has no %s to substitute: the real
      # plugin returns the pattern unchanged (empty tuple % - format).
      engine.apply(item, %(map_format('%{host}=%{port}'))).as_s.must_equal("%{host}=%{port}")
    end

    it "applies the dict/dict form per key, defaulting missing patterns to %s" do
      value = JSON::Any.new({
        "a" => s("x"),
        "b" => s("y"),
      } of String => JSON::Any)
      result = engine.apply(value, "map_format({'a': '%s!'})")
      result.as_h["a"].as_s.must_equal("x!")
      result.as_h["b"].as_s.must_equal("y")
    end

    it "leaves the value unchanged with no pattern argument" do
      engine.apply(s("host1"), "map_format").as_s.must_equal("host1")
    end
  end

  describe "Jinja engine side (.j2 templates / {% %} blocks)" do
    it "random with a seed matches Ansible through a pure Jinja engine render" do
      jinja_render("{{ 65534 | random(seed='host1') }}").must_equal("31863")
      jinja_render("{{ n | random(seed=host) }}", {"n" => 65534, "host" => "host1"}).must_equal("31863")
    end

    it "random picks a list element deterministically per seed" do
      hosts = ["es1.example.com", "es2.example.com", "es3.example.com"]
      first = jinja_render("{{ hosts | random(seed='host1') }}", {"hosts" => hosts})
      first.must_equal("es2.example.com")
      jinja_render("{{ hosts | random(seed='host1') }}", {"hosts" => hosts}).must_equal(first)
    end

    it "map_format reaches the Jinja engine env via the role's map('map_format', ...) shape" do
      jinja_render(
        "{{ hosts | map('map_format', '%s:9200') | join(',') }}",
        {"hosts" => ["es1", "es2"]}
      ).must_equal("es1:9200,es2:9200")
    end
  end
end
