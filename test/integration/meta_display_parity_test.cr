require "../minitest_helper"

# `meta:` display parity with ansible-core 2.21.6 that the divergence
# corpus cannot pin (issue #2633).
#
# Real's strategy runs every meta action through `_execute_meta`, and its
# two display consequences are easy to get wrong:
#
#   * each call sends the task-start callback, so the six actions the
#     linear strategy does NOT mark run_once (noop, reset_connection,
#     end_host, role_complete, flush_handlers, end_role) print one TASK
#     banner PER HOST, while the run_once ones (clear_facts,
#     clear_host_errors, end_play, end_batch, refresh_inventory) break the
#     host loop and print one;
#   * the action's own `msg` (or, for a skipped `when:`, its
#     `skip_reason`) is printed as `META: <header>` through display.vv -
#     so -vv only, and never through the oneline callback.
#
# The -vv transcript itself is not corpus-pinnable: real's -vv runs open
# with a version banner that embeds this machine's ansible install path
# and python version. These expectations are the live-verified 2.21.6
# lines, asserted against krikri's own output.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private ONE_HOST     = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")
private TWO_HOSTS    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-two-local-hosts.ini")

# Writes *tasks* (already indented for a play's task list) into a temp
# playbook, runs it from its own directory so the `N plays in <path>` line
# echoes the bare file name the way a user's invocation would, and returns
# the merged streams plus the exit status.
private def run_meta_display_play(tasks : Array(String), inventory : String, flags : Array(String) = [] of String) : {Bool, String}
  dir = PluginSpecHelper.tmp_path("meta-display-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "meta-display.yml")
  body = [
    "- name: meta display parity",
    "  hosts: all",
    "  gather_facts: false",
    "  tasks:",
  ] of String
  body.concat(tasks)
  File.write(playbook, body.join("\n") + "\n")
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory] + flags + ["meta-display.yml"],
    output: output, error: output, chdir: dir, input: IO::Memory.new)
  {status.success?, output.to_s}
end

describe "meta display parity" do
  it "prints META: annotations at -vv for every executed action" do
    success, text = run_meta_display_play([
      "  - name: noop",
      "    ansible.builtin.meta: noop",
      "  - name: refresh",
      "    ansible.builtin.meta: refresh_inventory",
      "  - name: clear facts",
      "    ansible.builtin.meta: clear_facts",
      "  - name: clear host errors",
      "    ansible.builtin.meta: clear_host_errors",
      "  - name: flush",
      "    ansible.builtin.meta: flush_handlers",
      "  - name: reset",
      "    ansible.builtin.meta: reset_connection",
      "  - name: explicit role_complete",
      "    ansible.builtin.meta: role_complete",
      "  - name: after the metas",
      "    ansible.builtin.debug:",
      "      msg: after-the-metas",
    ], ONE_HOST, ["-vv"])

    success.must_equal(true)
    text.must_include("META: noop")
    text.must_include("META: inventory successfully refreshed")
    text.must_include("META: facts cleared")
    text.must_include("META: cleared host errors")
    text.must_include("META: triggered running handlers for localhost")
    text.must_include("META: reset connection")
    # An explicit role_complete never reassigns real's msg, so the header is
    # the action name itself.
    text.must_include("META: role_complete")
    # The -vv playbook header echoes the path AS GIVEN.
    text.must_include("1 plays in meta-display.yml")
  end

  it "prints nothing for a meta action below -vv" do
    success, text = run_meta_display_play([
      "  - name: noop",
      "    ansible.builtin.meta: noop",
      "  - name: clear facts",
      "    ansible.builtin.meta: clear_facts",
    ], ONE_HOST, ["-v"])

    success.must_equal(true)
    text.wont_include("META:")
  end

  it "prints the META: skip_reason above the skipping line at -vv" do
    success, text = run_meta_display_play([
      "  - name: clear facts when false",
      "    ansible.builtin.meta: clear_facts",
      "    when: false",
    ], ONE_HOST, ["-vv"])

    success.must_equal(true)
    reason = "META: clear_facts conditional evaluated to False, not clearing facts and fact cache for localhost"
    text.must_include(reason)
    reason_at = text.index!(reason)
    skip_at = text.index!("skipping: [localhost]")
    (reason_at < skip_at).must_equal(true)
  end

  it "repeats the banner per host for the actions the linear strategy does not run_once" do
    success, text = run_meta_display_play([
      "  - name: noop",
      "    ansible.builtin.meta: noop",
      "  - name: clear facts",
      "    ansible.builtin.meta: clear_facts",
    ], TWO_HOSTS)

    success.must_equal(true)
    # noop is dispatched once per host, clear_facts (run_once) once.
    text.scan("TASK [noop]").size.must_equal(2)
    text.scan("TASK [clear facts]").size.must_equal(1)
  end

  it "evaluates a run_once action's when: for the first host only" do
    success, text = run_meta_display_play([
      "  - name: clear facts when false",
      "    ansible.builtin.meta: clear_facts",
      "    when: false",
    ], TWO_HOSTS)

    success.must_equal(true)
    # Real's host loop breaks after the first dispatch, so only the first
    # host gets a skipping line - skipped= stays 0 for both (a meta skip
    # is not a recap bucket).
    text.scan("skipping:").size.must_equal(1)
  end
end
