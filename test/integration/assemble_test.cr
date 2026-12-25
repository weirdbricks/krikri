require "../minitest_helper"
require "file_utils"
require "digest/sha1"

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def as_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

describe "assemble plugin" do
  it "concatenates fragments in alphabetical order" do
    src = as_path("assemble_src")
    dest = as_path("assemble_dest.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "10-first"), "first\n")
    File.write(File.join(src, "20-second"), "second\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("first\nsecond\n")
  end

  it "is idempotent when dest already matches the assembled content" do
    src = as_path("assemble_src_idem")
    dest = as_path("assemble_dest_idem.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "inserts delimiter: between fragments" do
    src = as_path("assemble_src_delim")
    dest = as_path("assemble_dest_delim.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one")
    File.write(File.join(src, "b"), "two")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "delimiter" => "---"})

    File.read(dest).must_equal("one\n---\ntwo")
  end

  it "filters fragments by regexp:" do
    src = as_path("assemble_src_regexp")
    dest = as_path("assemble_dest_regexp.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "keep.conf"), "keep\n")
    File.write(File.join(src, "skip.txt"), "skip\n")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "regexp" => "\\.conf$"})

    File.read(dest).must_equal("keep\n")
  end

  it "skips hidden fragments when ignore_hidden: true" do
    src = as_path("assemble_src_hidden")
    dest = as_path("assemble_dest_hidden.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, ".hidden"), "hidden\n")
    File.write(File.join(src, "visible"), "visible\n")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "ignore_hidden" => "true"})

    File.read(dest).must_equal("visible\n")
  end

  # Issue #931: on the controller-side remote_src branch the assemble ACTION
  # plugin consumes ignore_hidden itself as plain Python truthiness and strips
  # it before delegating to the copy module, so a non-boolean value never
  # reaches any type: bool conversion and any non-empty string skips dotfiles
  # - real Ansible assembles and reports changed (live-verified vs 2.19.11).
  it "accepts a non-boolean ignore_hidden when remote_src is falsy" do
    src = as_path("assemble_src_ignore_hidden_bad")
    dest = as_path("assemble_dest_ignore_hidden_bad.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, ".hidden"), "hidden\n")
    File.write(File.join(src, "visible"), "visible\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "remote_src" => "false", "ignore_hidden" => "judtft"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("visible\n")
  end

  # Same branch, spelled as a STRING "false": the action plugin's truthiness
  # test still sees a non-empty string, so dotfiles are skipped - unlike the
  # module path below, where check_type_bool turns it into a real False.
  it "treats a string 'false' ignore_hidden as truthy on the controller-side branch" do
    src = as_path("assemble_src_ignore_hidden_string_false")
    dest = as_path("assemble_dest_ignore_hidden_string_false.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, ".hidden"), "hidden\n")
    File.write(File.join(src, "visible"), "visible\n")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "remote_src" => "false", "ignore_hidden" => "false"})

    File.read(dest).must_equal("visible\n")
  end

  # ...while the module path (default/true remote_src) really does hand
  # ignore_hidden to assemble.py's own argument spec, where the strict
  # type: bool conversion fails the task.
  it "rejects a non-boolean ignore_hidden on the module path" do
    src = as_path("assemble_src_ignore_hidden_bad_module")
    dest = as_path("assemble_dest_ignore_hidden_bad_module.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "visible"), "visible\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "ignore_hidden" => "judtft"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'ignore_hidden' is of type str")
  end

  # ...and there a string "false" converts to a real False, so dotfiles stay.
  it "includes hidden fragments when a string 'false' ignore_hidden takes the module path" do
    src = as_path("assemble_src_ignore_hidden_string_false_module")
    dest = as_path("assemble_dest_ignore_hidden_string_false_module.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, ".hidden"), "hidden\n")
    File.write(File.join(src, "visible"), "visible\n")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "ignore_hidden" => "false"})

    File.read(dest).must_equal("hidden\nvisible\n")
  end

  it "writes a timestamped backup when backup: true and dest changes" do
    src = as_path("assemble_src_backup")
    dest = as_path("assemble_dest_backup.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(dest, "old content\n")
    File.write(File.join(src, "a"), "new content\n")

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "backup" => "true"})

    backup_file = result["backup_file"].as_s
    backup_file.wont_be_empty
    File.read(backup_file).must_equal("old content\n")
  end

  # Ansible's backup_local copies with shutil.copy2, so a backup keeps the
  # destination's own mode: a 0600 dest leaves a 0600 backup, never one
  # created at the plugin process's umask default (live-verified vs 2.21.6
  # - the kpg harness diffs the workdir's modes between the engines).
  it "keeps the destination's mode on the backup file" do
    src = as_path("assemble_src_backup_mode")
    dest = as_path("assemble_dest_backup_mode.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(dest, "old content\n")
    File.chmod(dest, 0o600)
    File.write(File.join(src, "a"), "new content\n")

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "backup" => "true"})

    backup_file = result["backup_file"].as_s
    backup_file.wont_be_empty
    (File.info(backup_file).permissions.value & 0o777).must_equal(0o600)
  end

  it "fails when src doesn't exist" do
    result = PluginSpecHelper.run("assemble", {"src" => as_path("no-such-dir"), "dest" => as_path("irrelevant.conf")})

    result["failed"].as_bool.must_equal(true)
  end

  it "reports a SHA1 checksum (Ansible's own checksum:, not MD5) plus an md5sum: for back-compat" do
    src = as_path("assemble_src_checksum")
    dest = as_path("assemble_dest_checksum.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "content\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result["checksum"].as_s.must_equal(Digest::SHA1.hexdigest("content\n"))
    result["checksum"].as_s.size.must_equal(40)
    result["md5sum"].as_s.size.must_equal(32)
  end

  it "always reports msg: OK (Ansible never varies this message)" do
    src = as_path("assemble_src_msg")
    dest = as_path("assemble_dest_msg.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "same\n")
    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("OK")
  end

  it "passes validation and writes dest (validate: with %s)" do
    src = as_path("assemble_src_validate_ok")
    dest = as_path("assemble_dest_validate_ok.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "value=1\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "validate" => "grep -q '^value=1' %s"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("value=1\n")
  end

  it "fails validation and leaves dest untouched" do
    src = as_path("assemble_src_validate_fail")
    dest = as_path("assemble_dest_validate_fail.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "value=BAD\n")
    File.write(dest, "original\n")

    # A validator that rejects the content by exiting non-zero. NOT
    # `! grep -q BAD %s`: ansible execs `validate:` with no shell (see
    # PluginHelpers::ValidateCommand), so `!` would be the command name and
    # the task would fail with "Error executing command." instead.
    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "validate" => "grep -q '^value=1$' %s"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("failed to validate")
    File.read(dest).must_equal("original\n")
  end

  it "fails when validate: does not contain %s" do
    src = as_path("assemble_src_validate_nos")
    dest = as_path("assemble_dest_validate_nos.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "value=1\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "validate" => "/bin/true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("validate must contain %s")
  end

  it "applies owner/group/mode and reports add_path_info stat fields" do
    src = as_path("assemble_src_attrs")
    dest = as_path("assemble_dest_attrs.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "x\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "mode" => "0640"})

    result["mode"].as_s.must_equal("0640")
    result["uid"].as_i64.must_equal(File.info(dest, follow_symlinks: false).owner_id.to_i64)
    result["state"].as_s.must_equal("file")
  end

  # assemble.py has no --diff support: on the module path (remote_src
  # absent/truthy) real Ansible prints no diff block even when dest is
  # created (live-verified vs 2.21.6).
  it "omits the diff key on the module path even with --diff" do
    src = as_path("assemble_src_diff_module")
    dest = as_path("assemble_dest_diff_module.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["diff"]?.must_be_nil
  end

  # The remote_src-falsy controller-side branch delegates to the copy
  # module after _get_diff_data, so that path does carry a diff.
  it "keeps the diff key on the remote_src false action-plugin branch" do
    src = as_path("assemble_src_diff_action")
    dest = as_path("assemble_dest_diff_action.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "remote_src" => "false", "_ansible_diff" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["diff"]?.nil?.must_equal(false)
  end

  # Real's assemble action assembles the fragments into a controller-side
  # tempfile.mkstemp file and only then hands it to the copy module, so
  # _get_diff_data heads the after side with THAT staging path
  # (~/.ansible/tmp/ansible-local-<pid><rnd>/tmp<rnd>), never with dest;
  # a not-yet-existing dest gets an empty `before` and no before_header at
  # all, which the callback prints as a bare `--- before` (live-verified
  # vs 2.21.6, issue #1536).
  it "diff heads the action-plugin branch's after side with the staged temp path" do
    src = as_path("assemble_src_diff_staged")
    dest = as_path("assemble_dest_diff_staged.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "remote_src" => "false", "_ansible_diff" => "true"})

    diff = result["diff"].as_h
    diff["before"].as_s.must_equal("")
    diff.has_key?("before_header").must_equal(false)
    diff["after"].as_s.must_equal("one\n")
    staged = Regex.escape(Path.home.to_s) + "/\\.ansible/tmp/ansible-local-\\d+[a-z0-9_]{8}/tmp[a-z0-9_]{8}"
    diff["after_header"].as_s.must_match(Regex.new("\\A#{staged}\\z"))
  end

  it "keeps dest as the before header and the controller staged path as the after header" do
    src = as_path("assemble_src_diff_existing")
    dest = as_path("assemble_dest_diff_existing.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.write(dest, "old\n")

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "remote_src" => "false", "_ansible_diff" => "true"})

    diff = result["diff"].as_h
    diff["before_header"].as_s.must_equal(dest)
    diff["before"].as_s.must_equal("old\n")
    diff["after"].as_s.must_equal("one\n")
    diff["after_header"].as_s.wont_equal(dest)
  end

  # The kpg harness compares a `--check --diff` run's console bytes, and
  # that header is a per-run value no engine can reproduce: Ansible stages
  # the fragments into a tempfile.mkstemp FILE directly in DEFAULT_LOCAL_TMP,
  # so two runs of real Ansible disagree on it exactly the same way (issue
  # #1539). What a mask CAN anchor on is its shape - and it is file-shaped,
  # ending at the `tmp<rnd>` component, unlike a template: diff's header,
  # which names the staged directory AND the source's basename below it.
  it "prints a file-shaped staged after header on a check-mode --diff run" do
    playbook = as_path("assemble_check_diff.yml")
    src = as_path("assemble_check_diff_src")
    dest = as_path("assemble_check_diff_dest.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.assemble:
              src: #{src}
              dest: #{dest}
              remote_src: "false"
      YAML
    engine = File.expand_path("../../bin/krikri-playbook", __DIR__)
    inventory = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)

    output = IO::Memory.new
    status = Process.run(engine, ["-i", inventory, "--check", "--diff", playbook], output: output, error: output)

    status.success?.must_equal(true, output.to_s)
    File.exists?(dest).must_equal(false)
    text = output.to_s
    text.must_include("--- before\n")
    text.wont_include("--- before: #{dest}")
    text.must_include("+one\n")

    header = text.lines.find!(&.starts_with?("+++ after: "))
    staged = Regex.escape(Path.home.to_s) + "/\\.ansible/tmp/ansible-local-\\d+[a-z0-9_]{8}/tmp[a-z0-9_]{8}"
    header.must_match(Regex.new("\\A\\+\\+\\+ after: #{staged}\\z"))
    header.ends_with?('/').must_equal(false)
  end

  # TaskExecutor#stage_assemble_dir decides the staged path on the
  # CONTROLLER and passes it along: the plugin binary runs on the target
  # for an ssh connection, where ~ is a different home than the one real
  # Ansible's diff header names.
  it "uses the controller-supplied staged path when the executor provides one" do
    src = as_path("assemble_src_diff_supplied")
    dest = as_path("assemble_dest_diff_supplied.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)
    staged = "/root/.ansible/tmp/ansible-local-1234abcdefgh/tmpijklmnop"

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "remote_src" => "false",
                                               "_ansible_diff" => "true", "__assemble_staged_path" => staged})

    diff = result["diff"].as_h
    diff["after_header"].as_s.must_equal(staged)
  end

  # assemble's diff is the copy action's _get_diff_data payload, so a
  # fragment holding a NUL byte is reported with the src_binary skip marker
  # instead of its raw content - real prints "diff skipped: source file
  # appears to be binary" and the registered diff is
  # {"before": "", "src_binary": 1} (live-verified vs 2.21.6). Raw bytes
  # would not even survive the plugin's JSON wire.
  it "reports a binary fragment with the src_binary skip marker" do
    src = as_path("assemble_src_diff_binary")
    dest = as_path("assemble_dest_diff_binary.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "a\n\x00b\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "remote_src" => "false", "_ansible_diff" => "true"})

    diff = result["diff"]
    diff.as_h.keys.must_equal(["before", "src_binary"])
    diff["before"].as_s.must_equal("")
    diff["src_binary"].as_i.must_equal(1)
  end

  # Issue #2533: real inserts a linesep between fragments whenever the
  # previous fragment did not end with one (assemble_from_fragments'
  # add_newline), even with no delimiter - fragments "one"/"two" assemble
  # to "one\ntwo", never "onetwo" (live-verified vs 2.21.6).
  it "inserts a newline between fragments that lack a trailing newline" do
    src = as_path("assemble_src_addnewline")
    dest = as_path("assemble_dest_addnewline.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one")
    File.write(File.join(src, "b"), "two")
    File.write(File.join(src, "c"), "three\n")
    File.write(File.join(src, "d"), "four")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("one\ntwo\nthree\nfour")
    # Idempotent rerun converges on that same content.
    rerun = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})
    rerun["changed"].as_bool.must_equal(false)
  end

  # Issue #2533: an empty fragment still counts as a fragment - it earns
  # the newline its (missing) trailing newline demands, so "one\n"/""/"three\n"
  # assemble to "one\n\nthree\n" (live-verified vs 2.21.6).
  it "keeps an empty fragment's newline" do
    src = as_path("assemble_src_emptyfrag")
    dest = as_path("assemble_dest_emptyfrag.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.write(File.join(src, "b"), "")
    File.write(File.join(src, "c"), "three\n")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    File.read(dest).must_equal("one\n\nthree\n")
  end

  # Issue #2533: the delimiter is decoded with codecs.escape_decode, so a
  # literal "\\n" in the delimiter becomes a real newline - and the decode
  # runs again at every later fragment boundary (delimit_me loop).
  it "escape-decodes the delimiter like real" do
    src = as_path("assemble_src_delimesc")
    dest = as_path("assemble_dest_delimesc.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one")
    File.write(File.join(src, "b"), "two")
    File.write(File.join(src, "c"), "three")
    File.delete(dest) if File.exists?(dest)

    PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "delimiter" => "###\\n###"})

    File.read(dest).must_equal("one\n###\n###\ntwo\n###\n###\nthree")
  end

  # Issue #2533: an invalid regexp fails the task with real's wording
  # instead of assembling every fragment (live-verified vs 2.21.6).
  it "fails on an invalid regexp" do
    src = as_path("assemble_src_badregexp")
    dest = as_path("assemble_dest_badregexp.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest, "regexp" => "["})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid Regexp (unterminated character set at position 0) in \"[\"")
    File.exists?(dest).must_equal(false)
  end

  # Issue #2533: a validate: that runs successfully rides the result as
  # the `validation:` dict real sets (rc/stdout/stderr).
  it "reports the validation dict on success" do
    src = as_path("assemble_src_validation_key")
    dest = as_path("assemble_dest_validation_key.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "v=1\n")
    File.delete(dest) if File.exists?(dest)

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "validate" => "grep -q '^v=1' %s"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    validation = result["validation"].as_h
    validation["rc"].as_i.must_equal(0)
    validation["stdout"].as_s.must_equal("")
    validation["stderr"].as_s.must_equal("")
  end

  # Issue #2533: basic.py's set_fs_attributes_if_different runs at
  # module-exit in check mode too, so a mode-only drift reports changed
  # and an unresolvable owner:/mode: fails even under --check
  # (live-verified vs 2.21.6).
  it "reports mode drift as changed in check mode" do
    src = as_path("assemble_src_checkmode_mode")
    dest = as_path("assemble_dest_checkmode_mode.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "same\n")
    File.write(dest, "same\n")
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "mode" => "0600", "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    (File.info(dest).permissions.value & 0o777).must_equal(0o644)
  end

  it "fails an unresolvable owner in check mode" do
    src = as_path("assemble_src_checkmode_owner")
    dest = as_path("assemble_dest_checkmode_owner.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "same\n")
    File.write(dest, "same\n")
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "owner" => "nonexistent-user-xyz123", "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user nonexistent-user-xyz123")
    result["path"].as_s.must_equal(dest)
  end

  it "fails a bad symbolic mode" do
    src = as_path("assemble_src_badmode")
    dest = as_path("assemble_dest_badmode.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "x\n")
    File.write(dest, "old\n")
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "mode" => "bogusmode"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: bogusmode")
  end

  it "replaces an existing symlink dest atomically instead of writing through it" do
    src = as_path("assemble_src_symlink")
    target = as_path("assemble_symlink_target.conf")
    dest = as_path("assemble_symlink_dest.conf")
    FileUtils.rm_rf(src)
    File.delete(dest) if File.symlink?(dest) || File.exists?(dest)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "new\n")
    File.write(target, "old\n")
    File.symlink(target, dest)

    result = PluginSpecHelper.run("assemble", {"src" => src, "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.symlink?(dest).must_equal(false)
    File.read(dest).must_equal("new\n")
    File.read(target).must_equal("old\n")
  end

  it "expands $VARS in module-path src and dest" do
    dir = as_path("assemble_env_paths")
    src = File.join(dir, "src")
    dest = File.join(dir, "out.txt")
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "env\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => "$KRIKRI_ASSEMBLE_SPEC_DIR/src", "dest" => "$KRIKRI_ASSEMBLE_SPEC_DIR/out.txt"},
      env: {"KRIKRI_ASSEMBLE_SPEC_DIR" => dir})

    result["failed"]?.must_be_nil
    result["src"].as_s.must_equal(src)
    result["dest"].as_s.must_equal(dest)
    File.read(dest).must_equal("env\n")
  end

  it "expands ~ in module-path src and dest" do
    home = as_path("assemble_home")
    src = File.join(home, "frags")
    dest = File.join(home, "out.txt")
    FileUtils.rm_rf(home)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "tilde\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => "~/frags", "dest" => "~/out.txt"}, env: {"HOME" => home})

    result["failed"]?.must_be_nil
    File.read(dest).must_equal("tilde\n")
  end

  it "ignores a falsy non-string delimiter on the delegated branch" do
    src = as_path("assemble_src_falsy_delim")
    dest = as_path("assemble_falsy_delim.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.write(File.join(src, "b"), "two\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "remote_src" => "false",
       "delimiter" => Krikri::NON_STRING_PARAM_PREFIX + "false"})

    result["failed"]?.must_be_nil
    File.read(dest).must_equal("one\ntwo\n")
  end

  it "fails a truthy non-string delegated delimiter once a second fragment is reached" do
    src = as_path("assemble_src_truthy_delim")
    dest = as_path("assemble_truthy_delim.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "one\n")
    File.write(File.join(src, "b"), "two\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "remote_src" => "false",
       "delimiter" => Krikri::NON_STRING_PARAM_PREFIX + "50"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: a bytes-like object is required, not '_AnsibleTaggedInt'")
    File.exists?(dest).must_equal(false)
  end

  it "reports Python's %-format wording for a bad validate:" do
    src = as_path("assemble_src_validate_pct")
    dest = as_path("assemble_validate_pct.conf")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "x\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "validate" => "true %c %s"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: %c requires int or char")
  end

  it "removes a staged src tree even when the task fails" do
    src = as_path("assemble_staged_cleanup")
    dest = as_path("assemble_staged_cleanup_dest")
    FileUtils.rm_rf(src)
    FileUtils.rm_rf(dest)
    Dir.mkdir_p(src)
    Dir.mkdir_p(dest)
    File.write(File.join(src, "a"), "x\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => dest, "__cleanup_after_assemble" => "true"})

    result["failed"].as_bool.must_equal(true)
    Dir.exists?(src).must_equal(false)
  end

  it "crashes the module on a refused chmod like basic.py" do
    skip "chmod on procfs always succeeds when running as root" if PluginSpecHelper.running_as_root?
    skip "procfs fixture unavailable" unless File.exists?("/proc/sys/kernel/ostype")
    src = as_path("assemble_src_chmod_probe")
    FileUtils.rm_rf(src)
    Dir.mkdir_p(src)
    File.write(File.join(src, "a"), "Linux\n")

    result = PluginSpecHelper.run("assemble",
      {"src" => src, "dest" => "/proc/sys/kernel/ostype", "mode" => "0600"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 1] Operation not permitted: b'/proc/sys/kernel/ostype'")
  end
end
