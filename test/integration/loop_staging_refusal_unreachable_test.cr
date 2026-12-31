require "file_utils"
require "../minitest_helper"

# Issue #3583: a staging-dir refusal on the LOOP batched path
# (execute_looped_task -> prepare_batch_step -> ensure_uploaded) used to
# escape as an unhandled exception and end the whole run with a Crystal
# backtrace. It must book only that host UNREACHABLE, the same shape the
# pre-upload pass produces for a non-loop task, and let other hosts go on.
#
# The task-level ansible_port var makes play_has_connection_override? true,
# so the eager pre-upload pass does not book this host unreachable and the
# refusal is reached lazily inside prepare_batch_step.
private PROJECT_ROOT_3583 = File.expand_path("../..", __DIR__)
private BINARY_3583       = File.join(PROJECT_ROOT_3583, "bin", "krikri-playbook")

private SSH_STUB_3583 = <<-'SH'
  #!/bin/sh
  while [ $# -gt 0 ]; do
    case "$1" in
      -[bcDEeFIiJLlmOoPpQRSWw]) shift 2 ;;
      --) shift; break ;;
      -*) shift ;;
      *) break ;;
    esac
  done
  [ $# -gt 0 ] && shift
  exec /bin/sh -c "$*"
  SH

describe "loop staging dir refusal books UNREACHABLE and keeps other hosts (issue #3583)" do
  it "does not escape with an unhandled exception and runs the other host" do
    skip "bin/krikri-playbook not built (run ./build.sh first)" unless File.exists?(BINARY_3583)

    dir = PluginSpecHelper.tmp_path("loop-staging-refusal-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(File.join(dir, "home"))
    ssh_stub = File.join(stubs, "ssh")
    File.write(ssh_stub, SSH_STUB_3583)
    File.chmod(ssh_stub, 0o755)

    remote_user = PluginSpecHelper.unique_remote_user("k3583loop")
    staging_base = PluginSpecHelper.remote_staging_base(remote_user)
    planted_target = File.join(dir, "planted-tree")
    FileUtils.mkdir_p(planted_target)

    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: loop a command that lazy-uploads on the refusing host
            ansible.builtin.command: /bin/true
            vars:
              ansible_port: 22
            loop: [1, 2]
      YAML
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [remote]
      stubhost ansible_connection=ssh ansible_host=stubhost ansible_user=#{remote_user} ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh_stub}
      localnode ansible_connection=local ansible_python_interpreter=/usr/bin/python3
      INI

    begin
      File.delete(staging_base) if File.symlink?(staging_base)
      FileUtils.rm_rf(staging_base)
      File.symlink(planted_target, staging_base)

      output = IO::Memory.new
      status = Process.run(BINARY_3583, ["-i", inventory, playbook],
        output: output, error: output,
        chdir: dir,
        env: {"HOME" => File.join(dir, "home"), "PATH" => "#{stubs}:#{ENV["PATH"]?}"})
      text = output.to_s

      status.exit_code.must_equal(4)
      Dir.children(planted_target).empty?.must_equal(true, "staged into a planted tree: #{text}")
      text.wont_include("Unhandled exception")
      text.must_include("Refusing to use plugin staging dir #{staging_base} on stubhost")
      text.wont_include("Failed to connect to the host via ssh")
      text.wont_include("Data could not be sent to remote host")
      text.must_include("UNREACHABLE")
      text.must_include("unreachable=1")
      # The local host's looped command ran, so the refusing host did not
      # bring the rest of the play down with it.
      text.must_include("changed: [localnode]")
      text.must_match(/localnode +: ok=1\b/)
    ensure
      File.delete(staging_base) if File.symlink?(staging_base)
      PluginSpecHelper.force_rm_rf(staging_base)
      PluginSpecHelper.force_rm_rf(planted_target)
      PluginSpecHelper.force_rm_rf(dir)
    end
  end
end
