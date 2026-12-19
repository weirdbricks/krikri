require "../minitest_helper"
require "file_utils"

# Read-only - just runs plain shell commands and inspects captured output,
# never mutates host state.

describe "shell plugin" do
  it "reports start and end in the target's local timezone like Ansible's datetime.now()" do
    before = Time.utc
    result = PluginSpecHelper.run("shell", {"cmd" => "/bin/true"}, env: {"TZ" => "EST5"})
    start_time = Time.parse_utc(result["start"].as_s, "%F %H:%M:%S.%N")
    end_time = Time.parse_utc(result["end"].as_s, "%F %H:%M:%S.%N")

    start_time.to_unix_f.must_be_close_to(before.to_unix_f - 18_000, 60)
    end_time.to_unix_f.must_be_close_to(before.to_unix_f - 18_000, 60)
  end

  it "rstrips a trailing newline from stdout, matching Ansible's own AnsibleModule.run_command()" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo hello"})

    result["stdout"].as_s.must_equal("hello")
  end

  it "does not strip internal newlines, only the trailing one" do
    result = PluginSpecHelper.run("shell", {"cmd" => "printf 'line1\\nline2\\n'"})

    result["stdout"].as_s.must_equal("line1\nline2")
  end

  it "leaves stdout as-is when there is no trailing newline" do
    result = PluginSpecHelper.run("shell", {"cmd" => "printf 'no-newline'"})

    result["stdout"].as_s.must_equal("no-newline")
  end

  it "rstrips stderr the same way" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo oops 1>&2"})

    result["stderr"].as_s.must_equal("oops")
  end

  # command.py declares diff_mode: support: none and never sets a diff
  # key, so --diff (or _ansible_diff) must leave the result without one
  # (live-verified vs ansible-core 2.21.6 -v --diff: the changed line is
  # the usual 10 keys, no "diff"). The plugin used to invent a
  # {"prepared": "$ cmd\nstdout"} payload there.
  it "carries no diff payload under diff mode" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo hello", "_ansible_diff" => "true"})

    result["diff"]?.must_be_nil
  end

  it "preserves the command's own embedded single quotes when executable: names a custom shell" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # "Get installed Vault version" task (`args: {executable: /bin/bash}`,
    # cmd containing `cut -d' ' -f2 | tr -d 'v'`) - a non-default
    # executable: wraps the whole command in `-c '...'`, and naively
    # embedding a command that has its own single quotes prematurely
    # closed that outer quoting, corrupting everything after the first
    # embedded quote ("cut: option requires an argument -- 'd'").
    result = PluginSpecHelper.run("shell", {
      "cmd"        => "echo 'v1.2.3' | cut -d' ' -f2 | tr -d 'v'",
      "executable" => "/bin/bash",
    })

    result["stdout"].as_s.must_equal("1.2.3")
  end

  it "creates: accepts a GLOB pattern and reports an ordinary ok result, not a skip" do
    # Same real bug as command:'s own copy (appsilon.mount_efs's
    # `creates: ".../amazon-efs-utils*deb"`) - see command_spec.cr's
    # identical case for the full rationale. shell:'s own creates:
    # check went through a DIFFERENT (also literal-only) helper
    # (remote_file_exists?) before this fix.
    dir = File.tempname("shell-creates-glob-spec")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "amazon-efs-utils_1.2.3.deb"), "")

    result = PluginSpecHelper.run("shell", {"cmd" => "echo should-be-skipped", "creates" => File.join(dir, "amazon-efs-utils*.deb")})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("Did not run command since")
    result.as_h.has_key?("skipped").must_equal(false)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Proactive param-coverage pass: Ansible's `shell` doesn't document
  # `argv:` in its own docs but it IS functional there (shell and command
  # share the same underlying module implementation - command.py with
  # _uses_shell=True, where `args = args or argv` picks the argv list and
  # basic.py's run_command shlex_quote's each element and joins them with
  # spaces before the shell sees the string). Live-verified against
  # ansible-core 2.19.4: `shell: {argv: [echo, "hello world"]}` ->
  # stdout "hello world", changed: true. Not previously implemented
  # (argv:-only tasks failed "Missing required parameter: cmd").
  it "accepts argv: as an alternative to cmd:, quoting each element for the shell" do
    result = PluginSpecHelper.run("shell", {"argv" => ["echo", "hello world with spaces"].to_json})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["stdout"].as_s.must_equal("hello world with spaces")
  end

  it "keeps shell operators inert inside argv: elements (quoted, not split)" do
    # Same argv contract as command: - an element containing shell
    # metacharacters must reach the command as ONE literal argument
    # (Ansible shlex_quote's it), not be re-interpreted by the
    # shell that runs the joined string.
    result = PluginSpecHelper.run("shell", {"argv" => ["echo", "a > b | c"].to_json})

    result["stdout"].as_s.must_equal("a > b | c")
  end

  # Proactive param-coverage pass: Ansible's `shell` documents
  # `stdin` as "Set the stdin of the command directly to the specified
  # value" - live-verified against ansible-core 2.19.4 that it behaves
  # identically on shell to command (shared implementation). Not
  # previously implemented.
  it "pipes stdin: to the command" do
    result = PluginSpecHelper.run("shell", {"cmd" => "tr a-z A-Z", "stdin" => "hello"})

    result["stdout"].as_s.must_equal("HELLO")
  end

  # Proactive param-coverage pass: Ansible's `shell` documents
  # `stdin_add_newline` as "Whether to append a newline to stdin data"
  # (bool, default yes) - live-verified against ansible-core 2.19.4 that
  # it behaves identically on shell to command: `wc -l` fed "line1\nline2"
  # counts 2 lines by default, 1 with stdin_add_newline: false. Not
  # previously implemented.
  it "appends a newline to stdin: by default (stdin_add_newline default true)" do
    result = PluginSpecHelper.run("shell", {"cmd" => "wc -l", "stdin" => "line1\nline2"})

    result["stdout"].as_s.must_equal("2")
  end

  it "does not append a newline when stdin_add_newline is false" do
    result = PluginSpecHelper.run("shell", {"cmd" => "wc -l", "stdin" => "line1\nline2", "stdin_add_newline" => "false"})

    result["stdout"].as_s.must_equal("1")
  end

  # Proactive param-coverage pass: Ansible's `shell` doesn't document
  # `strip_empty_ends` in its own docs but it IS functional there (shared
  # command.py implementation: stdout/stderr are rstripped of "\r\n" only
  # `if strip`, default yes). Live-verified against ansible-core 2.19.4.
  # Not previously implemented (the rstrip was unconditional).
  it "strips trailing newlines by default (strip_empty_ends default true)" do
    result = PluginSpecHelper.run("shell", {"cmd" => "printf 'a\\nb\\n\\n\\n'"})

    result["stdout"].as_s.must_equal("a\nb")
  end

  it "preserves trailing newlines when strip_empty_ends is false" do
    result = PluginSpecHelper.run("shell", {"cmd" => "printf 'a\\nb\\n\\n\\n'", "strip_empty_ends" => "false"})

    result["stdout"].as_s.must_equal("a\nb\n\n\n")
  end

  # Ansible REJECTS `expand_argument_vars:` on shell outright - the
  # shell module's own argspec (which IS command.py's, bookworm 2.14
  # reference) doesn't include it, so the task fails before the command
  # runs, naming the module ansible.legacy.command with the full
  # supported-parameters tail (live-verified in a bookworm-slim
  # ansible-core 2.14 container: "Unsupported parameters for
  # (ansible.legacy.command) module: expand_argument_vars. Supported
  # parameters include: _raw_params, _uses_shell, argv, chdir, creates,
  # executable, removes, stdin, stdin_add_newline, strip_empty_ends.").
  # Matching that rejection IS the real-Ansible behavior, so that is
  # what's implemented. (2.19-era real re-ADDED expand_argument_vars to
  # the argspec - the 2.14 podman-diff harness reference is what this
  # engine matches here.)
  it "rejects expand_argument_vars: exactly like Ansible's shell module" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo hi", "expand_argument_vars" => "false"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (ansible.legacy.command) module: expand_argument_vars. Supported parameters include: _raw_params, _uses_shell, argv, chdir, creates, executable, removes, stdin, stdin_add_newline, strip_empty_ends.")
    result["changed"].as_bool.must_equal(false)
  end

  # Ansible's shell module declares no check-mode support, so a
  # --check run reports `skipping:` and the command never executes. The
  # marker-file probe is the whole point: the old regression was the
  # shell command running FOR REAL under --check.
  it "skips without running under _ansible_check_mode (side-effect file NOT created)" do
    marker = File.join(PluginSpecHelper::PROJECT_ROOT, "test", "tmp", "shell_check_mode_marker")

    result = PluginSpecHelper.run("shell", {"cmd" => "touch #{marker}", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["skipped"].as_bool.must_equal(true)
    File.exists?(marker).must_equal(false)
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end
end

# ansible-core 2.19.11's registered shell result runs changed,
# stdout, stderr, rc, cmd, start, end, delta, msg, stdout_lines,
# stderr_lines, (ansible_facts,) failed - live-verified via
# `{{ r | to_json }}` on a registered shell: task (the -v dump sorts
# alphabetically, so the order is only observable programmatically).
# The check-mode variant inserts `skipped` between msg and
# stdout_lines, and the creates: skip path keeps the same order with
# null start/end/delta (all live-verified). krikri emits failed: false
# on the executed-success path only (failed_flag), so the skip/check
# pins below stop at stderr_lines - Ansible also appends failed: false
# there.
describe "shell plugin result key order" do
  it "serializes the executed-success result in real shell's key order" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo hello"})

    result.as_h.keys.must_equal([
      "changed", "stdout", "stderr", "rc", "cmd", "start", "end", "delta",
      "msg", "stdout_lines", "stderr_lines", "failed",
    ])
  end

  it "serializes the creates-skip result in real shell's key order" do
    marker = PluginSpecHelper.tmp_path("shell_order_creates")
    File.write(marker, "x")

    result = PluginSpecHelper.run("shell", {"cmd" => "echo hello", "creates" => marker})

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal([
      "changed", "stdout", "stderr", "rc", "cmd", "start", "end", "delta",
      "msg", "stdout_lines", "stderr_lines",
    ])
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end

  it "serializes the check-mode result in real shell's key order (skipped after msg)" do
    result = PluginSpecHelper.run("shell", {"cmd" => "echo hello", "_ansible_check_mode" => "true"})

    result.as_h.keys.must_equal([
      "changed", "stdout", "stderr", "rc", "cmd", "start", "end", "delta",
      "msg", "skipped", "stdout_lines", "stderr_lines",
    ])
  end
end
