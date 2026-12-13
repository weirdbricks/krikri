require "file_utils"
require "../minitest_helper"

# Issue #2071 (split off #2066): a retried task's warnings belong to the
# run, not to its last attempt. Real's DeferredWarningContext wraps the
# whole attempt loop (task_executor.py's _execute around
# _execute_internal) and utr.finalize_warnings hands the last result the
# union of every attempt's warnings and deprecations, deduped by entry -
# dj-wasabi.telegraf's apt retry warnings only ever showed the final
# attempt's five in krikri, while real printed each failed attempt's.
# Verified against ansible-core 2.21.6 with an ansible.module_utils
# module that warns and fails on every attempt.
private ATTEMPT_WARNINGS_ROOT = File.expand_path("../..", __DIR__)
private ATTEMPT_WARNINGS_BIN  = File.join(ATTEMPT_WARNINGS_ROOT, "bin", "krikri-playbook")

# The module counts its runs so each attempt can warn with its own text
# (the shape apt's "after N retries ... [IP: <host>]" warnings take) and
# fails until `succeeds_on` is reached, so one helper covers both the
# exhausted and the eventually-successful retry shapes.
private def write_attempt_warning_module(dir : String, counter : String, text : String, succeeds_on : Int32) : Nil
  Dir.mkdir_p(File.join(dir, "library"))
  File.write(File.join(dir, "library", "warnfail.py"), <<-PYTHON)
    #!/usr/bin/python
    from ansible.module_utils.basic import AnsibleModule

    def main():
        module = AnsibleModule(argument_spec={})
        try:
            n = int(open(#{counter.inspect}).read().strip() or "0")
        except Exception:
            n = 0
        n += 1
        open(#{counter.inspect}, "w").write(str(n))
        module.warn(#{text.inspect}.format(attempt=n))
        if n < #{succeeds_on}:
            module.fail_json(msg="attempt %d failed" % n)
        module.exit_json(changed=False, msg="attempt %d ok" % n)

    if __name__ == "__main__":
        main()
    PYTHON
end

private def run_attempt_warning_playbook(dir : String, playbook : String) : {Int32, String}
  # The interpreter is pinned so no interpreter-discovery warning rides the
  # first attempt: this file's subject is the ATTEMPT warnings, and a
  # `library/` module's first run now stamps discovery (issue #2703), which
  # would prepend its own host-path-bearing warning to every expected list.
  File.write(File.join(dir, "inv.ini"), "[g]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
  File.write(File.join(dir, "pb.yml"), playbook)
  output = IO::Memory.new
  status = Process.run(ATTEMPT_WARNINGS_BIN, ["-i", "inv.ini", "pb.yml"],
    output: output, error: output, chdir: dir,
    env: {"ANSIBLE_STRATEGY" => nil})
  {status.exit_code, output.to_s}
end

private ATTEMPT_WARNINGS_PLAYBOOK = <<-YAML
  - hosts: all
    gather_facts: false
    tasks:
      - name: retry a warning module
        warnfail:
        register: r
        until: r is succeeded
        retries: 2
        delay: 0
        ignore_errors: true
      - name: show
        ansible.builtin.debug:
          msg: "warnings={{ r.warnings }}"
  YAML

describe "until retry attempt warnings" do
  it "shows every failed attempt's warnings and registers their union" do
    dir = File.tempname("attempt-warnings")
    Dir.mkdir_p(dir)
    counter = File.join(dir, "count")
    begin
      write_attempt_warning_module(dir, counter, "warning from attempt {attempt}", succeeds_on: 4)

      code, output = run_attempt_warning_playbook(dir, ATTEMPT_WARNINGS_PLAYBOOK)

      code.must_equal(0)
      File.read(counter).strip.must_equal("3")
      # Real's final result carries all three attempts' warnings, and the
      # callback prints each once - not just the last attempt's.
      (1..3).each do |attempt_number|
        output.must_include("[WARNING]: warning from attempt #{attempt_number}")
      end
      output.must_include("warnings=['warning from attempt 1', 'warning from attempt 2', 'warning from attempt 3']")
      output.must_include("ignored=1")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  it "keeps the earlier attempts' warnings when a later attempt succeeds" do
    dir = File.tempname("attempt-warnings-success")
    Dir.mkdir_p(dir)
    counter = File.join(dir, "count")
    begin
      write_attempt_warning_module(dir, counter, "warning from attempt {attempt}", succeeds_on: 2)

      code, output = run_attempt_warning_playbook(dir, ATTEMPT_WARNINGS_PLAYBOOK)

      code.must_equal(0)
      output.must_include("[WARNING]: warning from attempt 1")
      output.must_include("[WARNING]: warning from attempt 2")
      output.must_include("warnings=['warning from attempt 1', 'warning from attempt 2']")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end

  it "prints a warning every attempt repeats only once" do
    dir = File.tempname("attempt-warnings-dedupe")
    Dir.mkdir_p(dir)
    counter = File.join(dir, "count")
    begin
      write_attempt_warning_module(dir, counter, "always the same warning", succeeds_on: 4)

      code, output = run_attempt_warning_playbook(dir, ATTEMPT_WARNINGS_PLAYBOOK)

      code.must_equal(0)
      File.read(counter).strip.must_equal("3")
      output.scan("[WARNING]: always the same warning").size.must_equal(1)
      output.must_include("warnings=['always the same warning']")
    ensure
      FileUtils.rm_rf(dir) if Dir.exists?(dir)
    end
  end
end
