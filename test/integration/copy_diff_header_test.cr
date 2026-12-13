require "../minitest_helper"
require "file_utils"

# Issue #783: copy's --diff `+++ after:` header. Ansible's copy ACTION
# plugin builds the diff itself (_get_diff_data) and sets after_header to
# the CONTROLLER src path for a src: file copy and to the dest path only
# for inline content:. krikri computed every copy diff inside the module
# with after: <dest>, and the src: path (which runs through
# handle_file_copy) produced no diff payload at all on a local connection
# - where real still prints the diff, because the action plugin runs
# there too.
describe "copy diff headers" do
  # The copy action's content staging file: tempfile.mkstemp(prefix='.') in
  # DEFAULT_LOCAL_TMP (`~/.ansible/tmp/ansible-local-<pid><rnd>/.<rnd>`).
  private def staged_content_tempfile_pattern : Regex
    staged = Regex.escape(Path.home.to_s) + "/\\.ansible/tmp/ansible-local-\\d+[a-z0-9_]{8}/\\.[a-z0-9_]{8}"
    Regex.new("\\A#{staged}\\z")
  end

  it "headers the after side with the controller src path when a src file was inlined" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-inlined")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "a.txt")
    File.write(src, "hello")
    dest = File.join(dir, "dest.txt")

    result = PluginSpecHelper.run("copy", {
      "content"                 => "hello",
      "dest"                    => dest,
      "__original_src_path"     => src,
      "__original_src_basename" => "a.txt",
      "_ansible_diff"           => "true",
    })

    # _get_diff_data emits a one-entry LIST and carries NO before_header
    # at all when the dest did not exist yet (live-verified vs 2.19.11
    # and 2.21.6); the "before: "/"after: " prefixes are the callback's.
    diff = result["diff"].as_a.first.as_h
    diff["after_header"].as_s.must_equal(src.to_s)
    diff.has_key?("before_header").must_equal(false)
  end

  it "keeps the dest path as after_header for an inline content copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-content")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "dest.txt")

    result = PluginSpecHelper.run("copy", {
      "content"       => "hello",
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["after_header"].as_s.must_equal(dest.to_s)
    diff.has_key?("before_header").must_equal(false)
  end

  # _get_diff_data only uses the dest as after_header when the task's
  # content VALUE is truthy; an empty string falls through to its source,
  # the mkstemp'd content tempfile, so real heads the after side with
  # that file's path instead (live-verified vs 2.21.6, issue #2050).
  it "heads the after side with a staged dotfile for an empty-string content copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-empty-content")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "dest.txt")
    File.write(dest, "kpg read-only dest\n")

    result = PluginSpecHelper.run("copy", {
      "content"       => "",
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["before_header"].as_s.must_equal(dest.to_s)
    diff["before"].as_s.must_equal("kpg read-only dest\n")
    diff["after"].as_s.must_equal("")
    diff["after_header"].as_s.must_match(staged_content_tempfile_pattern)
  end

  # The kpg shape that keeps re-filing this hunk (playbook
  # 000025-multi-copy-happy, issue #2073): the same empty-content copy in
  # CHECK mode against a pre-existing read-only dest, with the happy-path
  # extras the generator samples (follow, unsafe_writes, a validate command,
  # directory_mode). The header rule is unchanged by all of them - real
  # ansible still stages the content and heads the after side with that
  # file - and check mode must leave the dest's own bytes alone, since the
  # whole diff is computed before any write.
  it "heads the after side with a staged dotfile for a check-mode empty-content copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-check-empty-content")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "dest.txt")
    File.write(dest, "kpg locked dest\nsecond line\n")
    File.chmod(dest, 0o444)

    result = PluginSpecHelper.run("copy", {
      "content"             => "",
      "dest"                => dest,
      "directory_mode"      => "0755",
      "follow"              => "true",
      "unsafe_writes"       => "true",
      "validate"            => "/bin/true %s",
      "_ansible_check_mode" => "true",
      "_ansible_diff"       => "true",
    })

    result["changed"].as_bool.must_equal(true)
    diff = result["diff"].as_a.first.as_h
    diff["before_header"].as_s.must_equal(dest.to_s)
    diff["before"].as_s.must_equal("kpg locked dest\nsecond line\n")
    diff["after"].as_s.must_equal("")
    diff["after_header"].as_s.must_match(staged_content_tempfile_pattern)
    File.read(dest).must_equal("kpg locked dest\nsecond line\n")
    File.chmod(dest, 0o644)
  end

  # Same truthiness rule for the container branch: an EMPTY mapping/list is
  # falsy in Python, so real heads the after side with the staged tempfile
  # too, just as a truthy string keeps the dest.
  it "heads the after side with a staged dotfile for an empty-list content copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-empty-list")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "dest.json")
    File.write(dest, "old\n")

    result = PluginSpecHelper.run("copy", {
      "content"       => Krikri::NON_STRING_PARAM_PREFIX + "[]",
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["before_header"].as_s.must_equal(dest.to_s)
    diff["after"].as_s.must_equal("[]")
    diff["after_header"].as_s.must_match(staged_content_tempfile_pattern)
  end

  it "produces a src-path-headed diff for a src-file copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-file")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "a.txt")
    File.write(src, "hello")
    dest = File.join(dir, "dest.txt")

    result = PluginSpecHelper.run("copy", {
      "src"           => src,
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    # _get_diff_data emits a one-entry LIST and carries NO before_header
    # at all when the dest did not exist yet (live-verified vs 2.19.11
    # and 2.21.6); the "before: "/"after: " prefixes are the callback's.
    diff = result["diff"].as_a.first.as_h
    diff["after_header"].as_s.must_equal(src.to_s)
    diff.has_key?("before_header").must_equal(false)
    diff["before"].as_s.must_equal("")
    diff["after"].as_s.must_equal("hello")
  end

  it "headers the before side with the dest path when the dest already exists" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-existing")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "a.txt")
    File.write(src, "new")
    dest = File.join(dir, "dest.txt")
    File.write(dest, "old")

    result = PluginSpecHelper.run("copy", {
      "src"           => src,
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["before_header"].as_s.must_equal(dest.to_s)
    diff["after_header"].as_s.must_equal(src.to_s)
    diff["before"].as_s.must_equal("old")
  end

  it "still emits no diff payload for a remote_src copy" do
    dir = PluginSpecHelper.tmp_path("copy-diff-header-remote-src")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "a.txt")
    File.write(src, "hello")
    dest = File.join(dir, "dest.txt")

    result = PluginSpecHelper.run("copy", {
      "src"           => src,
      "dest"          => dest,
      "remote_src"    => "true",
      "_ansible_diff" => "true",
    })

    # remote_src runs the copy module directly, so its result carries no
    # diff key at all - no empty-list shape either (live-verified against
    # ansible-core 2.21.6's registered result for both file and directory
    # remote_src copies).
    result["diff"]?.must_be_nil
  end

  it "marks a binary source side with src_binary instead of its raw bytes" do
    dir = PluginSpecHelper.tmp_path("copy-diff-src-binary")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "blob.bin")
    File.write(src, "bin\u{0}lary")
    dest = File.join(dir, "dest.bin")

    result = PluginSpecHelper.run("copy", {
      "src"           => src,
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    # _get_diff_data replaces the source content with a src_binary marker
    # when it holds a NUL byte (live-verified vs 2.21.6). Raw binary bytes
    # in the diff JSON are not valid UTF-8 and killed the whole task
    # before the copy ran (issue #1064).
    diff = result["diff"].as_a.first.as_h
    diff["src_binary"].as_i64.must_equal(1)
    diff.has_key?("after").must_equal(false)
    diff.has_key?("after_header").must_equal(false)
    diff["before"].as_s.must_equal("")
  end

  it "marks a binary destination side with dst_binary and keeps the source content" do
    dir = PluginSpecHelper.tmp_path("copy-diff-dst-binary")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "dest.bin")
    File.write(dest, "old\u{0}dest")

    result = PluginSpecHelper.run("copy", {
      "content"       => "hello",
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["dst_binary"].as_i64.must_equal(1)
    diff.has_key?("before").must_equal(false)
    diff.has_key?("before_header").must_equal(false)
    diff["after"].as_s.must_equal("hello")
    diff["after_header"].as_s.must_equal(dest.to_s)
  end

  it "replaces an oversized source side with the src_larger marker" do
    dir = PluginSpecHelper.tmp_path("copy-diff-src-larger")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "big.txt")
    File.write(src, "a" * 104449)
    dest = File.join(dir, "dest.txt")

    result = PluginSpecHelper.run("copy", {
      "src"           => src,
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    # Past MAX_FILE_SIZE_FOR_DIFF (_get_diff_data's limit, the marker
    # stores the number the callback quotes), the content is dropped for
    # an src_larger marker - live-verified vs 2.21.6, where an .rpm copy
    # prints "diff skipped: source file size is greater than 104448".
    diff = result["diff"].as_a.first.as_h
    diff["src_larger"].as_i64.must_equal(104448)
    diff.has_key?("after").must_equal(false)
  end

  it "replaces an oversized destination side with the dst_larger marker" do
    dir = PluginSpecHelper.tmp_path("copy-diff-dst-larger")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "big.txt")
    File.write(dest, "a" * 104449)

    result = PluginSpecHelper.run("copy", {
      "content"       => "hello",
      "dest"          => dest,
      "_ansible_diff" => "true",
    })

    diff = result["diff"].as_a.first.as_h
    diff["dst_larger"].as_i64.must_equal(104448)
    diff.has_key?("before").must_equal(false)
    diff["after"].as_s.must_equal("hello")
  end
end
