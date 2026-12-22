require "../minitest_helper"
require "file_utils"
require "../../src/krikri/local_executor"

describe Krikri::LocalExecutor do
  describe ".exec" do
    it "captures stdout and the exit code for a normal command" do
      result = Krikri::LocalExecutor.exec("echo hello world")
      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("hello world\n")
      result[:stderr].must_equal("")
    end

    it "captures stderr and a nonzero exit code" do
      result = Krikri::LocalExecutor.exec("echo oops >&2; exit 3")
      result[:exit_code].must_equal(3)
      result[:stderr].must_equal("oops\n")
    end

    it "captures large output in full, without truncation" do
      result = Krikri::LocalExecutor.exec("yes x | head -c 500000")
      result[:exit_code].must_equal(0)
      result[:stdout].bytesize.must_equal(500000)
    end

    # Regression test for passing argv directly (Process.new("/bin/bash",
    # ["-c", command]), no shell: true) instead of a hand-escaped
    # "/bin/bash -c '...'" string: the command now travels as a single
    # argv element, so it must survive embedded single quotes,
    # backslashes, and "$" untouched, with no shell re-parsing it.
    it "handles embedded single quotes, backslashes, and $ correctly" do
      result = Krikri::LocalExecutor.exec(%(echo 'it'"'"'s a $HOME\\test'))
      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("it's a $HOME\\test\n")
    end

    # Regression test for a real bug shipped in the same round as the
    # "skip bash -c when no shell metacharacters" optimization above: a
    # leading `NAME=value` env-assignment prefix (apt.cr/package.cr's own
    # `DEBIAN_FRONTEND=noninteractive apt-get install ...`, no `export`/
    # `;` involved) has no shell metacharacters at all, so the fast path
    # argv-split it with "DEBIAN_FRONTEND=noninteractive" as argv[0] -
    # ENOENT, since that's shell env-assignment syntax, not a real
    # executable name.
    it "routes a bare shell builtin like `command -v` through the shell" do
      result = Krikri::LocalExecutor.exec("command -v sh")
      result[:exit_code].must_equal 0
      result[:stdout].strip.wont_be_empty
      Krikri::LocalExecutor.exec("command -v krikri_no_such_tool_xyz")[:exit_code].must_equal 1
      Krikri::LocalExecutor.exec("type sh")[:exit_code].must_equal 0
    end

    it "still routes a leading NAME=value env-assignment prefix through the shell" do
      result = Krikri::LocalExecutor.exec("SOME_VAR=hello sh -c 'echo $SOME_VAR'")
      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("hello\n")
    end

    # A later argument containing "=" (a normal --opt=value flag) is not
    # env-assignment syntax and must not force the shell path.
    it "does not mistake a later --opt=value argument for a leading env assignment" do
      result = Krikri::LocalExecutor.exec("echo --opt=value")
      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("--opt=value\n")
    end

    # Security regression for the old `export K='V'; <cmd>` environment:
    # prefix: the prefix lived INSIDE the bash -c string, i.e. in the
    # shell process's argv, where any local user's `ps` could read secret
    # values while the task ran. The task environment now travels through
    # the child process's own environment (Process.new's env:, exactly how
    # Ansible hands the dict to subprocess), so the child still sees
    # the byte-exact value...
    it "applies env through the child environment, byte-exact, including shell metacharacters" do
      secret = "s3cr3t'x\"y$z`w -dash\nline2"
      result = Krikri::LocalExecutor.exec(
        "printf '%s' \"$KRIKRI_TEST_SECRET\"",
        force_shell: true,
        env: {"KRIKRI_TEST_SECRET" => secret}
      )
      result[:exit_code].must_equal(0)
      result[:stdout].must_equal(secret)
    end

    # ...while the shell process's argv (read back via the shell's own
    # /proc/<pid>/cmdline) carries only the command - never the value.
    it "keeps an env value out of the spawned shell's argv" do
      result = Krikri::LocalExecutor.exec(
        "tr '\\0' ' ' < /proc/$$/cmdline",
        force_shell: true,
        env: {"KRIKRI_TEST_SECRET" => "sekrit-ps-value"}
      )
      result[:exit_code].must_equal(0)
      result[:stdout].includes?("sekrit-ps-value").must_equal(false)
      # Sanity: the shell really was a `bash -c` (its argv is visible above)
      result[:stdout].includes?("bash").must_equal(true)
    end

    # Ansible overlays the task environment ONTO the module process's
    # inherited environment (the old export prefix inherited it too), so an
    # override must not wipe the rest of the environment.
    it "merges env over the inherited environment instead of replacing it" do
      result = Krikri::LocalExecutor.exec(
        "echo \"HOME=$HOME KRIKRI_TEST_SECRET=$KRIKRI_TEST_SECRET\"",
        force_shell: true,
        env: {"KRIKRI_TEST_SECRET" => "v"}
      )
      result[:stdout].includes?("KRIKRI_TEST_SECRET=v").must_equal(true)
      result[:stdout].matches?(/HOME=\S/).must_equal(true)
    end

    # With an `environment: PATH: ...` override the executable lookup must
    # use the OVERRIDDEN PATH (the shell the child became resolves with its
    # own env), not the parent's - which is why an env-bearing command is
    # always routed through the shell path even when it has no
    # metacharacters.
    it "resolves the executable against an env PATH override" do
      result = Krikri::LocalExecutor.exec(
        "true",
        env: {"PATH" => "/usr/bin:/bin"}
      )
      result[:exit_code].must_equal(0)
    end

    # Regression test for a stdout-truncation flake seen in CI: used to
    # spawn with Process::Redirect::Pipe and call Process#wait right after
    # starting the drain fibers, but wait's own `ensure` closes the
    # process's pipes the moment it returns - which can beat a drain fiber
    # that hasn't yet read output the child left buffered in the pipe
    # (under a loaded, parallel test runner the drain fiber may not even
    # have been scheduled yet). The drain then died on "Closed stream",
    # its bare `rescue` swallowed the error, and the capture came back
    # empty. Each iteration here is a command that prints and exits
    # immediately - the shape that lost the race.
    it "captures stdout in full across many immediately-exiting commands" do
      100.times do |i|
        result = Krikri::LocalExecutor.exec("SOME_VAR=hello#{i} sh -c 'echo $SOME_VAR'")
        result[:exit_code].must_equal(0)
        result[:stdout].must_equal("hello#{i}\n")
        result[:stderr].must_equal("")
      end
    end

    # Regression test for a real, previously-shipped bug: `sleep N && daemon &`
    # backgrounds a *shell* that blocks in its own wait() on `daemon` (nohup
    # only suppresses SIGHUP, it doesn't exempt a child from its parent's own
    # wait()) - if `daemon` never exits, neither does that shell, and the
    # stdout/stderr pipe it's still holding open never reaches EOF. Passing
    # output/error as a plain IO makes Process#wait block until EOF, so this
    # used to hang LocalExecutor.exec forever even though the process it
    # actually spawned (the outer bash -c) had long since exited.
    it "does not hang when a backgrounded command chains a never-exiting daemon after &&" do
      marker = File.tempname("local-executor-spec-daemon-marker")

      started = Time.instant
      result = Krikri::LocalExecutor.exec("sleep 0.1 && (touch #{marker}; tail -f /dev/null #{marker}) &")
      elapsed = Time.instant - started

      result[:exit_code].must_equal(0)
      # The bug hung forever, so a generous ceiling still catches it; 3s
      # flaked under the full suite's parallel load.
      expect((elapsed.total_seconds) < (20.0)).must_equal(true)

      # The backgrounded daemon should still actually be running - this
      # isn't testing that the command failed to start, only that waiting
      # for its own output doesn't block the caller.
      # Polled for up to 20s: on a loaded machine (parallel test runs) the
      # backgrounded subshell can take well over half a second to get
      # scheduled, and a pass still returns as soon as the marker appears.
      400.times do
        break if File.exists?(marker)
        sleep 50.milliseconds
      end
      File.exists?(marker).must_equal(true)
    ensure
      # Scoped to this test's own marker path: a bare "tail -f /dev/null"
      # pattern would kill any matching process on the machine.
      `pkill -f #{Process.quote("tail -f /dev/null #{marker}")} 2>/dev/null` if marker
      File.delete(marker) if marker && File.exists?(marker)
    end

    it "hands an explicit stdin IO to the child as fd 0" do
      path = PluginSpecHelper.tmp_path("local-executor-stdin-#{Random::Secure.hex(4)}")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "from-file\n")

      File.open(path) do |input|
        result = Krikri::LocalExecutor.exec("cat", stdin: input)
        result[:exit_code].must_equal(0)
        result[:stdout].must_equal("from-file\n")
      end
    end

    # Issue #3193: an explicit argv is Popen(argv, cwd=...) - a direct exec
    # with no shell in between, so a bash startup file cannot source itself
    # into the child or leak its exports into it.
    it "executes an explicit argv directly in chdir without a shell" do
      dir = PluginSpecHelper.tmp_path("local-executor-argv-#{Random::Secure.hex(4)}")
      FileUtils.mkdir_p(dir)
      bashrc = File.join(dir, "bashrc")
      File.write(bashrc, "echo FROM_BASHRC >&2\n")

      result = Krikri::LocalExecutor.exec("ignored",
        argv: ["/bin/pwd"],
        chdir: dir,
        env: {"BASH_ENV" => bashrc})

      result[:exit_code].must_equal(0)
      result[:stdout].strip.must_equal(dir)
      result[:stderr].must_equal("")
    end

    it "resolves an explicit argv executable against the child env PATH" do
      dir = PluginSpecHelper.tmp_path("local-executor-argv-path-#{Random::Secure.hex(4)}")
      bin = File.join(dir, "bin")
      FileUtils.mkdir_p(bin)
      tool = File.join(bin, "krikri-env-path-tool")
      File.write(tool, "#!/bin/sh\nprintf 'via-env-path\\n'\n")
      File.chmod(tool, 0o755)

      result = Krikri::LocalExecutor.exec("ignored",
        argv: ["krikri-env-path-tool"],
        env: {"PATH" => bin})

      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("via-env-path\n")
    end
  end

  describe ".dir_exists?" do
    # Regression test for issue #1830: the local dir probe backs
    # BasePlugin#remote_dir_exists?, which is how unarchive's `creates:`
    # check asks whether a path exists on the controller (real ansible
    # shells out to `test -d`, whose answer is "no" for ANY error). A
    # directory whose search bit is gone - exactly what the wso2db pack's
    # `mode: u=rw,g=r,o=r` leaves behind for every directory it extracts -
    # made Dir.exists? raise File::Error, which escaped the plugin as
    # "Plugin execution failed: Unable to get file info: ... Permission
    # denied" instead of real's plain "does not exist".
    it "answers false for a path it cannot stat instead of raising" do
      skip("root ignores the search bit") if PluginSpecHelper.running_as_root?
      dir = PluginSpecHelper.tmp_path("local-executor-dir-exists-#{Random::Secure.hex(4)}")
      locked = File.join(dir, "locked")
      FileUtils.mkdir_p(File.join(locked, "child"))
      File.chmod(locked, 0o644)
      begin
        # The locked directory itself is statable (only its parent's search
        # bit is needed), so this still has to answer true.
        Krikri::LocalExecutor.dir_exists?(locked).must_equal(true)
        Krikri::LocalExecutor.dir_exists?(File.join(locked, "child")).must_equal(false)
      ensure
        File.chmod(locked, 0o755)
      end
    end
  end
end
