require "../minitest_helper"
require "yaml"
require "json"
require "big"
require "../../src/krikri/yaml_bigint"

# PyYAML resolves an unquoted YAML integer scalar into a Python int -
# arbitrary precision, so a literal wider than 64 bits keeps every digit
# and prints back exactly as written (`is integer` true). Crystal's core
# schema resolves through Int64 and falls through to Float64 on overflow
# (digits silently rounded away), and leaves wide hex/octal literals as
# plain strings. krikri resolves these literals to Krikri's bigint
# sentinel string instead (see src/krikri/yaml_bigint.cr) so the digits
# survive the whole pipeline the way Ansible's Python ints do.

describe "YAML unquoted wide-integer scalar resolution (yaml_bigint_literal_test.cr)" do
  it "resolves a decimal literal wider than Int64 to the bigint sentinel" do
    doc = YAML.parse("n: 123456789012345678901234567890")
    doc["n"].raw.must_equal(Krikri.bigint_sentinel("123456789012345678901234567890"))
  end

  it "resolves a negative literal wider than Int64 to a signed sentinel" do
    doc = YAML.parse("n: -123456789012345678901234567890")
    doc["n"].raw.must_equal(Krikri.bigint_sentinel("-123456789012345678901234567890"))
  end

  it "resolves an underscored literal wider than Int64 to a bare-digits sentinel" do
    doc = YAML.parse("n: 1_000_000_000_000_000_000_000")
    doc["n"].raw.must_equal(Krikri.bigint_sentinel("1000000000000000000000"))
  end

  it "resolves a hex literal wider than Int64 to its decimal sentinel" do
    doc = YAML.parse("n: 0x1234567890abcdef1234")
    expected = BigInt.new("1234567890abcdef1234", 16).to_s
    doc["n"].raw.must_equal(Krikri.bigint_sentinel(expected))
  end

  it "keeps the sign of a negative hex literal wider than Int64" do
    doc = YAML.parse("n: -0x1234567890abcdef1234")
    expected = (-BigInt.new("1234567890abcdef1234", 16)).to_s
    doc["n"].raw.must_equal(Krikri.bigint_sentinel(expected))
  end

  it "keeps an Int64-fitting literal a real Int64" do
    doc = YAML.parse("n: 9007199254740993")
    doc["n"].raw.must_equal(9007199254740993_i64)
  end

  it "keeps a quoted wide literal a plain string" do
    doc = YAML.parse(%(n: "123456789012345678901234567890"))
    doc["n"].raw.must_equal("123456789012345678901234567890")
  end

  it "carries the sentinel intact through the yaml_value_to_json round trip" do
    doc = YAML.parse("n: 123456789012345678901234567890")
    JSON.parse(doc["n"].to_json).as_s.must_equal(Krikri.bigint_sentinel("123456789012345678901234567890"))
  end
end

# PyYAML's float resolver spells infinity/NaN only in dotted form, so a bare
# signed spelling (`+inf`) is the plain STRING ansible sees and prints (issue
# #2328: verdaccio's `max_users: +inf` role default). Crystal's strtod-backed
# `to_f?` accepts it without a dot, which resolved it to a non-finite float
# whose JSON serialization killed the whole gather.
describe "YAML infinity/NaN scalar resolution (yaml_bigint_literal_test.cr)" do
  it "keeps a bare plus-signed inf the plain string ansible reads" do
    YAML.parse("n: +inf")["n"].raw.must_equal("+inf")
  end

  it "keeps a bare minus-signed inf the plain string ansible reads" do
    YAML.parse("n: -inf")["n"].raw.must_equal("-inf")
  end

  it "keeps an undotted Infinity spelling a plain string" do
    YAML.parse("n: Infinity")["n"].raw.must_equal("Infinity")
  end

  it "keeps an overflowing exponent a plain string like PyYAML" do
    YAML.parse("n: 1e400")["n"].raw.must_equal("1e400")
  end

  it "leaves the dotted +.inf spelling a positive infinity" do
    YAML.parse("n: +.inf")["n"].raw.as(Float64).must_equal(Float64::INFINITY)
  end

  it "leaves the dotted -.inf spelling a negative infinity" do
    YAML.parse("n: -.inf")["n"].raw.as(Float64).must_equal(-Float64::INFINITY)
  end

  it "leaves the dotted .nan spelling a NaN" do
    YAML.parse("n: .nan")["n"].raw.as(Float64).nan?.must_equal(true)
  end

  it "keeps an ordinary signed float a float" do
    YAML.parse("n: -1.5")["n"].raw.must_equal(-1.5)
  end
end

# PyYAML's float resolver's exponential form requires a dot in the mantissa
# AND a signed exponent, so `1e15`, `1e-5` and `1.5e3` are strings to ansible
# and only `1.5e+3` - a dotted mantissa with a signed exponent - is a float
# (issue #2856). Crystal's strtod accepts every one of them.
describe "YAML unsigned-exponent scalar resolution (yaml_bigint_literal_test.cr)" do
  it "keeps an undotted exponent a plain string" do
    YAML.parse("n: 1e15")["n"].raw.must_equal("1e15")
  end

  it "keeps an undotted negative exponent a plain string" do
    YAML.parse("n: 1e-5")["n"].raw.must_equal("1e-5")
  end

  it "keeps a dotted mantissa with an unsigned exponent a plain string" do
    YAML.parse("n: 1.5e3")["n"].raw.must_equal("1.5e3")
  end

  it "leaves a dotted mantissa with a signed exponent a float" do
    YAML.parse("n: 1.5e+3")["n"].raw.must_equal(1500.0)
  end
end
