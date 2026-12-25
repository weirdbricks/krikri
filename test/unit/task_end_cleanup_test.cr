require "../minitest_helper"
require "base64"
require "digest/md5"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/connection_settings"
require "../../src/krikri/host"
require "../../src/krikri/shell"
require "../../src/krikri/ssh_manager"

# The task-end remote tmpdir cleanup's verdict (issue #400,
# aguamala.reboot-and-wait-for): Ansible ends every non-async remote module
# task with a `rm -f -r <tmpdir>` exec made right after the module's result
# came back, and an exception out of that cleanup - raised from the attempt
# loop's `finally` - REPLACES the module's own result. A connection-level
# failure there books the task UNREACHABLE with the ssh transport's own
# stderr ("Failed to connect to the host via ssh: ..."), the host dropped
# from the rest of the play and the run exiting 4 - which is how a task
# whose module ran just before the host took its own ssh session down
# (`command: shutdown -r now`) fatal's in real instead of reporting changed
# and letting the play run on. krikri's module result used to stand alone
# (no post-result connection attempt ever happened), so the same playbook
# exited 2 with the play continuing into the role's wait_for task.
#
# Issue #3487: task_end_cleanup_failure_result/task_end_remote_cleanup are
# private now, so the verdict is pinned end-to-end through execute_plugin:
# a seeded fake daemon returns the module result, a fake `ssh` on PATH
# answers the cleanup exec, and execute_plugin's cleanup application is
# what replaces (or keeps) the result.
private def cleanup_framed_b64(payload : String) : String
  io = IO::Memory.new
  io.write_bytes(payload.bytesize.to_u32, IO::ByteFormat::BigEndian)
  io.print(payload)
  Base64.strict_encode(io.to_s)
end

