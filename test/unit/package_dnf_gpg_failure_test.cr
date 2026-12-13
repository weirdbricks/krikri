require "../minitest_helper"
require "file_utils"
require "http/server"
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
# dnf names the FILE it refused. Ansible's dnf module fetches a `://` name
# itself (fetch_file), so the file is the staged copy's name - the URL
# basename's stem around 8 random characters (issue #2468) - which is why
# the canned text marks it instead of pinning it.
PGDG_RPM_STEM     = "pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch"
PGDG_KEY_STDERR   = "Public key for %{file} is not installed\nError: GPG check FAILED\n"
PGDG_GPG_MSG_HEAD = "Failed to validate GPG signature for #{PGDG_RPM_STEM}: Public key for #{PGDG_RPM_STEM}"
PGDG_GPG_MSG      = /#{Regex.escape(PGDG_GPG_MSG_HEAD)}[a-z0-9_]{8}\.rpm is not installed\z/

# The staged copy has to be downloadable before dnf (shimmed below) is
# even reached. The bytes never matter - nothing here is a real rpm.
private def with_local_rpm_server(status_code : Int32 = 200, &)
  server = HTTP::Server.new do |context|
    context.response.status_code = status_code
    context.response.content_type = "application/x-rpm"
    context.response.print "krikri-spec-rpm"
  end
  address = server.bind_tcp("127.0.0.1", 0)
  done = Channel(Nil).new
  spawn do
    server.listen
    done.send(nil)
  end
  begin
    yield "http://127.0.0.1:#{address.port}/#{PGDG_RPM_STEM}.rpm"
  ensure
    server.close
    done.receive
  end
end

