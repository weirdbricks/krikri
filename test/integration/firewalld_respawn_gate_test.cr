require "../minitest_helper"

# ansible.posix's firewalld module_utils imports the `firewall` bindings at
# module level and, when that import fails, sanity_check calls
# `respawn_module("firewall")` - it re-executes the whole module under the
# first of _respawn.SYSTEM_PYTHON_INTERPRETERS that can import them, and
# only a ladder with no hit produces the missing_required_lib failure.
# The shape that matters on a real host (issue #2219,
# tenhishadow.manage_bind): Rocky 9 discovery picks /usr/bin/python3.12
# while firewalld's RPM installs the bindings into python3.9's
# site-packages, so real reported changed/ok while krikri fataled the role
# at the gate. The plugin now probes the same ladder; these specs pin both
# directions with a spec-only candidate list (the real one is a set of
# absolute paths a dev host may or may not carry).
private def firewalld_gate_python_shim(dir : String, name : String, exit_code : Int32) : String
  shim = File.join(dir, name)
  File.write(shim, "#!/bin/sh\nexit #{exit_code}\n")
  File.chmod(shim, 0o755)
  shim
end

private def firewalld_gate_params : Hash(String, String)
  {
    "service" => "dns", "state" => "enabled", "permanent" => "true",
    "offline" => "true", "zone" => "public",
  }
end

describe "firewalld plugin - firewall bindings respawn gate (issue #2219)" do
  it "fails with Ansible's missing_required_lib wording when no ladder interpreter imports them" do
    scratch = PluginSpecHelper.tmp_path("firewalld-respawn-none")
    Dir.mkdir_p(scratch)
    # The discovered interpreter (Python 3.13 is Ansible's first candidate)
    # cannot import the bindings, and the ladder hits nothing either.
    firewalld_gate_python_shim(scratch, "python3.13", 7)

    result = PluginSpecHelper.run("firewalld", firewalld_gate_params,
      env: {"PATH"                                  => "#{scratch}:/nonexistent-firewalld-path",
            "KRIKRI_FIREWALLD_RESPAWN_INTERPRETERS" => File.join(scratch, "no-such-python")})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\AFailed to import the required Python library \(firewall\) on /)
    result["msg"].as_s.must_match(/\. Version 0\.2\.11 or newer required \(0\.3\.9 or newer for offline operations\)\z/)
  end

  it "proceeds past the gate when a system interpreter can import the bindings" do
    scratch = PluginSpecHelper.tmp_path("firewalld-respawn-hit")
    Dir.mkdir_p(scratch)
    firewalld_gate_python_shim(scratch, "python3.13", 7)
    system_python = firewalld_gate_python_shim(scratch, "system-python", 0)

    result = PluginSpecHelper.run("firewalld", firewalld_gate_params,
      env: {"PATH"                                  => "#{scratch}:/nonexistent-firewalld-path",
            "KRIKRI_FIREWALLD_RESPAWN_INTERPRETERS" => "#{File.join(scratch, "no-such-python")}:#{system_python}"})

    # What real respawns onto runs the module body, so the import gate
    # must no longer win; what this dev host then reports depends on its
    # own (absent) firewalld zone XML, not on the gate.
    result["msg"].as_s.wont_match(/Failed to import the required Python library \(firewall\)/)
  end
end
