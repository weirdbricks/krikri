require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_argspec_stamp_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("argspec-discovery-stamp", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  # The corpus harness's own invocation shape (DivergenceCase.run_args):
  # an EXPLICIT `-i localhost,` inventory - real ansible skips interpreter
  # discovery entirely on its implicit localhost (module_common's
  # remote_is_local short-circuit resolves ansible_playbook_python), so a
  # no-inventory run would show no stamp on either engine.
  status = Process.run(BINARY, ["-i", "localhost,", "-c", "local", playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# Real ansible validates a module's own arguments INSIDE the module binary,
# i.e. after interpreter discovery has run for the connection, so a
# required_one_of / mutually exclusive / argument-spec rejection carries the
# same first-module `ansible_facts.discovered_interpreter_python` stamp every
# other module failure does - and the plain `{"changed": false, "msg": ...}`
# shape once a prior CLEAN module task persisted discovery (issue #3027).
# Every expected string below is copied verbatim from an ansible-core 2.21.6
# run of the same playbook on this machine; only the discovered interpreter
# path itself is machine-specific, so the lines that carry it assert the
# surrounding shape with a path placeholder (real printed
# /usr/bin/python3.13 here).
describe "module-argspec failure interpreter discovery stamp" do
  it "a first-task required_one_of failure carries the discovered_interpreter_python stamp" do
    status, output = run_argspec_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: {chdir: /tmp}
      YAML

    status.success?.must_equal(false)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "one of the following is required: _raw_params, cmd, argv"\}/)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
  end

  it "a first-task mutually exclusive failure carries the stamp too" do
    status, output = run_argspec_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: {cmd: '', argv: [/bin/echo, hi]}
      YAML

    status.success?.must_equal(false)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "parameters are mutually exclusive: _raw_params\|cmd\|argv"\}/)
  end

  it "the same failure after a prior clean module task is the plain shape" do
    status, output = run_argspec_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /bin/true
          - command: {chdir: /tmp}
      YAML

    status.success?.must_equal(false)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"one of the following is required: _raw_params, cmd, argv\"}")
    # The clean task persisted discovery, so nothing in the transcript may
    # still name the discovered interpreter - real prints the plain shape.
    output.wont_include("discovered_interpreter_python")
  end

  it "a prior FAILED module task persists nothing - the rejection re-stamps" do
    status, output = run_argspec_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /nonexistent/argspec-probe
            ignore_errors: true
          - command: {cmd: '', argv: [/bin/echo, hi]}
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    # The module failure itself carries the stamp (#2684's shape)...
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "cmd": "\/nonexistent\/argspec-probe"/)
    # ...and the argspec rejection after it stamps again: a failed result
    # never persists discovery (live-verified vs 2.21.6).
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "parameters are mutually exclusive: _raw_params\|cmd\|argv"\}/)
  end

  it "the registered rejection keeps real's exported key order with the stamp inside" do
    status, output = run_argspec_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: {chdir: /tmp}
            ignore_errors: true
            register: r
          - debug: msg="{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    # real 2.21.6's registered shape (to_json'd into the debug dump; the
    # stamp's warnings/ansible_facts ride between failed and exception):
    # {"changed": false, "failed": true, "warnings": ["Host 'localhost' is
    # using the discovered Python interpreter at '...'..."], "ansible_facts":
    # {"discovered_interpreter_python": "..."}, "exception": "(traceback
    # unavailable)", "msg": "one of the following is required: _raw_params,
    # cmd, argv"} - every quote of it backslash-escaped inside the msg
    # string.
    output.must_match(/\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"one of the following is required: _raw_params, cmd, argv\\"\}/)
  end
end