describe "Krikri::PluginManager task-end cleanup verdict (task_end_cleanup_test.cr)" do
  exclusive! # PATH is process-wide: a concurrent test's child would inherit the shim

  private def run_cleanup_case(module_payload : String, ssh_body : String) : JSON::Any
    skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "command"))
    shim_dir = PluginSpecHelper.tmp_path("fake-ssh-task-end-verdict")
    argv_log = PluginSpecHelper.tmp_path("fake-ssh-task-end-verdict-argv")
    FileUtils.rm_rf(shim_dir) if Dir.exists?(shim_dir)
    Dir.mkdir_p(shim_dir)
    File.delete(argv_log) if File.exists?(argv_log)
    File.write(File.join(shim_dir, "ssh"), "#!/bin/sh\necho \"$*\" >> #{Krikri::Shell.single_quote(argv_log)}\n#{ssh_body}\n")
    File.chmod(File.join(shim_dir, "ssh"), 0o755)

    previous = ENV["XDG_CACHE_HOME"]?
    cache_dir = PluginSpecHelper.tmp_path("task-end-verdict-cache")
    Dir.mkdir_p(cache_dir)
    ENV["XDG_CACHE_HOME"] = cache_dir
    Krikri::PluginManager.clear_cache
    Krikri::PluginManager.daemon_enabled = true

    host = Krikri::Host.new("cleanup-verdict-#{Random::Secure.hex(4)}.invalid", "root", 2222)
    host.vars = {
      "ansible_host"                 => JSON::Any.new("192.0.2.10"),
      "ansible_ssh_private_key_file" => JSON::Any.new("/keys/id_ed25519"),
      "ansible_ssh_common_args"      => JSON::Any.new("-o IdentitiesOnly=yes"),
    } of String => JSON::Any
    vars = {} of String => JSON::Any
    conn = Krikri::ConnectionSettings.resolve(host, host.vars)
    md5 = Digest::MD5.new.file(Krikri::PluginManager.local_plugin_path_for_spec("command", nil)).hexfinal
    Krikri::PluginManager.record_host_state_for_spec(conn.spec_key, {"command" => md5}, nil)

    daemon = Process.new("/bin/bash", ["-c", "echo #{cleanup_framed_b64(module_payload)} | base64 -d; sleep 5"],
      input: Process::Redirect::Pipe, output: Process::Redirect::Pipe, error: Process::Redirect::Close)
    sig = Krikri::SSHManager.connection_sig(conn.identity_file, conn.ssh_extra_options, conn.password)
    Krikri::SSHManager.seed_daemon_process_for_spec(conn.conn_host, conn.user, conn.port, nil, daemon, sig)

    old_path = ENV["PATH"]?
    begin
      ENV["PATH"] = "#{shim_dir}:#{old_path}"
      Krikri::PluginManager.execute_plugin(
        "command", %({"params": {"_raw_params": "echo hi"}}), host, vars, false, nil)
    ensure
      old_path ? (ENV["PATH"] = old_path) : ENV.delete("PATH")
      Krikri::SSHManager.clear_daemon_for_spec(conn.conn_host, conn.user, conn.port, nil, sig)
      Krikri::PluginManager.clear_cache
      Krikri::PluginManager.daemon_enabled = false
      previous ? (ENV["XDG_CACHE_HOME"] = previous) : ENV.delete("XDG_CACHE_HOME")
      FileUtils.rm_rf(shim_dir)
    end
  end

  it "replaces a successful module result with the unreachable shape when the cleanup exec's transport died" do
    result = run_cleanup_case(%({"changed": true, "rc": 0, "stdout": ""}),
      %(printf 'kex_exchange_identification: read: Connection reset by peer\\r\\nConnection reset by 192.0.2.10 port 2222\\r\\n' >&2; exit 255))
    result["unreachable"].as_bool?.must_equal(true)
    result["changed"].as_bool?.must_equal(false)
    result["msg"].as_s?.must_equal("Failed to connect to the host via ssh: kex_exchange_identification: read: Connection reset by peer\r\nConnection reset by 192.0.2.10 port 2222")
    result["stderr"].as_s?.must_equal("kex_exchange_identification: read: Connection reset by peer\r\nConnection reset by 192.0.2.10 port 2222")
  end

  it "also replaces a FAILED module result - the finally-raised exception wins over any module outcome" do
    result = run_cleanup_case(%({"changed": false, "failed": true, "rc": 1, "msg": "boom"}),
      %(printf 'Connection reset by 192.0.2.10 port 2222\\r\\n' >&2; exit 255))
    result["unreachable"].as_bool?.must_equal(true)
    result["failed"].as_bool?.must_equal(true)
  end

  it "keeps the module's own result when the cleanup exec succeeded" do
    result = run_cleanup_case(%({"changed": true, "rc": 0}), "exit 0")
    result["changed"].as_bool?.must_equal(true)
    result["unreachable"]?.must_be_nil
  end

  it "keeps the module's own result when the cleanup exec failed but not at the transport level" do
    result = run_cleanup_case(%({"changed": false, "failed": true, "rc": 1}),
      %(printf 'rm: some remote shell error' >&2; exit 2))
    result["failed"].as_bool?.must_equal(true)
    result["unreachable"]?.must_be_nil
  end

  it "keeps the detail empty when the transport failure carried no text" do
    result = run_cleanup_case(%({"changed": true, "rc": 0}), "exit 255")
    result["unreachable"].as_bool?.must_equal(true)
    result["msg"].as_s?.must_equal("Failed to connect to the host via ssh:")
    result["stderr"].as_s?.must_equal("")
  end
end

