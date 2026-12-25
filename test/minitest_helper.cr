require "./temp_cleanup"
require "minitest/autorun"
require "file_utils"
require "json"
require "socket"
require "../src/krikri/bigint_json"
require "../src/krikri/remote_staging"
# The suite constantly spawns executables it just wrote; give every spec the
# same ETXTBSY fork/exec retry the shipped binaries use.
require "../src/krikri/process_spawn_retry"
require "../src/krikri/child_signal_defaults"
require "colorize"
require "yaml"

Colorize.enabled = false

# The throwaway git repos the suite creates must never sign their commits: a
# developer's (or a wrapping tool's) `commit.gpgsign = true` makes every fixture
# commit block on a gpg pinentry prompt, which stalls the shard until the
# watchdog kills it. Nothing here needs a signature; the caller's own git config
# entries are appended to, never replaced.
existing_git_config = ENV["GIT_CONFIG_COUNT"]?.try(&.to_i?) || 0
ENV["GIT_CONFIG_COUNT"] = (existing_git_config + 2).to_s
ENV["GIT_CONFIG_KEY_#{existing_git_config}"] = "commit.gpgsign"
ENV["GIT_CONFIG_VALUE_#{existing_git_config}"] = "false"
ENV["GIT_CONFIG_KEY_#{existing_git_config + 1}"] = "tag.gpgsign"
ENV["GIT_CONFIG_VALUE_#{existing_git_config + 1}"] = "false"

# `Process.run/new(..., output: io, error: io)` - the same in-memory IO for
# both streams, ~870 call sites across the suite - gives the child TWO pipes,
# each drained by its own fiber into `io`. Under load those fibers interleave
# in either order, so a stderr `[ERROR]` block and the stdout lines the child
# printed before it land swapped (seen: a when: error block arriving after
# PLAY RECAP), and every test asserting their order or an exact transcript
# fails intermittently. When stderr's target is the very IO stdout's pipe
# already copies into, reuse that pipe instead, exactly like `2>&1`: the kernel
# keeps the child's own write order. Hooked at Process#io_to_fd (the stdlib's
# per-stream pipe+copy-fiber step) because an overload of Process.run itself
# is not picked over the stdlib's. Test-binary only.
class Process
  @merged_stdout_target : IO? = nil
  @merged_stdout_fd : IO::FileDescriptor? = nil

  private def io_to_fd(stdio : Stdio, for dst_io : IO::FileDescriptor) : IO::FileDescriptor
    if dst_io == STDERR && (target = @merged_stdout_target) && target.same?(stdio) && (fd = @merged_stdout_fd)
      return fd
    end
    fd = previous_def
    if dst_io == STDOUT && stdio.is_a?(IO)
      @merged_stdout_target = stdio
      @merged_stdout_fd = fd
    end
    fd
  end
end

