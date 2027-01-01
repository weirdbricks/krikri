require "../minitest_helper"
require "../../src/krikri/plugin_helpers/run_command_failure"

# Failure-path result SHAPE parity for command/shell, found via the
# podman-diff harness (testing/podman-diff/cases/command_edge_cases.yml):
# Ansible's command/shell module fails these cases inside
# AnsibleModule.run_command / before any process spawns, so the
# registered result keeps the FULL command-module shape (cmd, stdout,
# stdout_lines, stderr, stderr_lines, start, end, delta) - with rc
# absent for a chdir failure (its rc is None, and ansible-core 2.21's
# result normalization drops null-valued declared fields) or the raw
# OSError errno for a bad shell executable - and changed stays FALSE.
describe "command/shell failure-path result shape" do
  describe "command with a nonexistent chdir" do
    it "fails with the full result shape and NO rc key (ansible drops the null rc)" do
      result = PluginSpecHelper.run("command", {
        "cmd"   => "pwd",
        "chdir" => "/nonexistent-krikri-spec-dir-zzz",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      # ansible-core 2.21.6's rendered/registered result has no rc at all
      # (command.py seeds rc=None, but the controller's result
      # normalization omits null-valued declared fields). start/end/delta
      # are extra keys, not declared fields, so they survive as nulls.
      result.as_h.has_key?("rc").must_equal(false)
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["stdout_lines"].as_a.must_be_empty
      result["stderr_lines"].as_a.must_be_empty
      result["start"].raw.must_be_nil
      result["end"].raw.must_be_nil
      result["delta"].raw.must_be_nil
      # Ansible's fatal msg is the generic text; the path lives only in
      # the [ERROR] block's detail (carried in _ansible_error_detail)
      result["msg"].as_s.must_equal("Unable to change directory before execution.")
      result["_ansible_error_detail"].as_s.must_include("/nonexistent-krikri-spec-dir-zzz")
    end
  end

  # Issue #3942: real command.py performs the actual os.chdir(chdir), so an
  # existing 000 directory (or a path below a non-searchable ancestor) fails
  # with the kernel's EACCES - File.directory? passes the first and raises
  # File::Error for the second, letting the task reach spawn/the shell's cd.
  describe "command/shell with a non-searchable chdir" do
    it "fails like os.chdir with EACCES for an existing 000 directory and a path beneath it" do
      dir = PluginSpecHelper.tmp_path("chdir-eacces")
      sub = File.join(dir, "sub")
      Dir.mkdir_p(sub)
      File.chmod(dir, 0o000)
      begin
        {"command" => "pwd", "shell" => "pwd"}.each do |plugin, cmd|
          [dir, sub].each do |path|
            result = PluginSpecHelper.run(plugin, {"cmd" => cmd, "chdir" => path})

            result["failed"].as_bool.must_equal(true)
            result["changed"].as_bool.must_equal(false)
            result["msg"].as_s.must_equal("Unable to change directory before execution.")
            result.as_h.has_key?("rc").must_equal(false)
            result["_ansible_error_detail"].as_s.must_equal(
              "Unable to change directory before execution: [Errno 13] Permission denied: b'#{path}'")
          end
        end
      ensure
        File.chmod(dir, 0o700)
      end
    end
  end

  describe "command/shell with a chdir whose parent is a regular file" do
    it "reports the chdir errno as ENOTDIR, not ENOENT" do
      file = File.join(PluginSpecHelper.tmp_path("chdir-enotdir"), "priv.pem")
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, "")
      path = File.join(file, "sub")

      result = PluginSpecHelper.run("command", {
        "cmd"   => "pwd",
        "chdir" => path,
      })

      result["failed"].as_bool.must_equal(true)
      result["_ansible_error_detail"].as_s.must_equal(
        "Unable to change directory before execution: [Errno 20] Not a directory: b'#{path}'")
    end
  end

  describe "shell with a nonexistent executable" do
    it "fails with changed false and the OSError errno as rc (not a shell exit code)" do
      result = PluginSpecHelper.run("shell", {
        "cmd"        => "echo hi",
        "executable" => "/nonexistent-krikri-spec-shell-zzz",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(2)
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
    end

    it "fails with EACCES (13) when the executable exists but is not executable" do
      not_executable = File.tempname("krikri-shell-exec")
      File.write(not_executable, "#!/bin/sh\n")
      File.chmod(not_executable, 0o644)
      begin
        result = PluginSpecHelper.run("shell", {
          "cmd"        => "echo hi",
          "executable" => not_executable,
        })
      ensure
        File.delete(not_executable)
      end

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(13)
    end
  end

  describe "shell with a nonexistent chdir" do
    it "fails with changed false and NO rc key before the shell runs (ansible drops the null rc)" do
      result = PluginSpecHelper.run("shell", {
        "cmd"   => "pwd",
        "chdir" => "/nonexistent-krikri-spec-dir-zzz",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      # ansible-core 2.21.6 omits the null-valued rc field from the result;
      # emitting `rc: null` here was the issue #947 shell divergence.
      result.as_h.has_key?("rc").must_equal(false)
      result["stdout"].as_s.must_equal("")
    end
  end

  describe "shell with an existing executable (unchanged behavior)" do
    it "still runs through the requested shell" do
      result = PluginSpecHelper.run("shell", {
        "cmd"        => "echo shell-ok",
        "executable" => "/bin/bash",
      })

      # command/shell are the exception to "success results carry no failed
      # key": their exit_json result reports `failed: false` explicitly
      # (live-compared against 2.19.11 via a registered result dump).
      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(0)
      result["stdout"].as_s.must_equal("shell-ok")
    end
  end

  # A spawn that never started is failed by Ansible's run_command with its
  # OWN shape, not the module's: the fixed message "Error executing
  # command.", the OS errno as rc, empty stdout/stderr, and `cmd` set to
  # the shlex-quoted join of the argv it tried to spawn (a STRING, not
  # the list a successful run reports). The OSError text only reaches the
  # [ERROR] block. Found by the kpg30 sweep on a `command:` task whose
  # cmd: was not a string; live-verified against 2.19.11 for both
  # modules, e.g. `command: /does/not/exist/anywhere` failing with
  # {"changed": false, "cmd": "/does/not/exist/anywhere", "msg": "Error
  # executing command.", "rc": 2, "stderr": "", "stdout": ""}.
  describe "command with a nonexistent executable" do
    it "fails with Ansible's run_command spawn shape, not a changed result with the OSError text as stderr" do
      result = PluginSpecHelper.run("command", {"cmd" => "/does/not/exist/anywhere --version"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(2)
      result["cmd"].as_s.must_equal("/does/not/exist/anywhere --version")
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["stdout_lines"].as_a.must_be_empty
      result["stderr_lines"].as_a.must_be_empty
      # Python's str(OSError) on the bytes argv run_command hands Popen -
      # this is what the [ERROR] block composes into "Error executing
      # command: <exception>".
      result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/does/not/exist/anywhere'")
    end

    it "shlex-quotes an argv element that needs it in the reported cmd" do
      result = PluginSpecHelper.run("command", {"cmd" => "/does/not/exist/anywhere 'a b'"})

      result["cmd"].as_s.must_equal("/does/not/exist/anywhere 'a b'")
    end
  end

  # Issue #2509: a module process inherits the directory the transport left
  # it in, and the task's become_user need not be able to stat that one -
  # aalaesar.backup_nextcloud's `su www-data` module starts in /root (mode
  # 700). Ansible's Popen only ever stats PATH candidates, so it reported a
  # missing `php` as ENOENT; krikri's exec probe asked for the working
  # directory first, failed with EACCES on it and reported THAT as the
  # command's failure. Poisoning PWD reaches the same libc call
  # `Dir.current` makes on the dot entry without needing another user.
  describe "command whose working directory cannot be stat'd" do
    it "reports the missing binary's ENOENT, never a Permission denied from the directory" do
      blocked = PluginSpecHelper.tmp_path("blocked-cwd-2509")
      Dir.mkdir_p(blocked)
      File.chmod(blocked, 0o000)
      begin
        result = PluginSpecHelper.run("command",
          {"cmd" => "krikri-2509-no-such-binary"},
          env: {"PWD" => File.join(blocked, "gone")})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_equal("Error executing command.")
        result["rc"].as_i.must_equal(2)
        result["exception"].as_s.must_equal(
          "[Errno 2] No such file or directory: b'krikri-2509-no-such-binary'")
      ensure
        File.chmod(blocked, 0o700)
      end
    end
  end

  describe "shell with a nonexistent executable (run_command's own failure shape)" do
    it "reports the fixed message, the errno as rc and the shlex-joined shell argv as cmd" do
      result = PluginSpecHelper.run("shell", {
        "cmd"        => "echo hi",
        "executable" => "/nonexistent-krikri-spec-shell-zzz",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(2)
      result["cmd"].as_s.must_equal("/nonexistent-krikri-spec-shell-zzz -c 'echo hi'")
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/nonexistent-krikri-spec-shell-zzz'")
    end

    it "reports EACCES (13) with the errno named in the exception for a non-executable shell" do
      not_executable = File.tempname("krikri-shell-exec-not-exec")
      File.write(not_executable, "#!/bin/sh\n")
      File.chmod(not_executable, 0o644)
      begin
        result = PluginSpecHelper.run("shell", {
          "cmd"        => "echo hi",
          "executable" => not_executable,
        })
      ensure
        File.delete(not_executable)
      end

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(13)
      result["exception"].as_s.must_equal("[Errno 13] Permission denied: b'#{not_executable}'")
    end
  end

  # Issue #947 (kpg 000015-shell-chaos): a chdir failure must reproduce
  # ansible-core 2.21.6's rendered key set EXACTLY - the null-valued `rc`
  # field is dropped by ansible's result normalization, so a registered or
  # displayed result has no rc key. This checks the whole key set (not just
  # rc's absence) so any future drift in the failed-chdir shape is caught.
  describe "chdir failure rendered key set" do
    it "matches ansible's key set with no rc for both command and shell" do
      expected = %w[changed cmd delta end exception failed msg start stderr stderr_lines stdout stdout_lines]
      {"command" => "true", "shell" => "/bin/true"}.each do |plugin, cmd|
        result = PluginSpecHelper.run(plugin, {
          "cmd"   => cmd,
          "chdir" => "/nonexistent-krikri-spec-dir-zzz",
        })

        result["failed"].as_bool.must_equal(true)
        result.as_h.has_key?("rc").must_equal(false)
        (expected - result.as_h.keys).must_be_empty
      end
    end
  end

  # Issue #1403 (jackl0phty.nmap's "Execute configure script" in --check):
  # real command.py os.chdir()s BEFORE its check-mode branch, so a missing
  # chdir: fails the task under --check too - "skipping:", the answer when
  # NO chdir: is given, was the divergence (ansible failed=1, exit code 2;
  # this engine reported the task as skipped and kept going).
  describe "check mode with a nonexistent chdir" do
    it "fails the task instead of reporting the check-mode skip, for both command and shell" do
      {"command" => "pwd", "shell" => "pwd"}.each do |plugin, cmd|
        result = PluginSpecHelper.run(plugin, {
          "cmd"                 => cmd,
          "chdir"               => "/nonexistent-krikri-spec-dir-zzz",
          "_ansible_check_mode" => "true",
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Unable to change directory before execution.")
        result["changed"].as_bool.must_equal(false)
        result.as_h.has_key?("skipped").must_equal(false)
        result.as_h.has_key?("rc").must_equal(false)
      end
    end

    it "still reports the check-mode skip when chdir exists" do
      {"command" => "pwd", "shell" => "pwd"}.each do |plugin, cmd|
        result = PluginSpecHelper.run(plugin, {
          "cmd"                 => cmd,
          "chdir"               => "/tmp",
          "_ansible_check_mode" => "true",
        })

        result["skipped"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
      end
    end
  end

  # Issue #960 (adarnimrod.openwrt-bootstrap): real's raw action hands the
  # bare command to the CONNECTION (raw.py defaults `executable` to False,
  # so the action base never adds its `<exe> -c` wrap unless the task names
  # one), and sshd runs it through the login shell - bash on the round
  # hosts - so a missing command lands on the merged pty stream as "bash:
  # line 1: X: command not found". Aliasing raw onto the shell plugin
  # wrapped it in the module-side /bin/sh instead, which only coincides on
  # the LOCAL connection (shell=True spawns /bin/sh there): over ssh
  # krikri's result said "/bin/sh: 1: opkg: not found" where real's said
  # "bash: line 1: opkg: command not found". Only REMOTE raw (the
  # __raw_pty_merge marker) takes the login shell.
  describe "remote raw dispatch" do
    it "runs the command through the login shell, not a module-side /bin/sh" do
      result = PluginSpecHelper.run("shell", {
        "cmd"                   => "nosuchcmd_krikri_960_zzz",
        "strip_empty_ends"      => "false",
        "_ansible_raw_dispatch" => "1",
        "__raw_pty_merge"       => "1",
      })

      result["rc"].as_i.must_equal(127)
      result["stdout"].as_s.must_equal("bash: line 1: nosuchcmd_krikri_960_zzz: command not found\r\n")
      result["stderr"].as_s.must_equal("")
    end

    it "keeps an explicit executable: as the shell (real raw forwards it)" do
      result = PluginSpecHelper.run("shell", {
        "cmd"                   => "nosuchcmd_krikri_960_zzz",
        "executable"            => "/bin/sh",
        "strip_empty_ends"      => "false",
        "_ansible_raw_dispatch" => "1",
        "__raw_pty_merge"       => "1",
      })

      result["rc"].as_i.must_equal(127)
      result["stdout"].as_s.must_equal("/bin/sh: 1: nosuchcmd_krikri_960_zzz: not found\r\n")
    end

    it "leaves local raw on the module-side /bin/sh dash reports" do
      result = PluginSpecHelper.run("shell", {
        "cmd"                   => "nosuchcmd_krikri_960_zzz",
        "strip_empty_ends"      => "false",
        "_ansible_raw_dispatch" => "1",
      })

      result["rc"].as_i.must_equal(127)
      result["stderr"].as_s.must_equal("/bin/sh: 1: nosuchcmd_krikri_960_zzz: not found\n")
    end
  end

  # Issue #1407 (mcgrof.selftests): real command.py os.chdir()s BEFORE its
  # check_mode branch, so under --check a bad chdir is a FAILED module result,
  # never a skip. The role's own `changed_when: self_out.rc == 0` then raises
  # on the rc-less chdir failure, which is what makes real fail the task and
  # exit 2 where this engine used to report `skipping:` and exit 0.
  describe "check-mode chdir failure result keys" do
    it "fails the command task before check mode can report a skip" do
      result = PluginSpecHelper.run("command", {
        "cmd"                 => "pwd",
        "chdir"               => "/nonexistent-krikri-spec-dir-zzz",
        "_ansible_check_mode" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Unable to change directory before execution.")
      # The same rc-less shape a real (non-check) chdir failure produces,
      # which is what raises the role's changed_when expression.
      result.as_h.has_key?("rc").must_equal(false)
      result.as_h.has_key?("skipped").must_equal(false)
    end

    it "fails the shell task before check mode can report a skip" do
      result = PluginSpecHelper.run("shell", {
        "cmd"                 => "true",
        "chdir"               => "/nonexistent-krikri-spec-dir-zzz",
        "_ansible_check_mode" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Unable to change directory before execution.")
      result["cmd"].as_s.must_equal("true")
      result.as_h.has_key?("rc").must_equal(false)
      result.as_h.has_key?("skipped").must_equal(false)
    end
  end

  # Issue #1762 (basecomponent.docker): a shell command that RUNS and exits
  # non-zero keeps command.py's failure shape with changed TRUE, and the
  # command's own stdout/stderr is carried verbatim - the only bytes that
  # differ in that role's diff (`yum  install ...`, double space intact,
  # exits 1) are dnf's transfer-rate line and metadata-age stamp, which live
  # inside the command's stdout and which two runs of real Ansible disagree
  # on identically (KNOWN_MISSING.md's nondeterministic-output notes).
  describe "shell that runs and exits non-zero" do
    it "keeps changed true and passes the command's own streams and cmd through verbatim" do
      cmd = %q{printf 'Docker Repository    31 kB/s |  15 kB     00:00    \nNo match for argument: docker-ce-17.03.*\n'; printf 'Error: Unable to find a match: docker-ce-17.03.*\n' >&2; exit 1}
      result = PluginSpecHelper.run("shell", {"cmd" => cmd})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(1)
      result["msg"].as_s.must_equal("The command exited with a non-zero return code.")
      result["cmd"].as_s.must_equal(cmd)
      result["stdout"].as_s.must_equal("Docker Repository    31 kB/s |  15 kB     00:00    \nNo match for argument: docker-ce-17.03.*")
      result["stdout_lines"].as_a.map(&.as_s).must_equal([
        "Docker Repository    31 kB/s |  15 kB     00:00    ",
        "No match for argument: docker-ce-17.03.*",
      ])
      result["stderr"].as_s.must_equal("Error: Unable to find a match: docker-ce-17.03.*")
      result["stderr_lines"].as_a.map(&.as_s).must_equal(["Error: Unable to find a match: docker-ce-17.03.*"])
    end

    it "reports exactly ansible's failed-command key set" do
      result = PluginSpecHelper.run("shell", {"cmd" => "printf 'out\n'; printf 'err\n' >&2; exit 3"})

      result["rc"].as_i.must_equal(3)
      # fail_json() adds `exception` on the non-zero-rc path too; a registered
      # result carries it (live-verified against 2.21.6 through a register:
      # dump), while the printed fatal line drops it on both engines.
      result["exception"].as_s.must_equal("(traceback unavailable)")
      result.as_h.keys.sort!.must_equal(%w[
        changed cmd delta end exception failed msg rc start stderr stderr_lines stdout stdout_lines
      ])
    end
  end

  # Issue #2078 (l3d.restic's "(INSTALL) Test the binary" on a zero-byte
  # restic-0.15.1, round 1796026179): real command.py execve()s the argv,
  # so a file the kernel will not run fails with ENOEXEC - rc 8, "Exec
  # format error" (live-verified against ansible-core 2.21.6). This
  # engine's Process.new uses execvpe, whose glibc compatibility fallback
  # re-runs such a file through /bin/sh instead, and an empty script exits
  # 0 - the task reported ok where Ansible failed.
  describe "command with a file the kernel will not run" do
    it "fails with ENOEXEC (8) for a zero-byte executable" do
      path = File.tempname("krikri-command-empty")
      File.write(path, "")
      File.chmod(path, 0o755)
      begin
        result = PluginSpecHelper.run("command", {"cmd" => "#{path} version"})
      ensure
        File.delete(path)
      end

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(8)
      result["cmd"].as_s.must_equal("#{path} version")
      result["stdout"].as_s.must_equal("")
      result["stderr"].as_s.must_equal("")
      result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'#{path}'")
    end

    it "fails with ENOEXEC (8) for a text file without a shebang" do
      path = File.tempname("krikri-command-no-shebang")
      File.write(path, "echo this-is-not-a-script\n")
      File.chmod(path, 0o755)
      begin
        result = PluginSpecHelper.run("command", {"cmd" => path})
      ensure
        File.delete(path)
      end

      result["failed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(8)
      result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'#{path}'")
    end

    {% if flag?(:x86_64) %}
      it "fails with ENOEXEC (8) for an ELF built for another machine" do
        path = File.tempname("krikri-command-foreign-elf")
        header = Bytes.new(20)
        header[0] = 0x7f
        header[1] = 'E'.ord.to_u8
        header[2] = 'L'.ord.to_u8
        header[3] = 'F'.ord.to_u8
        header[4] = 2    # e_ident[EI_CLASS]: 64-bit
        header[5] = 1    # e_ident[EI_DATA]: little endian
        header[18] = 183 # e_machine: EM_AARCH64
        File.write(path, header)
        File.chmod(path, 0o755)
        begin
          result = PluginSpecHelper.run("command", {"cmd" => path})
        ensure
          File.delete(path)
        end

        result["failed"].as_bool.must_equal(true)
        result["rc"].as_i.must_equal(8)
      end
    {% end %}

    it "still runs a shebang script, whose interpreter the kernel starts" do
      path = File.tempname("krikri-command-shebang")
      File.write(path, "#!/bin/sh\necho script-ok\n")
      File.chmod(path, 0o755)
      begin
        result = PluginSpecHelper.run("command", {"cmd" => path})
      ensure
        File.delete(path)
      end

      result["rc"].as_i.must_equal(0)
      result["stdout"].as_s.must_equal("script-ok")
    end
  end

  # Issue #2104: the ENOEXEC pre-check answered the LINUX image shapes on
  # every host, so a macOS controller - whose kernel runs Mach-O, and where
  # /bin/cat, /usr/bin/true and every other system binary IS Mach-O - failed
  # EVERY `command:` with "[Errno 8] Exec format error", while `shell:` kept
  # working because it never takes the pre-check. Real ansible-core executes
  # those same files on that host, so the verdict has to be the host
  # kernel's, not Linux's.
  describe "the ENOEXEC pre-check answers the host kernel's image shapes" do
    it "takes a Mach-O image for runnable, the way macOS execve does" do
      thin = Bytes[
        0xcf_u8, 0xfa_u8, 0xed_u8, 0xfe_u8, # MH_CIGAM_64, arm64 macOS
        0x0c_u8, 0x00_u8, 0x00_u8, 0x01_u8, # CPU_TYPE_ARM64
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8, # cpusubtype
        0x02_u8, 0x00_u8, 0x00_u8, 0x00_u8, # MH_EXECUTE
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8, # ncmds
      ]
      universal = Bytes[
        0xca_u8, 0xfe_u8, 0xba_u8, 0xbe_u8, # FAT_MAGIC
        0x00_u8, 0x00_u8, 0x00_u8, 0x02_u8, # nfat_arch: two slices
        0x01_u8, 0x00_u8, 0x00_u8, 0x0c_u8,
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
      ]
      # CAFEBABE is a Java class file's magic too, and macOS does not exec one.
      java_class = Bytes[
        0xca_u8, 0xfe_u8, 0xba_u8, 0xbe_u8,
        0x00_u8, 0x00_u8, 0x00_u8, 0x34_u8, # minor 0, major 52
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
        0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
      ]
      elf = Bytes[
        0x7f_u8, 0x45_u8, 0x4c_u8, 0x46_u8, # \x7fELF
        0x02_u8, 0x01_u8, 0x01_u8, 0x00_u8,
      ] + Bytes.new(12)

      Krikri::PluginHelpers::RunCommandFailure.macho_format?(thin, thin.size).must_equal(true)
      Krikri::PluginHelpers::RunCommandFailure.macho_format?(universal, universal.size).must_equal(true)
      Krikri::PluginHelpers::RunCommandFailure.macho_format?(java_class, java_class.size).must_equal(false)
      Krikri::PluginHelpers::RunCommandFailure.macho_format?(elf, elf.size).must_equal(false)
    end

    {% if flag?(:darwin) %}
      it "runs the Mach-O system binary that a bare `echo` resolves to" do
        result = PluginSpecHelper.run("command", {"cmd" => "/bin/echo hi"})

        result["rc"].as_i.must_equal(0)
        result["stdout"].as_s.must_equal("hi")
      end
    {% else %}
      it "keeps refusing a Mach-O image, which the Linux kernel cannot run" do
        path = File.tempname("krikri-command-macho-on-linux")
        File.write(path, Bytes[
          0xcf_u8, 0xfa_u8, 0xed_u8, 0xfe_u8,
          0x0c_u8, 0x00_u8, 0x00_u8, 0x01_u8,
        ] + Bytes.new(12))
        File.chmod(path, 0o755)
        begin
          result = PluginSpecHelper.run("command", {"cmd" => "#{path} version"})
        ensure
          File.delete(path)
        end

        result["rc"].as_i.must_equal(8)
        result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'#{path}'")
      end
    {% end %}
  end

  # Issue #2615: the ENOEXEC probe only ever trusted an ABSOLUTE argv[0], so
  # a relative path to a file the kernel cannot run (a zero-byte leftover of
  # a failed redirect, say) went through Crystal's execvpe /bin/sh fallback
  # and the task reported ok where real's Popen reports rc 8. The path has to
  # be resolved where the CHILD would: the task's chdir: when it has one, the
  # module process's own cwd otherwise.
  describe "command whose relative argv names a file the kernel will not run" do
    it "reports ENOEXEC for a relative path resolved against the working directory" do
      dir = PluginSpecHelper.tmp_path("cmd-rel-enoexec-2615")
      Dir.mkdir_p(dir)
      File.write(File.join(dir, "empty.sh"), "")
      File.chmod(File.join(dir, "empty.sh"), 0o755)

      result = PluginSpecHelper.run("command", {"_raw_params" => "./empty.sh"}, chdir: dir)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(8)
      result["cmd"].as_s.must_equal("./empty.sh")
      result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'./empty.sh'")
    end

    it "resolves it against the task's own chdir:, not the module's cwd" do
      dir = PluginSpecHelper.tmp_path("cmd-chdir-enoexec-2615")
      Dir.mkdir_p(File.join(dir, "sub"))
      File.write(File.join(dir, "sub", "empty.sh"), "")
      File.chmod(File.join(dir, "sub", "empty.sh"), 0o755)

      result = PluginSpecHelper.run("command", {"_raw_params" => "./empty.sh", "chdir" => "sub"}, chdir: dir)

      result["failed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(8)
      result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'./empty.sh'")
    end

    it "still runs a relative script that starts with a shebang" do
      dir = PluginSpecHelper.tmp_path("cmd-rel-script-2615")
      Dir.mkdir_p(dir)
      File.write(File.join(dir, "ok.sh"), "#!/bin/sh\necho relative-ok\n")
      File.chmod(File.join(dir, "ok.sh"), 0o755)

      result = PluginSpecHelper.run("command", {"_raw_params" => "./ok.sh"}, chdir: dir)

      result["rc"].as_i.must_equal(0)
      result["stdout"].as_s.must_equal("relative-ok")
    end
  end

  # Issue #2615: real's run_command builds a never-started exec's `cmd` with
  # _clean_args - the EXPANDED argv (run_command expands user/vars before
  # Popen), each token sanitized and password-censored, then shlex-quoted.
  describe "command's reported cmd for a never-started exec" do
    it "shows the expanded argv, not the task's spelling" do
      result = PluginSpecHelper.run("command", {"_raw_params" => "~/nonexistent-2615-zzz"},
        env: {"HOME" => "/tmp/krikri-2615-home"})

      result["rc"].as_i.must_equal(2)
      result["cmd"].as_s.must_equal("/tmp/krikri-2615-home/nonexistent-2615-zzz")
      result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/tmp/krikri-2615-home/nonexistent-2615-zzz'")
    end

    it "censors a --password= value the way _clean_args does" do
      result = PluginSpecHelper.run("command", {"_raw_params" => "/does/not/exist/anywhere --password=sekrit --user bob"})

      result["cmd"].as_s.must_equal("/does/not/exist/anywhere '--password=********' --user bob")
      # the exception still names the binary Popen was handed
      result["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/does/not/exist/anywhere'")
    end
  end

  # Issue #2615: command.py hands run_command the argv list unchanged, so
  # `argv: []` reaches Popen([]) -> IndexError, which run_command's generic
  # exception branch reports as rc 257 with that exception's own text.
  describe "command with an empty argv" do
    it "reports run_command's generic-exception shape, not Crystal's Empty enumerable" do
      result = PluginSpecHelper.run_raw("command", {"argv" => JSON::Any.new([] of JSON::Any)})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error executing command.")
      result["rc"].as_i.must_equal(257)
      result["cmd"].as_s.must_equal("")
      result["exception"].as_s.must_equal("list index out of range")
    end
  end

  # Issue #2615: 2.21 serializes a module's response through its strict
  # profile JSON, which refuses the lone surrogates an undecodable byte
  # becomes - so the bytes never reach the controller as a successful result.
  describe "command whose output is not valid UTF-8" do
    it "fails with the serializer's refusal, not the mojibake text" do
      dir = PluginSpecHelper.tmp_path("cmd-binary-output-2615")
      Dir.mkdir_p(dir)
      File.write(File.join(dir, "bad.bin"), Bytes[0x61_u8, 0xFF_u8, 0xFE_u8, 0x62_u8])

      result = PluginSpecHelper.run("command", {"_raw_params" => "cat bad.bin"}, chdir: dir)

      detail = "Refusing to deserialize an invalid UTF8 string value: 'utf-8' codec can't encode characters in position 1-2: surrogates not allowed"
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Task failed: #{detail}")
      result["_ansible_error_detail"].as_s.must_equal(detail)
    end
  end
end
