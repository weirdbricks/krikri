require "../minitest_helper"
require "file_utils"
require "json"

# Issue #329 (Rocky 9, `package: name: <https .rpm URL>` whose GPG key
# isn't installed): ansible's dnf backend validates the signature of each
# downloaded rpm itself BEFORE the transaction, then fails with "Failed to
# validate GPG signature for <nevra>: <key error>" - no stderr/failures key
# (the check raises before any per-spec failure exists) and no raw-output
# dump, but with results [] and rc 1 (issue #980: ansible-core 2.21
# re-reports an empty-failures failure through fail_json(msg=, results=,
# rc=)). dnf 4.14 (EL9) never prints "Failing package is:", so the failing
# nevra only shows up as the transaction table's @commandline row; the CLI's
# own lines around it (live-captured from Rocky:
#
#   Public key for <file>.rpm is not installed
#   Error: GPG check FAILED
#
# ) fed `package:`'s dnf_install_failure_result into its generic "Failed
# to install <url>: <stderr>" shape plus a stderr key instead.
PGDG_TABLE_STDOUT = " Package          Arch     Version     Repository     Size\nInstalling:\n pgdg-redhat-repo     noarch   42.0-70.rhel9PGDG    @commandline   18 k\n"
PGDG_KEY_STDERR   = "Public key for pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch.rpm is not installed\nError: GPG check FAILED\n"
PGDG_GPG_MSG      = "Failed to validate GPG signature for pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch: Public key for pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch.rpm is not installed"
PGDG_URL          = "https://localhost/pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch.rpm"

private def with_gpg_failing_dnf_shim(stdout : String, stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-gpg-fail")
  Dir.mkdir_p(shim_dir)
  script = "#!/bin/sh\ncat <<'KRIKRI_FAKE_DNF_EOF'\n#{stdout}KRIKRI_FAKE_DNF_EOF\n"
  script += stderr.lines.map { |line| "echo '#{line.gsub("'", "'\\''")}' >&2" }.join("\n") + "\n" unless stderr.empty?
  script += "exit 1\n"
  File.write("#{shim_dir}/dnf", script)
  File.chmod("#{shim_dir}/dnf", 0o755)
  # `package:` shells `dnf install ... || yum install ...`, so yum needs
  # an equally failing shim or the compound would exit 0.
  File.write("#{shim_dir}/yum", script)
  File.chmod("#{shim_dir}/yum", 0o755)
  PluginSpecHelper::ENV_MUTEX.synchronize do
    old_path = ENV["PATH"]?
    ENV["PATH"] = "#{shim_dir}:#{old_path}"
    begin
      yield
    ensure
      old_path ? (ENV["PATH"] = old_path) : (ENV.delete("PATH"))
    end
  end
ensure
  FileUtils.rm_r(shim_dir) if shim_dir
end

describe "package: unsigned .rpm install - ansible's GPG-validation failure (issue 329)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the bare GPG msg, no stderr or failures key (present)" do
    with_gpg_failing_dnf_shim(PGDG_TABLE_STDOUT, PGDG_KEY_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => PGDG_URL, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(PGDG_GPG_MSG)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.has_key?("failures").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "reports the same failure from package: state latest" do
    # The latest branch fails unresolvable/failed transactions through
    # the same dnf_install_failure_result the present branch reports.
    with_gpg_failing_dnf_shim(PGDG_TABLE_STDOUT, PGDG_KEY_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => PGDG_URL, "state" => "latest", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(PGDG_GPG_MSG)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end
end

# Issue #2035 (sbaerlocher.do-agent, Rocky 9): DigitalOcean's repo key is
# SHA1-signed, so rpm refuses to import it and dnf's own
# _get_key_for_package raises "Key import failed (code 2)", decorated by
# dnf with the failing nevra and the repo's key URLs. Ansible forwards
# that exception verbatim as the GPG-validation msg; the CLI prints the
# same text under libdnf/rpm's key-import log lines, which this engine
# used to dump whole as "Failed to install do-agent: <stderr>".
DO_AGENT_KEY_STDERR =
  "Importing GPG key 0xA4C6383F:\n" \
  " Userid     : \"DigitalOcean Insights Engineering <sonar-agent@digitalocean.com>\"\n" \
  " Fingerprint: 9FE3 B226 BD77 5196 D8C2 E599 DE88 104A A4C6 383F\n" \
  " From       : https://repos.sonar.digitalocean.com/sonar-agent.asc\n" \
  "warning: Signature not supported. Hash algorithm SHA1 not available.\n" \
  "Key import failed (code 2). Failing package is: do-agent-1505419656:0.5.1-1.x86_64\n" \
  " GPG Keys are configured as: https://repos.sonar.digitalocean.com/sonar-agent.asc\n" \
  "Error: GPG check FAILED\n"
DO_AGENT_GPG_MSG =
  "Failed to validate GPG signature for do-agent-1505419656:0.5.1-1.x86_64: " \
  "Key import failed (code 2). Failing package is: do-agent-1505419656:0.5.1-1.x86_64\n" \
  " GPG Keys are configured as: https://repos.sonar.digitalocean.com/sonar-agent.asc"

describe "package: dnf GPG key-import failure - ansible's decorated msg (issue 2035)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the multi-line GPG msg, no stderr or failures key" do
    with_gpg_failing_dnf_shim("", DO_AGENT_KEY_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "do-agent", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DO_AGENT_GPG_MSG)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.has_key?("failures").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end
end