# Shared helper for integration-testing individual plugin binaries the same
# way PluginManager actually invokes them: pipe a JSON config on stdin, read
# a JSON result off stdout. This exercises the real plugin entrypoint (argv
# parsing bugs, stdin handling, etc.) without going through the full
# playbook/inventory/SSH machinery.
module PluginSpecHelper
  PROJECT_ROOT = File.expand_path("..", __DIR__)
  PLUGINS_DIR  = File.join(PROJECT_ROOT, "bin", "plugins")

  # How long one plugin run may take before it is killed as hung. Generous on
  # purpose: a full-suite run is N shard processes x 8 worker fibers (48
  # concurrent tests on CI's 4-vCPU runner), and a plugin that spawns a few
  # RSA keygens (x509_certificate_info) or shells out to npm/git/facts can
  # spend a long time in the run queue without being wedged. All of those
  # "hung" in CI under a 60s budget while passing in the same image when run
  # alone; a genuinely stuck plugin still fails the suite, just later.
  PLUGIN_RUN_TIMEOUT = 180.seconds

  # Parallel-safe test temp space. Each running test gets its own subtree
  # under test/tmp/p/<nonce>: the run_one hook below opens the scope before
  # setup and closes it after teardown, keyed by the worker fiber, so every
  # tmp_path() call from anywhere in that test resolves inside it. Without
  # this, converted specs that rm_rf a fixed shared root in setup would wipe
  # another concurrent test's tree mid-run under minitest --parallel.
  TEST_TMP_BASE = File.join(PROJECT_ROOT, "test", "tmp")

  @@tmp_mutex = Mutex.new
  @@tmp_dir_by_fiber = {} of Fiber => String

  # The suite's stall threshold for minitest's watchdog (Minitest::Watchdog: a
  # test still running after this many seconds is named on STDERR with the
  # scope locks' holders). The suite's slowest ordinary test is ~10s; the
  # opt-in KRIKRI_SLOW_TESTS one is deliberately ~4 minutes. Below
  # scripts/minitest.sh's shard stall kill (180s) so the report is printed
  # before a stuck shard is killed.
  Minitest.options.stall_seconds = (ENV["KRIKRI_TEST_STALL_SECONDS"]? || (ENV["KRIKRI_SLOW_TESTS"]? ? "600" : "90")).to_i

  def self.begin_test_tmp : Nil
    dir = File.join(TEST_TMP_BASE, "p", Random::Secure.hex(8))
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    @@tmp_mutex.synchronize { @@tmp_dir_by_fiber[Fiber.current] = dir }
  end

  def self.end_test_tmp : Nil
    dir = @@tmp_mutex.synchronize { @@tmp_dir_by_fiber.delete(Fiber.current) }
    force_rm_rf(dir) if dir
  end

  # FileUtils.rm_rf silently leaves a tree behind when a test made a
  # directory in it unsearchable or unwritable (the unarchive permission
  # cases, #1818/#1830, leave mode-0 dirs), and those leaked dirs then made
  # every grep over test/ fail. Restore owner rwx on the leftovers and retry.
  def self.force_rm_rf(path : String) : Nil
    FileUtils.rm_rf(path)
    return unless File.exists?(path) && !File.symlink?(path)
    restore_owner_perms(path)
    FileUtils.rm_rf(path)
  end

  private def self.restore_owner_perms(path : String) : Nil
    File.chmod(path, 0o700)
    Dir.each_child(path) do |child|
      full = File.join(path, child)
      restore_owner_perms(full) if File.directory?(full) && !File.symlink?(full)
    end
  rescue File::Error
  end

  def self.tmp_path(*parts : String) : String
    dir = @@tmp_mutex.synchronize { @@tmp_dir_by_fiber[Fiber.current]? }
    dir ||= begin
      fallback = File.join(TEST_TMP_BASE, "unscoped")
      FileUtils.mkdir_p(fallback)
      fallback
    end
    File.join(dir, *parts)
  end

  # A fresh connecting-user name for a spec that fakes an ssh target. The
  # engine derives its target-side staging tree from that name
  # (`/var/tmp/.krikri-playbook-<user>-<hash>`), so every spec reusing one
  # name shares one tree with every other spec AND every earlier suite run
  # on this machine. That is how issue #2849 wedged the batch-template
  # spec: a `.krikri-playbook-root-<hash>` tree left behind by another
  # local user (a sudo'd run) made the hardening check refuse the dir for
  # every later fake target connecting as root. A per-run name gives the
  # spec its own tree (remove it in ensure via #remote_staging_base), so
  # no leftover can wedge this run - and the check itself stays exactly as
  # strict as it is against a real host.
  def self.unique_remote_user(prefix : String = "krikri-spec") : String
    "#{prefix}-#{Random::Secure.hex(6)}"
  end

  # The base staging tree a run connecting as *remote_user* uses.
  def self.remote_staging_base(remote_user : String) : String
    File.dirname(Krikri::RemoteStaging.plugin_dir(remote_user))
  end

  # ONE lock for all process-global mutable state: ENV (PATH, HOME,
  # AWS_*, ANSIBLE_* ...) and engine-level class settings (Ec2Api/IamApi
  # transports, poll intervals, CliOptions, Vault, TimingProfile, daemon
  # caches). It is minitest's serial-scope lock (Minitest::Gate, our fork):
  # `serial!`/`exclusive!` tests hold it, and helpers touching the same
  # state take it too. Reentrant. ENV_MUTEX is the same lock.
  STATE_MUTEX = Minitest::Gate::STATE_MUTEX
  ENV_MUTEX   = STATE_MUTEX

  # Cross-process lock for the shared /var/tmp/.krikri-playbook-<tag>
  # staging trees (an flock on a lockfile in /var/tmp), taken by the tests
  # that wipe or assert on those trees. serial!/exclusive! only order
  # fibers inside one shard process: the suite slices per test across OS
  # processes, and every shard's fake-SSM "target" (and local become) is
  # this machine, so two shards share the one tree and one shard's reset
  # can delete a plugin binary while another shard's playbook is about to
  # exec it ("plugins/shell: not found", issue #2681). The lock spans a
  # whole describe (before_all..after_all) or a whole test: the depth
  # counter keeps a nested acquisition in the same process from
  # self-deadlocking, and the flock poll sleeps OUTSIDE the mutex so a
  # contender yields its fiber instead of parking the holder behind it.
  @@staging_lock_mutex = Mutex.new
  @@staging_lock_file : File? = nil
  @@staging_lock_depth = 0

  def self.with_ssm_staging_lock(&)
    acquire_ssm_staging_lock
    begin
      yield
    ensure
      release_ssm_staging_lock
    end
  end

  def self.acquire_ssm_staging_lock : Nil
    loop do
      acquired = @@staging_lock_mutex.synchronize do
        if @@staging_lock_file
          @@staging_lock_depth += 1
          true
        else
          file = File.open("/var/tmp/.krikri-test-staging.lock", "w")
          if LibC.flock(file.fd, LibC::FlockOp::EX | LibC::FlockOp::NB) == 0
            @@staging_lock_file = file
            @@staging_lock_depth = 1
            true
          else
            file.close
            false
          end
        end
      end
      return if acquired
      sleep 25.milliseconds
    end
  end

  def self.release_ssm_staging_lock : Nil
    @@staging_lock_mutex.synchronize do
      if (file = @@staging_lock_file)
        @@staging_lock_depth -= 1
        if @@staging_lock_depth <= 0
          @@staging_lock_file = nil
          @@staging_lock_depth = 0
          LibC.flock(file.fd, LibC::FlockOp::UN)
          file.close
        end
      end
    end
  end

  # Runs `binary` with `config_json` on stdin, streaming stdout into
  # `output`. Crystal 1.21's Process.run has no timeout parameter anymore,
  # so this watchdog kills a plugin that runs past 60s and turns it into a
  # named test failure instead of a suite-wide hang.
  #
  # Order matters: stdout is drained to EOF BEFORE Process#wait, never
  # concurrently with it. #wait closes every pipe in its own `ensure`, so a
  # drain fiber still inside IO.copy when the child exits reads a closed
  # stream and dies ("Unhandled exception in spawn: Closed stream") - the
  # caller then either gets truncated stdout or blocks forever waiting for
  # a completion signal that fiber never sends (both seen under -p 4).
  #
  # `chdir` starts the plugin in that directory and `before_input` runs
  # after the spawn but before the config is written - the plugin blocks
  # reading stdin until then. Together they let a test put the CHILD in a
  # state (e.g. its starting directory deleted) without ever touching this
  # process's own cwd, which every concurrently running test shares.
  #
  # `umask` runs the plugin under that umask via `sh -c 'umask ...; exec'`.
  # Never LibC.umask the test process instead: the umask is process-wide
  # and inherited by EVERY child, so concurrently running tests' plugins
  # (tar/unzip extractions, file creation) would get the wrong modes.
  #
  # `env` adds/overrides env vars for the CHILD process only (merged over
  # this process's environment, so PATH/HOME/etc. survive). Never mutate
  # this process's own ENV to reach a plugin: under -p N every
  # concurrently running test shares it, so an override or its restore
  # would land in the middle of another test's run (see STATE_MUTEX).
  def self.run_plugin_with_timeout(binary : String, config_json : String, output : IO,
                                   chdir : String? = nil, before_input : Proc(Nil)? = nil,
                                   umask : Int32? = nil, env : Hash(String, String)? = nil) : Nil
    child_env = env ? ENV.to_h.merge(env) : nil
    command, args = umask ? {"/bin/sh", ["-c", "umask #{umask.to_s(8)} && exec \"$0\"", binary]} : {binary, [] of String}
    process = Process.new(command, args, input: Process::Redirect::Pipe,
      output: Process::Redirect::Pipe, error: Process::Redirect::Inherit, chdir: chdir,
      env: child_env)
    before_input.try &.call

    # Fed from its own fiber so a plugin that writes before it reads can't
    # deadlock against a blocked write here.
    spawn do
      process.input.print(config_json)
    rescue IO::Error
      # The plugin exited (or was killed) without reading all its input.
    ensure
      process.input.close
    end

    # Buffered, so the drain fiber never blocks on send after a timeout.
    drained = Channel(Exception?).new(1)
    spawn do
      IO.copy(process.output, output)
      drained.send(nil)
    rescue ex
      drained.send(ex)
    end

    timed_out = false
    drain_error = nil
    select
    when ex = drained.receive
      drain_error = ex
    when timeout PLUGIN_RUN_TIMEOUT
      timed_out = true
      # Process#signal, not #kill - Crystal 1.21 has no Process#kill, and
      # the process may have exited between the check and the signal.
      begin
        process.signal(Signal::KILL) unless process.terminated?
      rescue
      end
    end
    process.wait
    raise "plugin #{binary} hung for #{PLUGIN_RUN_TIMEOUT.total_seconds.to_i}s and was killed" if timed_out
    raise drain_error if drain_error
  end

  # Runs bin/plugins/<name> with `params` merged into the standard
  # {host, params, vars} config shape BasePlugin expects. Defaults to a
  # localhost host so plugins that check ansible_connection/host.name treat
  # this as a local, non-SSH execution.
  #
  # dnf/yum specs default to a resolved dnf backend (vars
  # ansible_pkg_mgr: dnf): real never runs those MODULES without the dnf
  # ACTION plugin having resolved a backend first - an explicit
  # use_backend or the pkg_mgr fact, which real fetches on demand with a
  # filtered setup run when missing (issue #768). A spec wanting the
  # fact-less wire shape passes "ansible_pkg_mgr" => "" explicitly.
  #
  # `collection_version` pins the top-level config field the executor
  # normally fills from krikri's own baked per-module release pins (see
  # build_plugin_config): a spec modeling a particular release line
  # (ansible.posix 2.1.x vs 2.2.x, issue #1060) passes it; leaving it
  # nil models the unpinned wire, where plugins default to the older
  # line (BasePlugin#resolved_collection_version_before?).
  def self.run(name : String, params : Hash(String, String), vars : Hash(String, String) = {} of String => String, host_name : String = "localhost",
               chdir : String? = nil, before_input : Proc(Nil)? = nil,
               umask : Int32? = nil, env : Hash(String, String)? = nil,
               collection_version : String? = nil) : JSON::Any
    vars = with_rpm_backend_default(name, vars)
    params = with_python_dnf_probe_default(name, params)
    binary = File.join(PLUGINS_DIR, name)
    raise "Plugin binary not found: #{binary} (run ./build.sh first)" unless File.exists?(binary)

    config = {
      "host" => {
        "name" => host_name,
        "user" => ENV["USER"]? || "root",
        "port" => 22,
      },
      "params" => params,
      "vars"   => vars,
      # The executor's own top-level field (build_plugin_config), nil
      # when the spec pins no release.
      "collection_version" => collection_version,
    }

    output = IO::Memory.new
    run_plugin_with_timeout(binary, config.to_json, output, chdir, before_input, umask, env)

    # The bigint-aware parse, exactly like the controller: a module wire
    # integer wider than Int64 arrives as the BIGINT_SENTINEL_PREFIX-
    # marked decimal string (plain JSON.parse would raise "Invalid
    # Int64" on the bare digits).
    Krikri::BigJson.parse(output.to_s)
  end

  # Same as #run, but the params keep their NATIVE JSON types (int, float,
  # bool, null, list, dict) instead of being stringified - needed by specs
  # that exercise type-aware plugin behavior (e.g. the strict bool-param
  # validator's "of type int"/NoneType/list error branches, which
  # Ansible derives from the value's own type).
  def self.run_raw(name : String, params : Hash(String, JSON::Any), vars : Hash(String, String) = {} of String => String, host_name : String = "localhost",
                   chdir : String? = nil, before_input : Proc(Nil)? = nil,
                   umask : Int32? = nil, env : Hash(String, String)? = nil,
                   collection_version : String? = nil) : JSON::Any
    vars = with_rpm_backend_default(name, vars)
    params = with_python_dnf_probe_default_raw(name, params)
    binary = File.join(PLUGINS_DIR, name)
    raise "Plugin binary not found: #{binary} (run ./build.sh first)" unless File.exists?(binary)

    config = {
      "host" => {
        "name" => host_name,
        "user" => ENV["USER"]? || "root",
        "port" => 22,
      },
      "params" => params,
      "vars"   => vars,
      # The executor's own top-level field (build_plugin_config), nil
      # when the spec pins no release.
      "collection_version" => collection_version,
    }

    output = IO::Memory.new
    run_plugin_with_timeout(binary, config.to_json, output, chdir, before_input, umask, env)

    Krikri::BigJson.parse(output.to_s)
  end

  # The dnf/yum specs' default vars (see #run's comment): a resolved dnf
  # backend unless the spec pinned ansible_pkg_mgr itself (an explicit ""
  # means the fact-less wire shape).

  # The dnf4 bindings probe (PythonDnfProbe) fails every dnf/yum/package
  # task on a host without python3-dnf long before the CLI paths the
  # specs exercise, so specs model a dnf-capable target by default via
  # the plugins' `_dnf_probe` seam (issue #2538; the dnf5 twin is
  # `_libdnf5_probe`, which specs set explicitly). A spec wanting the
  # real probe verdict passes "_dnf_probe" itself ("absent" models a
  # python3-dnf-less host exactly).
  def self.with_python_dnf_probe_default(name : String, params : Hash(String, String)) : Hash(String, String)
    return params if params.has_key?("_dnf_probe")
    return params unless name.in?("dnf", "yum", "package")
    params.merge({"_dnf_probe" => "present"})
  end

  def self.with_python_dnf_probe_default_raw(name : String, params : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
    return params if params.has_key?("_dnf_probe")
    return params unless name.in?("dnf", "yum", "package")
    params.merge({"_dnf_probe" => JSON::Any.new("present")})
  end

  def self.with_rpm_backend_default(name : String, vars : Hash(String, String)) : Hash(String, String)
    return vars if vars.has_key?("ansible_pkg_mgr")
    return vars unless name.in?("dnf", "yum")
    vars.merge({"ansible_pkg_mgr" => "dnf"})
  end

  # Whether the filesystem holding `dir` (default: the spec tempdir)
  # accepts `chattr -i` at all. Rootless fuse-overlayfs containers (and
  # other fuse-backed overlay filesystems) reject every chattr flag
  # operation, even clearing a flag that isn't set - and on such a
  # filesystem Ansible fails the task with "chattr failed"
  # identically, so the '-'-prefixed attributes specs (which pin the
  # success path only real chattr-capable filesystems can take) probe
  # this first and skip rather than assert success the target fs can
  # never produce.
  def self.chattr_clear_supported?(dir : String? = nil) : Bool
    probe = dir ? File.join(dir, "chattr-probe-#{rand(10_000_000)}") : File.tempname("chattr-probe")
    File.write(probe, "")
    Process.run("/bin/sh", args: ["-c", "command -v chattr >/dev/null && chattr -i #{probe}"],
      output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  ensure
    File.delete(probe) if probe && (File.exists?(probe) || File.symlink?(probe))
  end

  # Whether the spec process itself runs as root (uid 0). Some plugin
  # behaviors only exist as root (sysctl -w actually writing the live
  # kernel value) while others only reproduce as non-root (unarchive's
  # Uid/Gid idempotency, where Ansible only ignores a tar
  # Uid/Gid-differs line when run as root) - both gate on this same
  # probe so the privilege condition is stated and checked one way.
  def self.running_as_root? : Bool
    LibC.getuid == 0
  end

  # Whether a container engine CLI the specs shell out to is installed
  # at all. `Process.run("podman", ...)` raises File::NotFoundError -
  # which minitest reports as an Error, not a Skip - when the binary is
  # absent, so specs that need a container image check this first and
  # skip instead. (A `podman image exists` probe alone cannot answer
  # that question: it never gets far enough to run.)
  def self.container_cli_available?(name : String = "podman") : Bool
    !Process.find_executable(name).nil?
  end

  # Whether the python the plugins spawn can import the libraries the
  # SDK-based community.docker modules gate on (python_lib_gate's
  # `requests` probe). Probed with a docker_network run pointed at a
  # deliberately nonexistent socket: an import failure answers with the
  # "Failed to import the required Python library" wording, anything
  # else means the import passed. The CI runner's python has no
  # `requests`, where every SDK-module spec would otherwise fail at the
  # gate instead of exercising daemon behaviour - they check this first
  # and skip.
  # Whether a MySQL/MariaDB server (not just any listener) answers on
  # host:port. The live-DB ports (33306-33308, 35432-35434) sit inside
  # the kernel's ephemeral range (32768-60999), so a concurrent test's
  # port-0 listener can land on one; a bare TCP connect then reads as
  # "server up" and the spec dials a stranger (#1963). The server speaks
  # first: its first packet (3-byte length, sequence id 0) is a
  # HandshakeV10 (0x0a) or, for a refused host, an ERR packet (0xff).
  def self.mysql_server_at?(host : String, port : Int32) : Bool
    sock = TCPSocket.new(host, port, connect_timeout: 1)
    begin
      sock.read_timeout = 2.seconds
      header = Bytes.new(5)
      sock.read_fully(header)
      header[3] == 0 && (header[4] == 0x0a || header[4] == 0xff)
    ensure
      sock.close
    end
  rescue
    false
  end

  # Whether a PostgreSQL server answers on host:port (see
  # mysql_server_at? for why a bare connect is not enough). Sends an
  # SSLRequest (length 8, code 80877103); a server replies with the
  # single byte 'S' or 'N' and no stray listener does.
  def self.postgres_server_at?(host : String, port : Int32) : Bool
    sock = TCPSocket.new(host, port, connect_timeout: 1)
    begin
      sock.read_timeout = 2.seconds
      sock.write(Bytes[0, 0, 0, 8, 0x04, 0xd2, 0x16, 0x2f])
      sock.flush
      reply = sock.read_byte
      reply == 'S'.ord || reply == 'N'.ord
    ensure
      sock.close
    end
  rescue
    false
  end

  def self.docker_sdk_importable? : Bool
    result = run("docker_network", {
      "name"        => "krikri-sdk-probe-#{Process.pid}",
      "state"       => "absent",
      "docker_host" => "unix:///tmp/krikri-sdk-probe-#{Process.pid}.sock",
    })
    !result["msg"]?.try(&.as_s).to_s.includes?("Failed to import the required Python library")
  end

  # Whether the default docker_host resolves to a live daemon: the SDK
  # must import first (an import-gate failure is NOT an unreachable
  # daemon - the old per-file probes keyed off the SDK's exact connect
  # wording and read the import error as "reachable"), then a
  # docker_network state=absent probe against the default socket must
  # actually succeed.
  def self.docker_daemon_reachable? : Bool
    return false unless docker_sdk_importable?
    result = run("docker_network", {
      "name"  => "krikri-daemon-probe-#{Process.pid}",
      "state" => "absent",
    })
    result["failed"]?.try(&.as_bool) != true
  end

  # Whether an image ref is already present locally (CLI inspect, never
  # a pull): the ambient-image precondition several docker fixtures
  # assume but no spec creates.
  def self.docker_image_present?(ref : String) : Bool
    return false unless Process.find_executable("docker")
    Process.run("docker", ["image", "inspect", ref],
      output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  rescue
    false
  end

  # Whether the environment can apply POSIX ACLs at all: a real
  # `setfacl` on a throwaway file succeeds. Needs root or CAP_FOWNER
  # plus a filesystem mounted with acl support (tmpfs and most fuse
  # overlay mounts reject it outright), and on such a host Ansible
  # fails the acl task identically - so the acl specs that pin the
  # success path probe this first and skip rather than assert a change
  # the filesystem can never record.
  def self.setfacl_supported?(dir : String? = nil) : Bool
    return false unless Process.find_executable("setfacl")
    probe = dir ? File.join(dir, "setfacl-probe-#{rand(10_000_000)}") : File.tempname("setfacl-probe")
    File.write(probe, "")
    Process.run("setfacl", ["-m", "u:0:r--", probe],
      output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  ensure
    File.delete(probe) if probe && File.exists?(probe)
  end

  # Whether the environment can apply file capabilities at all: a real
  # `setcap` on a throwaway file succeeds. Needs root or CAP_SETFCAP;
  # rootless containers reject every setcap operation, and on such an
  # environment Ansible fails the task identically, so specs
  # pinning the changed path (which only a capability-capable
  # environment can produce) probe this first and skip rather than
  # assert success the environment can never deliver.
  def self.setcap_supported? : Bool
    probe = File.tempname("setcap-probe")
    File.write(probe, "")
    Process.run("setcap", ["cap_chown+eip", probe],
      output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  ensure
    File.delete(probe) if probe && File.exists?(probe)
  end
end

# Shared helper for krikri-lint task-rule specs: write YAML, load it,
# run one rule, return violations.
def lint_yaml(rule : Krikri::Lint::Rule, yaml : String, file_type : Krikri::Lint::FileType = Krikri::Lint::FileType::PLAYBOOK) : Array(Krikri::Lint::Violation)
  path = File.tempname("lintrule", ".yml")
  File.write(path, yaml)
  file = Krikri::Lint::PositionedFile.new(path, file_type, YAML::Nodes.parse(yaml).nodes.first?, nil)
  violations = [] of Krikri::Lint::Violation
  rule.check(file, violations)
  violations
ensure
  File.delete(path) if path
end

# Runner-level helper: runs only the fqcn rule through the full Runner
# pipeline (config, noqa, profile gating).
def run_fqcn_yaml(yaml : String, config : Krikri::Lint::LintConfig = Krikri::Lint::LintConfig.new) : Array(Krikri::Lint::Violation)
  path = File.tempname("lintrunner", ".yml")
  File.write(path, yaml)
  registry = Krikri::Lint::RuleRegistry.new([Krikri::Lint::FqcnActionCoreRule.new] of Krikri::Lint::Rule)
  Krikri::Lint::Runner.new(registry, config).run([path])
ensure
  File.delete(path) if path
end

# Runner-level helper running an arbitrary set of rules, for noqa and
# skip/warn-list behaviour that spans more than one rule.
def run_rules_yaml(yaml : String, rules : Array(Krikri::Lint::Rule),
                   config : Krikri::Lint::LintConfig = Krikri::Lint::LintConfig.new) : Array(Krikri::Lint::Violation)
  path = File.tempname("lintrunner", ".yml")
  File.write(path, yaml)
  Krikri::Lint::Runner.new(Krikri::Lint::RuleRegistry.new(rules), config).run([path])
ensure
  File.delete(path) if path
end

# crystal spec's truthiness matchers have no minitest equivalent, so the
# converter routes `should be_truthy` / `should be_falsey` through these.
def truthy?(value) : Bool
  !(value.nil? || value == false)
end

# Vault secrets are engine-global state (Vault.password / Vault.vault_ids):
# one test's password would make a concurrent test's "undecryptable"
# expectation decrypt successfully instead of raising. Vault-touching tests
# serialize on STATE_MUTEX and always start and end from a clean slate.
def with_vault(&)
  PluginSpecHelper::STATE_MUTEX.synchronize do
    begin
      Krikri::Vault.password = nil
      Krikri::Vault.vault_ids.clear
      yield
    ensure
      Krikri::Vault.password = nil
      Krikri::Vault.vault_ids.clear
    end
  end
end

def falsey?(value) : Bool
  value.nil? || value == false
end

# Replaces `falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)`:
# a result with no "failed" key, or "failed" false, is not failed; on
# failure the message names the result's own "msg" (when present) so the
# failing line reads clearly instead of `Expected true but got false`.
# `file`/`line` default to the caller's line (Crystal fills __FILE__/
# __LINE__ at the call site for default args), so failures point at the
# test line, not this helper.
def assert_not_failed(result : JSON::Any, file = __FILE__, line = __LINE__) : Bool
  failed = result["failed"]?.try(&.as_bool)
  return true if falsey?(failed)

  msg = result["msg"]?.try(&.as_s)
  raise Minitest::Assertion.new(
    "expected result not to be failed, got failed=#{failed.inspect} msg=#{msg.inspect} result=#{result.inspect}",
    __minitest_file: file, __minitest_line: line)
end

def assert_failed(result : JSON::Any, file = __FILE__, line = __LINE__) : Bool
  failed = result["failed"]?.try(&.as_bool)
  return true if failed == true

  msg = result["msg"]?.try(&.as_s)
  raise Minitest::Assertion.new(
    "expected result to be failed, got failed=#{failed.inspect} msg=#{msg.inspect} result=#{result.inspect}",
    __minitest_file: file, __minitest_line: line)
end

def str_starts_with?(actual, prefix) : Bool
  actual.starts_with?(prefix)
end

def str_ends_with?(actual, suffix) : Bool
  actual.ends_with?(suffix)
end

# Strict `it` names, serial!/exclusive!/shard_together!, per-test slicing
# (MINITEST_SLICE_MAP), MINITEST_TIMINGS, the stall watchdog, chaining
# before_each/after_each and assert_raises_message all live in our minitest
# fork (weirdbricks/minitest.cr); see its README. Only krikri's own pieces stay.
class Minitest::Spec
  # The live docker_compose_v2 / docker_container tests bring real compose projects and
  # containers up on podman: ~135s of a ~230s suite, for community.docker modules that are not
  # core. Off by default; KRIKRI_DOCKER_TESTS=1 runs them (krikri-fix-issues sets it when a fix
  # touches docker code).
  def skip_unless_live_docker : Nil
    skip("live docker/podman tests are off by default; set KRIKRI_DOCKER_TESTS=1") unless ENV["KRIKRI_DOCKER_TESTS"]? == "1"
  end

  # One tmp scope per test (PluginSpecHelper.tmp_path): opened before the
  # scope's locks are taken and closed after teardown, on the test's own
  # worker fiber. Tests another shard owns never get here (minitest slices at
  # collection time).
  def run_one(name : String, proc : Test ->) : Nil
    PluginSpecHelper.begin_test_tmp
    begin
      super
    ensure
      PluginSpecHelper.end_test_tmp
    end
  end
end

# minitest's own `describe` derives the generated class name from the
# describe argument ALONE, so two files describing the same subject (e.g.
# two files doing `describe Krikri::ConditionalEvaluator`) would compile
# into ONE class and silently merge their helper defs and test methods -
# the last required file's `private def vars`-style helper winning over
# every earlier file's. crystal spec kept every describe block a separate
# closure context, so a faithful conversion needs that separation back.
# There is no macro-visible call-site file/line in this Crystal version to
# derive uniqueness from, so every TOP-LEVEL describe subject must be
# unique TEXT across the whole suite - colliding files hand-suffix their
# subject with their own filename (nested describes need nothing).

# A one-client MySQL server for the specs whose dump/import path must get
# past the connection real makes before its state branches (issue #1976).
# Speaks just enough of the wire protocol for crystal-mysql: HandshakeV10
# (mysql_native_password), an OK for the auth response, then answers for
# every statement the plugin sends on the connection - the version read,
# and (since #1983) the SHOW DATABASES existence walk and the CREATE
# DATABASE an import of a missing database runs. crystal-db prepares
# statements, so both the COM_STMT_PREPARE/EXECUTE exchange and a plain
# COM_QUERY are answered. The received statements are available as
# #queries (in order); #query keeps being the FIRST one for the older
# single-statement assertions.
class FakeMySqlServer
  # One scripted answer to a statement (see the `answers` argument). `rows`
  # answer with one column: a LONGLONG when `longlong` is set (what `SELECT
  # x = ?` and COUNT(*) read back as on a real server), VAR_STRING otherwise.
  # `err` answers with a server ERR packet; `drop` closes the connection
  # without answering, as a server that went away mid-query does.
  record FakeMySqlAnswer, rows : Array(String) = [] of String, longlong : Bool = false,
    err : {Int32, String}? = nil, drop : Bool = false

  getter port : Int32
  getter query : String?
  getter queries : Array(String)
  # The database the client asked the handshake to select (login_db), nil
  # when it named none.
  getter initial_catalog : String?
  @databases : Array(String)
  @failure : Exception?
  @done : Channel(Nil)
  @auth_rejection : {Int32, String}?
  @answers : Proc(String, FakeMySqlAnswer?)?
  # Statements prepared so far; a statement id is its index plus one.
  @prepared : Array(String)
  # Accept a new client after each one ends (the driver's pool reconnects
  # after a lost connection and retries the statement).
  @reconnects : Bool

  # *auth_rejection* answers the handshake response with that server ERR
  # packet instead of OK, the way a server refuses a login (wrong
  # password, unknown login_db). The client then never gets a session.
  # *answers* scripts the answer to a statement by its text: nil keeps the
  # default answer (the version string, the SHOW DATABASES walk, or an empty
  # OK), a FakeMySqlAnswer replaces it. A scripted statement is one column.
  def initialize(@version : String = "8.0.0", databases : Array(String)? = nil,
                 auth_rejection : {Int32, String}? = nil,
                 answers : Proc(String, FakeMySqlAnswer?)? = nil, reconnects : Bool = false)
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    @done = Channel(Nil).new(1)
    @query = nil
    @queries = [] of String
    @initial_catalog = nil
    @auth_rejection = auth_rejection
    @answers = answers
    @prepared = [] of String
    @reconnects = reconnects
    # The default pretends a bare server where the dumped/imported name
    # exists; tests whose task names a different database pass their own
    # list (a missing name is what #1983's refusal walks).
    @databases = databases || ["mydb"]
    spawn { serve }
  end

  def close : Nil
    @server.close
  rescue
  end

  # Waits for the single client to finish, surfacing a protocol error
  # instead of letting the spec fail on an unexplained plugin error.
  def wait(timeout : Time::Span = 10.seconds) : Nil
    select
    when @done.receive
    when timeout(timeout)
      raise "fake MySQL server saw no client within #{timeout}"
    end
    if failure = @failure
      raise failure
    end
  end

  private def serve
    loop do
      serve_client(@server.accept)
      break unless @reconnects
    end
  rescue
    # The listener was closed before any client dialed (or, when
    # reconnecting, after the last client ended).
  end

  private def serve_client(client : TCPSocket) : Nil
    client.read_timeout = 10.seconds
    client.write_timeout = 10.seconds
    write_packet(client, 0) { |packet| write_handshake(packet) }
    response = read_packet(client) # HandshakeResponse41: the auth answer is not checked
    @initial_catalog = handshake_database(response)
    if rejection = @auth_rejection
      write_packet(client, 2) { |packet| write_err(packet, rejection[0], rejection[1]) }
      return
    end
    write_packet(client, 2) { |packet| write_ok(packet) }
    # One connection carries every statement of the plugin run; the
    # session ends when the client quits or drops.
    loop do
      break unless answer_command(client, read_packet(client))
    end
  rescue IO::Error
    # The client dropped without COM_QUIT - a normal end, not a protocol
    # failure (the plugin's DB.close may simply close). A scripted drop
    # closes the socket, so the next read ends the session the same way.
  rescue ex
    @failure = ex
  ensure
    client.close rescue nil
    @done.send(nil) unless @reconnects
  end

  # Answers one client command; false ends the session (COM_QUIT).
  private def answer_command(client : TCPSocket, command : Bytes) : Bool
    case command[0]
    when 0x01u8 # COM_QUIT
      return false
    when 0x19u8 # COM_STMT_CLOSE: no response
      nil
    when 0x16u8 # COM_STMT_PREPARE (crystal-db uses prepared statements)
      answer_prepare(client, String.new(command[1..]))
    when 0x17u8 # COM_STMT_EXECUTE of a statement prepared earlier
      answer_cached(client, command)
    when 0x03u8 # COM_QUERY
      answer_query(client, String.new(command[1..]))
    else
      raise "fake MySQL server: unexpected command #{command[0]?}"
    end
    true
  end

  # A COM_STMT_PREPARE and, unless it was refused, its COM_STMT_EXECUTE. A
  # refused prepare sends no COM_STMT_EXECUTE, so the client's error ends it.
  private def answer_prepare(client : TCPSocket, statement : String) : Nil
    return client.close if scripted_drop?(statement)
    return unless record_and_answer_prepare(client, statement)

    read_packet(client) # COM_STMT_EXECUTE
    answer_execute(client, statement)
  end

  # A COM_STMT_EXECUTE by id: the driver's statement cache re-executes a
  # statement it prepared earlier without preparing it again.
  private def answer_cached(client : TCPSocket, command : Bytes) : Nil
    id = IO::Memory.new(command[1, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
    statement = @prepared[id.to_i - 1]
    @query ||= statement
    @queries << statement
    return client.close if scripted_drop?(statement)
    if err = scripted(statement).try(&.err)
      write_packet(client, 1) { |packet| write_err(packet, err[0], err[1]) }
      return
    end

    answer_execute(client, statement)
  end

  private def answer_query(client : TCPSocket, statement : String) : Nil
    return client.close if scripted_drop?(statement)

    record_and_answer_query(client, statement)
  end

  # The scripted answer for a statement, nil when the test scripts none.
  private def scripted(statement : String) : FakeMySqlAnswer?
    @answers.try(&.call(statement))
  end

  private def scripted_drop?(statement : String) : Bool
    scripted(statement).try(&.drop) || false
  end

  # Answers a COM_STMT_PREPARE; false when it was refused with an ERR packet.
  private def record_and_answer_prepare(client : IO, statement : String) : Bool
    @query ||= statement
    @queries << statement
    answer = scripted(statement)
    if err = answer.try(&.err)
      write_packet(client, 1) { |packet| write_err(packet, err[0], err[1]) }
      return false
    end
    columns = answer ? 1 : result_columns(statement)
    longlong = answer.try(&.longlong) || false
    @prepared << statement
    id = @prepared.size
    write_packet(client, 1) { |packet| write_prepare_ok(packet, columns, id) }
    columns.times do
      write_packet(client, 2) { |packet| write_column_definition(packet, statement, longlong) }
    end
    write_packet(client, 3) { |packet| write_eof(packet) } if columns > 0
    true
  end

  private def record_and_answer_query(client : IO, statement : String) : Nil
    @query ||= statement
    @queries << statement
    answer = scripted(statement)
    if err = answer.try(&.err)
      write_packet(client, 1) { |packet| write_err(packet, err[0], err[1]) }
      return
    end
    columns = answer ? 1 : result_columns(statement)
    longlong = answer.try(&.longlong) || false
    write_packet(client, 1) { |packet| packet.write_byte columns.to_u8 }
    if columns > 0
      columns.times do
        write_packet(client, 2) { |packet| write_column_definition(packet, statement, longlong) }
      end
      write_packet(client, 3) { |packet| write_eof(packet) }
      rows(statement).each_with_index do |row, i|
        write_packet(client, 4 + i) { |packet| write_text_row(packet, row) }
      end
      write_packet(client, 4 + rows(statement).size) { |packet| write_eof(packet) }
    else
      write_packet(client, 2) { |packet| write_ok(packet) }
    end
  end

  private def answer_execute(client : IO, statement : String) : Nil
    answer = scripted(statement)
    columns = answer ? 1 : result_columns(statement)
    longlong = answer.try(&.longlong) || false
    if columns > 0
      write_packet(client, 1) { |packet| packet.write_byte 1u8 }
      columns.times do
        write_packet(client, 2) { |packet| write_column_definition(packet, statement, longlong) }
      end
      write_packet(client, 3) { |packet| write_eof(packet) }
      rows(statement).each_with_index do |row, i|
        write_packet(client, 4 + i) { |packet| write_binary_row(packet, row, longlong) }
      end
      write_packet(client, 4 + rows(statement).size) { |packet| write_eof(packet) }
    else
      write_packet(client, 1) { |packet| write_ok(packet) }
    end
  end

  # Column count a statement's result set carries: the version read and
  # the existence walk return one string column; a CREATE DATABASE (or
  # any other statement) returns no result set at all.
  private def result_columns(statement : String) : Int32
    statement.includes?("VERSION(") || statement == "SHOW DATABASES" ? 1 : 0
  end

  private def rows(statement : String) : Array(String)
    if answer = scripted(statement)
      answer.rows
    elsif statement == "SHOW DATABASES"
      @databases
    else
      [@version]
    end
  end

  private def write_packet(io : IO, seq : Int32, &)
    payload = IO::Memory.new
    yield payload
    bytes = payload.to_s.to_slice
    length = bytes.size
    io.write_byte length.to_u8
    io.write_byte (length >> 8).to_u8
    io.write_byte (length >> 16).to_u8
    io.write_byte seq.to_u8
    io.write(bytes)
  end

  private def read_packet(io : IO) : Bytes
    header = Bytes.new(4)
    io.read_fully(header)
    length = header[0].to_i | (header[1].to_i << 8) | (header[2].to_i << 16)
    payload = Bytes.new(length)
    io.read_fully(payload)
    payload
  end

  private def write_lenenc_string(io : IO, text : String)
    io.write_byte text.bytesize.to_u8
    io << text
  end

  private def write_prepare_ok(io : IO, columns : Int32, id : Int32)
    io.write_byte 0x00u8                                    # OK
    io.write_bytes(id.to_u32, IO::ByteFormat::LittleEndian) # statement id
    io.write_bytes(columns.to_u16)                          # result columns
    io.write(Bytes[0x00_u8, 0x00_u8])                       # no parameters
    io.write_byte 0x00u8                                    # reserved
    io.write(Bytes[0x00_u8, 0x00_u8])                       # warning count
  end

  private def write_binary_row(io : IO, value : String, longlong : Bool = false)
    io.write_byte 0x00u8 # binary-row header
    io.write_byte 0x00u8 # null bitmap (one column -> one byte)
    if longlong
      io.write_bytes(value.to_i64, IO::ByteFormat::LittleEndian)
    else
      write_lenenc_string(io, value)
    end
  end

  private def write_text_row(io : IO, value : String)
    write_lenenc_string(io, value)
  end

  private def write_err(io : IO, errno : Int32, message : String)
    io.write_byte 0xffu8
    io.write_bytes(errno.to_u16, IO::ByteFormat::LittleEndian)
    io << "#28000"
    io << message
  end

  # The database name out of HandshakeResponse41's CONNECT_WITH_DB tail:
  # capabilities, max packet, charset, 23 reserved bytes, the
  # NUL-terminated user, the length-prefixed auth answer, then the
  # NUL-terminated database.
  private def handshake_database(response : Bytes) : String?
    return nil if response.size < 32
    capabilities = IO::Memory.new(response[0, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
    return nil if (capabilities & 0x00000008_u32) == 0 # CLIENT_CONNECT_WITH_DB
    offset = 32
    user_end = response.index(0_u8, offset) || return nil
    offset = user_end + 1
    return nil if offset >= response.size
    if (capabilities & 0x00200000_u32) != 0 # CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA
      length, used = lenenc_length(response, offset)
      return nil unless length
      offset += used + length
    elsif (capabilities & 0x00008000_u32) != 0 # CLIENT_SECURE_CONNECTION
      length = response[offset].to_i
      offset += 1 + length
    else
      auth_end = response.index(0_u8, offset) || return nil
      offset = auth_end + 1
    end
    db_end = response.index(0_u8, offset) || return nil
    String.new(response[offset, db_end - offset])
  end

  private def lenenc_length(buffer : Bytes, offset : Int32) : {Int32?, Int32}
    first = buffer[offset].to_i
    case first
    when 0xfc then {(buffer[offset + 1].to_i | (buffer[offset + 2].to_i << 8)).as(Int32?), 3}
    when 0xfd then {(buffer[offset + 1].to_i | (buffer[offset + 2].to_i << 8) | (buffer[offset + 3].to_i << 16)).as(Int32?), 4}
    when 0xfe then {nil.as(Int32?), 9}
    else           {first.as(Int32?), 1}
    end
  end

  private def write_ok(io : IO)
    io.write_byte 0x00u8
    io.write_byte 0x00u8
    io.write_byte 0x00u8
    io.write(Bytes[0x02_u8, 0x00_u8, 0x00_u8, 0x00_u8])
  end

  private def write_eof(io : IO)
    io.write_byte 0xfeu8
    io.write(Bytes[0x00_u8, 0x00_u8, 0x02_u8, 0x00_u8])
  end

  private def write_column_definition(io : IO, statement : String, longlong : Bool = false)
    name = statement == "SHOW DATABASES" ? "Database" : "VERSION()"
    write_lenenc_string(io, "def")
    write_lenenc_string(io, "")
    write_lenenc_string(io, "")
    write_lenenc_string(io, "")
    write_lenenc_string(io, name)
    write_lenenc_string(io, name)
    io.write_byte 0x0cu8                                # fixed-field length
    io.write(Bytes[0x21_u8, 0x00_u8])                   # charset: utf8_general_ci
    io.write(Bytes[0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8]) # column length
    io.write_byte(longlong ? 0x08u8 : 0xfdu8)           # type: LONGLONG or VAR_STRING
    io.write(Bytes[0x00_u8, 0x00_u8])                   # flags
    io.write_byte 0x00u8                                # decimals
    io.write(Bytes[0x00_u8, 0x00_u8])                   # filler
  end

  private def write_handshake(io : IO)
    nonce = "12345678abcdefghijkl".to_slice
    io.write_byte 0x0au8
    io << "8.0.0"
    io.write_byte 0u8
    io.write(Bytes[0x01_u8, 0x00_u8, 0x00_u8, 0x00_u8]) # thread id
    io.write(nonce[0, 8])
    io.write_byte 0u8
    io.write(Bytes[0x0f_u8, 0xa2_u8]) # capabilities low (0xa20f)
    io.write_byte 0x21u8              # charset: utf8_general_ci
    io.write(Bytes[0x02_u8, 0x00_u8]) # status flags
    io.write(Bytes[0x28_u8, 0x00_u8]) # capabilities high (0x28 << 16: plugin auth)
    io.write_byte 21u8                # auth plugin data length
    io.write(Bytes.new(10))           # reserved
    io.write(nonce[8, 12])
    io.write_byte 0u8
    io << "mysql_native_password"
    io.write_byte 0u8
  end
end
