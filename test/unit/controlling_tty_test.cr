require "../minitest_helper"

# ansible-core's ssh connection plugin asks for a remote pty
# (`ssh -tt`) for ordinary module dispatch, so anything a `command:`/
# `shell:` task spawns on the target can open `/dev/tty`. This engine
# never passes -t/-tt (a pty would merge stderr into stdout and mangle
# line endings on the very channel that carries each plugin's JSON
# result), so `ControllingTty` manufactures one inside the plugin
# process instead - see src/krikri/plugin_helpers/controlling_tty.cr.
# The executor marks a remote dispatch with `__krikri_remote_tty`; a
# local one keeps only the terminal the engine itself inherited.
#
# Driven through the real `command` plugin binary rather than the module
# directly, because the behavior under test is exactly "a child spawned
# by the plugin process inherits a controlling terminal", and because
# the plugin has to be spawned as somebody's child for setsid() to be
# allowed at all (a process that is already a process-group leader
# cannot start a new session - the same reason this works under ssh,
# where the plugin is a child of the remote shell).
#
# NOTE: the *transport* half of this - that requesting no pty from ssh
# still leaves every plugin's JSON result uncorrupted over the one-shot,
# batched and persistent-daemon paths - has no spec and is verified live
# against a real host instead (see KNOWN_MISSING.md's round narrative),
# the same convention this repo already uses for real dpkg/apt/crontab
# mutation.
describe "controlling terminal for command:/shell: subprocesses" do
  # A process's controlling tty, as `ps` names it ("?" when the process
  # has none) - the property a child only has when something put it in a
  # session with a terminal.
  def controlling_tty_name(pid : Int64) : String
    output = IO::Memory.new
    Process.run("ps", ["-o", "tty=", "-p", pid.to_s], output: output)
    output.to_s.strip
  end

  it "lets a command: subprocess open /dev/tty without polluting stdout/stderr" do
    result = PluginSpecHelper.run("command", {
      "__krikri_remote_tty" => "1",
      "argv"                => %(["/bin/sh", "-c", "echo tty-banner > /dev/tty; echo out1; echo err1 >&2"]),
    })

    result["rc"].as_i.must_equal(0)
    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    # The banner went to the terminal, which nothing on the controller
    # reads - it must not appear in either captured stream, and the two
    # streams must stay separate (a pty would have merged them).
    result["stdout"].as_s.must_equal("out1")
    result["stderr"].as_s.must_equal("err1")
  end

  it "keeps ordinary multi-line command: output byte-exact (no CRLF translation)" do
    result = PluginSpecHelper.run("command", {
      "argv" => %(["/bin/sh", "-c", "printf 'l1\\nl2\\nl3\\n'; printf 'e1\\ne2\\n' >&2"]),
    })

    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("l1\nl2\nl3")
    result["stderr"].as_s.must_equal("e1\ne2")
  end

  it "lets a shell: command open /dev/tty and still returns clean stdout" do
    result = PluginSpecHelper.run("shell", {
      "__krikri_remote_tty" => "1",
      "cmd"                 => "echo tty-banner > /dev/tty; echo shell-ok",
    })

    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("shell-ok")
  end

  # Issue #2143: real's `ssh -tt` session puts the module's own pty on
  # fd 0, and AnsibleModule.run_command hands it straight to the child
  # (stdin=None when the task sets no stdin:), so a `[ -t 0 ]` branch
  # takes the interactive path - nix's installer prints one dot per
  # store path only there, and that progress line was the whole
  # ableton.nix divergence (3 dots captured against real's 66).
  #
  # Issue #2490: that pty is sshd's own, so it carries the usual line
  # settings - canonical, ECHO on, VMIN=1 - and a read there waits for an
  # answer nobody sends instead of returning EOF. VerneMQ's EULA gate
  # (`read -r -t 10 -p ... answer`) therefore times out under real
  # ansible ("Timed out waiting for an answer.", exit 1), while a
  # VMIN=0/ICANON-less slave made the same read fail at once and took the
  # script's empty-answer branch ("Product license not accepted.
  # Stopping.", exit 2). bash tells the two apart: a `read -t` timeout
  # exits 142, an EOF exits 1.
  it "gives a remote command: child a tty on stdin whose reads wait for an answer" do
    result = PluginSpecHelper.run("command", {
      "__krikri_remote_tty" => "1",
      "argv"                => %(["/bin/bash", "-c", "if [ -t 0 ]; then printf 'tty:'; else printf 'notty:'; fi; read -t 0.5 answer; printf 'rc=%s' $?"]),
    })

    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("tty:rc=142")
  end

  # Issue #1728: real's LOCAL connection never asks ssh for a pty, so a
  # local module's children see exactly the terminal ansible-playbook
  # itself inherited - usually none. A manufactured tty there made
  # `sudo`'s password prompt block forever on /dev/tty where real answers
  # "sudo: a terminal is required" at once.
  it "leaves a local-connection command with only the terminal this process has" do
    own_tty = controlling_tty_name(Process.pid)
    result = PluginSpecHelper.run("command", {
      "argv" => %(["/bin/sh", "-c", "ps -o tty= -p $$"]),
    })

    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.strip.must_equal(own_tty)
  end

  # Issue #3181: tehtbl.dotfiles' make recipe runs tmux, which validates TERM
  # against the target's terminfo only when fd 0 is a tty. Real's `ssh -tt`
  # pty gives gmake (and every recipe child) that tty, so make failed on the
  # missing xterm-ghostty entry while krikri's pipe stdin let it skip the
  # check and succeed. The shared remote_exec path now hands the manufactured
  # slave to every remotely dispatched plugin's child, not just command:.
  it "gives a remote make: child a tty on stdin through remote_exec" do
    dir = PluginSpecHelper.tmp_path("ctty-make-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "all:\n\t@if [ -t 0 ]; then echo tty; else echo notty; fi\n")

    result = PluginSpecHelper.run("make", {
      "__krikri_remote_tty" => "1",
      "chdir"               => dir,
      "target"              => "all",
    })

    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    result["stdout"].as_s.must_equal("tty")
  end

  it "leaves a local-connection make: child without a manufactured tty stdin" do
    dir = PluginSpecHelper.tmp_path("ctty-make-local-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "Makefile"), "all:\n\t@if [ -t 0 ]; then echo tty; else echo notty; fi\n")

    result = PluginSpecHelper.run("make", {
      "chdir"  => dir,
      "target" => "all",
    })

    expect(falsey?(result["failed"]?.try(&.as_bool))).must_equal(true)
    result["stdout"].as_s.must_equal("notty")
  end
end