private def with_gpg_failing_dnf_shim(stdout : String, stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-gpg-fail")
  Dir.mkdir_p(shim_dir)
  script = "#!/bin/sh\nlast=\"\"\nfor arg in \"$@\"; do last=\"$arg\"; done\nfile=$(basename \"$last\")\n"
  script += "cat <<'KRIKRI_FAKE_DNF_EOF'\n#{stdout}KRIKRI_FAKE_DNF_EOF\n"
  # Unquoted delimiter so the `%{file}` marker can expand to the name of
  # the rpm dnf was actually handed.
  unless stderr.empty?
    text = stderr.ends_with?('\n') ? stderr : "#{stderr}\n"
    script += "cat >&2 <<KRIKRI_FAKE_DNF_EOF\n#{text.gsub("%{file}", "${file}")}KRIKRI_FAKE_DNF_EOF\n"
  end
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
    with_local_rpm_server do |url|
      with_gpg_failing_dnf_shim(PGDG_TABLE_STDOUT, PGDG_KEY_STDERR) do
        result = PluginSpecHelper.run("package",
          {"name" => url, "state" => "present", "use" => "dnf"})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_match(PGDG_GPG_MSG)
        result.as_h.has_key?("stderr").must_equal(false)
        result.as_h.has_key?("failures").must_equal(false)
        result["rc"].as_i.must_equal(1)
        result["results"].as_a.must_equal([] of JSON::Any)
      end
    end
  end

  it "reports the same failure from package: state latest" do
    # The latest branch fails unresolvable/failed transactions through
    # the same dnf_install_failure_result the present branch reports.
    with_local_rpm_server do |url|
      with_gpg_failing_dnf_shim(PGDG_TABLE_STDOUT, PGDG_KEY_STDERR) do
        result = PluginSpecHelper.run("package",
          {"name" => url, "state" => "latest", "use" => "dnf"})

        result["failed"].as_bool.must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["msg"].as_s.must_match(PGDG_GPG_MSG)
        result.as_h.has_key?("stderr").must_equal(false)
      end
    end
  end
end

# Issue #2468 (ecgalaxy.php, Rocky 9): `package:` with an
# http(s) rpm name is dispatched to the dnf module, whose ensure() fetches
# every `://` name through fetch_file BEFORE the transaction, so real's
# GPG msg names the staged copy (`<basename stem><8 random characters>`,
# e.g. oracle-instantclient-basic-linuxx64<rand8>.rpm). This engine handed
# the URL straight to dnf, which names the URL's own basename instead.
describe "package: dnf GPG error naming the fetched rpm (issue 2468)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "names the staged fetch tempfile, not the URL's bare basename" do
    with_local_rpm_server do |url|
      with_gpg_failing_dnf_shim(PGDG_TABLE_STDOUT, PGDG_KEY_STDERR) do
        result = PluginSpecHelper.run("package",
          {"name" => url, "state" => "present", "use" => "dnf"})

        msg = result["msg"].as_s
        msg.must_match(PGDG_GPG_MSG)
        msg.includes?("#{PGDG_RPM_STEM}.rpm").must_equal(false)
      end
    end
  end

  # The other half of the shared staging helper's contract, at the same
  # call site: a name that cannot be fetched at all fails in fetch_file's
  # wording ("Failure downloading <url>, <msg>"), never dnf's own.
  it "reports a failed rpm URL download in fetch_file's wording" do
    with_local_rpm_server(404) do |url|
      result = PluginSpecHelper.run("package",
        {"name" => url, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failure downloading #{url}, HTTP Error 404: Not Found")
      result.as_h.has_key?("rc").must_equal(false)
      result.as_h.has_key?("results").must_equal(false)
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

# Issue #2244 (mrlesmithjr.influxdb, Rocky 9): the repo's key downloads and
# imports, yet the packages it signed still fail the check, so every
# package from that repo is reported. dnf's CLI walks its own download
# order - the weak dependency influxdata-archive-keyring ahead of influxdb
# - while ansible's dnf module walks base.transaction.install_set, where
# the requested package comes first; the two runs' msgs below were captured
# from real ansible-core 2.21.6 against this repo on Rocky 9.
INFLUX_GPG_KEY_URL  = "https://repos.influxdata.com/influxdata-archive_compat.key"
INFLUX_FRESH_STDERR = "Importing GPG key 0x7DF8B07E:\n" \
                      " Userid     : \"InfluxData Package Signing Key <support@influxdata.com>\"\n" \
                      "Key imported successfully\n" \
                      "Import of key(s) didn't help, wrong key(s)?\n" \
                      "Public key for influxdata-archive-keyring-2026.01.09-1.noarch.rpm is not installed. Failing package is: influxdata-archive-keyring-2026.01.09-1.noarch\n" \
                      " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}\n" \
                      "Public key for influxdb-1.13.2.x86_64.rpm is not installed. Failing package is: influxdb-1.13.2-1.x86_64\n" \
                      " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}\n" \
                      "Error: GPG check FAILED\n"
INFLUX_FRESH_GPG_MSG = "Failed to validate GPG signature for influxdb-1.13.2-1.x86_64: " \
                       "Public key for influxdb-1.13.2.x86_64.rpm is not installed" \
                       ". Failing package is: influxdb-1.13.2-1.x86_64\n" \
                       " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}"

# The retried run (the playbook's `until:` re-runs the task) finds the key
# already in the rpmdb, so the key lookup raises the repo-level "not
# correct" error instead of re-importing - ansible reports that same text,
# still against the requested package.
INFLUX_KEY_INSTALLED_STDERR = "GPG key at #{INFLUX_GPG_KEY_URL} (0x7DF8B07E) is already installed\n" \
                              "The GPG keys listed for the \"InfluxDB\" repository are already installed but they are not correct for this package.\n" \
                              "Check that the correct key URLs are configured for this repository.. Failing package is: influxdata-archive-keyring-2026.01.09-1.noarch\n" \
                              " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}\n" \
                              "Public key for influxdb-1.13.2.x86_64.rpm is not installed. Failing package is: influxdb-1.13.2-1.x86_64\n" \
                              " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}\n" \
                              "Error: GPG check FAILED\n"
INFLUX_KEY_INSTALLED_GPG_MSG = "Failed to validate GPG signature for influxdb-1.13.2-1.x86_64: " \
                               "The GPG keys listed for the \"InfluxDB\" repository are already installed but they are not correct for this package.\n" \
                               "Check that the correct key URLs are configured for this repository." \
                               ". Failing package is: influxdb-1.13.2-1.x86_64\n" \
                               " GPG Keys are configured as: #{INFLUX_GPG_KEY_URL}"

describe "package: dnf GPG error naming the requested package (issue 2244)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the requested package when the CLI's own first failure is a weak dependency" do
    with_gpg_failing_dnf_shim("", INFLUX_FRESH_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "influxdb", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(INFLUX_FRESH_GPG_MSG)
      result.as_h.has_key?("stderr").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "reports the repo-level not-correct error for the requested package on a retried run" do
    with_gpg_failing_dnf_shim("", INFLUX_KEY_INSTALLED_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "influxdb", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(INFLUX_KEY_INSTALLED_GPG_MSG)
      result.as_h.has_key?("stderr").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end
end
