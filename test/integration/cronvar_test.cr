require "../minitest_helper"
require "system/user"

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

describe "cronvar plugin" do
  it "creates the cron_file and adds the variable" do
    path = tmp_path("cronvar-create.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "admin@example.com",
      "cron_file" => path,
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("MAILTO=admin@example.com")
  end

  it "resolves a relative cron_file: against /etc/cron.d, matching Ansible" do
    # Same proof shape as cron_spec's relative-path example. The
    # observable evidence of correct resolution depends on privilege:
    # unprivileged, a permission error at exactly the resolved path;
    # as root (CI's job container), the file is actually created there.
    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "root",
      "cron_file" => "krikri-playbook-spec-relative",
    })

    resolved = "/etc/cron.d/krikri-playbook-spec-relative"
    if File::Info.writable?("/etc/cron.d")
      # failed is a JSON::Any - normalize via as_bool, and use be_falsey:
      # a JSON::Any(false) is not == false for the matcher, and a SUCCESS
      # result omits the failed key entirely (nil) - the path that runs
      # on a root CI container where /etc/cron.d is writable.
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(resolved).must_include("MAILTO=root")
      File.delete(resolved)
    else
      result["failed"]?.try(&.as_bool).must_equal(true)
      result["msg"].as_s.must_include(resolved)
    end
  end

  it "is idempotent on a second run with the same parameters" do
    path = tmp_path("cronvar-idempotent.txt")
    File.delete(path) if File.exists?(path)
    params = {
      "name"      => "MAILTO",
      "value"     => "root",
      "cron_file" => path,
    }

    first = PluginSpecHelper.run("cronvar", params)
    first["changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("cronvar", params)
    second["changed"].as_bool.must_equal(false)
  end

  it "updates the value in place when it changes" do
    path = tmp_path("cronvar-update.txt")
    PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

    result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "ops@example.com", "cron_file" => path})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("MAILTO=ops@example.com")
    content.wont_include("MAILTO=root")
  end

  it "is a no-op on an assignment that already holds the value, even with spaces around the = (Ansible module only rewrites when the parsed value differs)" do
    path = tmp_path("cronvar-spaces.txt")
    File.write(path, "MAILTO = root\n")

    result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("MAILTO = root\n")
  end

  it "removes the variable when state=absent" do
    path = tmp_path("cronvar-remove.txt")
    File.write(path, "MAILTO=root\nSHELL=/bin/sh\n")

    result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "state" => "absent", "cron_file" => path})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.wont_include("MAILTO")
    content.must_include("SHELL=/bin/sh")
  end

  it "is a no-op removing a variable that isn't there" do
    path = tmp_path("cronvar-absent-noop.txt")
    File.write(path, "SHELL=/bin/sh\n")

    result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "state" => "absent", "cron_file" => path})

    result["changed"].as_bool.must_equal(false)
  end

  it "leaves crontab schedule lines in the file untouched" do
    path = tmp_path("cronvar-schedule.txt")
    File.write(path, "SHELL=/bin/sh\n#Ansible: nightly backup\n0 2 * * * /bin/backup\n")

    PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

    content = File.read(path)
    content.must_include("#Ansible: nightly backup")
    content.must_include("0 2 * * * /bin/backup")
    content.must_include("MAILTO=root")
  end

  it "returns the current variable list in vars" do
    path = tmp_path("cronvar-vars.txt")
    File.write(path, "SHELL=/bin/sh\n")

    result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

    result["vars"].as_a.map(&.as_s).must_equal(["MAILTO", "SHELL"])
  end

  it "supports insertafter positioning for a new variable" do
    path = tmp_path("cronvar-insertafter.txt")
    File.write(path, "SHELL=/bin/sh\nMAILTO=root\n")

    result = PluginSpecHelper.run("cronvar", {
      "name"        => "PATH",
      "value"       => "/usr/local/bin",
      "cron_file"   => path,
      "insertafter" => "SHELL",
    })

    result["changed"].as_bool.must_equal(true)
    lines = File.read(path).split("\n")
    lines.index("SHELL=/bin/sh").must_equal(0)
    lines.index("PATH=/usr/local/bin").must_equal(1)
  end

  # Real cronvar's AnsibleModule declares no supports_check_mode, so
  # basic.py's __init__ gate answers --check with a skip instead of ever
  # reaching the body (live-verified vs 2.21.6: registered skipped, msg,
  # failed, changed; the recap counts skipped). This plugin used to
  # compute the would-be result and report changed, which turned a
  # skipped task into an ok one.
  it "is skipped under check_mode, matching Ansible's own skip text" do
    path = tmp_path("cronvar-check-mode.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cronvar", {
      "name"                => "MAILTO",
      "value"               => "root",
      "cron_file"           => path,
      "_ansible_check_mode" => "true",
    })

    result["skipped"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("remote module (community.general.cronvar) does not support check mode")
    result.as_h.keys.must_equal(["skipped", "msg"])
    File.exists?(path).must_equal(false)
  end

  # The gate sits after argument-spec validation but before
  # CronVar.__init__'s parent-directory guard and main()'s missing-value
  # check, so under --check both of those lose to the skip
  # (live-verified vs 2.21.6).
  it "skips under check_mode before the cron_file parent-directory guard" do
    result = PluginSpecHelper.run("cronvar", {
      "name"                => "MAILTO",
      "value"               => "admin@example.com",
      "cron_file"           => "/krikri/definitely/not/here/vars",
      "_ansible_check_mode" => "true",
    })

    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("remote module (community.general.cronvar) does not support check mode")
  end

  it "still fails a bogus state under check_mode, since argument-spec validation runs first" do
    result = PluginSpecHelper.run("cronvar", {
      "name"                => "MAILTO",
      "state"               => "bogus",
      "cron_file"           => tmp_path("cronvar-check-mode-bad-state.txt"),
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: bogus")
  end

  # Real main() backs the crontab up with tempfile.mkstemp(prefix="cronvar")
  # - /tmp/cronvarXXXXXXXX, 0600 - NOT a timestamped sibling of the crontab
  # (that is cron.py's backup_local shape), and it writes the pre-change
  # rendering into it.
  it "backs the pre-change crontab up to Ansible's /tmp/cronvarXXXXXXXX path when backup=true" do
    path = tmp_path("cronvar-backup.txt")
    File.write(path, "MAILTO=root\n")

    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "ops@example.com",
      "cron_file" => path,
      "backup"    => "true",
    })

    result["changed"].as_bool.must_equal(true)
    backup_file = result["backup_file"].as_s
    # tempfile.mkstemp's own directory (TMPDIR when set), not the crontab's.
    backup_file.must_match(Regex.new("\\A#{Regex.escape(Dir.tempdir)}/cronvar[a-z0-9_]{8}\\z"))
    File.read(backup_file).must_equal("MAILTO=root\n")
    File.delete(backup_file)
    # Nothing was left beside the crontab.
    Dir.glob("#{path}*").must_equal([path])
  end

  it "backs up a cron_file that does not exist yet as an empty file (real writes the pre-change rendering)" do
    path = tmp_path("cronvar-backup-new.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "root",
      "cron_file" => path,
      "backup"    => "true",
    })

    backup_file = result["backup_file"].as_s
    backup_file.must_match(Regex.new("\\A#{Regex.escape(Dir.tempdir)}/cronvar[a-z0-9_]{8}\\z"))
    File.read(backup_file).must_equal("")
    File.delete(backup_file)
  end

  it "discards the backup of a run that changes nothing and reports no backup_file" do
    path = tmp_path("cronvar-backup-noop.txt")
    File.write(path, "MAILTO=root\n")

    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "root",
      "cron_file" => path,
      "backup"    => "true",
    })

    result["changed"].as_bool.must_equal(false)
    result["backup_file"]?.must_be_nil
  end

  it "fails with the Ansible module's message when value is missing for state=present" do
    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "cron_file" => tmp_path("cronvar-missing-value.txt"),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("You must specify 'value' to insert a new cron variable")
  end

  it "fails when insertbefore and insertafter are both given" do
    result = PluginSpecHelper.run("cronvar", {
      "name"         => "MAILTO",
      "value"        => "root",
      "cron_file"    => tmp_path("cronvar-mutually-exclusive.txt"),
      "insertafter"  => "SHELL",
      "insertbefore" => "SHELL",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("mutually exclusive")
  end

  # kpg32 seed 32: ansible-core 2.19.11 emits the arg_spec.py
  # wording verbatim, without the parentheses this plugin wrapped the
  # pair in.
  it "words the insertbefore/insertafter clash exactly like real arg_spec.py" do
    result = PluginSpecHelper.run("cronvar", {
      "name"         => "MAILTO",
      "value"        => "root",
      "cron_file"    => tmp_path("cronvar-mutually-exclusive.txt"),
      "insertafter"  => "SHELL",
      "insertbefore" => "SHELL",
    })

    result["msg"].as_s.must_equal("parameters are mutually exclusive: insertbefore|insertafter")
  end

  it "rejects a state outside the argument spec's choices" do
    result = PluginSpecHelper.run("cronvar", {
      "name"  => "MAILTO",
      "value" => "root",
      "state" => "present_x",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: present_x")
  end

  # Live-verified against ansible-core 2.19.11: arg_spec's
  # mutually_exclusive check runs before the per-parameter choices
  # check, which in turn runs before the module body's own
  # "You must specify 'value'" check.
  it "checks mutual exclusion before the state choices, like Ansible" do
    result = PluginSpecHelper.run("cronvar", {
      "name"         => "MAILTO",
      "state"        => "bogus",
      "insertafter"  => "SHELL",
      "insertbefore" => "PATH",
    })

    result["msg"].as_s.must_equal("parameters are mutually exclusive: insertbefore|insertafter")
  end

  # A `crontab` shim that reads an empty crontab and records the staged
  # file the install half is handed, so the live-crontab path can be
  # pinned without touching the suite host's real crontab.
  describe "user crontab install" do
    private def staged_install(params : Hash(String, String), tag : String) : {String, String}
      shim_dir = tmp_path("cronvar-install-bin-#{tag}")
      Dir.mkdir_p(shim_dir)
      staged_content = tmp_path("cronvar-installed-content-#{tag}")
      staged_path = tmp_path("cronvar-installed-path-#{tag}")
      shim = File.join(shim_dir, "crontab")
      File.write(shim, <<-SH)
        #!/bin/sh
        if [ "$1" = "-l" ]; then
          echo "no crontab for root" >&2
          exit 1
        fi
        printf '%s' "$1" > #{staged_path}
        cp "$1" #{staged_content}
        exit 0
      SH
      File.chmod(shim, 0o755)

      result = PluginSpecHelper.run("cronvar", params, env: {"PATH" => "#{shim_dir}:/usr/bin:/bin"})
      result["changed"].as_bool.must_equal(true)
      {File.read(staged_content), File.read(staged_path)}
    end

    # kpg cronvar chaos #22 (issue #1854): insertbefore naming a variable
    # the crontab does not hold drops the new line but still reinstalls
    # the crontab - real cronvar's own quirk. Real CronVar.write()
    # renders "" for that and stages it through
    # tempfile.mkstemp(prefix="crontab"), and `crontab` stamps that path
    # AND the wall clock into the crontab file's own
    # "# (/tmp/crontabXXXXXXXX installed on ...)" header - so the empty
    # body and the name's 20-character shape both end up on the host.
    it "installs an emptied crontab as an empty file at Ansible's /tmp/crontabXXXXXXXX path" do
      content, path = staged_install({
        "name"         => "efimnk",
        "value"        => "xyzzly",
        "state"        => "present",
        "insertbefore" => "cctyml",
      }, "emptied")

      content.must_equal("")
      path.must_match(%r{\A/tmp/crontab[a-z0-9_]{8}\z})
    end

    it "stages exactly the rendered crontab, with no added blank line" do
      content, _ = staged_install({"name" => "MAILTO", "value" => "admin@example.com"}, "rendered")

      content.must_equal("MAILTO=admin@example.com\n")
    end

    # kpg cronvar happy path (issue #2160): the installed crontab is the
    # installer's own 194-byte header (staged path + run moment) followed
    # by this variable line, so the oracle's identical `file ... 600 208`
    # line for both engines is exactly what this and the shape above pin -
    # only the header's stamp differs between two runs.
    it "stages a happy-path variable at Ansible's path, 14 bytes long" do
      content, path = staged_install({"name" => "ysjtdi", "value" => "bejgyy"}, "happy-path")

      content.must_equal("ysjtdi=bejgyy\n")
      content.bytesize.must_equal(14)
      path.must_match(%r{\A/tmp/crontab[a-z0-9_]{8}\z})
    end

    # CronVar.read() drops the installer's own header lines from `crontab
    # -l` before re-rendering, so copying them into the installed crontab
    # (which this plugin used to do) duplicated them on every run.
    it "drops crontab -l's installer header lines before reinstalling" do
      shim_dir = tmp_path("cronvar-header-bin")
      Dir.mkdir_p(shim_dir)
      spool = tmp_path("cronvar-header-spool")
      installed = tmp_path("cronvar-header-installed")
      File.write(spool, "# DO NOT EDIT THIS FILE - edit the master and reinstall.\n" \
                        "# (/tmp/crontabAbCdEfGh installed on sooner)\n" \
                        "# (cron version 3.0)\n" \
                        "*/5 * * * * /bin/true\n")
      shim = File.join(shim_dir, "crontab")
      File.write(shim, <<-SH)
        #!/bin/sh
        if [ "$1" = "-l" ]; then
          cat #{spool}
          exit 0
        fi
        cp "$1" #{installed}
        exit 0
      SH
      File.chmod(shim, 0o755)

      result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root"},
        env: {"PATH" => "#{shim_dir}:/usr/bin:/bin"})

      result["changed"].as_bool.must_equal(true)
      File.read(installed).must_equal("MAILTO=root\n*/5 * * * * /bin/true\n")
    end

    # CronVar.read() tolerates only 0 and 1 from `crontab -l`; anything
    # else raises, and the uncaught exception is the module's crash. This
    # plugin used to treat every nonzero status as "no crontab yet".
    it "fails with Ansible's 'Unable to read crontab' when crontab -l exits above 1" do
      shim_dir = tmp_path("cronvar-readfail-bin")
      Dir.mkdir_p(shim_dir)
      shim = File.join(shim_dir, "crontab")
      File.write(shim, <<-SH)
        #!/bin/sh
        echo "crontab: cannot read" >&2
        exit 2
      SH
      File.chmod(shim, 0o755)

      result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root"},
        env: {"PATH" => "#{shim_dir}:/usr/bin:/bin"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: Unable to read crontab")
    end

    # Real's _read_user_execute/_write_execute pass -u only when the named
    # user differs from the account the module runs as; crontab(1) refuses
    # -u to an unprivileged caller even for its own name, so passing it
    # anyway failed every user crontab task that named `user:` explicitly.
    it "does not pass -u for the account the module itself runs as" do
      shim_dir = tmp_path("cronvar-selfuser-bin")
      Dir.mkdir_p(shim_dir)
      argv_log = tmp_path("cronvar-selfuser-argv")
      File.write(argv_log, "")
      shim = File.join(shim_dir, "crontab")
      File.write(shim, <<-SH)
        #!/bin/sh
        echo "$*" >> #{argv_log}
        if [ "$1" = "-l" ]; then
          exit 1
        fi
        exit 0
      SH
      File.chmod(shim, 0o755)

      self_name = System::User.find_by?(id: LibC.getuid.to_s).not_nil!.username
      PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "user" => self_name},
        env: {"PATH" => "#{shim_dir}:/usr/bin:/bin"})

      File.read_lines(argv_log).any?(&.starts_with?("-u")).must_equal(false)
    end
  end

  # Real community.general cronvar's result shape (live-verified against
  # ansible-core 2.19.11): changed + vars (the full current var-name
  # list), plus cron_file/backup_file only when they apply - a backup
  # key is present ONLY when a backup was actually retained.
  describe "result shape (Ansible's field set)" do
    it "carries vars as the full current var-name list after the change" do
      path = tmp_path("cronvar-shape.txt")
      File.delete(path) if File.exists?(path)

      PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})
      result = PluginSpecHelper.run("cronvar", {"name" => "SHELL", "value" => "/bin/sh", "cron_file" => path})

      result["vars"].as_a.map(&.as_s).must_equal(["SHELL", "MAILTO"])
      result["changed"].as_bool.must_equal(true)
    end

    it "omits backup_file when no backup was made" do
      path = tmp_path("cronvar-no-backup.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

      result["backup_file"]?.must_be_nil
    end

    # Live-verified against 2.21.6: cronvar's exit_json passes only
    # vars/changed (plus cron_file/backup_file when they apply) - no msg,
    # no echo of `name` - and cron_file is the PARAMETER string, so a
    # relative cron_file stays relative.
    it "carries only vars, changed and cron_file on success (no msg, no echoed name)" do
      path = tmp_path("cronvar-keys.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "root", "cron_file" => path})

      result.as_h.keys.must_equal(["vars", "changed", "cron_file"])
    end

    # CronVar.read() builds its lines with str.splitlines() and render()
    # only APPENDS a missing final newline, so a rewrite preserves the
    # file's own trailing blank lines and normalizes CRLF to LF. This
    # plugin stripped every trailing newline and split on \n only, which
    # left different bytes on disk for the same crontab.
    it "preserves the crontab's own trailing blank lines when it rewrites it" do
      path = tmp_path("cronvar-blanklines.txt")
      File.write(path, "MAILTO=root\n\n\n")

      PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "changed", "cron_file" => path})

      File.read(path).must_equal("MAILTO=changed\n\n")
    end

    it "rewrites CRLF line endings as LF, like re-rendering every line" do
      path = tmp_path("cronvar-crlf.txt")
      File.write(path, "MAILTO=root\r\nSHELL=/bin/sh\r\n")

      PluginSpecHelper.run("cronvar", {"name" => "MAILTO", "value" => "changed", "cron_file" => path})

      File.read(path).must_equal("MAILTO=changed\nSHELL=/bin/sh\n")
    end
  end

  # CronVar.__init__ resolves the crontab binary with
  # get_bin_path(required=True) even when cron_file is set, and that runs
  # before the parent-directory and missing-value checks.
  it "fails like Ansible when crontab is not on PATH, even with cron_file" do
    path = tmp_path("cronvar-no-crontab.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cronvar", {
      "name"      => "MAILTO",
      "value"     => "root",
      "cron_file" => path,
    }, env: {"PATH" => "/krikri-no-such-dir"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "crontab" in paths: /krikri-no-such-dir)).must_equal(true)
    File.exists?(path).must_equal(false)
  end
end
