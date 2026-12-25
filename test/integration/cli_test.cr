require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_manager"

# These specs drive the compiled `bin/krikri-playbook` binary against the
# example playbooks in testing/*.yml. Most run for real against local
# inventories and exercise real filesystem/daemon behavior; the check-mode
# smoke runs pass `--check` with an inventory that defines no hosts, so only
# implicit localhost plays execute and check-mode-skipped modules change
# nothing on disk. Either way no SSH target is needed.

private PROJECT_ROOT                 = File.expand_path("../..", __DIR__)
private BINARY                       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY                    = File.join(__DIR__, "..", "fixtures", "inventory.ini")
private EXPLICIT_LOCALHOST_INVENTORY = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")
private LOCALHOST_LOCAL_INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini")
private TWO_LOCAL_HOSTS_INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-two-local-hosts.ini")
private MULTI_LOCAL_INVENTORY        = File.join(__DIR__, "..", "fixtures", "inventory-multi-local.ini")
private THREE_LOCAL_HOSTS_INVENTORY  = File.join(__DIR__, "..", "fixtures", "inventory-three-local-hosts.ini")
private TESTSERVERS_LOCAL_INVENTORY  = File.join(__DIR__, "..", "fixtures", "inventory-testservers-local.ini")
private FIXTURES_DIR                 = File.join(PROJECT_ROOT, "testing")

private def magicvars_inventory : String
  File.join(__DIR__, "..", "fixtures", "inventory-ansible-host.ini")
end

private def hostvars_inventory_file : String
  File.join(__DIR__, "..", "fixtures", "inventory-hostvars-local.ini")
end

private def explicit_localhost_plus_h1_inventory : String
  File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost-plus-h1.ini")
end

# The suite expects ./build.sh to have run; fail fast when its binaries
# are missing.
raise "bin/krikri-playbook and bin/plugins/ missing - run ./build.sh first" unless File.exists?(BINARY) && Dir.exists?(File.join(PROJECT_ROOT, "bin", "plugins"))

# Scratch playbooks live in the per-test tmp_path subtree so concurrent
# tests do not collide.
private def spec_tmp_path(name : String = "") : String
  PluginSpecHelper.tmp_path(name)
end

private def write_notify_playbook(name : String, body : String) : String
  path = spec_tmp_path(name)
  File.write(path, body)
  path
end

# The trailing-slash copy regression asserts dest never accumulates the
# directory-staging scratch subdirs copy: creates when it loses the
# user's trailing "/" (dest/<scratch-basename> per run) - count them, so
# a bug shows up as a nonzero count on either the cold or the warm run.
private def krikri_scratch_dir_count(dest : String) : Int32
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
private def write_loop_counting_playbook : String
  body = File.read(File.join(FIXTURES_DIR, "test-loop-counting.yml"))
    .gsub("/tmp/krikri-playbook-loop-count", PluginSpecHelper.tmp_path("loop-count"))
  path = PluginSpecHelper.tmp_path("test-loop-counting.yml")
  File.write(path, body)
  path
end

# Shared assertions for the --check smoke describe: the fixture parsed,
# loaded, and reached a PLAY RECAP.
private def assert_check_smoke(status : Process::Status, output : String) : Nil
  status.success?.must_equal(true)
  output.must_include("PLAY RECAP")
  output.wont_include("Error parsing playbook")
  output.wont_include("Error loading inventory")
end

private def run_playbook(
  fixture : String,
  mode_args : Array(String) = ["--check"],
  chdir : String? = nil,
  inventory : String = INVENTORY,
  env : Hash(String, String)? = nil,
) : {Process::Status, String}
  output = IO::Memory.new
  playbook = fixture.starts_with?("/") ? fixture : File.join(FIXTURES_DIR, fixture)
  status = CLI_TEST_FIXTURE_LOCKS[playbook].synchronize do
    Process.run(
      BINARY,
      mode_args + ["-i", inventory, playbook],
      output: output,
      error: output,
      chdir: chdir,
      env: env
    )
  end
  {status, output.to_s}
end

# Runs a scratch playbook written to a temp file (the meta: tests below)
# and returns {status, output}; thin wrapper over run_playbook, which
# also keys its per-fixture lock on the path.
private def run_tmp_playbook(path : String, inventory : String) : {Process::Status, String}
  run_playbook(path, [] of String, inventory: inventory)
end

# The daemon-dependent smoke tests need real daemons the dev box may or
# may not have running; where they're absent the spec can't exercise
# anything, so it skips instead of failing (matches the
# "requires a real ..." in the titles). The DB ones probe the wire
# protocol through PluginSpecHelper.mysql_server_at?/postgres_server_at?.
private def docker_daemon_ready? : Bool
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
private def docker_smoke_image_ready? : Bool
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
private PG_QUICK_DBS        = %w[crystal_ansible_test_db crystal_ansible_test_db_restored crystal_ansible_test_db_pgc]
private PG_QUICK_DUMP_FILES = %w[/tmp/krikri-playbook-pg-seed.sql /tmp/krikri-playbook-pg-dump.sql.gz /tmp/krikri-playbook-pg-dump.pgc]

private def reset_postgresql_quick_fixture(host : String, port : Int32) : Nil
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
private PG_QUICK_TOOLS = %w[psql pg_dump pg_restore gzip zcat]

# pg_dump/pg_restore refuse to work on a server newer than their own
# major version ("aborting because of server version mismatch"). That is
# a property of the client build, not of the playbook: real
# ansible-playbook fails the fixture's dump task with exactly that
# message when the throwaway server is newer than the only client
# installed (#2659 - postgres:17 server, 16.14 client). Nothing an engine
# can do about it, so the spec skips instead of asserting a round trip
# the host cannot run.
private def postgres_client_major : Int32?
  return nil unless Process.find_executable("pg_dump")
  output = IO::Memory.new
  status = Process.run("pg_dump", ["--version"], output: output, error: Process::Redirect::Close)
  match = output.to_s.match(/\(PostgreSQL\)\s+(\d+)/)
  status.success? && match ? match[1].to_i : nil
rescue
  nil
end

private def postgres_server_major(host : String, port : Int32) : Int32?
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

