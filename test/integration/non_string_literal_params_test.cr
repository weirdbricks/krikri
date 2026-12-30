require "digest/sha1"
require "../minitest_helper"

# Runs the compiled binary against real playbooks: the non-string-YAML-
# literal crash/type-check behavior lives in executor-side hooks and the
# plugin wire (parser marker -> BasePlugin demotion), which no unit spec
# can reach without a live TaskExecutor run. Every expectation below was
# probed against ansible-playbook 2.19.11 (privileged container,
# dest/src x int/bool/float matrix for copy/fetch/template) - see
# NON_STRING_PARAM_PREFIX's comment in param_sentinels.cr.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# The runner chdirs into a per-test scratch dir: Ansible's bool/int dest
# literals resolve as paths relative to the CWD, and the whole point of
# the crash paths is that NOTHING gets written there.
private def run_playbook(tasks : String) : {String, String}
  scratch = PluginSpecHelper.tmp_path("nonstring-literal-cwd")
  FileUtils.mkdir_p(scratch)
  playbook = File.join(scratch, "play.yml")
  File.write(playbook, "- hosts: localhost\n  connection: local\n  gather_facts: false\n  tasks:\n" + tasks)
  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)
  {output.to_s, scratch}
end

describe "non-string YAML literal module args (copy/fetch/template)" do
  it "copy crashes on a truthy non-string dest like Ansible's _remote_expand_user" do
    output, scratch = run_playbook(<<-YAML)
          - copy:
              dest: 89
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - copy:
              dest: true
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - copy:
              dest: 1.5
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'startswith'"}))
    output.must_include("[ERROR]: Task failed: '_AnsibleTaggedInt' object has no attribute 'startswith'")
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'startswith'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedFloat' object has no attribute 'startswith'"))
    Dir.children(scratch).reject { |file| file == "play.yml" }.must_equal([] of String)
  end

  # issue #3633: a whole-span template whose structured result is the string
  # "[]" rides NON_STRING_PARAM_PREFIX but is still a Python str, so copy
  # treats it as an ordinary relative destination path instead of crashing.
  it "copy accepts a whole-span string '[]' dest" do
    output, scratch = run_playbook(<<-YAML)
          - name: copy with string-bracket dest
            copy:
              src: #{__DIR__}/../minitest_helper.cr
              dest: "{{ textvar }}"
            vars:
              textvar: "[]"
    YAML

    output.must_include("changed: [localhost]")
    output.wont_include("has no attribute")
    File.read(File.join(scratch, "[]")).must_equal(File.read(File.join(__DIR__, "../minitest_helper.cr")))
  end

  # Ansible's copy.py hands the whole task to the copy MODULE the moment
  # remote_src is truthy (the `elif remote_src:` branch), so the
  # controller-side path is never walked: the module's own argspec
  # validation is the first thing to look at the non-string dest, and a
  # dest that survives it is coerced by the module's `type: path` spec.
  # Live-verified vs 2.19.11: with remote_src the same `dest: 89` that
  # crashes without it reports the bool error instead, and with no other
  # error at all it writes the file named "89".
  it "copy's remote_src branch hands a non-string dest to the module, which validates and coerces it" do
    output, scratch = run_playbook(<<-YAML)
          - copy:
              dest: 89
              remote_src: true
              src: #{__DIR__}/../minitest_helper.cr
              backup: notabool
            ignore_errors: true
          - copy:
              dest: 89
              remote_src: true
              src: #{__DIR__}/../minitest_helper.cr
              typo_destinatoin: x
            ignore_errors: true
          - copy:
              dest: 89
              remote_src: "false"
              src: #{__DIR__}/../minitest_helper.cr
              backup: notabool
            ignore_errors: true
          - copy:
              dest: 89
              remote_src: true
              src: #{__DIR__}/../minitest_helper.cr
    YAML

    # remote_src: the module's own spec reports first - the bool error,
    # the unsupported-parameter error, neither wrapped in the action
    # plugin's "Task failed:" crash chain
    output.must_include(%("msg": "argument 'backup' is of type str and we were unable to convert to bool: The value 'notabool' is not a valid boolean.))
    output.must_include(%(Unsupported parameters for (ansible.legacy.copy) module: typo_destinatoin.))
    # ... and a dest that survives both is used as the str() text, not
    # as a path object
    File.exists?(File.join(scratch, "89")).must_equal(true)
    File.read(File.join(scratch, "89")).must_equal(File.read("#{__DIR__}/../minitest_helper.cr"))
    # remote_src spelled falsy keeps the controller-side crash, which is
    # reported ahead of the module's spec (so the bool error still comes
    # from the remote_src: true task alone - one of each)
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'startswith'"))
    # one task, two occurrences ([ERROR] line + fatal dump)
    output.scan("argument 'backup' is of type str and we were unable to convert to bool").size.must_equal(2)
    output.to_s.wont_include("\u{E000}")
  end

  it "copy crashes on a non-string src before the dest check, like Ansible's find_needle path" do
    output, _scratch = run_playbook(<<-YAML)
          - copy:
              dest: out-int
              src: 89
            ignore_errors: true
          - copy:
              dest: out-bool
              src: true
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'endswith'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'endswith'"))
  end

  it "copy crashes on content + non-string dest at the elif chain's endswith" do
    output, _scratch = run_playbook(<<-YAML)
          - copy:
              content: hello
              dest: 89
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'endswith'"))
  end

  # Real's synchronize action plugin crashes in its path munging
  # (_get_absolute_path's `':' in <int>`), live-verified vs 2.19.11 for
  # the local-connection matrix - src and dest both go through
  # _get_absolute_path there, so a literal on EITHER end is the same
  # TypeError, and the rsync that would have written the literal-named
  # dest file never runs.
  it "synchronize crashes on a non-string src or dest with the TypeError, before rsync runs" do
    output, scratch = run_playbook(<<-YAML)
          - synchronize:
              src: #{__DIR__}/../minitest_helper.cr
              dest: 25
            ignore_errors: true
          - synchronize:
              src: 25
              dest: out-int
            ignore_errors: true
          - synchronize:
              src: #{__DIR__}/../minitest_helper.cr
              dest: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: argument of type '_AnsibleTaggedInt' is not iterable")
    output.must_include(%("msg": "Task failed: argument of type '_AnsibleTaggedInt' is not iterable"))
    output.must_include(%("msg": "Task failed: argument of type 'bool' is not iterable"))
    Dir.children(scratch).reject { |file| file == "play.yml" }.must_equal([] of String)
  end

  it "copy treats falsy non-string literals as not provided, like Ansible's truthiness checks" do
    output, scratch = run_playbook(<<-YAML)
          - copy:
              dest: false
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - copy:
              dest: 0
              content: hi
            ignore_errors: true
          - copy:
              dest: out-falsy-src
              src: 0
            ignore_errors: true
          - copy:
              content: from-zero-src
              dest: out-falsy-src-content
              src: 0
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "dest is required"}))
    output.must_include("[ERROR]: Task failed: Action failed: dest is required")
    output.must_include(%("msg": "src (or content) is required"))
    # src: 0 with content: the falsy src is ignored, the content path runs
    File.read(File.join(scratch, "out-falsy-src-content")).must_equal("from-zero-src")
  end

  it "fetch fails a non-string dest/src with Ansible's action-level message" do
    output, _scratch = run_playbook(<<-YAML)
          - fetch:
              dest: 89
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - fetch:
              dest: true
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - fetch:
              dest: fetch-out
              src: 1.5
            ignore_errors: true
          - fetch:
              dest: 89
              src: 42
            ignore_errors: true
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Invalid type supplied for dest option, it must be a string"}))
    output.must_include("[ERROR]: Task failed: Invalid type supplied for dest option, it must be a string")
    output.must_include(%("msg": "Invalid type supplied for source option, it must be a string"))
    # dest's message overwrites src's when both are non-string (three
    # tasks carry a non-string dest; the [ERROR] blocks repeat the text)
    output.scan("FAILED! => {\"changed\": false, \"msg\": \"Invalid type supplied for dest option").size.must_equal(3)
  end

  it "template coerces a non-string literal dest through Python str()" do
    scratch = PluginSpecHelper.tmp_path("nonstring-template-cwd")
    FileUtils.mkdir_p(scratch)
    template = File.join(scratch, "t.j2")
    File.write(template, "x{{ 1 + 1 }}\n")
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - template:
              dest: true
              src: #{template}
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    output.to_s.must_include("changed: [localhost]")
    # dest: true writes "True" (Python str), not YAML's "true"
    File.exists?(File.join(scratch, "True")).must_equal(true)
  end
