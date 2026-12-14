require "file_utils"
require "../minitest_helper"

# A template: action plugin that crashes while a REMOTE batch group's steps
# are being prepared printed ansible's conditional [ERROR] chain a second
# time, ahead of the crash block's own (issue #1997, dev-sec.ssh-hardening's
# opensshd.conf.j2 carrying `#jinja2: trim_blocks: "true"`).
#
# The batched consumer emits a deferred chain when a member's `when:` raised
# during the group build. It decided that from the failure's TEXT, and the
# template action's crash msg starts with the same "Syntax error in
# template:" wording a braced `when:` failure carries - so the block was
# rendered with the when: token as its caused-by Origin, then the genuine
# crash chain followed it.
#
# Batching only engages off the local connection, so this spec fakes the
# transport instead of requiring an sshd: a stub ansible_ssh_executable runs
# commands locally and a stub scp copies onto the same filesystem. Only the
# pre-upload copy runs before the controller-side render fails, so no remote
# module ever executes.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private BATCH_SSH_STUB = <<-'SH'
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

private BATCH_SCP_STUB = <<-'SH'
  #!/bin/sh
  args=""
  recursive=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -S|-P|-i|-o|-F|-c|-l|-J|-X|-D|-B) shift 2 ;;
      -r) recursive="-r"; shift ;;
      -*) shift ;;
      *) args="$args $1"; shift ;;
    esac
  done
  [ -z "$args" ] && exit 1
  dest=${args##* }
  src=${args% *}
  src=${src##* }
  src=${src#*:}
  dest=${dest#*:}
  mkdir -p "$(dirname "$dest")" 2>/dev/null
  exec cp $recursive "$src" "$dest"
  SH

describe "batched template action crash" do
  it "prints the crash chain once, without a bogus conditional chain at the when: token" do
    dir = PluginSpecHelper.tmp_path("batch-template-crash-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    FileUtils.mkdir_p(File.join(dir, "home"))
    ssh_stub = File.join(stubs, "ssh")
    File.write(ssh_stub, BATCH_SSH_STUB)
    File.chmod(ssh_stub, 0o755)
    scp_stub = File.join(stubs, "scp")
    File.write(scp_stub, BATCH_SCP_STUB)
    File.chmod(scp_stub, 0o755)

    template = File.join(dir, "opensshd.conf.j2")
    File.write(template, <<-J2)
      #jinja2: trim_blocks: "true", lstrip_blocks: "true"
      hello
      J2
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: batchcrashtarget
        gather_facts: false
        tasks:
          - name: create sshd_config and set permissions to root/600
            ansible.builtin.template:
              src: opensshd.conf.j2
              dest: /etc/ssh/sshd_config
            when: 1 == 1
          - name: follow-up
            ansible.builtin.command: /bin/true
      YAML
    # A connecting user of this run's own keeps its /var/tmp staging tree
    # private. Reusing a shared name ("root", as this spec did) meant a
    # tree another local user left behind made the staging-dir hardening
    # check refuse it, turning the whole spec UNREACHABLE (issue #2849).
    remote_user = PluginSpecHelper.unique_remote_user("k2849")
    staging_base = PluginSpecHelper.remote_staging_base(remote_user)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, <<-INI)
      [remote]
      batchcrashtarget ansible_connection=ssh ansible_host=batchcrashtarget ansible_user=#{remote_user} ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh_stub}
      INI

    begin
      output = IO::Memory.new
      status = Process.run(BINARY, ["-i", inventory, playbook],
        output: output, error: output,
        chdir: dir,
        env: {"HOME" => File.join(dir, "home"), "PATH" => "#{stubs}:#{ENV["PATH"]?}"})

      text = output.to_s
      error_text = "Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>"
      status.exit_code.must_equal(2)
      text.scan("[ERROR]: Task failed: #{error_text}").size.must_equal(1)
      text.must_include("<<< caused by >>>")
      text.must_include("#{error_text}\nOrigin: #{template}")
      # The bogus chain pinned its caused-by Origin at the task's when: value.
      text.wont_include("^ column 13")
    ensure
      PluginSpecHelper.force_rm_rf(staging_base)
    end
  end
end
