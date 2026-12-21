require "../minitest_helper"
require "../../src/krikri/plugin_helpers/postgresql_errors"

describe Krikri::PluginHelpers::PostgresqlErrors do
  private def make_error(fields : Array({Symbol, String, UInt8})) : PQ::PQError
    PQ::PQError.new(fields.map do |name, message, code|
      PQ::Frame::ErrorResponse::Field.new(name, message, code)
    end)
  end

  it "orders LINE/caret before HINT like libpq" do
    error = make_error([
      {:message, "UNENCRYPTED PASSWORD is no longer supported", 'M'.ord.to_u8},
      {:hint, "Remove UNENCRYPTED to store the password in encrypted form instead.", 'H'.ord.to_u8},
      {:position, "32", 'P'.ord.to_u8},
    ])
    query = %(CREATE USER "audit_unenc" WITH UNENCRYPTED PASSWORD 'secret' )
    text = Krikri::PluginHelpers::PostgresqlErrors.format(error, query)
    text.must_equal(
      "UNENCRYPTED PASSWORD is no longer supported\n" \
      "LINE 1: CREATE USER \"audit_unenc\" WITH UNENCRYPTED PASSWORD 'secret'...\n" \
      "                                       ^\n" \
      "HINT:  Remove UNENCRYPTED to store the password in encrypted form instead.\n")
  end

  it "clips a long query line to a 60-character window from the start" do
    error = make_error([
      {:message, "syntax error", 'M'.ord.to_u8},
      {:position, "38", 'P'.ord.to_u8},
    ])
    query = "SELECT " + (["1"] * 10).join(", ") + ", no_such_col_xyz, " + (["2"] * 30).join(", ")
    text = Krikri::PluginHelpers::PostgresqlErrors.format(error, query)
    lines = text.split('\n')
    lines[1].must_equal("LINE 1: SELECT 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, no_such_col_xyz, 2, 2, ...")
    lines[2].must_equal(" " * (8 + 37) + "^")
  end

  it "keeps DETAIL after the primary message" do
    error = make_error([
      {:message, "role \"x\" cannot be dropped", 'M'.ord.to_u8},
      {:detail, "owner of database y", 'D'.ord.to_u8},
    ])
    Krikri::PluginHelpers::PostgresqlErrors.format(error).must_equal(
      "role \"x\" cannot be dropped\nDETAIL:  owner of database y\n")
  end
end
