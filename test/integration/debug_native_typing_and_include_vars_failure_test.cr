require "../minitest_helper"
require "file_utils"

# Live-compared byte for byte with ansible-playbook 2.19.11 (via
# scripts/output_parity.sh on the same playbooks): debug: msg keeps native
# YAML/Jinja types, an undefined `var:` prints the inline error marker plus a
# stderr template-error warning, and a failing include_vars uses the standard
# failure display (action-level block, Ansible's result keys).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_krikri(playbook_text : String) : {String, String}
  playbook = File.tempname("debug-native", ".yml")
  File.write(playbook, playbook_text)
  captured_out = IO::Memory.new
  captured_err = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: captured_out, error: captured_err)
  {captured_out.to_s.gsub(playbook, "PB"), captured_err.to_s.gsub(playbook, "PB")}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "debug native typing and include_vars failures" do
  it "keeps literal and whole-span scalar types in debug msg" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars: {pv: 1, pf: 1.5, pb: true, ps: str}
        tasks:
          - {ansible.builtin.debug: {msg: 1}}
          - {ansible.builtin.debug: {msg: true}}
          - {ansible.builtin.debug: {msg: "1"}}
          - {ansible.builtin.debug: {msg: "{{ pv }}"}}
          - {ansible.builtin.debug: {msg: "{{ pb }}"}}
          - {ansible.builtin.debug: {msg: "{{ pv == 1 }}"}}
          - {ansible.builtin.debug: {msg: "n={{ pv }}"}}
          - {ansible.builtin.debug: {msg: "{{ pv | string }}"}}
      YAML
    msgs = stdout_text.lines.select(&.includes?(%("msg":))).map(&.strip)
    msgs.must_equal([%("msg": 1), %("msg": true), %("msg": "1"), %("msg": 1), %("msg": true), %("msg": true), %("msg": "n=1"), %("msg": "1")])
  end

  it "runs a side-effecting lookup in a failing comparison only once" do
    counter = PluginSpecHelper.tmp_path("debug-comparison-side-effect")
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: comparison retype probe with side-effecting pipe lookup
            debug:
              msg: "{{ (lookup('pipe', 'echo x >> #{counter}; echo 7') | trim) < 10 }}"
            ignore_errors: true
          - name: count
            debug:
              msg: "{{ lookup('file', '#{counter}') | length }}"
      YAML
    File.read_lines(counter).size.must_equal(1)
    stdout_text.must_include("'<' not supported between instances of 'str' and 'int'")
    stdout_text.must_include(%("msg": 1))
  end

  it "keeps a YAML list msg a real list with per-item templating" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars: {os_arch_version: Linux_x86_64_25_0_2, jdk_dest: /opt}
        tasks:
          - debug:
              msg:
                - The OS and Architecture is {{ os_arch_version }}
                - The JDK destination dir is {{ jdk_dest }}
          - debug:
              msg: ["a,comma", plain, 7, true]
          - debug:
              msg: []
          - debug:
              msg: {k1: v1, k2: "{{ jdk_dest }}"}
          - debug:
              msg: "{{ [1, 2] }}"
          - debug:
              msg: "[1, 2]"
      YAML
    stdout_text.must_include(<<-'BLOCK')
    "msg": [
        "The OS and Architecture is Linux_x86_64_25_0_2",
        "The JDK destination dir is /opt"
    ]
BLOCK
    stdout_text.must_include(<<-'BLOCK')
    "msg": [
        "a,comma",
        "plain",
        7,
        true
    ]
BLOCK
    stdout_text.must_include(%("msg": []))
    stdout_text.must_include(<<-'BLOCK')
    "msg": {
        "k1": "v1",
        "k2": "/opt"
    }
BLOCK
    stdout_text.must_include(<<-'BLOCK')
    "msg": [
        1,
        2
    ]
