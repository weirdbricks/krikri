require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# raw: must run the command over the connection itself, never through a
# staged plugin binary - that is the only way it can bootstrap a host where
# no module can run yet (issue #2795: a fresh Debian 13 server could not load
# the uploaded shell binary's libyaml dependency, so the very task meant to
# install it failed). Both tests below run the real binary from a scratch
# directory with NO plugins/ beside it, so any attempt to resolve a plugin
# binary fails loudly instead of silently working out of ./bin/plugins.
describe "raw: direct dispatch" do
  it "runs over a local connection with no plugin binaries available at all" do
    dir = PluginSpecHelper.tmp_path("raw-direct-local-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    exe = File.join(dir, "krikri-playbook")
    File.link(BINARY, exe)

    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.raw: echo raw-direct-ok; exit 3
            ignore_errors: true
      YAML

    output = IO::Memory.new
    status = Process.run(exe, ["-i", "localhost,", playbook],
      chdir: dir, output: output, error: output,
      env: {"KRIKRI_PLUGIN_PATH" => nil})

    File.exists?(File.join(dir, "plugins")).must_equal(false)
    status.success?.must_equal(true)
    output.to_s.must_include("raw-direct-ok")
    output.to_s.must_include(%("rc": 3))
    output.to_s.must_include("ignored=1")
  end

  it "runs a remote command with ssh -tt and returns the connection's own capture" do
    dir = PluginSpecHelper.tmp_path("raw-direct-remote-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    exe = File.join(dir, "krikri-playbook")
    File.link(BINARY, exe)

    fake_ssh = File.join(dir, "fake-ssh")
    File.write(fake_ssh, <<-'SCRIPT')
      #!/bin/sh
      printf '%s\n' "$@" > fake-ssh-argv.txt
      printf 'raw-remote-ok\r\n'
      printf 'Shared connection to raw.example closed.\r\n' >&2
      SCRIPT
    File.chmod(fake_ssh, 0o755)

    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [rawhost]
      raw.example ansible_connection=ssh ansible_ssh_executable=#{fake_ssh} ansible_host=raw.example
      INI
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: rawhost
        gather_facts: false
        tasks:
          - ansible.builtin.raw: echo hi
      YAML

    output = IO::Memory.new
    status = Process.run(exe, ["-i", inventory, playbook],
      chdir: dir, output: output, error: output,
      env: {"KRIKRI_PLUGIN_PATH" => nil})

    status.success?.must_equal(true)
    output.to_s.must_include("changed: [raw.example]")
    argv = File.read(File.join(dir, "fake-ssh-argv.txt")).lines
    argv.must_include("-tt")
    argv.includes?("raw.example").must_equal(true)
    argv.includes?(%(User="root")).must_equal(false)
    argv.last.must_equal("echo hi")
  end

  it "runs a remote raw command through its own executable option once" do
    dir = PluginSpecHelper.tmp_path("raw-direct-exe-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    exe = File.join(dir, "krikri-playbook")
    File.link(BINARY, exe)

    fake_ssh = File.join(dir, "fake-ssh")
    File.write(fake_ssh, <<-'SCRIPT')
      #!/bin/sh
      printf '%s\n' "$@" > fake-ssh-argv.txt
      printf 'raw-remote-ok\r\n'
      SCRIPT
    File.chmod(fake_ssh, 0o755)

    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [rawhost]
      raw.example ansible_connection=ssh ansible_ssh_executable=#{fake_ssh} ansible_shell_executable=/bin/bash ansible_host=raw.example
      INI
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: rawhost
        gather_facts: false
        tasks:
          - ansible.builtin.raw:
              _raw_params: echo hi
              executable: /usr/bin/python3
      YAML

    output = IO::Memory.new
    status = Process.run(exe, ["-i", inventory, playbook],
      chdir: dir, output: output, error: output,
      env: {"KRIKRI_PLUGIN_PATH" => nil})

    status.success?.must_equal(true)
    argv = File.read(File.join(dir, "fake-ssh-argv.txt")).lines
    argv.last.must_equal("/usr/bin/python3 -c 'echo hi'")
  end
end

describe "raw: async" do
  it "fails with ActionBase.run's refusal instead of launching a job" do
    playbook = File.tempname("raw-async", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.raw: echo hi
            async: 5
            poll: 0
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", "localhost,", playbook], output: output, error: output)
    status.exit_code.must_equal(2)
    output.to_s.must_include("[ERROR]: Task failed: This action (ansible.builtin.raw) does not support async.")
    output.to_s.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "This action (ansible.builtin.raw) does not support async."}))
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end

describe "raw: timeout" do
  it "kills a local raw command at the task's timeout: budget" do
    playbook = File.tempname("raw-timeout", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.raw: sleep 30
            timeout: 1
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", "localhost,", playbook], output: output, error: output)
    status.exit_code.must_equal(2)
    output.to_s.must_include("[ERROR]: Task failed: Timed out after 1 second(s).")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
