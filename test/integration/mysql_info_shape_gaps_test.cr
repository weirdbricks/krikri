require "file_utils"
require "../minitest_helper"
require "../../src/krikri/bigint_json"
require "../../src/krikri/plugin_helpers/mysql_connection"

# Live-server shape pins for plugins/mysql_info.cr (issue #2564).
#
# Every shape here only exists once a server answers, so these specs skip
# unless the throwaway MySQL 8.4 (33306) / MariaDB 11 (33307) that
# scripts/db_tests.sh starts are up - the same convention
# mysql_info_connector_auth_test.cr uses. Both were live-verified engine to
# engine against real ansible-playbook 2.21.6 + ansible.mysql 5.2.0.
private MYSQL_PORT    = (ENV["KRIKRI_MYSQL_PORT"]? || "33306").to_i
private MARIADB_PORT  = (ENV["KRIKRI_MARIADB_PORT"]? || "33307").to_i
private ROOT_PASSWORD = ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"
private PROBE_USER    = "krikri_info_shape"

private SERVERS = [
  {engine: "MySQL", port: MYSQL_PORT},
  {engine: "MariaDB", port: MARIADB_PORT},
]

private def reachable?(port : Int32) : Bool
  PluginSpecHelper.mysql_server_at?("127.0.0.1", port)
end

private def live_servers : Array(NamedTuple(engine: String, port: Int32))
  SERVERS.select { |server| reachable?(server[:port]) }
end

private def root_params(port : Int32, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {
    "login_host"     => "127.0.0.1",
    "login_port"     => port.to_s,
    "login_user"     => "root",
    "login_password" => ROOT_PASSWORD,
  }.merge(extra)
end

private def mysql_query(port : Int32, sql : String) : JSON::Any
  PluginSpecHelper.run("mysql_query", root_params(port, {"query" => sql}))
end

private def info(port : Int32, extra : Hash(String, String) = {} of String => String) : JSON::Any
  PluginSpecHelper.run("mysql_info", root_params(port, extra))
end

private def failed?(result : JSON::Any) : Bool
  result["failed"]?.try(&.as_bool?) || false
end

private def driver_gate_message?(result : JSON::Any) : Bool
  result["msg"]?.try(&.as_s?) == Krikri::PluginHelpers::MysqlConnection::MYSQL_DRIVER_FAIL_MSG
end

# --- registered-result wire -------------------------------------------------

private BINARY    = File.expand_path("../../bin/krikri-playbook", __DIR__)
private INVENTORY = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)

# Runs a one-task playbook that registers mysql_info's result and copies
# `{{ r | to_json }}` into a file (writing through copy: keeps the display
# layer's own JSON escaping out of the comparison), then returns the parsed
# object. Used for the `filter:` list wire, which only a real playbook task
# produces (playbook_parser/module_params.cr hands the plugin JSON-encoded members).
private def registered_info(port : Int32, filter_yaml : String) : JSON::Any
  dump = PluginSpecHelper.tmp_path("mysql-info-filter-dump.json")
  playbook = PluginSpecHelper.tmp_path("mysql-info-filter-play.yml")
  # Pin the interpreter the plugin's own driver probe uses: discovery
  # would otherwise add an ansible_facts.discovered_interpreter_python key
  # to the registered result and pick a python without PyMySQL.
  inventory = PluginSpecHelper.tmp_path("mysql-info-filter-inventory.ini")
  python = Krikri.discovered_target_python
  skip_without_driver unless python
  File.write(inventory, "localhost ansible_connection=local ansible_python_interpreter=#{python}\n")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      tasks:
        - ansible.mysql.mysql_info:
            login_host: 127.0.0.1
            login_port: #{port}
            login_user: root
            login_password: #{ROOT_PASSWORD}
            filter: #{filter_yaml}
          register: r
        - copy:
            content: "{{ r | to_json }}"
            dest: #{dump}
    YAML
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output)
  status.success?.must_equal(true, output.to_s[-1200..]? || output.to_s)
  Krikri::BigJson.parse(File.read(dump))
end

private def skip_without_driver : NoReturn
  raise Minitest::Skip.new("no PyMySQL/MySQLdb for the plugin's target interpreter")
end

private def filter_warnings(result : JSON::Any) : Array(String)
  (result["warnings"]?.try(&.as_a?) || [] of JSON::Any)
    .map(&.as_s)
    .select(&.starts_with?("filter element:"))
end

# --- specs ------------------------------------------------------------------

