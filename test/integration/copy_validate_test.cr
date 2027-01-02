require "digest/sha1"
require "file_utils"
require "../minitest_helper"

# Runs the compiled binary against real playbooks, since this is about
# plugins/copy.cr's own filesystem staging/validate behavior, not
# reachable from a unit spec.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

# `copy:` previously had no `validate:` handling at all (unlike
# `template:`, which supports it) - see KNOWN_MISSING.md's own
# (now-fixed) writeup. Mirrors template.cr's own staging approach:
# staged under Dir.tempdir (remote_tmp-style), validated, then moved into
# place via FileUtils.mv (falls back to copy-then-delete on a
# cross-device move).
describe "copy: with validate:" do
  it "writes content: successfully when the validate: command passes" do
    dest = File.tempname("copy-validate-content-dest")
    playbook = File.tempname("copy-validate-content", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: "cat %s"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.read(dest).must_equal("hello world\n")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails the task and leaves dest untouched when validate: fails, for content:" do
    dest = File.tempname("copy-validate-content-fail-dest")
    playbook = File.tempname("copy-validate-content-fail", ".yml")
    # The staged file must not outlive a failed validate; a private TMPDIR
    # lets this test look at it without matching other tests' staging.
    stage = File.join(Dir.tempdir, "copy-validate-stage-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(stage)
    # A validator that keeps the staged bytes and then fails: ansible execs
    # `validate:` with no shell (see PluginHelpers::ValidateCommand), so this
    # cannot be `cp %s <seen>; false` - the `;` would be a literal argument.
    validator = File.join(stage, "keep-then-fail.sh")
    File.write(validator, "#!/bin/sh\ncp \"$1\" #{stage}/seen\nexit 1\n")
    File.chmod(validator, 0o755)
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: "#{validator} %s"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], env: {"TMPDIR" => stage}, output: output, error: output)

    status.success?.must_equal(false)
    # The validate command copies the staged file to "seen" first, so the
    # check below proves staging really happened under the private TMPDIR.
    File.exists?(File.join(stage, "seen")).must_equal(true)
    Dir.children(stage).none?(&.starts_with?(".krikri-playbook-copy-")).must_equal(true)
    # Ansible's copy module fails with fail_json(msg="failed to validate",
    # exit_status=rc, stdout=..., stderr=...) - the wording is
    # "failed to validate", never "Validation failed"
    # (live-verified vs 2.19.11 at -v: the fatal dump is exactly
    # {"changed": false, "checksum": ..., "exit_status": 1,
    # "msg": "failed to validate", "stderr": "", "stderr_lines": [],
    # "stdout": "", "stdout_lines": []}).
    output.to_s.must_include("\"msg\": \"failed to validate\"")
    output.to_s.must_include("\"exit_status\": 1")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dest) if dest && File.exists?(dest)
    FileUtils.rm_rf(stage) if stage && Dir.exists?(stage)
  end

  it "carries the source sha1 as checksum on the no-%s validate failure" do
    dest = File.tempname("copy-validate-nos-dest")
    playbook = File.tempname("copy-validate-nos", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: "24"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # The gate failure is a MODULE result the copy ACTION plugin
    # post-processes: its checksum fill-in adds local_checksum (the source
    # sha1) to failed results too, so the displayed fatal carries it
    # (live-verified vs 2.19.11: {"changed": false, "checksum":
    # "<sha1>", "msg": "validate must contain %s: 24"}).
    output.to_s.must_include("validate must contain %s: 24")
    output.to_s.must_include("\"checksum\": \"#{Digest::SHA1.hexdigest("hello world\n")}\"")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "runs a validator that quotes the staged path itself, from a spaced TMPDIR" do
    stage = File.join(Dir.tempdir, "krikri copy validate dir #{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(stage)
    dest = File.tempname("copy-validate-space-dest")
    playbook = File.tempname("copy-validate-space", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: 'cat "%s"'
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], env: {"TMPDIR" => stage}, output: output, error: output)

    # shlex keeps the playbook's own quoting as ONE word, so a staged path
    # with spaces reaches cat whole (real ansible's argv, not a shell's).
    status.success?.must_equal(true)
    File.read(dest).must_equal("hello world\n")
  ensure
    FileUtils.rm_rf(stage) if stage && Dir.exists?(stage)
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails as run_command's exec failure when the validate: binary is missing" do
    dest = File.tempname("copy-validate-missing-dest")
    playbook = File.tempname("copy-validate-missing", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: "/usr/sbin/named-checkzone db.root %s"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    # aalaesar.manage-bind's "Setup default zones" task (issue #2482): the
    # validator never STARTED, so run_command's own OSError handler fails the
    # module before copy.py's `if rc != 0` branch is reached - msg "Error
    # executing command.", rc = the execve errno, empty streams, and the
    # [Errno 2] exception text the [ERROR] block appends to the msg
    # (live-verified vs ansible-playbook 2.21.6).
    output.to_s.must_include("Module failed: Error executing command: [Errno 2] No such file or directory: b'/usr/sbin/named-checkzone'")
    output.to_s.must_include("\"msg\": \"Error executing command.\"")
    output.to_s.must_include("\"rc\": 2")
    output.to_s.must_include("\"cmd\": \"/usr/sbin/named-checkzone db.root ")
    output.to_s.must_include("\"checksum\": \"#{Digest::SHA1.hexdigest("hello world\n")}\"")
    output.to_s.includes?("failed to validate").must_equal(false)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "copies src: successfully when the validate: command passes" do
    src = File.tempname("copy-validate-src")
    dest = File.tempname("copy-validate-src-dest")
    playbook = File.tempname("copy-validate-src-playbook", ".yml")
    File.write(src, "src content\n")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              src: #{src}
              dest: #{dest}
              validate: "cat %s"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.read(dest).must_equal("src content\n")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "echoes a failing validate: command's stderr raw, PID prefix included" do
    dest = File.tempname("copy-validate-stderr-dest")
    playbook = File.tempname("copy-validate-stderr", ".yml")
    validator = File.tempname("copy-validate-stderr-validator", ".sh")
    # haproxy's config check prefixes every ALERT with the PID of the
    # process that parsed the config, and Ansible hands that stderr
    # through unstripped - so krikri must too, prefix and all. That
    # shape is what scripts/output_parity.sh's [ALERT] pid mask anchors
    # on (see KNOWN_MISSING.md): if the prefix were ever trimmed or
    # rewritten here, the mask would silently stop matching and the
    # per-run PID would look like a real divergence again.
    File.write(validator, <<-SH)
      #!/bin/sh
      echo "[ALERT]    ($$) : parsing [$1] : bad directive" >&2
      exit 1
      SH
    File.chmod(validator, 0o755)
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: "hello world\\n"
              dest: #{dest}
              validate: "#{validator} %s"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(false)
    output.to_s.must_include("\"msg\": \"failed to validate\"")
    # Twice: once in the merged `stderr` string and once as the only
    # `stderr_lines` entry, both keeping the validator's own prefix.
    output.to_s.scan(/\[ALERT\]    \(\d+\) : parsing \[[^\]]+\] : bad directive/).size.must_equal(2)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(validator) if validator && File.exists?(validator)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "gives a new validated dest the setgid destination directory's group" do
    egid = `id -g`.strip.to_i
    other_gid : Int32? = nil
    Process.run("id", ["-G"], output: Process::Redirect::Pipe) do |proc|
      proc.output.gets_to_end.split.each do |part|
        gid = part.to_i?
        if gid && gid != egid && gid != 0
          other_gid = gid
          break
        end
      end
    end
    target_gid = other_gid || skip("needs a supplementary group distinct from the process egid")

    dir = File.tempname("copy-validate-setgid")
    Dir.mkdir_p(dir)
    begin
      File.chown(dir, uid: -1, gid: target_gid)
    rescue File::Error
      skip "cannot set the scratch directory's group"
    end
    File.chmod(dir, 0o2775)
    dest = File.join(dir, "nf")
    playbook = File.tempname("copy-validate-setgid", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy
            ansible.builtin.copy:
              content: x
              dest: #{dest}
              validate: /bin/true %s
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    File.info(dest).group_id.to_i.must_equal(target_gid)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
