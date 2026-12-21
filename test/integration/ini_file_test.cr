require "../minitest_helper"

describe "ini_file plugin" do
  it "creates a new file with a section and option" do
    path = PluginSpecHelper.tmp_path("ini_file-create")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(true)
    # Ansible's own ini_file module force-seeds a single leading
    # blank line whenever the starting file is empty/nonexistent (`if not
    # ini_lines: ini_lines.append("\n")`) before any section/option
    # insertion - a brand-new config always gets exactly one blank line
    # before its first "[section]" header. Found benchmarking
    # robertdebock.python_pip's own fresh /etc/pip.conf write.
    File.read(path).must_equal("\n[mysqld]\nport = 3306\n")
  end

  it "appends a new section header directly after existing content, with no blank-line separator" do
    # Real do_ini appends "[section]" straight onto the lines list; the
    # only blank line real ever produces is the empty-file seed. Adding
    # another separator here put a spurious blank line between the
    # previous section's last option and every appended header (caught
    # by the podman-diff harness's byte-for-byte `cat` of the file).
    path = PluginSpecHelper.tmp_path("ini_file-append-section")
    File.write(path, "[alpha]\nkey1 = one\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "beta", "option" => "opt", "value" => "x"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("[alpha]\nkey1 = one\n[beta]\nopt = x\n")
  end

  it "uncomments and replaces an existing commented-out option line in place, matching Ansible's modify_inactive_option default" do
    path = PluginSpecHelper.tmp_path("ini_file-uncomment-option")
    File.write(path, "[Journal]\n#Storage=auto\n#LineMax=48K\n#ReadKMsg=yes\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Journal", "option" => "LineMax", "value" => "48k"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("[Journal]\n#Storage=auto\nLineMax = 48k\n#ReadKMsg=yes\n")
  end

  it "adds an option to an existing section without disturbing others" do
    path = PluginSpecHelper.tmp_path("ini_file-add-option")
    File.write(path, "[mysqld]\nbind-address = 127.0.0.1\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("bind-address = 127.0.0.1")
    content.must_include("port = 3306")
  end

  it "updates an existing option's value" do
    path = PluginSpecHelper.tmp_path("ini_file-update")
    File.write(path, "[mysqld]\nport = 3305\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("[mysqld]\nport = 3306\n")
  end

  it "is idempotent when the value is already set" do
    path = PluginSpecHelper.tmp_path("ini_file-idempotent")
    File.write(path, "[mysqld]\nport = 3306\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(false)
  end

  it "creates a missing section when create is not disabled" do
    path = PluginSpecHelper.tmp_path("ini_file-new-section")
    File.write(path, "[client]\nport = 3306\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("[client]")
    content.must_include("[mysqld]")
  end

  it "does not remove a commented-out option line with state=absent, matching Ansible's match_active_opt" do
    path = PluginSpecHelper.tmp_path("ini_file-absent-commented")
    File.write(path, "[Journal]\n#Storage=auto\n#Compress=yes\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Journal", "option" => "Storage", "state" => "absent"})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("[Journal]\n#Storage=auto\n#Compress=yes\n")
  end

  it "removes an option when state=absent" do
    path = PluginSpecHelper.tmp_path("ini_file-remove-option")
    File.write(path, "[mysqld]\nport = 3306\nbind-address = 127.0.0.1\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "state" => "absent"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.wont_include("port")
    content.must_include("bind-address = 127.0.0.1")
  end

  it "removes an entire section when state=absent with no option" do
    path = PluginSpecHelper.tmp_path("ini_file-remove-section")
    File.write(path, "[mysqld]\nport = 3306\n[client]\nport = 3306\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "state" => "absent"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.wont_include("[mysqld]")
    content.must_include("[client]")
  end

  it "collapses duplicate options to one when exclusive (the default)" do
    path = PluginSpecHelper.tmp_path("ini_file-exclusive")
    File.write(path, "[mysqld]\nport = 3305\nport = 3307\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("[mysqld]\nport = 3306\n")
  end

  # `values:` arrives JSON-encoded (parse_module_params encodes the list
  # for ini_file the way it already does for assert.that/mysql_query
  # argv), so the specs pass the same wire string the parser produces.
  it "inserts every values: list entry in order, including an empty string as a real value" do
    # round900703 RedHatOfficial.rhel9_cui's ExecStart task, verified
    # byte-for-byte against real community.general.ini_file 12.5.0
    # (ansible-core 2.19.11): with allow_no_value at its false default
    # the empty string is a REAL value producing a bare `ExecStart = `
    # line, and both entries land in original list order.
    path = PluginSpecHelper.tmp_path("ini_file-values-list")
    File.write(path, "[Service]\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Service", "option" => "ExecStart",
                                               "values" => %(["", "-/usr/lib/systemd/systemd-sulogin-shell rescue"])})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("option added")
    File.read(path).must_equal("[Service]\nExecStart = \nExecStart = -/usr/lib/systemd/systemd-sulogin-shell rescue\n")
  end

  it "is idempotent when every values: list entry is already present" do
    path = PluginSpecHelper.tmp_path("ini_file-values-idempotent")
    File.write(path, "[Service]\nExecStart = \nExecStart = -/usr/lib/systemd/systemd-sulogin-shell rescue\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Service", "option" => "ExecStart",
                                               "values" => %(["", "-/usr/lib/systemd/systemd-sulogin-shell rescue"])})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("[Service]\nExecStart = \nExecStart = -/usr/lib/systemd/systemd-sulogin-shell rescue\n")
  end

  it "claims existing correctly-valued lines, overwrites a stale line in place, and inserts the rest before trailing blank lines (real do_ini's exclusive algorithm)" do
    # Verified byte-for-byte against real community.general.ini_file
    # 12.5.0: the stale `ExecStart=foo` line absorbs the first unplaced
    # value in place, and the remaining value is inserted after the
    # section's last non-blank/non-comment line - NOT after the blank
    # line that separates the section from the next header.
    path = PluginSpecHelper.tmp_path("ini_file-values-stale")
    File.write(path, "[Service]\nExecStart=foo\nType=oneshot\n\n[Other]\nx=1\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Service", "option" => "ExecStart",
                                               "values" => %(["", "-/usr/lib/systemd/systemd-sulogin-shell rescue"])})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("[Service]\nExecStart = \nType=oneshot\nExecStart = -/usr/lib/systemd/systemd-sulogin-shell rescue\n\n[Other]\nx=1\n")
  end

  it "fails with Ansible's mutual-exclusion error when value and values are both given" do
    path = PluginSpecHelper.tmp_path("ini_file-values-exclusive-params")
    File.write(path, "[Service]\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Service", "option" => "ExecStart",
                                               "value" => "x", "values" => %(["y"])})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: value|values")
    File.read(path).must_equal("[Service]\n")
  end

  it "supports no_extra_spaces" do
    path = PluginSpecHelper.tmp_path("ini_file-no-extra-spaces")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306", "no_extra_spaces" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("\n[mysqld]\nport=3306\n")
  end

  it "does not write to disk in check mode" do
    path = PluginSpecHelper.tmp_path("ini_file-check-mode")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
  end

  it "fails with a clear message when path is missing" do
    result = PluginSpecHelper.run("ini_file", {"section" => "mysqld", "option" => "port", "value" => "3306"})

    result["failed"].as_bool.must_equal(true)
  end

  # Corrected against real community.general.ini_file 12.5.0 (kpg32
  # seed 32): `create` gates the FILE only, never a section header -
  # do_ini appends a missing `[section]` and its option regardless, so
  # this used-to-fail case is a plain "section and option added" in
  # real. The replacement spec for the still-real failure (a missing
  # FILE) lives in the "create:false against a missing section" block
  # at the end of this file.
  it "appends a missing section under create: false, as Ansible's do_ini does" do
    path = PluginSpecHelper.tmp_path("ini_file-no-create")
    File.write(path, "[client]\nport = 3306\n")

    result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "mysqld", "option" => "port", "value" => "3306", "create" => "false"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("section and option added")
    File.read(path).must_equal("[client]\nport = 3306\n[mysqld]\nport = 3306\n")
  end

  # Real community.general ini_file's per-branch msg strings and
  # always-present diff dict (live-verified against ansible-core
  # 2.19.11: "section and option added" / "option added" / "option
  # changed" / "section removed" / "OK", and a diff dict keyed with
  # "<path> (content)" headers whose before/after content is only
  # filled in --diff mode).
  describe "msg and diff shape (Ansible's field set)" do
    it "says 'section and option added' when both are newly created" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-new")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "timeout", "value" => "30"})

      result["msg"].as_s.must_equal("section and option added")
    end

    it "says 'option added' when the option is new in an existing section" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-added")
      File.write(path, "[core]\nold = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "added", "value" => "2"})

      result["msg"].as_s.must_equal("option added")
    end

    it "says 'option changed' when an existing option is rewritten" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-changed")
      File.write(path, "[core]\nold = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "old", "value" => "2"})

      result["msg"].as_s.must_equal("option changed")
    end

    it "says 'option changed' for a state=absent removal" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-removed")
      File.write(path, "[core]\nold = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "old", "state" => "absent"})

      result["msg"].as_s.must_equal("option changed")
    end

    it "says 'section removed' when state=absent drops the whole section" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-section-removed")
      File.write(path, "[core]\nold = 1\n[extra]\nmore = 2\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "extra", "state" => "absent"})

      result["msg"].as_s.must_equal("section removed")
    end

    it "says 'OK' when nothing changed" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-ok")
      File.write(path, "[core]\nold = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "old", "value" => "1"})

      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("OK")
    end

    it "always carries a diff dict with '<path> (content)' headers, empty content outside --diff" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-diff")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "timeout", "value" => "30"})

      diff = result["diff"].as_h
      diff["before_header"].as_s.must_equal("#{path} (content)")
      diff["after_header"].as_s.must_equal("#{path} (content)")
      diff["before"].as_s.must_be_empty
      diff["after"].as_s.must_be_empty
    end

    it "omits backup_file when no backup was made" do
      path = PluginSpecHelper.tmp_path("ini_file-msg-no-backup")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "core", "option" => "timeout", "value" => "30"})

      result["backup_file"]?.must_be_nil
    end
  end

  # Real community.general.ini_file 12.5.0 main()'s own guard (captured
  # live against ansible-core 2.19.11): `if state == 'present' and not
  # allow_no_value and value is None and not values` - no option
  # requirement, an explicitly empty values list fails identically, and
  # the old "Value must be set when state=present and option is defined"
  # wording is gone.
  describe "value-required guard (real wording)" do
    it "fails with Ansible's exact message when no value/values is given" do
      path = PluginSpecHelper.tmp_path("ini_file-value-required")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Parameter 'value(s)' must be defined if state=present and allow_no_value=False.")
      File.exists?(path).must_equal(false)
    end

    it "fails identically without an option at all" do
      path = PluginSpecHelper.tmp_path("ini_file-value-required-no-option")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Parameter 'value(s)' must be defined if state=present and allow_no_value=False.")
    end

    it "fails identically for an explicitly empty values list" do
      path = PluginSpecHelper.tmp_path("ini_file-value-required-empty-list")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "option" => "opt", "values" => "[]"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Parameter 'value(s)' must be defined if state=present and allow_no_value=False.")
    end

    it "does not fail for state=absent" do
      path = PluginSpecHelper.tmp_path("ini_file-absent-no-value")
      File.write(path, "[sec]\nopt = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "state" => "absent"})

      result["msg"].as_s.must_equal("option changed")
    end
  end

  # allow_no_value=True with no values: real do_ini rewrites the FIRST
  # matching line (match_opt matches bare `option` lines too) to a bare
  # `option` line, or inserts one at the end of the section when absent -
  # captured live against ansible-core 2.19.11 ("changed" on a fresh
  # file and on `opt1 = x`, ok on a re-run and on an existing bare line).
  describe "allow_no_value with no values" do
    it "creates a bare option line in a fresh file" do
      path = PluginSpecHelper.tmp_path("ini_file-anv-fresh")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "option" => "opt1", "allow_no_value" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option added")
      # Byte-identical to Ansible 2.19.11 (xxd-verified): the option line,
      # then the seed blank line's own newline as trailing content.
      File.read(path).must_equal("opt1\n\n")
    end

    it "is idempotent on an existing bare option line" do
      path = PluginSpecHelper.tmp_path("ini_file-anv-idempotent")
      File.write(path, "opt1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "option" => "opt1", "allow_no_value" => "true"})

      result["changed"].as_bool.must_equal(false)
      File.read(path).must_equal("opt1\n")
    end

    it "rewrites an existing valued option line to a bare line" do
      path = PluginSpecHelper.tmp_path("ini_file-anv-rewrite")
      File.write(path, "opt1 = x\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "option" => "opt1", "allow_no_value" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("opt1\n")
    end
  end

  # kpg32 seed 32. Real ini_file's `create` gates the FILE only - it
  # never guards a section header, and do_ini appends a missing
  # `[section]` (with its option) either way, reporting "section and
  # option added". krikri used to fail the task with an invented
  # "Section [x] does not exist" message instead, so a create=false
  # task aimed at a not-yet-existing section hard-failed where real
  # succeeded.
  describe "create:false against a missing section (real behavior)" do
    it "appends the section and its option rather than failing" do
      path = PluginSpecHelper.tmp_path("ini_file-create-false-missing-section")
      File.write(path, "key = value\nkpg setting = on\n")

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "kpg setting",
        "value" => "one", "create" => "false",
      })

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("section and option added")
      File.read(path).must_equal("key = value\nkpg setting = on\n[main]\nkpg setting = one\n")
    end

    it "still fails with Ansible's message when the FILE itself is missing" do
      path = PluginSpecHelper.tmp_path("ini_file-create-false-missing-file")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "kpg setting",
        "value" => "one", "create" => "false",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination #{path} does not exist!")
    end
  end

  # Real main()'s tail: `if not module.check_mode and os.path.exists(path):
  # changed = module.set_fs_attributes_if_different(file_args, changed)`.
  # It runs even when the content itself did not change, so a drifted
  # mode: IS a change - krikri used to tie apply_mode to the content
  # write, so a mode-only task on already-correct content reported
  # changed=false and left the mode alone.
  describe "file attributes on an otherwise-unchanged task" do
    it "applies mode: and reports the change even with no content change" do
      path = PluginSpecHelper.tmp_path("ini_file-mode-only")
      File.write(path, "[main]\nkey = value\n")
      File.chmod(path, 0o644)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "key",
        "value" => "value", "mode" => "0755",
      })

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("[main]\nkey = value\n")
      (File.info(path).permissions.value & 0o7777).must_equal(0o755)
    end

    it "reports no change when the mode already matches" do
      path = PluginSpecHelper.tmp_path("ini_file-mode-converged")
      File.write(path, "[main]\nkey = value\n")
      File.chmod(path, 0o644)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "key",
        "value" => "value", "mode" => "0644",
      })

      result["changed"].as_bool.must_equal(false)
      (File.info(path).permissions.value & 0o7777).must_equal(0o644)
    end

    # Real basic.py's set_owner_if_different/set_group_if_different only
    # flip `changed` when the uid/gid actually differs - a converged
    # owner:/group: is a no-op. krikri's file-attrs helper used to set
    # changed=true whenever owner:/group: was present at all, so a warm
    # (idempotent) second run of a task with owner:/group:/mode: re-saw
    # the file as changed where real reports ok (0ta2.php_role round
    # 1600015: `Create 99-php.ini.` warm py changed=1 vs krikri 2).
    it "reports no change when owner/group already match" do
      path = PluginSpecHelper.tmp_path("ini_file-owner-converged")
      File.write(path, "[main]\nkey = value\n")
      info = File.info(path)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "key",
        "value" => "value", "owner" => info.owner_id.to_s,
        "group" => info.group_id.to_s, "mode" => "0644",
      })

      result["changed"].as_bool.must_equal(false)
      File.info(path).owner_id.must_equal(info.owner_id)
    end

    it "reports no change with only a converged owner:" do
      path = PluginSpecHelper.tmp_path("ini_file-owner-only-converged")
      File.write(path, "[main]\nkey = value\n")
      info = File.info(path)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "key",
        "value" => "value", "owner" => info.owner_id.to_s,
      })

      result["changed"].as_bool.must_equal(false)
    end

    it "reports no change with only a converged group:" do
      path = PluginSpecHelper.tmp_path("ini_file-group-only-converged")
      File.write(path, "[main]\nkey = value\n")
      info = File.info(path)

      result = PluginSpecHelper.run("ini_file", {
        "path" => path, "section" => "main", "option" => "key",
        "value" => "value", "group" => info.group_id.to_s,
      })

      result["changed"].as_bool.must_equal(false)
    end
  end

  # Audit regressions from the full byte-for-byte comparison against
  # community.general 12.5.0's ini_file.py (issues #3132, #3133, #3134).
  describe "ini_file 12.5.0 full-audit regressions" do
    it "matches and removes a bare commented option line through the exclusive cleanup pass (#3132)" do
      path = PluginSpecHelper.tmp_path("ini_file-bare-commented")
      File.write(path, "[sec]\n; error_reporting\nerror_reporting = E_ALL\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "error_reporting", "value" => "E_ALL"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[sec]\nerror_reporting = E_ALL\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "rewrites a bare active option line in place (#3132)" do
      path = PluginSpecHelper.tmp_path("ini_file-bare-active")
      File.write(path, "[sec]\nopt\nother = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "x"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[sec]\nopt = x\nother = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "removes a bare active option line with state=absent (#3132)" do
      path = PluginSpecHelper.tmp_path("ini_file-bare-absent")
      File.write(path, "[sec]\nopt\nother = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "state" => "absent"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[sec]\nother = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "reports changed and appends the missing final newline when nothing else changes (#3133)" do
      path = PluginSpecHelper.tmp_path("ini_file-eof-newline")
      File.write(path, "[sec]\nopt = 1")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("OK")
      File.read(path).must_equal("[sec]\nopt = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "reports changed for an absent no-op that only adds the final newline (#3133)" do
      path = PluginSpecHelper.tmp_path("ini_file-eof-absent")
      File.write(path, "[sec]\nopt = 1")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "nothere", "state" => "absent"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("OK")
      File.read(path).must_equal("[sec]\nopt = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "reports changed for a newline-only fix in check mode without writing (#3133)" do
      path = PluginSpecHelper.tmp_path("ini_file-eof-check")
      File.write(path, "[sec]\nopt = 1")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "_ansible_check_mode" => "true"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("[sec]\nopt = 1")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "keeps the old line and appends the new one with exclusive=false" do
      path = PluginSpecHelper.tmp_path("ini_file-non-exclusive")
      File.write(path, "[sec]\nopt = old\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "new", "exclusive" => "false"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option added")
      File.read(path).must_equal("[sec]\nopt = old\nopt = new\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "removes only matching active values with absent exclusive=false" do
      path = PluginSpecHelper.tmp_path("ini_file-absent-non-exclusive")
      File.write(path, "[sec]\nopt = keep\nopt = drop\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "keep", "state" => "absent", "exclusive" => "false"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[sec]\nopt = drop\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "removes nothing with absent exclusive=false and no values" do
      path = PluginSpecHelper.tmp_path("ini_file-absent-non-exclusive-noval")
      File.write(path, "[sec]\nopt = 1\nopt = 2\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "state" => "absent", "exclusive" => "false"})

      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("OK")
      File.read(path).must_equal("[sec]\nopt = 1\nopt = 2\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "allow_no_value skips exclusive cleanup and rewrites a following match to bare" do
      path = PluginSpecHelper.tmp_path("ini_file-anv-second")
      File.write(path, "[sec]\nopt = a\nopt = b\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "a", "allow_no_value" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[sec]\nopt = a\nopt\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "ignore_spaces keeps an active line's existing spacing and reports ok" do
      path = PluginSpecHelper.tmp_path("ini_file-ignore-spaces")
      File.write(path, "[sec]\nopt=1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "ignore_spaces" => "true"})

      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("OK")
      File.read(path).must_equal("[sec]\nopt=1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "ignore_spaces with no_extra_spaces keeps existing spaces around =" do
      path = PluginSpecHelper.tmp_path("ini_file-ignore-spaces2")
      File.write(path, "[sec]\nopt = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "no_extra_spaces" => "true", "ignore_spaces" => "true"})

      result["changed"].as_bool.must_equal(false)
      File.read(path).must_equal("[sec]\nopt = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "modify_inactive_option=false ignores commented option lines" do
      path = PluginSpecHelper.tmp_path("ini_file-inactive-false")
      File.write(path, "[sec]\n#opt=old\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "modify_inactive_option" => "false"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option added")
      File.read(path).must_equal("[sec]\nopt = 1\n#opt=old\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "selects the matching duplicate section with section_has_values" do
      path = PluginSpecHelper.tmp_path("ini_file-shv-select")
      File.write(path, "[Peer]\nAllowedIps = 10.0.0.1\nPublicKey = oldkey\n[Peer]\nAllowedIps = 10.0.0.2\nPublicKey = oldkey2\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Peer",
                                                 "section_has_values" => %([{"option":"AllowedIps","value":"10.0.0.2"}]),
                                                 "option" => "PublicKey", "value" => "newkey"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option changed")
      File.read(path).must_equal("[Peer]\nAllowedIps = 10.0.0.1\nPublicKey = oldkey\n[Peer]\nAllowedIps = 10.0.0.2\nPublicKey = newkey\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "adds section_has_values conditions on a newly appended section" do
      path = PluginSpecHelper.tmp_path("ini_file-shv-new")
      File.write(path, "key = val\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Peer",
                                                 "section_has_values" => %([{"option":"AllowedIps","value":"10.0.0.3"},{"option":"PersistentKeepalive"}]),
                                                 "option" => "PublicKey", "value" => "newkey", "allow_no_value" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("section and option added")
      File.read(path).must_equal("key = val\n[Peer]\nAllowedIps = 10.0.0.3\nPersistentKeepalive\nPublicKey = newkey\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "removes the matching duplicate section with section_has_values absent" do
      path = PluginSpecHelper.tmp_path("ini_file-shv-absent")
      File.write(path, "[Peer]\nAllowedIps = 10.0.0.1\n[Peer]\nAllowedIps = 10.0.0.2\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "Peer",
                                                 "section_has_values" => %([{"option":"AllowedIps","value":"10.0.0.2"}]), "state" => "absent"})

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("section removed")
      File.read(path).must_equal("[Peer]\nAllowedIps = 10.0.0.1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "discards a UTF-8 BOM when rewriting" do
      path = PluginSpecHelper.tmp_path("ini_file-bom")
      File.write(path, "\u{FEFF}[sec]\nopt = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "newopt", "value" => "x"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("[sec]\nopt = 1\nnewopt = x\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "normalizes CRLF input to LF when rewriting" do
      path = PluginSpecHelper.tmp_path("ini_file-crlf")
      File.write(path, "[sec]\r\nopt = 1\r\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "2"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("[sec]\nopt = 2\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "treats an empty section string as sectionless" do
      path = PluginSpecHelper.tmp_path("ini_file-empty-section")
      File.write(path, "[main]\nkey = val\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "", "option" => "opt", "value" => "1"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("opt = 1\n[main]\nkey = val\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "matches section headers with inner whitespace but not leading whitespace" do
      path = PluginSpecHelper.tmp_path("ini_file-header-inner")
      File.write(path, "[ sec ]\nother = 1\n")
      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1"})
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("option added")
      File.read(path).must_equal("[ sec ]\nother = 1\nopt = 1\n")
      File.delete(path)

      File.write(path, "  [sec]\nother = 1\n")
      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1"})
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("section and option added")
      File.read(path).must_equal("  [sec]\nother = 1\n[sec]\nopt = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "resolves the dest alias over path and warns when both are set" do
      path = PluginSpecHelper.tmp_path("ini_file-alias-path")
      dest = PluginSpecHelper.tmp_path("ini_file-alias-dest")
      File.write(path, "[sec]\nopt = 0\n")
      File.write(dest, "[sec]\nopt = 0\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "dest" => dest, "section" => "sec", "option" => "opt", "value" => "1"})

      result["changed"].as_bool.must_equal(true)
      result["warnings"].as_a.map(&.as_s).must_equal(["Both option path and its alias dest are set."])
      result["path"].as_s.must_equal(dest)
      File.read(dest).must_equal("[sec]\nopt = 1\n")
      File.read(path).must_equal("[sec]\nopt = 0\n")
    ensure
      File.delete(path) if path && File.exists?(path)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "includes rc 257 when create=false against a missing file" do
      path = PluginSpecHelper.tmp_path("ini_file-missing-create-false")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "create" => "false"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination #{path} does not exist!")
      result["rc"].as_i64.must_equal(257_i64)
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "reproduces real's NoneType crash for a null option on the exclusive path" do
      path = PluginSpecHelper.tmp_path("ini_file-null-option")
      File.write(path, "[sec]\na = 1\n")

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "value" => "1"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: decoding to str: need a bytes-like object, NoneType found")
      File.read(path).must_equal("[sec]\na = 1\n")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "replaces a symlink with a regular file when follow is false and updates the target when true" do
      dir = PluginSpecHelper.tmp_path("ini_file-symlink")
      Dir.mkdir_p(dir) unless Dir.exists?(dir)
      link = File.join(dir, "link.ini")
      target = File.join(dir, "target.ini")
      File.write(target, "[sec]\nopt = 1\n")
      File.symlink(target, link)

      result = PluginSpecHelper.run("ini_file", {"path" => link, "section" => "sec", "option" => "opt", "value" => "2"})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(false)
      File.read(link).must_equal("[sec]\nopt = 2\n")
      File.read(target).must_equal("[sec]\nopt = 1\n")
      File.delete(link)

      File.symlink(target, link)
      result = PluginSpecHelper.run("ini_file", {"path" => link, "section" => "sec", "option" => "opt", "value" => "3", "follow" => "true"})

      result["changed"].as_bool.must_equal(true)
      File.symlink?(link).must_equal(true)
      File.read(target).must_equal("[sec]\nopt = 3\n")
    ensure
      File.delete(link) if link && File.symlink?(link)
      File.delete(link) if link && File.exists?(link)
      File.delete(target) if target && File.exists?(target)
    end

    it "reports an empty backup_file when creating a new file with backup" do
      path = PluginSpecHelper.tmp_path("ini_file-backup-new")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1", "backup" => "true"})

      result["changed"].as_bool.must_equal(true)
      result["backup_file"].as_s.must_equal("")
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "creates a new file with 0666 & ~umask" do
      path = PluginSpecHelper.tmp_path("ini_file-umask")
      File.delete(path) if File.exists?(path)

      PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "1"}, umask: 0o022)

      (File.info(path).permissions.value & 0o777).must_equal(0o644)
    ensure
      File.delete(path) if path && File.exists?(path)
    end

    it "fails invalid UTF-8 input with Python's codec error" do
      path = PluginSpecHelper.tmp_path("ini_file-invalid-utf8")
      File.open(path, "wb") do |file|
        file.write("[sec]\nopt = ".to_slice)
        file.write(Bytes[0xFF_u8])
        file.write("\n".to_slice)
      end

      result = PluginSpecHelper.run("ini_file", {"path" => path, "section" => "sec", "option" => "opt", "value" => "2"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'utf-8' codec can't decode byte 0xff in position 12: invalid start byte")
    ensure
      File.delete(path) if path && File.exists?(path)
    end
  end
end