describe "mysql_info live value shapes" do
  it "keeps NULL columns null and renders password_last_changed like a datetime" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      result = info(server[:port], {"filter" => "users"})
      failed?(result).must_equal(false, result.to_json)

      accounts = result["users"].as_h.values.flat_map(&.as_h.values)
      if server[:engine] == "MySQL"
        # mysql.user's nullable columns (real passes DictCursor NULLs
        # straight through __convert's TypeError).
        account = accounts.map(&.as_h).find! { |entry| entry.has_key?("Password_reuse_history") }
        account["Password_reuse_history"].raw.must_be_nil
        account["User_attributes"].raw.must_be_nil
        # A TIMESTAMP column: Ansible's encoder writes datetime.isoformat().
        account["password_last_changed"].as_s.must_match(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?\z/)
      else
        # MariaDB's mysql.user carries a DECIMAL max_statement_time, which
        # real's __convert turns into a float (not the "0.0" string a
        # text-only read produced).
        account = accounts.map(&.as_h).find! { |entry| entry.has_key?("max_statement_time") }
        account["max_statement_time"].as_f?.must_equal(0.0)
      end
    end
  end

  it "reports integers past Int64 as unbounded Python ints" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      result = info(server[:port], {"filter" => "settings"})
      failed?(result).must_equal(false, result.to_json)

      # SHOW VARIABLES' max_join_size is 18446744073709551615 on both
      # engines; real's int() is unbounded and JSON carries it as a number.
      value = result["settings"]["max_join_size"]
      digits = Krikri.bigint_digits(value)
      digits.must_equal("18446744073709551615")
    end
  end
end

describe "mysql_info live users_info fields" do
  it "reports plugin, hash string, TLS requirements and resource limits" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      port = server[:port]
      mysql_query(port, "DROP USER IF EXISTS `#{PROBE_USER}`@`%`")
      created = mysql_query(port, "CREATE USER `#{PROBE_USER}`@`%` IDENTIFIED BY 'shape' " \
                                  "REQUIRE X509 WITH MAX_QUERIES_PER_HOUR 10 ACCOUNT LOCK")
      skip "server refuses the probe user create" if failed?(created)

      begin
        result = info(port, {"filter" => "users_info"})
        failed?(result).must_equal(false, result.to_json)

        entry = result["users_info"].as_a.find! { |item| item["name"].as_s == PROBE_USER }
        # get_existing_authentication: plugin + hash (plugin_auth_string is
        # popped by mysql_info).
        entry["plugin"].as_s.must_equal(server[:engine] == "MySQL" ? "caching_sha2_password" : "mysql_native_password")
        entry["plugin_hash_string"].as_s.wont_be_empty
        entry["plugin_auth_string"]?.must_be_nil
        # get_tls_requires: REQUIRE X509 is {X509: None}.
        entry["tls_requires"].as_h.keys.must_equal(["X509"])
        entry["tls_requires"]["X509"].raw.must_be_nil
        # get_resource_limits: zero limits are dropped, the set one stays.
        entry["resource_limits"]["MAX_QUERIES_PER_HOUR"].as_i64.must_equal(10_i64)
        # user_is_locked is only consulted when mysql.user carries is_role
        # saying the account is not a role - MySQL has no such column, so
        # real omits `locked` there.
        if server[:engine] == "MariaDB"
          entry["locked"].as_bool.must_equal(true)
        else
          entry["locked"]?.must_be_nil
        end
      ensure
        mysql_query(port, "DROP USER IF EXISTS `#{PROBE_USER}`@`%`")
      end
    end
  end
end

describe "mysql_info filter element wire" do
  it "keeps a list element containing a comma as one unknown name" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      result = registered_info(server[:port], %(["version", "version,databases", ""]))
      skip_without_driver if driver_gate_message?(result)
      failed?(result).must_equal(false, result.to_json)

      # Real strips each ELEMENT and matches it whole: "version,databases"
      # is one unknown name (and "" another), never two known ones - and
      # the include that IS valid limits the collected subsets to version.
      filter_warnings(result).must_equal([
        "filter element: version,databases is not allowable, ignored",
        "filter element:  is not allowable, ignored",
      ])
      (result.as_h.keys - %w[changed connector_name connector_version failed server_engine version warnings ansible_facts])
        .must_be_empty
    end
  end

  it "still comma-splits a scalar filter string" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      result = info(server[:port], {"filter" => "version,databases"})
      failed?(result).must_equal(false, result.to_json)
      filter_warnings(result).must_be_empty
      result.as_h.has_key?("version").must_equal(true)
      result.as_h.has_key?("databases").must_equal(true)
    end
  end

  it "warns about an empty filter string instead of treating it as no filter" do
    servers = live_servers
    skip "no MySQL/MariaDB server on #{MYSQL_PORT}/#{MARIADB_PORT}" if servers.empty?

    servers.each do |server|
      result = info(server[:port], {"filter" => ""})
      failed?(result).must_equal(false, result.to_json)
      filter_warnings(result).must_equal(["filter element:  is not allowable, ignored"])
      # The empty element is ignored, so every subset is collected.
      result.as_h.has_key?("settings").must_equal(true)
      result.as_h.has_key?("databases").must_equal(true)
    end
  end
end
