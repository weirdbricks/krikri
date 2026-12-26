require "file_utils"
require "../minitest_helper"

# Issue #3594: the plugin upload's per-file scp fallback can fail with scp's
# own "scp: Connection closed" as the ONLY output (for example the case's
# fake-ssh answering the SFTP subsystem request with its silent exit 255).
# report_unreachable stripped both the upload framing and that trailing scp
# line, leaving ansible's "Failed to connect to the host via ssh:" lead with
# an empty detail. The transcript must keep what the failed transfer said.
private SCP_DETAIL_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private SCP_DETAIL_BINARY       = File.join(SCP_DETAIL_PROJECT_ROOT, "bin", "krikri-playbook")
private SCP_DETAIL_PLUGIN       = File.join(SCP_DETAIL_PROJECT_ROOT, "bin", "plugins", "command")

describe "scp fallback keeps its stderr detail (issue #3594)" do
  it "reports scp's message instead of ending the ssh detail at the colon" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_DETAIL_BINARY) && File.exists?(SCP_DETAIL_PLUGIN)
    dir = PluginSpecHelper.tmp_path("ssh-scp-detail-#{Random::Secure.hex(4)}")
    FileUtils.rm_rf(dir)
    stubs = File.join(dir, "stubs")
    home = File.join(dir, "home")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(home)

    # A stub ssh that runs remote commands locally (like the corpus
    # fake-ssh) but refuses the rsync server so the scp fallback runs.
    ssh = File.join(stubs, "fake-ssh")
    File.write(ssh, <<-SH)
      #!/bin/sh
      while [ $# -gt 0 ]; do
        case "$1" in
          -O) exit 0 ;;
          --) shift 2; break ;;
          -[bcDEeFIiJLlmOoPpQRSWw]) shift 2 ;;
          -*) shift ;;
          *) shift; break ;;
        esac
      done
      case " $* " in
        *" rsync --server "*) echo "rsync unavailable" >&2; exit 1 ;;
      esac
      if [ $# -eq 1 ]; then exec /bin/sh -c "$1"; fi
      exec "$@"
    SH
    File.chmod(ssh, 0o755)

    scp = File.join(stubs, "scp")
    File.write(scp, "#!/bin/sh\necho 'scp: Connection closed' >&2\nexit 255\n")
    File.chmod(scp, 0o755)

    user = PluginSpecHelper.unique_remote_user("k3594scp")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "target ansible_connection=ssh ansible_host=127.0.0.1 ansible_user=#{user} " \
                          "ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh}\n")
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - ansible.builtin.command: "true"
      YAML

    output = IO::Memory.new
    status = Process.run(SCP_DETAIL_BINARY, ["-i", inventory, playbook],
      output: output, error: output, chdir: dir,
      env: {
        "PATH"            => "#{stubs}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "HOME"            => home,
        "ANSIBLE_NOCOLOR" => "1",
        "TERM"            => "dumb",
      },
      clear_env: true)
    text = output.to_s

    status.exit_code.must_equal(4, text)
    text.includes?("UNREACHABLE!").must_equal(true, text)
    # ssh.py _file_transport_command's 255 lead names the transfer method
    # (real: "Failed to connect to the host via scp:"; issue #3595).
    text.includes?("Failed to connect to the host via scp: scp: Connection closed").must_equal(true, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end
end
