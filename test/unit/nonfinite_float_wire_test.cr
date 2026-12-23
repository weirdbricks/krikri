require "../minitest_helper"
require "../../src/krikri/param_sentinels"

describe "non-finite float native wire encoding" do
  it "round-trips Infinity, negative Infinity and NaN inside containers" do
    value = JSON::Any.new({
      "pos"  => JSON::Any.new(Float64::INFINITY),
      "neg"  => JSON::Any.new(-Float64::INFINITY),
      "nan"  => JSON::Any.new(Float64::NAN),
      "list" => JSON::Any.new([JSON::Any.new(Float64::INFINITY), JSON::Any.new(2.0)]),
    })
    encoded = Krikri.encode_native_wire_json(value)
    encoded.must_include(Krikri::NONFINITE_FLOAT_PREFIX)

    decoded = Krikri.decode_native_wire_json(encoded)
    decoded["pos"].as_f.infinite?.must_equal(1)
    decoded["neg"].as_f.infinite?.must_equal(-1)
    decoded["nan"].as_f.nan?.must_equal(true)
    decoded["list"].as_a[0].as_f.infinite?.must_equal(1)
    decoded["list"].as_a[1].as_f.must_equal(2.0)
  end

  it "serializes a plugin config whose vars hold a non-finite float" do
    config = {
      "host"   => {"name" => "localhost"},
      "params" => {"gather_subset" => "all"},
      "vars"   => {"sinopia_max_users" => JSON::Any.new(Float64::INFINITY)},
    }
    json = Krikri.plugin_config_json(config)
    json.must_include(Krikri::NONFINITE_FLOAT_PREFIX)

    decoded = Krikri.decode_native_wire_json(json)
    decoded["vars"]["sinopia_max_users"].as_f.infinite?.must_equal(1)
    decoded["params"]["gather_subset"].as_s.must_equal("all")
  end
end
