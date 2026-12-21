require "../minitest_helper"
require "../../src/krikri/plugin_helpers/postgresql_role_flags"

describe Krikri::PluginHelpers::PostgresqlRoleFlags do
  describe ".parse" do
    it "parses positive flags as true" do
      Krikri::PluginHelpers::PostgresqlRoleFlags.parse("LOGIN,CREATEDB")
        .must_equal({"LOGIN" => true, "CREATEDB" => true})
    end

    it "parses NO-prefixed flags as false" do
      Krikri::PluginHelpers::PostgresqlRoleFlags.parse("NOSUPERUSER,NOLOGIN")
        .must_equal({"SUPERUSER" => false, "LOGIN" => false})
    end

    it "is case-insensitive" do
      Krikri::PluginHelpers::PostgresqlRoleFlags.parse("login,nocreatedb")
        .must_equal({"LOGIN" => true, "CREATEDB" => false})
    end

    it "raises real's InvalidFlagsError wording for an unknown flag" do
      ex = assert_raises(Krikri::PluginHelpers::PostgresqlRoleFlags::InvalidFlagsError) do
        Krikri::PluginHelpers::PostgresqlRoleFlags.parse("nooqsd")
      end
      ex.message.must_equal("Invalid role_attr_flags specified: NOOQSD")
      ex.flags.must_equal(["NOOQSD"])
    end

    it "reports every unknown flag once, in frozenset order" do
      ex = assert_raises(Krikri::PluginHelpers::PostgresqlRoleFlags::InvalidFlagsError) do
        Krikri::PluginHelpers::PostgresqlRoleFlags.parse("login,bogus,alsono,CREATEDB")
      end
      ex.message.must_equal("Invalid role_attr_flags specified: ALSONO BOGUS")
      ex.flags.must_equal(["ALSONO", "BOGUS"])
    end

    it "rejects a flag token with spaces (real does not trim split members)" do
      ex = assert_raises(Krikri::PluginHelpers::PostgresqlRoleFlags::InvalidFlagsError) do
        Krikri::PluginHelpers::PostgresqlRoleFlags.parse("LOGIN, CREATEDB")
      end
      ex.flags.must_equal([" CREATEDB"])
    end
  end

  describe ".to_sql" do
    it "renders a flags hash in Python frozenset order" do
      Krikri::PluginHelpers::PostgresqlRoleFlags.to_sql({"LOGIN" => true, "SUPERUSER" => false})
        .must_equal("NOSUPERUSER LOGIN")
    end

    it "orders all seven flags like PYTHONHASHSEED=0 frozenset" do
      flags = {
        "SUPERUSER"   => true,
        "CREATEROLE"  => true,
        "CREATEDB"    => true,
        "INHERIT"     => true,
        "LOGIN"       => true,
        "REPLICATION" => true,
        "BYPASSRLS"   => true,
      }
      Krikri::PluginHelpers::PostgresqlRoleFlags.to_sql(flags)
        .must_equal("SUPERUSER REPLICATION BYPASSRLS LOGIN CREATEDB CREATEROLE INHERIT")
    end
  end

  describe ".column_for" do
    it "maps every known flag to a real pg_roles column" do
      Krikri::PluginHelpers::PostgresqlRoleFlags::FLAGS.each do |flag|
        expect(str_starts_with?(Krikri::PluginHelpers::PostgresqlRoleFlags.column_for(flag), "rol")).must_equal(true)
      end
    end

    it "raises for an unknown flag" do
      assert_raises_message(Exception, /unknown role attribute flag/) do
        Krikri::PluginHelpers::PostgresqlRoleFlags.column_for("NOTAREALFLAG")
      end
    end
  end
end