end

describe "non-string YAML literal module args (script/unarchive/assemble)" do
  it "script searches for (and reports missing) the Python str() of a non-string cmd" do
    output, _scratch = run_playbook(<<-YAML)
          - script:
              cmd: 75
              executable: /bin/sh
            ignore_errors: true
          - script:
              cmd: true
            ignore_errors: true
          - script:
              cmd: 7.5
            ignore_errors: true
    YAML

    # live-verified vs 2.19.11: the searched-in list carries the same
    # text, twice per root (files/ then the root itself)
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Could not find or access '75'\\nSearched in:))
    output.must_include("Could not find or access '75'\nSearched in:\n\t")
    output.must_include("files/75")
    output.must_include("Could not find or access 'True'")
    output.must_include("Could not find or access '7.5'")
    # The internal marker must never leak into any message or path.
    output.to_s.wont_include("\u{E000}")
  end

  it "unarchive crashes on a non-string dest/src/creates at the action plugin's own touch points" do
    output, _scratch = run_playbook(<<-YAML)
          - unarchive:
              dest: 59
              remote_src: "true"
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - unarchive:
              dest: true
              remote_src: "true"
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - unarchive:
              dest: 7.5
              remote_src: "true"
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
          - unarchive:
              dest: /tmp
              src: 75
            ignore_errors: true
          - unarchive:
              creates: 7
              dest: /tmp
              src: #{__DIR__}/../minitest_helper.cr
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'startswith'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'startswith'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedFloat' object has no attribute 'startswith'"))
    output.must_include(%("msg": "Task failed: argument of type '_AnsibleTaggedInt' is not iterable"))
    output.to_s.wont_include("\u{E000}")
  end

  it "unarchive crashes on a non-string src in the action plugin's URL probe, before include/exclude validation" do
    output, _scratch = run_playbook(<<-YAML)
          - unarchive:
              dest: /tmp
              remote_src: "false"
              src: 41
              include:
              - onmpch
              exclude:
              - copztf
            ignore_errors: true
    YAML

    # ansible-core 2.21.6 moved `os.path.expanduser(source)` inside the
    # `not remote_src` block, after `if '://' in source`; that probe raises
    # TypeError on a non-string literal, which the task reports before the
    # module's own include|exclude mutual-exclusion check ever runs (issue
    # #940, live-verified vs 2.21.6).
    output.must_include(%("msg": "Task failed: argument of type '_AnsibleTaggedInt' is not iterable"))
    output.to_s.wont_include("mutually exclusive")
    output.to_s.wont_include("\u{E000}")
  end

  it "assemble crashes like Ansible's atomic_move on a dest real cannot move onto" do
    scratch = PluginSpecHelper.tmp_path("nonstring-assemble-cwd")
    FileUtils.mkdir_p(File.join(scratch, "frags"))
    File.write(File.join(scratch, "frags", "01-a.txt"), "frag one\n")
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          # bare relative dest: Ansible's rename creates the file, then the
          # creating-branch os.stat(b'') crashes the module
          - assemble:
              dest: 75
              src: #{scratch}/frags
            ignore_errors: true
          - assemble:
              dest: relmissing.txt
              src: #{scratch}/frags
            ignore_errors: true
          # missing parent dir: the rename itself fails ENOENT
          - assemble:
              dest: #{scratch}/nodir/out.txt
              src: #{scratch}/frags
            ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    # The module DID run (and crashed) on an unpinned connection, so real's
    # fatal dict leads with the interpreter-discovery fact: live-verified vs
    # 2.21.6, which prints {"ansible_facts": {"discovered_interpreter_python":
    # "/usr/bin/python3.13"}, "changed": false, "msg": ...} for this crash.
    output.to_s.must_include(%(fatal: [localhost]: FAILED! => {"ansible_facts": {"discovered_interpreter_python": "/usr/bin/python3.13"}, "changed": false, "msg": "Task failed: Module failed: [Errno 2] No such file or directory: b''"}))
    output.to_s.must_include("[ERROR]: Task failed: Module failed: [Errno 2] No such file or directory: b''")
    output.to_s.must_include("Module failed: Could not replace '#{scratch}/nodir/out.txt' with '")
    # the bare-relative dest file IS created before the crash, in both engines
    File.read(File.join(scratch, "75")).must_equal("frag one\n")
    File.read(File.join(scratch, "relmissing.txt")).must_equal("frag one\n")
    File.exists?(File.join(scratch, "nodir", "out.txt")).must_equal(false)
  end

  it "assemble with remote_src false validates through copy's spec, like Ansible's delegation" do
    scratch = PluginSpecHelper.tmp_path("nonstring-assemble-copy-cwd")
    FileUtils.mkdir_p(File.join(scratch, "frags"))
    File.write(File.join(scratch, "frags", "01-a.txt"), "frag one\n")
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - assemble:
              backup: true
              dest: #{scratch}/out2.txt
              mode: "0600"
              regexp: \\.txt$
              remote_src: "false"
              src: #{scratch}/frags
              ignoer_hidden: false
              mode_bogus: "0600"
            ignore_errors: true
          # the default remote_src keeps validating through assemble's own spec
          - assemble:
              dest: #{scratch}/out3.txt
              src: #{scratch}/frags
              ignoer_hidden: false
            ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    output.to_s.must_include(%(Unsupported parameters for (ansible.legacy.copy) module: ignoer_hidden, mode_bogus. Supported parameters include: _original_basename, attributes, backup, checksum, content, dest, directory_mode, follow, force, group, local_follow, mode, owner, remote_src, selevel, serole, setype, seuser, src, unsafe_writes, validate (attr).))
    output.to_s.must_include(%(Unsupported parameters for (ansible.legacy.assemble) module: ignoer_hidden. ))
  end
