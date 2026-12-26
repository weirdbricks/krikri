require "file_utils"
require "../minitest_helper"

# Issue #3595: ansible-core 2.21.6's ssh.py _file_transport_command treats
# exit 255 as AnsibleConnectionFailure (UNREACHABLE) and any other nonzero
# or negative status as AnsibleError("failed to transfer file to <in>
# <out>:\n<stdout>\n<stderr>"), which FAILS the task. krikri used to book
# every upload failure UNREACHABLE, dropping the host from the play so
# ignore_errors/rescue/following tasks could not work.
private SCP_T3595_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private SCP_T3595_BINARY       = File.join(SCP_T3595_PROJECT_ROOT, "bin", "krikri-playbook")
private SCP_T3595_PLUGIN       = File.join(SCP_T3595_PROJECT_ROOT, "bin", "plugins", "command")

private def scp_t3595_stubs(dir : String, scp_body : String,
                            rsync_failure : String = "echo \"rsync unavailable\" >&2; exit 1",
                            extra : Hash(String, String) = {} of String => String) : String
  stubs = File.join(dir, "stubs")
  FileUtils.mkdir_p(stubs)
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
      *" rsync --server "*) #{rsync_failure} ;;
    esac
    if [ $# -eq 1 ]; then exec /bin/sh -c "$1"; fi
    exec "$@"
  SH
  File.chmod(ssh, 0o755)
  scp = File.join(stubs, "scp")
  File.write(scp, scp_body)
  File.chmod(scp, 0o755)
  extra.each do |name, body|
    path = File.join(stubs, name)
    File.write(path, body)
    File.chmod(path, 0o755)
  end
  stubs
end

private def scp_t3595_inventory(dir : String, user : String, include_local : Bool = false) : Nil
  ssh = File.join(dir, "stubs", "fake-ssh")
  ini = "target ansible_connection=ssh ansible_host=127.0.0.1 ansible_user=#{user} " \
        "ansible_python_interpreter=/usr/bin/python3 ansible_ssh_executable=#{ssh}\n"
  ini += "local ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n" if include_local
  File.write(File.join(dir, "inventory.ini"), ini)
end

private def scp_t3595_run(dir : String, playbook : String = "playbook.yml",
                          extra_args : Array(String) = [] of String,
                          home : String = "home") : {String, Int32}
  output = IO::Memory.new
  status = Process.run(SCP_T3595_BINARY, ["-i", "inventory.ini", playbook] + extra_args,
    output: output, error: output, chdir: dir,
    env: {
      "PATH"            => "#{File.join(dir, "stubs")}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
      "HOME"            => File.join(dir, home),
      "ANSIBLE_NOCOLOR" => "1",
      "TERM"            => "dumb",
    },
    clear_env: true)
  {output.to_s, status.exit_code}
end

private def scp_t3595_ready(dir : String) : Nil
  Dir.mkdir_p(File.join(dir, "home"))
  File.write(File.join(dir, "src.txt"), "hi\n")
  File.write(File.join(dir, "t.j2"), "hello {{ inventory_hostname }}\n")
end

private SCP_T3595_SCP_BOOM = "#!/bin/sh\necho 'scp: boom' >&2\nexit 1\n"

describe "scp upload failure fails the task (issue #3595)" do
  it "fails copy, template, loop items and a block, and keeps running" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-mix-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    Dir.mkdir_p(File.join(dir, "sub"))
    File.write(File.join(dir, "sub", "a.txt"), "hello\n")
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595mix")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - copy: {src: src.txt, dest: /tmp/out-copy}
            ignore_errors: true
          - copy: {content: "hello\n", dest: /tmp/out-content}
            ignore_errors: true
          - copy: {src: sub, dest: /tmp/out-dir}
            ignore_errors: true
          - template: {src: t.j2, dest: /tmp/out-tmpl}
            ignore_errors: true
          - command: "true"
            loop: [1, 2]
            ignore_errors: true
          - block:
              - command: "true"
            rescue:
              - debug: {msg: rescued}
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.includes?("Task failed: failed to transfer file to").must_equal(true, text)
    text.includes?("scp: boom").must_equal(true, text)
    text.includes?("item=1").must_equal(true, text)
    text.includes?("item=2").must_equal(true, text)
    text.includes?("msg\": \"rescued\"").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("unreachable=0").must_equal(true, text)
    text.includes?("failed=0").must_equal(true, text)
    text.includes?("rescued=1").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails each batched task separately" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-batch-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595batch")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - command: "true"
            ignore_errors: true
          - command: "true"
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.lines.count { |line| line.includes?("fatal: [target]: FAILED!") }.must_equal(2, text)
    text.includes?("ignored=2").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails a handler" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-handler-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595hdl")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - debug: {msg: notify}
            changed_when: true
            notify: h
        handlers:
          - name: h
            command: "true"
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(2, text)
    text.includes?("RUNNING HANDLER [h]").must_equal(true, text)
    text.includes?("Task failed: failed to transfer file to").must_equal(true, text)
    text.includes?("fatal: [target]: FAILED!").must_equal(true, text)
    text.includes?("failed=1").must_equal(true, text)
    text.includes?("unreachable=0").must_equal(true, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails Gathering Facts itself" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-gather-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595gth")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        tasks:
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(2, text)
    text.includes?("TASK [Gathering Facts]").must_equal(true, text)
    text.includes?("[ERROR]: Task failed: failed to transfer file to").must_equal(true, text)
    text.includes?("fatal: [target]: FAILED!").must_equal(true, text)
    text.includes?("failed=1").must_equal(true, text)
    text.includes?("unreachable=0").must_equal(true, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails a delegated task against the origin host" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-del-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595del")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user, include_local: true)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: local
        gather_facts: false
        tasks:
          - command: "true"
            delegate_to: target
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.includes?("fatal: [local -> target]: FAILED!").must_equal(true, text)
    text.includes?("ignored=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "keeps exit 255 UNREACHABLE with the scp lead" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-255-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, "#!/bin/sh\necho 'scp: no route' >&2\nexit 255\n")
    user = PluginSpecHelper.unique_remote_user("k3595r255")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - command: "true"
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(4, text)
    text.includes?("UNREACHABLE!").must_equal(true, text)
    text.includes?("Failed to connect to the host via scp: scp: no route").must_equal(true, text)
    text.includes?("unreachable=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails the task when scp is killed by a signal" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-kill-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, "#!/bin/sh\nkill -9 $$\n")
    user = PluginSpecHelper.unique_remote_user("k3595kill")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - copy: {src: src.txt, dest: /tmp/out-copy}
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.includes?("FAILED!").must_equal(true, text)
    fatal = text.lines.find { |line| line.includes?("fatal: [target]: FAILED!") }
    fatal.not_nil!.ends_with?(":\"}").must_equal(true, fatal)
    text.includes?("ignored=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails a lazy include_tasks upload without an unhandled exception" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-lazy-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595lazy")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "inc.yml"), "- command: \"true\"\n  ignore_errors: true\n")
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - include_tasks: inc.yml
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.includes?("Task failed: failed to transfer file to").must_equal(true, text)
    text.includes?("ignored=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "fails a task under the persistent daemon" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-daemon-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM)
    user = PluginSpecHelper.unique_remote_user("k3595daemon")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - copy: {src: src.txt, dest: /tmp/out-copy}
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir, extra_args: ["--persistent-daemon"])
    code.must_equal(0, text)
    text.includes?("FAILED!").must_equal(true, text)
    text.includes?("ignored=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "surfaces the remote side's No space left on device from rsync" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-rsync-disk-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM,
      rsync_failure: "echo \"rsync: [receiver] write failed: No space left on device (28)\" >&2; exit 12")
    user = PluginSpecHelper.unique_remote_user("k3595rdisk")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - copy: {src: src.txt, dest: /tmp/out-copy}
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(0, text)
    text.includes?("No space left on device").must_equal(true, text)
    text.includes?("rsync: [receiver] write failed").must_equal(true, text)
    text.includes?("FAILED!").must_equal(true, text)
    text.includes?("ignored=1").must_equal(true, text)
    text.includes?("msg\": \"still here\"").must_equal(true, text)
    text.includes?("UNREACHABLE").must_equal(false, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end

  it "surfaces the remote side's No space left on device from mkdir" do
    skip "bin/krikri-playbook and plugin binaries not built (run ./build.sh first)" unless File.exists?(SCP_T3595_BINARY) && File.exists?(SCP_T3595_PLUGIN)
    dir = PluginSpecHelper.tmp_path("scp3595-mkdir-disk-#{Random::Secure.hex(4)}")
    scp_t3595_ready(dir)
    scp_t3595_stubs(dir, SCP_T3595_SCP_BOOM,
      extra: {"mkdir" => "#!/bin/sh\necho \"mkdir: cannot create: No space left on device\" >&2\nexit 1\n"})
    user = PluginSpecHelper.unique_remote_user("k3595mdisk")
    staging_base = PluginSpecHelper.remote_staging_base(user)
    scp_t3595_inventory(dir, user)
    File.write(File.join(dir, "playbook.yml"), <<-YAML)
      - hosts: target
        gather_facts: false
        tasks:
          - copy: {src: src.txt, dest: /tmp/out-copy}
            ignore_errors: true
          - debug: {msg: still here}
      YAML
    text, code = scp_t3595_run(dir)
    code.must_equal(4, text)
    text.includes?("No space left on device").must_equal(true, text)
    text.includes?("mkdir: cannot create").must_equal(true, text)
    text.includes?("UNREACHABLE!").must_equal(true, text)
    text.includes?("unreachable=1").must_equal(true, text)
    text.includes?("Unhandled exception").must_equal(false, text)
  ensure
    PluginSpecHelper.force_rm_rf(staging_base) if staging_base
    PluginSpecHelper.force_rm_rf(dir) if dir
  end
end
