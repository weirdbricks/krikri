require "file_utils"
require "../minitest_helper"

private DROPPED_UPLOAD_BINARY = File.join(File.expand_path("../..", __DIR__), "bin", "krikri-playbook")

# Runs scripts and commands on this machine. While <dir>/drop exists, the
# connection dies on the upload step that makes a plugin executable.
private DROPPED_UPLOAD_SSH = <<-SH
  #!/bin/sh
  dir=$(dirname "$0")
  while [ $# -gt 0 ]; do
    case "$1" in
      -O) exit 0 ;;
      --) shift 2; break ;;
      -[bcDEeFIiJLlmOoPpQRSWw]) shift 2 ;;
      -*) shift ;;
      *) shift; break ;;
    esac
  done
  case " $* " in *" rsync --server "*) exit 127 ;; esac
  if [ -e "$dir/drop" ] && [ "$*" = "/bin/sh -s" ]; then
    script=$(cat)
    case "$script" in *"chmod 755"*) echo "Connection reset by peer" >&2; exit 255 ;; esac
    exec /bin/sh -c "$script"
  fi
  exec /bin/sh -c "$*"
  SH

private DROPPED_UPLOAD_SCP = <<-SH
  #!/bin/sh
  for arg; do from=$to; to=$arg; done
  cp "$from" "${to#*:}" && chmod 664 "${to#*:}"
  SH

describe "a connection dropped at the end of a plugin upload" do
  it "is unreachable, and the next run uploads the plugin again" do
    skip "bin/krikri-playbook not built (run ./build.sh first)" unless File.exists?(DROPPED_UPLOAD_BINARY)
    dir = PluginSpecHelper.tmp_path("dropped-upload")
    FileUtils.mkdir_p(File.join(dir, "home"))
    {"ssh" => DROPPED_UPLOAD_SSH, "scp" => DROPPED_UPLOAD_SCP}.each do |name, body|
      File.write(File.join(dir, name), body, perm: 0o755)
    end
    user = PluginSpecHelper.unique_remote_user("kdropped")
    File.write(File.join(dir, "inventory"), "target ansible_connection=ssh ansible_host=127.0.0.1 ansible_user=#{user} " \
                                            "ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{dir}/ssh\n")
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - command: echo hi
      YAML
    run = -> {
      output = IO::Memory.new
      status = Process.run(DROPPED_UPLOAD_BINARY, ["-i", "inventory", "playbook.yml"], chdir: dir,
        input: Process::Redirect::Close, output: output, error: output, clear_env: true,
        env: {"PATH" => "#{dir}:/usr/bin:/bin", "HOME" => "#{dir}/home", "ANSIBLE_NOCOLOR" => "1", "TERM" => "dumb"})
      {status.exit_code, output.to_s}
    }

    File.write(File.join(dir, "drop"), "")
    code, text = run.call
    code.must_equal(4, text)
    text.must_include("Failed to connect to the host via ssh: Connection reset by peer", text)

    File.delete(File.join(dir, "drop"))
    code, text = run.call
    code.must_equal(0, text)
  ensure
    PluginSpecHelper.force_rm_rf(PluginSpecHelper.remote_staging_base(user)) if user
  end
end
