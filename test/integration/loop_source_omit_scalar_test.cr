require "../minitest_helper"

# Issue #2402 - orachide.springboot_service's dependency param
# `groups_to_create: "{{ sb_user_groups_definitions | default(omit) }}"`
# reaches singleplatform-eng.users' `with_items: "{{ groups_to_create }}"`,
# so the loop source's WHOLE template resolves to Ansible's `omit`
# singleton. Ansible only strips omit during module-arg finalization, so
# its task executor refuses the value while resolving the loop source
# (AnsibleValueOmittedError) - a task-keyword finalization failure like
# the `loop` type error, never when:-shielded.
#
# Every shape below was live-verified against ansible-core 2.21.6 with a
# localhost playbook:
# - the [ERROR] head is the bare message (no "Task failed:" prefix), the
#   Origin points at the loop keyword's VALUE token, and the block ends
#   with AnsibleValueOmittedError's own help text;
# - the fatal dump is the bare msg plus `changed: false` for a real
#   module, the msg alone for debug:;
# - the DIRECT form fails, the ARRAY-WRAPPED form obliterates the omit
#   element and iterates nothing at all (task skipped).
#
# krikri used to iterate the sentinel as ONE loop item, so the module then
# died on `{{ item.name }}` with "object of type 'str' has no attribute
# 'name'" - and the filter-chain spelling of the same source raised it
# into the when:-evaluation chain ("Task failed: A template was resolved
# to an Omit scalar." pinned at the task name).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private OMIT_MSG  = "A template was resolved to an Omit scalar."
private OMIT_HELP = "Callers must be prepared to handle this value. This is most likely a bug in the code requesting templating."

private OMIT_VARS = [
  "  vars:",
  "    groups_to_create: \"{{ sb_user_groups_definitions | default(omit) }}\"",
]

private PLAY_HEADER = [
  "---",
  "- hosts: localhost",
  "  gather_facts: false",
  "  connection: local",
]

describe "loop source resolved to an Omit scalar" do
  # Writes the playbook and runs it, returning (success?, output, absolute
  # playbook path). Both streams land in the same buffer: a loop-source
  # block is written to stdout by the executor, and the ordering assertions
  # below never care which stream a line came from.
  private def run_play_file(lines : Array(String)) : {Bool, String, String}
    path = PluginSpecHelper.tmp_path("loop-omit-scalar-#{Random::Secure.hex(4)}.yml")
    File.write(path, lines.join("\n") + "\n")
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, path], output: output, error: output, input: IO::Memory.new)
    {status.success?, output.to_s, File.expand_path(path)}
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "fails the task with real's bare block, help-text tail and changed:false dump" do
    success, output, path = run_play_file(PLAY_HEADER + OMIT_VARS + [
      "  tasks:",
      "    - name: Creating groups",
      "      ansible.builtin.group:",
      "        name: \"{{ item.name }}\"",
      "      with_items: \"{{ groups_to_create }}\"",
    ])

    success.must_equal(false)
    output.must_include("[ERROR]: #{OMIT_MSG}")
    output.must_include("Origin: #{path}:11:19")
    output.must_include("11       with_items: \"{{ groups_to_create }}\"")
    output.must_include("^ column 19")
    output.must_include(OMIT_HELP)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"#{OMIT_MSG}\"}")
    output.must_include("failed=1")
    # Not the when:-evaluation chain, and never iterated as one item.
    output.wont_include("Task failed:")
    output.wont_include("__crystal_ansible_omit__")
    output.wont_include("has no attribute 'name'")
  end

  it "dumps only msg for a debug: task and never when:-shields the failure" do
    success, output, path = run_play_file(PLAY_HEADER + OMIT_VARS + [
      "  tasks:",
      "    - name: Omit source behind a false conditional",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      loop: \"{{ groups_to_create }}\"",
      "      when: false",
    ])

    success.must_equal(false)
    output.must_include("[ERROR]: #{OMIT_MSG}")
    output.must_include("Origin: #{path}:11:13")
    output.must_include(OMIT_HELP)
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"#{OMIT_MSG}\"}")
    # debug:'s result dump is msg-only - no `"changed"` key (the recap's
    # `changed=0` counter is not the result dump).
    output.wont_include("\"changed\"")
    output.wont_include("skipping:")
  end

  it "iterates nothing for an array-wrapped omit element" do
    success, output, _path = run_play_file(PLAY_HEADER + OMIT_VARS + [
      "  tasks:",
      "    - name: Array-wrapped omit element",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_items:",
      "        - \"{{ groups_to_create }}\"",
    ])

    success.must_equal(true)
    output.must_include("skipping: [localhost]")
    output.must_include("failed=0")
    output.wont_include("Omit scalar")
  end

  it "drops a loop list member that renders to omit (issue #2470)" do
    success, output, _path = run_play_file(PLAY_HEADER + [
      "  vars:",
      "    mpm: event",
      "    mpm_list:",
      "      - \"{{ 'mpm_event' if mpm != 'event' else omit }}\"",
      "      - \"{{ 'mpm_prefork' if mpm != 'prefork' else omit }}\"",
      "  tasks:",
      "    - name: Literal with_items list",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_items:",
      "        - \"{{ 'mpm_event' if mpm != 'event' else omit }}\"",
      "        - \"{{ 'mpm_prefork' if mpm != 'prefork' else omit }}\"",
      "        - \"{{ 'mpm_worker' if mpm != 'worker' else omit }}\"",
      "    - name: Nested list member",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      loop:",
      "        - [\"{{ 'mpm_event' if mpm != 'event' else omit }}\", \"mpm_worker\"]",
      "    - name: List variable source",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_items: \"{{ mpm_list }}\"",
    ])

    success.must_equal(true)
    # Real's templar drops an Omit value out of the container holding it
    # during finalization, so the marker is never an iteration - in the
    # literal list, in a nested list member, or in a list variable.
    output.wont_include("__crystal_ansible_omit__")
    output.wont_include("(item=mpm_event)")
    output.scan("ok: [localhost]").size.must_equal(4)
    output.must_include("(item=mpm_prefork)")
    output.must_include("(item=['mpm_worker'])")
    output.must_include("failed=0")
  end

  it "fails a filter-chain omit source through the same bare block" do
    success, output, path = run_play_file(PLAY_HEADER + [
      "  tasks:",
      "    - name: Chained omit source",
      "      ansible.builtin.debug:",
      "        msg: \"{{ item }}\"",
      "      with_items: \"{{ groups_to_create | default(omit) }}\"",
    ])

    success.must_equal(false)
    output.must_include("[ERROR]: #{OMIT_MSG}")
    output.must_include("Origin: #{path}:9:19")
    output.must_include(OMIT_HELP)
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"#{OMIT_MSG}\"}")
    output.wont_include("Task failed:")
  end
end