end

describe "copy argspec-failure checksum (template carries it, copy only on the _copy_file path)" do
  it "omits checksum for a remote_src copy failure, carries it for content/controller-src ones" do
    output, _scratch = run_playbook(<<-YAML)
          - copy:
              dest: /tmp/krikri-spec-c1.txt
              remote_src: true
              src: #{__DIR__}/../minitest_helper.cr
              validate_bogus: x
            ignore_errors: true
          - copy:
              content: hello
              dest: /tmp/krikri-spec-c2.txt
              validate_bogus: x
            ignore_errors: true
          - copy:
              dest: /tmp/krikri-spec-c3.txt
              src: #{__DIR__}/../minitest_helper.cr
              validate_bogus: x
            ignore_errors: true
    YAML

    text = output.to_s
    # content/controller-src: the _copy_file tail adds the source SHA1 to
    # the failed result; the remote_src branch returns the module result
    # directly and never adds one (copy.py:466-468, live-verified vs
    # 2.19.11)
    text.scan(%("checksum": "#{Digest::SHA1.hexdigest("hello")}")).size.must_equal(1)
    text.scan(%("checksum": "#{Digest::SHA1.hexdigest(File.read("#{__DIR__}/../minitest_helper.cr"))}")).size.must_equal(1)
    # exactly one of the three fatal dumps carries NO checksum key. Every
    # dump carries the first-module discovery stamp: real validates the
    # args inside the module binary, after interpreter discovery, and all
    # three failures leave discovery unpersisted so each re-stamps (issue
    # #3027, live-verified vs 2.21.6) - so the no-checksum shape is matched
    # through the machine-specific interpreter path (a dump WITH a checksum
    # has it between "changed" and "msg", which this shape cannot match).
    text.scan(/FAILED! => \{"ansible_facts": \{"discovered_interpreter_python": "[^"]+"\}, "changed": false, "msg": "Unsupported parameters/).size.must_equal(1)
  end

  it "hashes a non-UTF-8 template source's original bytes for the failure checksum" do
    source = PluginSpecHelper.tmp_path("binary.bin")
    # The kpg fixture's own shape: NUL bytes plus an undecodable byte.
    bytes = StaticArray[
      0x00_u8, 0x01_u8, 0x6b_u8, 0x70_u8, 0x67_u8, 0x00_u8, 0x62_u8,
      0x69_u8, 0x6e_u8, 0x61_u8, 0x72_u8, 0x79_u8, 0xff_u8, 0x0a_u8,
    ].to_slice
    File.write(source, bytes)

    output, _scratch = run_playbook(<<-YAML)
          - template:
              dest: #{PluginSpecHelper.tmp_path("binary.out")}
              src: #{source}
              dest_bogus: x
            ignore_errors: true
    YAML

    # Real restores the escaped bytes when it stages the rendered file
    # (template.py writes with errors='surrogate_or_strict'), so the SHA1
    # the copy action merges into the failed result is the binary
    # source's own, never the private-use twin string's (live-verified
    # vs 2.21.6, issue #1619).
    output.must_include(%("checksum": "#{Digest::SHA1.hexdigest(bytes)}"))
  end
end

describe "non-string YAML literal module args (group_by/add_host)" do
  # group_by's action crashes while building its result dict
  # (`group_name.replace(' ', '-')` for key, the parents comprehension
  # for a non-list parents) and add_host's crash points straddle two
  # stages - the action's "Groups must be specified as a list."
  # AnsibleActionFail (with the failing param value's own Origin in the
  # [ERROR] block) and the executor's inventory.add_host name checks,
  # which abort the WHOLE run with a bare stderr [ERROR] line, rc 1 and
  # no recap. Every expectation below was probed against
  # ansible-playbook 2.19.11.
  it "group_by crashes on int/bool/float key like Ansible's group_name.replace" do
    output, _scratch = run_playbook(<<-YAML)
          - group_by:
              key: 19
            ignore_errors: true
          - group_by:
              key: true
            ignore_errors: true
          - group_by:
              key: 1.5
            ignore_errors: true
          - group_by:
              key: "text key"
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedFloat' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'replace'"))
  end

  it "group_by crashes on a non-list parents like Ansible's comprehension iteration" do
    output, _scratch = run_playbook(<<-YAML)
          - group_by:
              key: abc
              parents: 7
            ignore_errors: true
          - group_by:
              key: abc
              parents: false
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object is not iterable"))
    output.must_include(%("msg": "Task failed: 'bool' object is not iterable"))
  end

  it "add_host fails a truthy non-string groups with Ansible's AnsibleActionFail block" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: h1
              groups: 5
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Groups must be specified as a list.")
    output.must_include("<<< caused by >>>")
    output.must_include(%("msg": "Groups must be specified as a list."))
    output.wont_include(%("msg": "Task failed: Groups must be specified as a list."))
    output.must_include("Origin:")
  end

  it "fails a truthy non-string name in Ansible's AddHost result validation" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: 5
            ignore_errors: true
          - debug:
              msg: still here
    YAML

    # Ansible 2.21 dies in its AddHost dataclass's `host_name: str` field
    # validation - a task failure, not the whole-run abort 2.19's
    # inventory.add_host raised, so ignore_errors keeps the play going.
    output.must_include("[ERROR]: Task failed: AddHost.host_name must be <class 'str'> instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: AddHost.host_name must be <class 'str'> instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>"}))
    output.must_include("still here")
    output.must_include("PLAY RECAP")
    output.must_match(/ignored=1/)
  end

  it "rejects a falsy non-string name with the same AddHost validation failure" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: 0
            ignore_errors: true
    YAML

    # The dataclass validation is a type check, so a falsy literal hits the
    # exact same failure a truthy one does (2.19 instead took the empty-host
    # path for it, "Invalid empty host name provided: 0").
    output.must_include("[ERROR]: Task failed: AddHost.host_name must be <class 'str'> instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
    output.must_include("PLAY RECAP")
    output.must_match(/ignored=1/)
  end

  it "names the tagged container/bool class in the AddHost validation failure" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: {a: b}
            ignore_errors: true
          - add_host:
              name: [a, b]
            ignore_errors: true
          - add_host:
              name: false
            ignore_errors: true
    YAML

    output.must_include("AddHost.host_name must be <class 'str'> instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedDict'>")
    output.must_include("AddHost.host_name must be <class 'str'> instead of <class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>")
    # A bool is not datatag-wrapped, so its class is the plain Python one.
    output.must_include("AddHost.host_name must be <class 'str'> instead of <class 'bool'>")
  end

  it "keeps a marked STRING value as a valid host name (the wire marker is not the type)" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: "{{ bracket_name }}"
            vars:
              bracket_name: "[]"
    YAML

    # A whole-span `{{ var }}` whose value is the text "[]" rides the
    # NON_STRING_PARAM_PREFIX marker on the wire, but the value IS a str -
    # Ansible adds it as a host (live-verified vs 2.21.6).
    output.must_include("changed: [localhost]")
  end
end

describe "non-string YAML literal list MEMBERS (group_by/add_host)" do
  it "group_by crashes on the first non-string parents member like Ansible's replace comprehension" do
    output, _scratch = run_playbook(<<-YAML)
          - group_by:
              key: g1
              parents: [a, 7]
            ignore_errors: true
          - group_by:
              key: g2
              parents: [a, true]
            ignore_errors: true
          - group_by:
              key: g3
              parents: [a, 1.5]
            ignore_errors: true
          - group_by:
              key: g4
              parents: [a, null]
            ignore_errors: true
          - group_by:
              key: g5
              parents: [{a: b}]
            ignore_errors: true
          - group_by:
              key: g6
              parents: [a, [b]]
            ignore_errors: true
          - group_by:
              key: g7
              parents: [7, g9]
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedFloat' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: 'NoneType' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedDict' object has no attribute 'replace'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedList' object has no attribute 'replace'"))
    # The FIRST member crashes when it is itself non-string (list order).
    output.scan(/'_AnsibleTaggedInt' object has no attribute 'replace'/).size.must_equal(4)
  end

  it "add_host crashes on the first non-string groups member like Ansible's strip loop" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: h1
              groups: [g1, 7]
            ignore_errors: true
          - add_host:
              name: h2
              groups: [g1, true]
            ignore_errors: true
          - add_host:
              name: h3
              groups: [{a: b}]
            ignore_errors: true
          - add_host:
              name: h4
              groups: [[x]]
            ignore_errors: true
          - add_host:
              name: h5
              groups: [7, g9]
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'strip'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'strip'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedDict' object has no attribute 'strip'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedList' object has no attribute 'strip'"))
    output.scan(/'_AnsibleTaggedInt' object has no attribute 'strip'/).size.must_equal(4)
  end
end

describe "add_host name-chain failure shapes (missing/null/empty name)" do
  it "fails a missing name with Ansible's action-level AnsibleActionFail" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              naem: eigrxz
              groups: [ilmuwy, zrdsgj]
            ignore_errors: true
          - debug:
              msg: still here
    YAML

    output.must_include("[ERROR]: Task failed: name, host or hostname needs to be provided")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "name, host or hostname needs to be provided"}))
    output.wont_include("Module failed")
    output.must_include("still here")
    output.must_match(/ignored=1/)
  end

  it "fails a name present as null before the hostname fallback, like Ansible's args.get chain" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: null
            ignore_errors: true
          - add_host:
              name: null
              hostname: web2
            ignore_errors: true
    YAML

    # A PRESENT name key wins Ansible's args.get('name', ...) even when its
    # value is None - the hostname fallback is never consulted
    # (live-verified vs 2.19.11).
    output.scan(/name, host or hostname needs to be provided/).size.must_equal(4)
    output.must_match(/ignored=2/)
  end

  it "fails an empty-string name inside inventory's empty-host check, as a task failure" do
    output, _scratch = run_playbook(<<-YAML)
          - add_host:
              name: ""
            ignore_errors: true
          - debug:
              msg: still here
    YAML

    # An empty string is a real str, so it clears the AddHost field
    # validation and dies in inventory's add_dynamic_host instead - a task
    # failure in 2.21, not the run abort 2.19 produced. Byte-exact: the
    # bare colon carries NO trailing space.
    output.must_include("[ERROR]: Task failed: Invalid empty host name provided:")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Invalid empty host name provided:"}))
    output.wont_include("Invalid empty host name provided: ")
    output.must_include("still here")
    output.must_match(/ignored=1/)
  end
