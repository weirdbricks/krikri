require "file_utils"
require "../minitest_helper"

# Issue #2849: krikri refuses to use a /var/tmp plugin staging tree that is
# foreign-owned or symlinked. That check is deliberate krikri hardening, not
# an Ansible behavior - the dir is sticky-world, so whoever owns a
# pre-created `.krikri-playbook-<user>-<hash>` could have planted the very
# plugin binaries the run would `sudo -n` execute (the CVE-2014-3498
# pre-creation attack Ansible's own per-user temp dirs answer). It must not
# be weakened.
#
# What was missing was a way OUT: the refusal surfaced only as UNREACHABLE
# with "Remove it manually after verifying", which does not say who owns
# the tree (the benign case is a leftover from a run under another local
# user, e.g. a sudo'd benchmark or test suite) or what command clears it.
# A sibling spec faked an ssh target connecting as root, so one such
# leftover wedged it for every later run. This spec pins the operator-facing
# message: the owner uid, and the exact remedy command.
#
# The planted tree here is a SYMLINK, the second shape the check refuses and
# the only one a spec can create without root; the foreign-owner branch
# produces the same message line (with the owner's uid instead of the
# symlink wording).
private PROJECT_ROOT_2849 = File.expand_path("../..", __DIR__)
private BINARY_2849       = File.join(PROJECT_ROOT_2849, "bin", "krikri-playbook")

private SSH_STUB_2849 = <<-'SH'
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

