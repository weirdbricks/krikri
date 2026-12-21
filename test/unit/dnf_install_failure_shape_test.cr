require "../minitest_helper"
require "file_utils"
require "json"
require "../../src/krikri/plugin_helpers/dnf_install_failures"

# Issue #19 (Rocky, dnf failure output gap): ansible-core 2.19's dnf
# module (dnf4 backend) reports a failed install with its own canned
# shape - msg "Failed to install some of the specified packages", one
# deduped `failures` entry per unresolvable spec parsed from dnf's
# output, results [], rc 1, key order [msg, failures, results, rc,
# failed] and NO stderr key - while this engine dumped dnf's raw
# stderr/stdout lines under "Failed to install packages". The per-spec
# wording and the modular-filtering form are live-captured from Rocky:
#
#   No match for argument: redhat-lsb-core
#   Error: Unable to find a match: redhat-lsb-core
#     -> "No package redhat-lsb-core available."
#
#   All matches were filtered out by modular filtering for argument: mysql-devel
#     -> "mysql-devel All matches were filtered out by modular filtering
#         for argument: mysql-devel"
#
# Outputs nothing in parses (repo metadata/404-class errors) keep the
# previous raw shape. Both the dnf/yum plugins and `package:`'s own
# dnf/yum shell-out must produce the identical shape.
MISSING_PKG_STDOUT = "No match for argument: redhat-lsb-core\n"
MISSING_PKG_STDERR = "Error: Unable to find a match: redhat-lsb-core\n"

# Issue #1020 (archf.packages, round29903334, Rocky 9): ansible's
# "Failed to install some of the specified packages" fail_json carries
# `results` = the resolved transaction's own "Installed: <nevra>" /
# "Removed: <nevra>" entries (base.transaction.install_set/.remove_set,
# dependency closure included - the round's list ran past 250 entries),
# where this engine sent []. The entries' order is CPython's set
# iteration over the libdnf sack ids, so only the target's own
# python-dnf can replay it (DnfTransactionProbe); these tests pin the
# engine's side of that contract - whatever the probe answers is what
# the fatal carries. The two entries below are live-captured from the
# round's own ansible results list (its install_set head and its
# remove_set tail).
PROBE_RESULTS = [
  "Installed: libstemmer-0-18.585svn.el9.x86_64",
  "Removed: acl-2.3.1-4.el9.x86_64",
]

# with_failing_dnf_shim plus a `python3` shim standing in for the
# target's python-dnf replay: the probe's answer is canned, so the
# assertions can pin what the engine does with it.
private def with_failing_dnf_shim_and_probe(stdout : String, stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-probe")
  Dir.mkdir_p(shim_dir)
  script = "#!/bin/sh\ncat <<'KRIKRI_FAKE_DNF_EOF'\n#{stdout}KRIKRI_FAKE_DNF_EOF\n"
  script += stderr.lines.map { |line| "echo '#{line.gsub("'", "'\\''")}' >&2" }.join("\n") + "\n" unless stderr.empty?
  script += "exit 1\n"
  File.write("#{shim_dir}/dnf", script)
  File.chmod("#{shim_dir}/dnf", 0o755)
  File.write("#{shim_dir}/yum", script)
  File.chmod("#{shim_dir}/yum", 0o755)
  # Nothing is installed on this spec host; an explicit rpm that always
  # misses keeps the installed? classification independent of which other
  # test last touched the process-wide PATH.
  File.write("#{shim_dir}/rpm", "#!/bin/sh\nexit 1\n")
  File.chmod("#{shim_dir}/rpm", 0o755)
  probe_json = {"results" => PROBE_RESULTS}.to_json
  File.write("#{shim_dir}/python3", "#!/bin/sh\necho '#{probe_json}'\n")
  File.chmod("#{shim_dir}/python3", 0o755)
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

MODULAR_STDOUT = "All matches were filtered out by modular filtering for argument: mysql-devel\n"
MODULAR_STDERR = "Error: All matches for argument: mysql-devel were filtered out by modular filtering\n"

# Issue #216 (Rocky 9, perl-File-Temp install walled behind exclude=perl-Carp
# in /etc/dnf/dnf.conf): the depsolve "Problem: ..." block the dnf4 CLI
# prints - twice, because `package:` shells `dnf install ... || yum install ...`
# and each binary prints its own copy - is real ansible's depsolve catch
# msg verbatim after the "Depsolve Error occurred: " prefix, NOT an input to
# the per-spec failures parser (nothing in it matches those lines). The
# resulting fatal carries no failures key: ansible-core 2.21 only
# forwards that list when it is non-empty (issue #989).
DEPSOLVE_STDERR = "Error: \n Problem: package perl-File-Temp-1:0.231.100-4.el9.noarch from appstream requires perl(Carp), but none of the providers can be installed\n  - conflicting requests\n  - package perl-Carp-1.50-460.el9.0.1.noarch from appstream is filtered out by exclude filtering\n(try to add '--skip-broken' to skip uninstallable packages or '--nobest' to use not only best candidate packages)\nError: \n Problem: package perl-File-Temp-1:0.231.100-4.el9.noarch from appstream requires perl(Carp), but none of the providers can be installed\n  - conflicting requests\n  - package perl-Carp-1.50-460.el9.0.1.noarch from appstream is filtered out by exclude filtering\n(try to add '--skip-broken' to skip uninstallable packages or '--nobest' to use not only best candidate packages)\n"
DEPSOLVE_MSG    = "Depsolve Error occurred: \n Problem: package perl-File-Temp-1:0.231.100-4.el9.noarch from appstream requires perl(Carp), but none of the providers can be installed\n  - conflicting requests\n  - package perl-Carp-1.50-460.el9.0.1.noarch from appstream is filtered out by exclude filtering"

private def with_failing_dnf_shim(stdout : String, stderr : String, probe_results : Array(String)? = nil, probe_error : String? = nil, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-fail")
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
  # Nothing is installed on this spec host; an explicit rpm that always
  # misses keeps the installed? classification independent of which other
  # test last touched the process-wide PATH.
  File.write("#{shim_dir}/rpm", "#!/bin/sh\nexit 1\n")
  File.chmod("#{shim_dir}/rpm", 0o755)
  # The would-transaction probe shells out to the target's python-dnf
  # (issue #1038); on the spec host no interpreter has the dnf module,
  # so a canned python3 stands in for the probe's first candidate.
  # probe_error models a goal the replay itself raises on (its marked
  # entries ride along, see issue #2216).
  if probe_results
    probe_json = if error = probe_error
                   {"error" => error, "results" => probe_results}.to_json
                 else
                   {"results" => probe_results}.to_json
                 end
    File.write("#{shim_dir}/python3", "#!/bin/sh\nprintf '%s\\n' '#{probe_json}'\n")
    File.chmod("#{shim_dir}/python3", 0o755)
  end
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

# Issue #2425 (lean_delivery.elasticsearch, round29943886, Rocky 9): the
# elasticsearch package's %prein scriptlet exits nonzero AFTER the
# transaction resolved, so dnf's CLI prints its whole resolution and
# transaction table, then "Failed:" naming the package and "Error:
# Transaction failed" on stderr. Ansible's dnf module runs that
# transaction through libdnf and, on the nonzero return code, extends its
# `failures` list with the transaction's own output
# (failures.extend(transaction.output())) before raising the canned
# msg - so real reported the two scriptlet lines under "Failed to
# install some of the specified packages" with the resolved package in
# `results`, while this engine dumped the CLI's table under "Failed to
# install packages". The CLI output below is the round's own capture.
FAILED_TRANSACTION_STDOUT = <<-OUT
  Last metadata expiration check: 0:00:58 ago on Mon 07 Dec 2026 07:57:35 AM UTC.
  Dependencies resolved.
  ================================================================================
   Package              Architecture  Version          Repository            Size
  ================================================================================
  Installing:
   elasticsearch        noarch        6.8.23-1         elasticsearch        142 M
  Transaction Summary
  ================================================================================
  Install  1 Package
  Total download size: 142 M
  Installed size: 229 M
  Downloading Packages:
  elasticsearch-6.8.23.rpm                         13 MB/s | 142 MB     00:11
  --------------------------------------------------------------------------------
  Total                                            13 MB/s | 142 MB     00:11
  Running transaction check
  Transaction check succeeded.
  Running transaction test
  Transaction test succeeded.
  Running transaction
    Preparing        :                                                        1/1
    Running scriptlet: elasticsearch-6.8.23-1.noarch                          1/1
  could not find java; set JAVA_HOME
  error: %prein(elasticsearch-0:6.8.23-1.noarch) scriptlet failed, exit status 1
    Verifying        : elasticsearch-6.8.23-1.noarch                          1/1
  Failed:
    elasticsearch-6.8.23-1.noarch
  OUT

FAILED_TRANSACTION_STDERR = "Error in PREIN scriptlet in rpm package elasticsearch\nError: Transaction failed\n"

# The same shim as with_failing_dnf_shim, except that the repo-row probe
# (`dnf list --available`) answers nothing: the transaction dump above is
# not a listing, and reading it as one would make the requested spec look
# carried by a repo and skip the install this case needs.
private def with_failed_transaction_dnf_shim(stdout : String, stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-failed-transaction")
  Dir.mkdir_p(shim_dir)
  script = "#!/bin/sh\ncase \"$*\" in\n  *--available*) exit 1 ;;\nesac\n"
  script += "cat <<'KRIKRI_FAKE_DNF_EOF'\n#{stdout}\nKRIKRI_FAKE_DNF_EOF\n"
  script += stderr.lines.map { |line| "echo '#{line.gsub("'", "'\\''")}' >&2" }.join("\n") + "\n" unless stderr.empty?
  script += "exit 1\n"
  File.write("#{shim_dir}/dnf", script)
  File.write("#{shim_dir}/yum", script)
  {"dnf", "yum"}.each { |bin| File.chmod("#{shim_dir}/#{bin}", 0o755) }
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

# Issue #1574 (AnwarYagoub.glusterfs, Rocky --check): `glusterfs-libs` is
# satisfied only through libglusterfs0's Provides: while appstream ALSO
# carries a package of that exact older name (6.0), so the rpm probe
# answers "not installed by name" and RpmPackage's classification can only
# say "install" (its carried arm - the naming that keeps `curl` from
# reading as installed-through-curl-minimal, issue #280). Real's own
# resolve settles it: the marked goal comes out EMPTY, dnf never reaches
# the --assumeno confirmation, exits 0 with "Nothing to do" - and real
# --check reports the ordinary ok no-op, msg "Nothing to do", results [].
# This engine reported a would-install "Installed: <nevra>" instead.
private def with_carried_provides_dnf_shim(&)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-carried-provides")
  Dir.mkdir_p(shim_dir)

  rpm = <<-SH
    #!/bin/sh
    if [ "$3" = "--whatprovides" ]; then
      [ "$4" = "glusterfs-libs" ] && exit 0
      exit 1
    fi
    exit 1
    SH

  # Only the repo-row listing and the resolution probe answer; a real
  # install of the name must never be reached (that is the point).
  dnf = <<-'SH'
    #!/bin/sh
    case "$*" in
      *"list --available"*)
        case "$*" in
          *glusterfs-libs*)
            printf 'Available Packages\nglusterfs-libs.x86_64    6.0-57.4.el9    appstream\n'
            exit 0
            ;;
        esac
        exit 1
        ;;
      *--assumeno*)
        echo "Dependencies resolved."
        echo "Nothing to do."
        echo "Complete!"
        exit 0
        ;;
    esac
    exit 1
    SH

  File.write(File.join(shim_dir, "rpm"), rpm)
  File.write(File.join(shim_dir, "dnf"), dnf)
  File.write(File.join(shim_dir, "yum"), dnf)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(shim_dir, bin), 0o755) }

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

