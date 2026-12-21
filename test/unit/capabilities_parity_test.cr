require "../minitest_helper"

# community.general.capabilities 12.5.0 parity surfaces that the playbook
# executor's argspec validation cannot cover: plugin-side getcap output
# parsing, failure result fields and alias-both warnings.
private def capabilities_parity_fakebin(getcap_body : String, setcap_body : String = "#!/bin/sh\nexit 0\n") : {String, String}
  dir = PluginSpecHelper.tmp_path("cap-parity-bin-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(dir)
  getcap = File.join(dir, "getcap")
  setcap = File.join(dir, "setcap")
  File.write(getcap, "#!/bin/sh\n#{getcap_body}")
  File.write(setcap, setcap_body)
  File.chmod(getcap, 0o755)
  File.chmod(setcap, 0o755)
  {dir, File.join(dir, "setcap.log")}
end

private def capabilities_parity_run(params : Hash(String, String), env : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run("capabilities", params, env: env)
end

describe "capabilities plugin parity" do
  it "reports missing required arguments in Ansible's sorted wording" do
    result = PluginSpecHelper.run("capabilities", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: capability, path")
  end

  it "warns and uses the alias spelling when both path and key are set" do
    bin, _ = capabilities_parity_fakebin(<<-'SH')
      path="$2"
      case "$path" in
        /no-such-*) printf '%s (No such file or directory)\n' "$path" >&2 ;;
        *) printf '%s\n' "$path" ;;
      esac
      SH
    result = capabilities_parity_run(
      {"path" => "/no-such-A", "key" => "/no-such-B", "capability" => "cap_net_raw+ep"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to get capabilities of /no-such-B")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("/no-such-B (No such file or directory)\n")
    result["warnings"].as_a.map(&.as_s).must_equal(["Both option path and its alias key are set."])
  end

  it "carries the alias warning on a successful result too" do
    bin, _ = capabilities_parity_fakebin("printf '%s\\n' \"$2\"\n")
    result = capabilities_parity_run(
      {"path" => "/plain", "key" => "/plain", "capability" => "cap_net_raw+ep", "state" => "absent"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["changed"].as_bool.must_equal(false)
    result["state"].as_s.must_equal("absent")
    result["warnings"].as_a.map(&.as_s).must_equal(["Both option path and its alias key are set."])
  end

  it "parses only the second whitespace token of the newer getcap form" do
    bin, _ = capabilities_parity_fakebin(<<-'SH')
      printf '/newtwo cap_net_raw+ep cap_chown+eip\n'
      SH
    result = capabilities_parity_run(
      {"path" => "/newtwo", "capability" => "cap_chown+eip", "state" => "present", "_ansible_check_mode" => "true"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("capabilities changed")
  end

  it "fails getcap failures with stdout and raw stderr fields" do
    bin, _ = capabilities_parity_fakebin(<<-'SH')
      printf '/paren cap_net_raw+ep (Something)\n'
      SH
    result = capabilities_parity_run(
      {"path" => "/paren", "capability" => "cap_a+ep", "state" => "absent"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to get capabilities of /paren")
    result["stdout"].as_s.must_equal("/paren cap_net_raw+ep (Something)")
    result["stderr"].as_s.must_equal("")
  end

  it "fails setcap failures with Ansible's fixed message and both streams" do
    bin, log = capabilities_parity_fakebin("printf '%s\\n' \"$2\"\n", <<-'SH')
      #!/bin/sh
      printf 'some out\n'
      printf 'setcap boom\n' >&2
      exit 1
      SH
    result = capabilities_parity_run(
      {"path" => "/plain", "capability" => "cap_a+ep", "state" => "present"},
      {"PATH" => "#{bin}:/usr/bin:/bin", "FAKE_CAP_LOG" => log})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to set capabilities of /plain")
    result["stdout"].as_s.must_equal("some out\n")
    result["stderr"].as_s.must_equal("setcap boom\n")
  end

  it "crashes on an empty getcap stdout like Python's IndexError" do
    bin, _ = capabilities_parity_fakebin("")
    result = capabilities_parity_run(
      {"path" => "/empty", "capability" => "cap_a+ep", "state" => "absent"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: list index out of range")
  end

  it "requires an operator when parsing getcap entries" do
    # A comma-grouped entry whose last element has no operator fails with
    # Ansible's operator wording rather than yielding a None-op cap.
    bin, _ = capabilities_parity_fakebin(<<-'SH')
      printf '/commaspace = cap_net_raw, cap_chown+ep\n'
      SH
    result = capabilities_parity_run(
      {"path" => "/commaspace", "capability" => "cap_chown+ep", "state" => "present", "_ansible_check_mode" => "true"},
      {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Couldn't find operator (one of: ('=', '-', '+'))")
  end
end
