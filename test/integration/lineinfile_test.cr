require "../minitest_helper"

describe "lineinfile plugin" do
  it "receives its config over stdin (regression: used to read argv and silently do nothing)" do
    path = PluginSpecHelper.tmp_path("lineinfile-stdin.txt")
    File.write(path, "existing line\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "new line",
      "state" => "present",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include("new line")
  end

  # 2.21 opens the destination in text mode with the task's encoding:
  # option (default utf-8) instead of reading bytes. Live-verified vs
  # ansible-core 2.21.6 with an iso-8859-1 file holding "café": the line
  # is matched/inserted on decoded text and the file stays iso-8859-1.
  it "edits a file in the task's encoding: and keeps its bytes in that encoding (2.21)" do
    path = PluginSpecHelper.tmp_path("lineinfile-latin1.txt")
    # "café\n" in iso-8859-1 (0xe9 for the e-acute)
    File.open(path, "wb") { |file| file.write(Bytes[0x63, 0x61, 0x66, 0xe9, 0x0a]) }

    result = PluginSpecHelper.run("lineinfile", {
      "path"     => path,
      "line"     => "naïve",
      "encoding" => "iso-8859-1",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("line added")
    File.read(path).to_slice.hexstring.must_equal("636166e90a6e61ef76650a")
  end

  # An unknown codec name is a CPython LookupError, i.e. the module crash
  # path (live-verified vs 2.21.6: msg exactly this).
  it "fails an unknown encoding: name with Ansible's module-crash wording (2.21)" do
    path = PluginSpecHelper.tmp_path("lineinfile-unknown-codec.txt")
    File.write(path, "x\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "y", "encoding" => "20"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown encoding: 20")
  end

  # A file the codec cannot decode fails the task with CPython's own
  # UnicodeDecodeError text (live-verified vs 2.21.6: msg is exactly
  # "'utf-8' codec can't decode byte 0xff in position 3: invalid start
  # byte"), not a mangled edit.
  it "fails on content its encoding: cannot decode, with CPython's message (2.21)" do
    path = PluginSpecHelper.tmp_path("lineinfile-undecodable.txt")
    File.open(path, "wb") { |file| file.write(Bytes[0x6f, 0x6b, 0x0a, 0xff, 0xfe, 0x0a]) }

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "added"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("'utf-8' codec can't decode byte 0xff in position 3: invalid start byte")
  end

  it "returns only backup/changed/msg (plus found for absent) like Ansible 2.19.11 - no path/line/state keys" do
    path = PluginSpecHelper.tmp_path("lineinfile-return-keys.txt")
    File.write(path, "keep\ndrop\n")

    added = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "keep",
      "state" => "present",
    })
    added_keys = added.as_h.keys.map(&.to_s).reject { |k| k == "diff" }.sort!
    added_keys.must_equal(["backup", "changed", "msg"])
    added["msg"].as_s.must_equal("")

    removed = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "drop",
      "state" => "absent",
    })
    removed_keys = removed.as_h.keys.map(&.to_s).reject { |k| k == "diff" }.sort!
    removed_keys.must_equal(["backup", "changed", "found", "msg"])
    removed["found"].as_i.must_equal(1)
    removed["msg"].as_s.must_equal("1 line(s) removed")
  end

  it "is idempotent when the line already exists" do
    path = PluginSpecHelper.tmp_path("lineinfile-idempotent.txt")
    File.write(path, "hello world\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "hello world",
      "state" => "present",
    })

    result["changed"].as_bool.must_equal(false)
  end

  it "is idempotent when the line value itself contains a trailing newline (regression: konstruktoid.docker_rootless's 'Add rootless Docker alias to .bash_aliases' task uses a YAML folded scalar, whose value always ends with \\n - the file used to grow one extra newline and report changed on every run)" do
    path = PluginSpecHelper.tmp_path("lineinfile-multiline-line.txt")
    File.delete(path) if File.exists?(path)
    line = "alias docker='sudo XDG_RUNTIME_DIR=\"/run/user/1000\" DOCKER_HOST=\"unix:///run/user/1000/docker.sock\"'"

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => line + "\n",
      "regexp" => "^alias docker=",
      "state"  => "present",
      "create" => "yes",
    })
    first["changed"].as_bool.must_equal(true)
    after_cold = File.read(path)
    # One trailing newline from the line value itself plus lineinfile's
    # own line terminator - byte-identical to Ansible's result.
    after_cold.must_equal(line + "\n\n")

    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => line + "\n",
      "regexp" => "^alias docker=",
      "state"  => "present",
      "create" => "yes",
    })
    second["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(after_cold)

    third = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => line + "\n",
      "regexp" => "^alias docker=",
      "state"  => "present",
      "create" => "yes",
    })
    third["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(after_cold)
  end

  it "matches Ansible's NON-idempotent multi-line replacement byte for byte (regression: the previous span-check made this converge, but ansible-core 2.19.11 grows the file on every run - live-verified: the multi-line value replaces only the first physical line, whose remaining prefix re-matches the regexp on the next run, appending another copy of the non-first lines each time)" do
    path = PluginSpecHelper.tmp_path("lineinfile-multiline-embedded.txt")
    File.delete(path) if File.exists?(path)
    value = "foo\nbar\nbaz\n"

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => value,
      "regexp" => "^foo",
      "state"  => "present",
      "create" => "yes",
    })
    first["changed"].as_bool.must_equal(true)
    after_cold = File.read(path)
    # The append path adds the raw line plus one separator: "foo\nbar\nbaz\n" + "\n".
    after_cold.must_equal("foo\nbar\nbaz\n\n")

    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => value,
      "regexp" => "^foo",
      "state"  => "present",
      "create" => "yes",
    })
    second["changed"].as_bool.must_equal(true)
    after_warm = File.read(path)
    # First physical line ("foo\n") replaced by the whole value; the rest stays.
    after_warm.must_equal("foo\nbar\nbaz\nbar\nbaz\n\n")

    third = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => value,
      "regexp" => "^foo",
      "state"  => "present",
      "create" => "yes",
    })
    third["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("foo\nbar\nbaz\nbar\nbaz\nbar\nbaz\n\n")
  end

  # Issue #2457, softasap.sa-vpn-softether: vpnserver/vpncmd write
  # lang.config BOM + CRLF on every startup, and real Ansible reports ok on
  # both the cold and the warm run without touching a byte of it (live-
  # verified vs ansible-core 2.21.6). Its 2.20+ text-mode read translates
  # the CRLF to "\n" first, so "en" matches regexp "^(en|ja|cn)$"; reading
  # the raw lines reported changed - "line replaced" - on a file real
  # leaves alone, which is what the round saw.
  it "reports ok and leaves SoftEther's BOM+CRLF lang.config byte-identical when the language already matches" do
    path = PluginSpecHelper.tmp_path("lineinfile-langconfig-crlf.txt")
    crlf_content = "\xef\xbb\xbf# SoftEther Language Setting\r\nen\r\n\r\n"
    File.write(path, crlf_content)

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
      "create" => "yes",
    })
    first["changed"].as_bool.must_equal(false)
    first["msg"].as_s.must_equal("")
    File.read(path).must_equal(crlf_content)

    # What vpnserver's next startup does: rewrites the file BOM+CRLF again,
    # so the warm run sees the same bytes and is just as much a no-op.
    File.write(path, crlf_content)
    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
      "create" => "yes",
    })
    second["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(crlf_content)
  end

  # The other half of the same text-mode read: when the language really does
  # change, real Ansible rewrites the WHOLE file from its universal-newlines
  # view, so the CRLF endings go away (live-verified vs 2.21.6: the file
  # comes back as "\xef\xbb\xbf# SoftEther Language Setting\nja\n\n").
  it "rewrites a changed SoftEther lang.config with LF endings, dropping the CRLF of untouched lines" do
    path = PluginSpecHelper.tmp_path("lineinfile-langconfig-crlf-change.txt")
    File.write(path, "\xef\xbb\xbf# SoftEther Language Setting\r\nen\r\n\r\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "ja",
      "create" => "yes",
    })
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("line replaced")
    File.read(path).must_equal("\xef\xbb\xbf# SoftEther Language Setting\nja\n\n")
  end

  it "normalizes a matching line that lacks its trailing newline (Ansible reports changed once, then converges)" do
    path = PluginSpecHelper.tmp_path("lineinfile-no-trailing-newline.txt")
    File.write(path, "en")

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
    })
    first["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("en\n")

    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
    })
    second["changed"].as_bool.must_equal(false)
  end

  it "appends the line when the existing one carries trailing whitespace, exactly like Ansible (never converges)" do
    path = PluginSpecHelper.tmp_path("lineinfile-trailing-space.txt")
    File.write(path, "en \n")

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
    })
    first["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("en \nen\n")

    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^(en|ja|cn)$",
      "line"   => "en",
    })
    second["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("en \nen\n")
  end

  it "keeps a plain single-line line value byte-stable across repeated runs" do
    path = PluginSpecHelper.tmp_path("lineinfile-single-line-repeat.txt")
    File.delete(path) if File.exists?(path)

    first = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "port=22",
      "regexp" => "^port=",
      "state"  => "present",
      "create" => "yes",
    })
    first["changed"].as_bool.must_equal(true)
    after_cold = File.read(path)
    after_cold.must_equal("port=22\n")

    second = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "port=22",
      "regexp" => "^port=",
      "state"  => "present",
      "create" => "yes",
    })
    second["changed"].as_bool.must_equal(false)
    File.read(path).must_equal(after_cold)
  end

  it "reports changed when only mode: drifts, even if the line is already present (regression: robertdebock.grub round 143 - GRUB_TIMEOUT=5 already in /etc/default/grub, mode: \"0664\" silently never applied/checked)" do
    path = PluginSpecHelper.tmp_path("lineinfile-mode-only-drift.txt")
    File.write(path, "hello world\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "hello world",
      "state" => "present",
      "mode"  => "0664",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(path).permissions.value & 0o777).must_equal(0o664)

    # Second run: mode already correct, content already correct -> idempotent
    result2 = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "hello world",
      "state" => "present",
      "mode"  => "0664",
    })
    result2["changed"].as_bool.must_equal(false)
  end

  # ansible-core passes mode: through set_mode_if_different, whose
  # _symbolic_mode_to_octal resolves chmod(1)'s symbolic syntax against
  # the file's CURRENT bits; the octal-only guard here used to drop such
  # a mode entirely, leaving the package mode in place while reporting
  # ok. ansible-lockdown.ubuntu24_stig sets sshd_config with
  # `mode: 'go-rwx'` and the audit plugins with `mode: 'u-x,go-rwx'`, so
  # ansible ended at 0600 where this engine stayed 0644 (issue #983,
  # live-verified vs ansible-core 2.21.6: changed, 0644 -> 0600).
  it "applies a symbolic mode: against the file's current bits" do
    path = PluginSpecHelper.tmp_path("lineinfile-symbolic-mode.txt")
    File.write(path, "ClientAliveCountMax 3\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "ClientAliveCountMax 3",
      "regexp" => "(?i)^(#|)ClientAliveCountMax\\s\\d*",
      "state"  => "present",
      "mode"   => "go-rwx",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(path).permissions.value & 0o777).must_equal(0o600)

    # Already at the resolved mode -> nothing left to do.
    result2 = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "ClientAliveCountMax 3",
      "regexp" => "(?i)^(#|)ClientAliveCountMax\\s\\d*",
      "state"  => "present",
      "mode"   => "go-rwx",
    })
    result2["changed"].as_bool.must_equal(false)
  end

  it "resolves a multi-clause symbolic mode: (u-x,go-rwx)" do
    path = PluginSpecHelper.tmp_path("lineinfile-symbolic-mode-clauses.txt")
    File.write(path, "active = yes\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "active = yes",
      "regexp" => "(?i)active\\s*=\\s*no",
      "state"  => "present",
      "create" => "yes",
      "mode"   => "u-x,go-rwx",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
  end

  it "reports the resolved target mode in the file-attributes diff entry for a symbolic mode:" do
    path = PluginSpecHelper.tmp_path("lineinfile-symbolic-mode-diff.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path, "line" => "alpha", "mode" => "go-rwx", "_ansible_diff" => "true",
    })

    entry = result["diff"].as_a[1].as_h
    entry["before"].as_h["mode"].as_s.must_equal("0644")
    entry["after"].as_h["mode"].as_s.must_equal("0600")
  end

  it "fails like ansible-core on an invalid symbolic mode:" do
    path = PluginSpecHelper.tmp_path("lineinfile-bogus-mode.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path, "line" => "alpha", "mode" => "u+q",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
  end

  it "removes a matching line when state=absent" do
    path = PluginSpecHelper.tmp_path("lineinfile-absent.txt")
    File.write(path, "keep me\nremove me\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "line"  => "remove me",
      "state" => "absent",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("keep me")
    content.wont_include("remove me")
  end

  it "accepts `regex` as Ansible's argument-spec alias for `regexp` (state=absent)" do
    # Real Ansible declares regexp=dict(type='str', aliases=['regex']) for
    # lineinfile. Found via ryezone_labs.sssd: its "remove mkhomedir from
    # /var/lib/pam/seen" task passes `regex:` with state=absent - Ansible
    # removes the line, while ignoring the alias here made the task fail
    # with "one of line, search_string, or regexp is required with
    # state=absent".
    path = PluginSpecHelper.tmp_path("lineinfile-regex-alias.txt")
    File.write(path, "keep me\nremove me\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => path,
      "regex" => "remove me",
      "state" => "absent",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("keep me")
    content.wont_include("remove me")
  end

  it "does not write to disk in check mode" do
    path = PluginSpecHelper.tmp_path("lineinfile-check-mode.txt")
    File.write(path, "original\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"                => path,
      "line"                => "added line",
      "state"               => "present",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("original\n")
  end

  it "does not introduce a spurious blank line when appending to a file that already ends with a newline" do
    # Regression (found via the Ansible compat harness, compat/run.cr):
    # split("\n") always adds one trailing "" artifact when content ends
    # with "\n" - a previous version of the pop-that-artifact guard was
    # conditioned on the negation of exactly the case where it needed to
    # fire, so it never actually popped anything, leaving a blank line
    # before every appended line.
    path = PluginSpecHelper.tmp_path("lineinfile-no-spurious-blank.txt")
    File.write(path, "first line\nsecond line\n")

    PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "third line", "state" => "present"})

    File.read(path).must_equal("first line\nsecond line\nthird line\n")
  end

  it "does not leave a spurious blank line behind after removing a line" do
    path = PluginSpecHelper.tmp_path("lineinfile-remove-no-blank.txt")
    File.write(path, "first line\nsecond line\nthird line\n")

    PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "first line", "state" => "absent"})

    File.read(path).must_equal("second line\nthird line\n")
  end

  it "fails with a clear message when the file does not exist and create is not set" do
    path = PluginSpecHelper.tmp_path("lineinfile-missing.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path,
      "line" => "hello",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("does not exist")
  end

  it "reports msg 'line added' when the line is newly added (regression: used to say 'Line modified' for every changed case - found via an ad-hoc CLI comparison sweep against Ansible, 2026-09-13)" do
    path = PluginSpecHelper.tmp_path("lineinfile-msg-added.txt")
    File.write(path, "alpha\nbeta\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "gamma", "state" => "present"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("line added")
  end

  it "reports msg 'line replaced' when an existing line is rewritten in place" do
    path = PluginSpecHelper.tmp_path("lineinfile-msg-replaced.txt")
    File.write(path, "alpha\nbeta\ngamma\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "BETA", "regexp" => "^beta$"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("line replaced")
  end

  it "reports msg 'N line(s) removed' plus a found count for state: absent" do
    path = PluginSpecHelper.tmp_path("lineinfile-msg-removed.txt")
    File.write(path, "alpha\nbeta\nalpha\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "alpha", "state" => "absent"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("2 line(s) removed")
    result["found"].as_i.must_equal(2)
  end

  it "reports an explicit empty-string msg on the wire when nothing changed, like Ansible 2.19.11" do
    path = PluginSpecHelper.tmp_path("lineinfile-msg-noop.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "alpha", "state" => "present"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
  end

  it "reports the backup path under the 'backup' key with backup: yes (regression: used to emit 'backup_file', Ansible's lineinfile exits with 'backup' - blockinfile keeps 'backup_file')" do
    path = PluginSpecHelper.tmp_path("lineinfile-backup-key.txt")
    File.write(path, "old\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "new", "backup" => "yes"})

    backup = result["backup"].as_s
    backup.wont_be_empty
    File.exists?(backup).must_equal(true)
    File.read(backup).must_equal("old\n")
  end

  it "carries the 'backup' key as an empty string when no backup was requested (Ansible always includes it)" do
    path = PluginSpecHelper.tmp_path("lineinfile-no-backup.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "beta"})

    result["backup"].as_s.must_be_empty
  end

  # The attributes entry carries before/after for every attribute the
  # pass changes (live-verified vs 2.21.6: a mode-only change reads
  # {'before': {'mode': '0644'}, 'after': {'mode': '0600'}} with the two
  # headers after them), and stays header-only when nothing changed.
  it "carries before/after attributes in the file-attributes diff entry" do
    path = PluginSpecHelper.tmp_path("lineinfile-attr-diff.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path, "line" => "alpha", "mode" => "0600", "_ansible_diff" => "true",
    })

    entry = result["diff"].as_a[1].as_h
    entry.keys.must_equal(["before", "after", "before_header", "after_header"])
    entry["before"].as_h["mode"].as_s.must_equal("0644")
    entry["after"].as_h["mode"].as_s.must_equal("0600")
    entry["before_header"].as_s.must_equal("#{path} (file attributes)")
  end

  it "keeps the file-attributes diff entry header-only when nothing changed" do
    path = PluginSpecHelper.tmp_path("lineinfile-attr-diff-noop.txt")
    File.write(path, "alpha\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path, "line" => "alpha", "mode" => "0644", "_ansible_diff" => "true",
    })

    entry = result["diff"].as_a[1].as_h
    entry.has_key?("before").must_equal(false)
    entry["before_header"].as_s.must_equal("#{path} (file attributes)")
  end

  # In --diff mode the SAME two-entry list carries the real text - the
  # headers stay bare and the content entry leads with before/after
  # (live-verified vs 2.19.11 and 2.21.6: the callback is what prints
  # "--- before: <path> (content)").
  it "carries the content text in the diff list's first entry under --diff" do
    path = PluginSpecHelper.tmp_path("lineinfile-diff-mode.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path" => path, "line" => "beta", "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a
    diff.size.must_equal(2)
    first = diff[0].as_h
    first.keys.must_equal(["before", "after", "before_header", "after_header"])
    first["before"].as_s.must_equal("alpha\n")
    first["after"].as_s.must_equal("alpha\nbeta\n")
    first["before_header"].as_s.must_equal("#{path} (content)")
    diff[1].as_h["before_header"].as_s.must_equal("#{path} (file attributes)")
  end

  it "always carries a diff list on the wire (content + file-attributes entries), like Ansible 2.19.11 at -vvv" do
    path = PluginSpecHelper.tmp_path("lineinfile-wire-diff.txt")
    File.write(path, "alpha\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "beta"})

    diff = result["diff"].as_a
    diff.size.must_equal(2)
    first = diff[0].as_h
    first["after_header"].as_s.must_equal("#{path} (content)")
    first["before_header"].as_s.must_equal("#{path} (content)")
    second = diff[1].as_h
    second["after_header"].as_s.must_equal("#{path} (file attributes)")
    second["before_header"].as_s.must_equal("#{path} (file attributes)")
    second["before"]?.must_be_nil
  end
end

private def param_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

# Proactive parameter-coverage pass for `lineinfile:` - firstmatch:,
# search_string:, validate:, attributes:/attr:, seuser:/serole:/
# setype:/selevel:, unsafe_writes:. Every behavior below was
# live-verified against the locally-installed ansible-core 2.19.4
# (ansible-playbook on PATH) - including how the params INTERACT
# (firstmatch flips both the regexp/search_string replacement target
# and the insertafter/insertbefore anchor; state=absent ignores
# firstmatch entirely and removes every matching line) - before being
# pinned here, mirroring the conventions copy_param_coverage_spec.cr
# established.
describe "lineinfile plugin - parameter coverage (firstmatch/search_string/validate/attributes/SELinux/unsafe_writes)" do
  describe "firstmatch:" do
    # Live-verified against ansible-core 2.19.4 (the confirmed krikri
    # bug this whole pass started from): without firstmatch the LAST
    # regexp match is replaced; with firstmatch: true the FIRST.
    it "replaces the first regexp match instead of the last" do
      path = param_path("lineinfile-firstmatch-regexp.txt")
      File.write(path, "foo=1\nbar=2\nfoo=3\nbaz=4\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"        => path,
        "regexp"      => "^foo=",
        "line"        => "foo=REPLACED",
        "insertafter" => "^bar=",
        "firstmatch"  => "true",
      })

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("foo=REPLACED\nbar=2\nfoo=3\nbaz=4\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "keeps replacing the last regexp match when firstmatch is unset" do
      path = param_path("lineinfile-lastmatch-regexp.txt")
      File.write(path, "foo=1\nbar=2\nfoo=3\nbaz=4\n")

      PluginSpecHelper.run("lineinfile", {
        "path"        => path,
        "regexp"      => "^foo=",
        "line"        => "foo=REPLACED",
        "insertafter" => "^bar=",
      })

      File.read(path).must_equal("foo=1\nbar=2\nfoo=REPLACED\nbaz=4\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Live-verified against ansible-core 2.19.4: firstmatch also flips
    # the insertafter/insertbefore anchor from the last matching line
    # to the first.
    it "inserts after the first insertafter match when firstmatch is set" do
      path = param_path("lineinfile-firstmatch-insertafter.txt")
      File.write(path, "marker one\njunk\nmarker two\njunk2\n")

      PluginSpecHelper.run("lineinfile", {
        "path"        => path,
        "line"        => "INSERTED",
        "insertafter" => "^marker",
        "firstmatch"  => "true",
      })

      File.read(path).must_equal("marker one\nINSERTED\njunk\nmarker two\njunk2\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "inserts after the last insertafter match when firstmatch is unset" do
      path = param_path("lineinfile-lastmatch-insertafter.txt")
      File.write(path, "marker one\njunk\nmarker two\njunk2\n")

      PluginSpecHelper.run("lineinfile", {
        "path"        => path,
        "line"        => "INSERTED",
        "insertafter" => "^marker",
      })

      File.read(path).must_equal("marker one\njunk\nmarker two\nINSERTED\njunk2\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end

  describe "search_string:" do
    it "replaces the last line CONTAINING the string (literal, not a regex) and is idempotent" do
      path = param_path("lineinfile-search-string.txt")
      File.write(path, "port = 22\ncomment\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "port",
        "line"          => "port = 2222",
      })

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("port = 2222\ncomment\n")

      result2 = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "port",
        "line"          => "port = 2222",
      })
      result2["changed"].as_bool.must_equal(false)
      File.read(path).must_equal("port = 2222\ncomment\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "replaces the first containing line when combined with firstmatch" do
      path = param_path("lineinfile-search-string-firstmatch.txt")
      File.write(path, "alpha one\nbeta\nalpha two\n")

      PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "alpha",
        "line"          => "alpha REPLACED",
        "firstmatch"    => "true",
      })

      File.read(path).must_equal("alpha REPLACED\nbeta\nalpha two\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "removes every line containing the string with state=absent (firstmatch never applies to absent)" do
      path = param_path("lineinfile-search-string-absent.txt")
      File.write(path, "keep\nalpha one\nkeep2\nalpha two\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "alpha",
        "state"         => "absent",
        "firstmatch"    => "true",
      })

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("keep\nkeep2\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "falls through to insertafter when the string matches nothing" do
      path = param_path("lineinfile-search-string-nomatch.txt")
      File.write(path, "header\nfooter\n")

      PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "nomatch",
        "line"          => "new line",
        "insertafter"   => "^header",
      })

      File.read(path).must_equal("header\nnew line\nfooter\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Live-verified against ansible-core 2.19.4: Ansible's own
    # argument_spec marks the pairs mutually exclusive and fails with
    # exactly these messages.
    it "fails with Ansible's exact message when regexp and search_string are both given" do
      path = param_path("lineinfile-mutually-exclusive.txt")
      File.write(path, "x=1\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "regexp"        => "^x=",
        "search_string" => "x",
        "line"          => "z=9",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("parameters are mutually exclusive: regexp|search_string")
      File.read(path).must_equal("x=1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "fails when backrefs and search_string are both given" do
      path = param_path("lineinfile-backrefs-search-string.txt")
      File.write(path, "x=1\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "search_string" => "x",
        "line"          => "z=9",
        "backrefs"      => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("parameters are mutually exclusive: backrefs|search_string")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "fails when backrefs is given without a regexp" do
      path = param_path("lineinfile-backrefs-no-regexp.txt")
      File.write(path, "x=1\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "z=9",
        "backrefs" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("regexp is required with backrefs=true")
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end

  describe "validate:" do
    it "runs the validate command against the staged content (%s substituted) and writes on success" do
      path = param_path("lineinfile-validate-ok.txt")
      File.write(path, "before\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "after",
        "validate" => "grep -q '^after$' %s",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("before\nafter\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Live-verified against ansible-core 2.21.6 (issue #2215,
    # devoinc.sudo): Ansible substitutes the staged path RAW, so a
    # validator that quotes %s itself (`visudo -cf "%s"`) gets a plain
    # path. Single-quoting it here handed the validator a file name with
    # literal quotes in it, which it reported as missing.
    it "substitutes the staged path unquoted so a validated command can quote it itself" do
      path = param_path("lineinfile-validate-quoted-percent-s.txt")
      File.write(path, "before\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "after",
        "validate" => "grep -q '^after$' \"%s\"",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("before\nafter\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Live-verified against ansible-core 2.19.4: a failing validator
    # fails the task with "failed to validate: rc:<n> error:<stderr>"
    # and the destination is left untouched.
    it "fails the task and leaves the file untouched when the validator exits nonzero" do
      path = param_path("lineinfile-validate-fail.txt")
      File.write(path, "original\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "changed",
        "validate" => "/bin/false %s",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("failed to validate: rc:1")
      File.read(path).must_equal("original\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Real lineinfile never materializes a create: true destination up
    # front - the file only appears through write_changes/atomic_move -
    # so a validator rejecting the staged content on a missing file
    # leaves no file (and no staging temp) behind. Live-verified against
    # ansible-core 2.21.6, issue #1386.
    it "leaves no destination behind when the validator fails on a missing file with create: true" do
      dir = PluginSpecHelper.tmp_path("lineinfile-validate-create-fail")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "new.conf")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "x",
        "create"   => "true",
        "mode"     => "0640",
        "validate" => "/bin/false %s",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("failed to validate: rc:1")
      File.exists?(path).must_equal(false)
      Dir.children(dir).must_equal([] of String)
    end

    # Live-verified against ansible-core 2.19.4: the validator only
    # runs on the actual write path - an already-present line with a
    # /bin/false validator still reports ok/changed: false.
    it "does not run the validator when nothing would change" do
      path = param_path("lineinfile-validate-nochange.txt")
      File.write(path, "already here\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "already here",
        "validate" => "/bin/false %s",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "fails with Ansible's exact message when validate lacks %s" do
      path = param_path("lineinfile-validate-no-percent-s.txt")
      File.write(path, "before\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"     => path,
        "line"     => "after",
        "validate" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("validate must contain %s: true")
      File.read(path).must_equal("before\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end

  describe "atomic write / unsafe_writes:" do
    # The write path is now a same-directory temp file + rename (Ansible's atomic_move), so an existing file's mode must survive
    # the edit.
    it "preserves the file's mode through the atomic rename" do
      path = param_path("lineinfile-atomic-mode.txt")
      File.write(path, "a\n")
      File.chmod(path, 0o600)

      result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "b"})

      result["changed"].as_bool.must_equal(true)
      (File.info(path).permissions.value & 0o777).must_equal(0o600)
      File.read(path).must_equal("a\nb\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Ansible's atomic_move resolves a symlink dest (os.path.realpath)
    # before renaming - a lineinfile task pointing at a symlink edits the
    # file it points at and the symlink survives (the previous in-place
    # File.write followed it too).
    it "follows a symlink dest and edits the target, keeping the link" do
      target = param_path("lineinfile-symlink-target.txt")
      link = param_path("lineinfile-symlink-link.txt")
      File.write(target, "target content\n")
      File.delete(link) if File.symlink?(link) || File.exists?(link)
      File.symlink(target, link)

      result = PluginSpecHelper.run("lineinfile", {"path" => link, "line" => "via symlink"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.symlink?(link).must_equal(true)
      File.read(target).must_equal("target content\nvia symlink\n")
    ensure
      File.delete(link) if link && (File.exists?(link) || File.symlink?(link))
      File.delete(target) if target && File.exists?(target)
    end

    it "accepts unsafe_writes and still writes when the rename succeeds" do
      path = param_path("lineinfile-unsafe-writes.txt")
      File.write(path, "a\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"          => path,
        "line"          => "b",
        "unsafe_writes" => "true",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("a\nb\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    # Issue #1171 (repleo.hosts): when the final rename of Ansible's
    # atomic_move cannot land - the round's EBUSY replacing a bind-mounted
    # /etc/hosts - real crashes the whole MODULE with "Unable to make ...
    # failed final rename from ..." instead of a softer local failure, and
    # krikri's old "Failed to move file to destination" wording diverged
    # from real on exactly that crash. This spec reproduces the same
    # ladder-and-crash shape without root or a bind mount, on the sticky
    # dir's other workaround errno: in a root-owned sticky directory (/tmp)
    # a rename over a dest NEITHER we NOR the directory owns fails EPERM,
    # so the whole ladder runs and its final rename fails the same way.
    # Preparing such a dest needs a foreign uid, which podman's --user
    # mapping provides without root (live-verified side by side with real
    # ansible 2.21.6 on the same dest: byte-identical modulo tmp names).
    it "crashes with real's failed-final-rename wording when the final rename cannot land (sticky-dir EPERM)" do
      skip "root owns every sticky dir, so root never sees this EPERM" if PluginSpecHelper.running_as_root?

      podman = Process.run("podman", ["--version"], output: Process::Redirect::Close, error: Process::Redirect::Close)
      skip "needs podman to prepare a foreign-owned dest in root-owned sticky /tmp" unless podman.success?

      name = "krikri-spec-foreign-#{Process.pid}-#{Random::Secure.hex(4)}"
      dest = File.join("/tmp", name)
      prepared = Process.run("podman",
        ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
         "sh", "-c", "echo stale > /hosttmp/#{name} && chmod 644 /hosttmp/#{name}"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
      skip "podman could not prepare the foreign dest" unless prepared.success? && File.exists?(dest)

      begin
        result = PluginSpecHelper.run("lineinfile", {
          "path" => dest,
          "line" => "krikri ladder test",
        })

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        # Real's crash chain, ": "-joined by the module crash wrapper: the
        # raise's own text (its trailing period stripped by the join) + the
        # final rename's OSError, whose repr carries both byte paths. The
        # echoed source keeps real's remote-tmp mkstemp shape and the stage
        # its .ansible_tmp + 8-random + basename shape.
        msg.starts_with?("Task failed: Module failed: Unable to make '").must_equal(true)
        msg.includes?("/.ansible/tmp/ansible-tmp-").must_equal(true)
        msg.includes?("into to '#{dest}', failed final rename from '/tmp/.ansible_tmp").must_equal(true)
        msg.includes?("[Errno 1] Operation not permitted: b'").must_equal(true)
        msg.includes?("-> b'#{dest}'").must_equal(true)
        # The failed ladder left dest untouched.
        File.read(dest).must_equal("stale\n")
      ensure
        # Neither we nor /tmp owns the file, so the sticky bit blocks our
        # own unlink - the foreign uid cleans up after itself.
        Process.run("podman",
          ["run", "--rm", "--user", "1000:1000", "-v", "/tmp:/hosttmp", "docker.io/library/alpine",
           "rm", "-f", "/hosttmp/#{name}"],
          output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
    end
  end

  describe "seuser:/serole:/setype:/selevel: (SELinux context)" do
    # Same convention as copy_param_coverage_spec.cr's own SELinux
    # spec: Ansible skips the whole chcon step when SELinux isn't
    # enabled on the target (set_context_if_different opens with `if
    # not self.selinux_enabled(): return changed`) - all four parts are
    # silently accepted and the task succeeds as a true no-op.
    it "does not fail the task when SELinux isn't enabled on the target (a true no-op, matching Ansible)" do
      path = param_path("lineinfile-selinux-noop.txt")
      File.write(path, "before\n")

      result = PluginSpecHelper.run("lineinfile", {
        "path"    => path,
        "line"    => "after",
        "seuser"  => "system_u",
        "serole"  => "object_r",
        "setype"  => "etc_t",
        "selevel" => "s0",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("before\nafter\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end

  describe "attributes:/attr: (chattr flags)" do
    # Mirrors copy_param_coverage_spec.cr's own attr: spec -
    # Ansible's set_attributes_if_different reports changed
    # unconditionally for '-'-prefixed requests
    # (ansible/ansible#33745).
    it "reports changed on every run for '-'-prefixed attributes, flag set or not" do
      # Skip on filesystems that reject chattr flag ops entirely
      # (rootless fuse-overlayfs containers) - Ansible fails the
      # task there identically, so this success-path pin can't hold.
      skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
      path = param_path("lineinfile-attr-clear.txt")
      File.write(path, "x\n")

      result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "attributes" => "-i"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)

      warm = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "attributes" => "-i"})
      falsey?(warm["failed"]?.try(&.as_bool)).must_equal(true)
      warm["changed"].as_bool.must_equal(true)
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end

  # lineinfile resolves owner:/group: through the shared
  # BasePlugin#resolve_owner_uid/resolve_group_gid resolvers (a different
  # code shape from copy/get_url's apply_file_attributes), so it gets its
  # own regression for the round900811 kilip.chezmoi empty-string bug: a
  # present-but-empty owner: must fail the task with Ansible's exact
  # basic.py:789 message (trailing space included), not be silently
  # skipped the way the old `return false unless user = find_by?` guard
  # skipped it. Omitting owner: entirely is unchanged - the existing
  # owner-less specs above pin that.
  it "fails with Ansible's exact message when owner: is an explicit empty string" do
    path = PluginSpecHelper.tmp_path("lineinfile-empty-owner.txt")
    File.write(path, "x\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "owner" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user ")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "fails with Ansible's exact message when group: is an explicit empty string" do
    path = PluginSpecHelper.tmp_path("lineinfile-empty-group.txt")
    File.write(path, "x\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "group" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group ")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  # The unit-level shape of the EXDEV bug (issue #129): the temp file
  # must be created next to the symlink's TARGET, not the symlink, so
  # an edit through a link into a different directory lands in the
  # target and leaves no temp behind in the link's directory. A real
  # cross-filesystem EXDEV (e.g. /tmp link -> /dev/shm target) needs
  # two filesystems and is verified live against a real host, not here.
  it "edits through a symlink into a different directory without touching the link" do
    link_dir = PluginSpecHelper.tmp_path("lineinfile-symlink", "links")
    target_dir = PluginSpecHelper.tmp_path("lineinfile-symlink", "targets")
    FileUtils.mkdir_p(link_dir)
    FileUtils.mkdir_p(target_dir)
    target = File.join(target_dir, "target.conf")
    link = File.join(link_dir, "link.conf")
    File.write(target, "a=1\n")
    File.symlink(target, link)

    result = PluginSpecHelper.run("lineinfile", {
      "path"  => link,
      "line"  => "nameserver 10.0.0.1",
      "state" => "present",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.symlink?(link).must_equal(true)
    File.read(target).must_include("a=1")
    File.read(target).must_include("nameserver 10.0.0.1")
    Dir.children(link_dir).reject { |entry| entry == "link.conf" }.must_equal([] of String)
  end
end

# End-to-end through the executor's templating wire, not just the plugin
# binary: the explicit-null case only exists after `{{ item }}` resolves
# to Python null and rides NONE_SENTINEL to the plugin.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("lineinfile-null", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "lineinfile plugin - explicit null line" do
  it "fails with 'line is required with state=present' when line is a whole-span expression resolving to null, and leaves the target file untouched (ansible-core sees Python None and rejects the task; issue #135)" do
    path = PluginSpecHelper.tmp_path("lineinfile-null-item.txt")
    File.delete(path) if File.exists?(path)

    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: null line
            ansible.builtin.lineinfile:
              path: #{path}
              line: "{{ item }}"
              create: true
            with_items: [null]
      YAML

    status.exit_code.wont_equal(0)
    output.must_include("line is required with state=present")
    output.wont_include("changed: [localhost]")
    File.exists?(path).must_equal(false)
  end

  it "still accepts a real empty-string line as a legitimate (empty) line" do
    path = PluginSpecHelper.tmp_path("lineinfile-empty-string.txt")
    File.delete(path) if File.exists?(path)

    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: empty string line
            ansible.builtin.lineinfile:
              path: #{path}
              line: ""
              create: true
      YAML

    status.exit_code.must_equal(0)
    output.must_include("changed: [localhost]")
    File.read(path).must_equal("\n")
  end

  it "fails the task like a module crash when regexp: is not a valid Python regex (real lineinfile.py compiles it with a bare re.compile no except clause catches - RedHatGov.director's `regexp: \"^{{ director_public_ip }}\"` with its list-typed default `director_public_ip: []` renders to \"^[]\" and crashed there while this engine silently matched nothing and reported changed)" do
    path = PluginSpecHelper.tmp_path("lineinfile-bad-regexp.txt")
    File.write(path, "existing\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "line"   => "x",
      "regexp" => "^[]",
      "state"  => "present",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unterminated character set at position 1")
    File.read(path).must_equal("existing\n")
  end

  it "crashes on a bad insertafter: anchor only for state=present (real absent() never compiles the anchor)" do
    path = PluginSpecHelper.tmp_path("lineinfile-bad-anchor.txt")
    File.write(path, "existing\n")

    absent = PluginSpecHelper.run("lineinfile", {
      "path"        => path,
      "line"        => "no such line",
      "insertafter" => "unmatched (",
      "state"       => "absent",
    })
    falsey?(absent["failed"]?.try(&.as_bool)).must_equal(true)

    present = PluginSpecHelper.run("lineinfile", {
      "path"        => path,
      "line"        => "y",
      "insertafter" => "unmatched (",
      "state"       => "present",
    })
    present["failed"].as_bool.must_equal(true)
    present["msg"].as_s.must_equal("Task failed: Module failed: missing ), unterminated subpattern at position 10")
  end

  # The absent() side of issue #869: real compiles the regexp there too,
  # right after its own file-not-present exit, so a bad pattern crashes
  # state=absent exactly like state=present.
  it "compiles the regexp in state=absent too, right after the file-not-present exit" do
    path = PluginSpecHelper.tmp_path("lineinfile-bad-regexp-absent.txt")
    File.write(path, "127.0.0.1 localhost\n")

    result = PluginSpecHelper.run("lineinfile", {
      "path"   => path,
      "regexp" => "^[]",
      "state"  => "absent",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unterminated character set at position 1")
    File.read(path).must_equal("127.0.0.1 localhost\n")
  end

  # Real lineinfile.py warns through module.warn() as soon as it has its
  # params, before the destination checks and the state branches, so an
  # empty `regexp:`/`search_string:` rides the result's own warnings list
  # (printed as a `[WARNING]:` line ahead of the task's result) and the
  # task's outcome is unchanged. Found on
  # RedHatOfficial.rhel9_cis_server_l1's PAM tasks, whose templated
  # `regexp:` comes out empty when its control-flag variable is unset.
  it "warns about an empty regexp: with ansible's own text" do
    path = PluginSpecHelper.tmp_path("lineinfile-empty-regexp.txt")
    File.write(path, "127.0.0.1 localhost\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "regexp" => ""})

    result["warnings"].as_a.map(&.as_s).must_equal([
      "The regular expression is an empty string, which will match every line in the file. " \
      "This may have unintended consequences, such as replacing the last line in the file rather than appending. " \
      "If this is desired, use '^' to match every line in the file and avoid this warning.",
    ])
  end

  it "warns about an empty search_string: too, even when the task then fails" do
    path = PluginSpecHelper.tmp_path("lineinfile-empty-search-string-missing.txt")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "search_string" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Destination #{path} does not exist !")
    result["warnings"].as_a.map(&.as_s).must_equal([
      "The search string is an empty string, which will match every line in the file. " \
      "This may have unintended consequences, such as replacing the last line in the file rather than appending.",
    ])
  end

  it "carries no warnings for a non-empty regexp:" do
    path = PluginSpecHelper.tmp_path("lineinfile-regexp-no-warning.txt")
    File.write(path, "127.0.0.1 localhost\n")

    result = PluginSpecHelper.run("lineinfile", {"path" => path, "line" => "x", "regexp" => "^x"})

    result["warnings"]?.must_be_nil
  end
end
