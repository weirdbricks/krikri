require "../minitest_helper"
require "./cli_test_helpers"

describe "krikri-playbook CLI live daemon smoke tests" do
  include CLITestSupport

  # These three smoke tests need real daemons the dev box may or may not
  # have running; where they're absent the spec can't exercise anything,
  # so it skips instead of failing (matches the "requires a real ..."
  # in the titles).
  it "manages a Docker image/network/container end to end with correct idempotency (requires a real Docker/Podman daemon)" do
    # Two preconditions: a reachable daemon (docker_daemon_ready?) AND the
    # fixture's ambient local image (docker_smoke_image_ready?) - see its
    # comment. Pend rather than fail when either is absent, same convention
    # as the mysql specs' server probe below.
    skip "no Docker/Podman daemon reachable" unless docker_daemon_ready?
    skip "Docker/Podman daemon reachable but localhost/krikri-playbook-compat:latest is absent (compat/Dockerfile builds it; CI provides a stand-in)" unless docker_smoke_image_ready?
    skip "the docker SDK's python deps (requests) are not importable on this host's python - every docker module in the fixture would fail at the import gate" unless PluginSpecHelper.docker_sdk_importable?
    status, output = run_playbook(
      "test-docker-quick.yml",
      [] of String,
      inventory: TESTSERVERS_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("image_first=False image_idempotent=False")
    output.must_include("network_first=True network_idempotent=False")
    output.must_include("container_first=True container_idempotent=False")
    output.must_include("container_stopped=True container_removed=True")
    output.must_include("network_removed=True")
    output.must_include("docker plugins smoke test complete!")
  end

  it "manages a MySQL/MariaDB database and user (with privilege diffing) end to end (requires a real server at 127.0.0.1:13306)" do
    skip "no MySQL/MariaDB server at 127.0.0.1:13306" unless PluginSpecHelper.mysql_server_at?("127.0.0.1", 13306)
    status, output = run_playbook(
      "test-mysql-quick.yml",
      [] of String,
      inventory: TESTSERVERS_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("db_first=True db_idempotent=False")
    output.must_include("db_import=True db_dump=True db_import_gz=True")
    output.must_include("restored_count=2")
    output.must_include("db_dump_zst=True")
    output.must_include("db_import_zst=True")
    output.must_include("restored_count_zst=2")
    output.must_include("db_dump_knobs=True")
    output.must_include("db_import_knobs=True")
    output.must_include("knobs_tables=t,")
    output.must_include("user_first=True user_idempotent=False")
    output.must_include("user_priv_changed=True user_removed=True db_removed=True")
    output.must_include("mysql plugins smoke test complete!")
  end

  # The mysql_query/mysql_variables/mysql_info plugins need a live server
  # to exercise; where one isn't reachable the spec pends instead of
  # failing (same convention as the smoke test above). Server 127.0.0.1:13306,
  # root/rootpass - the same credentials test-mysql-quick.yml expects, so
  # the same local server covers both specs.
  it "runs the ad-hoc mysql_query/mysql_variables/mysql_info plugins against a real server (requires a real server at 127.0.0.1:13306)" do
    skip "no MySQL/MariaDB server at 127.0.0.1:13306" unless PluginSpecHelper.mysql_server_at?("127.0.0.1", 13306)

    adhoc = File.join(PROJECT_ROOT, "bin", "krikri")
    login = "login_host=127.0.0.1 login_port=13306 login_user=root login_password=rootpass"

    run_adhoc = ->(module_name : String, module_args : String) {
      _, output = run_cli(
        ["localhost", "-c", "local", "-i", LOCALHOST_LOCAL_INVENTORY, "-m", "community.mysql." + module_name, "-a", module_args],
        binary: adhoc,
        chdir: PROJECT_ROOT
      )
      output
    }

    output = run_adhoc.call("mysql_query", "#{login} query='CREATE DATABASE IF NOT EXISTS krikri_mysql_spec'")
    output.must_match(/SUCCESS|CHANGED/)

    output = run_adhoc.call("mysql_query", "#{login} query='CREATE TABLE IF NOT EXISTS krikri_mysql_spec.t (id INT PRIMARY KEY, name VARCHAR(50))'")
    output.must_match(/SUCCESS|CHANGED/)

    # login_db is selected on connect, so an unqualified query works.
    output = run_adhoc.call("mysql_query", "#{login} login_db=krikri_mysql_spec query='SELECT * FROM t'")
    output.must_match(/SUCCESS|CHANGED/)

    output = run_adhoc.call("mysql_variables", "#{login} variable=max_connections")
    output.must_match(/SUCCESS|CHANGED/)
    match = output.match(/"msg":\s*"([^"]*)"/)
    match.wont_be_nil
    # The value, not the variable name echoed back.
    (match || raise "unexpected nil")[1].wont_equal("max_connections")

    output = run_adhoc.call("mysql_info", "#{login} filter=version")
    output.must_match(/SUCCESS|CHANGED/)
    version_json = output.match(/"version":\s*\{[^\}]*\}/)
    version_json.wont_be_nil
    parsed = JSON.parse("{#{(version_json || raise "unexpected nil")[0]}}")
    parsed["version"]["full"].as_s.wont_be_empty
    expect(parsed["version"]["suffix"].as_s.starts_with?("-")).must_equal(false)
  end

  it "manages a PostgreSQL database and role (with attribute flag diffing) end to end (requires a real server at 127.0.0.1:15432)" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless PluginSpecHelper.postgres_server_at?("127.0.0.1", 15432)
    missing_tools = PG_QUICK_TOOLS.reject { |tool| Process.find_executable(tool) }
    skip "the postgresql_db dump/restore steps need #{missing_tools.join(", ")} on PATH" unless missing_tools.empty?
    client_major = postgres_client_major
    server_major = postgres_server_major("127.0.0.1", 15432)
    if client_major && server_major && server_major > client_major
      skip "the server at 127.0.0.1:15432 is PostgreSQL #{server_major} but the local pg_dump is #{client_major}: pg_dump cannot dump a newer server (real ansible fails this fixture's dump task identically)"
    end
    # Shares one throwaway server and fixed db/role names with the serial! live
    # PostgreSQL describes: take the same process-wide state mutex (reentrant, see
    # test/minitest_helper.cr) so they never run in parallel with this test.
    PluginSpecHelper::STATE_MUTEX.synchronize do
      reset_postgresql_quick_fixture("127.0.0.1", 15432)
      status, output = run_playbook(
        "test-postgresql-quick.yml",
        [] of String,
        inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("db_first=True db_idempotent=False")
      output.must_include("db_restore=True db_dump=True db_restore_gz=True")
      output.must_include("restored_count=2")
      output.must_include("db_dump_pgc=True")
      output.must_include("db_restore_pgc=True")
      output.must_include("restored_count_pgc=2")
      output.must_include("user_first=True user_idempotent=False")
      output.must_include("user_flags_changed=True user_removed=True db_removed=True")
      output.must_include("postgresql plugins smoke test complete!")
    end
  end
end
