require "../minitest_helper"
require "file_utils"

# Issue #3911: Ansible's copy action plugin rejects its internal
# `_original_basename`/`_diff_peek` parameters with a raised
# AnsibleActionFail before any required/mutual-exclusion check.
private COPY_INTERNAL_BINARY    = File.join(File.expand_path("../..", __DIR__), "bin", "krikri-playbook")
private COPY_INTERNAL_INVENTORY = File.join(File.expand_path("../..", __DIR__), "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_copy_internal_playbook(tasks : String) : String
  scratch = PluginSpecHelper.tmp_path("copy-internal-param")
  FileUtils.mkdir_p(scratch)
  playbook = File.join(scratch, "play.yml")
  File.write(playbook, "- hosts: localhost\n  connection: local\n  gather_facts: false\n  tasks:\n" + tasks)
  output = IO::Memory.new
  Process.run(COPY_INTERNAL_BINARY, ["-i", COPY_INTERNAL_INVENTORY, playbook], output: output, error: output, chdir: scratch)
  output.to_s
end

describe "copy: internal parameters" do
  it "rejects _original_basename with Ansible's raised action failure" do
    output = run_copy_internal_playbook(<<-YAML)
          - copy:
              content: hi
              dest: out.txt
              _original_basename: z
            register: r
            ignore_errors: true
          - debug:
              var: r
    YAML

    output.must_include(%([ERROR]: Task failed: Invalid parameter specified: "_original_basename"))
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Invalid parameter specified:))
    output.wont_include("Module failed")
    output.must_include(%("exception": "(traceback unavailable)"))
  end

  it "rejects _diff_peek before the required-argument check" do
    output = run_copy_internal_playbook(<<-YAML)
          - copy:
              dest: out.txt
              _diff_peek: 1
            ignore_errors: true
    YAML

    output.must_include(%(Invalid parameter specified: "_diff_peek"))
    output.wont_include("src (or content) is required")
  end

  it "treats an explicit null internal param as absent" do
    output = run_copy_internal_playbook(<<-YAML)
          - copy:
              content: hi
              dest: out.txt
              _original_basename: null
    YAML

    output.wont_include("Invalid parameter specified")
    output.must_include("changed: [localhost]")
  end
end
