require "../minitest_helper"
require "file_utils"

# Ansible's implicit Gathering Facts task resolves its connection settings
# from the play's WHOLE var stack, so a play's static role's
# vars/main.yml reaches it at a precedence above the inventory's host vars.
# tecnativa.hetzner_rescue_installimage (issue #2150) pins
# `ansible_port: 22` there and real ansible therefore dialed 22 - off the
# round harness's forwarded port - and went UNREACHABLE while this engine's
# gather used the inventory's 2322 and reached the host. Role defaults stay
# BELOW the inventory, as before (issue #811).
private GATHER_ROLE_VARS_ROOT   = File.expand_path("../..", __DIR__)
private GATHER_ROLE_VARS_BINARY = File.join(GATHER_ROLE_VARS_ROOT, "bin", "krikri-playbook")
private GATHER_ROLE_VARS_ROLE   = "role-connection-vars"

# The inventory's interpreter always exists; every role/play-layer value
# below points at a path that cannot, so each test sees which layer won.
private GATHER_ROLE_VARS_INVENTORY_INTERPRETER = "/usr/bin/python3"
private GATHER_ROLE_VARS_MISSING_INTERPRETER   = "/nonexistent/krikri-gather-role-vars-python"

# *layer_dir* is the role subdirectory to seed ("vars", "defaults"), nil for
# a play that only needs the role to exist.
private def run_gather_with_var_layer(layer_dir : String?, layer_vars : String?,
                                      play_extra : String = "") : {Process::Status, String}
  dir = File.tempname("gather-role-vars")
  role_dir = File.join(dir, "roles", GATHER_ROLE_VARS_ROLE)
  Dir.mkdir_p(File.join(role_dir, "tasks"))
  File.write(File.join(role_dir, "tasks", "main.yml"),
    "- name: after the gather\n  ansible.builtin.debug:\n    msg: reached\n")
  if ld = layer_dir
    Dir.mkdir_p(File.join(role_dir, ld))
    File.write(File.join(role_dir, ld, "main.yml"), layer_vars || "")
  end
  inventory = File.join(dir, "inv.ini")
  File.write(inventory,
    "[local]\nlocalhost ansible_connection=local ansible_python_interpreter=#{GATHER_ROLE_VARS_INVENTORY_INTERPRETER}\n")
  playbook = File.join(dir, "pb.yml")
  File.write(playbook, "- hosts: localhost\n  gather_facts: true\n" +
                       play_extra +
                       "  roles:\n    - #{GATHER_ROLE_VARS_ROLE}\n")
  captured = IO::Memory.new
  status = Process.run(GATHER_ROLE_VARS_BINARY, ["-i", inventory, playbook], output: captured, error: captured)
  {status, captured.to_s}
ensure
  FileUtils.rm_r(dir) if dir && Dir.exists?(dir)
end

describe "Gathering Facts resolves connection vars from the play's whole var stack" do
  it "runs the setup module under the role vars' ansible_python_interpreter" do
    status, output = run_gather_with_var_layer("vars",
      "ansible_python_interpreter: #{GATHER_ROLE_VARS_MISSING_INTERPRETER}\n")
    status.success?.must_equal(false, output)
    output.must_include("TASK [Gathering Facts]", output)
    output.must_include("The module interpreter '#{GATHER_ROLE_VARS_MISSING_INTERPRETER}' was not found", output)
    output.must_include("failed=1", output)
    output.wont_include("\"reached\"", output)
  end

  it "keeps role defaults below the inventory's ansible_python_interpreter" do
    status, output = run_gather_with_var_layer("defaults",
      "ansible_python_interpreter: #{GATHER_ROLE_VARS_MISSING_INTERPRETER}\n")
    status.success?.must_equal(true, output)
    output.must_include("ok: [localhost]", output)
    output.must_include("\"reached\"", output)
  end

  it "runs the setup module under a play var's ansible_python_interpreter" do
    status, output = run_gather_with_var_layer(nil, nil,
      "  vars:\n    ansible_python_interpreter: #{GATHER_ROLE_VARS_MISSING_INTERPRETER}\n")
    status.success?.must_equal(false, output)
    output.must_include("The module interpreter '#{GATHER_ROLE_VARS_MISSING_INTERPRETER}' was not found", output)
    output.must_include("failed=1", output)
  end
end
