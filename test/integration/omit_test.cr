require "file_utils"
require "../minitest_helper"

# `omit` - Ansible's magic value for "drop this entirely rather
# than giving it any real value". This engine represents it internally
# as the OMIT_SENTINEL string, which used to LEAK as literal text
# (`__crystal_ansible_omit__`) everywhere except the one case that
# checked for it: a module parameter whose whole value was omit.
#
# Every expectation here was checked against ansible-core 2.19.4 running
# the equivalent playbook, recap counts included.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_omit(tasks : String) : {Int32, String}
  dir = File.tempname("omit")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "inv.ini"), "localhost ansible_connection=local\n")
  File.write(File.join(dir, "pb.yml"), <<-YAML)
  - hosts: all
    gather_facts: false
    vars:
      v_omit: "{{ never_set | default(omit) }}"
      real_val: kept
    tasks:
  #{tasks}
  YAML

  io = IO::Memory.new
  status = Process.run(BINARY, ["-i", "inv.ini", "pb.yml"],
    output: io, error: io, chdir: dir)
  {status.exit_code, io.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "omit" do
  it "renders as nothing when it is only PART of a larger value" do
    # Ansible prints "[]" here; this engine printed
    # "[__crystal_ansible_omit__]", so its own sentinel reached logs,
    # config files and command lines as if it were real content.
    code, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "[{{ v_omit }}]"
      YAML
    code.must_equal(0)
    output.must_include("[]")
    output.wont_include("__crystal_ansible_omit__")
  end

  it "accepts a BARE {{ omit }}, which used to fail the task as undefined" do
    # `omit` is a magic bareword, not a variable anyone sets, so the
    # strict module-arg check reported "'omit' is undefined" and failed
    # the task. Ansible prints "[]".
    code, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "[{{ omit }}]"
      YAML
    code.must_equal(0)
    output.must_include("[]")
    output.wont_include("is undefined")
  end

  it "collapses several omits in one string" do
    _, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "x{{ v_omit }}y{{ omit }}z"
      YAML
    output.must_include("xyz")
  end

  it "still drops the parameter entirely when omit is the WHOLE value" do
    # The behavior omit exists for, and the reason the empty-string
    # mapping has to happen AFTER the whole-value check: debug: with no
    # msg: falls back to its own default.
    _, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ v_omit }}"
      YAML
    output.must_include("Hello world!")
  end

  it "is removed from a list literal rather than left as a placeholder" do
    _, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ [1, v_omit, 3] }}"
      YAML
    # A whole-span `{{ expr }}` module arg is natively typed like
    # Ansible's own module args (live-verified vs ansible-playbook
    # 2.19.11: `debug: msg: "{{ [1, omit, 3] }}"` prints msg as a real
    # LIST, pretty-printed by the callback - never a compact wire
    # string).
    output.must_include("\"msg\": [\n        1,\n        3\n    ]")
  end

  it "drops its whole key in a dict literal" do
    _, output = run_omit(<<-YAML)
        - name: t
          ansible.builtin.debug:
            msg: "{{ {'a': 1, 'b': v_omit} }}"
      YAML
    # Same whole-span native typing as above (live-verified:
    # Ansible prints msg as a real dict with only the omit key dropped,
    # pretty-printed).
    output.must_include("\"msg\": {\n        \"a\": 1\n    }")
  end

  it "drops an omit member out of a literal container and keeps the container typed" do
    # ansible's template finalizer drops every container member that is
    # the Omit singleton (_finalize_dict/_finalize_list in _jinja_bits.py,
    # "Other occurrences of Omit will simply drop out of containers"), so
    # the key/member vanishes and the container keeps its type. krikri
    # used to leave `dropped: ""` inside a debug msg container, degrade
    # the set_fact mapping to the flat JSON STRING (the sentinel forced
    # the whole param back to plain substitution) and keep the "" in a
    # msg list (issue #2906).
    code, output = run_omit(<<-YAML)
        - name: msg container
          ansible.builtin.debug:
            msg:
              kept: yes
              dropped: "{{ v_omit }}"
        - name: fact container
          ansible.builtin.set_fact:
            cfg:
              kept: yes
              dropped: "{{ v_omit }}"
        - ansible.builtin.debug:
            var: cfg
        - name: msg list
          ansible.builtin.debug:
            msg:
              - a
              - "{{ v_omit }}"
      YAML
    code.must_equal(0)
    output.wont_include("__crystal_ansible_omit__")
    output.wont_include("\"dropped\"")
    output.must_include("\"msg\": {\n        \"kept\": true\n    }")
    # A real mapping, not the JSON text the sentinel used to force.
    output.must_include("\"cfg\": {\n        \"kept\": true\n    }")
    output.must_include("\"msg\": [\n        \"a\"\n    ]")
  end

  it "removes an omit member from a list-typed module argument" do
    # A flat scalar list travels the comma-joined wire, so an omitted
    # member used to leave an empty token that Python's `str.split(',')`
    # turned into a real (invalid) member - the `find` warning about the
    # '' path, which real never prints. The parse-time member record
    # (LiteralParam#members) is what lets the executor drop just the
    # member; a STRING argument carrying the same text keeps real's empty
    # split member (issue #2906).
    code, output = run_omit(<<-YAML)
        - name: list argument
          ansible.builtin.find:
            paths:
              - /tmp
              - "{{ v_omit }}"
            patterns: krikri-omit-2906-no-such-file
          register: found
        - ansible.builtin.debug:
            var: found.matched
      YAML
    code.must_equal(0)
    output.wont_include("__crystal_ansible_omit__")
    output.wont_include("is not a directory")
    output.must_include("\"found.matched\": 0")
  end

  it "does not swallow genuinely falsy values alongside it" do
    # "", 0 and false are real values Ansible keeps - only omit
    # goes. A reject that tested truthiness instead of identity would
    # eat all four.
    _, output = run_omit(<<-YAML)
        - name: list
          ansible.builtin.debug:
            msg: "{{ [real_val, v_omit, '', 0, false] }}"
        - name: dict
          ansible.builtin.debug:
            msg: "{{ {'a': 0, 'b': false, 'c': '', 'd': v_omit} }}"
      YAML
    # Same whole-span native typing as above (live-verified:
    # Ansible keeps "", 0 and False in the natively-typed containers,
    # pretty-printed).
    output.must_include("\"msg\": [\n        \"kept\",\n        \"\",\n        0,\n        false\n    ]")
    output.must_include("\"msg\": {\n        \"a\": 0,\n        \"b\": false,\n        \"c\": \"\"\n    }")
  end

  it "drops its whole key from a loop item dict built with default(omit)" do
    # xanmanning.k3s issue #664: k3s_ensure_directories_exist items are
    # dicts whose `path` is `... | default(omit)` - Ansible templates
    # the omit marker's key OUT of the item dict, so the item prints as
    # {'name': ...} and `item.path is defined` is False (task skipped).
    # This engine kept the sentinel string as the value, so the item
    # carried `path: __crystal_ansible_omit__` and `is defined` was
    # true by accident of the sentinel text.
    dir = File.tempname("omit-loop-item")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), "localhost ansible_connection=local\n")
    File.write(File.join(dir, "inner.yml"), <<-YAML)
    - name: inner
      ansible.builtin.debug:
        msg: "PATH={{ directory.path }}"
      when: directory.path is defined
    YAML
    File.write(File.join(dir, "pb.yml"), <<-YAML)
    - hosts: all
      gather_facts: false
      vars:
        directory_list:
          - name: with-omit
            path: "{{ never_set | default(omit) }}"
          - name: with-value
            path: /real
      tasks:
        - name: outer
          ansible.builtin.include_tasks: inner.yml
          loop: "{{ directory_list }}"
          loop_control:
            loop_var: directory
    YAML

    io = IO::Memory.new
    Process.run(BINARY, ["-i", "inv.ini", "pb.yml"], output: io, error: io, chdir: dir)
    output = io.to_s
    # Only the second item's inner task runs; the first is skipped
    # because `directory.path` no longer exists at all.
    output.must_include("PATH=/real")
    output.wont_include("__crystal_ansible_omit__")
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "treats a block-tag template rendering to nothing as an explicit null, not empty" do
    # hbjydev.restic's own content: "{% for f in restic_files %}{{ f
    # }}\n{% endfor %}" with restic_files: [] - live-verified vs
    # ansible-core 2.19.11: Ansible fails copy's own "src (or
    # content) is required" check here, unlike a bare `{{ empty_var
    # }}"`/literal `""` content (both succeed and write a real empty
    # file - see copy_empty_content_spec.cr). The block tag's own empty
    # render is a genuine Python None in Ansible (its native templating
    # returns None when the render executes no output node), so copy
    # reads it as an unset content and this engine marks the param
    # NONE_SENTINEL - present-but-null - rather than sending copy.cr a
    # literal "".
    dir = File.tempname("omit-block-tag")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inv.ini"), "localhost ansible_connection=local\n")
    dest = File.join(dir, "out.conf")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
    - hosts: all
      gather_facts: false
      vars:
        restic_files: []
      tasks:
        - name: t
          ansible.builtin.copy:
            dest: #{dest}
            content: "{% for f in restic_files %}{{ f }}\\n{% endfor %}"
          ignore_errors: true
          register: r
        - ansible.builtin.debug:
            msg: "MSG={{ r.msg | default('OK') }}"
    YAML

    io = IO::Memory.new
    Process.run(BINARY, ["-i", "inv.ini", "pb.yml"], output: io, error: io, chdir: dir)
    output = io.to_s
    output.must_include("MSG=src (or content) is required")
    File.exists?(dest).must_equal(false)
  ensure
    FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
  end

  it "keeps a block-tag template that renders nothing a present null so defaults never apply" do
    # Ansible's Jinja native environment returns None - not the empty
    # string - for a template that renders no output node at all, so the
    # argument counts as PRESENT-but-null: an argspec default never
    # applies to it. debug's `msg` is the observable case (issue #1006):
    # `msg: "{% for item in out.results %}{{ item }}{% endfor %}"` over an
    # empty list prints `ok: [localhost] => {}` on real ansible-core
    # 2.21.6 - the result carries no msg key, so debug's "Hello world!"
    # default is nowhere in it - while a literal `msg: ""` keeps
    # `"msg": ""`. Registered results agree: the empty-loop task registers
    # {changed, failed} with no msg, and a set_fact whose value is such a
    # template registers the fact as null. All five shapes live-verified
    # in one playbook against 2.21.6.
    status, output = run_omit(<<-TASKS)
      - name: empty rendered block-tag msg
        ansible.builtin.debug:
          msg: "{% if false %}Hello{% endif %}"
        register: empty_msg
      - ansible.builtin.debug:
          msg: "EMPTY={{ empty_msg | to_json }}"
      - name: literal empty msg
        ansible.builtin.debug:
          msg: ""
      - name: empty rendered block-tag fact
        ansible.builtin.set_fact:
          facty: "{% if false %}Hello{% endif %}"
        register: empty_fact
      - ansible.builtin.debug:
          msg: "FACT={{ empty_fact | to_json }}"
      - name: empty rendered block-tag var
        ansible.builtin.debug:
          var: "{% if false %}Hello{% endif %}"
    TASKS
    status.must_equal(0)
    # The whole result dump is empty - no msg key, so no default text
    # (the ONLY "Hello world!" in this play is the null-var task's).
    output.must_include("ok: [localhost] => {}")
    output.scan("Hello world!").size.must_equal(1)
    output.wont_include("__crystal_ansible_none__")
    output.must_include(%(EMPTY={\\"changed\\": false, \\"failed\\": false}))
    # A literal "" is still a real empty string with its msg key intact.
    output.must_include(%("msg": ""))
    output.must_include(%(FACT={\\"changed\\": false, \\"failed\\": false, \\"ansible_facts\\": {\\"facty\\": null}}))
    # A null `var:` is Python-falsy, so it takes the msg side of debug's
    # own branch and prints the default - the sentinel never names a key.
    output.must_include(%("msg": "Hello world!"))
  end
end
