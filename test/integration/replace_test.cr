require "../minitest_helper"
require "file_utils"
require "system/user"

# The classic suite pre-created a shared spec/tmp/replace dir in
# before_suite; every test now gets its own tmp_path subtree.
private def fresh_file(name : String, content : String) : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, content)
  path
end

# The classic suite kept its files in a shared spec/tmp/replace dir that
# before_suite created; the minitest equivalent is a per-test "replace"
# subtree under tmp_path, created on first use.
private def replace_dir : String
  dir = PluginSpecHelper.tmp_path("replace")
  FileUtils.mkdir_p(dir)
  dir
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

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("gpgcheck=1\n")
  end

  it "interprets Python re.sub control escapes in the replacement (round900159 juju4.harden_apache)" do
    # Real replace.py runs `replace:` through Python re.sub's own
    # replacement-template parser, so a YAML single-quoted '\t' (two
    # literal chars) lands in the file as a REAL tab byte - this engine
    # used to write the literal backslash-t, which then failed
    # `apache2ctl -t` with `Invalid command '\tOptions'` on
    # apache2.conf. Note the Crystal source "\\t" below is exactly the
    # two-character sequence a single-quoted YAML value carries.
    path = fresh_file("escapes.conf", "XOptions Foo\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^X", "replace" => "\\tY\\nZ\\r"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("\tY\nZ\rOptions Foo\n")
  end

  it "still substitutes \\1 backreferences in the replacement" do
    # The escape-interpretation pass must not consume digits Crystal's own
    # gsub parser needs: \1 reaches scan_backreferences untouched.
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
    # Live-verified vs ansible-core 2.19.11 (--check --diff): replace.py
    # builds the diff in the module result REGARDLESS of check mode, from
    # the whole before file and the whole stitched-after file, so --check
    # --diff still prints the hunk while leaving the file untouched.
    content = "[a]\nname = x\ngpgcheck = 0\npriority = 10\n"
    path = fresh_file("diffcheck.repo", content)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^\\s*gpgcheck.*", "replace" => "gpgcheck=1", "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal(content)
    diff = result["diff"].as_h
    # The stored headers are bare - the callback adds the "before: "/
    # "after: " prefixes when printing (live-verified vs 2.21.6).
    diff["before_header"].as_s.must_equal(path.to_s)
    diff["after_header"].as_s.must_equal(path.to_s)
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
    # The inmotionhosting.wordpress round-82013 divergence: Ansible's
    # replace.py compiles with re.MULTILINE, so "Listen 443$" matches the
    # tab-indented Listen lines inside <IfModule> blocks mid-file; without
    # MULTILINE only an end-of-file match counts and the task misreports ok.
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
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)
  end

  it "appends the ownership/perms suffix when content and mode both changed" do
    # Real replace.py runs check_file_attrs AFTER write_changes, whose
    # atomic_move preserves the dest's old mode - so the task's mode: is
    # a real post-write drift and check_file_attrs appends the suffix.
    # This engine used to pre-apply the task's numeric mode onto the
    # staging temp, apply_attributes saw no drift, and the msg was a
    # bare "N replacements made" (live-verified vs 2.19.11 at -v).
    path = fresh_file("content_and_attrs.conf", "gpgcheck=0\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^gpgcheck", "replace" => "gpgcheck=1", "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("1 replacements made and ownership, perms or SE linux context changed")
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
  end

  it "reports the bare suffix as the whole msg when only the attrs changed" do
    # Real: changed starts false, check_file_attrs flips it and the empty
    # message gets only the suffix (no leading " and ").
    path = fresh_file("attrs_only.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^nomatch", "replace" => "x", "mode" => "0600"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
  end

  it "adds no suffix when the requested mode already matches the file" do
    # Ansible's set_file_attributes_if_different returns False when nothing
    # actually drifted, so a re-run with no content change and the mode
    # already in place is a plain ok with an empty msg.
    path = fresh_file("mode_already.conf", "a=1\n")
    File.chmod(path, 0o600)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^nomatch", "replace" => "x", "mode" => "0600"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
  end

  it "accepts owner/group (applied on disk) and reports no stat fields (add_file_common_args)" do
    me = System::User.find_by?(id: LibC.getuid.to_s).try(&.username) || ENV["USER"]? || "root"
    path = fresh_file("owner.conf", "x=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^x", "replace" => "y", "owner" => me, "group" => me, "mode" => "0600"})

    result["failed"]?.must_be_nil
    # The attributes are applied to the file, but Ansible's replace result
    # is only {changed, failed, msg, rc} - it never merges the
    # add_path_info stat fields nor echoes owner/group/mode
    # (live-verified vs 2.19.11 at -v). Assert both halves: the
    # on-disk effect and the absence of the stat keys.
    (File.info(path).permissions.value & 0o777).must_equal(0o600)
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
    # Python's greedy `(?P<subsection>.*)before` under re.search anchors the
    # section at position 0 and backtracks to the LAST occurrence of before.
    path = fresh_file("before.conf", "change-a=1\nchange-b=1\n[main]\nkeep-b=1\n[main]\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "before" => "\\[main\\]", "regexp" => "^change-", "replace" => "fixed-"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("fixed-a=1\nfixed-b=1\n[main]\nkeep-b=1\n[main]\n")
  end

  it "restricts substitution to the region between after and before (both given)" do
    path = fresh_file("both.conf", "<VirtualHost *>\n  Line1\n  Line2\n</VirtualHost>\nother\n")

    # after/before are compiled with re.DOTALL only (no re.MULTILINE) in
    # Ansible - `^`/`$` inside them anchor to the whole-content
    # start/end, not line boundaries, so unanchored literals are used here
    # (live-verified against real Python's re module with this exact
    # module.py pattern-construction logic).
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
    # Real replace.py's check_file_attrs runs in check mode too, and
    # basic.py's set_mode_if_different/set_owner_if_different/
    # set_group_if_different each "return True" at their `if
    # self.check_mode` gate - so a --check task whose regexp matches
    # nothing but whose mode: drifts answers changed=true with the bare
    # suffix msg (live-verified vs 2.21.6). This engine used to force the
    # attrs drift to false in check mode and answered ok. Nothing may be
    # written: the file keeps its content and its 0644 mode.
    path = fresh_file("check_attrs_drift.conf", "key = value\nkpg setting = on\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^second", "replace" => "x", "mode" => "0600", "group" => "root", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    File.read(path).must_equal("key = value\nkpg setting = on\n")
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o644)
  end

  it "reports the would-be attrs drift alongside the replacement count in check mode" do
    # Same check_file_attrs path with a content match on top: the msg is
    # the "N replacements made and <suffix>" combination, and the file is
    # still left untouched.
    path = fresh_file("check_attrs_and_content.conf", "gpgcheck=0\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^gpgcheck", "replace" => "gpgcheck=1", "mode" => "0600", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("1 replacements made and ownership, perms or SE linux context changed")
    File.read(path).must_equal("gpgcheck=0\n")
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o644)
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
    # Ansible's replace only ever sets backup_file when backup: yes was
    # given (the Ansible module backs up conditionally, then
    # exit_json(backup_file=...) only inside that branch) - without it
    # the key is absent entirely, not empty
    # (live-verified vs 2.19.11 at -v).
    result["backup_file"]?.must_be_nil
    Dir[File.join(PluginSpecHelper.tmp_path("replace"), "nobackup.conf*")].size.must_equal(1)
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
    path = File.join(replace_dir, "encoding.txt")
    File.write(path, "caf".to_slice + Bytes[0xe9] + "=1".to_slice)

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

  # The two krikri-playbook-generator round-31 divergences (module
  # replace) both landed on the same shape of gap: real replace.py runs
  # its arguments through Python's OWN machinery (bytes.decode for
  # encoding:, re.sub's replacement-template parser for replace:), and
  # every wording below is live-verified against ansible-core 2.19.11.

  it "fails with Ansible's module-crash wording on an encoding Python has no codec for" do
    # real decodes the file's bytes inside to_text(), so an unknown
    # codec name dies with a LookupError its own `except OSError` does
    # not catch - the module-crash path, not fail_json. This engine
    # used to fail with its own "Failed to read <path>: Invalid
    # encoding: <name>".
    path = fresh_file("enc_unknown.txt", "value=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "20"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown encoding: 20")
    result["_ansible_error_detail"].as_s.must_equal("unknown encoding: 20")
    File.read(path).must_equal("value=1\n")
  end

  it "accepts Python's codec aliases, which iconv does not take verbatim" do
    # glibc's iconv rejects "latin-1"/"us-ascii" while CPython's
    # codecs.lookup() resolves both - so the unknown-codec verdict has
    # to come from Python's own registry (Krikri::PythonCodecs), not
    # from iconv. The content is written as raw latin-1 bytes to prove
    # the read/write round trip.
    path = File.join(replace_dir, "enc_alias.txt")
    File.write(path, "caf".to_slice + Bytes[0xe9] + "=1".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "latin-1"})

    result["changed"].as_bool.must_equal(true)
    bytes = File.read(path).to_slice
    bytes[3].must_equal(0xe9)
    bytes[-1].must_equal('2'.ord)
  end

  it "fails an unsatisfiable group reference even when the regexp matches nothing" do
    # real re.subn parses the replacement template BEFORE it applies
    # the pattern, so `replace: '\1 changed'` against a pattern with no
    # capture groups fails the task (and leaves the file alone) whatever
    # the file holds. This engine used to write the substitution out
    # with an empty group instead.
    path = fresh_file("groupref.txt", "kpg here\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatchatall", "replace" => "\\1 changed"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Unable to process replace due to error: invalid group reference 1 at position 1")
    File.read(path).must_equal("kpg here\n")
  end

  it "expands Python's \\g<n> group reference spelling" do
    # `\g<1>` is Python's unambiguous form of `\1` (a digit right after
    # a backreference would otherwise start a longer one), and `\g<name>`
    # resolves against the pattern's own named group.
    numbered = fresh_file("gref_numbered.txt", "kpg here\n")
    numbered_result = PluginSpecHelper.run("replace", {"path" => numbered, "regexp" => "(kpg) here", "replace" => "\\g<1>2"})

    numbered_result["changed"].as_bool.must_equal(true)
    File.read(numbered).must_equal("kpg2\n")

    named = fresh_file("gref_named.txt", "kpg here\n")
    named_result = PluginSpecHelper.run("replace", {"path" => named, "regexp" => "(?P<word>kpg) here", "replace" => "\\g<word>!"})

    named_result["changed"].as_bool.must_equal(true)
    File.read(named).must_equal("kpg!\n")
  end

  it "fails with Ansible's module-crash wording on a group name the pattern does not define" do
    # The IndexError for an unknown group name escapes replace.py's own
    # `except re.error`, so it is a module crash rather than a
    # fail_json - the fatal msg keeps Ansible's "Task failed: Module
    # failed: " wrapper while the [ERROR] block shows the bare text
    # (carried in _ansible_error_detail).
    path = fresh_file("groupname.txt", "kpg here\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(kpg)", "replace" => "\\g<nope>"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown group name 'nope'")
    result["_ansible_error_detail"].as_s.must_equal("unknown group name 'nope'")
    File.read(path).must_equal("kpg here\n")
  end

  it "reports a bad escape in the replacement the way re.sub does" do
    # re.ESCAPES has no entry for an unknown LETTER, so Python raises
    # "bad escape \q"; a trailing lone backslash is the tokenizer's own
    # "bad escape (end of pattern)". Both positions are counted the way
    # re._parser.Tokenizer#tell counts them.
    bad_letter = fresh_file("bad_escape.txt", "kpg\n")
    bad_letter_result = PluginSpecHelper.run("replace", {"path" => bad_letter, "regexp" => "kpg", "replace" => "\\q"})

    bad_letter_result["failed"].as_bool.must_equal(true)
    bad_letter_result["msg"].as_s.must_equal("Unable to process replace due to error: bad escape \\q at position 0")
    File.read(bad_letter).must_equal("kpg\n")

    trailing = fresh_file("trailing_backslash.txt", "kpg\n")
    trailing_result = PluginSpecHelper.run("replace", {"path" => trailing, "regexp" => "kpg", "replace" => "a\\"})

    trailing_result["failed"].as_bool.must_equal(true)
    trailing_result["msg"].as_s.must_equal("Unable to process replace due to error: bad escape (end of pattern) at position 1")
    File.read(trailing).must_equal("kpg\n")
  end

  it "interprets an octal escape as a byte and keeps a non-letter escape literal" do
    # \101 is the byte 'A'; "\-" has no entry in re.ESCAPES and is not a
    # letter, so Ansible writes the backslash and the dash through as they
    # are (only an unknown LETTER is a "bad escape" there).
    path = fresh_file("octal.txt", "first\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^first", "replace" => "\\101\\t\\-"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("A\t\\-\n")
  end

  # The kpg31-sweep "replace: leftovers" trio: real compiles the regexp
  # (and the composed before/after pattern) with Python's own re OUTSIDE
  # its `except re.error`, so every rejection below is an uncaught
  # re.error - the module-crash wrapper, live-verified vs 2.19.11 for
  # each wording.

  it "rejects the PCRE (?<name>...) group spelling like Ansible's Python re" do
    # Python only takes (?P<name>...); PCRE2 also accepts (?<name>...),
    # which this engine used to compile and RUN where Ansible fails.
    path = fresh_file("named_angle.txt", "bar baz\nbar\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?<foo>bar)", "replace" => "BAZ"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown extension ?<f at position 1")
    File.read(path).must_equal("bar baz\nbar\n")
  end

  it "rejects the PCRE (?'name'...) single-quote group spelling like Ansible's Python re" do
    path = fresh_file("named_quote.txt", "bar baz\nbar\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?'foo'bar)", "replace" => "BAZ"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown extension ?' at position 1")
    File.read(path).must_equal("bar baz\nbar\n")
  end

  it "still accepts Python's own (?P<name>...) spelling" do
    path = fresh_file("named_p.txt", "bar baz\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "(?P<w>bar)", "replace" => "\\g<w>!"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("bar! baz\n")
  end

  it "reproduces Ansible's uncaught re.error module crash for a bad regexp" do
    # Position 10 is Python's own accounting: the index of the
    # unterminated '(' - not PCRE2's end-of-pattern offset.
    path = fresh_file("bad_regexp.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "unmatched (", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: missing ), unterminated subpattern at position 10")
    File.read(path).must_equal("hello world\n")
  end

  it "reports a bad after: pattern through the crash wrapper, compiled before the regexp" do
    # real compiles the composed section pattern first, so a bad after:
    # crashes before the regexp is ever looked at; position 10 counts
    # into the COMPOSED pattern (after + (?P<subsection>...)). The
    # innermost unterminated '(' is the one the user wrote.
    path = fresh_file("bad_after.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "after" => "unmatched (", "regexp" => "x", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: missing ), unterminated subpattern at position 10")
    File.read(path).must_equal("hello world\n")
  end

  it "reports an unbalanced closing parenthesis like real" do
    path = fresh_file("stray_paren.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "x)", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unbalanced parenthesis at position 1")
  end

  it "reports a trailing lone backslash in the pattern like real" do
    path = fresh_file("trailing_bs.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a\\", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: bad escape (end of pattern) at position 1")
  end

  it "rejects PCRE-only escapes Python's re rejects (bad escape backslash-z)" do
    # \z is PCRE's absolute end anchor; Python's re has no \z in 3.13
    # (only \Z), so real crashes where this engine used to match
    # happily.
    path = fresh_file("bs_z.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "world\\z", "replace" => "WORLD"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: bad escape \\z at position 5")
    File.read(path).must_equal("hello world\n")
  end

  it "rejects PCRE's \\x{...} brace form Python's re does not take" do
    path = fresh_file("brace_x.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "\\x{41}", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: incomplete escape \\x at position 0")
  end

  it "accepts Python's \\uhhhh escape spelling where PCRE2 has none" do
    # Python re supports \uhhhh (and \Uhhhhhhhh); PCRE2 does not, so
    # the pattern is rewritten to PCRE2's \x{...} before compiling -
    # real replaces here, and this engine used to die on the PCRE2
    # "does not support \u" error.
    path = File.join(replace_dir, "unicode_escape.txt")
    File.write(path, "café = 1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "caf\\u00e9", "replace" => "CAFE"})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("CAFE = 1\n")
  end

  it "reports an incomplete \\u escape the way Python's re does" do
    path = fresh_file("incomplete_u.txt", "hello world\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "\\u12z", "replace" => "X"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: incomplete escape \\u12 at position 0")
  end

  it "crashes on undecodable bytes the way replace.py's strict open() does" do
    # replace.py reads the file with `open(path, 'r', encoding=encoding)`,
    # i.e. the STRICT handler. The UnicodeDecodeError that raises is a
    # ValueError, so neither its own `except OSError` nor anything else
    # catches it: the task ends as a module crash carrying CPython's own
    # wording, and the file is left untouched. (The
    # errors='surrogate_or_strict' spellings in main() apply to the
    # parameters, not to the file - this engine used to decode with
    # surrogateescape twins and rewrite what real Ansible refuses to read;
    # issue #2647, live-verified against 2.21.6.)
    path = File.join(replace_dir, "surrogate_latin1.txt")
    File.write(path, "caf".to_slice + Bytes[0xe9] + " done\nnext line\n".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "done$", "replace" => "DONE"})

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'utf-8' codec can't decode byte 0xe9 in position 3: invalid continuation byte")
    String.new(File.read(path).to_slice).must_equal("caf\xE9 done\nnext line\n")
  end

  it "names the start byte of an undecodable sequence, as CPython does" do
    # CPython blames the sequence's START byte, never the continuation
    # that broke it: a byte that cannot start a sequence at all is
    # "invalid start byte", while a valid lead followed by garbage is
    # "invalid continuation byte" reported at the lead.
    path = File.join(replace_dir, "surrogate_dot.txt")
    File.write(path, "caf".to_slice + Bytes[0xff] + " done\n".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "caf. done", "replace" => "CAFE DONE"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'utf-8' codec can't decode byte 0xff in position 3: invalid start byte")
    String.new(File.read(path).to_slice).must_equal("caf\xFF done\n")
  end

  it "keeps the byte round trip for a codec iconv cannot convert (mac_roman)" do
    # mac_roman is in Python's codec registry but has no iconv
    # converter here: the bytes are read raw and the substitution still
    # proceeds (real decodes through the real codec; for an untouched
    # high byte the file's bytes come out identical either way).
    path = File.join(replace_dir, "mac_roman.txt")
    File.write(path, "caf".to_slice + Bytes[0xe9] + "=1".to_slice)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => "mac_roman"})

    result["changed"].as_bool.must_equal(true)
    bytes = File.read(path).to_slice
    bytes[3].must_equal(0xe9)
    bytes[-1].must_equal('2'.ord)
  end

  it "matches a multiline ^ after a trailing newline, as Python's re.MULTILINE does" do
    # CPython's SRE_AT_BEGINNING_LINE matches `^` at offset 0 and after
    # every newline, a FINAL one included, so a newline-terminated file
    # gets one more (empty) match than PCRE2's multiline circumflex - which
    # only counts internal newlines - can see. Same split for `^x?$` /
    # `^.*$` over such a file (issue #2647, live-verified against 2.21.6).
    path = fresh_file("caret.txt", "alpha\nbeta\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^", "replace" => "> "})

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("3 replacements made")
    File.read(path).must_equal("> alpha\n> beta\n> ")
  end

  it "rewrites a symlink's target instead of replacing the link" do
    # replace.py realpaths the destination before write_changes (its backup
    # keeps the name the task used), so a task pointed at a link must edit
    # the file behind it and leave the link alone (issue #2647).
    target = fresh_file("link-target.txt", "alpha\nbeta\n")
    link = File.join(replace_dir, "link.txt")
    File.symlink(target, link)

    result = PluginSpecHelper.run("replace", {"path" => link, "regexp" => "^beta$", "replace" => "BETA"})

    result["changed"].as_bool.must_equal(true)
    File.symlink?(link).must_equal(true)
    File.read(target).must_equal("alpha\nBETA\n")
  end

  # basic.py's setter order and failure propagation (issue #2672, the
  # lineinfile #2652 shape): a refused chown/chgrp fails the module with
  # the bare "chown failed"/"chgrp failed" msg plus fail_json's stat
  # block - it used to swallow the refusal, report changed and leave
  # mode: to run first. /proc/version refuses chown for every caller and
  # its stat block is host-independent; the task itself runs as the
  # suite's own user (unprivileged here), so these reproduce in-process.
  it "fails with chown failed and the stat block when the chown is refused, leaving mode: untouched (issue #2672)" do
    skip "a root chown of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    return unless File.exists?("/proc/version")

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
    return unless File.exists?("/proc/version")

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

  # An unresolvable owner:/group: name fails before ANY setter below it
  # runs - here mode: must stay at 0644 - and the failure carries the
  # same stat block (fail_json(path=..., ...), live-verified against
  # ansible-core 2.21.6). The name is deliberately unresolvable on every
  # host; the walk also resolves it under --check before the gate.
  it "fails with the lookup message and the stat block for an unresolvable owner:, leaving mode: untouched (issue #2672)" do
    path = fresh_file("lookup-owner.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nosuchuser2672", "mode" => "0600"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user nosuchuser2672")
    result["path"].as_s.must_equal(path)
    result["mode"].as_s.must_equal("0644")
    result["state"].as_s.must_equal("file")
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o644)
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

  # A --check run never reaches the syscall, so a refused chown there is
  # only would-be drift: changed, never a failure (live-verified).
  it "reports changed (not failed) for a refused chown under check mode (issue #2672)" do
    skip "a root chown of a procfs file is not refused on every kernel" if PluginSpecHelper.running_as_root?
    return unless File.exists?("/proc/version")

    result = PluginSpecHelper.run("replace", {"path" => "/proc/version", "regexp" => "^zzz-not-here", "replace" => "x", "owner" => "nobody", "_ansible_check_mode" => "true"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
  end

  # The mode setter runs AFTER owner/group (basic.py order): an invalid
  # symbolic mode: fails with its own msg/details even though the old
  # engine shelled it to chmod(1) and swallowed the refusal as ok.
  it "fails on an invalid symbolic mode: with basic.py's message and details (issue #2672)" do
    path = fresh_file("bogus-mode.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "mode" => "u+q"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: u+q")
    result["path"].as_s.must_equal(path)
    result["mode"].as_s.must_equal("0644")
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o644)
  end

  # Symbolic modes resolve against the current bits (lineinfile's #983
  # shape): go-rwx on a 0644 file lands at 0600 and reports the suffix.
  it "applies a symbolic mode: against the file's current bits (issue #2672)" do
    path = fresh_file("symbolic-mode.conf", "a=1\n")
    File.chmod(path, 0o644)

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "mode" => "go-rwx"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
    (File.info(path, follow_symlinks: false).permissions.value & 0o777).must_equal(0o600)
  end

  # attributes:/attr: - chattr flags, the LAST setter. A '-'-prefixed
  # request reports changed on every run (ansible/ansible#33745),
  # including in check mode where nothing is written; the attr: alias
  # takes the same path. Mirrors lineinfile/copy's attr: pins.
  it "applies attributes: via chattr and reports changed on every run for a '-'-prefixed request (issue #2672)" do
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
    path = fresh_file("attr-clear.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attributes" => "-i"})
    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")

    warm = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attr" => "-i"})
    warm["failed"]?.try(&.as_bool?).must_be_nil
    warm["changed"].as_bool.must_equal(true)
  end

  it "reports the would-be attributes: drift under check mode without writing (issue #2672)" do
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
    path = fresh_file("attr-check.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "^zzz-not-here", "replace" => "x", "attributes" => "-i", "_ansible_check_mode" => "true"})

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("ownership, perms or SE linux context changed")
  end

  # seuser:/serole:/setype:/selevel: on a host without SELinux are a true
  # no-op (set_context_if_different opens with the selinux_enabled gate):
  # accepted, and the task's changed verdict comes only from the content.
  it "accepts seuser:/serole:/setype:/selevel: as a no-op when SELinux is not enabled (issue #2672)" do
    skip "SELinux is enabled on this host" if Dir.exists?("/sys/fs/selinux")
    path = fresh_file("selinux-noop.conf", "a=1\n")

    result = PluginSpecHelper.run("replace", {
      "path" => path, "regexp" => "^zzz-not-here", "replace" => "x",
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    })

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    File.read(path).must_equal("a=1\n")
  end

  # replace.py lands the rewritten file through atomic_move, which
  # captures the destination's SELinux context BEFORE the rename and
  # relabels the staged inode to it afterwards (basic.py's
  # selinux_context / set_context_if_different). Without that capture the
  # rename leaves a package-owned file with the creating process's
  # context and services reading it fail under enforcing SELinux (issue
  # #3170). This box has no selinuxfs, so fake it with the
  # KRIKRI_SELINUX_FS_PATH seam and ls/chcon shims that report a
  # different context once the rewritten content has landed.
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

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("#allowed_hosts=127.0.0.1 # Line managed by Ansible\n")
    log = File.exists?(chcon_log) ? File.read(chcon_log) : ""
    log.includes?("system_u:object_r:nrpe_etc_t:s0").must_equal(true)
  end

  it "reports an unreadable file with replace.py's message chain" do
    # replace.py re-raises the OpenError as a NEW exception; basic.py's
    # fail_json then joins that text to its direct cause with
    # _text_utils.concat_message (trailing punctuation stripped, ": "
    # between), so the crash brief names both the task's reason and the
    # OSError's own Python str() (issue #2647, live-verified against
    # 2.21.6 as a non-root task on a 0000 file).
    path = fresh_file("unreadable.txt", "alpha\nbeta\n")
    File.chmod(path, 0o000)
    # Root ignores the mode bits; the podman non-root row covers the case
    # there, so skip rather than assert against a readable file.
    return if File::Info.readable?(path)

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

  it "treats a whitespace-only after/before as a real anchor" do
    after_path = fresh_file("space-after.txt", "Ax Bx Cx\n")
    PluginSpecHelper.run("replace", {"path" => after_path, "after" => " ", "regexp" => "x", "replace" => "Y"})
    File.read(after_path).must_equal("Ax BY CY\n")

    before_path = fresh_file("space-before.txt", "Ax Bx Cx\n")
    PluginSpecHelper.run("replace", {"path" => before_path, "before" => " ", "regexp" => "x", "replace" => "Y"})
    File.read(before_path).must_equal("AY BY Cx\n")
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
    path = File.join(replace_dir, "crlf.txt")
    File.write(path, "a\r\nb\rc\n")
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

  it "fails empty and whitespace encoding with the trimmed unknown-encoding crash text" do
    path = fresh_file("encoding-empty.txt", "a\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a", "replace" => "b", "encoding" => ""})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: unknown encoding:")

    spaced = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "a", "replace" => "b", "encoding" => " "})
    spaced["msg"].as_s.must_equal("Task failed: Module failed: unknown encoding:")
  end

  it "accepts a codec name padded with spaces like CPython's lookup" do
    path = File.join(replace_dir, "padded-codec.txt")
    File.write(path, "caf".to_slice + Bytes[0xe9] + "=1".to_slice)
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "=1", "replace" => "=2", "encoding" => " latin-1 "})
    result["changed"].as_bool.must_equal(true)
    File.read(path).to_slice[3].must_equal(0xe9)
  end

  it "reports CPython's ASCII decode and encode errors" do
    undecodable = File.join(replace_dir, "ascii-decode.txt")
    File.write(undecodable, "caf".to_slice + Bytes[0xe9] + " a\n".to_slice)
    decode_result = PluginSpecHelper.run("replace", {"path" => undecodable, "regexp" => "a", "replace" => "b", "encoding" => "ascii"})
    decode_result["failed"].as_bool.must_equal(true)
    decode_result["msg"].as_s.must_equal(
      "Task failed: Module failed: 'ascii' codec can't decode byte 0xe9 in position 3: ordinal not in range(128)")

    encodable = fresh_file("ascii-encode.txt", "a\n")
    encode_result = PluginSpecHelper.run("replace", {"path" => encodable, "regexp" => "a", "replace" => "é", "encoding" => "ascii"})
    encode_result["failed"].as_bool.must_equal(true)
    encode_result["msg"].as_s.must_equal(
      "Task failed: Module failed: 'ascii' codec can't encode character '\\xe9' in position 0: ordinal not in range(128)")
    File.read(encodable).must_equal("a\n")
  end

  it "strips a UTF-8 BOM on read and writes one on UTF-8-SIG output" do
    no_bom = fresh_file("sig-write.txt", "foo\n")
    result = PluginSpecHelper.run("replace", {"path" => no_bom, "regexp" => "foo", "replace" => "bar", "encoding" => "utf-8-sig"})
    result["changed"].as_bool.must_equal(true)
    File.read(no_bom).to_slice.hexstring.must_equal("efbbbf6261720a")

    with_bom = File.join(replace_dir, "sig-read.txt")
    File.write(with_bom, Bytes[0xef, 0xbb, 0xbf, 0x66, 0x6f, 0x6f, 0x0a])
    read_result = PluginSpecHelper.run("replace", {"path" => with_bom, "regexp" => "\\ufefffoo", "replace" => "bar", "encoding" => "utf-8-sig"})
    read_result["changed"].as_bool.must_equal(false)
    File.read(with_bom).to_slice.hexstring.must_equal("efbbbf666f6f0a")
  end

  it "rejects an invalid numeric symbolic mode with basic.py's failure shape" do
    path = fresh_file("bad-mode.txt", "abc\n")
    result = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "nomatch", "replace" => "x", "mode" => "888"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: 888")
    result["path"].as_s.must_equal(path)
  end

  it "applies compound, copy and umask-aware symbolic modes like basic.py" do
    compound = fresh_file("mode-compound.txt", "abc\n")
    File.chmod(compound, 0o600)
    PluginSpecHelper.run("replace", {"path" => compound, "regexp" => "nomatch", "replace" => "x", "mode" => "u=rw-x+X,g=r-x+X,o=r-x+X"})
    (File.info(compound).permissions.value & 0o777).must_equal(0o644)

    copied = fresh_file("mode-copy.txt", "abc\n")
    File.chmod(copied, 0o640)
    PluginSpecHelper.run("replace", {"path" => copied, "regexp" => "nomatch", "replace" => "x", "mode" => "g=u,o=g"})
    (File.info(copied).permissions.value & 0o777).must_equal(0o666)

    umasked = fresh_file("mode-umask.txt", "abc\n")
    File.chmod(umasked, 0o600)
    result = PluginSpecHelper.run("replace", {"path" => umasked, "regexp" => "nomatch", "replace" => "x", "mode" => "+w"}, umask: 0o022)
    result["changed"].as_bool.must_equal(false)
    (File.info(umasked).permissions.value & 0o777).must_equal(0o600)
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
    (File.info(real).permissions.value & 0o777).must_equal(0o644)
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
    skip "root bypasses directory permission checks" if LibC.getuid == 0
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
      (File.info(path).permissions.value & 0o777).must_equal(0o644)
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

    repr = PluginSpecHelper.run("replace", {"path" => path, "regexp" => "abc", "replace" => "xyz", "validate" => "sh -c 'test -f \"$1\"' -- %r # %%s"})
    repr["failed"]?.must_be_nil
    repr["changed"].as_bool.must_equal(true)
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
