require "../minitest_helper"
require "file_utils"

# Each test gets its own tmp_path subtree (`PluginSpecHelper.tmp_path`
# does not create it): `fresh_file`/`fresh_bytes` write a fixture
# directly under it; `replace_dir` creates and returns the "replace"
# subtree for the specs that need a directory (links, subdirs, shims).
private def fresh_file(name : String, content : String) : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, content)
  path
end

private def fresh_bytes(name : String, bytes : Bytes) : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, bytes)
  path
end

# "caf\xE9=1" as raw bytes: the latin-1 fixture shared by the encoding specs.
LATIN1_CAF = "caf".to_slice + Bytes[0xe9] + "=1".to_slice

private def replace_dir : String
  dir = PluginSpecHelper.tmp_path("replace")
  FileUtils.mkdir_p(dir)
  dir
end

private def mode_of(path : String, follow_symlinks : Bool = true)
  File.info(path, follow_symlinks: follow_symlinks).permissions.value & 0o777
end

# The module-crash shape shared by the bad-regexp / bad-escape /
# bad-encoding specs: failed, not changed, the exact crash msg (and the
# bare `_ansible_error_detail` when given), and the file untouched.
private def assert_module_crash(result : JSON::Any, path : String, content : String, msg : String, detail : String? = nil)
  result["failed"].as_bool.must_equal(true)
  result["changed"].as_bool.must_equal(false)
  result["msg"].as_s.must_equal(msg)
  result["_ansible_error_detail"].as_s.must_equal(detail) if detail
  File.read(path).must_equal(content)
end

