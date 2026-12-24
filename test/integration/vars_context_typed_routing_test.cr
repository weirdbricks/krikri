require "../minitest_helper"
require "file_utils"

# Issue #3301 A/B: error routing in render_task_vars / arg finalization must
# key on exception TYPE, not message text, and the UnknownFilterError branch
# must fall through to the strict-miss probe like FilterFailureError does.
# Visible behaviour is pinned against ansible-core 2.21.6 (see NOTES in the
# 3301 corpus case); these integration tests assert krikri matches it.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(dir : String, body : String) : Tuple(Process::Status, String)
  Dir.mkdir_p(dir)
  playbook = File.join(dir, "site.yml")
  File.write(playbook, body)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

describe "vars: typed error routing (#3301)" do
  it "keeps a failing lookup vars: value lazy and fails the consumer with the lookup error" do
    dir = File.tempname("vars-lookup-routing")
    begin
      status, text = run_playbook(dir, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: consume
              ansible.builtin.set_fact:
                pname: "x_{{ cur_version }}"
              vars:
                cur_version: "{{ lookup('file', '/nonexistent/PKGBUILD') }}"
        YAML
      status.success?.must_equal(false)
      text.wont_include("Unhandled exception")
      text.must_include("The lookup plugin 'file' failed")
      text.wont_include("'cur_version' is undefined")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "runs past an unused unknown-filter vars: value and still probes strict misses" do
    dir = File.tempname("vars-unknown-filter-probe")
    begin
      # Unused unknown-filter entry: task succeeds (probe fall-through must
      # not turn it into a failure).
      status, text = run_playbook(dir, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: unused bad filter
              ansible.builtin.debug:
                msg: ran fine
              vars:
                bad: "{{ 'abc' | no_such_filter_xyz }}"
            - name: after
              ansible.builtin.debug:
                msg: still running
        YAML
      status.success?.must_equal(true, text)
      text.must_include("ran fine")
      text.must_include("ok=2")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "fails a consumed unknown-filter vars: value with the syntax-error chain" do
    dir = File.tempname("vars-unknown-filter-consumed")
    begin
      status, text = run_playbook(dir, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: consume bad filter
              ansible.builtin.debug:
                msg: "{{ bad }}"
              vars:
                bad: "{{ 'abc' | no_such_filter_xyz }}"
        YAML
      status.exit_code.must_equal(2)
      text.wont_include("Unhandled exception")
      text.must_include("No filter named 'no_such_filter_xyz'")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "still degrades unresolvable become/check_mode templates instead of crashing" do
    dir = File.tempname("vars-keyword-degrade")
    begin
      status, text = run_playbook(dir, <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: templated keywords with missing var
              ansible.builtin.debug:
                msg: hello
              check_mode: "{{ missing_check_var_xyz }}"
              diff: "{{ missing_diff_var_xyz }}"
        YAML
      # Lenient keyword degradation: either the task runs (fallback flag)
      # or fails cleanly with a task failure -- never a crash dump.
      text.wont_include("Unhandled exception")
      text.wont_include("Error: undefined constant")
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end
