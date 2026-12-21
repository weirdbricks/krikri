require "../minitest_helper"

# postgresql_db must reject an invalid `state` at argument-validation
# time, BEFORE any connection attempt - matching Ansible's argument_spec
# (verified against ansible-core 2.21.6 + community.postgresql 4.2.0:
# Ansible reports "value of state must be one of: absent, dump, present,
# rename, restore, got: ..." against a server that isn't even reachable,
# while this plugin used to connect first and fail on the unreachable server).
# No PostgreSQL server is needed or wanted here: the point is precisely
# that these failures happen without one.
describe "postgresql_db invalid-state validation order" do
  it "rejects an invalid state without attempting any connection" do
    result = PluginSpecHelper.run("postgresql_db", {
      "name"       => "krikri_db",
      "state"      => "krikri_state",
      "login_host" => "127.0.0.1",
      "login_port" => "13399",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "value of state must be one of: absent, dump, present, rename, restore, got: krikri_state")
  end

  it "still defaults state to present (no state given fails on connection, not args)" do
    result = PluginSpecHelper.run("postgresql_db", {
      "name"       => "krikri_db",
      "login_host" => "127.0.0.1",
      "login_port" => "13399",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("value of state")
  end
end
