require "../minitest_helper"
require "file_utils"

# The classic suite pre-created a shared spec/tmp/pam_limits dir in
# before_suite; every test now gets its own tmp_path subtree.
private def dest_path(name : String = "limits.d") : String
  PluginSpecHelper.tmp_path(name)
end

describe "pam_limits plugin" do
  it "appends an entry to a new file" do
    dest = dest_path("new.conf")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "core", "value" => "0",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_include("*\thard\tcore\t0")
  end

  it "is idempotent on an exact rerun" do
    dest = dest_path("idem.conf")
    params = {"dest" => dest, "domain" => "*", "limit_type" => "hard",
              "limit_item" => "core", "value" => "0"}
    PluginSpecHelper.run("pam_limits", params)

    result = PluginSpecHelper.run("pam_limits", params)

    result["changed"].as_bool.must_equal(false)
  end

  it "updates an existing entry with a different value" do
    dest = dest_path("update.conf")
    File.write(dest, "*\thard\tcore\t1\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "core", "value" => "0",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_include("*\thard\tcore\t0")
  end

  it "attaches a comment as a trailing \\t#comment on the SAME line, not a separate line above it" do
    # Real bug found benchmarking robertdebock.ulimit (round 110): real
    # pam_limits.py's own write is `f"{domain}\t{limit_type}\t
    # {limit_item}\t{new_value}{new_comment}\n"` with `new_comment =
    # f"\t#{comment}"` - a trailing inline comment on the entry's own
    # line. This plugin previously wrote the comment as its own
    # SEPARATE preceding line ("# comment"), a format Ansible
    # never produces.
    dest = dest_path("comment.conf")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "nproc", "value" => "4096", "comment" => "raise process limit",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("*\thard\tnproc\t4096\t#raise process limit\n")
  end

  it "appends a brand new entry at the true end of the file, not before a '# End of file' marker" do
    # Ansible's own module has no special-casing for a `# End of
    # file` marker (or any other comment line) anywhere in the file -
    # it copies every existing line through unchanged and only ever
    # appends the new entry after the whole file. This plugin
    # previously inserted BEFORE that marker instead, an invented
    # behavior not in the Ansible module at all.
    dest = dest_path("eof_marker.conf")
    File.write(dest, "*\tsoft\tnofile\t1024\n\n# End of file\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "nproc", "value" => "4096",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("*\tsoft\tnofile\t1024\n\n# End of file\n*\thard\tnproc\t4096\n")
  end

  it "preserves an existing entry's own comment when updating its value without a new comment" do
    dest = dest_path("preserve_comment.conf")
    File.write(dest, "*\thard\tcore\t1\t#old comment\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "core", "value" => "0",
    })

    result["changed"].as_bool.must_equal(true)
    # The trailing blank line is real pam_limits.py's own behavior
    # (live-verified 2026-09-16): old_comment is taken from the RAW
    # line, which still carries its newline, so the rewritten entry
    # embeds it before the f-string's own \n.
    File.read(dest).must_equal("*\thard\tcore\t0\t#old comment\n\n")
  end

  it "fails when required params are missing" do
    result = PluginSpecHelper.run("pam_limits", {"domain" => "*"})
    result["failed"].as_bool.must_equal(true)
  end

  # Ad-hoc CLI comparison sweep vs Ansible (2026-09-13): real
  # community.general.pam_limits' result is `msg` = the EFFECTIVE limits
  # line (the new entry when changed, the existing matched line when
  # already present, trailing newline included) plus a whole-file diff,
  # and NO path echo - previously changed/msg("Added or updated limit
  # entry")/path with no diff at all.
  it "returns the effective line as msg plus a whole-file diff on change" do
    dest = dest_path("result_shape_change.conf")
    File.write(dest, "*\thard\tcore\t1\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "hard",
      "limit_item" => "core", "value" => "0",
    })

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("*\thard\tcore\t0\n")
    result["path"]?.must_be_nil
    diff = result["diff"].as_h
    diff["before"].as_s.must_equal("*\thard\tcore\t1\n")
    diff["after"].as_s.must_equal("*\thard\tcore\t0\n")
  end

  it "returns the existing matched line as msg on the idempotent rerun" do
    dest = dest_path("result_shape_idem.conf")
    File.write(dest, "*\thard\tcore\t0\n")
    params = {"dest" => dest, "domain" => "*", "limit_type" => "hard",
              "limit_item" => "core", "value" => "0"}
    PluginSpecHelper.run("pam_limits", params)

    result = PluginSpecHelper.run("pam_limits", params)

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("*\thard\tcore\t0\n")
    result["diff"].as_h["before"].as_s.must_equal(result["diff"].as_h["after"].as_s)
  end

  # kpg32 seed 32: all four divergent pam_limits playbooks passed a
  # BARE RELATIVE dest ("irdwxz", "subkkx", ...). Real takes
  # os.path.dirname("irdwxz") == "", os.path.isdir("") is False, so the
  # module fails on the directory-writability check - before it ever
  # validates the limit value. Crystal's File.dirname returns "." there,
  # a writable directory, so the relative dest sailed past that check and
  # krikri went on to report the (also correct, but never reached)
  # invalid-value error instead.
  it "fails a bare relative dest on the directory check, before value validation, like real" do
    result = PluginSpecHelper.run("pam_limits", {
      "dest" => "irdwxz", "domain" => "*", "limit_type" => "-",
      "limit_item" => "priority", "value" => "nlrntm",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("directory  is not writable (check presence, access rights, use sudo)")
  end

  # community.general 12.5.0's AnsibleModule.backup_local() only copies
  # when `not self.check_mode`, so a --check run reports the name it would
  # have used but leaves no file behind (issue #2632).
  it "does not write the backup in check mode" do
    dest = dest_path("check_backup.conf")
    File.write(dest, "*\tsoft\tnofile\t512\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nofile", "value" => "2048", "backup" => "true",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["backup_file"].as_s.ends_with?("~").must_equal(true)
    Dir.glob("#{dest}.*").must_be_empty
    File.read(dest).must_equal("*\tsoft\tnofile\t512\n")
  end

  # 12.5.0 runs `if backup: backup_file = module.backup_local(dest)` even
  # when the dest does not exist; backup_local returns '' and res_args
  # keeps `backup_file: ""`. 13.x gates that call on `changed and not
  # does_not_exist` instead, so this pins the release line krikri targets
  # (12.5.0, the kpg pin) apart from the newer importable copy (#2632).
  it "keeps an empty backup_file when backup is true and the dest is missing" do
    dest = dest_path("missing_backup.conf")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nofile", "value" => "1024", "backup" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["backup_file"].as_s.must_equal("")
    Dir.glob("#{dest}.*").must_be_empty
  end

  it "omits backup_file when backup is not requested" do
    dest = dest_path("no_backup.conf")
    File.write(dest, "*\tsoft\tnofile\t512\n")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nofile", "value" => "2048",
    })

    result["backup_file"]?.must_be_nil
  end

  # pam_limits' argument_spec declares dest as type=str, not path, so real
  # never expanduser()s it: os.path.isdir("~") fails the directory check
  # instead of writing into the home directory (issue #2632).
  it "does not expand a leading ~ in dest" do
    result = PluginSpecHelper.run("pam_limits", {
      "dest" => "~/kp-limits.conf", "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nofile", "value" => "42",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("directory ~ is not writable (check presence, access rights, use sudo)")
  end

  # Real's nice/priority branch calls Python int(value), which accepts
  # surrounding whitespace: ' 5' is valid and is written into the line
  # verbatim (issue #2632).
  it "accepts a whitespace-padded nice value like Python's int()" do
    dest = dest_path("nice_padded.conf")

    result = PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nice", "value" => " 5",
    })

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("*\tsoft\tnice\t 5\n")
    File.read(dest).must_equal("*\tsoft\tnice\t 5\n")
  end

  # Real creates a missing dest through AnsibleModule.atomic_move, whose
  # creating branch chmods 0666 & ~umask. Crystal's File.write defaults to
  # 0644 whatever the umask, so under umask 002 real leaves 0664 where
  # krikri left 0644 (issue #2632).
  it "creates a missing dest at 0666 & ~umask" do
    dest = dest_path("umask_002.conf")

    PluginSpecHelper.run("pam_limits", {
      "dest" => dest, "domain" => "*", "limit_type" => "soft",
      "limit_item" => "nofile", "value" => "77",
    }, umask: 0o002)

    File.info(dest).permissions.value.must_equal(0o664)
  end
end