describe "replace plugin" do
  it "replaces a regex match in the file" do
    path = fresh_file("one.conf", "  gpgcheck = 0\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("gpgcheck=1\n")
  end

  # __krikri_remote_tty rides with every remote dispatch as engine
  # bookkeeping (issue #1728/#1771); real replace never sees it, so the
  # module's unsupported-parameter check must not name it.
  it "does not reject the executor's __krikri_remote_tty remote-dispatch marker" do
    path = fresh_file("remote-tty.conf", "gpgcheck=0\n")

    result = PluginSpecHelper.run("replace", {
      "path" => path, "regexp" => "^gpgcheck.*", "replace" => "gpgcheck=1", "__krikri_remote_tty" => "1",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("gpgcheck=1\n")
  end

  it "interprets Python re.sub control escapes in the replacement (round900159 juju4.harden_apache)" do
    # Python `re.sub`'s replacement-template parser: a YAML single-quoted
    # '\t' (two literal chars) lands as a real tab byte. The Crystal "\\t"
    # below is that two-character sequence.
    path = fresh_file("escapes.conf", "XOptions Foo\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^X", "replace" => "\\tY\\nZ\\r"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("\tY\nZ\rOptions Foo\n")
  end

  it "still substitutes \\1 backreferences in the replacement" do
    # The escape pass must leave \1 for the backreference substitution.
    path = fresh_file("backref.conf", "Xq\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(X)q", "replace" => "\\1-y"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("X-y\n")
  end

  it "turns a literal \\\\ in the replacement into one backslash (not double-processed)" do
    path = fresh_file("backslash.conf", "Xq\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^X", "replace" => "a\\\\b"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("a\\bq\n")
  end

  it "reports changed: false on an idempotent rerun" do
    path = fresh_file("idem.conf", "gpgcheck=1\n")
    params = {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1"}
    PluginSpecHelper.run("replace", params)

    result = PluginSpecHelper.run("replace", params)

    result["changed"].as_bool.must_equal(false)
  end

  it "carries a whole-file diff in check mode under diff mode (issue #756)" do
    # replace.py builds the diff regardless of check mode.
    content = "[a]\nname = x\ngpgcheck = 0\npriority = 10\n"
    path = fresh_file("diffcheck.repo", content)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal(content)
    diff = result["diff"].as_h
    # The stored headers are bare; the callback adds "before: "/"after: "
    # when printing.
    diff["before_header"].as_s.must_equal(path)
    diff["after_header"].as_s.must_equal(path)
    diff["before"].as_s.must_equal(content)
    diff["after"].as_s.must_equal("[a]\nname = x\ngpgcheck=1\npriority = 10\n")
  end

  it "carries the same diff on a real (non-check) diff-mode run" do
    path = fresh_file("diffreal.conf", "gpgcheck = 0\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1", "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["diff"].as_h["after"].as_s.must_equal("gpgcheck=1\n")
  end

  it "carries no diff key outside diff mode" do
    path = fresh_file("nodiff.conf", "gpgcheck = 0\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["diff"]?.must_be_nil
  end

  it "anchors ^ and $ at line boundaries (Ansible's re.MULTILINE)" do
    # re.MULTILINE: "Listen 443$" matches tab-indented lines mid-file;
    # without it only end-of-file counts.
    path = fresh_file("ports.conf", "Listen 80\n\n<IfModule ssl_module>\n\tListen 443\n</IfModule>\n\n<IfModule mod_gnutls.c>\n\tListen 443\n</IfModule>\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "Listen 443$", "replace" => "Listen 8443"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("Listen 80\n\n<IfModule ssl_module>\n\tListen 8443\n</IfModule>\n\n<IfModule mod_gnutls.c>\n\tListen 8443\n</IfModule>\n")
  end

  it "reports changed: false when the replacement is identical to the match" do
    path = fresh_file("same.conf", "Listen 80\n\n<IfModule ssl_module>\n\tListen 443\n</IfModule>\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "Listen 443$", "replace" => "Listen 443"})

    result["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("Listen 80\n\n<IfModule ssl_module>\n\tListen 443\n</IfModule>\n")
  end

  it "applies mode when given" do
    path = fresh_file("mode.conf", "x=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^x", "replace" => "y", "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    mode_of(path, follow_symlinks: false).must_equal(0o600)
  end

  it "appends the ownership/perms suffix when content and mode both changed" do
    # check_file_attrs runs after write_changes (whose atomic_move keeps
    # the old mode), so appending the suffix on mode drift is correct.
    path = fresh_file("content_and_attrs.conf", "gpgcheck=0\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^gpgcheck", "replace" => "gpgcheck=1", "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("1 replacements made and ownership, perms or SE linux context changed")
    mode_of(path).must_equal(0o600)
  end

  it "reports the bare suffix as the whole msg when only the attrs changed" do
    # Empty message gets only the suffix (no leading " and ").
    path = fresh_file("attrs_only.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^nomatch", "replace" => "x", "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    mode_of(path).must_equal(0o600)
  end

  it "adds no suffix when the requested mode already matches the file" do
    # set_file_attributes_if_different returns False when nothing drifted:
    # a rerun is a plain ok with an empty msg.
    path = fresh_file("mode_already.conf", "a=1\n")
    File.chmod(path, 0o600)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^nomatch", "replace" => "x", "mode" => "0600"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
  end

  it "accepts owner/group (applied on disk) and reports no stat fields (add_file_common_args)" do
    current_user = ENV["USER"]? || "root"
    path = fresh_file("owner.conf", "x=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^x", "replace" => "y", "owner" => current_user, "group" => current_user, "mode" => "0600"})

    result["failed"]?.must_be_nil
    # Attributes are applied on disk, but the replace result carries no
    # stat fields (add_file_common_args is NOT merged in).
    mode_of(path).must_equal(0o600)
    result["rc"].as_i64.must_equal(0)
    result["owner"]?.must_be_nil
    result["group"]?.must_be_nil
    result["mode"]?.must_be_nil
    result["size"]?.must_be_nil
  end

  it "restricts substitution to content after the first `after` match" do
    path = fresh_file("after.conf", "keep-a=1\n[main]\nchange-a=1\nchange-b=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "\\[main\\]", "regexp" => "^change-", "replace" => "fixed-"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("keep-a=1\n[main]\nfixed-a=1\nfixed-b=1\n")
  end

  it "restricts substitution to content before the last `before` match" do
    # Greedy `(?P<subsection>.*)before` backtracks to the LAST `before`.
    path = fresh_file("before.conf", "change-a=1\nchange-b=1\n[main]\nkeep-b=1\n[main]\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "before" => "\\[main\\]", "regexp" => "^change-", "replace" => "fixed-"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("fixed-a=1\nfixed-b=1\n[main]\nkeep-b=1\n[main]\n")
  end

  it "restricts substitution to the region between after and before (both given)" do
    path = fresh_file("both.conf", "<VirtualHost *>\n  Line1\n  Line2\n</VirtualHost>\nother\n")

    # after/before compile with re.DOTALL only (no re.MULTILINE): ^/$ would
    # anchor to the whole content, so the literals here are unanchored.
    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "<VirtualHost \\*>", "before" => "</VirtualHost>", "regexp" => "^(.+)$", "replace" => "# \\1"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("<VirtualHost *>\n#   Line1\n#   Line2\n</VirtualHost>\nother\n")
  end

  it "reports changed: false (not failed) when before/after matches nothing" do
    path = fresh_file("nomatch.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "NOPE", "regexp" => "^a", "replace" => "b"})

    result["changed"].as_bool.must_equal(false)
    result["failed"]?.must_be_nil
    result["msg"].as_s.must_include("did not match the given file")
    File.read(path).must_equal("a=1\n")
  end

  it "reports the would-be attrs drift as changed in check mode even with no regexp match (issue #1161)" do
    # #1161: check_file_attrs runs in check mode too (the setters "return
    # True" at their check gate), so attrs drift alone answers changed
    # with the bare suffix. Nothing may be written.
    path = fresh_file("check_attrs_drift.conf", "key = value\nkpg setting = on\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^second", "replace" => "x", "mode" => "0600", "group" => "root", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    File.read(path).must_equal("key = value\nkpg setting = on\n")
    mode_of(path, follow_symlinks: false).must_equal(0o644)
  end

  it "reports the would-be attrs drift alongside the replacement count in check mode" do
    # Same check-mode path with a content match: the combined msg, and
    # the file is still left untouched.
    path = fresh_file("check_attrs_and_content.conf", "gpgcheck=0\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^gpgcheck", "replace" => "gpgcheck=1", "mode" => "0600", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("1 replacements made and ownership, perms or SE linux context changed")
    File.read(path).must_equal("gpgcheck=0\n")
    mode_of(path, follow_symlinks: false).must_equal(0o644)
  end

  it "stays ok in check mode when the requested attrs already match (issue #1161)" do
    path = fresh_file("check_attrs_match.conf", "a=1\n")
    File.chmod(path, 0o600)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^nomatch", "replace" => "x", "mode" => "0600", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
  end

  it "creates a timestamped backup and reports backup_file when backup: yes" do
    path = fresh_file("backup.conf", "gpgcheck=0\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "gpgcheck=0", "replace" => "gpgcheck=1", "backup" => "yes"})

    result["changed"].as_bool.must_equal(true)
    backup_file = result["backup_file"].as_s
    File.exists?(backup_file).must_equal(true)
    File.read(backup_file).must_equal("gpgcheck=0\n")
    File.read(path).must_equal("gpgcheck=1\n")
  end

  it "creates no backup and reports no backup_file key without backup: yes" do
    path = File.join(replace_dir, "nobackup.conf")
    File.write(path, "gpgcheck=0\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "gpgcheck=0", "replace" => "gpgcheck=1"})

    result["changed"].as_bool.must_equal(true)
    # backup_file is set only when backup: yes was given.
    result["backup_file"]?.must_be_nil
    Dir[File.join(replace_dir, "nobackup.conf*")].size.must_equal(1)
  end

  it "passes validation and writes the file (validate: with %s)" do
    path = fresh_file("validate-ok.conf", "value=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "value=1", "replace" => "value=2", "validate" => "grep -q '^value=2' %s"})

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("value=2\n")
  end

  it "fails validation and leaves the real file untouched" do
    path = fresh_file("validate-fail.conf", "value=BAD\n")

    # NOT `! grep -q 'BAD' %s`: ansible execs `validate:` with no shell (see
    # PluginHelpers::ValidateCommand), so `!` would be the command name and
    # the task would fail with "Error executing command." instead.
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^value=.*", "replace" => "value=STILL_BAD", "validate" => "grep -q '^value=2$' %s"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("failed to validate")
    File.read(path).must_equal("value=BAD\n")
  end

  it "fails when validate does not contain %s" do
    path = fresh_file("validate-nos.conf", "value=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "value=1", "replace" => "value=2", "validate" => "/bin/true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("validate must contain %s")
  end

  it "reads and writes with the given encoding" do
    path = fresh_bytes("encoding.txt", LATIN1_CAF)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "latin1"})

    result["changed"].as_bool.must_equal(true)
    bytes = File.read(path).to_slice
    bytes[-1].must_equal('2'.ord)
    bytes[3].must_equal(0xe9)
  end

  it "fails when the file doesn't exist" do
    result = PluginSpecHelper.run("replace", {"path" => File.join(PluginSpecHelper.tmp_path("replace"), "nope.txt"), "regexp" => "x", "replace" => "y"})

    result["failed"].as_bool.must_equal(true)
  end

  it "fails when regexp is missing" do
    path = fresh_file("noregexp.txt", "x")
    result = PluginSpecHelper.run("replace", {"path" => path})

    result["failed"].as_bool.must_equal(true)
  end

  it "rejects parameters outside replace's own argument_spec (ignorecase is lineinfile's, msg live-verified)" do
    path = fresh_file("ignorecase.txt", "hue\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "hue", "replace" => "x", "ignorecase" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Unsupported parameters for (ansible.builtin.replace) module: ignorecase. " \
                                  "Supported parameters include: after, attributes, backup, before, encoding, group, mode, owner, " \
                                  "path, regexp, replace, selevel, serole, setype, seuser, unsafe_writes, validate " \
                                  "(attr, dest, destfile, name).")
    File.read(path).must_equal("hue\n")
  end

  # replace.py runs arguments through Python's own machinery
  # (bytes.decode for encoding:, re.sub's template parser for replace:).

  it "fails with Ansible's module-crash wording on an encoding Python has no codec for" do
    # The unknown codec dies in to_text() with LookupError, which
    # replace.py's `except OSError` does not catch: a module crash.
    path = fresh_file("enc_unknown.txt", "value=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "20"})

    assert_module_crash(result, path, "value=1\n", "Task failed: Module failed: unknown encoding: 20", "unknown encoding: 20")
  end

  it "accepts Python's codec aliases, which iconv does not take verbatim" do
    # Verdict comes from Python's codec registry (Krikri::PythonCodecs),
    # not iconv, which rejects "latin-1"/"us-ascii".
    path = fresh_bytes("enc_alias.txt", LATIN1_CAF)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "latin-1"})

    result["changed"].as_bool.must_equal(true)
    bytes = File.read(path).to_slice
    bytes[3].must_equal(0xe9)
    bytes[-1].must_equal('2'.ord)
  end

  it "fails an unsatisfiable group reference even when the regexp matches nothing" do
    # re.subn parses the replacement template before applying the
    # pattern, so a \1 against a group-less pattern fails outright.
    path = fresh_file("groupref.txt", "kpg here\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatchatall", "replace" => "\\1 changed"})

    assert_module_crash(result, path, "kpg here\n", "Unable to process replace due to error: invalid group reference 1 at position 1")
  end

  it "expands Python's \\g<n> group reference spelling" do
    # `\g<1>` is Python's unambiguous form of `\1` (a digit right after
    # a backreference would otherwise start a longer one), and `\g<name>`
    # resolves against the pattern's own named group.
    numbered = fresh_file("gref_numbered.txt", "kpg here\n")
    numbered_result = PluginSpecHelper.run("replace", {"path" => numbered, "regexp" => "(kpg) here", "replace" => "\\g<1>2"})

    numbered_result["changed"].as_bool.must_equal(true)
    File.read(numbered).must_equal("kpg2\n")
  end

  it "expands Python's \\g<name> group reference spelling" do
    named = fresh_file("gref_named.txt", "kpg here\n")
    named_result = PluginSpecHelper.run("replace", {"path" => named, "regexp" => "(?P<word>kpg) here", "replace" => "\\g<word>!"})

    named_result["changed"].as_bool.must_equal(true)
    File.read(named).must_equal("kpg!\n")
  end

  it "fails with Ansible's module-crash wording on a group name the pattern does not define" do
    # Unknown group name IndexError escapes replace.py's `except re.error`
    # (module crash); _ansible_error_detail carries the bare text.
    path = fresh_file("groupname.txt", "kpg here\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(kpg)", "replace" => "\\g<nope>"})

    assert_module_crash(result, path, "kpg here\n", "Task failed: Module failed: unknown group name 'nope'", "unknown group name 'nope'")
  end

  it "reports a bad escape in the replacement the way re.sub does" do
    # Unknown LETTER escapes are "bad escape \q".
    path = fresh_file("bad_escape.txt", "kpg\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "kpg", "replace" => "\\q"})

    assert_module_crash(result, path, "kpg\n", "Unable to process replace due to error: bad escape \\q at position 0")
  end

  it "fails a \\g<name> reference whose name is not a Python identifier" do
    path = fresh_file("groupname_bad_char.txt", "kpg\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "kpg", "replace" => "\\g<a-b>"})

    assert_module_crash(result, path, "kpg\n", "Unable to process replace due to error: bad character in group name 'a-b' at position 3")
  end

  it "reports a trailing lone backslash in the replacement the way re.sub does" do
    # A trailing lone backslash is "bad escape (end of pattern)".
    path = fresh_file("trailing_backslash.txt", "kpg\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "kpg", "replace" => "a\\"})

    assert_module_crash(result, path, "kpg\n", "Unable to process replace due to error: bad escape (end of pattern) at position 1")
  end

  it "interprets an octal escape as a byte and keeps a non-letter escape literal" do
    # \101 is 'A'; "\-" is not a letter, so it passes through literally
    # (only unknown letters are "bad escape").
    path = fresh_file("octal.txt", "first\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^first", "replace" => "\\101\\t\\-"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("A\t\\-\n")
  end

  it "treats a non-octal third digit as part of a group reference, not an octal escape" do
    # Python only takes the third digit into an octal escape when it is
    # octal (\778 is group 77 followed by literal 8).
    path = fresh_file("octal_non_octal_third.txt", "ab\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(a)(b)", "replace" => "\\778"})

    assert_module_crash(result, path, "ab\n", "Unable to process replace due to error: invalid group reference 77 at position 1")
  end

  it "validates a \\g<name> group name with Python's str.isidentifier" do
    path = fresh_file("groupname_unicode_digit.txt", "abc\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "\\g<\u0662>"})

    assert_module_crash(result, path, "abc\n", "Unable to process replace due to error: bad character in group name '\u0662' at position 3")
  end

  it "keeps an escaped character in a \\g<name> group name" do
    path = fresh_file("groupname_escaped.txt", "abc\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "\\g<\\u0301a>"})

    assert_module_crash(result, path, "abc\n", "Unable to process replace due to error: bad character in group name '\\\\u0301a' at position 3")
  end

  # replace.py compiles the regexp (and the composed before/after
  # pattern) OUTSIDE its `except re.error`, so rejections are uncaught
  # re.error module crashes.

  it "rejects the PCRE (?<name>...) group spelling like Ansible's Python re" do
    # Python takes only (?P<name>...); PCRE2 also accepts (?<name>...).
    path = fresh_file("named_angle.txt", "bar baz\nbar\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?<foo>bar)", "replace" => "BAZ"})

    assert_module_crash(result, path, "bar baz\nbar\n", "Task failed: Module failed: unknown extension ?<f at position 1")
  end

  it "rejects the PCRE (?'name'...) single-quote group spelling like Ansible's Python re" do
    path = fresh_file("named_quote.txt", "bar baz\nbar\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?'foo'bar)", "replace" => "BAZ"})

    assert_module_crash(result, path, "bar baz\nbar\n", "Task failed: Module failed: unknown extension ?' at position 1")
  end

  it "still accepts Python's own (?P<name>...) spelling" do
    path = fresh_file("named_p.txt", "bar baz\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?P<w>bar)", "replace" => "\\g<w>!"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("bar! baz\n")
  end

  it "does not treat a named-group spelling inside a (?#...) comment as a defined group" do
    # PythonPattern.scan skips comment bodies; the pattern defines no groups,
    # so re.sub's template parser crashes on \g<x> like real ansible.
    path = fresh_file("named_in_comment.txt", "abc\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?#(?P<x>)abc", "replace" => "\\g<x>"})

    assert_module_crash(result, path, "abc\n", "Task failed: Module failed: unknown group name 'x'", "unknown group name 'x'")
  end

  it "reproduces Ansible's uncaught re.error module crash for a bad regexp" do
    # Position 10 is the unterminated '(' index, Python-style.
    path = fresh_file("bad_regexp.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "unmatched (", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: missing ), unterminated subpattern at position 10")
  end

  it "reports a bad after: pattern through the crash wrapper, compiled before the regexp" do
    # The composed section pattern compiles first, so a bad after:
    # crashes before the regexp; position 10 counts into the composed
    # pattern (user '(' is the innermost unterminated one).
    path = fresh_file("bad_after.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "unmatched (", "regexp" => "x", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: missing ), unterminated subpattern at position 10")
  end

  it "reports an unbalanced closing parenthesis like real" do
    path = fresh_file("stray_paren.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "x)", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: unbalanced parenthesis at position 1")
  end

  it "reports a trailing lone backslash in the pattern like real" do
    path = fresh_file("trailing_bs.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a\\", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: bad escape (end of pattern) at position 1")
  end

  it "rejects PCRE-only escapes Python's re rejects (bad escape backslash-z)" do
    # \z is PCRE's; Python re has only \Z, so real crashes.
    path = fresh_file("bs_z.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "world\\z", "replace" => "WORLD"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: bad escape \\z at position 5")
  end

  it "rejects PCRE's \\x{...} brace form Python's re does not take" do
    path = fresh_file("brace_x.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "\\x{41}", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: incomplete escape \\x at position 0")
  end

  it "accepts Python's \\uhhhh escape spelling where PCRE2 has none" do
    # PCRE2 has no \u; the pattern is rewritten before compiling.
    path = fresh_file("unicode_escape.txt", "café = 1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "caf\\u00e9", "replace" => "CAFE"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("CAFE = 1\n")
  end

  it "reports an incomplete \\u escape the way Python's re does" do
    path = fresh_file("incomplete_u.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "\\u12z", "replace" => "X"})

    assert_module_crash(result, path, "hello world\n", "Task failed: Module failed: incomplete escape \\u12 at position 0")
  end

  it "crashes on undecodable bytes the way replace.py's strict open() does" do
    # Strict open(): UnicodeDecodeError is a ValueError neither
    # `except OSError` catches - module crash, file untouched (#2647).
    path = fresh_bytes("surrogate_latin1.txt", "caf".to_slice + Bytes[0xe9] + " done\nnext line\n".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "done$", "replace" => "DONE"})

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'utf-8' codec can't decode byte 0xe9 in position 3: invalid continuation byte")
    String.new(File.read(path).to_slice).must_equal("caf\xE9 done\nnext line\n")
  end

  it "names the start byte of an undecodable sequence, as CPython does" do
    # CPython blames the sequence's START byte: 0xff cannot start one
    # ("invalid start byte") at position 3.
    path = fresh_bytes("surrogate_dot.txt", "caf".to_slice + Bytes[0xff] + " done\n".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "caf. done", "replace" => "CAFE DONE"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'utf-8' codec can't decode byte 0xff in position 3: invalid start byte")
    String.new(File.read(path).to_slice).must_equal("caf\xFF done\n")
  end

  it "keeps the byte round trip for a codec iconv cannot convert (mac_roman)" do
    # mac_roman is in Python's registry but has no iconv converter here:
    # bytes are read raw; untouched high bytes round-trip identically.
    path = fresh_bytes("mac_roman.txt", LATIN1_CAF)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "mac_roman"})

    result["changed"].as_bool.must_equal(true)
    bytes = File.read(path).to_slice
    bytes[3].must_equal(0xe9)
    bytes[-1].must_equal('2'.ord)
  end

  it "matches a multiline ^ after a trailing newline, as Python's re.MULTILINE does" do
    # re.MULTILINE `^` also matches after a FINAL newline (one empty
    # match more than PCRE2 sees); same split for `^x?$`/`^.*$` (#2647).
    path = fresh_file("caret.txt", "alpha\nbeta\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^", "replace" => "> "})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("3 replacements made")
    File.read(path).must_equal("> alpha\n> beta\n> ")
  end

  it "rewrites a symlink's target instead of replacing the link" do
    # replace.py realpaths before write_changes, so the file behind the
    # link is edited and the link itself left alone (#2647).
    target = fresh_file("link-target.txt", "alpha\nbeta\n")
    link = File.join(replace_dir, "link.txt")
    File.symlink(target, link)

    result = PluginSpecHelper.run("replace", {"path" => link, "regexp" => "^beta$", "replace" => "BETA"})

    result["changed"].as_bool.must_equal(true)
    File.symlink?(link).must_equal(true)
    File.read(target).must_equal("alpha\nBETA\n")
  end

  # #2672 (#2652 shape): a refused chown/chgrp fails with the bare
  # "chown failed"/"chgrp failed" msg plus the stat block. /proc/version
  # refuses chown for every caller; the task runs unprivileged here.
  it "fails with chown failed and the stat block when the chown is refused, leaving mode: untouched (issue #2672)" do
    skip "a root chown of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    skip "no /proc/version on this host" unless File.exists?("/proc/version")

    result = PluginSpecHelper.run("replace", {"path" => "/proc/version", "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nobody", "mode" => "0600"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    result["path"].as_s.must_equal("/proc/version")
    result["uid"].as_i64.must_equal(0)
    result["owner"].as_s.must_equal("root")
    result["mode"].as_s.must_equal("0444")
    result["state"].as_s.must_equal("file")
    result["exception"].as_s.must_equal("[Errno 1] Operation not permitted: b'/proc/version'")
  end

  it "fails with the bare chgrp failed (no errno detail) when the chgrp is refused (issue #2672)" do
    skip "a root chgrp of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    skip "no /proc/version on this host" unless File.exists?("/proc/version")

    result = PluginSpecHelper.run("replace", {"path" => "/proc/version", "regexp" => "^zzz-not-here", "replace" => "x", "group" => "adm"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed")
    result["path"].as_s.must_equal("/proc/version")
    result["mode"].as_s.must_equal("0444")
    # basic.py's set_group_if_different passes no exception=, so the wire
    # carries only the projection's "(traceback unavailable)" placeholder
    # (or no exception key where the projection leaves it absent).
    exception = result["exception"]?.try(&.as_s?)
    exception.must_equal("(traceback unavailable)") if exception
  end

  # An unresolvable owner:/group: fails before any setter below it runs
  # (mode: stays 0644); lookup happens even under --check.
  it "fails with the lookup message and the stat block for an unresolvable owner:, leaving mode: untouched (issue #2672)" do
    path = fresh_file("lookup-owner.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nosuchuser2672", "mode" => "0600"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser2672")
    result["path"].as_s.must_equal(path)
    result["mode"].as_s.must_equal("0644")
    result["state"].as_s.must_equal("file")
    mode_of(path, follow_symlinks: false).must_equal(0o644)
  end

  it "fails with the lookup message for an explicit empty group: (issue #2672)" do
    path = fresh_file("lookup-group-empty.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "group" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group ")
    result["path"].as_s.must_equal(path)
    result["mode"].as_s.wont_be_empty
  end

  it "fails on an unresolvable owner: under check mode too (name looked up before the gate) (issue #2672)" do
    path = fresh_file("lookup-owner-check.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nosuchuser2672", "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser2672")
    result["path"].as_s.must_equal(path)
  end

  # --check never reaches the syscall: a refused chown is would-be drift.
  it "reports changed (not failed) for a refused chown under check mode (issue #2672)" do
    skip "a root chown of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    skip "no /proc/version on this host" unless File.exists?("/proc/version")

    result = PluginSpecHelper.run("replace", {"path" => "/proc/version", "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nobody", "_ansible_check_mode" => "true"})

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
  end

  # The mode setter runs AFTER owner/group: an invalid symbolic mode:
  # fails with basic.py's message/details.
  it "fails on an invalid symbolic mode: with basic.py's message and details (issue #2672)" do
    path = fresh_file("bogus-mode.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "mode" => "u+q"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: u+q")
    result["path"].as_s.must_equal(path)
    result["mode"].as_s.must_equal("0644")
    mode_of(path, follow_symlinks: false).must_equal(0o644)
  end

  # Symbolic modes resolve against the current bits (#983 shape):
  # go-rwx on 0644 lands at 0600.
  it "applies a symbolic mode: against the file's current bits (issue #2672)" do
    path = fresh_file("symbolic-mode.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "mode" => "go-rwx"})

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    mode_of(path, follow_symlinks: false).must_equal(0o600)
  end

  # attributes:/attr: is the LAST setter; a '-'-prefixed request reports
  # changed on every run (ansible/ansible#33745), check mode included.
  it "applies attributes: via chattr and reports changed on every run for a '-'-prefixed request (issue #2672)" do
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
    path = fresh_file("attr-clear.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attributes" => "-i"})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")

    warm = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attr" => "-i"})
    warm["failed"]?.must_be_nil
    warm["changed"].as_bool.must_equal(true)
  end

  it "reports the would-be attributes: drift under check mode without writing (issue #2672)" do
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
    path = fresh_file("attr-check.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attributes" => "-i", "_ansible_check_mode" => "true"})

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
  end

  # seuser:/serole:/setype:/selevel: with SELinux disabled are a no-op:
  # changed comes only from the content.
  it "accepts seuser:/serole:/setype:/selevel: as a no-op when SELinux is not enabled (issue #2672)" do
    skip "SELinux is enabled on this host" if Dir.exists?("/sys/fs/selinux")
    path = fresh_file("selinux-noop.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {
      "path" => path, "regexp" => "^zzz-not-here", "replace" => "x",
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    File.read(path).must_equal("a=1\n")
  end

  # #3170: atomic_move captures the destination SELinux context BEFORE
  # the rename and relabels the staged inode after it. Faked here with
  # the KRIKRI_SELINUX_FS_PATH seam and ls/chcon shims.
  it "relabels the destination to its pre-write SELinux context after the replace rename (issue #3170)" do
    scratch = PluginSpecHelper.tmp_path("replace-selinux")
    shim_dir = File.join(scratch, "fakebin")
    fs_dir = File.join(scratch, "selinuxfs")
    Dir.mkdir_p(shim_dir)
    Dir.mkdir_p(fs_dir)
    File.write(File.join(fs_dir, "mls"), "1\n")

    context_state = File.join(scratch, "context")
    chcon_log = File.join(scratch, "chcon.log")
    File.write(File.join(shim_dir, "ls"), <<-'SH')
      #!/bin/sh
      for last; do :; done
      if [ -f "$KRIKRI_FAKE_SELINUX_CONTEXT" ]; then
        cat "$KRIKRI_FAKE_SELINUX_CONTEXT"
      elif grep -q 'Line managed' "$last" 2>/dev/null; then
        echo "unconfined_u:object_r:nagios_etc_t:s0"
      else
        echo "system_u:object_r:nrpe_etc_t:s0"
      fi
      SH
    File.write(File.join(shim_dir, "chcon"), <<-'SH')
      #!/bin/sh
      printf '%s\n' "$*" >> "$KRIKRI_FAKE_CHCON_LOG"
      printf '%s\n' "$2" > "$KRIKRI_FAKE_SELINUX_CONTEXT"
      SH
    File.chmod(File.join(shim_dir, "ls"), 0o755)
    File.chmod(File.join(shim_dir, "chcon"), 0o755)

    path = fresh_file("nrpe.cfg", "allowed_hosts=127.0.0.1\n")
    result = PluginSpecHelper.run("replace", {
      "path" => path, "regexp" => "^allowed_hosts=(.*)",
      "replace" => "#allowed_hosts=\\1 # Line managed by Ansible",
    }, env: {
      "PATH"                        => "#{shim_dir}:#{ENV["PATH"]? || "/usr/bin:/bin"}",
      "KRIKRI_SELINUX_FS_PATH"      => fs_dir,
      "KRIKRI_FAKE_SELINUX_CONTEXT" => context_state,
      "KRIKRI_FAKE_CHCON_LOG"       => chcon_log,
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("#allowed_hosts=127.0.0.1 # Line managed by Ansible\n")
    log = File.exists?(chcon_log) ? File.read(chcon_log) : ""
    log.includes?("system_u:object_r:nrpe_etc_t:s0").must_equal(true)
  end

  it "reports an unreadable file with replace.py's message chain" do
    # fail_json joins the re-raised OpenError text to its cause
    # (trailing punctuation stripped, ": " between) (#2647).
    path = fresh_file("unreadable.txt", "alpha\nbeta\n")
    File.chmod(path, 0o000)
    # Root ignores the mode bits; the podman non-root row covers the case.
    skip "file readable despite mode 0000 on this host (root?)" if File::Info.readable?(path)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^beta$", "replace" => "BETA"})
    File.chmod(path, 0o644)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: Unable to read the contents of '#{path}': " \
      "[Errno 13] Permission denied: '#{path}'"
    )
  end

  it "accepts Python's destfile alias for path" do
    path = fresh_file("destfile-alias.txt", "foo\n")
    result = PluginSpecHelper.run("replace", {"destfile" => path, "regexp" => "foo", "replace" => "bar"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("bar\n")
  end

  it "expands $VAR in path before the tilde/exists check" do
    dir = replace_dir
    path = File.join(dir, "env-path.txt")
    File.write(path, "abc\n")
    result = PluginSpecHelper.run(
      "replace",
      {"path" => "$REPLACE_AUDIT_DIR/env-path.txt", "regexp" => "abc", "replace" => "xyz"},
      env: {"REPLACE_AUDIT_DIR" => dir},
    )
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("xyz\n")
  end

  it "treats an empty validate value as absent" do
    path = fresh_file("empty-validate.txt", "old\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "old", "replace" => "new", "validate" => ""})
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("new\n")
  end

  it "treats a whitespace-only after: as a real anchor" do
    path = fresh_file("space-after.txt", "Ax Bx Cx\n")
    PluginSpecHelper.run("replace", {"path" => path, "after" => " ", "regexp" => "x", "replace" => "Y"})
    File.read(path).must_equal("Ax BY CY\n")
  end

  it "treats a whitespace-only before: as a real anchor" do
    path = fresh_file("space-before.txt", "Ax Bx Cx\n")
    PluginSpecHelper.run("replace", {"path" => path, "before" => " ", "regexp" => "x", "replace" => "Y"})
    File.read(path).must_equal("AY BY Cx\n")
  end

  it "selects the subsection by group name when after/before define capturing groups" do
    path = fresh_file("after-capture.txt", "BEGIN\nx1\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "(BEGIN)", "regexp" => "x", "replace" => "Y"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("BEGIN\nY1\n")
  end

  it "uses byte offsets when the after/before section sits past non-ASCII text" do
    path = fresh_file("unicode-section.txt", "café § x1\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "§", "regexp" => "x", "replace" => "Y"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("café § Y1\n")
  end

  it "normalizes CRLF and lone CR via Python text-mode universal newlines" do
    path = fresh_bytes("crlf.txt", "a\r\nb\rc\n".to_slice)
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a", "replace" => "X"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("X\nb\nc\n")
  end

  it "matches Python's empty-match substitution loop for an empty alternation" do
    path = fresh_file("empty-alt.txt", "a\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(|a)", "replace" => "X"})
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("4 replacements made")
    File.read(path).must_equal("XXX\nX")
  end

  it "fails an empty encoding with the trimmed unknown-encoding crash text" do
    result = PluginSpecHelper.run("replace", {"path" => fresh_file("encoding-empty.txt", "a\n"), "regexp" => "a", "replace" => "b", "encoding" => ""})
    assert_module_crash(result, PluginSpecHelper.tmp_path("encoding-empty.txt"), "a\n", "Task failed: Module failed: unknown encoding:")
  end

  it "fails a whitespace encoding with the trimmed unknown-encoding crash text" do
    result = PluginSpecHelper.run("replace", {"path" => fresh_file("encoding-spaces.txt", "a\n"), "regexp" => "a", "replace" => "b", "encoding" => " "})
    assert_module_crash(result, PluginSpecHelper.tmp_path("encoding-spaces.txt"), "a\n", "Task failed: Module failed: unknown encoding:")
  end

  it "accepts a codec name padded with spaces like CPython's lookup" do
    path = fresh_bytes("padded-codec.txt", LATIN1_CAF)
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => " latin-1 "})
    result["changed"].as_bool.must_equal(true)
    File.read(path).to_slice[3].must_equal(0xe9)
  end

  it "reports CPython's ASCII decode error" do
    path = fresh_bytes("ascii-decode.txt", "caf".to_slice + Bytes[0xe9] + " a\n".to_slice)
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a", "replace" => "b", "encoding" => "ascii"})
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: 'ascii' codec can't decode byte 0xe9 in position 3: ordinal not in range(128)")
  end

  it "reports CPython's ASCII encode error" do
    path = fresh_file("ascii-encode.txt", "a\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a", "replace" => "é", "encoding" => "ascii"})
    assert_module_crash(result, path, "a\n", "Task failed: Module failed: 'ascii' codec can't encode character '\\xe9' in position 0: ordinal not in range(128)")
  end

  it "writes a BOM on UTF-8-SIG output" do
    path = fresh_file("sig-write.txt", "foo\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "foo", "replace" => "bar", "encoding" => "utf-8-sig"})
    result["changed"].as_bool.must_equal(true)
    File.read(path).to_slice.hexstring.must_equal("efbbbf6261720a")
  end

  it "strips a UTF-8 BOM on read" do
    path = fresh_bytes("sig-read.txt", Bytes[0xef, 0xbb, 0xbf, 0x66, 0x6f, 0x6f, 0x0a])
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "\\ufefffoo", "replace" => "bar", "encoding" => "utf-8-sig"})
    result["changed"].as_bool.must_equal(false)
    File.read(path).to_slice.hexstring.must_equal("efbbbf666f6f0a")
  end

  it "rejects an invalid numeric symbolic mode with basic.py's failure shape" do
    path = fresh_file("bad-mode.txt", "abc\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatch", "replace" => "x", "mode" => "888"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: 888")
    result["path"].as_s.must_equal(path)
  end

  it "applies a compound symbolic mode: like basic.py" do
    path = fresh_file("mode-compound.txt", "abc\n")
    File.chmod(path, 0o600)
    PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatch", "replace" => "x", "mode" => "u=rw-x+X,g=r-x+X,o=r-x+X"})
    mode_of(path).must_equal(0o644)
  end

  it "applies a copy symbolic mode: like basic.py" do
    path = fresh_file("mode-copy.txt", "abc\n")
    File.chmod(path, 0o640)
    PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatch", "replace" => "x", "mode" => "g=u,o=g"})
    mode_of(path).must_equal(0o666)
  end

  it "applies a umask-aware symbolic mode: like basic.py" do
    path = fresh_file("mode-umask.txt", "abc\n")
    File.chmod(path, 0o600)
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatch", "replace" => "x", "mode" => "+w"}, umask: 0o022)
    result["changed"].as_bool.must_equal(false)
    mode_of(path).must_equal(0o600)
  end

  it "reports a symlink mode against lstat so it stays unchanged when the link mode never moves" do
    dir = replace_dir
    real = File.join(dir, "symlink-mode-real.txt")
    link = File.join(dir, "symlink-mode-link.txt")
    File.write(real, "abc\n")
    File.chmod(real, 0o644)
    File.symlink("symlink-mode-real.txt", link)
    result = PluginSpecHelper.run("replace", {"path" => link, "regexp" => "nomatch", "replace" => "x", "mode" => "0600"})
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    mode_of(real).must_equal(0o644)
  end

  it "crashes with basic.py's OSError text when chmod is refused" do
    skip "a root chmod of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    skip "no /proc/version on this host" unless File.exists?("/proc/version")

    result = PluginSpecHelper.run("replace", {"path" => "/proc/version", "regexp" => "^zzz-not-here", "replace" => "x", "mode" => "0600"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 1] Operation not permitted: b'/proc/version'")
    result["_ansible_error_detail"].as_s.must_equal("[Errno 1] Operation not permitted: b'/proc/version'")
  end

  it "reports chattr failures with msg, details and the path stat block" do
    dir = replace_dir
    shim = File.join(dir, "shim-chattr")
    Dir.mkdir_p(shim)
    chattr = File.join(shim, "chattr")
    File.write(chattr, "#!/bin/sh\necho 'Operation not permitted' >&2\nexit 1\n")
    File.chmod(chattr, 0o755)
    path = fresh_file("chattr-fail.txt", "abc\n")
    result = PluginSpecHelper.run(
      "replace",
      {"path" => path, "regexp" => "abc", "replace" => "xyz", "attributes" => "+i"},
      env: {"PATH" => "#{shim}:#{ENV["PATH"]? || "/usr/bin:/bin"}"},
    )
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chattr failed")
    result["details"].as_s.must_include("Error while setting attributes: ")
    result["path"].as_s.must_equal(path)
    result["size"].as_i64.must_equal(4)
    result["state"].as_s.must_equal("file")
  end

  it "reports an unwritable destination directory and honors unsafe_writes" do
    skip "root bypasses directory permission checks" if PluginSpecHelper.running_as_root?
    dir = replace_dir
    sub = File.join(dir, "readonly-dir")
    Dir.mkdir_p(sub)
    path = File.join(sub, "target.txt")
    File.write(path, "abc\n")
    File.chmod(path, 0o644)
    File.chmod(sub, 0o555)
    begin
      result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz"})
      result["failed"].as_bool.must_equal(true)
      msg = result["msg"].as_s
      msg.starts_with?("Task failed: Module failed: The destination directory '#{sub}' is not writable by the current user: [Errno 13] Permission denied: b'#{sub}/.ansible_tmp").must_equal(true)
      msg.ends_with?("target.txt'").must_equal(true)
      File.read(path).must_equal("abc\n")

      unsafe = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "unsafe_writes" => "true"})
      unsafe["failed"]?.must_be_nil
      unsafe["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("xyz\n")
      mode_of(path).must_equal(0o644)
    ensure
      File.chmod(sub, 0o755)
    end
  end

  it "applies Python %-formatting to validate and crashes on format errors" do
    path = fresh_file("validate-format.txt", "abc\n")
    two = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "validate" => "true %s %s"})
    two["failed"].as_bool.must_equal(true)
    two["msg"].as_s.must_equal("Task failed: Module failed: not enough arguments for format string")

    escaped = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "validate" => "true %%s"})
    escaped["msg"].as_s.must_equal("Task failed: Module failed: not all arguments converted during string formatting")

    incomplete = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "validate" => "true %s %"})
    incomplete["msg"].as_s.must_equal("Task failed: Module failed: incomplete format")

    formatted = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "validate" => "sh -c 'test -f \"$1\"' -- %r # %%s"})
    formatted["failed"]?.must_be_nil
    formatted["changed"].as_bool.must_equal(true)
  end

  it "names the invoked module spelling in unsupported-parameter errors" do
    path = fresh_file("unsupported-spelling.txt", "x\n")
    result = PluginSpecHelper.run("replace", {
      "path" => path, "regexp" => "x", "replace" => "y", "ignorecase" => "true",
      "_ansible_action_name" => "replace",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Unsupported parameters for (replace) module: ignorecase.").must_equal(true)
  end
end