# Issue #1086 (SoInteractive.sshd, benchmark round 29905183): Ansible's
# `_remove_tmp_path` runs over the connection the module just used, so a
# role that closes the host to NEW logins while the established session
# keeps working (that role writes `PermitRootLogin no` and restarts sshd
# from a handler) still finishes rc 0 in real. The cleanup exec used to
# pass `fresh_connection: true` (`ControlPath=none`, a real end-to-end
# dial), so the very next exec re-authenticated - `root@host: Permission
# denied` - and the handler's successful `changed` became UNREACHABLE,
# dropping the host and exiting 4.
#
# Issue #3487: task_end_remote_cleanup is private, so the pooled-master
# ride is pinned through execute_plugin (which runs the cleanup after
# the seeded daemon's module result) and its logged ssh argv.
describe "PluginManager task_end_remote_cleanup connection choice (task_end_cleanup_test.cr)" do
  exclusive! # PATH is process-wide

  it "rides the task's pooled ControlMaster instead of dialing its own connection" do
    skip "plugin binaries not built (run ./build.sh first)" unless File.exists?(File.join(PluginSpecHelper::PLUGINS_DIR, "command"))
    shim_dir = PluginSpecHelper.tmp_path("fake-ssh-task-end-cleanup")
    argv_log = PluginSpecHelper.tmp_path("fake-ssh-task-end-cleanup-argv")
    FileUtils.rm_rf(shim_dir) if Dir.exists?(shim_dir)
    Dir.mkdir_p(shim_dir)
    File.delete(argv_log) if File.exists?(argv_log)
    File.write(File.join(shim_dir, "ssh"), "#!/bin/sh\necho \"$*\" >> #{Krikri::Shell.single_quote(argv_log)}\nexit 0\n")
    File.chmod(File.join(shim_dir, "ssh"), 0o755)

    previous = ENV["XDG_CACHE_HOME"]?
    cache_dir = PluginSpecHelper.tmp_path("task-end-cleanup-cache")
    Dir.mkdir_p(cache_dir)
    ENV["XDG_CACHE_HOME"] = cache_dir
    Krikri::PluginManager.clear_cache
    Krikri::PluginManager.daemon_enabled = true

    host = Krikri::Host.new("cleanup-choice-#{Random::Secure.hex(4)}.invalid", "root", 2222)
    host.vars = {
      "ansible_host"                 => JSON::Any.new("192.0.2.10"),
      "ansible_ssh_private_key_file" => JSON::Any.new("/keys/id_ed25519"),
      "ansible_ssh_common_args"      => JSON::Any.new("-o IdentitiesOnly=yes"),
    } of String => JSON::Any
    vars = {} of String => JSON::Any
    conn = Krikri::ConnectionSettings.resolve(host, host.vars)
    md5 = Digest::MD5.new.file(Krikri::PluginManager.local_plugin_path_for_spec("command", nil)).hexfinal
    Krikri::PluginManager.record_host_state_for_spec(conn.spec_key, {"command" => md5}, nil)
    # Loop: two executes ride the same seeded daemon, so it must answer
    # twice (an unreachable verdict would skip the second cleanup).
    daemon = Process.new("/bin/bash", ["-c", "while true; do echo #{cleanup_framed_b64(%({"changed": true, "rc": 0}))} | base64 -d; sleep 0.2; done"],
      input: Process::Redirect::Pipe, output: Process::Redirect::Pipe, error: Process::Redirect::Close)
    sig = Krikri::SSHManager.connection_sig(conn.identity_file, conn.ssh_extra_options, conn.password)
    Krikri::SSHManager.seed_daemon_process_for_spec(conn.conn_host, conn.user, conn.port, nil, daemon, sig)

    old_path = ENV["PATH"]?
    begin
      ENV["PATH"] = "#{shim_dir}:#{old_path}"
      2.times do
        Krikri::PluginManager.execute_plugin(
          "command", %({"params": {"_raw_params": "echo hi"}}), host, vars, false, nil)
      end
    ensure
      old_path ? (ENV["PATH"] = old_path) : ENV.delete("PATH")
      Krikri::SSHManager.clear_daemon_for_spec(conn.conn_host, conn.user, conn.port, nil, sig)
      Krikri::PluginManager.clear_cache
      Krikri::PluginManager.daemon_enabled = false
      previous ? (ENV["XDG_CACHE_HOME"] = previous) : ENV.delete("XDG_CACHE_HOME")
      FileUtils.rm_rf(shim_dir)
    end

    # Only the cleanup execs: a daemon spawn/handshake over the same
    # fake ssh would log too, and it is not what this pins.
    invocations = File.read(argv_log).lines.reject(&.empty?).select { |line| line.includes?("rm -f -r ~/.ansible/tmp/ansible-tmp-") }
    invocations.size.must_equal(2)
    control_paths = invocations.map do |line|
      line.split(' ').find { |arg| arg.starts_with?("ControlPath=") }
    end
    control_paths.each do |path|
      path.to_s.starts_with?(%(ControlPath="#{Krikri::SSHManager.control_path_dir}/)).must_equal(true)
    end
    control_paths.uniq.size.must_equal(1)
    invocations.each do |line|
      line.includes?("rm -f -r ~/.ansible/tmp/ansible-tmp-").must_equal(true)
    end
  end
end