private class DnfFailuresParseHarness
  include Krikri::PluginHelpers::DnfInstallFailures
end

describe "dnf/yum failed install - Ansible's per-spec failures shape (issue 19)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "carries the would-transaction results on the missing-spec failure (issue 1038)" do
    with_failing_dnf_shim("No match for argument: no-such-pkg\n", "Error: Unable to find a match: no-such-pkg\n",
      probe_results: ["Installed: vim-8.2.2637-26.el9_8.23.x86_64", "Installed: vim-common-2:8.2.2637-26.el9_8.23.noarch"]) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "[\"vim\", \"no-such-pkg\"]", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package no-such-pkg available."])
      result["results"].as_a.map(&.as_s).must_equal([
        "Installed: vim-8.2.2637-26.el9_8.23.x86_64",
        "Installed: vim-common-2:8.2.2637-26.el9_8.23.noarch",
      ])
      result["rc"].as_i.must_equal(1)
    end
  end

  it "does not replay the transaction probe when every requested spec is missing (issue 2994)" do
    with_failing_dnf_shim(MISSING_PKG_STDOUT, MISSING_PKG_STDERR,
      probe_results: ["Installed: bogus-1.noarch"]) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "redhat-lsb-core", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "reports one No package X available. entry for a missing spec (dnf)" do
    with_failing_dnf_shim(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "redhat-lsb-core", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      # The real module's failure dict carries no stderr key.
      result.as_h.has_key?("stderr").must_equal(false)
      # dnf4's registered failure key order (controller-appended keys
      # trail: changed, exception).
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end

  # Issue #2436 (ccdc.cpp_required_tools, Rocky 9): the repo-row probe's
  # `dnf list --available <batch>` answered with a row whose 42-character
  # name fills dnf's name column exactly, leaving ONE space before the
  # version. Splitting rows on runs of 2+ spaces glued that name to its
  # version and left the repo in the version slot, so the parse raised
  # "Index out of bounds" and the whole task became a plugin crash where
  # real ansible reported its per-spec failures.
  it "survives a repo-listing row whose name fills its column (issue 2436)" do
    # dnf's own column widths: a 42-character name leaves exactly one space
    # before the version column.
    tight_row = "texlive-collection-fontsrecommended.noarch".ljust(43) + "9:20200406-26.el9_2".ljust(36) + "appstream"
    with_failing_dnf_shim("Available Packages\n#{tight_row}\nNo match for argument: p7zip\n",
      "Error: Unable to find a match: p7zip\n") do
      result = PluginSpecHelper.run("dnf",
        {"name" => "[\"texlive-latex\", \"p7zip\"]", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package p7zip available."])
      result["rc"].as_i.must_equal(1)
    end
  end

  it "reports the modular-filtering wording with the spec prefix (dnf)" do
    with_failing_dnf_shim(MODULAR_STDOUT, MODULAR_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "mysql-devel", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(
        ["mysql-devel All matches were filtered out by modular filtering for argument: mysql-devel"])
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "dedupes specs dnf echoes on both the per-argument and summary lines" do
    with_failing_dnf_shim(
      "No match for argument: foo\nNo match for argument: bar\n",
      "Error: Unable to find a match: foo bar\n") do
      result = PluginSpecHelper.run("dnf",
        {"name" => "foo,bar", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failures"].as_a.map(&.as_s).must_equal(
        ["No package foo available.", "No package bar available."])
    end
  end

  it "reports an unknown group with ansible's No group ... available. msg (issue 958)" do
    # AAROC.CODE-RADE-container's `yum: name: "@X Software Development"`
    # on Rocky: ansible's dnf module resolves the group spec against comps
    # before any transaction and fails with "No group X Software
    # Development available." plus results []/rc 1 and NO failures key
    # (the module drops the empty list). dnf's CLI instead prints
    # "Module or Group '...' is not available." + "Error: Nothing to do."
    # on stderr (the metadata-check line on stdout), which used to fall
    # through to the generic "Failed to install packages" raw dump.
    with_failing_dnf_shim(
      "Last metadata expiration check: 5:05:39 ago on Sat Nov  7 19:35:22 2026.\n",
      "Module or Group 'X Software Development' is not available.\nError: Nothing to do.\n") do
      result = PluginSpecHelper.run("dnf",
        {"name" => "@X Software Development", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No group X Software Development available.")
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "keeps the raw-line fallback for outputs nothing parses (dnf)" do
    # Only outputs matching NEITHER the metadata-download helper (now
    # its own ansible shape, issue 267) NOR the per-spec parser reach
    # the raw dump.
    with_failing_dnf_shim(
      "Unexpected transaction failure text that matches no known pattern\n",
      "") do
      result = PluginSpecHelper.run("dnf",
        {"name" => "redhat-lsb-core", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install packages")
      result["failures"].as_a.map(&.as_s).must_equal(
        ["Unexpected transaction failure text that matches no known pattern"])
    end
  end

  it "reports a scriptlet-failed transaction's own output, not the CLI dump (issue 2425)" do
    with_failed_transaction_dnf_shim(FAILED_TRANSACTION_STDOUT, FAILED_TRANSACTION_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "elasticsearch-6.8.23", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      # The transaction's own log (the %prein scriptlet's message and
      # rpm's diagnostic), never dnf's transaction table.
      result["failures"].as_a.map(&.as_s).must_equal([
        "could not find java; set JAVA_HOME",
        "error: %prein(elasticsearch-0:6.8.23-1.noarch) scriptlet failed, exit status 1",
      ])
      # The resolved install set the module had already appended.
      result["results"].as_a.map(&.as_s).must_equal(["Installed: elasticsearch-6.8.23-1.noarch"])
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "failures", "msg", "rc", "results"])
    end
  end

  it "reports a module-level GPG validation failure for an unsigned rpm URL (issue 60)" do
    with_failing_dnf_shim(
      "",
      "Public key for epel-release-latest-9.noarchabc.rpm is not installed. Failing package is: epel-release-9-11.el9.noarch\nError: GPG check FAILED\n") do
      # A remote name is fetched by the plugin first (ansible's fetch_file runs
      # before dnf), so the GPG path is reached with a staged local rpm.
      rpm = PluginSpecHelper.tmp_path("epel-release-latest-9.noarch.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("dnf",
        {"name" => rpm, "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for epel-release-9-11.el9.noarch: Public key for epel-release-latest-9.noarchabc.rpm is not installed")
      result.as_h.has_key?("failures").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "reports the GPG failure with results and rc through package: (issue 980)" do
    # adipriyantobpn.repo-epel installs epel-release from its URL with
    # `yum:`; real ansible-core 2.21.6 reports the failure as
    # {"changed": false, "msg": "Failed to validate GPG signature for
    # <nevra>: <key error>", "rc": 1, "results": []} - the signature
    # check raises before any per-spec failure exists, so there is no
    # failures key, but the dnf backend's empty-failures fail_json still
    # supplies results and rc, and the key order is alphabetical.
    with_failing_dnf_shim(
      "",
      "Public key for epel-release-latest-9.noarchabc.rpm is not installed. Failing package is: epel-release-9-11.el9.noarch\nError: GPG check FAILED\n") do
      rpm = PluginSpecHelper.tmp_path("epel-release-latest-9.noarch.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("package",
        {"name" => rpm, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for epel-release-9-11.el9.noarch: Public key for epel-release-latest-9.noarchabc.rpm is not installed")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "derives the GPG failure nevra from the @commandline table row (dnf 4.14)" do
    with_failing_dnf_shim(
      " Package          Arch     Version     Repository     Size\nInstalling:\n epel-release     noarch   9-11.el9    @commandline   18 k\n",
      "Public key for epel-release-latest-9.noarchabc.rpm is not installed\nError: GPG check FAILED\n") do
      rpm = PluginSpecHelper.tmp_path("epel-release-latest-9.noarch.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("dnf",
        {"name" => rpm, "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for epel-release-9-11.el9.noarch: Public key for epel-release-latest-9.noarchabc.rpm is not installed")
    end
  end

  it "reports an unsigned rpm's GPG failure from yum: (issue 1673)" do
    # sparknsh.graylog_collector's `yum: name: <release .rpm URL>` on
    # Rocky installs an rpm that carries no signature at all, so libdnf's
    # key error is "Package <file> is not signed" rather than the
    # missing-public-key text. Real ansible-core 2.21.6 still raises the
    # module-level "Failed to validate GPG signature for <nevra>: <key
    # error>" fatal (results [], rc 1, no failures key), and the CLI
    # names the nevra only through the @commandline row - the round's own
    # output is the fixture below.
    with_failing_dnf_shim(
      "Last metadata expiration check: 0:44:26 ago on Sat Nov 21 02:48:18 2026.\n" \
      "Dependencies resolved.\n" \
      "================================================================================\n" \
      " Package                 Architecture Version          Repository          Size\n" \
      "================================================================================\n" \
      "Installing:\n" \
      " collector-sidecar       x86_64       0.1.7-1          @commandline        12 M\n" \
      "Transaction Summary\n" \
      "================================================================================\n" \
      "Install  1 Package\n",
      "Package collector-sidecar-0.1.7-1.x86_64paoog44m.rpm is not signed\nError: GPG check FAILED\n") do
      rpm = PluginSpecHelper.tmp_path("collector-sidecar-0.1.7-1.x86_64.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("yum",
        {"name" => rpm, "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for collector-sidecar-0.1.7-1.x86_64: Package collector-sidecar-0.1.7-1.x86_64paoog44m.rpm is not signed")
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "reports a fatal GPG signature-check failure with the epoch-carrying nevra (issue 3013)" do
    table = "Last metadata expiration check: 0:04:21 ago on Wed Dec 16 22:14:11 2026.\n" \
            "Dependencies resolved.\n" \
            "================================================================================\n" \
            " Package          Architecture  Version                  Repository      Size\n" \
            "================================================================================\n" \
            "Installing:\n" \
            " wireguard-dkms   noarch        1:1.0.20220627-1.el7     wireguard       1.8 M\n" \
            "Installing dependencies:\n" \
            " wireguard-tools  noarch        1:1.0.20220627-1.el7     wireguard       132 k\n"
    attempt = "warning: Signature not supported. Hash algorithm SHA1 not available.\n" \
              "warning: Signature not supported. Hash algorithm SHA1 not available.\n" \
              "Problem opening package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm\n" \
              "Error: GPG check FAILED\n"
    with_failing_dnf_shim(table, attempt + attempt) do
      result = PluginSpecHelper.run("package",
        {"name" => "wireguard-dkms", "state" => "latest", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for wireguard-dkms-1:1.0.20220627-1.el7.noarch: Problem opening package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "reports a repo package's fatal not-signed check with the table's epoch-carrying nevra" do
    # dnf's _sig_check_pkg returns its "Package <file> is not signed"
    # fatal (dnf/base.py: sigresult 4 -> gpgres 2) naming the CACHED file,
    # which carries no epoch, while ansible's msg names the package the way
    # str(package) spells it - name-[epoch:]version-release.arch with the
    # epoch kept when nonzero (issue #3010's
    # "wireguard-dkms-1:1.0.20220627-1.el7.noarch"). For a repo package the
    # nevra only exists in the transaction-table row, whose Repository
    # column is the repo id - never "@commandline" - so the old recovery
    # (the @commandline row only) fell through to the raw stderr dump.
    table = "Last metadata expiration check: 0:04:21 ago on Wed Dec 16 22:14:11 2026.\n" \
            "Dependencies resolved.\n" \
            "================================================================================\n" \
            " Package          Architecture  Version                  Repository      Size\n" \
            "================================================================================\n" \
            "Installing:\n" \
            " wireguard-dkms   noarch        1:1.0.20220627-1.el7     wireguard       1.8 M\n"
    with_failing_dnf_shim(table,
      "Package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm is not signed\nError: GPG check FAILED\n") do
      result = PluginSpecHelper.run("package",
        {"name" => "wireguard-dkms", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for wireguard-dkms-1:1.0.20220627-1.el7.noarch: Package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm is not signed")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "keeps the epoch in the @commandline nevra of a fatal check" do
    # The staged .rpm's file name carries no epoch, and the @commandline
    # row's Version column shows the epoch dnf's str(package) keeps when
    # nonzero - dropping it spelled
    # "pgdg-redhat-repo-42.0-70.rhel9PGDG.noarch" where ansible's dnf
    # module raises with "pgdg-redhat-repo-1:42.0-70.rhel9PGDG.noarch".
    table = " Package          Arch     Version     Repository     Size\n" \
            "Installing:\n" \
            " pgdg-redhat-repo     noarch   1:42.0-70.rhel9PGDG    @commandline   18 k\n"
    with_failing_dnf_shim(table,
      "Public key for pgdg-redhat-repo-42.0-70.rhel9PGDG.noarchpaoog44m.rpm is not installed\nError: GPG check FAILED\n") do
      rpm = PluginSpecHelper.tmp_path("pgdg-redhat-repo-42.0-70.rhel9PGDG.noarchpaoog44m.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("package",
        {"name" => rpm, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for pgdg-redhat-repo-1:42.0-70.rhel9PGDG.noarch: Public key for pgdg-redhat-repo-42.0-70.rhel9PGDG.noarchpaoog44m.rpm is not installed")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "names the @commandline nevra for a fatal Problem opening check on a staged rpm" do
    # Issue #2996's class of staged file: ansible's dnf module names the
    # package as str(package) (name-version-release.arch from the rpm
    # header), never the staged file's "<stem><rand8>.rpm" name, which is
    # what the raw-stem fallback used to report.
    table = " Package          Arch     Version     Repository     Size\n" \
            "Installing:\n" \
            " remi-release     noarch   7.9-6.el7.remi    @commandline   30 k\n"
    with_failing_dnf_shim(table,
      "Problem opening package remi-release-7a94rgdcy.rpm\nError: GPG check FAILED\n") do
      rpm = PluginSpecHelper.tmp_path("remi-release-7.9-6.el7.remi.noarch.rpm")
      File.write(rpm, "")
      result = PluginSpecHelper.run("package",
        {"name" => rpm, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for remi-release-7.9-6.el7.remi.noarch: Problem opening package remi-release-7a94rgdcy.rpm")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports the requested package's fatal check over a dependency's key failure" do
    # The issue #2244 order rule across failure kinds: the CLI prints one
    # entry per failing package in ITS order (a weak dependency first,
    # its download order), but ansible raises for the first failing
    # package of base.transaction.install_set, where the user's own
    # packages come ahead of their dependencies - so the requested
    # package's fatal check wins over the dependency's decorated key
    # failure even when the CLI printed the dependency's entry first.
    table = "Last metadata expiration check: 0:04:21 ago on Wed Dec 16 22:14:11 2026.\n" \
            "Dependencies resolved.\n" \
            "================================================================================\n" \
            " Package          Architecture  Version                  Repository      Size\n" \
            "================================================================================\n" \
            "Installing:\n" \
            " wireguard-dkms   noarch        1:1.0.20220627-1.el7     wireguard       1.8 M\n" \
            "Installing dependencies:\n" \
            " weak-dep-pkg     noarch        1.0-1                   wireguard       12 k\n"
    stderr = "Public key for weak-dep-pkg-1.0-1.noarch.rpm is not installed. Failing package is: weak-dep-pkg-1.0-1.noarch\n" \
             " GPG Keys are configured as: https://example.invalid/key.asc\n" \
             "Problem opening package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm\n" \
             "Error: GPG check FAILED\n"
    with_failing_dnf_shim(table, stderr) do
      result = PluginSpecHelper.run("package",
        {"name" => "wireguard-dkms", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Failed to validate GPG signature for wireguard-dkms-1:1.0.20220627-1.el7.noarch: Problem opening package wireguard-dkms-1.0.20220627-1.el7.noarch.rpm")
      result["rc"].as_i.must_equal(1)
      result["results"].as_a.must_equal([] of JSON::Any)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "produces the same shape from package: (use: dnf)" do
    with_failing_dnf_shim(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "redhat-lsb-core", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end

  it "produces the same failed-transaction shape from package: (use: dnf)" do
    with_failed_transaction_dnf_shim(FAILED_TRANSACTION_STDOUT, FAILED_TRANSACTION_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "elasticsearch-6.8.23", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal([
        "could not find java; set JAVA_HOME",
        "error: %prein(elasticsearch-0:6.8.23-1.noarch) scriptlet failed, exit status 1",
      ])
      result["results"].as_a.map(&.as_s).must_equal(["Installed: elasticsearch-6.8.23-1.noarch"])
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "failures", "msg", "rc", "results"])
    end
  end

  it "reports ansible's depsolve shape from package: (issue 216)" do
    with_failing_dnf_shim("", DEPSOLVE_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "perl-File-Temp", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "leaves the failures key out of a bare depsolve error (issue 989)" do
    # Ansible-core 2.21's dnf module wrapper forwards `failures` to
    # fail_json only when the backend script's list is non-empty, so a
    # depsolve error that never marks a spec unresolvable fails with
    # msg/results/rc and NO failures key at all (live-confirmed on
    # Rocky 9: `package: name=curl` with curl-minimal installed).
    with_failing_dnf_shim("", DEPSOLVE_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "curl", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "does not replay the transaction probe for a plain-spec depsolve failure" do
    # Issue #2973: a plain package spec marks nothing before resolve(), so
    # the depsolve failure's results are [] without paying for a second
    # solve; skipping it keeps an async dnf failure within its first poll
    # tick on a real host.
    with_failing_dnf_shim("", DEPSOLVE_STDERR, probe_results: ["Installed: bogus-1.noarch"]) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "curl", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "leaves the failures key out of package:'s bare depsolve error (issue 989)" do
    with_failing_dnf_shim("", DEPSOLVE_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "curl", "state" => "present", "use" => "dnf"})

      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "carries a marked group through a bare depsolve error (issue 2216)" do
    # markosamuli.linuxbrew's `yum: name: ["@Development Tools", git,
    # curl, ...]` fails its resolve on Rocky 9 (the installed
    # curl-minimal conflicts with curl), and the round's own ansible
    # dict still carried results ["Group development installed."]:
    # dnf.py's _ensure marks every group BEFORE base.resolve() raises
    # and its DepsolveError catch passes results=response['results'].
    # The probe reports what it had marked alongside its error, and
    # this engine sent [] instead.
    with_failing_dnf_shim("", DEPSOLVE_STDERR,
      probe_results: ["Group development installed."], probe_error: "Depsolve Error occurred") do
      result = PluginSpecHelper.run("yum",
        {"name" => "[\"@Development Tools\", \"curl\"]", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.map(&.as_s).must_equal(["Group development installed."])
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "carries a marked group through package:'s bare depsolve error (issue 2216)" do
    with_failing_dnf_shim("", DEPSOLVE_STDERR,
      probe_results: ["Group development installed."], probe_error: "Depsolve Error occurred") do
      result = PluginSpecHelper.run("package",
        {"name" => "[\"@Development Tools\", \"curl\"]", "state" => "present", "use" => "dnf"})

      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.map(&.as_s).must_equal(["Group development installed."])
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "produces the same shape from package: state latest (issue 114)" do
    # Real ansible fails `state: latest` for a missing package like
    # `state: present` (msg "Failed to install some of the specified
    # packages", failures ["No package libpng12 available."], rc 1);
    # reporting changed: true for a failed dnf/yum transaction is a
    # divergence, not a mere wording gap.
    with_failing_dnf_shim(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "libpng12", "state" => "latest", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end
end

describe "DnfInstallFailures parser - requested expansion (issue 213)" do
  it "expands one entry per requested occurrence when requested is given" do
    stdout = "No match for argument: bison-devel\nNo match for argument: libmcrypt-devel\nNo match for argument: libmcrypt\nNo match for argument: re2c\n"
    stderr = "Error: Unable to find a match: bison-devel libmcrypt-devel libmcrypt re2c libmcrypt-devel\n"

    DnfFailuresParseHarness.new.parse_dnf_install_failures(stdout, stderr,
      ["bison-devel", "libmcrypt-devel", "libmcrypt", "re2c", "libmcrypt-devel"]).must_equal(
      ["No package bison-devel available.",
       "No package libmcrypt-devel available.",
       "No package libmcrypt available.",
       "No package re2c available.",
       "No package libmcrypt-devel available."])
  end

  it "still dedupes when requested is nil" do
    stdout = "No match for argument: foo\nNo match for argument: bar\n"
    stderr = "Error: Unable to find a match: foo bar\n"

    DnfFailuresParseHarness.new.parse_dnf_install_failures(stdout, stderr).must_equal(
      ["No package foo available.", "No package bar available."])
  end

  it "trails parsed entries missing from the requested list in parse order" do
    stdout = "All matches were filtered out by modular filtering for argument: mysql-devel\n"
    stderr = "Error: All matches for argument: mysql-devel were filtered out by modular filtering\n"

    DnfFailuresParseHarness.new.parse_dnf_install_failures(stdout, stderr, ["other-pkg"]).must_equal(
      ["mysql-devel All matches were filtered out by modular filtering for argument: mysql-devel"])
  end
end

# Issue #2116 (robertdebock.nextcloud, Rocky 9): the role's
# `package: name: "{{ nextcloud_requirements }}"` asks for php-imagick
# (absent) and php-redis (module-filtered) in one transaction, and dnf
# 4.14's summary line names BOTH specs ("Error: Unable to find a match:
# php-imagick php-redis") while libdnf's MarkingError for the
# modular-filtered one is only the filtering text. Real ansible therefore
# carries one failures entry for php-redis - the modular-filtering wording
# - where parsing the CLI text also read the summary's reading of it as a
# second, missing-package entry. Both lines below are the install's real
# stdout/stderr, captured on Rocky 9.9.
MODULAR_SUMMARY_2116_STDOUT = "No match for argument: php-imagick\nAll matches were filtered out by modular filtering for argument: php-redis\n"
MODULAR_SUMMARY_2116_STDERR = "Error: Unable to find a match: php-imagick php-redis\n"

describe "dnf modular-filtered spec listed in the missing summary (issue 2116)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the modular-filtered spec under its own wording only (package: path)" do
    with_failing_dnf_shim(MODULAR_SUMMARY_2116_STDOUT, MODULAR_SUMMARY_2116_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "php-imagick,php-redis", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal([
        "No package php-imagick available.",
        "php-redis All matches were filtered out by modular filtering for argument: php-redis",
      ])
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "keeps each spec's verdict at its own request position (dnf module path)" do
    DnfFailuresParseHarness.new.parse_dnf_install_failures(
      MODULAR_SUMMARY_2116_STDOUT, MODULAR_SUMMARY_2116_STDERR, ["php-redis", "php-imagick"]).must_equal(
      ["php-redis All matches were filtered out by modular filtering for argument: php-redis",
       "No package php-imagick available."])
  end

  it "drops the summary's missing-package reading when no request list is given" do
    DnfFailuresParseHarness.new.parse_dnf_install_failures(
      MODULAR_SUMMARY_2116_STDOUT, MODULAR_SUMMARY_2116_STDERR).must_equal(
      ["No package php-imagick available.",
       "php-redis All matches were filtered out by modular filtering for argument: php-redis"])
  end
end

describe "DnfInstallFailures depsolve_failure_msg (issue 216)" do
  it "lifts the whole 'Problem:' block as ansible's Depsolve Error msg" do
    DnfFailuresParseHarness.new.depsolve_failure_msg(DEPSOLVE_STDERR).must_equal(DEPSOLVE_MSG)
  end

  it "returns nil for outputs nothing depsolve-shaped" do
    DnfFailuresParseHarness.new.depsolve_failure_msg("No match for argument: foo\n").must_be_nil
    DnfFailuresParseHarness.new.depsolve_failure_msg("").must_be_nil
  end

  it "stops at the first block when a later Problem block follows (dnf+yum compound output)" do
    third_block = DEPSOLVE_STDERR + "Problem: package another-1.0.noarch from appstream is filtered out\n(try to add '--allowerasing')\n"
    DnfFailuresParseHarness.new.depsolve_failure_msg(third_block).must_equal(DEPSOLVE_MSG)
  end
end

# Issue #267 (Rocky, `package: name=cfssl-1.3.2 state=installed` with a
# yum repo whose repodata/repomd.xml 404s): real ansible's dnf module
# reports a metadata-download failure as JUST libdnf's own error text -
# the "Failed to download metadata for repo" summary line with dnf's
# "Error: " prefix stripped - with results [], rc 1 and NO stderr
# (previously the raw dnf stderr became msg + a stderr key) and NO
# failures list. Same shape from both shell-out paths, like the
# depsolve catch: `package:`'s own dnf/yum compound and the dnf/yum
# plugins' shared install batch.
METADATA_404_MSG    = "Failed to download metadata for repo 'cfssl': Cannot download repomd.xml: Cannot download repodata/repomd.xml: All mirrors were tried"
METADATA_404_STDERR = "Errors during downloading metadata for repository 'cfssl':\n  - Status code: 404 for https://dl.bintray.com/jumperfly/yum/cfssl/stable/repodata/repomd.xml (IP: 3.95.117.170)\n" +
                      "Error: " + METADATA_404_MSG + "\n"

describe "dnf/yum repo-metadata download failure - ansible's bare msg shape (issue 267)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports just libdnf's metadata text from package: state installed" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "cfssl-1.3.2", "state" => "installed", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "reports the same shape from the dnf plugin's install path" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "cfssl-1.3.2", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "reports rc 1 from a failing update_cache-only refresh (issue 301)" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("yum",
        {"name" => "[]", "update_cache" => "true", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "reports one bare msg when the dnf||yum compound prints the line twice" do
    # The compound prints its own copy per package-manager binary; the
    # reported msg keeps only the first (the task's own dnf attempt).
    DnfFailuresParseHarness.new.repo_metadata_failure_msg(METADATA_404_STDERR * 2).must_equal(METADATA_404_MSG)
  end
end

describe "DnfInstallFailures repo_metadata_failure_msg (issue 267)" do
  it "strips dnf's Error: prefix from the summary line" do
    DnfFailuresParseHarness.new.repo_metadata_failure_msg(METADATA_404_STDERR).must_equal(METADATA_404_MSG)
  end

  it "returns nil for outputs without the metadata-download line" do
    DnfFailuresParseHarness.new.repo_metadata_failure_msg(MISSING_PKG_STDOUT + MISSING_PKG_STDERR).must_be_nil
    DnfFailuresParseHarness.new.repo_metadata_failure_msg("").must_be_nil
  end
end

# Issue #2148 (robertdebock.powertools' "Yum update cache" handler on Rocky
# 9, where the role's own ini_file created a bare [powertools] section): a
# repo enabled with neither a baseurl nor a mirrorlist fails the same way a
# 404ing repomd.xml does - dnf warns about the repo's missing name and then
# prints its RepoError, and ansible's update_cache_only() forwards str(e)
# alone.
BASEURL_MSG_2148    = "Cannot find a valid baseurl for repo: powertools"
BASEURL_STDERR_2148 = "Repository 'powertools' is missing name in configuration, using id.\n" +
                      "Error: " + BASEURL_MSG_2148 + "\n"

describe "DnfInstallFailures repo_metadata_failure_msg (issue 2148)" do
  it "lifts dnf's valid-baseurl RepoError out of the warnings around it" do
    DnfFailuresParseHarness.new.repo_metadata_failure_msg(BASEURL_STDERR_2148).must_equal(BASEURL_MSG_2148)
  end
end

# Issue #321 (Rocky 9, `package: name: [libunwind, lttng-ust, libcurl]`
# where libunwind doesn't exist and libcurl conflicts with the installed
# libcurl-minimal): real's dnf module marks the missing spec into its
# failures list FIRST and then STILL depsolves the survivors, so the
# task fails with the depsolve msg AND the missing-spec failures (key
# order changed failures msg rc results failed) - while the CLI aborts
# at the missing spec and only ever says "Error: Unable to find a
# match". krikri hunts the Problem block out by re-running the stricken
# specs with --assumeno (no package can land, the re-resolution still
# prints the block); --setopt=strict=0 / --skip-broken would suppress
# it, which is exactly what ansible's depsolve catch reports as msg.
MISSING_MULTI_STDOUT_321 = "No match for argument: libunwind\n"
MISSING_MULTI_STDERR_321 = "Error: Unable to find a match: libunwind\n"
# The retry stage's first-Problem - the (try to add ...) hint outside
# what depsolve_failure_msg lifts into the msg, like the live output.
DEPSOLVE_PROBLEM_LINE_321 = " Problem: package libcurl-8.0.1-51.el9.x86_64 from appstream conflicts with libcurl-minimal-8.0.1-51.el9.x86_64 provided by libcurl-minimal-8.0.1-51.el9.x86_64"
DEPSOLVE_RETRY_STDERR_321 = "Error: \n" + DEPSOLVE_PROBLEM_LINE_321 +
                            "\n" +
                            "(try to add '--allowerasing' to replace conflicting packages or '--skip-broken' to skip uninstallable packages or '--nobest' to use not only best candidate packages)\n"
DEPSOLVE_MSG_321 = "Depsolve Error occurred: \n" + DEPSOLVE_PROBLEM_LINE_321

# The shim's stage switch keys on the real command shape, so a retry
# that forgets either half of the change (the stripped spec list OR the
# --assumeno flag) falls to the default branch and cannot reach the
# Problem block. Anything matching neither pattern runs like the first
# attempt (the probes and the -y retries of the first compound).
private def dnf_shim_stage_lines(stdout : String, stderr : String) : String
  lines = "cat <<'KRIKRI_FAKE_DNF_EOF'\n#{stdout}KRIKRI_FAKE_DNF_EOF\n"
  lines += stderr.lines.map { |line| "echo '#{line.gsub("'", "'\\''")}' >&2" }.join("\n") + "\n" unless stderr.empty?
  lines
end

private def with_two_stage_dnf_shim(match : String, first_stdout : String, first_stderr : String, retry_stdout : String, retry_stderr : String, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-two-stage")
  Dir.mkdir_p(shim_dir)
  script = "#!/bin/sh\ncase \"$*\" in\n" +
           "*#{match}*)\n#{dnf_shim_stage_lines(first_stdout, first_stderr)};;\n" +
           "*--assumeno*)\n#{dnf_shim_stage_lines(retry_stdout, retry_stderr)};;\n" +
           "*)\n#{dnf_shim_stage_lines(first_stdout, first_stderr)};;\n" +
           "esac\nexit 1\n"
  File.write("#{shim_dir}/dnf", script)
  File.chmod("#{shim_dir}/dnf", 0o755)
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

describe "dnf missing-spec + depsolve - ansible's combined depsolve shape (issue 321)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the depsolve msg with the missing-spec failures from package:" do
    with_two_stage_dnf_shim("libunwind", MISSING_MULTI_STDOUT_321, MISSING_MULTI_STDERR_321, "", DEPSOLVE_RETRY_STDERR_321) do
      result = PluginSpecHelper.run("package",
        {"name" => "libunwind, lttng-ust, libcurl", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG_321)
      result["failures"].as_a.map(&.as_s).must_equal(["No package libunwind available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(6).must_equal(["changed", "failures", "msg", "rc", "results", "failed"])
    end
  end

  it "reports the same combined shape from the dnf plugin's install batch" do
    with_two_stage_dnf_shim("libunwind", MISSING_MULTI_STDOUT_321, MISSING_MULTI_STDERR_321, "", DEPSOLVE_RETRY_STDERR_321) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "libunwind, lttng-ust, libcurl", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG_321)
      result["failures"].as_a.map(&.as_s).must_equal(["No package libunwind available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(6).must_equal(["changed", "failures", "msg", "rc", "results", "failed"])
    end
  end

  it "keeps the canned install-failure shape when the survivors re-resolve clean" do
    with_two_stage_dnf_shim("libunwind", MISSING_MULTI_STDOUT_321, MISSING_MULTI_STDERR_321,
      "Last metadata expiration check: 0:00:01 ago on Fri Oct 24 00:00:00 2026.\n", "Operation aborted.\n") do
      result = PluginSpecHelper.run("package",
        {"name" => "libunwind, lttng-ust, libcurl", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package libunwind available."])
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end
end

describe "DnfInstallFailures missing-spec stripping (issue 321)" do
  it "collects specs only from the missing-package wording, deduped" do
    DnfFailuresParseHarness.new.missing_specs_from_failures([
      "No package libunwind available.",
      "mysql-devel All matches were filtered out by modular filtering for argument: mysql-devel",
      "No package lttng-ust available.",
      "No package libunwind available.",
    ]).must_equal(["libunwind", "lttng-ust"])
  end

  it "strips missing specs from a batch, keeping modular-filtering specs" do
    DnfFailuresParseHarness.new.specs_without_missing(
      ["libunwind", "mysql-devel", "lttng-ust", "libcurl"],
      ["No package libunwind available."]).must_equal(["mysql-devel", "lttng-ust", "libcurl"])
  end

  it "returns the batch untouched when no missing-spec entry matched" do
    harness = DnfFailuresParseHarness.new
    harness.specs_without_missing(
      ["libcurl"],
      ["mysql-devel All matches were filtered out by modular filtering for argument: mysql-devel"]).must_equal(["libcurl"])
    harness.specs_without_missing(["libcurl"], [] of String).must_equal(["libcurl"])
  end
end

# Issues #769/#932 (Rocky 10, `cacheonly: true` + stale package cache): the
# transaction resolves fine, then base.download_packages()' cache
# verification (dnf/base.py _select_remote_pkgs) raises a plain
# dnf.exceptions.Error - not a DownloadError. Since ansible-core 2.21 the
# module is a wrapper around an embedded script (_embed/dnf.py) that only
# catches DownloadError around the download and only catches
# dnf.exceptions.Error around resolve(), so this one escapes to the
# script's blanket `except Exception`: msg is the bare exception text (no
# "Unknown Error occurred: " prefix), results [], rc 1, and the empty
# `failures` list the script reports is never forwarded by the module
# wrapper - the fatal carries no failures key at all (issue #932,
# live-verified on rockylinux:10 with ansible-core 2.21.6). The CLI prints
# the same failure as log lines - captured live from rockylinux:10's
# `dnf -y update --cacheonly ... gzip`:
CACHEONLY_INVALID_CACHE_STDERR = "Error opening /var/cache/dnf/baseos-5b8a90704d474d3e/packages/gzip-1.13-4.el10_2.x86_64.rpm: No such file or directory\n" \
                                 "Package \"gzip-1.13-4.el10_2.x86_64\" from repository \"baseos\" has incorrect checksum\n" \
                                 "Error: Some packages have invalid cache, but cannot be downloaded due to \"--cacheonly\" option\n"
CACHEONLY_INVALID_CACHE_MSG = "Some packages have invalid cache, but cannot be downloaded due to \"--cacheonly\" option"

# An args-aware shim pair: the `rpm` script answers the installed?-
# precheck (argv0 is rpm itself, so no name check), the `dnf` script's
# `--available` branch answers the not-installed fallback probe, and the
# actual transaction replays the captured failure.
private def with_cacheonly_dnf_shim(installed : Bool, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-dnf-cacheonly")
  Dir.mkdir_p(shim_dir)
  rpm_script = "#!/bin/sh\n"
  rpm_script += "case \"$*\" in *--whatprovides*) exit 1;; esac\n"
  # The installed?-precheck is one batched `rpm -q --qf` for the whole
  # package list (issue #904), so an "installed" answer has to come back
  # as the NEVRA that query would print, not as a bare exit status.
  rpm_script += installed ? "case \"$*\" in *--qf*) printf 'gzip-1.13-4.el10_2.x86_64'; exit 0;; esac\nexit 0\n" : "exit 1\n"
  File.write("#{shim_dir}/rpm", rpm_script)
  File.chmod("#{shim_dir}/rpm", 0o755)
  dnf_script = "#!/bin/sh\ncase \"$*\" in\n  *--available*) exit 0;;\n  *list*) exit 1;;\nesac\n"
  dnf_script += dnf_shim_stage_lines("", CACHEONLY_INVALID_CACHE_STDERR)
  dnf_script += "exit 1\n"
  File.write("#{shim_dir}/dnf", dnf_script)
  File.chmod("#{shim_dir}/dnf", 0o755)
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

describe "dnf cacheonly download failure - ansible's blanket-handler shape (issues 769, 932)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the bare download error with no failures key for an update_only transaction" do
    with_cacheonly_dnf_shim(installed: true) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "gzip", "state" => "present", "update_only" => "true", "cacheonly" => "true",
         "exclude" => "[\"hodypf\", \"ziqoek\", \"zycppc\"]", "security" => "false"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(CACHEONLY_INVALID_CACHE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(4).must_equal(["msg", "results", "rc", "failed"])
    end
  end

  it "reports the same shape from the install batch (package not in cache)" do
    with_cacheonly_dnf_shim(installed: false) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "gzip", "state" => "present", "cacheonly" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(CACHEONLY_INVALID_CACHE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(4).must_equal(["msg", "results", "rc", "failed"])
    end
  end

  # The issue #932 playbook: `state: latest`, `update_only` and
  # `cacheonly` against an installed package, with the chaos mutations
  # around it (best/bugfix/security/exclude/lock_timeout) - the same
  # blanket-handler fatal, msg unprefixed and no `failures` key.
  it "reports the issue 932 state-latest parameter set the same way" do
    with_cacheonly_dnf_shim(installed: true) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "gzip", "state" => "latest", "update_only" => "true", "cacheonly" => "true",
         "best" => "false", "bugfix" => "false", "security" => "false",
         "exclude" => "[\"ehswcf\", \"qfrvxt\"]", "lock_timeout" => "84"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(CACHEONLY_INVALID_CACHE_MSG)
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end
end

# Issue #1050 (kurron.resilio-sync, Rocky 9 --check): ansible's dnf module
# resolves the transaction BEFORE its check-mode stop (dnf.py's
# base.resolve()), so a solver-unsatisfiable goal fails the task with the
# Depsolve Error block under --check exactly like the real install - this
# engine's check-mode branches reported the would-install shape without
# ever running that resolution (check mode ended changed, rc 0, where
# real ended failed). Same shimmed dnf as the real-run tests above; the
# "Operation aborted." twin is what the --assumeno probe gets for a
# SOLVABLE goal (it aborts before downloading or installing anything),
# which must stay a clean would-install.
describe "dnf check-mode resolution probe (issue 1050)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "check mode on a solver-unsatisfiable install fails with the depsolve shape, not changed" do
    with_failing_dnf_shim("", DEPSOLVE_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "curl", "state" => "present", "_ansible_check_mode" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DEPSOLVE_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "check mode on a solvable install keeps the would-install shape when the probe aborts" do
    with_failing_dnf_shim("", "Operation aborted.\n") do
      result = PluginSpecHelper.run("dnf",
        {"name" => "curl", "state" => "present", "_ansible_check_mode" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"]?.try(&.as_bool).must_be_nil
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Check mode: No changes made, but would have if not in check mode")
      result["results"].as_a.map(&.as_s).must_equal(["Installed: curl"])
      result["rc"].as_i.must_equal(0)
    end
  end

  it "check mode on a goal whose resolution is empty is real's ok no-op, not a would-install (issue 1574)" do
    with_carried_provides_dnf_shim do
      result = PluginSpecHelper.run("dnf",
        {"name" => "glusterfs-libs", "state" => "present", "_ansible_check_mode" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"]?.try(&.as_bool).must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(0)
      result.as_h.keys.must_equal(["msg", "changed", "results", "rc"])
    end
  end
end

# Issue #1031 (aaditya2801.k8s_master, Rocky --check): ansible's dnf
# module builds its dnf Base and fill_sack()s EVERY enabled repo before
# it resolves anything at all, so a repo whose repomd.xml cannot be
# downloaded fails the task with libdnf's bare metadata msg whatever the
# request was - state: absent, a nameless invocation, `list:`, in
# --check too. This engine formed those verdicts from probes that never
# load the repo metadata (`rpm -q`, a `dnf remove` that resolves from
# the installed set alone), so check mode reported per-spec failed/ok
# where ansible failed on the metadata for every item. The cases below
# pin the metadata shape for exactly those invocation-less verdicts; the
# issue's own `package:` loop shape is pinned in
# package_dnf_check_mode_test.cr.
describe "dnf-family fill_sack metadata load preempts every verdict (issue 1031)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "check mode state: absent fails with the metadata shape instead of a would-remove plan" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "cfssl-1.3.2", "state" => "absent", "_ansible_check_mode" => "true"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "a real state: absent fails with the metadata shape before any removal can run" do
    # `dnf remove` resolves from the installed set alone and would even
    # remove where ansible's fill_sack() already failed the task - the
    # metadata load has to come first in a real run too.
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "cfssl-1.3.2", "state" => "absent"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "a nameless invocation fails with the metadata shape instead of an early verdict" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "list: reports the metadata shape instead of an empty/raw listing failure" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"list" => "installed"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "package:'s state: absent fails with the same shape" do
    with_failing_dnf_shim("", METADATA_404_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "cfssl-1.3.2", "state" => "absent", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(METADATA_404_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end
end

# Issue #1055 (officel.mysql56, check phase): under --check this engine
# reported "changed" for the role's `yum: name: mysql-community-server`
# where real ansible fatal'd. Ansible's dnf module marks every spec and
# resolves the transaction BEFORE its check-mode stop (it stops only
# before do_transaction), so a package the repos cannot name fails the
# task in check mode with the very shape the real install reports:
#   fatal: [testhost]: FAILED! => {"changed": false, "failures": ["No
#   package mysql-community-server available."], "msg": "Failed to
#   install some of the specified packages", "rc": 1, "results": []}
# Live-verified against ansible-core 2.21.6 on a Rocky 9 target with the
# role's own enablerepo globs (which match no repo there either - real's
# dnf backend warns and continues past them, so the failure is the
# missing package). The check-mode resolution probe above fails this
# case through the same parsers the real install uses; these pin its
# exact shape.
#
# dnf/rpm are not on the spec host; everything runs against shimmed
# binaries on PATH via the plugin's _environment (same method as the
# issue-781/1019 tests) - no process-wide ENV mutation, so no serial!.
# The dnf shim logs every invocation so the tests can prove check mode
# RESOLVES the transaction (the --assumeno probe) instead of guessing
# "changed", and it answers a resolvable probe with real dnf's own
# abort shape ("Operation aborted.", exit 1) - which must not read as a
# failure.
private def with_dnf1055_shims(install_mode : String, available : Array(String), &)
  bin_dir = File.join(Dir.tempdir, "krikri-dnf1055-#{Random.rand(1_000_000)}")
  log = File.join(bin_dir, "calls.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-'SH'
    #!/bin/sh
    if [ "$1" = "-qp" ]; then
      [ -f "$4" ] || exit 1
      printf '%s\n' "${KRIKRI_RPM_FILE_NEVRA:-}"
      exit 0
    fi
    if [ "$2" = "--whatprovides" ]; then
      exit 1
    fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    if [ -f "$qarg" ]; then
      printf '%s\n' "${KRIKRI_RPM_FILE_NEVRA:-}"
      exit 0
    fi
    for pair in ${KRIKRI_RPM_INSTALLED:-}; do
      pkg="${pair%%=*}"; nevra="${pair#*=}"
      [ "$qarg" = "$pkg" ] && { printf '%s\n' "$nevra"; exit 0; }
    done
    exit 1
    SH

  dnf_shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    case "$2/$3" in
      "list/--available")
        for pair in ${KRIKRI_DNF_AVAILABLE:-}; do
          pkg="${pair%%=*}"; evr="${pair#*=}"
          [ "$4" = "$pkg" ] && { printf 'Available Packages\n%s.x86_64 %s fakerepo\n' "$pkg" "$evr"; exit 0; }
        done
        exit 1
        ;;
    esac
    for arg in "$@"; do
      case "$arg" in
        --enablerepo=*)
          echo "Error: Unknown repo: '${arg#--enablerepo=}'" >&2
          exit 1
          ;;
      esac
    done
    case "$1" in
      install)
        case "${KRIKRI_DNF_INSTALL_MODE:-missing}" in
          missing)
            echo "No match for argument: mysql-community-server"
            echo "Error: Unable to find a match: mysql-community-server" >&2
            exit 1
            ;;
          aborted)
            echo "Operation aborted."
            exit 1
            ;;
        esac
        ;;
    esac
    echo "Nothing to do"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), dnf_shim)
  File.write(File.join(bin_dir, "yum"), dnf_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                    => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG"          => log,
    "KRIKRI_DNF_INSTALL_MODE" => install_mode,
    "KRIKRI_DNF_AVAILABLE"    => available.join(" "),
    "KRIKRI_RPM_INSTALLED"    => "",
    "KRIKRI_RPM_FILE_NEVRA"   => "tree-1.8.0-10.el9.x86_64",
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

describe "dnf/yum check mode - an unresolvable spec fails like the real install (issue 1055)" do
  it "check mode fails a missing package with the install-failure shape, like real ansible" do
    with_dnf1055_shims("missing", [] of String) do |env, log|
      result = PluginSpecHelper.run("yum", {
        "name"                => "mysql-community-server",
        "state"               => "present",
        "enablerepo"          => "mysql-community*,mysql-tools*,mysql56*",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package mysql-community-server available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
      # The verdict comes from RESOLVING, not from a guess - the probe
      # ran its marks/resolve pass before the failure was known.
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("--assumeno").must_equal(true)
    end
  end

  it "state latest fails a missing package in check mode the same way" do
    with_dnf1055_shims("missing", [] of String) do |env, _|
      result = PluginSpecHelper.run("dnf", {
        "name"                => "mysql-community-server",
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package mysql-community-server available."])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "a resolvable spec keeps the would-install shape - the probe's abort is not a failure" do
    with_dnf1055_shims("aborted", ["chrony=4.8-1.el9"]) do |env, log|
      result = PluginSpecHelper.run("dnf", {
        "name"                => "chrony",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"]?.try(&.as_bool?).must_be_nil
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Check mode: No changes made, but would have if not in check mode")
      result["results"].as_a.map(&.as_s).must_equal(["Installed: chrony-4.8-1.el9.x86_64"])
      result["rc"].as_i.must_equal(0)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("--assumeno").must_equal(true)
    end
  end
end

describe "dnf failed-install results carry the resolved transaction (issue 1020)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the replayed transaction entries in the fatal results (dnf)" do
    with_failing_dnf_shim_and_probe(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "[\"vim\", \"redhat-lsb-core\"]", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.map(&.as_s).must_equal(PROBE_RESULTS)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end

  it "reports the replayed transaction entries in the fatal results (package: state latest)" do
    # The round's own shape: archf.packages' `package: name={{common_pkgs}}
    # state=latest` (issue #1020).
    with_failing_dnf_shim_and_probe(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "[\"vim\", \"redhat-lsb-core\"]", "state" => "latest", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.map(&.as_s).must_equal(PROBE_RESULTS)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal(["msg", "failures", "results", "rc", "failed"])
    end
  end
end

# Issue #1729 (ekultails.ansible_role_wine, Rocky 9): installing
# openldap.i686 next to the installed openldap.x86_64 fails dnf's
# TRANSACTION TEST - a libdnf exception ansible's dnf module reports as
# its own str(e), "Transaction test error:" plus one indented file
# conflict line each (results [], rc 1, no failures/stderr key). The CLI
# prints the same block behind an "Error: " prefix, and `package:`'s
# `dnf ... || yum ...` compound prints it twice, one copy per binary -
# neither of which real ansible's msg carries. Taken verbatim from the
# issue's real-ansible fatal.
TX_TEST_MSG = "Transaction test error:\n" \
              "  file /usr/share/doc/openldap/ANNOUNCEMENT from install of openldap-2.6.13-1.el9.i686 conflicts with file from package openldap-2.6.3-1.el9.x86_64\n" \
              "  file /usr/share/doc/openldap/CHANGES from install of openldap-2.6.13-1.el9.i686 conflicts with file from package openldap-2.6.3-1.el9.x86_64\n"
TX_TEST_STDERR = "Error: #{TX_TEST_MSG}\n"

describe "dnf/yum transaction test failure - libdnf's own error text (issue 1729)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the CLI block without its Error: prefix (dnf)" do
    with_failing_dnf_shim("", TX_TEST_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "openldap.i686", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(TX_TEST_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end

  it "keeps only the first block of package:'s dnf/yum compound (package)" do
    with_failing_dnf_shim("", TX_TEST_STDERR + TX_TEST_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "openldap.i686", "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(TX_TEST_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end
end

# Issue #3028 (package-manager failure-wrapper audit): the last-resort
# wrappers ("Failed to install <name>: <stderr>" + stderr key in
# plugins/package.cr, "Failed to install packages" raw dump in
# rpm_package.cr) are strings ansible-core 2.21.6 never prints. The
# embedded dnf backend (module_utils/_embed/dnf.py) reports a download
# failure through its one DownloadError catch as "Failed to download
# packages: <errmap>" (the "<str(pkg)>: <error>" line per failing package),
# and every exception it does not classify - the staged-rpm
# _get_key_for_package ValueError and plain libdnf Errors alike - through
# its blanket `except Exception` as str(e) verbatim, which is exactly the
# text dnf/cli/main.py's ex_Error prints after "Error: ". All three carry
# rc 1 and no stderr/failures key. The texts below are captured live from
# dnf 4.14.0 on Rocky 9.9 (the CLI side) and ansible-core 2.21.6 (the
# module side), see the 3028-dnf-* corpus cases.
DOWNLOAD_FAILURE_STDERR = "Error: Error downloading packages:\n" \
                          "  tree-1.8.0-10.el9.x86_64: Cannot download, all mirrors were already tried without success\n"
DOWNLOAD_FAILURE_MSG = "Failed to download packages: tree-1.8.0-10.el9.x86_64: Cannot download, all mirrors were already tried without success"

COMMANDLINE_KEY_STDERR = "Unable to retrieve a key for a commandline package: tree-1.8.0-10.el9.x86_64\n" \
                         "Error: GPG check FAILED\n"
COMMANDLINE_KEY_MSG = "Unable to retrieve a key for a commandline package: tree-1.8.0-10.el9.x86_64"

BLANKET_CHECKSUM_STDERR = "Error opening /work/repo/tree-1.8.0-10.el9.x86_64.rpm: No such file or directory\n" \
                          "Package \"tree-1.8.0-10.el9.x86_64\" from local repository \"workrepo\" has incorrect checksum\n" \
                          "Error: Some packages from local repository have incorrect checksum\n"
BLANKET_CHECKSUM_MSG = "Some packages from local repository have incorrect checksum"

BLANKET_TRANSACTION_STDERR = "Transaction couldn't start:\n" \
                             "unpacking of archive failed on file /usr/bin/busybox;6a2f1c9d: cpio: open\n" \
                             "Error: Could not run transaction.\n"
BLANKET_TRANSACTION_MSG = "Could not run transaction."

describe "DnfInstallFailures download_failure_msg (issue 3028)" do
  it "de-indents the CLI block back into ansible's errmap text" do
    DnfFailuresParseHarness.new.download_failure_msg(DOWNLOAD_FAILURE_STDERR).must_equal(DOWNLOAD_FAILURE_MSG)
  end

  it "joins a multi-line errmap with newlines after the prefix" do
    stderr = "Error: Error downloading packages:\n  foo-1.0-1.x86_64: Cannot download, all mirrors were already tried without success\n  bar-2.0-1.x86_64: Status code: 404 for http://example.invalid/bar.rpm\n"
    DnfFailuresParseHarness.new.download_failure_msg(stderr).must_equal(
      "Failed to download packages: foo-1.0-1.x86_64: Cannot download, all mirrors were already tried without success\n" \
      "bar-2.0-1.x86_64: Status code: 404 for http://example.invalid/bar.rpm")
  end

  it "keeps only the first block of the dnf/yum compound" do
    DnfFailuresParseHarness.new.download_failure_msg(DOWNLOAD_FAILURE_STDERR + DOWNLOAD_FAILURE_STDERR).must_equal(DOWNLOAD_FAILURE_MSG)
  end

  it "returns nil without the Error downloading packages: marker" do
    DnfFailuresParseHarness.new.download_failure_msg(BLANKET_CHECKSUM_STDERR).must_be_nil
    DnfFailuresParseHarness.new.download_failure_msg("").must_be_nil
  end
end

describe "DnfInstallFailures commandline_key_failure_msg (issue 3028)" do
  it "claims the ValueError line the blanket handler reports verbatim" do
    DnfFailuresParseHarness.new.commandline_key_failure_msg(COMMANDLINE_KEY_STDERR).must_equal(COMMANDLINE_KEY_MSG)
  end

  it "returns nil for outputs without the commandline-package text" do
    DnfFailuresParseHarness.new.commandline_key_failure_msg(DOWNLOAD_FAILURE_STDERR).must_be_nil
    DnfFailuresParseHarness.new.commandline_key_failure_msg("").must_be_nil
  end
end

describe "DnfInstallFailures blanket_error_failure_msg (issue 3028)" do
  it "reports the CLI's Error: line text as the blanket msg" do
    DnfFailuresParseHarness.new.blanket_error_failure_msg(BLANKET_CHECKSUM_STDERR).must_equal(BLANKET_CHECKSUM_MSG)
    DnfFailuresParseHarness.new.blanket_error_failure_msg(BLANKET_TRANSACTION_STDERR).must_equal(BLANKET_TRANSACTION_MSG)
  end

  it "takes the LAST Error: line - earlier ones can be log lines" do
    stderr = "Error: Failed to download metadata for repo 'gone': skipping\n" \
             "Error: Could not run transaction.\n"
    DnfFailuresParseHarness.new.blanket_error_failure_msg(stderr).must_equal("Could not run transaction.")
  end

  it "never claims the CLI-only aggregate texts" do
    DnfFailuresParseHarness.new.blanket_error_failure_msg(COMMANDLINE_KEY_STDERR).must_be_nil
    DnfFailuresParseHarness.new.blanket_error_failure_msg("Transaction failed\nError: Transaction failed\n").must_be_nil
  end

  it "returns nil without any Error: line" do
    DnfFailuresParseHarness.new.blanket_error_failure_msg("Operation aborted.\n").must_be_nil
    DnfFailuresParseHarness.new.blanket_error_failure_msg("").must_be_nil
  end
end

describe "dnf download failure - ansible's DownloadError shape (issue 3028)" do
  it "reports the errmap msg with the resolved transaction in results" do
    with_failing_dnf_shim("", DOWNLOAD_FAILURE_STDERR, probe_results: PROBE_RESULTS) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "tree", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(DOWNLOAD_FAILURE_MSG)
      result["results"].as_a.map(&.as_s).must_equal(PROBE_RESULTS)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(5).must_equal(["changed", "msg", "rc", "results", "failed"])
    end
  end
end

describe "dnf staged-rpm untrusted key - ansible's blanket shape (issue 3028)" do
  it "reports the ValueError text verbatim with results []" do
    with_failing_dnf_shim("", COMMANDLINE_KEY_STDERR) do
      # A staged .rpm spec whose file is missing takes the plugin's own
      # "Error occurred attempting remote rpm operation: Could not open:"
      # pre-check (itself pinned to dnf.py's add_remote_rpms wrap), so the
      # shape under test needs a readable file of any content.
      rpm_file = File.join(PluginSpecHelper.tmp_path("staged-rpm"), "tree-1.8.0-10.el9.x86_64.rpm")
      Dir.mkdir_p(File.dirname(rpm_file))
      File.write(rpm_file, "not really an rpm\n")

      result = PluginSpecHelper.run("dnf",
        {"name" => rpm_file, "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(COMMANDLINE_KEY_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(4).must_equal(["msg", "results", "rc", "failed"])
    end
  end
end

describe "dnf blanket Error line - ansible's blanket shape (issue 3028)" do
  it "reports the local-repo checksum text instead of the raw dump" do
    with_failing_dnf_shim("", BLANKET_CHECKSUM_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "tree", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(BLANKET_CHECKSUM_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
      result.as_h.keys.first(4).must_equal(["msg", "results", "rc", "failed"])
    end
  end

  it "reports the could-not-run-transaction text instead of the raw dump" do
    with_failing_dnf_shim("", BLANKET_TRANSACTION_STDERR) do
      result = PluginSpecHelper.run("dnf",
        {"name" => "busybox", "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(BLANKET_TRANSACTION_MSG)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end
end

# Issue #3030 (robertdebock.atom): an existing local .rpm file that dnf
# cannot parse (the role's get_url left a non-RPM file at /tmp) is routed
# by ansible's dnf module through base.add_remote_rpms, whose except wraps
# libdnf's "Could not open: <path>" as "Error occurred attempting remote
# rpm operation: <e>" with results=[] and rc=1. The plugin's readability
# pre-check only caught a MISSING file, so the CLI's "Can not load RPM
# file"/"Could not open" output fell through to the raw failures dump.
describe "dnf existing unparseable local rpm - remote-rpm wrap (issue 3030)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the CLI's unloadable file with the remote-rpm wrap" do
    rpm_file = File.join(PluginSpecHelper.tmp_path("invalid-local-rpm"), "atom.x86_64.rpm")
    Dir.mkdir_p(File.dirname(rpm_file))
    File.write(rpm_file, "<html>not an rpm package</html>\n")
    stderr = "Can not load RPM file: #{rpm_file}.\n" \
             "Could not open: #{rpm_file}\n" \
             "Last metadata expiration check: 0:05:04 ago on Fri Dec 18 08:13:59 2026.\n"

    with_failing_dnf_shim("", stderr) do
      result = PluginSpecHelper.run("dnf",
        {"name" => rpm_file, "state" => "present"},
        vars: {"ansible_pkg_mgr" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error occurred attempting remote rpm operation: Could not open: #{rpm_file}")
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports the same wrap through package: use dnf" do
    rpm_file = File.join(PluginSpecHelper.tmp_path("invalid-local-rpm-package"), "atom.x86_64.rpm")
    Dir.mkdir_p(File.dirname(rpm_file))
    File.write(rpm_file, "<html>not an rpm package</html>\n")
    stderr = "Can not load RPM file: #{rpm_file}.\n" \
             "Could not open: #{rpm_file}\n" \
             "Last metadata expiration check: 0:05:04 ago on Fri Dec 18 08:13:59 2026.\n"

    with_failing_dnf_shim("", stderr) do
      result = PluginSpecHelper.run("package",
        {"name" => rpm_file, "state" => "present", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Error occurred attempting remote rpm operation: Could not open: #{rpm_file}")
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("failures").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end
end

# Issue #3160 (daixijun.php, Rocky 9): the role's `php_dependencies` lists
# bison-devel twice and ansible's dnf module reports one failures entry per
# requested spec in request order, duplicates kept - dnf's CLI only prints
# each missing spec once. `package:`'s dnf failure path called the shared
# parser without its request list and emitted the deduped fallback.
describe "package: dnf duplicate requested specs in failures (issue 3160)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "keeps a duplicate requested spec at its request position" do
    stdout = "No match for argument: re2c\n" \
             "No match for argument: bison-devel\n" \
             "No match for argument: libzip-devel\n" \
             "No match for argument: openjpeg-devel\n" \
             "No match for argument: libmcrypt-devel\n" \
             "No match for argument: msgpack-devel\n" \
             "All matches were filtered out by modular filtering for argument: mariadb-devel\n"
    stderr = "Error: Unable to find a match: re2c bison-devel libzip-devel openjpeg-devel libmcrypt-devel msgpack-devel bison-devel mariadb-devel\n"

    with_failing_dnf_shim(stdout, stderr) do
      result = PluginSpecHelper.run("package",
        {"name" => "[\"re2c\", \"bison-devel\", \"libzip-devel\", \"openjpeg-devel\", \"libmcrypt-devel\", \"msgpack-devel\", \"bison-devel\", \"mariadb-devel\"]",
         "state" => "present", "update_cache" => "yes", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal([
        "No package re2c available.",
        "No package bison-devel available.",
        "No package libzip-devel available.",
        "No package openjpeg-devel available.",
        "No package libmcrypt-devel available.",
        "No package msgpack-devel available.",
        "No package bison-devel available.",
        "mariadb-devel All matches were filtered out by modular filtering for argument: mariadb-devel",
      ])
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end
end

# Issue #3161 (daixijun.php, Rocky 9): ansible's dnf module refreshes the
# repo metadata in _setup_base (base.update_cache() before fill_sack) and
# then resolves the transaction, so a failed install with update_cache: yes
# still reports its resolved `results`. The embedded replay now mirrors
# that refresh, so the probe must no longer be skipped when update_cache is
# set.
private def with_dnf3161_spy_probe(&)
  root = PluginSpecHelper.tmp_path("dnf-3161-spy")
  bin_dir = File.join(root, "bin")
  lib_dir = File.join(root, "lib")
  log = File.join(root, "probe.log")
  Dir.mkdir_p(bin_dir)
  Dir.mkdir_p(File.join(lib_dir, "dnf"))

  failing = "#!/bin/sh\n" \
            "cat <<'KRIKRI_FAKE_DNF_EOF'\nNo match for argument: bison-devel\nKRIKRI_FAKE_DNF_EOF\n" \
            "echo 'Error: Unable to find a match: bison-devel' >&2\n" \
            "exit 1\n"
  File.write(File.join(bin_dir, "dnf"), failing)
  File.write(File.join(bin_dir, "yum"), failing)
  File.write(File.join(bin_dir, "rpm"), "#!/bin/sh\nexit 1\n")
  {"dnf", "yum", "rpm"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  File.write(File.join(lib_dir, "dnf", "__init__.py"), <<-'PY')
    import os
    import sys
    import types

    LOG = os.environ["KRIKRI_PY3161_LOG"]


    def _log(line):
        with open(LOG, "a") as handle:
            handle.write(line + "\n")


    class _Substitutions(dict):
        def update_from_etc(self, root):
            pass


    class _Conf:
        def __init__(self):
            self.exclude = []
            self.disable_excludes = []
            self.substitutions = _Substitutions()
            self.strict = 1
            self.best = True
            self.install_weak_deps = True
            self.clean_requirements_on_remove = False

        def read(self):
            pass

        def prepend_installroot(self, opt):
            pass


    class _Query:
        def installed(self):
            return self

        def filter(self, **kwargs):
            return self

        def __bool__(self):
            return False

        def __len__(self):
            return 0

        def __getitem__(self, index):
            raise IndexError


    class _Sack:
        def query(self):
            return _Query()


    class _Package:
        def __init__(self, text):
            self._text = text

        def __str__(self):
            return self._text

        @property
        def name(self):
            return "gcc"

        @property
        def arch(self):
            return "x86_64"


    class _Transaction:
        def __init__(self):
            self.install_set = [_Package("gcc-11.5.0-17.el9_9.x86_64")]
            self.remove_set = []


    class _Repos:
        def get_matching(self, pattern):
            return []


    class _Base:
        def __init__(self):
            self.conf = _Conf()
            self.repos = _Repos()
            self.sack = _Sack()
            self.transaction = _Transaction()

        def setup_loggers(self):
            pass

        def init_plugins(self, *args):
            pass

        def pre_configure_plugins(self):
            pass

        def read_all_repos(self):
            pass

        def configure_plugins(self):
            pass

        def update_cache(self):
            _log("update_cache")

        def fill_sack(self, **kwargs):
            _log("fill_sack")

        def read_comps(self):
            pass

        def install(self, spec, strict=None):
            _log("install:" + str(spec))

        def upgrade(self, spec, strict=None):
            pass

        def upgrade_all(self):
            pass

        def remove(self, spec):
            pass

        def autoremove(self):
            pass

        def add_remote_rpms(self, filenames):
            return []

        def resolve(self, allow_erasing=False):
            _log("resolve")
            return True


    class _Subject:
        def __init__(self, spec):
            self.spec = spec

        def get_best_query(self, sack=None):
            return _Query()

        def get_best_solution(self, sack=None):
            return {"query": _Query(), "nevra": None}


    def _is_glob_pattern(spec):
        return any(ch in spec for ch in "*?[")


    const_mod = types.ModuleType("dnf.const")
    const_mod.GROUP_PACKAGE_TYPES = []

    exceptions_mod = types.ModuleType("dnf.exceptions")


    class _MarkingError(Exception):
        pass


    class _DepsolveError(Exception):
        pass


    class _Error(Exception):
        pass


    class _CompsError(Exception):
        pass


    class _PackagesNotInstalledError(Exception):
        pass


    exceptions_mod.MarkingError = _MarkingError
    exceptions_mod.DepsolveError = _DepsolveError
    exceptions_mod.Error = _Error
    exceptions_mod.CompsError = _CompsError
    exceptions_mod.PackagesNotInstalledError = _PackagesNotInstalledError

    package_mod = types.ModuleType("dnf.package")
    package_mod.Package = _Package

    subject_mod = types.ModuleType("dnf.subject")
    subject_mod.Subject = _Subject

    util_mod = types.ModuleType("dnf.util")
    util_mod.is_glob_pattern = _is_glob_pattern

    sys.modules["dnf.const"] = const_mod
    sys.modules["dnf.exceptions"] = exceptions_mod
    sys.modules["dnf.package"] = package_mod
    sys.modules["dnf.subject"] = subject_mod
    sys.modules["dnf.util"] = util_mod

    const = const_mod
    exceptions = exceptions_mod
    package = package_mod
    subject = subject_mod
    util = util_mod
    Base = _Base
    PY

  env = {
    "PATH"              => "#{bin_dir}:/usr/bin:/bin",
    "PYTHONPATH"        => lib_dir,
    "KRIKRI_PY3161_LOG" => log,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(root) if root
end

describe "dnf failed-install replay honours update_cache (issue 3161)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "carries the replay's resolved transaction when update_cache is set" do
    with_failing_dnf_shim_and_probe(MISSING_PKG_STDOUT, MISSING_PKG_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "[\"vim\", \"redhat-lsb-core\"]", "state" => "present",
         "update_cache" => "true", "use" => "dnf"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to install some of the specified packages")
      result["failures"].as_a.map(&.as_s).must_equal(["No package redhat-lsb-core available."])
      result["results"].as_a.map(&.as_s).must_equal(PROBE_RESULTS)
      result["rc"].as_i.must_equal(1)
    end
  end

  it "runs base.update_cache before fill_sack only when update_cache is set" do
    with_dnf3161_spy_probe do |env, log|
      result = PluginSpecHelper.run("dnf", {
        "name"         => "[\"gcc\", \"bison-devel\"]",
        "state"        => "present",
        "update_cache" => "true",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["results"].as_a.map(&.as_s).must_equal(["Installed: gcc-11.5.0-17.el9_9.x86_64"])
      lines = File.read(log).lines
      refresh = lines.index("update_cache") || -1
      fill = lines.index("fill_sack") || -1
      (refresh >= 0).must_equal(true)
      (refresh < fill).must_equal(true)

      File.write(log, "")
      PluginSpecHelper.run("dnf", {
        "name"         => "[\"gcc\", \"bison-devel\"]",
        "state"        => "present",
        "_environment" => env,
      })
      File.read(log).lines.includes?("update_cache").must_equal(false)
    end
  end
end