end

describe "fail msg keeps its native type (Ansible's action puts the raw arg in result['msg'])" do
  it "fails with a truthy int/float/bool msg natively, in the fatal dump, the block and the registered var" do
    output, _scratch = run_playbook(<<-YAML)
          - fail:
              msg: 50
            register: r_int
            ignore_errors: true
          - fail:
              msg: 1.5
            ignore_errors: true
          - fail:
              msg: true
            ignore_errors: true
          - debug:
              var: r_int.msg
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": 50}))
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": 1.5}))
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": true}))
    output.must_include("[ERROR]: Task failed: Action failed: 50")
    output.must_include("[ERROR]: Task failed: Action failed: 1.5")
    output.must_include("[ERROR]: Task failed: Action failed: True")
    # the registered var carries the native int, exactly like Ansible's debug
    output.must_include(%("r_int.msg": 50))
  end

  # ansible-core 2.21 refills every FAILED result whose msg is Python-falsy
  # with the captured error's brief ("str(msg or 'Unknown error.')" in
  # UnifiedTaskResult.__post_init__, then _create_from_exception's refill),
  # so the native falsy value never reaches the dump or the registered var.
  # Live-verified vs 2.21.6; 2.19.11 kept it (which this test used to pin).
  it "refills a falsy msg (false/0/0.0/null/empty string/empty containers) with Ansible's Unknown-error brief" do
    output, _scratch = run_playbook(<<-YAML)
          - fail:
              msg: false
            ignore_errors: true
          - fail:
              msg: 0
            ignore_errors: true
          - fail:
              msg: 0.0
            ignore_errors: true
          - fail:
              msg:
            register: r_null
            ignore_errors: true
          - fail:
              msg: ""
            ignore_errors: true
          - fail:
              msg: []
            ignore_errors: true
          - fail:
              msg: {}
            ignore_errors: true
          - debug:
              var: r_null.msg
    YAML

    brief = %({"changed": false, "msg": "Task failed: Action failed: Unknown error."})
    output.scan(/fatal: \[localhost\]: FAILED! => #{Regex.escape(brief)}/).size.must_equal(7)
    output.scan(/\[ERROR\]: Task failed: Action failed: Unknown error\./).size.must_equal(7)
    output.wont_include(%("msg": false))
    output.wont_include(%("msg": null))
    # the registered var carries the refilled brief too
    output.must_include(%("r_null.msg": "Task failed: Action failed: Unknown error."))
  end

  # Ansible templates a msg CONTAINER element by element, and a whole-span
  # `{{ expr }}` item keeps the expression's native type (live-verified vs
  # 2.21.6); a block-tag-only item renders to no output node and becomes
  # None (the same zero-node rule as debug's msg, issue #388).
  it "renders a list/dict msg container leaf by leaf, keeping each leaf's native type" do
    output, _scratch = run_playbook(<<-YAML)
          - fail:
              msg: ["x", "{{ 1 + 1 }}", "{{ false }}", "pre {{ 'v' }} post"]
            ignore_errors: true
          - fail:
              msg: ["{% if false %}x{% endif %}"]
            ignore_errors: true
          - fail:
              msg: {a: "{{ 1 + 1 }}", b: plain}
            ignore_errors: true
          - fail:
              msg: [1, 'a']
            ignore_errors: true
          - fail:
              msg: {'a': 1}
            ignore_errors: true
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": ["x", 2, false, "pre v post"]}))
    output.must_include("[ERROR]: Task failed: Action failed: ['x', 2, False, 'pre v post']")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": [null]}))
    output.must_include("[ERROR]: Task failed: Action failed: [None]")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": {"a": 2, "b": "plain"}}))
    # a truthy container keeps its native shape
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": [1, "a"]}))
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": {"a": 1}}))
    output.must_include("[ERROR]: Task failed: Action failed: [1, 'a']")
    output.must_include("[ERROR]: Task failed: Action failed: {'a': 1}")
  end

  it "keeps the default message when msg is absent entirely" do
    output, _scratch = run_playbook(<<-YAML)
          - fail:
            ignore_errors: true
    YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed as requested from task"}))
    output.must_include("[ERROR]: Task failed: Action failed: Failed as requested from task")
  end
end

describe "assemble's action-branch remote_src semantics (boolean(strict=False), not a falsy-spelling list)" do
  it "delegates an invalid/None/non-1 remote_src to copy's spec, like Ansible's action plugin" do
    scratch = PluginSpecHelper.tmp_path("nonstring-assemble-delegate-cwd")
    FileUtils.mkdir_p(File.join(scratch, "frags"))
    File.write(File.join(scratch, "frags", "01-a.txt"), "frag one\n")
    File.write(File.join(scratch, "frags", "02-b.txt"), "frag two\n")
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          # an invalid spelling boolean(strict=False) answers False for:
          # the action assembles locally and copy's spec (remote_src
          # STRIPPED) rejects the typo - the assemble module, and its
          # strict remote_src bool conversion with it, never runs
          - assemble:
              dest: #{scratch}/o1.cfg
              remote_src: timjjr
              src: #{scratch}/frags
              gorup: root
            ignore_errors: true
          # the same invalid spelling with NO typo succeeds - the file
          # gets assembled and placed by the copy module
          - assemble:
              dest: #{scratch}/o2.cfg
              remote_src: timjjr
              src: #{scratch}/frags
            ignore_errors: true
          # an explicit None and a non-1 native int answer False too
          - assemble:
              dest: #{scratch}/o3.cfg
              remote_src:
              src: #{scratch}/frags
              gorup: root
            ignore_errors: true
          - assemble:
              dest: #{scratch}/o4.cfg
              remote_src: 2
              src: #{scratch}/frags
              gorup: root
            ignore_errors: true
          # a BOOLEANS_TRUE value takes the module branch instead, where
          # assemble's own spec names (ansible.legacy.assemble)
          - assemble:
              dest: #{scratch}/o5.cfg
              remote_src: true
              src: #{scratch}/frags
              gorup: root
            ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    # each of the three failures carries the message twice: the [ERROR]
    # block and the fatal dump
    output.to_s.scan(/Unsupported parameters for \(ansible\.legacy\.copy\) module: gorup\. Supported parameters include: _original_basename/).size.must_equal(6)
    output.to_s.must_include(%(Unsupported parameters for (ansible.legacy.assemble) module: gorup. ))
    # the typo-free invalid-remote_src task assembled and placed the file
    output.to_s.must_include("changed: [localhost]")
    File.read(File.join(scratch, "o2.cfg")).must_equal("frag one\nfrag two\n")
    output.to_s.wont_include("unable to convert to bool")
  end

  it "crashes on a truthy non-string delimiter/regexp at the action's own touch points" do
    scratch = PluginSpecHelper.tmp_path("nonstring-assemble-delimiter-cwd")
    FileUtils.mkdir_p(File.join(scratch, "frags"))
    File.write(File.join(scratch, "frags", "01-a.txt"), "frag one\n")
    File.write(File.join(scratch, "frags", "02-b.txt"), "frag two\n")
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - assemble:
              delimiter: 50
              dest: #{scratch}/o1.cfg
              remote_src: false
              src: #{scratch}/frags
            ignore_errors: true
          - assemble:
              dest: #{scratch}/o2.cfg
              regexp: true
              remote_src: false
              src: #{scratch}/frags
            ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    # codecs.escape_decode(50) inside the fragment loop - only once a
    # SECOND fragment is reached, and after the re.compile(regexp) call
    output.to_s.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: a bytes-like object is required, not '_AnsibleTaggedInt'"}))
    output.to_s.must_include("[ERROR]: Task failed: a bytes-like object is required, not '_AnsibleTaggedInt'")
    output.to_s.must_include(%("msg": "Task failed: first argument must be string or compiled pattern"))
    File.exists?(File.join(scratch, "o1.cfg")).must_equal(false)
    File.exists?(File.join(scratch, "o2.cfg")).must_equal(false)
    output.to_s.wont_include("\u{E000}")
  end

  it "crashes on a non-string src at find_needle's split and join TypeError" do
    output, _scratch = run_playbook(<<-YAML)
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-src1.cfg
              remote_src: false
              src: 89
            ignore_errors: true
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-src2.cfg
              remote_src: false
              src: true
            ignore_errors: true
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-src3.cfg
              remote_src: false
              src: 1.5
            ignore_errors: true
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-src4.cfg
              remote_src: false
              src: 0
            ignore_errors: true
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-src5.cfg
              remote_src: false
              src: false
            ignore_errors: true
    YAML

    # ansible-core 2.21.6: path_dwim_relative_stack does source.split('/')
    # first, so a truthy non-string reports AttributeError split; a falsy
    # one skips the absolute check and os.path.join raises its TypeError
    # (live-verified vs 2.21.6).
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedInt' object has no attribute 'split'"))
    output.must_include(%("msg": "Task failed: 'bool' object has no attribute 'split'"))
    output.must_include(%("msg": "Task failed: '_AnsibleTaggedFloat' object has no attribute 'split'"))
    output.must_include(%("msg": "Task failed: join() argument must be str, bytes, or os.PathLike object, not '_AnsibleTaggedInt'"))
    output.must_include(%("msg": "Task failed: join() argument must be str, bytes, or os.PathLike object, not 'bool'"))
    output.wont_include("\u{E000}")
  end

  it "fails a missing delegated src with Ansible's _find_needle text, before the isdir check" do
    output, _scratch = run_playbook(<<-YAML)
          - assemble:
              dest: /tmp/krikri-nonstring-assemble-missing.cfg
              remote_src: false
              src: /nonexistent-krikri-assemble-src
            ignore_errors: true
    YAML

    output.must_include(%("msg": "Task failed: Could not find or access '/nonexistent-krikri-assemble-src' on the Ansible Controller."))
    output.must_include("[ERROR]: Task failed: Could not find or access '/nonexistent-krikri-assemble-src' on the Ansible Controller.")
    output.wont_include("is not a directory")
  end
end

# debconf's `value:` is its module's only `type: raw` option, so an int
# literal reaches Ansible's `' '.join([pkg, question, vtype, value])`
# (debconf.py:179) as itself and kills the module - probed against
# ansible-playbook 2.19.11, whose console rendering of that uncaught
# exception is what the two must_include's below pin down. The debconf
# binaries are PATH-shimmed through the task's own `environment:` so
# nothing here touches the real debconf database (and the crash means
# nothing is ever seeded).
describe "non-string YAML literal module args (debconf value)" do
  it "debconf fails with Ansible's uncaught ' '.join TypeError for an int value" do
    scratch = PluginSpecHelper.tmp_path("nonstring-debconf-cwd")
    shim = File.join(scratch, "shim")
    log = File.join(scratch, "set-selections.log")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "debconf-show"), "#!/bin/sh\nexit 0\n")
    File.write(File.join(shim, "debconf-set-selections"), "#!/bin/sh\ncat >> \"#{log}\"\n")
    File.write(File.join(shim, "debconf-get-selections"), "#!/bin/sh\nexit 0\n")
    %w[debconf-show debconf-set-selections debconf-get-selections].each do |bin|
      File.chmod(File.join(shim, bin), 0o755)
    end
    playbook = File.join(scratch, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - debconf:
              name: kpgpkg
              question: 16
              value: 76
              vtype: text
            environment:
              PATH: "#{shim}:/usr/bin:/bin"
            ignore_errors: true
    YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)

    output.to_s.must_include(%(fatal: [localhost]: FAILED! => {"ansible_facts": {"discovered_interpreter_python": "/usr/bin/python3.13"}, "changed": false, "msg": "Task failed: Module failed: sequence item 3: expected str instance, int found"}))
    output.to_s.must_include("[ERROR]: Task failed: Module failed: sequence item 3: expected str instance, int found")
    output.to_s.wont_include("\u{E000}")
    File.exists?(log).must_equal(false)
  end
end
