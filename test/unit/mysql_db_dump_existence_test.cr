require "../minitest_helper"
require "json"

# mysql_db dump/import's database-existence handling (issue #1983): real's
# mysql_db.py runs db_exists() per requested database right after the
# connect every state shares (issue #1976), and its state branches consume
# the split:
# - dump refuses a missing database with
#     Cannot dump database(s) '<names>' - not found
#   BEFORE its check-mode exit - even --check refuses, and no mysqldump
#   ever runs.
# - import creates every missing database first, on the same connection,
#   with the module's own encoding/collation params, and reports the
#   statements in the import result's executed_commands.
# - the dump/import check-mode exit is exit_json(changed=True, db=...,
#   db_list=...) - no msg key at all.
# The fake MySQL server answers the whole statement sequence, and a PATH
# shim records (and satisfies) the mysqldump/mysql CLI invocations, so
# every assertion here runs without a real server.
describe "mysql_db dump/import database-existence handling" do
  exclusive!

  def self.with_shim(& : String, FakeMySqlServer, String ->)
    dir = PluginSpecHelper.tmp_path("dump-existence-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    shim_dir = File.join(dir, "bin")
    Dir.mkdir(shim_dir)
    capture_dir = File.join(dir, "capture")
    Dir.mkdir(capture_dir)

    shim_body = <<-'SH'
      #!/bin/bash
      printf '%s\n' "$@" >> "$CAPTURE_DIR/argv"
      echo "SHIM-OK"
      exit 0
      SH
    %w[mysqldump mysql].each do |name|
      path = File.join(shim_dir, name)
      File.write(path, shim_body)
      File.chmod(path, 0o755)
    end

    server = FakeMySqlServer.new(databases: ["existingdb"])
    PluginSpecHelper::ENV_MUTEX.synchronize do
      old_path = ENV["PATH"]?
      old_capture = ENV["CAPTURE_DIR"]?
      ENV["CAPTURE_DIR"] = capture_dir
      ENV["PATH"] = "#{shim_dir}:#{old_path}"
      begin
        yield capture_dir, server, dir
      ensure
        server.close
        old_path ? (ENV["PATH"] = old_path) : (ENV.delete("PATH"))
        old_capture ? (ENV["CAPTURE_DIR"] = old_capture) : (ENV.delete("CAPTURE_DIR"))
      end
    end
    FileUtils.rm_rf(dir)
  end

  # The raw plugin wire omits `failed` when false (the controller
  # backfills it), so success is "the key is absent or false".
  def self.assert_success(result : JSON::Any)
    (result["failed"]?.try(&.as_bool) || false).must_equal(false)
  end

  def self.run_db(server : FakeMySqlServer, params : Hash(String, String)) : JSON::Any
    PluginSpecHelper.run("mysql_db", {
      "login_host" => "127.0.0.1",
      "login_port" => server.port.to_s,
      "name"       => "missingdb",
      "state"      => "dump",
      "target"     => File.tempname("krikri-1983"),
    }.merge(params))
  end

  it "dump of a missing database fails with real's wording and runs no CLI" do
    self.class.with_shim do |capture_dir, server, _dir|
      result = self.class.run_db(server, {"state" => "dump"})
      server.wait
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Cannot dump database(s) 'missingdb' - not found")
      # The walk reached the server through the shared connection.
      server.queries.must_equal(["SELECT VERSION()", "SHOW DATABASES"])
      # The refusal precedes the mysqldump invocation (real fails before
      # its check-mode exit, hence before db_dump).
      File.exists?(File.join(capture_dir, "argv")).must_equal(false)
    end
  end

  it "check-mode dump of a missing database refuses with the same wording" do
    self.class.with_shim do |_capture_dir, server, _dir|
      result = self.class.run_db(server, {"state" => "dump", "_ansible_check_mode" => "true"})
      server.wait
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Cannot dump database(s) 'missingdb' - not found")
    end
  end

  it "import of a missing database creates it first and reports the CREATE" do
    self.class.with_shim do |capture_dir, server, dir|
      target = File.join(dir, "dump.sql")
      File.write(target, "CREATE TABLE t (id int);")
      result = self.class.run_db(server, {"state" => "import", "target" => target})
      server.wait
      self.class.assert_success(result)
      result["changed"].as_bool.must_equal(true)
      # The create rides the same connection, right after the walk, and
      # is reported in the import result's executed_commands.
      server.queries.must_equal([
        "SELECT VERSION()", "SHOW DATABASES", "CREATE DATABASE `missingdb`",
      ])
      result["executed_commands"].as_a.map(&.as_s).must_equal(["CREATE DATABASE `missingdb`"])
      # The import CLI ran (its argv capture exists).
      File.exists?(File.join(capture_dir, "argv")).must_equal(true)
    end
  end

  it "check-mode import of a missing database exits changed without creating" do
    # Real's import check-mode exit precedes db_create, so no CREATE
    # reaches the server and the CLI never runs.
    self.class.with_shim do |_capture_dir, server, _dir|
      result = self.class.run_db(server, {"state" => "import", "_ansible_check_mode" => "true"})
      server.wait
      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      # exit_json(changed=True, db=..., db_list=...) - no msg key.
      result.as_h.keys.reject { |key| key.starts_with?("_ansible_") }.must_equal([
        "changed", "db", "db_list", "failed",
      ])
      result["db"].as_s.must_equal("missingdb")
      result["db_list"].as_a.map(&.as_s).must_equal(["missingdb"])
      server.queries.must_equal(["SELECT VERSION()", "SHOW DATABASES"])
    end
  end

  it "dump of an existing database keeps the CLI path" do
    self.class.with_shim do |capture_dir, server, _dir|
      result = self.class.run_db(server, {"state" => "dump", "name" => "existingdb"})
      server.wait
      self.class.assert_success(result)
      result["changed"].as_bool.must_equal(true)
      File.exists?(File.join(capture_dir, "argv")).must_equal(true)
    end
  end

  it "name: all skips the existence walk entirely" do
    self.class.with_shim do |_capture_dir, server, _dir|
      result = self.class.run_db(server, {"state" => "dump", "name" => "all"})
      server.wait
      self.class.assert_success(result)
      server.queries.must_equal(["SELECT VERSION()"])
    end
  end

  it "list-form name: [all] is the all-databases form too" do
    # mysql_db.py checks the argument-spec-normalized list, not the raw
    # name text - a YAML list carrying the one element "all" takes the
    # same no-walk path.
    self.class.with_shim do |_capture_dir, server, _dir|
      result = PluginSpecHelper.run("mysql_db", {
        "login_host" => "127.0.0.1",
        "login_port" => server.port.to_s,
        "name"       => "[\"all\"]",
        "state"      => "dump",
        "target"     => File.tempname("krikri-1983-all"),
      })
      server.wait
      self.class.assert_success(result)
      server.queries.must_equal(["SELECT VERSION()"])
    end
  end

  it "import of several databases refuses before connecting" do
    # mysql_db.py's gate sits between the chdir handling and
    # mysql_connect: no server contacted, no connector warning.
    self.class.with_shim do |_capture_dir, server, dir|
      result = PluginSpecHelper.run("mysql_db", {
        "login_host" => "127.0.0.1",
        "login_port" => server.port.to_s,
        "name"       => "[\"missingdb\", \"otherdb\"]",
        "state"      => "import",
        "target"     => File.join(dir, "dump.sql"),
      })
      # The gate fires before mysql_connect, so no client ever dials the
      # fake server - waiting for one would time out.
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Multiple databases are not supported with state=import")
    end
  end
end
