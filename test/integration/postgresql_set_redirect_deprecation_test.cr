require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# community.postgresql 4.2.0's meta/runtime.yml deprecates postgresql_set in
# favor of postgresql_alter_system (removal_version 5.0.0). ansible-core
# prints the plugin loader's load-time record_deprecation block for it:
#
#   [WARNING]: Deprecation warnings can be disabled by setting
#   `deprecation_warnings=False` in ansible.cfg.
#   [DEPRECATION WARNING]: community.postgresql.postgresql_set has been
#   deprecated. Use postgresql_alter_system instead. This feature will be
#   removed from collection 'community.postgresql' version 5.0.0.
#   Origin: <unknown>
#
#   community.postgresql.postgresql_set
#
# The dirkcaumueller.postgresql role writes the bare `postgresql_set:` for its
# "Pre-configure postgresql" task. Its loader resolves that spelling to the
# collection FQCN and the rebuilt name loses the YAML tag, so the Origin is the
# position-less `<unknown>` form with the resolved FQCN as its excerpt (same
# shape as the bare `mysql_db:` block, issue #973).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private TRAILER_LINE = "[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg."

private DEPRECATION_LINE = "[DEPRECATION WARNING]: community.postgresql.postgresql_set has been deprecated. " \
                           "Use postgresql_alter_system instead. " \
                           "This feature will be removed from collection 'community.postgresql' version 5.0.0."

# redirect_deprecation_text returns the text WITHOUT the console
# [DEPRECATION WARNING]: prefix (ResultDisplay adds it).
private TABLE_TEXT = DEPRECATION_LINE.sub("[DEPRECATION WARNING]: ", "")

private def run_play(task_lines : Array(String)) : {Bool, String}
  playbook = PluginSpecHelper.tmp_path("postgresql-set-deprecation.yml")
  body = [
    "- hosts: localhost",
    "  gather_facts: false",
    "  connection: local",
    "  tasks:",
  ] + task_lines
  File.write(playbook, body.join("\n") + "\n")
  output = IO::Memory.new
  # One real pipe for both streams (2>&1 in the shell): Process.run with
  # the same IO for output and error copies them through two pipes on
  # separate fibers, so the relative order of the two streams - which the
  # banner-ordering assertion below depends on - flips under load.
  status = Process.run("sh", ["-c", "exec \"$0\" \"$@\" 2>&1", BINARY, "-i", INVENTORY, playbook], output: output, input: IO::Memory.new)
  {status.success?, output.to_s}
end

describe "community.postgresql.postgresql_set deprecation" do
  it "prints the load-time block for the role's bare spelling, before the play banner" do
    success, output = run_play([
      "    - name: Pre-configure postgresql",
      "      postgresql_set:",
      "        name: shared_buffers",
      "        value: 128MB",
      "      when: false",
    ])
    success.must_equal(true, output)
    output.scan(TRAILER_LINE).size.must_equal(1)
    output.scan(DEPRECATION_LINE).size.must_equal(1)
    output.includes?("Origin: <unknown>\n\ncommunity.postgresql.postgresql_set").must_equal(true, output)
    trailer_idx = output.index!(TRAILER_LINE)
    play_idx = output.index!("PLAY [localhost]")
    (trailer_idx < play_idx).must_equal(true, output)
  end

  it "resolves the bare spelling onto the collection FQCN" do
    Krikri::PlaybookParser.redirect_deprecation_fqcn("postgresql_set").must_equal("community.postgresql.postgresql_set")
  end

  it "warns for the as-written FQCN spelling too" do
    Krikri::PlaybookParser.redirect_deprecation_text("community.postgresql.postgresql_set").must_equal(TABLE_TEXT)
    Krikri::PlaybookParser.redirect_deprecation_fqcn("community.postgresql.postgresql_set").must_equal("community.postgresql.postgresql_set")
  end

  it "warns for builtin and legacy dotted spellings through the redirect hop" do
    %w[ansible.builtin.postgresql_set ansible.legacy.postgresql_set].each do |spelling|
      Krikri::PlaybookParser.redirect_deprecation_text(spelling).must_equal(TABLE_TEXT)
      Krikri::PlaybookParser.redirect_deprecation_fqcn(spelling).must_equal("community.postgresql.postgresql_set")
    end
    success, output = run_play([
      "    - name: builtin dotted probe",
      "      ansible.builtin.postgresql_set:",
      "        name: shared_buffers",
      "      when: false",
    ])
    success.must_equal(true, output)
    output.includes?(DEPRECATION_LINE).must_equal(true, output)
    output.includes?("Origin: <unknown>\n\ncommunity.postgresql.postgresql_set").must_equal(true, output)
  end

  it "keeps the loader's unpunctuated msg in the result entry" do
    entry = Krikri::PlaybookParser.redirect_deprecation_result_entry("community.postgresql.postgresql_set")
    flunk("no deprecations result entry for postgresql_set") unless entry
    entry = entry.not_nil!
    entry["msg"].as_s.must_equal(
      "community.postgresql.postgresql_set has been deprecated. Use postgresql_alter_system instead.")
    entry["collection_name"].as_s.must_equal("community.postgresql")
    entry["version"].as_s.must_equal("5.0.0")
    entry["deprecator"]["resolved_name"].as_s.must_equal("community.postgresql")
    entry["deprecator"]["type"].as_s?.must_equal(nil)
  end

  it "does not warn for the replacement module" do
    success, output = run_play([
      "    - name: replacement probe",
      "      community.postgresql.postgresql_alter_system:",
      "        name: shared_buffers",
      "      when: false",
    ])
    success.must_equal(true, output)
    output.includes?(TRAILER_LINE).must_equal(false)
    output.includes?("[DEPRECATION WARNING]").must_equal(false)
  end
end