BLOCK
    stdout_text.must_include(%("msg": "[1, 2]"))
  end

  # dtoch56.test (issue #1196) printed "" for a list msg element that was a
  # for-loop over an empty list; real ansible prints null there. Its
  # node-list concat is None when a template produces no output nodes at
  # all, while a span that renders empty (`{{ '' }}`) still owns its "".
  it "renders a block-tag-only or comment-only list msg element as null" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars: {flags: []}
        tasks:
          - debug:
              msg:
                - "Arch: {{ 'x86_64' }}"
                - "{% for flag in flags %}CPU flag {{ flag }}: {% endfor %}"
                - "{{ '' }}"
                - "{# nothing #}"
                - "literal text"
      YAML
    stdout_text.must_include(<<-'BLOCK')
    "msg": [
        "Arch: x86_64",
        null,
        "",
        null,
        "literal text"
    ]
BLOCK
  end

  it "registers a list msg as a real list for later tasks" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars: {x: 5}
        tasks:
          - debug:
              msg:
                - one {{ x }}
                - two
            register: r
          - debug:
              msg: "{{ r.msg | length }} {{ r.msg | to_json }}"
      YAML
    stdout_text.must_include(<<-'BLOCK')
    "msg": [
        "one 5",
        "two"
    ]
BLOCK
    stdout_text.must_include(%("msg": "2 [\\"one 5\\", \\"two\\"]"))
  end

  it "prints the inline error marker and the stderr template-error warning for an undefined var:" do
    stdout_text, stderr_text = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              var: nope_zzz
      YAML
    stdout_text.must_include(%("nope_zzz": "<< error 1 - 'nope_zzz' is undefined >>"))
    stderr_text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nope_zzz' is undefined\nOrigin: PB:5:14")
  end

  it "prints the template-error warning for the var= free-form spelling too" do
    stdout_text, stderr_text = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - debug: var=nope_zzz
      YAML
    stdout_text.must_include(%("nope_zzz": "<< error 1 - 'nope_zzz' is undefined >>"))
    stderr_text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nope_zzz' is undefined\nOrigin: PB:4:14")
  end

  it "keeps the loop var item key in a looped var: form dump" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars: {rbenv: {repo: x}}
        tasks:
          - ansible.builtin.debug:
              var: "{{ item }}"
            loop:
              - rbenv.repo
      YAML
    stdout_text.must_include(%("item": "rbenv.repo"))
    stdout_text.must_include(%("rbenv.repo": "x"))
    stdout_text.wont_include("ansible_loop_var")
  end

  it "points a looped var: template-error warning at the loop item's own line" do
    _stdout_text, stderr_text = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              var: "{{ item }}"
            loop:
              - nope_zzz
      YAML
    stderr_text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nope_zzz' is undefined\nOrigin: PB:7:11")
  end

  it "evaluates a side-effecting bracket lookup once when a later operand is undefined (issue #3958)" do
    counter = File.tempname("bracket-lookup-once", ".txt")
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          d:
            l: [1, 2]
        tasks:
          - name: bracket lookup with q alias and undefined after
            debug:
              msg: "{{ d['l'].copy()[q('pipe', 'echo x >> #{counter}; echo 0')[0] | int] ~ missing_var }}"
            ignore_errors: true
          - name: count
            debug:
              msg: "{{ lookup('file', '#{counter}') | length }}"
      YAML
    stdout_text.must_include("'missing_var' is undefined")
    stdout_text.must_include(%("msg": 1))
    File.read(counter).lines.size.must_equal(1)
  ensure
    File.delete(counter) if counter && File.exists?(counter)
  end

  it "fails include_vars with Ansible's result keys and action-level block" do
    stdout_text, _ = run_krikri(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_vars:
              file: /nonexistent/krikri_spec_vars.yml
            ignore_errors: true
      YAML
    stdout_text.must_include("TASK [ansible.builtin.include_vars]")
    stdout_text.must_include("[ERROR]: Task failed: Action failed: Unknown error.")
    stdout_text.must_include(%(fatal: [localhost]: FAILED! => {"ansible_facts": {}, "ansible_included_var_files": [], "changed": false, "message": "Could not find or access '/nonexistent/krikri_spec_vars.yml' on the Ansible Controller.", "msg": "Task failed: Action failed: Unknown error."}))
    stdout_text.must_include("...ignoring")
  end
end
