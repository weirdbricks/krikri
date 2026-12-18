require "../minitest_helper"
require "json"

# Issue #3028 (package-manager failure-wrapper audit): a dnf5 transaction
# whose GPG check fails (libdnf5 Transaction.check_gpg_signatures ->
# ERROR_GPG_CHECK) reaches ansible's dnf5 module as its own fail_json
# (dnf5.py): msg "Failed to validate GPG signatures: <problems>" where
# <problems> is the libdnf5 problem strings joined by "," with NO space,
# an EXPLICIT empty `failures` key, rc 1 and NO results key. The dnf5 CLI
# prints the same problem strings one per line under its "Transaction
# failed: Signature verification failed." marker, so this engine's CLI
# path can rebuild the exact msg. Captured live from ansible-core 2.21.6's
# dnf5 module (its wire dict `{"failures": [], "rc": 1, "failed": true,
# "msg": "Failed to validate GPG signatures: ..."}`) and dnf5 5.4.9's CLI,
# against a staged rpm with no trusted key (issue #3028).
DNF5_GPG_STDOUT = <<-OUT
  Package Arch   Version        Repository        Size
  Installing:
   tree   x86_64 0:1.8.0-10.el9 @commandline 113.2 KiB

  Transaction Summary:
   Installing:         1 package
  OUT

DNF5_GPG_STDERR = <<-ERR
  Updating and loading repositories:
  Last metadata expiration check: 0:01:25 ago on 2026-12-18 08:27:32.
  Repositories loaded.
  Total size of inbound packages is 55 KiB. Need to download 0 B.
  After this operation, 113 KiB extra will be used (install 113 KiB, remove 0 B).
  Running transaction
  Transaction failed: Signature verification failed.
  OpenPGP check for package "tree-1.8.0-10.el9.x86_64" (/work/tree.rpm) from repo "@commandline" has failed: The repository does not have any OpenPGP keys configured.
  ERR

DNF5_GPG_MSG = "Failed to validate GPG signatures: " \
               "OpenPGP check for package \"tree-1.8.0-10.el9.x86_64\" (/work/tree.rpm) from repo \"@commandline\" has failed: " \
               "The repository does not have any OpenPGP keys configured."

private def with_failing_dnf5_shim(stdout : String, stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf5-gpg")
  Dir.mkdir_p(shim_dir)
  # A staged .rpm spec whose file is missing takes the plugin's own
  # "Error occurred attempting remote rpm operation: Could not open:"
  # pre-check, so the GPG shapes under test need a readable file of any
  # content.
  File.write("#{shim_dir}/tree-1.8.0-10.el9.x86_64.rpm", "not really an rpm\n")
  File.write("#{shim_dir}/a-1.0-1.x86_64.rpm", "not really an rpm\n")
  # rstrip: a Crystal heredoc constant carries no trailing newline,
  # and the shim's own heredoc terminator must sit on a line of its own.
  script = "#!/bin/sh\ncat <<'KRIKRI_FAKE_DNF5_EOF'\n#{stdout.rstrip}\nKRIKRI_FAKE_DNF5_EOF\n"
  script += stderr.lines.map { |line| "echo '#{line.gsub("'", "'\\''")}' >&2" }.join("\n") + "\n" unless stderr.empty?
  script += "exit 1\n"
  File.write("#{shim_dir}/dnf5", script)
  File.chmod("#{shim_dir}/dnf5", 0o755)
  yield shim_dir
ensure
  FileUtils.rm_r(shim_dir) if shim_dir
end

describe "dnf5 GPG signature failure - ansible's dnf5-module shape (issue 3028)" do
  it "reports the comma-joined GPG problems with the explicit empty failures key" do
    with_failing_dnf5_shim(DNF5_GPG_STDOUT, DNF5_GPG_STDERR) do |shim_dir|
      result = PluginSpecHelper.run("dnf5",
        {"name"           => "#{shim_dir}/tree-1.8.0-10.el9.x86_64.rpm",
         "state"          => "present",
         "_libdnf5_probe" => "present"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DNF5_GPG_MSG)
      # dnf5.py passes failures=[] EXPLICITLY and no results at all -
      # unlike every dnf4 shape (its wrapper drops the empty list and
      # always carries results).
      result["failures"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("results").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(4).must_equal(["failures", "rc", "failed", "msg"])
    end
  end

  it "joins multiple GPG problems with a bare comma" do
    two_problems = "Transaction failed: Signature verification failed.\n" \
                   "OpenPGP check for package \"a-1.0-1.x86_64\" (/tmp/a.rpm) from repo \"@commandline\" has failed: The repository does not have any OpenPGP keys configured.\n" \
                   "OpenPGP check for package \"b-1.0-1.x86_64\" (/tmp/b.rpm) from repo \"@commandline\" has failed: The signature is valid, but the key is not trusted.\n"
    with_failing_dnf5_shim(DNF5_GPG_STDOUT, two_problems) do |shim_dir|
      result = PluginSpecHelper.run("dnf5",
        {"name"           => "#{shim_dir}/a-1.0-1.x86_64.rpm",
         "state"          => "present",
         "_libdnf5_probe" => "present"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}"})

      result["msg"].as_s.must_equal(
        "Failed to validate GPG signatures: " \
        "OpenPGP check for package \"a-1.0-1.x86_64\" (/tmp/a.rpm) from repo \"@commandline\" has failed: The repository does not have any OpenPGP keys configured.," \
        "OpenPGP check for package \"b-1.0-1.x86_64\" (/tmp/b.rpm) from repo \"@commandline\" has failed: The signature is valid, but the key is not trusted.")
    end
  end

  it "leaves a non-GPG transaction failure to the shared failure chain" do
    rpm_run_stderr = "Running transaction\nTransaction failed: RPM scriptlet failure.\n"
    with_failing_dnf5_shim(DNF5_GPG_STDOUT, rpm_run_stderr) do |shim_dir|
      result = PluginSpecHelper.run("dnf5",
        {"name"           => "#{shim_dir}/tree-1.8.0-10.el9.x86_64.rpm",
         "state"          => "present",
         "_libdnf5_probe" => "present"},
        env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]}"})

      result["failed"].as_bool.must_equal(true)
      # Not the GPG shape: the marker is the GPG run result's own wording.
      # (dnf5's ERROR_RPM_RUN class - ansible's "Failed to install some of
      # the specified packages" with the rpm messages in `failures` - has
      # no capture yet and keeps the shared chain's raw fallback.)
      result["msg"].as_s.must_equal("Failed to install packages")
    end
  end
end
