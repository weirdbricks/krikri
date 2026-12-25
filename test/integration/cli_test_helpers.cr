require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_manager"

# Shared helpers for the split krikri-playbook CLI integration specs.
module CLITestSupport
  # These specs drive the compiled `bin/krikri-playbook` binary against the
  # example playbooks in testing/*.yml. The check-mode smoke specs run them
  # with an inventory that defines no hosts, so only the implicit localhost
  # plays execute and check-mode-skipped modules change nothing on disk; the
  # other specs run the same fixtures for real against local inventories.
  PROJECT_ROOT                 = File.expand_path("../..", __DIR__)
  BINARY                       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
  INVENTORY                    = File.join(__DIR__, "..", "fixtures", "inventory.ini")
  EXPLICIT_LOCALHOST_INVENTORY = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")
  LOCALHOST_LOCAL_INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini")
  TWO_LOCAL_HOSTS_INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-two-local-hosts.ini")
  MULTI_LOCAL_INVENTORY        = File.join(__DIR__, "..", "fixtures", "inventory-multi-local.ini")
  THREE_LOCAL_HOSTS_INVENTORY  = File.join(__DIR__, "..", "fixtures", "inventory-three-local-hosts.ini")
  TESTSERVERS_LOCAL_INVENTORY  = File.join(__DIR__, "..", "fixtures", "inventory-testservers-local.ini")
  FIXTURES_DIR                 = File.join(PROJECT_ROOT, "testing")

  def magicvars_inventory : String
    File.join(__DIR__, "..", "fixtures", "inventory-ansible-host.ini")
  end

  def hostvars_inventory_file : String
    File.join(__DIR__, "..", "fixtures", "inventory-hostvars-local.ini")
  end

  def explicit_localhost_plus_h1_inventory : String
    File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost-plus-h1.ini")
  end

  # The suite expects ./build.sh to have run; fail fast when its binaries
  # are missing.
  raise "bin/krikri-playbook and bin/plugins/ missing - run ./build.sh first" unless File.exists?(BINARY) && Dir.exists?(File.join(PROJECT_ROOT, "bin", "plugins"))

  # Scratch playbooks live in the per-test tmp_path subtree so concurrent
  # tests do not collide.
  def spec_tmp_path(name : String = "") : String
    PluginSpecHelper.tmp_path(name)
  end

  def write_scratch_playbook(name : String, body : String) : String
    path = spec_tmp_path(name)
    File.write(path, body)
    path
  end

  # The trailing-slash copy regression asserts dest never accumulates the
  # directory-staging scratch subdirs copy: creates when it loses the
  # user's trailing "/" (dest/<scratch-basename> per run) - count them, so
  # a bug shows up as a nonzero count on either the cold or the warm run.
  def krikri_scratch_dir_count(dest : String) : Int32
    Dir.children(dest).count(&.starts_with?(".krikri-"))
  end

  # Fixture playbooks act on FIXED host resources (/tmp paths, Docker
  # container/network names, MySQL databases), and several fixtures are run
  # by more than one test (a --check smoke run plus a real end-to-end one).
  # Under minitest -p those would interleave on the same resources, so two
  # runs of the SAME fixture never overlap; different fixtures still run
  # concurrently.
  CLI_TEST_FIXTURE_LOCKS = Hash(String, Mutex).new { |hash, key| hash[key] = Mutex.new }

  # The fixture bakes a /tmp path into the playbook; the suite runs tests
  # concurrently, so each run rewrites it with its own tmp_path subtree
  # instead of the shared fixed path.
  def write_loop_counting_playbook : String
    body = File.read(File.join(FIXTURES_DIR, "test-loop-counting.yml"))
      .gsub("/tmp/krikri-playbook-loop-count", spec_tmp_path("loop-count"))
    write_scratch_playbook("test-loop-counting.yml", body)
  end

  # Shared assertions for the --check smoke describe: the fixture parsed,
  # loaded, and reached a PLAY RECAP.
  def assert_check_smoke(status : Process::Status, output : String) : Nil
    status.success?.must_equal(true)
    output.must_include("PLAY RECAP")
    output.wont_include("Error parsing playbook")
    output.wont_include("Error loading inventory")
  end

  # Runs krikri-playbook with *args*, merging stdout/stderr like the CLI's
  # usual captured output. Fixture runs go through run_playbook instead;
  # this is for invocations that are not a fixture+inventory pair (--help).
  def run_cli(
    args : Array(String),
    binary : String = BINARY,
    chdir : String? = nil,
    env : Process::Env = nil,
  ) : {Process::Status, String}
    output = IO::Memory.new
    status = Process.run(binary, args, output: output, error: output, chdir: chdir, env: env)
    {status, output.to_s}
  end

  # Same as run_cli but keeps stdout and stderr separate (the load-refusal
  # stream specs assert which stream the refusal reached).
  def run_cli_split(
    args : Array(String),
    binary : String = BINARY,
    chdir : String? = nil,
    env : Process::Env = nil,
  ) : {Process::Status, String, String}
    out_io = IO::Memory.new
    err_io = IO::Memory.new
    status = Process.run(binary, args, output: out_io, error: err_io, chdir: chdir, env: env)
    {status, out_io.to_s, err_io.to_s}
  end

  def run_playbook(
    fixture : String,
    mode_args : Array(String) = ["--check"],
    chdir : String? = nil,
    inventory : String = INVENTORY,
    env : Process::Env = nil,
  ) : {Process::Status, String}
    playbook = fixture.starts_with?("/") ? fixture : File.join(FIXTURES_DIR, fixture)
    status, output = CLI_TEST_FIXTURE_LOCKS[playbook].synchronize do
      run_cli(mode_args + ["-i", inventory, playbook], chdir: chdir, env: env)
    end
    {status, output}
  end

  # Runs a scratch playbook written to a temp file (the meta: tests below)
  # and returns {status, output}; thin wrapper over run_playbook, which
  # also keys its per-fixture lock on the path.
  def run_tmp_playbook(path : String, inventory : String) : {Process::Status, String}
    run_playbook(path, [] of String, inventory: inventory)
  end

  # The daemon-dependent smoke tests need real daemons the dev box may or
  # may not have running; where they're absent the spec can't exercise
  # anything, so it skips instead of failing (matches the
  # "requires a real ..." in the titles). The DB ones probe the wire
  # protocol through PluginSpecHelper.mysql_server_at?/postgres_server_at?.
  def docker_daemon_ready? : Bool
    # The docker CLI honors DOCKER_HOST; with no env override, a reachable
    # /var/run/docker.sock is the usual local-daemon signal.
    return false if ENV["DOCKER_HOST"]?.nil? && !File.exists?("/var/run/docker.sock")
    status = Process.run("docker", ["info"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    status.success?
  rescue
    false
  end

  # testing/test-docker-quick.yml treats localhost/krikri-playbook-compat:latest
  # as an ambient precondition (the compat harness's compat/Dockerfile builds it
  # on dev boxes) - a pull of that ref fails on any daemon where it isn't
  # already present, since there is no localhost registry. So a reachable
  # daemon alone isn't enough to run the fixture; the image must be there.
  def docker_smoke_image_ready? : Bool
    return false unless docker_daemon_ready?
    status = Process.run("docker", ["image", "inspect", "localhost/krikri-playbook-compat:latest"],
      output: Process::Redirect::Close, error: Process::Redirect::Close)
    status.success?
  rescue
    false
  end

  # The fixture's db/role names are fixed, so a run that dies mid-way (a
  # dump step failing, a Ctrl-C) leaves `crystal_ansible_test_db` and the
  # role behind; the next run then reports db_first=False/user_first=False
  # and fails assertions that are really about "this run created it". Same
  # DROP ... IF EXISTS hygiene postgresql_live_test.cr applies to its own
  # throwaway objects. Done through our own postgresql_query plugin (wire
  # protocol, no client binaries needed) so it works even on a host whose
  # psql/pg_dump are too old for the server - the case this spec skips below.
  PG_QUICK_DBS        = %w[crystal_ansible_test_db crystal_ansible_test_db_restored crystal_ansible_test_db_pgc]
  PG_QUICK_DUMP_FILES = %w[/tmp/krikri-playbook-pg-seed.sql /tmp/krikri-playbook-pg-dump.sql.gz /tmp/krikri-playbook-pg-dump.pgc]

  def reset_postgresql_quick_fixture(host : String, port : Int32) : Nil
    login = {
      "login_host"     => host,
      "login_port"     => port.to_s,
      "login_user"     => "postgres",
      "login_password" => "rootpass",
      "login_db"       => "postgres",
    }
    PG_QUICK_DBS.each do |db|
      PluginSpecHelper.run("postgresql_query", login.merge({"query" => "DROP DATABASE IF EXISTS #{db}"}))
    end
    PluginSpecHelper.run("postgresql_query", login.merge({"query" => "DROP ROLE IF EXISTS crystal_ansible_test_user"}))
    # A dump left over from an earlier run must not be what the restore
    # steps read: the round trip has to be this run's.
    PG_QUICK_DUMP_FILES.each { |path| File.delete?(path) }
  end

  # The client tools the fixture's dump/restore/verify tasks call directly.
  PG_QUICK_TOOLS = %w[psql pg_dump pg_restore gzip zcat]

  # pg_dump/pg_restore refuse to work on a server newer than their own
  # major version ("aborting because of server version mismatch"). That is
  # a property of the client build, not of the playbook: real
  # ansible-playbook fails the fixture's dump task with exactly that
  # message when the throwaway server is newer than the only client
  # installed (#2659 - postgres:17 server, 16.14 client). Nothing an engine
  # can do about it, so the spec skips instead of asserting a round trip
  # the host cannot run.
  def postgres_client_major : Int32?
    return nil unless Process.find_executable("pg_dump")
    output = IO::Memory.new
    status = Process.run("pg_dump", ["--version"], output: output, error: Process::Redirect::Close)
    match = output.to_s.match(/\(PostgreSQL\)\s+(\d+)/)
    status.success? && match ? match[1].to_i : nil
  rescue
    nil
  end

  def postgres_server_major(host : String, port : Int32) : Int32?
    result = PluginSpecHelper.run("postgresql_query", {
      "login_host"     => host,
      "login_port"     => port.to_s,
      "login_user"     => "postgres",
      "login_password" => "rootpass",
      "login_db"       => "postgres",
      "query"          => "SELECT current_setting('server_version_num')::int AS v",
    })
    row = result["query_result"]?.try(&.as_a?).try(&.[0]?)
    number = row.try(&.["v"]?).try(&.as_i?)
    number ? number // 10_000 : nil
  rescue
    nil
  end
end
