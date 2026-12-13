require "../minitest_helper"

# postgresql_privs argument validation must reproduce Ansible's own
# pre-connection order and wording: schema/type compatibility first, then
# objs, then privs (community.postgresql's main(), live-verified against
# ansible-core 2.21.6 + community.postgresql 4.2.0). The reported case
# (#1750) had `type: database` with a `schema:` and no `privs:`, where
# Ansible fails on the schema while this plugin used to fail on privs.
#
# No PostgreSQL server is needed or wanted here: the login port points at
# nothing, so every case stops at either the argument check under test or,
# for a privs: valid by Ansible's pre-connection checks (#2169), the
# connection failure that real reports first.
private def privs_validation_msg(params : Hash(String, String)) : String
  result = PluginSpecHelper.run("postgresql_privs", {
    "login_host" => "127.0.0.1",
    "login_port" => "13399",
  }.merge(params))

  result["failed"].as_bool.must_equal(true)
  result["changed"].as_bool.must_equal(false)
  result["msg"].as_s
end

describe "postgresql_privs argument validation" do
  it "rejects schema for a type without one, before complaining about privs" do
    privs_validation_msg({
      "login_db" => "butfki",
      "objs"     => "kpgdb",
      "roles"    => "kpguser",
      "schema"   => "zlolmi",
      "type"     => "database",
    }).must_equal(%(Argument "schema" is not allowed for type "database".))
  end

  it "requires privs with Ansible's own wording for schema-bearing types" do
    privs_validation_msg({
      "login_db" => "postgres",
      "objs"     => "sometable",
      "roles"    => "kpguser",
      "type"     => "table",
    }).must_equal(%(Argument "privs" is required for type "table".))
  end

  it "rejects privs for type group with Ansible's own wording" do
    privs_validation_msg({
      "login_db" => "postgres",
      "objs"     => "somegroup",
      "roles"    => "kpguser",
      "privs"    => "SELECT",
      "type"     => "group",
    }).must_equal(%(Argument "privs" is not allowed for type "group".))
  end

  it "rejects ALL_IN_SCHEMA for a type it cannot expand, with Ansible's own wording" do
    privs_validation_msg({
      "login_db" => "postgres",
      "objs"     => "ALL_IN_SCHEMA",
      "roles"    => "kpguser",
      "privs"    => "ALL",
      "type"     => "database",
    }).must_equal(
      %(Argument "objs": ALL_IN_SCHEMA can be used only for type: table, sequence, function or procedure, database was passed.))
  end

  it "requires objs with Ansible's own wording" do
    privs_validation_msg({
      "login_db" => "postgres",
      "roles"    => "kpguser",
      "privs"    => "USAGE",
      "type"     => "schema",
    }).must_equal(%(Argument "objs" is required for type "schema".))
  end

  it "treats an empty privs string as not provided" do
    privs_validation_msg({
      "login_db" => "postgres",
      "objs"     => "sometable",
      "roles"    => "kpguser",
      "privs"    => "",
      "type"     => "table",
    }).must_equal(%(Argument "privs" is required for type "table".))
  end

  it "treats an empty schema string as not provided" do
    privs_validation_msg({
      "login_db" => "postgres",
      "objs"     => "kpgdb",
      "roles"    => "kpguser",
      "schema"   => "",
      "type"     => "database",
    }).must_equal(%(Argument "privs" is required for type "database".))
  end

  # Issue #2169: real connects - and only then looks at privs - so a
  # bogus privilege name (here the generator's chaos typo `dfrbzt`) on an
  # unreachable server reports the connection failure. A target_roles:
  # outside default_privs must not fail either: real only warns about it
  # after connecting.
  it "reports the connection failure before rejecting a bogus privilege name" do
    msg = privs_validation_msg({
      "login_db"     => "postgres",
      "objs"         => "kpgdb",
      "privs"        => "dfrbzt",
      "roles"        => "kpguser",
      "target_roles" => "efbngg",
      "type"         => "database",
    })

    msg.starts_with?("unable to connect to database: ").must_equal(true)
  end
end

describe "postgresql_privs required arguments and trust_input" do
  it "reports missing login_db and roles together, sorted" do
    privs_validation_msg({
      "privs" => "SELECT",
      "type"  => "table",
      "objs"  => "sometable",
    }).must_equal(%(missing required arguments: login_db, roles))
  end

  it "reports a missing required argument before a bogus type" do
    privs_validation_msg({
      "type"  => "bogus",
      "roles" => "someuser",
      "privs" => "SELECT",
      "objs"  => "sometable",
    }).must_equal(%(missing required arguments: login_db))
  end

  it "rejects dangerous roles text when trust_input is false, before connecting" do
    privs_validation_msg({
      "login_db"    => "postgres",
      "privs"       => "SELECT",
      "type"        => "table",
      "objs"        => "sometable",
      "roles"       => "alice; DROP TABLE sometable",
      "trust_input" => "false",
    }).must_equal(%(Passed input 'alice; DROP TABLE sometable' is potentially dangerous))
  end
end