describe "plugin staging dir refusal (issue #2849)" do
  it "names the owner and the exact removal command instead of a bare UNREACHABLE" do
    skip "bin/krikri-playbook not built (run ./build.sh first)" unless File.exists?(BINARY_2849)

    dir = PluginSpecHelper.tmp_path("staging-refusal-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(File.join(dir, "home"))
    ssh_stub = File.join(stubs, "ssh")
    File.write(ssh_stub, SSH_STUB_2849)
    File.chmod(ssh_stub, 0o755)

    remote_user = PluginSpecHelper.unique_remote_user("k2849refuse")
    staging_base = PluginSpecHelper.remote_staging_base(remote_user)
    planted_target = File.join(dir, "planted-tree")
    FileUtils.mkdir_p(planted_target)

    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: stubhost
        gather_facts: false
        tasks:
          - name: upload a plugin through the stubbed transport
            ansible.builtin.command: /bin/true
      YAML
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [remote]
      stubhost ansible_connection=ssh ansible_host=stubhost ansible_user=#{remote_user} ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh_stub}
      INI

    begin
      File.delete(staging_base) if File.symlink?(staging_base)
      FileUtils.rm_rf(staging_base)
      File.symlink(planted_target, staging_base)

      output = IO::Memory.new
      status = Process.run(BINARY_2849, ["-i", inventory, playbook],
        output: output, error: output,
        chdir: dir,
        env: {"HOME" => File.join(dir, "home"), "PATH" => "#{stubs}:#{ENV["PATH"]?}"})
      text = output.to_s

      # Refused, not silently used: the planted target is untouched and the
      # host goes UNREACHABLE the way ansible reports a dead transport.
      status.exit_code.must_equal(4)
      Dir.children(planted_target).empty?.must_equal(true, "staged into a planted tree: #{text}")
      text.must_include("unreachable=1")

      # The operator can tell WHAT she is looking at and HOW to clear it.
      text.must_include("Refusing to use plugin staging dir #{staging_base} on stubhost")
      text.must_include("or a symlink on this host")
      text.must_include("Verify no krikri run is using it")
      text.must_include("`sudo rm -rf #{staging_base}`")
      text.wont_include("Failed to connect to the host via ssh")
    ensure
      File.delete(staging_base) if File.symlink?(staging_base)
      PluginSpecHelper.force_rm_rf(staging_base)
      PluginSpecHelper.force_rm_rf(planted_target)
    end
  end

  it "words the refusal as krikri's own check, not an ssh connection failure (issue #3794)" do
    skip "bin/krikri-playbook not built (run ./build.sh first)" unless File.exists?(BINARY_2849)

    dir = PluginSpecHelper.tmp_path("staging-refusal-wording-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(File.join(dir, "home"))
    ssh_stub = File.join(stubs, "ssh")
    File.write(ssh_stub, SSH_STUB_2849)
    File.chmod(ssh_stub, 0o755)

    remote_user = PluginSpecHelper.unique_remote_user("k3794word")
    staging_base = PluginSpecHelper.remote_staging_base(remote_user)
    planted_target = File.join(dir, "planted-tree")
    FileUtils.mkdir_p(planted_target)

    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: stubhost
        gather_facts: false
        tasks:
          - name: upload a plugin through the stubbed transport
            ansible.builtin.command: /bin/true
      YAML
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [remote]
      stubhost ansible_connection=ssh ansible_host=stubhost ansible_user=#{remote_user} ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh_stub} ansible_pipelining=true
      INI

    begin
      File.delete(staging_base) if File.symlink?(staging_base)
      FileUtils.rm_rf(staging_base)
      File.symlink(planted_target, staging_base)

      output = IO::Memory.new
      status = Process.run(BINARY_2849, ["-i", inventory, playbook],
        output: output, error: output,
        chdir: dir,
        env: {"HOME" => File.join(dir, "home"), "PATH" => "#{stubs}:#{ENV["PATH"]?}"})
      text = output.to_s

      status.exit_code.must_equal(4)
      text.must_include("Task failed: Refusing to use plugin staging dir #{staging_base} on stubhost")
      text.wont_include("Failed to connect to the host via ssh")
      text.wont_include("Data could not be sent to remote host")
    ensure
      File.delete(staging_base) if File.symlink?(staging_base)
      PluginSpecHelper.force_rm_rf(staging_base)
      PluginSpecHelper.force_rm_rf(planted_target)
      PluginSpecHelper.force_rm_rf(dir)
    end
  end

  it "keeps the lazy-upload refusal wording free of ssh's lead (issue #3794)" do
    skip "bin/krikri-playbook not built (run ./build.sh first)" unless File.exists?(BINARY_2849)

    dir = PluginSpecHelper.tmp_path("staging-refusal-lazy-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(File.join(dir, "home"))
    ssh_stub = File.join(stubs, "ssh")
    File.write(ssh_stub, SSH_STUB_2849)
    File.chmod(ssh_stub, 0o755)

    remote_user = PluginSpecHelper.unique_remote_user("k3794lazy")
    staging_base = PluginSpecHelper.remote_staging_base(remote_user)
    planted_target = File.join(dir, "planted-tree")
    FileUtils.mkdir_p(planted_target)

    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: stubhost
        gather_facts: false
        tasks:
          - name: lazy upload through the stubbed transport
            ansible.builtin.command: /bin/true
            vars:
              ansible_port: 22
      YAML
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [remote]
      stubhost ansible_connection=ssh ansible_host=stubhost ansible_user=#{remote_user} ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh_stub} ansible_pipelining=true
      INI

    begin
      File.delete(staging_base) if File.symlink?(staging_base)
      FileUtils.rm_rf(staging_base)
      File.symlink(planted_target, staging_base)

      output = IO::Memory.new
      status = Process.run(BINARY_2849, ["-i", inventory, playbook],
        output: output, error: output,
        chdir: dir,
        env: {"HOME" => File.join(dir, "home"), "PATH" => "#{stubs}:#{ENV["PATH"]?}"})
      text = output.to_s

      status.exit_code.must_equal(4)
      text.must_include("Task failed: Refusing to use plugin staging dir #{staging_base} on stubhost")
      text.wont_include("Failed to connect to the host via ssh")
      text.wont_include("Data could not be sent to remote host")
    ensure
      File.delete(staging_base) if File.symlink?(staging_base)
      PluginSpecHelper.force_rm_rf(staging_base)
      PluginSpecHelper.force_rm_rf(planted_target)
      PluginSpecHelper.force_rm_rf(dir)
    end
  end
end
