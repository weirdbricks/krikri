require "../minitest_helper"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_sync_stamp_playbook(yaml : String, inventory : String? = nil, seed_dirs : Bool = false) : {Process::Status, String}
  dir = File.join(Dir.tempdir, "sync-discovery-stamp-#{Random::Secure.hex(8)}")
  Dir.mkdir_p(dir)
  playbook = File.join(dir, "playbook.yml")
  File.write(playbook, yaml)
  if seed_dirs
    Dir.mkdir_p(File.join(dir, "src"))
    Dir.mkdir_p(File.join(dir, "dest"))
    File.write(File.join(dir, "src", "a.txt"), "alpha\n")
  end
  args = if inv = inventory
           inv_path = File.join(dir, "inventory.ini")
           File.write(inv_path, inv)
           ["-i", inv_path, "-c", "local", playbook]
         else
           # An EXPLICIT inventory - real ansible skips interpreter discovery
           # entirely on its implicit localhost, so a no-inventory run would
           # show no stamp on either engine.
           ["-i", "localhost,", "-c", "local", playbook]
         end
  output = IO::Memory.new
  status = Process.run(BINARY, args, output: output, error: output)
  {status, output.to_s}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

# Real ansible's synchronize action build-module step runs interpreter
# discovery on the module host before the module's own setup validation, so
# a first-task bad bool / mode / unsupported option / rsync failure carries
# `ansible_facts.discovered_interpreter_python` and the discovery warning -
# while the action-level src/dest guards and path-munging crash happen
# before discovery and carry none (issue #3619). Every expected shape below
# is copied from an ansible-core 2.21.6 run of the same playbook; only the
# discovered interpreter path itself is machine-specific.
describe "synchronize controller-side setup discovery stamp" do
  it "a first-task bad bool failure carries the fact, warning and registered shape" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: bad bool fails module setup after discovery
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              dirs: ylazyy
            ignore_errors: true
            register: r
          - debug:
              msg: "{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "argument 'dirs' is of type str/)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_match(/\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"argument 'dirs' is of type str/)
  end

  it "a first-task bad mode failure carries the fact, warning and registered shape" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: bad mode fails module setup after discovery
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              mode: sideways
            ignore_errors: true
            register: r
          - debug:
              msg: "{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "value of mode must be one of: pull, push, got: sideways"\}/)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_match(/\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"value of mode must be one of: pull, push, got: sideways\\"\}/)
  end

  it "a first-task unsupported option failure carries the fact, warning and registered shape" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unsupported option fails module setup after discovery
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              moed: bogus
            ignore_errors: true
            register: r
          - debug:
              msg: "{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "Unsupported parameters for \(ansible\.posix\.synchronize\) module: moed\./)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_match(/\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"Unsupported parameters for \(ansible\.posix\.synchronize\) module: moed\./)
  end

  it "a first-task successful local sync carries the fact and warning" do
    status, output = run_sync_stamp_playbook(<<-YAML, seed_dirs: true)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: successful local sync
            synchronize:
              src: "{{ playbook_dir }}/src/"
              dest: "{{ playbook_dir }}/dest/"
            register: r
          - debug:
              msg: "{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_match(/\\"changed\\": true, \\"failed\\": false, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}/)
  end

  it "a first-task rsync failure carries the fact, warning and registered shape" do
    status, output = run_sync_stamp_playbook(<<-YAML, seed_dirs: true)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: missing src fails in rsync after discovery
            synchronize:
              src: "{{ playbook_dir }}/does-not-exist"
              dest: "{{ playbook_dir }}/dest"
            ignore_errors: true
            register: r
          - debug:
              msg: "{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "cmd": "[^"]+", "msg": "/)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_match(/\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"rsync:/)
  end

  it "action-level src guards carry no discovery stamp" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: null src
            synchronize:
              src: null
              dest: "{{ playbook_dir }}/dest"
            ignore_errors: true
          - name: missing src
            synchronize:
              dest: "{{ playbook_dir }}/dest"
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("TASK [null src]")
    output.must_include("TASK [missing src]")
    output.must_include("synchronize requires both src and dest parameters are set")
    output.wont_include("discovered_interpreter_python")
    output.wont_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter")
  end

  it "a non-string dest munging crash carries no discovery stamp" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: non-string dest
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: 42
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("argument of type '_AnsibleTaggedInt' is not iterable")
    output.wont_include("discovered_interpreter_python")
    output.wont_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter")
  end

  it "a prior clean module task suppresses the later synchronize stamp" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /bin/true
          - name: bad bool after clean
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              dirs: ylazyy
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"argument 'dirs' is of type str")
    output.wont_include("discovered_interpreter_python")
  end

  it "a prior failed module task persists nothing so the synchronize failure re-stamps" do
    status, output = run_sync_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /nonexistent/sync-discovery-probe
            ignore_errors: true
          - name: bad bool after failed
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              dirs: ylazyy
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "cmd": "\/nonexistent\/sync-discovery-probe"/)
    output.must_match(/fatal: \[localhost\]: FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "changed": false, "msg": "argument 'dirs' is of type str/)
  end

  it "a pinned ansible_python_interpreter disables the synchronize stamp" do
    status, output = run_sync_stamp_playbook(<<-YAML, "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: bad bool pinned
            synchronize:
              src: "{{ playbook_dir }}/src"
              dest: "{{ playbook_dir }}/dest"
              dirs: ylazyy
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"argument 'dirs' is of type str")
    output.wont_include("discovered_interpreter_python")
    output.wont_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter")
  end
end
