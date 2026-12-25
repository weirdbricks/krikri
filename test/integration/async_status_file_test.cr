require "../minitest_helper"
require "file_utils"

# The local async job's files, written by the detached `__async_run` child:
# the status file (0600, no tmp left behind) for a finished job and for one
# that outlives its async: budget, and the config removal that follows a
# finished job's result.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

raise "bin/krikri-playbook and bin/plugins/ missing - run ./build.sh first" unless File.exists?(BINARY) && Dir.exists?(File.join(PROJECT_ROOT, "bin", "plugins"))

# Runs one local `command` task with the given async/poll budget. The async
# dir is the test's own, passed through the child's env only.
private def run_async_command(name : String, command : String, async : Int32) : String
  dir = PluginSpecHelper.tmp_path("async-status-#{name}")
  FileUtils.rm_rf(dir)
  Dir.mkdir_p(dir)
  home = PluginSpecHelper.tmp_path("async-status-#{name}-home")
  Dir.mkdir_p(home)
  playbook = PluginSpecHelper.tmp_path("async-status-#{name}.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - ansible.builtin.command: #{command}
          async: #{async}
          poll: 0
    YAML
  output = IO::Memory.new
  status = Process.run(BINARY, [playbook], output: output, error: output, chdir: PROJECT_ROOT,
    env: {"PATH" => ENV["PATH"], "HOME" => home, "LANG" => "C.UTF-8", "ANSIBLE_ASYNC_DIR" => dir})
  status.success?.must_equal(true)
  dir
end

# The job id's status file: "j<digits>.<pid>" with no suffix (the config is
# "<jid>.config.json", and a tmp file ends in ".tmp").
private def status_files(dir : String) : Array(String)
  Dir.children(dir).select { |name| name.matches?(/\Aj\d+\.\d+\z/) }.map { |name| File.join(dir, name) }
end

private def wait_until(seconds : Int32, &) : Bool
  deadline = Time.instant + seconds.seconds
  until yield
    return false if Time.instant > deadline
    sleep 0.05.seconds
  end
  true
end

describe "local async job files written by __async_run" do
  it "writes the timeout record at 0600 when the job outlives its budget" do
    dir = run_async_command("timeout", "sleep 5", 1)

    wait_until(20) { status_files(dir).any? { |path| File.read(path).includes?("Timeout exceeded") } }.must_equal(true)
    path = status_files(dir).first
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
    record = JSON.parse(File.read(path)).as_h
    record["msg"].as_s.must_equal("Timeout exceeded")
    record["failed"].as_bool.must_equal(true)
    (record["child_pid"].as_i64 > 0).must_equal(true)
    Dir.glob(File.join(dir, "*.tmp")).must_be_empty
  end

  it "writes the finished status file at 0600 and removes the job config after it" do
    dir = run_async_command("finished", "echo finished-job", 30)

    wait_until(20) { status_files(dir).any? { |path| File.read(path).includes?("\"finished\":true") } }.must_equal(true)
    path = status_files(dir).first
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
    result = JSON.parse(File.read(path)).as_h
    result["stdout"].as_s.strip.must_equal("finished-job")
    result["finished"].as_bool.must_equal(true)
    Dir.glob(File.join(dir, "*.tmp")).must_be_empty

    config = File.join(dir, "#{File.basename(path)}.config.json")
    wait_until(20) { !File.exists?(config) }.must_equal(true)
  end
end
