require "../minitest_helper"

# Regressions for KNOWN divergences from ansible-core 2.19.11, each
# live-verified by running REAL `ansible-playbook` and krikri-playbook
# directly on a small local play and comparing the registered
# `{{ r | to_json }}` dump (and, where noted, the console output):
#
#   pause    - registered shape is changed, failed, rc, stderr, stdout,
#              start, stop, delta, echo, user_input, stdout_lines,
#              stderr_lines. 2.21.6 derives the last two for every result
#              carrying stdout/stderr (issue #2657 corrected the 2.19-era
#              expectation that pause omitted them).
#   find     - an unreadable directory is recorded in skipped_paths with
#              Python's OSError text, silently (no warning, msg
#              unchanged); a not-a-directory path warns and flips msg.
#   package_facts - registered keys are exactly ansible_facts, failed,
#              changed - no msg.
#   uri      - a file:// url crashes Ansible's module at
#              `int(resp['status'])` (no HTTP status on the response):
#              registered shape is failed, changed, exception, msg with
#              that int() TypeError text and no url/status/elapsed/
#              redirected; a request failure (connection refused) keeps
#              the full shape but in Ansible's fail_json key order; under
#              --check the task skips before any argument or `src:` check
#              can fail it.
#   until    - the registered result of an until: task carries an
#              attempts int (the successful 1-based attempt, or the
#              retries value when the loop runs out) and an exhausted
#              loop marks the result failed: true; each failed attempt
#              prints Ansible's "FAILED - RETRYING" line.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# Runs a play whose registered `r` is copied through `{{ r | to_json }}`
# into a file (avoiding the display layer's escaping) and returns both
# the parsed dump and the full console output. The dump task itself is
# exempted from check mode: a --check run must still write the file, or
# there would be nothing to read back.
private def run_registered_dump(tasks : String, args : Array(String) = [] of String) : {JSON::Any, String}
  dump = PluginSpecHelper.tmp_path("gap-fixes-dump-#{Random::Secure.hex(4)}.json")
  playbook = File.tempname("gap-fixes", ".yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      connection: local
      tasks:
    #{tasks.lines.map { |line| "    " + line }.join("\n")}
        - name: dump
          ansible.builtin.copy:
            content: |-
              {{ r | to_json }}
            dest: #{dump}
          check_mode: false
    YAML
  output = IO::Memory.new
  # Warnings go to stderr; capture it too so output checks see the full
  # console text.
  status = Process.run(BINARY, ["-i", INVENTORY, playbook] + args, input: Process::Redirect::Close, output: output, error: output)
  status.success?.must_equal(true)
  {JSON.parse(File.read(dump)), output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "pause registered result shape" do
  it "registers Ansible's key order and derives stdout_lines/stderr_lines" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.pause:
          seconds: 1
        register: r
      T
    result.as_h.keys.must_equal(["changed", "failed", "rc", "stderr", "stdout", "start", "stop", "delta", "echo", "user_input", "stdout_lines", "stderr_lines"])
    result["rc"].as_i.must_equal(0)
    result["echo"].as_bool.must_equal(true)
    result["user_input"].as_s.must_equal("")
    result["stdout"].as_s.must_match(/^Paused for \d+(\.\d+)? seconds$/)
    result["stdout_lines"].as_a.map(&.as_s).must_equal([result["stdout"].as_s])
    result["stderr_lines"].as_a.must_be_empty
    result["failed"].as_bool.must_equal(false)
  end
end

describe "find unreadable path handling" do
  it "records a chmod-000 directory in skipped_paths silently" do
    # uid 0 walks straight through a 000 directory (no EACCES to record,
    # so real find reports no skipped path either). CI's job container
    # runs as root; the behavior is identical on any non-root host.
    skip "permission-denial path: root can walk a chmod-000 directory" if PluginSpecHelper.running_as_root?
    base = PluginSpecHelper.tmp_path("find-unreadable")
    Dir.mkdir_p(base)
    hidden = File.join(base, "locked")
    Dir.mkdir_p(hidden)
    File.chmod(hidden, 0o000)
    result, output = run_registered_dump(<<-T)
      - ansible.builtin.find:
          paths: #{hidden}
        register: r
      T
    File.chmod(hidden, 0o755)
    result["skipped_paths"].as_h.keys.must_equal([hidden])
    result["skipped_paths"][hidden].as_s.must_equal("[Errno 13] Permission denied: '#{hidden}'")
    # Ansible keeps msg "All paths examined" and adds no find warning for
    # the os.walk onerror path (live-verified vs 2.21.6); the only warning
    # on the result is the interpreter-discovery one the first module
    # contact carries.
    result["msg"].as_s.must_equal("All paths examined")
    warnings = result["warnings"].as_a.map(&.as_s)
    warnings.size.must_equal(1)
    warnings.first.includes?("is using the discovered Python interpreter").must_equal(true)
    result["files"].as_a.must_equal([] of JSON::Any)
    output.includes?("Skipped '#{hidden}' path due to this access issue").must_equal(false)
  ensure
    File.chmod(hidden, 0o755) if hidden && File.exists?(hidden)
  end

  it "warns and flips msg for a not-a-directory path" do
    missing = PluginSpecHelper.tmp_path("find-missing-#{Random::Secure.hex(4)}")
    result, output = run_registered_dump(<<-T)
      - ansible.builtin.find:
          paths: #{missing}
        register: r
      T
    result["skipped_paths"][missing].as_s.must_equal("'#{missing}' is not a directory")
    result["msg"].as_s.must_equal("Not all paths examined, check warnings for details")
    # The first module contact's discovery warning joins find's own warning.
    # Ansible's warning ORDER is a cosmetic tier (KNOWN_MISSING), so pin the
    # find wording exactly and that exactly one discovery warning rides along.
    warnings = result["warnings"].as_a.map(&.as_s)
    warnings.size.must_equal(2)
    warnings.count { |warning| warning.includes?("is using the discovered Python interpreter") }.must_equal(1)
    warnings.reject { |warning| warning.includes?("is using the discovered Python interpreter") }
      .must_equal(["Skipped '#{missing}' path due to this access issue: '#{missing}' is not a directory\n"])
    output.includes?("Skipped '#{missing}' path due to this access issue").must_equal(true)
  end
end

describe "package_facts registered shape" do
  it "registers exactly ansible_facts, failed, changed with no msg" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.package_facts:
        register: r
      T
    result.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts"])
  end
end

describe "uri failure shapes" do
  it "registers Ansible's module-crash shape for a file:// url" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.uri:
          url: file:///etc/hostname
        register: r
        ignore_errors: true
      T
    result.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "exception", "msg"])
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["exception"].as_s.must_equal("(traceback unavailable)")
    result["msg"].as_s.must_equal("Task failed: Module failed: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
  end

  it "keeps the full failure shape in Ansible's fail_json key order for a refused connection" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.uri:
          url: http://127.0.0.1:1/
        register: r
        ignore_errors: true
      T
    result.as_h.keys.must_equal(["changed", "failed", "warnings", "ansible_facts", "exception", "msg", "redirected", "url", "status", "elapsed"])
    result["status"].as_i.must_equal(-1)
    result["redirected"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/^Status code was -1 and not \[200\]: Request failed: /)
  end

  # Ansible's ActionBase#run raises its check-mode skip before uri's action
  # plugin and before AnsibleModule validates any argument, so under --check
  # a task that fails an ordinary run - here a non-boolean `use_proxy`, a
  # typo'd option and a `creates:` that never exists - registers a plain
  # skip instead (live-verified vs ansible-core 2.21.6).
  it "registers Ansible's check-mode skip for a task whose arguments are broken" do
    result, _output = run_registered_dump(<<-T, ["--check"])
      - ansible.builtin.uri:
          creates: #{PluginSpecHelper.tmp_path("uri-never-created")}
          url: http://127.0.0.1:1/
          use_proxy: kknczu
          edcompress: false
        register: r
        ignore_errors: true
      T
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("This action (ansible.builtin.uri) does not support check mode.")
  end

  # The same skip also preempts uri's controller-side action plugin checks
  # (its `src:` staging among them), which fail an ordinary run.
  it "skips under --check instead of failing uri's controller-side src check" do
    missing = PluginSpecHelper.tmp_path("uri-missing-#{Random::Secure.hex(4)}.txt")
    result, _output = run_registered_dump(<<-T, ["--check"])
      - ansible.builtin.uri:
          url: http://127.0.0.1:1/
          src: #{missing}
        register: r
        ignore_errors: true
      T
    result["failed"].as_bool.must_equal(false)
    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("This action (ansible.builtin.uri) does not support check mode.")
  end
end

describe "until retries attempts key" do
  it "registers attempts 1 on a first-try success, after failed" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.command: /bin/true
        register: r
        until: r.rc == 0
        retries: 2
        delay: 0
      T
    result["attempts"].as_i.must_equal(1)
    # 2.21: attempts sits in the declared-field band after msg/rc, ahead
    # of the module keys - no longer the registered dict's last key.
    result.as_h.keys.last.must_equal("stderr_lines")
    result["failed"].as_bool.must_equal(false)
  end

  it "marks an exhausted loop failed with attempts equal to retries and prints the retrying lines" do
    result, output = run_registered_dump(<<-T)
      - ansible.builtin.command: /bin/true
        register: r
        until: false
        retries: 2
        delay: 0
        ignore_errors: true
      T
    result["failed"].as_bool.must_equal(true)
    result["attempts"].as_i.must_equal(2)
    result["failed"].as_bool.must_equal(true)
    # A module that SUCCEEDED carries no exception placeholder here - the
    # retry runner failed, not the module (live-verified vs 2.21.6:
    # changed,failed,msg,rc,attempts,<module keys>).
    result.as_h.has_key?("exception").must_equal(false)
    result.as_h.keys.first(5).must_equal(["changed", "failed", "warnings", "msg", "rc"])
    # 2.21 counts the retries REMAINING AFTER each one (live-verified vs
    # 2.21.6: retries: 2 prints 1 then 0), where 2.19 printed 2 then 1.
    output.matches?(/FAILED - RETRYING: \[localhost\]: .* \(1 retries left\)\./).must_equal(true)
    output.matches?(/FAILED - RETRYING: \[localhost\]: .* \(0 retries left\)\./).must_equal(true)
  end

  it "registers no attempts key at all for a retries-0 until task" do
    result, _output = run_registered_dump(<<-T)
      - ansible.builtin.command: /bin/true
        register: r
        until: false
        retries: 0
        ignore_errors: true
      T
    result.as_h.has_key?("attempts").must_equal(false)
  end
end