describe "krikri-playbook CLI (--check mode)" do
  # minitest's describe/it macros cannot expand inside a runtime block,
  # and `it` names cannot interpolate, so testing/*.yml fixtures are
  # unrolled into one static it each.
  it "runs test-apt.yml to completion" do
    status, output = run_playbook("test-apt.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-async-quick.yml to completion" do
    # Own HOME, so its ~/.ansible_async jobs can't be swept by anything
    # else on the host (see the async/poll/async_status test below).
    home = PluginSpecHelper.tmp_path("home")
    Dir.mkdir_p(home)
    status, output = run_playbook("test-async-quick.yml", env: {"HOME" => home})

    assert_check_smoke(status, output)
  end

  it "runs test-become-quick.yml to completion" do
    status, output = run_playbook("test-become-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-notify-quick.yml to completion" do
    status, output = run_playbook("test-block-notify-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-skip-prefix-role.yml to completion" do
    status, output = run_playbook("test-block-skip-prefix-role.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-skip-prefix.yml to completion" do
    status, output = run_playbook("test-block-skip-prefix.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-changed-when-quick.yml to completion" do
    status, output = run_playbook("test-changed-when-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-command-argv.yml to completion" do
    status, output = run_playbook("test-command-argv.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-command.yml to completion" do
    status, output = run_playbook("test-command.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-connection-local-quick.yml to completion" do
    status, output = run_playbook("test-connection-local-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-copy-quick.yml to completion" do
    status, output = run_playbook("test-copy-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-copy.yml to completion" do
    status, output = run_playbook("test-copy.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-cron-authorized-key-quick.yml to completion" do
    status, output = run_playbook("test-cron-authorized-key-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-debug-quick.yml to completion" do
    status, output = run_playbook("test-debug-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-delegate-loop-item-quick.yml to completion" do
    status, output = run_playbook("test-delegate-loop-item-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-delegate-run-once-quick.yml to completion" do
    status, output = run_playbook("test-delegate-run-once-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-docker-quick.yml to completion" do
    status, output = run_playbook("test-docker-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-dynamic-inventory-quick.yml to completion" do
    status, output = run_playbook("test-dynamic-inventory-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-error-handling-quick.yml to completion" do
    status, output = run_playbook("test-error-handling-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-error-handling-unrescued.yml to completion" do
    status, output = run_playbook("test-error-handling-unrescued.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-explicit-localhost-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-explicit-localhost-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-fact-precedence-quick.yml to completion" do
    status, output = run_playbook("test-fact-precedence-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-facts-simple.yml to completion" do
    status, output = run_playbook("test-facts-simple.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-facts.yml to completion" do
    status, output = run_playbook("test-facts.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-forks-quick.yml to completion" do
    status, output = run_playbook("test-forks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gather-facts-false-quick.yml to completion" do
    status, output = run_playbook("test-gather-facts-false-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gather-facts-true-quick.yml to completion" do
    status, output = run_playbook("test-gather-facts-true-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gathering-smart-quick.yml to completion" do
    status, output = run_playbook("test-gathering-smart-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-group-host-vars-quick.yml to completion" do
    status, output = run_playbook("test-group-host-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-groups-quick.yml to completion" do
    status, output = run_playbook("test-groups-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-hostvars-cache-invalidation-quick.yml to completion" do
    status, output = run_playbook("test-hostvars-cache-invalidation-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-idempotent.yml to completion" do
    status, output = run_playbook("test-idempotent.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-implicit-localhost-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-implicit-localhost-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-role-okcount-quick.yml to completion" do
    status, output = run_playbook("test-include-role-okcount-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-role-quick.yml to completion" do
    status, output = run_playbook("test-include-role-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-noskip-fail.yml to completion" do
    status, output = run_playbook("test-include-vars-noskip-fail.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-quick.yml to completion" do
    status, output = run_playbook("test-include-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-register.yml to completion" do
    status, output = run_playbook("test-include-vars-register.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-relative-path.yml to completion" do
    status, output = run_playbook("test-include-vars-relative-path.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-limit-hosts.yml to completion" do
    status, output = run_playbook("test-limit-hosts.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-lineinfile-quick.yml to completion" do
    status, output = run_playbook("test-lineinfile-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-counting.yml to completion" do
    status, output = run_playbook("test-loop-counting.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-quick.yml to completion" do
    status, output = run_playbook("test-loop-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-unknown-filter.yml to completion" do
    status, output = run_playbook("test-loop-unknown-filter.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-magic-vars-quick.yml to completion" do
    status, output = run_playbook("test-magic-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-clear-facts-quick.yml to completion" do
    status, output = run_playbook("test-meta-clear-facts-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-clear-host-errors-quick.yml to completion" do
    status, output = run_playbook("test-meta-clear-host-errors-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-host-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-host-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-play-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-play-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-role-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-role-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-flush-handlers-quick.yml to completion" do
    status, output = run_playbook("test-meta-flush-handlers-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-noop-quick.yml to completion" do
    status, output = run_playbook("test-meta-noop-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-block-quick.yml to completion" do
    status, output = run_playbook("test-multihost-block-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-multihost-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-looped-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-multihost-looped-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-mysql-quick.yml to completion" do
    status, output = run_playbook("test-mysql-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-nested-loop-in-include-quick.yml to completion" do
    status, output = run_playbook("test-nested-loop-in-include-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-nested-role-parent-chain-quick.yml to completion" do
    status, output = run_playbook("test-nested-role-parent-chain-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-package.yml to completion" do
    status, output = run_playbook("test-package.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-postgresql-quick.yml to completion" do
    status, output = run_playbook("test-postgresql-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-query-first-found-loop.yml to completion" do
    status, output = run_playbook("test-query-first-found-loop.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-remote.yml to completion" do
    status, output = run_playbook("test-remote.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-roles-quick.yml to completion" do
    status, output = run_playbook("test-roles-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-run-once-fail-quick.yml to completion" do
    status, output = run_playbook("test-run-once-fail-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-service.yml to completion" do
    status, output = run_playbook("test-service.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-set-fact-quick.yml to completion" do
    status, output = run_playbook("test-set-fact-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-strict-undefined-module-arg.yml to completion" do
    status, output = run_playbook("test-strict-undefined-module-arg.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-task-vars-lazy-quick.yml to completion" do
    status, output = run_playbook("test-task-vars-lazy-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-debug.yml to completion" do
    status, output = run_playbook("test-template-debug.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-idempotent.yml to completion" do
    status, output = run_playbook("test-template-idempotent.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-simple.yml to completion" do
    status, output = run_playbook("test-template-simple.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-src-baked-in-prefix.yml to completion" do
    status, output = run_playbook("test-template-src-baked-in-prefix.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-src-no-templates-dir.yml to completion" do
    status, output = run_playbook("test-template-src-no-templates-dir.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template.yml to completion" do
    status, output = run_playbook("test-template.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-unarchive-role-files.yml to completion" do
    status, output = run_playbook("test-unarchive-role-files.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-vars-context-cache-quick.yml to completion" do
    status, output = run_playbook("test-vars-context-cache-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-with-first-found-custom-loop-var.yml to completion" do
    status, output = run_playbook("test-with-first-found-custom-loop-var.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-with-first-found-custom-paths.yml to completion" do
    status, output = run_playbook("test-with-first-found-custom-paths.yml")

    assert_check_smoke(status, output)
  end

  it "runs the localhost fixture in check mode without making changes" do
    status, output = run_playbook("test-debug-quick.yml")

    status.success?.must_equal(true)
    # ansible-playbook 2.19.11 prints no check-mode banner at all;
    # its check mode is visible only through the command: task's own
    # "skipping: [localhost]" line (command: never runs under --check).
    output.must_include("skipping: [localhost]")
    output.must_include("ok: [localhost]")
    # The check-mode skip must display as a genuine "skipping:" line
    # (full result shape, skipped: true), not a disguised "ok:" - see
    # the strict-undefined templating describe below for why the
    # result shape matters.
  end

  it "iterates loop:, with_items:, with_dict:, with_nested:, with_sequence: and with_indexed_items:" do
    status, output = run_playbook("test-loop-quick.yml")

    status.success?.must_equal(true)
    output.must_include("=> (item=a)")
    output.must_include("loop item: a")
    output.must_include("=> (item=b)")
    output.must_include("=> (item=c)")
    output.must_include("with_items item: x")
    output.must_include("with_items item: y")
    output.must_include("one=1")
    output.must_include("two=2")
    output.must_include(%(nested item: ['a', 'x']))
    output.must_include(%(nested item: ['b', 'y']))
    output.must_include("sequence item: 1")
    output.must_include("sequence item: 3")
    output.must_include(%(indexed item: [0, 'x']))
    output.must_include(%(indexed item: [1, 'y']))
    output.must_include("var loop item: red")
    output.must_include("var loop item: green")
    output.must_include("var loop item: blue")
    output.must_include("var dict: one=1")
    output.must_include("var dict: two=2")
    output.must_include("max_requests=500")
    output.must_include("idx=0 item=red")
    output.must_include("idx=1 item=green")
    output.must_include("idx=2 item=blue")
  end

  it "flattens each with_items: source through a filter chain, not just a bare list, one level" do
    # A with_items: source that is a single `{{ }}` span carrying a filter
    # chain keeps its native Array type, so each `item` is the real scalar
    # path (idempotent: an existing directory reports ok, not changed).
    dirs = [spec_tmp_path("flatten-a"), spec_tmp_path("flatten-b")]
    dirs.each { |dir| FileUtils.rm_rf(dir) }
    tmp = write_notify_playbook("with_items_filter_chain.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          conf_paths: ["#{dirs[0]}"]
          extension_conf_paths: ["#{dirs[1]}"]
        tasks:
          - name: make dirs
            ansible.builtin.file:
              path: "{{ item }}"
              state: directory
            with_items:
              - "{{ conf_paths | flatten }}"
              - "{{ extension_conf_paths | flatten }}"
      YAML
    begin
      captured = IO::Memory.new
      status = Process.run(BINARY, ["-i", LOCALHOST_LOCAL_INVENTORY, tmp], output: captured, error: captured)
      status.success?.must_equal(true)
      out1 = captured.to_s
      out1.must_include("=> (item=#{dirs[0]})")
      out1.must_include("=> (item=#{dirs[1]})")
      out1.must_include("changed=1")

      captured2 = IO::Memory.new
      status2 = Process.run(BINARY, ["-i", LOCALHOST_LOCAL_INVENTORY, tmp], output: captured2, error: captured2)
      status2.success?.must_equal(true)
      captured2.to_s.must_include("changed=0")
    ensure
      dirs.each { |dir| FileUtils.rm_rf(dir) }
      File.delete(tmp) rescue nil
    end
  end

  it "counts a looped task once in the recap (not once per item), matching Ansible" do
    # ansible-playbook aggregates a looped task into a single recap
    # line: a 3-item create loop reports ok=1 changed=1, never ok=3.
    # This guards the loop-aggregation parity fix in finish_looped_task.
    status, output = run_playbook(write_loop_counting_playbook, [] of String)

    status.success?.must_equal(true)
    output.must_include(%(localhost                  : ok=1    changed=1    unreachable=0    failed=0))
  end

  it "always prints all 7 PLAY RECAP counters, even when 0, matching ansible-playbook" do
    # ansible-playbook's recap always prints ok=/changed=/
    # unreachable=/failed=/skipped=/rescued=/ignored= in that exact
    # order, never conditionally omitting a 0-valued counter (verified
    # directly against an ansible-playbook run).
    status, output = run_playbook(write_loop_counting_playbook, [] of String)

    status.success?.must_equal(true)
    output.must_include(%(unreachable=0    failed=0    skipped=0    rescued=0    ignored=0))
  end

  it "runs a role: meta dependency first, applies defaults/vars/invocation-var precedence, resolves src: relative to the role's files/ dir, fires role handlers, then runs the play's own tasks" do
    # ansible-playbook 2.19.11 never echoes the copy src path or any
    # "Would copy" text - its --check copy of a MISSING dest reports plain
    # `changed: [localhost]` and notifies the handler. The dest is removed
    # first so the src-resolution assertion has a real, deterministic
    # signal: a broken role-files/ resolution would fail the task with
    # "Could not find or access", and a resolved one reports changed and
    # fires the notified handler (verified byte-identical against
    # ansible-playbook 2.19.11 for both the missing-dest and existing-dest
    # shapes).
    File.delete?("/tmp/krikri-playbook-role-greeting.txt")
    status, output = run_playbook("test-roles-quick.yml")

    status.success?.must_equal(true)
    task_order = output.lines.select(&.starts_with?("TASK ["))
    base_index = task_order.index(&.includes?("base role task runs first"))
    default_index = task_order.index(&.includes?("show the default var"))
    base_index.wont_be_nil
    default_index.wont_be_nil
    (base_index.as(Int32) < default_index.as(Int32)).must_equal(true)

    output.must_include("greeting target: krikri-playbook") # role invocation var overrides defaults/main.yml
    output.must_include("greeting style: friendly")         # from vars/main.yml
    output.must_include("RUNNING HANDLER [greeter : announce greeting]")
    output.must_include("greeting announced")
    output.must_include(%(changed=1    unreachable=0))
    output.wont_include("Could not find or access")
    output.must_include("SUCCESS: play task ran after role tasks")
  end

  it "set_fact sets vars visible to later tasks (string/bool/int, when: gating, and overwrite)" do
    status, output = run_playbook("test-set-fact-quick.yml")

    status.success?.must_equal(true)
    output.must_include("greeting is hello from set_fact")
    output.must_include("retry_count is 3")
    output.must_include("is_ready gated task ran")
    output.must_include("greeting is updated greeting")
  end

  it "runs the Gathering Facts task and exposes ansible_* facts when gather_facts: true" do
    status, output = run_playbook("test-gather-facts-true-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("TASK [Gathering Facts]")
    # The INJECT_FACTS_AS_VARS deprecation's Origin block quotes the raw
    # msg: source line, so this has to match the rendered JSON line and
    # not the bare template text.
    output.wont_include(%("msg": "hostname is {{ ansible_hostname }}")) # substitution actually happened
  end

  it "skips the Gathering Facts task entirely when gather_facts: false" do
    status, output = run_playbook("test-gather-facts-false-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.wont_include("TASK [Gathering Facts]")
    output.must_include("no facts needed here")
  end

  it "runs include_tasks: once per loop item with item: in scope, and skips the whole include (not per nested task) when its own when: is false" do
    status, output = run_playbook("test-include-tasks-quick.yml")

    status.success?.must_equal(true)
    output.must_include("dynamic task ran, item=a")
    output.must_include("dynamic task ran, item=b")
    output.must_include("dynamic task ran, item=c")
    output.scan("skipping: [localhost]").size.must_equal(1) # one skip for the whole `when: false` include, not one per nested task
    output.must_include("include_tasks smoke test complete!")

    # A when:-false include_tasks: counts its skipped include once in
    # skipped= and does not increment ok=.
    output.must_include("ok=7")
    output.must_include("skipped=1")
  end

  it "batches a top-level include_tasks: across every host sharing the same resolved file, instead of running it one whole host at a time" do
    # A top-level include_tasks: whose hosts resolve to the same file is
    # batched across them, so --forks applies to its tasks.
    status, output = run_playbook(
      "test-multihost-include-tasks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("included task ran on web1")
    output.must_include("included task ran on web2")
    # One shared "included: <path> for web1, web2" line - not two
    # separate single-host include resolutions.
    output.must_include("for web1, web2")
    output.must_include("multi-host include_tasks smoke test complete!")
  end

  it "batches a top-level block: across hosts too, still honoring per-host when: skips correctly" do
    status, output = run_playbook(
      "test-multihost-block-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("block task ran on web1")
    output.wont_include("block task ran on web2")
    output.must_include("skipping: [web2]")
    output.must_include("multi-host block smoke test complete!")
  end

  it "forks a LOOPED top-level include_tasks: across hosts too, still threading each iteration's loop_var correctly per host" do
    # A looped top-level include_tasks: also forks across hosts; each host
    # runs its own full loop concurrently, not batched per item.
    status, output = run_playbook(
      "test-multihost-looped-include-tasks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("included task ran on web1 for fruit apple")
    output.must_include("included task ran on web1 for fruit banana")
    output.must_include("included task ran on web2 for fruit apple")
    output.must_include("included task ran on web2 for fruit banana")
    output.must_include("multi-host looped include_tasks smoke test complete!")
  end

  it "keeps a nested loop's own item bound inside a looped include_tasks:, not the outer include's item" do
    # A looped include_tasks: whose included task also loops keeps the
    # inner item bound, not the outer include's item.
    status, output = run_playbook("test-nested-loop-in-include-quick.yml")

    status.success?.must_equal(true)
    output.must_include(%(mount={'name': 'first'} item=a))
    output.must_include(%(mount={'name': 'first'} item=b))
    output.must_include(%(mount={'name': 'second'} item=a))
    output.must_include(%(mount={'name': 'second'} item=b))
    output.must_include("nested loop in include smoke test complete!")
  end

  it "runs include_role: once per loop item, applies invocation vars, and fires the role's handler exactly once even though the role (and its handler) were dynamically loaded twice" do
    status, output = run_playbook("test-include-role-quick.yml")

    status.success?.must_equal(true)
    output.must_include("hello krikri-playbook, item=x")
    output.must_include("hello krikri-playbook, item=y")
    # Role-prefixed ("include_role_target : ...") now that HANDLER
    # banners carry the owning role's name, matching Ansible.
    output.scan("HANDLER [include_role_target : dynamically included handler]").size.must_equal(1)
    output.must_include("include_role smoke test complete!")
  end

  it "counts a non-looped include_role: task itself as one `ok` in the PLAY RECAP, matching Ansible" do
    # A non-looped include_role: counts itself as one ok in the recap
    # (ok=5 changed=1 for this fixture).
    status, output = run_playbook("test-include-role-okcount-quick.yml")

    status.success?.must_equal(true)
    output.must_include("ok=5    changed=1")
  end

  it "propagates ansible_parent_role_names through a role's own include_tasks: -> include_role: chain" do
    # ansible_parent_role_names propagates through an intermediate
    # include_tasks: into a nested include_role: (with tasks_from:).
    status, output = run_playbook("test-nested-role-parent-chain-quick.yml")

    status.success?.must_equal(true)
    output.must_include("nested role chain complete! parent=outer_role")
    output.must_include("nested role parent-chain smoke test complete!")
  end

  it "continues the play past a failed task when ignore_errors: yes, and does not fail the process" do
    status, output = run_playbook("test-error-handling-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("ignore_errors let the play continue")
  end

  it "overrides changed/failed via changed_when:/failed_when:" do
    status, output = run_playbook("test-changed-when-quick.yml", [] of String)

    status.success?.must_equal(true)
    lines = output.lines

    status_after = ->(task_line : String) {
      task_index = lines.index(&.includes?(task_line))
      task_index.wont_be_nil
      status_line = lines[(task_index.as(Int32) + 1)..].find { |line| line.starts_with?("ok:") || line.starts_with?("changed:") || line.starts_with?("failed:") }
      status_line.wont_be_nil
      status_line.as(String)
    }

    expect(status_after.call("a command that would normally report changed, forced to ok").starts_with?("ok:")).must_equal(true)
    expect(status_after.call("a command whose changed status is derived from its own rc").starts_with?("ok:")).must_equal(true)
    expect(status_after.call("a command downgraded from failed to ok via failed_when").starts_with?("changed:")).must_equal(true)

    output.must_include("failed_when: false let the play continue")
    output.must_include("changed_when / failed_when smoke test complete!")
    output.wont_include("failed=1")
  end

  it "runs run_once: only on the first host but still exposes its register: to every host, and keeps delegate_to: vars attributed to the delegating host" do
    status, output = run_playbook(
      "test-delegate-run-once-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # run_once: only actually executes (and is displayed/counted) for the
    # first host in the play.
    output.must_include("changed: [web1]")
    output.wont_include("changed: [web2]")
    # but its registered result is still visible from both hosts.
    output.scan("once_result changed=True").size.must_equal(2)
    # delegate_to: redirects the connection, not the variables - each
    # host's own inventory_hostname still shows through.
    output.must_include("inventory_hostname=web1")
    output.must_include("inventory_hostname=web2")
    output.must_include("delegate_to / run_once smoke test complete!")
  end

  it "halts every host in the play when a run_once: task fails, while only the executing host's failure is counted" do
    status, output = run_playbook(
      "test-run-once-fail-quick.yml",
      [] of String,
      inventory: THREE_LOCAL_HOSTS_INVENTORY
    )

    # ansible-playbook 2.19.11 behavior: the failed run_once result
    # marks every host in the play failed (no host proceeds into later
    # tasks), but only the executing host's failures stat is incremented.
    status.success?.must_equal(false)
    # The next task's banner/output never appears for ANY host.
    output.wont_include("should never run")
    output.wont_include("TASK [never reached by any host]")
    # Only the executing host shows a failure line; the other two get
    # nothing of their own for this task. A non-loop failed task displays
    # as ansible-core does: `fatal: [host]: FAILED! => {json}`.
    output.scan(/fatal: \[node/).size.must_equal(1)
    # Recap: exactly one failure, spread over the three hosts.
    output.must_include("failed=1")
    output.wont_include("failed=2")
    output.wont_include("failed=3")
  end

  it "re-resolves a templated delegate_to: per loop iteration instead of once before the loop binds item" do
    status, output = run_playbook(
      "test-delegate-loop-item-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # run_once: true runs on web1 only; its delegate_to: "{{ item }}" loop
    # resolves per item and delegates facts to both hosts.
    output.must_include("host=web1 marker=web1")
    output.must_include("host=web2 marker=web1")
    output.wont_include("marker=undefined")
    output.must_include("delegate_to templated on loop item smoke test complete!")
  end

  it "keeps a play var winning over an ordinary fact-gathering module's same-name fact, while set_fact still overrides it" do
    # A play-level var wins over an ordinary fact-gathering module's
    # same-name host fact; only set_fact overrides it.
    status, output = run_playbook("test-fact-precedence-quick.yml")

    status.success?.must_equal(true)
    output.must_include("packages is {'foo': 1}")
    output.must_include("gathered package count is")
    output.wont_include("gathered package count is 0")
    output.must_include("packages is now {'bar': 2}")
  end

  it "keeps a set_fact using json_query with a dot-multiselect-hash query defined for later tasks" do
    # Issue #9: json_query supports the post-dot `{...}` multiselect hash.
    playbook = write_notify_playbook("test-json-query-multiselect-hash-quick.yml", <<-YML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          platform: linux-x64
        tasks:
          - set_fact:
              urls:
                json:
                  assets:
                    - name: geckodriver-v0.35.0-linux-arm64.tar.gz
                      browser_download_url: u-arm
                    - name: geckodriver-v0.35.0-linux-x64.tar.gz
                      browser_download_url: u-x64
          - name: Determining the URL for the latest release
            set_fact:
              download_url: "{{ urls.json | json_query(jmesquery) }}"
            vars:
              jmesquery: "assets[?ends_with(name, '{{ platform }}.tar.gz')].{name: name, url: browser_download_url}"
          - set_fact:
              chosen: "{{ download_url[0].url }}"
          - debug:
              msg: "download_url is {{ download_url }} and chosen is {{ chosen }}"
    YML

    status, output = run_playbook(playbook, [] of String, inventory: EXPLICIT_LOCALHOST_INVENTORY)

    status.success?.must_equal(true)
    output.must_include("chosen is u-x64")
    output.wont_include("'download_url' is undefined")
  end

  describe "include_vars: / with_first_found:" do
    it "loads a file chosen by with_first_found into a named dict, and merges without name:" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # `name:` stages the whole file under one variable...
      output.must_include("named=from-os-family-file")
      # ...while the bare form merges its keys into the context.
      output.must_include("merged=from-os-family-file")
    end

    it "keeps set_fact: winning over include_vars:" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # include_vars sits below set_fact in Ansible's precedence
      # ladder, and @included_vars is applied before facts for that reason.
      output.must_include("precedence=from-set-fact")
    end

    it "skips rather than fails when no with_first_found candidate exists and skip: true" do
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("skipping:")
      output.wont_include("file not found")
    end

    it "resolves a with_first_found candidate that bakes vars/ into the filename against the role root" do
      # A with_first_found candidate that bakes in vars/ resolves from the
      # role root, not role_vars_dir/vars/.
      status, output = run_playbook(
        "test-include-vars-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("prefixed=from-os-family-file")
    end

    it "fails (not skips) when no with_first_found candidate exists and skip: true is NOT given" do
      # first_found defaults skip: to false, so no candidate fails the
      # include_vars: task unless skip: true is given.
      status, output = run_playbook(
        "test-include-vars-noskip-fail.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("The lookup plugin 'first_found' failed")
    end

    it "resolves query('first_found', ...) as a real include_vars: loop source, with a custom loop_var and a tasks/-relative paths: entry" do
      # query('first_found', ...) is an include_vars: loop source: query()
      # is parsed as a lookup call, a templated loop: is found, loop_control
      # loop_var is bound, and a paths: entry resolves relative to tasks/.
      status, output = run_playbook(
        "test-query-first-found-loop.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("confluence_marker=found-via-query")
    end

    it "resolves with_first_found: as an include_vars: loop source, with a custom loop_var" do
      # with_first_found: as an include_vars: loop source binds a custom
      # loop_control loop_var, not just the literal "item".
      status, output = run_playbook(
        "test-with-first-found-custom-loop-var.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("arillso_marker=found-via-with-first-found")
    end

    it "honors with_first_found:'s own custom paths: sub-key, not just the hardcoded search roots" do
      # with_first_found:'s dict form honors its own paths: sub-key, not
      # just the default files/templates/vars/role-root search roots.
      status, output = run_playbook(
        "test-with-first-found-custom-paths.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("arillso_authorized_key_marker=found-via-custom-paths")
    end

    it "resolves a relative include_vars: path against the role's own tasks/ dir, not just role_vars_dir/Dir.current" do
      # A relative include_vars: path resolves against the current task
      # file's directory even in a role with no vars/ dir (only defaults/).
      status, output = run_playbook(
        "test-include-vars-relative-path.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("backports_marker=found-via-relative-path")
    end
  end

  describe "strict-undefined module-arg templating" do
    it "fails (not silently continues) when a bare module-arg reference is genuinely undefined" do
      # Module-arg templating is strict-undefined by default: a genuinely
      # undefined reference fails the task with "'x' is undefined" rather
      # than rendering the literal text "undefined".
      status, output = run_playbook(
        "test-strict-undefined-module-arg.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("'some_var_never_set' is undefined")
    end
  end

  describe "template:/copy: src: with the subdir prefix already baked in" do
    it "resolves src: against the role ROOT, not role_templates_dir again, when src: already bakes in the subdir prefix" do
      # A template: src: that already bakes in templates/ resolves against
      # the role root, not role_templates_dir again (no doubled templates/).
      status, output = run_playbook(
        "test-template-src-baked-in-prefix.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("Template file not found")
      File.read("/tmp/template_src_prefix_test_output.txt").must_include("value=baked-in-prefix-works")
    ensure
      File.delete?("/tmp/template_src_prefix_test_output.txt")
    end
  end

  describe "template:/copy: src: in a role with no top-level templates dir" do
    it "resolves template: src: via the ROLE ROOT when role_templates_dir is nil" do
      # template: src: also resolves via the role root when the role has no
      # top-level templates/ dir (role_templates_dir is nil).
      status, output = run_playbook(
        "test-template-src-no-templates-dir.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("Template file not found")
      File.read("/tmp/template_src_no_templates_dir_output.txt").must_include("value=no-templates-dir-works")
    ensure
      File.delete?("/tmp/template_src_no_templates_dir_output.txt")
    end
  end

  describe "magic variables" do
    it "are visible to bare when:/assert:/changed_when:/failed_when: conditions" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # Bare when:/assert:/changed_when:/failed_when: conditions see the
      # magic variables, just like {{ }} substitution.
      output.must_include("BARE-WHEN-RAN")
      output.must_include("CHANGED-WHEN=False")
      output.must_include("FAILED-WHEN-SURVIVED")
      output.wont_include("failed=1")
    end

    it "does not overwrite an inventory ansible_host with the inventory name" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # ansible_host is the connection address, not the inventory name.
      output.must_include("inv=web1 ahost=127.0.0.1")
    end

    it "prefers the gathered ansible_hostname fact over the inventory name" do
      status, output = run_playbook(
        "test-magic-vars-quick.yml", [] of String, inventory: magicvars_inventory
      )

      status.success?.must_equal(true)
      # ansible_hostname is a fact - the target's own hostname, usually
      # not the inventory name; it is only a fallback when no facts were
      # gathered. Sanity first: if the real hostname happened to be
      # "web1", the wont_include below would prove nothing.
      System.hostname.wont_equal("web1")
      output.wont_include("ahostname=web1")
    end
  end

  describe "--gathering" do
    it "defaults to implicit: every play re-gathers facts" do
      # ANSIBLE_GATHERING (a Ansible config var this engine also
      # reads, see krikri-playbook.cr) is explicitly cleared here - this
      # assertion is specifically about the DEFAULT when nothing
      # overrides it, which would otherwise leak in from a developer's
      # own shell environment and falsely fail this spec.
      output = IO::Memory.new
      status = Process.run(
        BINARY,
        ["-i", TESTSERVERS_LOCAL_INVENTORY, File.join(FIXTURES_DIR, "test-gathering-smart-quick.yml")],
        output: output,
        error: output,
        env: {"ANSIBLE_GATHERING" => nil}
      )

      status.success?.must_equal(true)
      output.to_s.scan("TASK [Gathering Facts]").size.must_equal(3)
    end

    it "smart: gathers each host at most once per run" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.scan("TASK [Gathering Facts]").size.must_equal(1)
    end

    it "smart: later plays still see the facts gathered by the first" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # The whole point: skipping the round trip must not mean skipping
      # the facts. All three plays resolve ansible_kernel, none falls
      # back to the default('MISSING') - asserted on the rendered JSON
      # lines, because the deprecation Origin block quotes the raw msg:
      # source line that carries the fallback text.
      output.wont_include("kernel=MISSING")
      output.scan(/"msg": "play\d kernel=/).size.must_equal(3)
    end

    it "smart and implicit produce the same task results, differing only in gathering" do
      _, implicit_output = run_playbook(
        "test-gathering-smart-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )
      _, smart_output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      %w[play1 play2 play3].each do |play|
        implicit_line = implicit_output.lines.find(&.includes?(%(msg": "#{play} kernel=)))
        smart_line = smart_output.lines.find(&.includes?(%(msg": "#{play} kernel=)))
        smart_line.must_equal(implicit_line)
      end
    end

    it "explicit: gathers only for plays that actually wrote gather_facts: true" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "explicit"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Every play in that fixture writes `gather_facts: true`, so
      # explicit gathers for all three - the mode differs from implicit
      # only for plays that leave gather_facts unset.
      output.scan("TASK [Gathering Facts]").size.must_equal(3)
    end

    it "explicit: does not gather for a play that leaves gather_facts unset" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "explicit"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Plays 1 and 3 leave gather_facts unset; play 2 sets it to false.
      output.wont_include("TASK [Gathering Facts]")
    end

    it "meta: clear_facts forces a re-gather in the next play under smart" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Without the clear_facts this would be 1; the clear in play 2 makes
      # play 3 gather again. Matches ansible-core 2.19.4 exactly.
      output.scan("TASK [Gathering Facts]").size.must_equal(2)
      output.wont_include("kernel=MISSING")
    end

    it "meta: produces no per-host output line and no recap credit" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # ansible-core prints the TASK banner for a meta task but no `ok:`
      # beneath it, and excludes it from the recap total - the 2
      # implicit Gathering Facts tasks (plays 1 and 3 under smart, see
      # the re-gather case above) each count as ok=1 like any
      # successful task, so 2 gathers + 2 debug tasks is 4, not 2.
      output.must_include("TASK [clear the gathered facts]")
      output.must_match(/ok=4\b/)
    end

    it "meta: flush_handlers runs pending handlers immediately, not just at end-of-play" do
      # meta: flush_handlers runs pending handlers immediately mid-play so
      # later tasks see their side effects; only newly notified handlers
      # are pending at the end-of-play flush.
      status, output = run_playbook("test-meta-flush-handlers-quick.yml", [] of String)

      status.success?.must_equal(true)
      task_order = output.lines.select { |line| line.starts_with?("TASK [") || line.starts_with?("HANDLER [") || line.starts_with?("RUNNING HANDLER [") }
      handler_index = task_order.index(&.includes?("HANDLER [my flush handler]"))
      after_index = task_order.index(&.includes?("TASK [after the flush]"))
      handler_index.wont_be_nil
      after_index.wont_be_nil
      (handler_index.as(Int32) < after_index.as(Int32)).must_equal(true)

      # The handler fired exactly once - the mid-play flush picked it up,
      # and the implicit end-of-play flush must not re-run it a second
      # time (ansible-playbook's own flush_handlers semantics: only
      # handlers notified SINCE the last flush are pending).
      output.scan("HANDLER [my flush handler]").size.must_equal(1)
    end

    it "meta: end_host stops only the current host, not others" do
      # end_host ends the play for the current host without failing it;
      # other hosts keep running, and the ended host's pending notified
      # handler is suppressed.
      status, output = run_playbook(
        "test-meta-end-host-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("ran for hosttwo")
      output.wont_include("ran for hostone")
      output.wont_include("HANDLER [my end_host handler]")
    end

    it "meta: end_play stops every currently-active host, not just the one that triggers it" do
      # Ansible's own doc: "causes the play to end without failing
      # the host(s). Note that this affects all hosts." Verified live
      # against ansible-playbook: genuinely global - hosttwo's own
      # when: skips this exact task entirely (never itself executes it)
      # but still gets blocked from the task after it, the moment
      # hostone's when: makes IT execute end_play.
      status, output = run_playbook(
        "test-meta-end-play-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("should never print")
    end

    it "meta: clear_host_errors excludes a failed host from the rest of this play but not the next one" do
      # Ansible's own doc: "clears the failed state... available
      # for targeting in subsequent plays, but not continue execution in
      # the current play." Verified live against ansible-playbook,
      # including the non-obvious part: clearing is global (acts on
      # every failed host in the play), not scoped to whichever host(s)
      # happen to still be active enough to individually execute this
      # meta task - the failed host itself is ALREADY excluded from this
      # task too, so scoping to the executing host alone would make the
      # feature unusable.
      status, output = run_playbook(
        "test-meta-clear-host-errors-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      # Same play: only hosttwo (never failed) reaches the task after
      # clear_host_errors - hostone stays excluded from the REST of this
      # play despite its error being cleared.
      output.must_include("same play ran for hosttwo")
      output.wont_include("same play ran for hostone")
      # Next play: both hosts are back, including hostone.
      output.must_include("next play ran for hostone")
      output.must_include("next play ran for hosttwo")
    end

    it "meta: noop does nothing and execution continues normally" do
      status, output = run_playbook("test-meta-noop-quick.yml", [] of String)

      status.success?.must_equal(true)
      output.must_include("reached after noop")
    end

    it "meta: end_role skips the calling role's remaining tasks but not the play's" do
      # ansible-core 2.18+ (verified live against 2.19.4: identical task
      # flow and recap - the ended role's remaining tasks are consumed
      # silently, with no banner and no skipped= counter bump, while the
      # play's own tasks after the role keep running).
      status, output = run_playbook("test-meta-end-role-quick.yml", [] of String)

      status.success?.must_equal(true)
      output.must_include("role task one ran")
      # The post-end_role role task: silently consumed - no banner, no
      # result, no recap counter.
      output.wont_include("role task three")
      # The play's own task after the role still runs.
      output.must_include("play task after role")
      output.must_include("ok=2")
    end

    it "meta: end_role outside a role aborts the run with Ansible's parse error" do
      # Ansible rejects end_role at parse time wherever the role
      # context is absent (helpers.py's load_list_of_tasks), rc=4 -
      # verified live against ansible-core 2.19.4, including that a
      # when: false guard does NOT save it.
      tmp = File.tempname("meta-end-role-outside", ".yml")
      File.write(tmp, <<-YAML)
        - name: end_role outside a role
          hosts: localhost
          gather_facts: false
          tasks:
            - name: end the role
              ansible.builtin.meta: end_role
        YAML
      begin
        status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
        status.exit_code.must_equal(4)
        output.must_include("Cannot execute 'end_role' from outside of a role")
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "meta: reset_connection lets execution continue and counts in no recap bucket" do
      # Ansible's result is a META: vv line only (msg "reset
      # connection", changed: False) - no recap bucket, execution
      # continues. Connection dropping itself is exercised live (it needs
      # real daemons); the task-flow contract is what a spec can pin.
      tmp = File.tempname("meta-reset-connection", ".yml")
      File.write(tmp, <<-YAML)
        - name: reset connection smoke test
          hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: reset the connection
              ansible.builtin.meta: reset_connection

            - name: after the reset
              ansible.builtin.debug:
                msg: "reached after reset_connection"
        YAML
      begin
        status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
        status.success?.must_equal(true)
        output.must_include("reached after reset_connection")
        output.must_include("ok=1")
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "reports an unsupported meta action instead of treating it as a no-op" do
      # A meta action Ansible does not recognize fails the RUN at
      # strategy time - not at parse, and not as a silent no-op that
      # would change what the playbook means. Live-verified against
      # ansible-core 2.19.11: the PLAY/TASK banners print, then the
      # strategy's own AnsibleError surfaces as "[ERROR]: invalid meta
      # action requested: frobnicate" on stderr with the task's Origin
      # block, rc 1, and NO recap (the raise happens before any task
      # result exists, so ignore_errors: never applies - it is not the
      # per-task "Warning: Skipping task" degradation either).
      tmp = File.tempname("meta-unsupported", ".yml")
      File.write(tmp, <<-YAML)
        - name: unsupported meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: frobnicate
        YAML
      begin
        status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
        output.must_include("TASK [frobnicate]")
        output.must_include("[ERROR]: invalid meta action requested: frobnicate")
        output.must_include("Origin: ")
        # and the task genuinely did not run
        output.wont_include("frobnicate the florb")
        # no recap - the run aborted before it could be printed
        output.wont_include("PLAY RECAP")
        status.success?.must_equal(false)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "reports a null/mapping meta value as the literal None at strategy time" do
      # Ansible reads the meta action from the task args' _raw_params
      # (task.py's _get_meta): a null value, an empty string, or a
      # mapping (`meta: {free_form: noop}` - the generator's happy shape)
      # leaves _raw_params unset, and the strategy reports the action as
      # the literal None - banners first, then "[ERROR]: invalid meta
      # action requested: None" on stderr with the Origin, rc 1, no
      # recap (live-verified vs 2.19.11). Not a parse-time skip.
      tmp = File.tempname("meta-null", ".yml")
      File.write(tmp, <<-YAML)
        - name: null meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta:
                free_form: noop
        YAML
      begin
        status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
        output.must_include("PLAY [null meta]")
        output.must_include("TASK [frobnicate]")
        output.must_include("[ERROR]: invalid meta action requested: None")
        output.wont_include("Warning: Skipping")
        output.wont_include("PLAY RECAP")
        status.success?.must_equal(false)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "reports an unsupported meta action even when the task's when: is false" do
      # Ansible's _execute_meta only reaches _evaluate_conditional from
      # inside its recognized branches, so an unrecognized action raises
      # before the task's own when: is looked at: the TASK banner prints
      # and the run aborts with the invalid-action [ERROR], rc 1 and no
      # recap - never a "skipping:" line (live-verified vs 2.21.6 with
      # `meta: flush_handlers_bogus` under a false when: plus
      # ignore_errors:, issue #1233's generated shape).
      tmp = File.tempname("meta-unsupported-when-false", ".yml")
      File.write(tmp, <<-YAML)
        - name: unsupported meta under a false when
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: frobnicate
              ignore_errors: true
              when: false
        YAML
      begin
        status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
        output.must_include("TASK [frobnicate]")
        output.must_include("[ERROR]: invalid meta action requested: frobnicate")
        output.must_include("Origin: ")
        output.wont_include("skipping:")
        output.wont_include("PLAY RECAP")
        status.success?.must_equal(false)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "reports an unsupported meta action inside a when:-false block" do
      # The block's condition is inherited onto each child, but real still
      # reaches the child meta task's own action check before any
      # conditional handling: the child's TASK banner prints, then the
      # invalid-action [ERROR] aborts the run - no skipping line for it
      # and no recap (live-verified vs 2.21.6).
      tmp = File.tempname("meta-unsupported-block", ".yml")
      File.write(tmp, <<-YAML)
        - name: unsupported meta under a false block
          hosts: testservers
          gather_facts: false
          tasks:
            - name: gated block
              when: false
              block:
                - name: frobnicate
                  ansible.builtin.meta: frobnicate
        YAML
      begin
        status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
        output.must_include("TASK [frobnicate]")
        output.must_include("[ERROR]: invalid meta action requested: frobnicate")
        output.must_include("Origin: ")
        output.wont_include("skipping:")
        output.wont_include("PLAY RECAP")
        status.success?.must_equal(false)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "warns on stderr when pause would prompt with a non-interactive stdin" do
      # Ansible 2.19.11, live-verified with stdin from /dev/null: `pause: {}`
      # (no duration - the action always prompts for Enter) raises
      # AnsiblePromptNoninteractive, the action warns ONCE globally
      # (Display deduplicates warnings) and continues immediately - the
      # task is ok. Krikri never blocks on stdin, so it must still emit
      # the warning its behavior implies.
      tmp = File.tempname("pause-noninteractive", ".yml")
      File.write(tmp, <<-YAML)
        - name: pause without duration
          hosts: localhost
          gather_facts: false
          tasks:
            - name: wait for enter
              ansible.builtin.pause: {}
        YAML
      begin
        status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
        output.must_include(
          "[WARNING]: Not waiting for response to prompt as stdin is not interactive")
        output.must_include("ok: [localhost]")
        status.success?.must_equal(true)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "refuses a non-string free-form meta value at playbook-load time" do
      # Ansible's mod_args refuses a non-string, non-mapping free-form value
      # when loading the playbook - "[ERROR]: unexpected parameter type
      # in action: <class 'ansible.module_utils._internal._datatag.
      # _AnsibleTaggedInt'>", rc 4, no banners (live-verified vs 2.19.11).
      tmp = File.tempname("meta-int", ".yml")
      File.write(tmp, <<-YAML)
        - name: int meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: 5
        YAML
      begin
        status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
        output.must_include("[ERROR]: unexpected parameter type in action: " \
                            "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
        output.must_include("Origin: ")
        output.wont_include("PLAY [")
        status.exit_code.must_equal(4)
      ensure
        File.delete(tmp) rescue nil
      end
    end

    it "meta: refresh_inventory re-reads a dynamic inventory script without adding hosts to the current play" do
      # Ansible's own doc, verified live: "neither refresh_inventory
      # nor add_host add hosts to the hosts the current play iterates
      # over" - only a LATER play's own hosts: pattern match sees newly-
      # appeared hosts. The dynamic inventory script here reports 1 host
      # normally, 2 once a marker file exists - play 1 creates that
      # marker then refreshes, but must still only see the original
      # host; play 2 must see both.
      script = File.tempname("dynamic-inventory-refresh", ".sh")
      marker = File.tempname("dynamic-inventory-refresh-marker")
      File.delete(marker) rescue nil
      File.write(script, <<-SH)
        #!/bin/sh
        if [ -f #{marker} ]; then
          echo '{"all":{"hosts":["hostone","hosttwo"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"},"hosttwo":{"ansible_connection":"local"}}}}'
        else
          echo '{"all":{"hosts":["hostone"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"}}}}'
        fi
        SH
      File.chmod(script, 0o755)

      tmp = File.tempname("meta-refresh-inventory", ".yml")
      File.write(tmp, <<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: create marker
              ansible.builtin.file:
                path: #{marker}
                state: touch
              delegate_to: localhost
            - name: refresh
              ansible.builtin.meta: refresh_inventory
            - name: play1 saw it
              ansible.builtin.debug:
                msg: "play1 saw {{ inventory_hostname }}"
        - hosts: all
          gather_facts: false
          tasks:
            - name: play2 saw it
              ansible.builtin.debug:
                msg: "play2 saw {{ inventory_hostname }}"
        YAML
      begin
        status, output = run_tmp_playbook(tmp, script)

        status.success?.must_equal(true)
        output.must_include("play1 saw hostone")
        output.wont_include("play1 saw hosttwo")
        output.must_include("play2 saw hostone")
        output.must_include("play2 saw hosttwo")
      ensure
        File.delete(tmp) rescue nil
        File.delete(script) rescue nil
        File.delete(marker) rescue nil
      end
    end

    it "meta: noop/refresh_inventory/reset_connection warn that a when: is unsupported and still take effect" do
      # Ansible's strategy reads these three actions' `when:` only to warn
      # ("<action> task does not support when conditional"); it never
      # evaluates it, so a false - or an undefined-variable - conditional
      # neither skips the task nor fails the run, and a gated
      # refresh_inventory still re-reads the inventory. Live-verified
      # against ansible-core 2.21.6 with a dynamic inventory script that
      # only reports the second host once the marker exists (plays 2's own
      # host list then sees it, exactly like the ungated case).
      script = File.tempname("dynamic-inventory-meta-when", ".sh")
      marker = File.tempname("dynamic-inventory-meta-when-marker")
      File.delete(marker) rescue nil
      File.write(script, <<-SH)
        #!/bin/sh
        if [ -f #{marker} ]; then
          echo '{"all":{"hosts":["hostone","hosttwo"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"},"hosttwo":{"ansible_connection":"local"}}}}'
        else
          echo '{"all":{"hosts":["hostone"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"}}}}'
        fi
        SH
      File.chmod(script, 0o755)

      tmp = File.tempname("meta-when-unsupported", ".yml")
      File.write(tmp, <<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: create marker
              ansible.builtin.file:
                path: #{marker}
                state: touch
              delegate_to: localhost
            - name: noop gated by a false when
              ansible.builtin.meta: noop
              when: false
            - name: refresh gated by an undefined-variable when
              ansible.builtin.meta: refresh_inventory
              when: meta_when_undefined_var
            - name: reset gated by a false when
              ansible.builtin.meta: reset_connection
              when: false
            - name: flush handlers with a when (supported, no warning)
              ansible.builtin.meta: flush_handlers
              when: true
            - name: after the meta tasks
              ansible.builtin.debug:
                msg: still running
        - hosts: all
          gather_facts: false
          tasks:
            - name: play2 view
              ansible.builtin.debug:
                msg: "play2 saw {{ inventory_hostname }}"
        YAML
      begin
        status, output = run_tmp_playbook(tmp, script)

        status.success?.must_equal(true)
        output.must_include("[WARNING]: noop task does not support when conditional")
        output.must_include("[WARNING]: refresh_inventory task does not support when conditional")
        output.must_include("[WARNING]: reset_connection task does not support when conditional")
        output.wont_include("flush_handlers task does not support when conditional")
        output.wont_include("Error while evaluating conditional")
        output.wont_include("skipping:")
        output.must_include("still running")
        output.must_include("play2 saw hostone")
        output.must_include("play2 saw hosttwo")
      ensure
        File.delete(tmp) rescue nil
        File.delete(script) rescue nil
        File.delete(marker) rescue nil
      end
    end

    it "rejects an unknown gathering mode" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "bogus"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("--gathering must be 'implicit', 'explicit' or 'smart'")
    end
  end

  it "--forks 1 (one-host-at-a-time) produces the same content as the --forks 5 default's parallel fan-out" do
    default_status, default_output = run_playbook(
      "test-forks-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )
    forks1_status, forks1_output = run_playbook(
      "test-forks-quick.yml",
      ["--forks", "1"],
      inventory: MULTI_LOCAL_INVENTORY
    )

    default_status.success?.must_equal(true)
    forks1_status.success?.must_equal(true)

    # Compared as a multiset of lines, not byte-for-byte: each host's block
    # prints when that host finishes, so line order can differ. What must
    # not change with --forks is WHAT happened - every line, once.
    forks1_output.lines.sort!.must_equal(default_output.lines.sort!)
  end

  it "--forks N runs every host per task, still runs run_once: only on the first host, and keeps each host's output un-interleaved" do
    status, output = run_playbook(
      "test-forks-quick.yml",
      ["--forks", "5"],
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    # Every host actually ran the plain (non-run_once) task.
    output.must_include("changed: [web1]")
    output.must_include("changed: [web2]")
    # run_once: still only executes on the first host under --forks -
    # task_forkable? excludes it from the parallel fan-out entirely.
    output.scan("changed: [web1]").size.must_equal(2) # the plain task + run_once
    output.scan("changed: [web2]").size.must_equal(1) # the plain task only
    # ...but its registered result is still visible from both hosts.
    output.scan("once_result changed=True").size.must_equal(2)
    output.scan("cmd_result changed=True").size.must_equal(2)
    # Both hosts discover their interpreter on this first module contact,
    # exactly as real ansible does: one warning per host, never a single
    # one for whichever host happened to run first (issue #2699).
    output.scan("is using the discovered Python interpreter").size.must_equal(2)
    # Each host's own lines stay together, never interleaved mid-task by
    # the concurrent fan-out; either completion order is correct, so the
    # two host result lines must be adjacent. The per-host discovery
    # warning is stderr output that real also emits around those results,
    # so it is not part of either host's block.
    result_output = output.lines
      .reject(&.includes?("is using the discovered Python interpreter"))
      .join("\n")
    adjacent = result_output.includes?("changed: [web1]\nchanged: [web2]") ||
               result_output.includes?("changed: [web2]\nchanged: [web1]")
    adjacent.must_equal(true)
    output.must_include("forks smoke test complete!")
  end

  it "loads group_vars/all.yml, group_vars/<group>.yml, and host_vars/<host>.yml from beside the inventory file" do
    status, output = run_playbook(
      "test-group-host-vars-quick.yml",
      [] of String,
      inventory: File.join(__DIR__, "..", "fixtures", "group_host_vars", "inventory.ini")
    )

    status.success?.must_equal(true)
    output.must_include("datacenter=dc1 role=webserver app_version=1.2.3")
    output.must_include("group_vars / host_vars smoke test complete!")
  end

  it "runs async: tasks in the background, blocks for poll: > 0, and lets async_status: poll a poll: 0 job to completion" do
    # The playbook's job files go under $HOME/.ansible_async
    # (AsyncJobs::DIR is a require-time constant of the child). The real
    # ~/.ansible_async is host-wide - the async_jobs unit specs'
    # cleanup_all sweep, or any other process running this suite, wipes it
    # - so the child gets its own per-test HOME and nothing else can touch
    # its jobs.
    home = PluginSpecHelper.tmp_path("home")
    Dir.mkdir_p(home)
    status, output = run_playbook(
      "test-async-quick.yml",
      [] of String,
      inventory: TESTSERVERS_LOCAL_INVENTORY,
      env: {"HOME" => home}
    )

    status.success?.must_equal(true)
    # poll: > 0 blocks and returns the real (finished) module result -
    # ansible-core 2.19.11 renders its registered .finished as the
    # JSON boolean True (live-verified), not the integer 1.
    output.must_include("polled_result finished=True changed=True")
    # ansible's async_status poll loop prints a POLL line for each tick
    # that finds the job unfinished and an OK line when it finishes
    # successfully - the sleep 2 / poll 1 fixture task yields at least one
    # of each (how many POLL ticks it gets depends on scheduling).
    output.must_match(/ASYNC POLL on localhost: jid=\S+ started=True finished=False/)
    output.must_match(/ASYNC OK on localhost: jid=\S+/)
    # poll: 0 returns immediately with a job id and no "Job started"
    # console line; the registered fire-and-forget result is
    # {ansible_job_id, changed: true, failed: false, finished: false,
    # results_file, started: true}.
    output.must_include("\"finished\": false")
    output.must_include("\"results_file\"")
    # async_status: eventually sees the fire-and-forget job finish.
    output.must_include("job_result finished=True")
    output.must_include("async / poll / async_status smoke test complete!")
  end

  it "detects an executable inventory file as a dynamic inventory script and uses its --list JSON output" do
    status, output = run_playbook(
      "test-dynamic-inventory-quick.yml",
      [] of String,
      inventory: File.join(__DIR__, "..", "fixtures", "dynamic_inventory", "inventory.sh")
    )

    status.success?.must_equal(true)
    output.must_include("ok: [dynhost1]")
    output.must_include("connection=local")
    output.must_include("dynamic inventory smoke test complete!")
  end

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
      output = IO::Memory.new
      Process.run(adhoc, ["localhost", "-c", "local", "-i", LOCALHOST_LOCAL_INVENTORY, "-m", "community.mysql." + module_name, "-a", module_args],
        output: output, error: output, chdir: PROJECT_ROOT)
      output.to_s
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

  it "skips a same-user become entirely, matching Ansible, and rejects an invalid become_user without shelling out" do
    # The unit spec that wipes this user's staging tree mid-run
    # (plugin_manager_local_connection_test) takes the same cross-process
    # staging lock, whose mutex also serializes the two in this process:
    # without it, that wipe landed between this run's staging copy and the
    # mode assertion below (or the exec itself) under the full suite's
    # parallel load (issue #2681). This describe is not exclusive!, so a
    # process-local tag could not help - the wiper runs in a sibling shard.
    PluginSpecHelper.with_ssm_staging_lock do
      inventory = TESTSERVERS_LOCAL_INVENTORY
      status, output = run_playbook("test-become-quick.yml", [] of String, inventory: inventory)

      status.success?.must_equal(true, output)
      output.must_include("bad_user_failed=True")

      # become_user: the user already running this process is not wrapped
      # in sudo (Ansible's BECOME_ALLOW_SAME_USER gate), so SUDO_USER is
      # never set in the child. Its debug callback JSON-escapes the msg
      # value, so the empty trailing var ends at the closing quote.
      output.must_match(/current_user=\S+ became_sudo_user="/m)
      output.must_include("become smoke test complete!")

      # ANSIBLE_BECOME_ALLOW_SAME_USER is Ansible's own opt-out from
      # that gate, and forcing it back on is what still exercises the sudo
      # wrapping itself: sudo always sets SUDO_USER in the child when it
      # actually wraps a command, so this only passes if become: really
      # executed the plugin through sudo - not a no-op that happened not to
      # error.
      status, forced = run_playbook(
        "test-become-quick.yml", [] of String, inventory: inventory,
        env: {"ANSIBLE_BECOME_ALLOW_SAME_USER" => "1"}
      )

      status.success?.must_equal(true, forced)
      match = forced.match(/current_user=(\S+) became_sudo_user=([^\s"]+)/)
      match.wont_be_nil
      captures = (match || raise "unexpected nil")
      captures[1].must_equal(captures[2])

      # A become: task stages a world-traversable copy of the plugin binary
      # in PluginManager.remote_plugin_dir (per-user, mode 0755) so sudo can
      # execute it even when the install tree is not traversable.
      current_user = captures[1]
      staged_command_plugin = File.join(Krikri::PluginManager.remote_plugin_dir(current_user), "command")
      File.exists?(staged_command_plugin).must_equal(true)
      (File.info(staged_command_plugin).permissions.value & 0o777).must_equal(0o755)
    end
  end

  it "keeps register:/set_fact:/include_vars: visible across tasks, and role_defaults from leaking past their own role, through build_vars_context's per-host caching" do
    # build_vars_context caches its per-host-invariant inputs (baseA:
    # play_vars/host.vars/registered_vars; baseB: included_vars/facts/
    # host-magic) behind a shared generation counter. This exercises
    # every invalidation path on one host: register:/set_fact:/
    # include_vars: visible on the very next task, a role's
    # role_defaults visible during that role but gone immediately
    # afterward (per-TASK, not part of either cached base), and all
    # earlier values still correct after the role ran.
    status, output = run_playbook(
      "test-vars-context-cache-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("reg=registered-value")
    output.must_include("fact=from-set-fact")
    output.must_include("included=from-os-family-file")
    output.must_include("after_role_default=MISSING")
    output.must_include("still_visible=reg:registered-value fact:from-set-fact included:from-os-family-file")
    output.must_include("vars_context cache invalidation smoke test complete!")
  end

  it "resolves hostvars['other_host'] to that OTHER host's own inventory vars, both bracket and dot syntax" do
    # hostvars resolves every inventory host's own vars, not just hosts the
    # current play targets, via both bracket and dot syntax.
    status, output = run_playbook(
      "test-hostvars-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("h2_via_bracket=from_h2")
    output.must_include("h2_via_dot=from_h2")
    output.must_include("h1_via_hostvars=from_h1")
    output.must_include("hostvars smoke test complete!")
  end

  it "exposes an implicit hostvars['localhost'] even when the play targets another host" do
    # ansible-core always synthesizes an implicit localhost pseudo-host;
    # any play can read hostvars['localhost'] even when targeting other
    # hosts, and the implicit entry has no inventory_file.
    status, output = run_playbook(
      "test-implicit-localhost-hostvars-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("implicit localhost hostvars smoke test complete!")
  end

  it "serves a delegate_to: localhost delegate_facts: fact through the implicit hostvars['localhost'] entry" do
    # Issue #755: a fact written to the implicit localhost via
    # delegate_to: localhost + delegate_facts: true is visible through
    # hostvars['localhost'] on the next task.
    status, output = run_playbook(
      "test-implicit-localhost-delegate-facts-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include(%("msg": "hello"))
    output.must_include("implicit localhost delegated facts smoke test complete!")
  end

  it "keeps an explicitly inventory-defined localhost's real vars over the implicit entry" do
    # The other half of Ansible's implicit-localhost contract: when the
    # inventory DOES define localhost, its real entry wins and the
    # synthesized one must not clobber it (verified live against
    # ansible-core 2.19.11 with an identical inventory).
    status, output = run_playbook(
      "test-explicit-localhost-hostvars-quick.yml",
      [] of String,
      inventory: explicit_localhost_plus_h1_inventory
    )

    status.success?.must_equal(true)
    output.must_include("explicit localhost hostvars smoke test complete!")
  end

  it "reflects a register:/set_fact:/meta: clear_facts done by one host in another host's hostvars[...] on the very next task" do
    # build_hostvars/build_groups are memoized behind a generation counter
    # bumped on @facts/@registered_vars mutations, so cross-host reads
    # reflect earlier register:/set_fact:/clear_facts in the same play.
    status, output = run_playbook(
      "test-hostvars-cache-invalidation-quick.yml",
      [] of String,
      inventory: hostvars_inventory_file
    )

    status.success?.must_equal(true)
    output.must_include("got_register=dynamic_h1_value")
    output.must_include("got_fact=fact_value_one")
    output.must_include("cleared=True")
    output.must_include("hostvars cache invalidation smoke test complete!")
  end

  it "resolves groups['group_name'] to that group's member host names, incl. the synthesized 'all'" do
    # groups is populated from the inventory, including the synthesized 'all'
    # group, with member host names.
    status, output = run_playbook(
      "test-groups-quick.yml",
      [] of String,
      inventory: MULTI_LOCAL_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include(%(multilocal_members=['web1', 'web2']))
    output.must_include(%(all_members=['web1', 'web2']))
    output.must_include("groups smoke test complete!")
  end

  it "recovers a failed block: via rescue:, always runs always:, and the play continues" do
    status, output = run_playbook("test-error-handling-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("block was rescued")
    output.must_include("always runs whether the block failed or not")
    output.must_include("play continues past a rescued block")
    output.must_include("error handling smoke test complete!")
    output.wont_include("SHOULD NOT APPEAR")
    # A successfully-rescued failure shouldn't count against the play.
    output.must_include("rescued=1")
    output.wont_include("failed=1")
  end

  it "halts the rest of the play when a block: fails with no rescue:, but always: still runs, and the process exits non-zero" do
    status, output = run_playbook("test-error-handling-unrescued.yml", [] of String)

    status.success?.must_equal(false)
    output.must_include("always runs regardless")
    output.wont_include("SHOULD NOT APPEAR")
    output.must_include("failed=1")
  end

  it "finds its plugins when invoked from a directory other than its own checkout" do
    # Plugins are located relative to the binary, not the cwd, so running
    # from any other directory works.
    status, output = run_playbook("test-debug-quick.yml", ["--check"], chdir: spec_tmp_path)

    status.success?.must_equal(true)
    output.wont_include("Plugin binary not found")
    output.must_include("PLAY RECAP")
  end

  it "runs a plugin against a host with no explicit ansible_user= (regression: Host.from_json crashed on a JSON-null user)" do
    # test/fixtures/inventory.ini is empty, so "localhost" always takes the
    # separate "implicit localhost" path in InventoryParser#get_hosts,
    # which unconditionally defaults a non-nil user - it never exercises a
    # Host whose user is genuinely nil. An explicitly-declared
    # `localhost ansible_connection=local` (no ansible_user=) does, and is
    # a completely ordinary, common inventory line in the real world.
    status, output = run_playbook("test-debug-quick.yml", [] of String, inventory: EXPLICIT_LOCALHOST_INVENTORY)

    status.success?.must_equal(true)
    output.wont_include("Cast from Nil to String failed")
    output.wont_include("Failed to parse plugin output")
  end

  it "skips plays whose hosts pattern matches nothing in the inventory" do
    status, output = run_playbook("test-command.yml")

    status.success?.must_equal(true)
    # ansible-playbook prints a bare "skipping: no hosts matched" line
    # under the PLAY banner.
    output.must_include("skipping: no hosts matched")
  end

  it "--limit restricts a hosts: all play to just the named host, not every matching host" do
    # --limit restricts a hosts: all play to the named host.
    status, output = run_playbook(
      "test-limit-hosts.yml",
      ["--limit", "hosttwo"],
      inventory: TWO_LOCAL_HOSTS_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("ran on hosttwo")
    output.wont_include("ran on hostone")
  end

  it "fires a handler notified by a block: itself when a nested task (with no notify: of its own) changes" do
    # A handler notified by the enclosing block: task fires when a nested
    # task without its own notify: changes.
    status, output = run_playbook("test-block-notify-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("RUNNING HANDLER")
    output.must_include("handler fired")
  end

  it "parses connection: on a task separately from delegate_to:, and exposes it as ansible_connection for that task" do
    # connection: (distinct from delegate_to: - it changes HOW the task's
    # module runs, not WHICH host's vars/facts apply) is parsed and exposed
    # as ansible_connection for that task. Both hosts here are already
    # local-connection, so this proves parsing/threading, not overriding an
    # otherwise-remote host.
    status, output = run_playbook(
      "test-connection-local-quick.yml",
      [] of String,
      inventory: TWO_LOCAL_HOSTS_INVENTORY
    )

    status.success?.must_equal(true)
    output.must_include("connection is local")
  end

  it "doesn't crash a task whose when: skips it, even when its own task-level vars: would raise if evaluated (render_task_vars laziness)" do
    # Task-level vars: are rendered lazily, only if when: does not skip the
    # task, so a raising vars: expression does not crash a skipped task.
    status, output = run_playbook("test-task-vars-lazy-quick.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("SUCCESS")
    output.wont_include("should never print")
  end

  # Ansible aborts the run at the notifying task, prints one
  # "[ERROR]: The requested handler ... was not found in either the main
  # handlers list nor in the listening handlers list" line and exits 1
  # with no PLAY RECAP - but ONLY when the notification actually fires.
  # Every expectation here was verified against ansible-core 2.19.4
  # running the equivalent playbook, including the exit codes.
  describe "notify: naming a nonexistent handler" do
    it "aborts the run with rc=1 when a CHANGED task notifies it" do
      write_notify_playbook("notify_missing_changed.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: changes and notifies a missing handler
              ansible.builtin.command: echo hi
              notify: no_such_handler
            - name: after
              ansible.builtin.debug:
                msg: should never be reached
          handlers:
            - name: real handler
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_changed.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'no_such_handler' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("should never be reached")
      output.wont_include("PLAY RECAP")
    end

    it "does not abort when the notifying task is unchanged - Ansible notifies nothing" do
      write_notify_playbook("notify_missing_unchanged.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: does not change but notifies a missing handler
              ansible.builtin.debug:
                msg: nochange
              notify: no_such_handler
            - name: after
              ansible.builtin.debug:
                msg: reached
          handlers:
            - name: real handler
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_unchanged.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("reached")
      output.wont_include("was not found in either")
    end

    it "does not abort when the notifying task is skipped by its when:" do
      write_notify_playbook("notify_missing_skipped.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: skipped, notifies a missing handler
              ansible.builtin.command: echo hi
              when: false
              notify: no_such_handler
            - name: after
              ansible.builtin.debug:
                msg: reached
          handlers:
            - name: real handler
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_skipped.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("reached")
      output.wont_include("was not found in either")
    end

    # A looped task's templated notify resolves per item with the loop var
    # bound, not once against the task-level context.
    it "resolves a looped task's templated notify per item" do
      write_notify_playbook("notify_looped_templated.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: looped task with an item-templated notify
              ansible.builtin.command: echo hi
              loop:
                - a
                - b
              notify: "Restart {{ item }}"
          handlers:
            - name: Restart a
              ansible.builtin.debug:
                msg: restarted a
            - name: Restart b
              ansible.builtin.debug:
                msg: restarted b
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_templated.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("RUNNING HANDLER [Restart a]")
      output.must_include("RUNNING HANDLER [Restart b]")
      output.wont_include("was not found in either")
    end

    # Real's per-item notify shape, verified live vs 2.19.11: a
    # when:-false item's early return carries no _ansible_notify, so only
    # the executed item's rendered name is ever notified.
    it "does not notify a looped task's when:-false item's rendered name" do
      write_notify_playbook("notify_looped_when_skipped.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: looped task with an item-templated notify, one item gated off
              ansible.builtin.command: echo hi
              loop:
                - a
                - b
              when: item == 'a'
              notify: "Restart {{ item }}"
          handlers:
            - name: Restart a
              ansible.builtin.debug:
                msg: restarted a
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_when_skipped.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("RUNNING HANDLER [Restart a]")
      output.wont_include("RUNNING HANDLER [Restart b]")
      output.wont_include("was not found in either")
    end

    # A rendered per-item name matching no handler aborts with the
    # RENDERED name in the error (real 2.19.11: "The requested handler
    # 'Restart b' was not found..."), not the raw template text.
    it "aborts with the rendered name when a looped item's notify matches no handler" do
      write_notify_playbook("notify_looped_missing.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: looped task with an item-templated notify, second name undefined
              ansible.builtin.command: echo hi
              loop:
                - a
                - b
              notify: "Restart {{ item }}"
          handlers:
            - name: Restart a
              ansible.builtin.debug:
                msg: restarted a
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_missing.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'Restart b' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("Restart undefined")
      output.wont_include("PLAY RECAP")
    end

    it "catches a bad notify inside an include_tasks:-loaded file, which no parse-time sweep can see" do
      # A bad notify inside an include_tasks:-loaded file aborts the whole
      # run, not a per-task "Failed to load included tasks" failure.
      write_notify_playbook("notify_missing_inner.yml", <<-YAML)
        - name: inner changes and notifies a missing handler
          ansible.builtin.command: echo hi
          notify: restart apache
        YAML

      write_notify_playbook("notify_missing_include.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: include it
              ansible.builtin.include_tasks: notify_missing_inner.yml
            - name: after
              ansible.builtin.debug:
                msg: should never be reached
          handlers:
            - name: Restart httpd
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_include.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'restart apache' was not found")
      output.wont_include("Failed to load included tasks")
      output.wont_include("should never be reached")
    end

    it "accepts a notify: that matches a handler's listen: topic" do
      write_notify_playbook("notify_listen_topic.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: notify a listen topic
              ansible.builtin.command: echo hi
              notify: webserver restarted
          handlers:
            - name: restart httpd
              listen: webserver restarted
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_listen_topic.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.wont_include("was not found in either")
    end

    it "accepts a notify: whose matching handler's own name: is a template" do
      write_notify_playbook("notify_templated_handler.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          vars:
            svc: httpd
          tasks:
            - name: notify the rendered name
              ansible.builtin.command: echo hi
              notify: "Restart httpd"
          handlers:
            - name: "Restart {{ svc }}"
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_templated_handler.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.wont_include("was not found in either")
    end

    it "rejects a role-qualified notify: whose qualifier is not the handler's own role (#3501, live vs 2.21.6)" do
      # Ansible's search set is {bare name, "<own role> : <name>"} only:
      # "some_role : restart httpd" against a play handler matches
      # nothing and aborts with the not-found error (rc=1, no recap).
      write_notify_playbook("notify_role_qualified.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: notify role-qualified
              ansible.builtin.command: echo hi
              notify: "some_role : restart httpd"
          handlers:
            - name: restart httpd
              ansible.builtin.debug:
                msg: h
        YAML

      status, output = run_playbook(
        spec_tmp_path("notify_role_qualified.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'some_role : restart httpd' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("PLAY RECAP")
    end
  end

  it "exits non-zero and reports the error for an invalid playbook" do
    bad_playbook = spec_tmp_path("invalid.yml")
    File.write(bad_playbook, "not: a: valid: playbook: [")

    status, output = run_playbook(spec_tmp_path("invalid.yml"))

    status.success?.must_equal(false)
    # YAML syntax errors use ansible-playbook's "[ERROR]: YAML parsing
    # failed:" shape, see YamlSyntaxError#render.
    output.must_include("[ERROR]: YAML parsing failed:")
    output.must_include("Origin: ")
    status.exit_code.must_equal(4)

    File.delete(bad_playbook)
  end
end

describe "a notified handler with an empty loop: source" do
  it "is counted as skipped, not ok, matching ansible-playbook" do
    # A handler with an empty loop: source is skipped ("skipping:") and
    # counted as skipped= rather than ok=.
    write_notify_playbook("empty_loop_handler_skipped.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: notify a handler with nothing to loop over
            ansible.builtin.command: echo hi
            notify: reload things
        handlers:
          - name: reload things
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ [] }}"
      YAML

    status, output = run_playbook(
      spec_tmp_path("empty_loop_handler_skipped.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(0)
    output.must_include("HANDLER [reload things]")
    output.must_include("skipping: [localhost]")
    output.must_include("ok=1")
    output.must_include("skipped=1")
  end
end

describe "a task combining a module with a pre-2.0 legacy directive" do
  it "aborts the whole run with 'conflicting action statements', matching ansible-playbook" do
    # A task combining a module with a pre-2.0 legacy directive fails as a
    # parser error (rc=4, "conflicting action statements: ...") before any
    # task runs.
    write_notify_playbook("conflicting_action_statements.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: an old task with a removed legacy directive
            shell: echo hi
            always_run: true
      YAML

    status, output = run_playbook(
      spec_tmp_path("conflicting_action_statements.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(4)
    output.must_include("[ERROR]: conflicting action statements: shell, always_run")
    output.wont_include("PLAY RECAP")
  end
end

describe "a loop_control: loop_var: name in a registered result's own results list" do
  it "is exposed under the custom name too, not just the default 'item'" do
    # A loop_control: loop_var: name is present in each registered result
    # dict under that custom name, not only "item".
    write_notify_playbook("loop_var_in_registered_results.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: loop with a custom loop_var, registered
            ansible.builtin.debug:
              msg: "{{ path }}"
            loop:
              - a
              - b
            loop_control:
              loop_var: path
            register: looped
          - name: assert the custom name is present in each registered result
            ansible.builtin.assert:
              that:
                - looped.results | map(attribute='path') | list == ['a', 'b']
      YAML

    status, output = run_playbook(
      spec_tmp_path("loop_var_in_registered_results.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(0)
    output.wont_include("FAILED")
  end
end

# Once a host fails a task and is halted, ansible-playbook ends the play
# there: it does not keep printing "TASK [...]" banners for later tasks,
# since no host is left to run them against.
describe "a halted host after a task failure" do
  it "stops printing TASK banners for tasks after the failure, matching ansible-playbook" do
    write_notify_playbook("halted_host_no_more_banners.yml", <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: this one fails
            ansible.builtin.fail:
              msg: boom
          - name: should never be reached
            ansible.builtin.debug:
              msg: should never be reached
      YAML

    status, output = run_playbook(
      spec_tmp_path("halted_host_no_more_banners.yml"),
      [] of String,
      inventory: EXPLICIT_LOCALHOST_INVENTORY,
    )

    status.exit_code.must_equal(2)
    output.must_include("TASK [this one fails]")
    output.wont_include("TASK [should never be reached]")
    output.wont_include("should never be reached")
  end

  # Skipped block children keep their "role : " banner prefix, and a skipped
  # named meta: task is excluded from the recap skipped=.
  it "keeps the role prefix on skipped block children and keeps skipped meta out of the recap" do
    status, output = run_playbook("test-block-skip-prefix.yml")

    status.success?.must_equal(true)
    output.must_include("TASK [block_skip_prefix : Broadcast uninstall signal]")
    output.must_include("TASK [block_skip_prefix : Flush handlers]")
    # only the command task is counted; the skipped meta is not
    output.must_match(/skipped=1/)
  end

  # Skipped block children reached straight from a role's tasks keep the
  # role prefix on their TASK banners too.
  it "keeps the role prefix on skipped block children reached straight from a role's tasks" do
    status, output = run_playbook("test-block-skip-prefix-role.yml")

    status.success?.must_equal(true)
    output.must_include("TASK [skip_block_role_prefix : skipped child]")
    # a block that actually RAN keeps its prefix too (guard against a
    # "fix" that just always adds the prefix on the skip path)
    output.must_include("TASK [skip_block_role_prefix : running child]")
  end
end

describe "an unarchive with a bare relative src" do
  # A bare relative unarchive: src: resolves against the role's files/ dir
  # and is transferred; runs without --check and needs local tar. The role
  # uses a fresh self-cleaning scratch dest, so a run reports changed=True.
  it "resolves a bare relative unarchive src against the role's files/ dir" do
    status, output = run_playbook("test-unarchive-role-files.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("changed=True failed=False")
  end
end

describe "a role-relative copy: src: with a trailing slash" do
  # Issue #739: a trailing "/" on copy: src: copies the directory's contents
  # directly into dest, never into a nested subdir; runs without --check
  # twice and asserts changed then ok.
  it "copies the contents into dest itself and reports ok on the warm run" do
    tmp = spec_tmp_path("copy-dir-trailing-slash")
    FileUtils.rm_rf(tmp)
    role = File.join(tmp, "roles", "copy_dir_trailing_slash")
    Dir.mkdir_p(File.join(role, "tasks"))
    Dir.mkdir_p(File.join(role, "files"))
    File.write(File.join(role, "files", "server.conf"), "server test config\n")
    File.write(File.join(role, "files", "server.key"), "fake key bytes\n")
    dest = File.join(tmp, "ssl")
    File.write(File.join(role, "tasks", "main.yml"), <<-YAML)
      ---
      - name: Make SSL directory
        ansible.builtin.file:
          path: #{dest}
          state: directory
          mode: "0755"

      - name: Copy SSL key to directory
        ansible.builtin.copy:
          src: files/
          dest: #{dest}
      YAML
    playbook = File.join(tmp, "play.yml")
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        roles:
          - copy_dir_trailing_slash
      YAML

    status, output = run_playbook(playbook, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    status.success?.must_equal(true)
    task_line = output.lines.index { |line| line.includes?("Copy SSL key to directory") }
    task_line.wont_be_nil
    output.lines[(task_line.as(Int32) + 1)..].join("\n").must_include("changed: [localhost]")

    # The contents land directly in dest - never under a nested subdir,
    # and never under a staging scratch directory.
    File.exists?(File.join(dest, "server.conf")).must_equal(true)
    File.exists?(File.join(dest, "server.key")).must_equal(true)
    krikri_scratch_dir_count(dest).must_equal(0)
    Dir.exists?(File.join(dest, "files")).must_equal(false)

    # Idempotent like ansible-playbook: the second (warm) run reports ok.
    warm_status, warm_output = run_playbook(playbook, [] of String, inventory: LOCALHOST_LOCAL_INVENTORY)
    warm_status.success?.must_equal(true)
    warm_task = warm_output.lines.index { |line| line.includes?("Copy SSL key to directory") }
    warm_task.wont_be_nil
    warm_output.lines[(warm_task.as(Int32) + 1)..].join("\n").wont_include("changed: [localhost]")
    warm_output.lines[(warm_task.as(Int32) + 1)..].join("\n").must_include("ok: [localhost]")
    krikri_scratch_dir_count(dest).must_equal(0)
  end
end

describe "command: with argv: instead of cmd:/free-form" do
  # command: argv: passes the exact argument list, preserving a space
  # inside one element as a single arg; runs without --check.
  it "runs argv:'s exact argument list, preserving a space inside one element as a single arg" do
    status, output = run_playbook("test-command-argv.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("changed=True failed=False stdout=hello world with spaces")
  end
end

describe "a loop: source referencing an unimplemented filter" do
  # A loop: source referencing an unimplemented filter (e.g. a role-local
  # Python filter plugin, which krikri cannot execute) fails only the task,
  # not the whole process (no "Unhandled exception").
  it "fails only the task, not the whole process" do
    status, output = run_playbook("test-loop-unknown-filter.yml", [] of String)

    status.success?.must_equal(true)
    output.wont_include("Unhandled exception")
    output.must_include("No filter named 'totally_unimplemented_filter_xyz'")
    output.must_include("survived changed=False failed=False")
  end
end

describe "include_vars: with register:" do
  # include_vars: preserves register: for both looped (.results, matching
  # the generic looped-task register shape) and non-looped (ansible_facts:,
  # matching Ansible's include_vars result) cases.
  it "populates register: for both a looped and a non-looped include_vars:" do
    status, output = run_playbook("test-include-vars-register.yml", [] of String)

    status.success?.must_equal(true)
    output.must_include("web_port=80 db_port=5432")
    output.must_include("single_ansible_facts_port=80")
  end
end

describe "krikri-playbook --help connection documentation" do
  # Issue #1748: --help documents the accepted connection types and where
  # the SSM timeout comes from.
  it "names the connection types and where the SSM timeout comes from" do
    output = IO::Memory.new
    status = Process.run(BINARY, ["--help"], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true)
    text.must_include("aws_ssm")
    text.must_include("ansible.builtin.local")
    text.must_include("amazon.aws.aws_ssm")
    text.must_include("ansible_aws_ssm_timeout")
  end
end

describe "load-refusal streams" do
  # Issues #3480/#3484: real ansible writes every load refusal to stderr
  # with its parser-error/generic exit code, never to stdout (live-verified
  # vs 2.21.6 with the streams captured separately). The corpus replays
  # merge the streams, so each arm also gets a split-stream check here;
  # the no-render fallbacks are unreachable through a playbook file (see
  # the issue summary), so these pin the rendered arms' streams.
  it "prints the static import undefined refusal to stderr with rc 4" do
    dir = File.tempname("static-import-undef-stream")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"),
      "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_tasks: "{{ ansible_os_family }}.yml"
      YAML
    out_io = IO::Memory.new
    err_io = IO::Memory.new
    status = Process.run(BINARY, ["-i", "inv.ini", "-c", "local", "pb.yml"],
      output: out_io, error: err_io, chdir: dir)
    status.exit_code.must_equal(4)
    err_io.to_s.must_include("[ERROR]: Error when evaluating variable in import path")
    out_io.to_s.wont_include("[ERROR]")
    out_io.to_s.wont_include("Error parsing playbook")
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "prints the static import_role undefined refusal to stderr with rc 1" do
    dir = File.tempname("import-role-undef-stream")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"),
      "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_role:
              name: "{{ ansible_os_family }}"
      YAML
    out_io = IO::Memory.new
    err_io = IO::Memory.new
    status = Process.run(BINARY, ["-i", "inv.ini", "-c", "local", "pb.yml"],
      output: out_io, error: err_io, chdir: dir)
    status.exit_code.must_equal(1)
    err_io.to_s.must_include("[ERROR]: 'ansible_os_family' is undefined")
    out_io.to_s.wont_include("[ERROR]")
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end
end

describe "krikri-playbook --help scp/sftp argument documentation" do
  # Issue #2832: --scp-extra-args' help text claimed this engine does not
  # shell out to scp, while SSHManager#upload_file/#download_file and
  # PluginManager's rsync-missing fallback all build real `scp` command
  # lines that the flag extends. --sftp-extra-args stays inert because
  # nothing here invokes sftp.
  it "describes --scp-extra-args as reaching the real scp invocations" do
    output = IO::Memory.new
    status = Process.run(BINARY, ["--help"], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true)
    text.must_include("Extra arguments appended to every scp invocation")
    text.wont_include("does not shell out to scp")
  end
end
