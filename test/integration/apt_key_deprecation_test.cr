require "../minitest_helper"

# ansible-core's own apt_key deprecation (issue #917): every task
# occurrence prints the [DEPRECATION WARNING] ahead of the PLAY banner, the
# once-per-run trailer prints once, and every task result the module
# actually produced carries the `deprecations` entry - live-verified vs
# ansible-core 2.21.6 for the bare, FQCN and ansible.legacy spellings:
# bare and FQCN carry an Origin block at the module key, while the
# ansible.legacy spelling resolves through an untagged bare-key path and
# prints a position-less `<unknown>` block (issue #3221). A bare name under
# a non-empty collections scope takes the same untagged path, echoing the
# bare name (or ansible.builtin.apt_key when that collection is in scope).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private TRAILER_LINE = "[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg."

private def run(playbook_text : String) : {String, String}
  dir = PluginSpecHelper.tmp_path("aptkey-deprecation-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "play.yml")
  File.write(playbook, playbook_text)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, ["-i", "localhost,", playbook], output: stdout, error: stderr, chdir: dir)
  {stdout.to_s, stderr.to_s}
end

describe "apt_key deprecation warning" do
  it "prints the deprecation with an Origin block at the module key, and the deprecations entry on the result" do
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: apt_key
            ansible.builtin.apt_key:
              state: absent
              id: ABCDEF0123456789
            ignore_errors: true
            register: r
          - name: show
            ansible.builtin.debug:
              msg: "depr={{ r.deprecations | to_json }}"
      PLAYBOOK

    stdout.must_include("ok: [localhost]")
    stderr.scan(TRAILER_LINE).size.must_equal(1)
    stderr.must_include("[DEPRECATION WARNING]: ansible.builtin.apt_key has been deprecated. Use deb822_repository instead. This feature will be removed from ansible-core version 2.25.")
    # Origin at the module KEY's own line/column, like real.
    stderr.must_include("Origin: ")
    stderr.must_include("ansible.builtin.apt_key:\n")
    stderr.must_include("^ column 7")
    # The deprecation lands before the play banner (task-load time).
    (stderr.index!(TRAILER_LINE) < stdout.index!("PLAY [localhost]")).must_equal(true)
    # Every executed result carries the deprecations entry.
    stdout.must_include("ansible.builtin.apt_key has been deprecated. Use deb822_repository instead.")
    stdout.must_include("\\\"collection_name\\\": \\\"ansible.builtin\\\"")
    stdout.must_include("\\\"version\\\": \\\"2.25\\\"")
    stdout.must_include("\\\"deprecator\\\": {\\\"resolved_name\\\": \\\"ansible.builtin\\\", \\\"type\\\": null}")
  end

  it "prints once per task occurrence and echoes the legacy spelling as the bare name" do
    _stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: bare
            apt_key:
              state: absent
              id: ABCDEF0123456789
            ignore_errors: true
          - name: legacy
            ansible.legacy.apt_key:
              state: absent
              id: ABCDEF0123456789
            ignore_errors: true
      PLAYBOOK

    stderr.wont_include("ansible.legacy.apt_key has been deprecated")
    stderr.scan(/DEPRECATION WARNING\]: apt_key has been deprecated/).size.must_equal(2)
    # The legacy spelling's untagged resolution drops the position too,
    # unlike the bare task's positioned block.
    stderr.must_include("Use deb822_repository instead. This feature will be removed from ansible-core version 2.25.\nOrigin: <unknown>\n\napt_key\n\n")
  end

  it "uses a position-less Origin and the bare name under a non-builtin collections scope" do
    _stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        gather_facts: false
        connection: local
        collections:
          - ansible.windows
        tasks:
          - name: scoped
            apt_key:
              state: present
            when: false
      PLAYBOOK

    stderr.must_include("[DEPRECATION WARNING]: apt_key has been deprecated. Use deb822_repository instead. This feature will be removed from ansible-core version 2.25.\nOrigin: <unknown>\n\napt_key\n\n")
    stderr.wont_include("apt_key:\n")
  end

  it "echoes ansible.builtin.apt_key under an ansible.builtin collections scope" do
    _stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        gather_facts: false
        connection: local
        collections:
          - ansible.builtin
        tasks:
          - name: scoped
            apt_key:
              state: present
            when: false
      PLAYBOOK

    stderr.must_include("[DEPRECATION WARNING]: ansible.builtin.apt_key has been deprecated. Use deb822_repository instead. This feature will be removed from ansible-core version 2.25.\nOrigin: <unknown>\n\nansible.builtin.apt_key\n\n")
  end

  it "warns for a when-false skipped apt_key task" do
    stdout, stderr = run(<<-PLAYBOOK)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: skipped
            ansible.builtin.apt_key:
              state: absent
              id: ABCDEF0123456789
            when: false
      PLAYBOOK

    stderr.must_include("[DEPRECATION WARNING]: ansible.builtin.apt_key has been deprecated.")
    stdout.must_include("skipping: [localhost]")
  end
end
