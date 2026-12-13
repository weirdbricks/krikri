require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# community.digitalocean's meta/runtime.yml routing deprecates `digital_ocean`
# with no redirect at all (removal_version 2.0.0), so ansible-core 2.21.6
# prints the plugin loader's own load-time record_deprecation text for the
# RESOLVED FQCN (live-verified with the jasonheecs.digitalocean role, in
# --check, tmp paths masked):
#
#   [WARNING]: Deprecation warnings can be disabled by setting
#   `deprecation_warnings=False` in ansible.cfg.
#   [DEPRECATION WARNING]: community.digitalocean.digital_ocean has been
#   deprecated. see plugin documentation for details. This feature will be
#   removed from collection 'community.digitalocean' version 2.0.0.
#   Origin: <unknown>
#
#   community.digitalocean.digital_ocean
#
# - the collection itself carries no `redirect` for the name, which is why
#   the redirect-deprecation table missed it (issue #2253);
# - the role writes the BARE `digital_ocean:`, which real's loader resolves
#   through ansible_builtin_runtime.yml onto the collection's module. A
#   rebuilt name loses the module-name string's YAML tag, so the Origin is
#   the position-less `<unknown>` form with that FQCN as its whole excerpt
#   (same shape as the bare `mysql_db:` block, issue #973);
# - the block prints at task-load time, before the PLAY banner, and even
#   when the play never reaches the task;
# - the collection's warning_text has no trailing period: Display's
#   join_sentences adds it before the removal tail, so the console line says
#   "...for details. This feature..." while the loader's own msg (the
#   `deprecations` result entry) has none.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private TRAILER_LINE = "[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg."

private DEPRECATION_LINE = "[DEPRECATION WARNING]: community.digitalocean.digital_ocean has been deprecated. " \
                           "see plugin documentation for details. " \
                           "This feature will be removed from collection 'community.digitalocean' version 2.0.0."

# `tasks` are task lines already indented for the play's `tasks:` list.
private def run_play(tasks : Array(String)) : {Bool, String}
  playbook = File.tempname("digital-ocean-deprecation", ".yml")
  body = [
    "- hosts: localhost",
    "  gather_facts: false",
    "  connection: local",
    "  tasks:",
  ] + tasks
  File.write(playbook, body.join("\n") + "\n")
  output = IO::Memory.new
  # One real pipe for both streams (2>&1 in the shell): Process.run with
  # the same IO for output and error copies them through two pipes on
  # separate fibers, so the relative order of the two streams - which the
  # banner-ordering assertion below depends on - flips under load.
  status = Process.run("sh", ["-c", "exec \"$0\" \"$@\" 2>&1", BINARY, "-i", INVENTORY, playbook], output: output, input: IO::Memory.new)
  {status.success?, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "community.digitalocean.digital_ocean deprecation" do
  it "prints the load-time block for the role's bare spelling, before the play banner" do
    success, output = run_play([
      "    - name: Register SSH key",
      "      digital_ocean:",
      "        state: present",
      "        command: ssh",
      "        name: Ansible SSH Key",
      "      when: false",
    ])
    success.must_equal(true, output)
    output.scan(TRAILER_LINE).size.must_equal(1)
    output.scan(DEPRECATION_LINE).size.must_equal(1)
    # The bare spelling loses the YAML tag, so the block is position-less
    # with the resolved FQCN as its excerpt.
    output.includes?("Origin: <unknown>\n\ncommunity.digitalocean.digital_ocean").must_equal(true, output)
    trailer_idx = output.index!(TRAILER_LINE)
    play_idx = output.index!("PLAY [localhost]")
    (trailer_idx < play_idx).must_equal(true, output)
  end

  it "resolves the bare spelling onto the collection FQCN" do
    Krikri::PlaybookParser.redirect_deprecation_fqcn("digital_ocean").must_equal("community.digitalocean.digital_ocean")
  end

  it "warns for the as-written FQCN spelling too" do
    Krikri::PlaybookParser.redirect_deprecation_text("community.digitalocean.digital_ocean").must_equal(DEPRECATION_LINE.lchop("[DEPRECATION WARNING]: "))
    Krikri::PlaybookParser.redirect_deprecation_fqcn("community.digitalocean.digital_ocean").must_equal("community.digitalocean.digital_ocean")
  end

  it "keeps the loader's unpunctuated msg in the result entry" do
    entry = Krikri::PlaybookParser.redirect_deprecation_result_entry("community.digitalocean.digital_ocean")
    flunk("no deprecations result entry for digital_ocean") unless entry
    entry = entry.not_nil!
    entry["msg"].as_s.must_equal(
      "community.digitalocean.digital_ocean has been deprecated. see plugin documentation for details")
    entry["collection_name"].as_s.must_equal("community.digitalocean")
    entry["version"].as_s.must_equal("2.0.0")
  end

  it "does not warn for other community.digitalocean modules" do
    success, output = run_play([
      "    - name: unrelated module",
      "      community.digitalocean.digital_ocean_droplet_info:",
      "      when: false",
    ])
    success.must_equal(true, output)
    output.includes?(TRAILER_LINE).must_equal(false)
    output.includes?("[DEPRECATION WARNING]").must_equal(false)
  end
end
