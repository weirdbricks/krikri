require "../minitest_helper"

# mysql_db.py's pre-connect gates (issue #2543): after the empty-name
# exit, the login_port range check, the ignore_tables empty-element
# walk, the chdir, the multiple-import gate and the state/target +
# `all` gates all fail BEFORE mysql_connect - no server is contacted
# and no connector warning rides them. The plugin used to invent its
# own "target is required when state is dump or import" wording, let
# `name: all` with state=present create a database literally named
# all, silently dropped an empty ignore_tables element, and never
# stripped database names the way mysql_db.py:658 does.
describe "mysql_db pre-connect gates" do
  it "refuses dump without a target with real's wording" do
    result = PluginSpecHelper.run("mysql_db", {
      "name"  => "foo",
      "state" => "dump",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("with state=dump target is required")
    result["warnings"]?.must_be_nil
  end

  it "refuses import without a target with real's wording" do
    result = PluginSpecHelper.run("mysql_db", {
      "name"  => "foo",
      "state" => "import",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("with state=import target is required")
  end

  it "refuses name: all outside dump/import" do
    result = PluginSpecHelper.run("mysql_db", {
      "name"  => "all",
      "state" => "present",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "name is not allowed to equal 'all' unless state equals import, or dump.")
  end

  it "refuses an exactly-empty ignore_tables element before connecting" do
    result = PluginSpecHelper.run("mysql_db", {
      "name"          => "foo",
      "state"         => "present",
      "ignore_tables" => "",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Name of ignored table cannot be empty")
  end

  it "strips database names and splits the comma-joined wire" do
    # A fake server records the walk: `" existsdb "` (from the wire
    # " existsdb ,missingdb") must match the stored name, so only the
    # missing one is created - and reported under its stripped name.
    server = FakeMySqlServer.new(databases: ["existsdb"])
    begin
      result = PluginSpecHelper.run("mysql_db", {
        "login_host" => "127.0.0.1",
        "login_port" => server.port.to_s,
        "name"       => " existsdb ,missingdb",
        "state"      => "present",
      })
      server.wait
      result["failed"]?.try(&.as_bool).must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["db"].as_s.must_equal("existsdb missingdb")
      result["db_list"].as_a.map(&.as_s).must_equal(["existsdb", "missingdb"])
      server.queries.must_equal(["SELECT VERSION()", "SHOW DATABASES", "CREATE DATABASE `missingdb`"])
    ensure
      server.close
    end
  end
end
