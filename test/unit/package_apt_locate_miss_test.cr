require "../minitest_helper"
require "file_utils"
require "json"

# Issue #194: `package:` (apt backend) failed a nonexistent-package
# install with its raw shape - msg "Failed to install X: E: Unable to
# locate package X" plus a stderr key - while ansible-playbook resolves
# each requested name against the apt cache BEFORE running apt-get and
# fails the task with apt.py's own "No package matching 'X' is
# available" and no stderr key (live-verified against ansible-playbook
# 2.19.11). apt.cr already produced that wording via its own candidate
# resolution; package: only sees the miss through apt-get's stderr, so
# it maps the "E: Unable to locate package" shape onto apt.py's message.
#
# Issue #195 extends that to the other unresolvable-name shape: "E:
# Package 'X' has no installation candidate". ansible's apt.py resolves
# the name itself (cache[X] plus get_providing_packages with
# candidate_only=True) BEFORE apt-get runs, so it fails with its own "No
# package matching 'X' is available" whenever no provider has a
# candidate - the E: line already implies that (apt would otherwise
# have installed the provider), so apt-get's stdout provider listing
# is not a valid gate and the mapping ignores stdout entirely. The
# deliberate exception is a name with a dpkg status record that carries
# a Version but no repo candidate (a config-files "rc" remnant):
# python-apt's cache lookup succeeds there and real ansible says "no
# available installation candidate for X" instead, so the plugin guards
# the mapping with a dpkg-record-has-a-version check on the failure path
# - the test host has no dpkg record for the shimmed name, so the shim
# tests below exercise the mapping itself.
#
# The plugin binary is exercised for real against a shimmed apt-get on
# PATH (same pattern as dnf_install_failure_shape_test.cr's fake dnf),
# because the locate-miss detection lives inside the plugin file whose
# bottom-of-file entry point defeats a plain require.

APT_LOCATE_MISS_STDERR = "E: Unable to locate package krikri-no-such-pkg-194\n"
# A failure apt.py's candidate resolution can't produce (it only
# resolves names; repo-level breakage surfaces from apt-get itself).
APT_BROKEN_REPO_STDERR               = "E: The repository 'http://example.com/debian broken Release' does not have a Release file.\n"
APT_NO_CANDIDATE_STDERR              = "E: Package 'krikri-virtual-pkg-195' has no installation candidate\n"
APT_VIRTUAL_ALL_NOT_CANDIDATE_STDOUT = "Reading package lists...\nBuilding dependency tree...\nPackage krikri-virtual-pkg-195 is a virtual package provided by:\n  krikri-fake-provider-a 1.0-1 [Not candidate version]\n  krikri-fake-provider-b 2.0-1 [Not candidate version]\n\n0 upgraded, 0 newly installed\n"
APT_UNTAGGED_PROVIDER_STDOUT         = "Reading package lists...\nBuilding dependency tree...\nPackage krikri-virtual-pkg-195 is a virtual package provided by:\n  krikri-fake-provider-a 1.0-1\n  krikri-fake-provider-b 2.0-1 [Not candidate version]\n\n0 upgraded, 0 newly installed\n"
APT_NO_LISTING_STDOUT                = "Reading package lists...\nBuilding dependency tree...\n0 upgraded, 0 newly installed\n"
# Issue #647's shape: a stub name (no installation candidate) EARLIER in
# the list than a locate miss - ansible's apt.py resolves names in list
# order and fails on the stub first, so a whole-list per-kind check
# skipping past it reported the later locate miss instead.
APT_STUB_THEN_LOCATE_MISS_STDERR = "E: Package 'krikri-stub-pkg-647' has no installation candidate\nE: Unable to locate package krikri-no-such-pkg-647\n"

# Real ansible's apt.py install() rc!=0 failure msg quotes the EXACT
# command it built: seven flag slots with the empty ones keeping their
# separators (the seven-space run before "install"), each plain name
# carrying its resolved candidate pin.
APT_FAIL_INSTALL_CMD_TAIL = " -y -o \"Dpkg::Options::=--force-confdef\" -o \"Dpkg::Options::=--force-confold\" -o DPkg::Lock::Timeout=60       install "

# The same command line with apt.py's check_arg slot filled: --simulate
# sits BEFORE the operation, in the seventh slot, so the empty slots keep
# six separators.
APT_FAIL_SIMULATE_CMD_TAIL = " -y -o \"Dpkg::Options::=--force-confdef\" -o \"Dpkg::Options::=--force-confold\" -o DPkg::Lock::Timeout=60      --simulate install "

private def with_failing_apt_get_shim(stderr : String, stdout : String = "", dpkg_version : String? = nil, apt_cache_candidate : String? = nil, apt_cache_script : String? = nil, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-apt-get-fail")
  Dir.mkdir_p(shim_dir)
  # The stdout heredoc's terminator must sit on its own line: the <<- literals
  # above carry no trailing newline, so the newline before the terminator is
  # added here, or the stderr heredoc would be swallowed into stdout.
  script = "cat <<'KRIKRI_FAKE_APT_EOF'\n#{stdout}\nKRIKRI_FAKE_APT_EOF\ncat <<'KRIKRI_FAKE_APT_EOF' >&2\n#{stderr}KRIKRI_FAKE_APT_EOF\nexit 100\n"
  File.write("#{shim_dir}/apt-get", script)
  File.chmod("#{shim_dir}/apt-get", 0o755)
  # apt.py's trailing apt-mark manual (mark_installed) must succeed like
  # on a real root host - a real apt-mark fails on these fabricated
  # names and that fail_json would preempt the install-failure shape
  # under test (see apt_mark_manual_failure_test.cr).
  File.write("#{shim_dir}/apt-mark", "#!/bin/sh\nexit 0\n")
  File.chmod("#{shim_dir}/apt-mark", 0o755)
  if dpkg_version
    # Shims dpkg-query to print the given Version only for the plugin's
    # -f='${Version}' query (a versionless record prints nothing but
    # still exits 0, like dpkg's `unknown ok not-installed` state).
    dq_script = <<-SH
      #!/bin/sh
      if [ "$2" = '-f=${Version}' ]; then
        printf '%s' "#{dpkg_version}"
      fi
      SH
    File.write("#{shim_dir}/dpkg-query", dq_script)
    File.chmod("#{shim_dir}/dpkg-query", 0o755)
  end
  if apt_cache_candidate || apt_cache_script
    # Shims apt-cache policy with a resolvable candidate, so the
    # install-failure msg's package list carries the resolved candidate
    # pin apt.py puts on every plain name (`install 'pkg=1.2.3-1'`) -
    # the probe's marker/parse protocol is apt_candidates_batch's.
    # apt_cache_script replaces the whole shim instead, for probes that
    # must answer differently per name or cover showpkg too.
    ac_script = apt_cache_script || <<-SH
      #!/bin/sh
      printf '%s:\n  Installed: (none)\n  Candidate: #{apt_cache_candidate}\n' "$2"
      SH
    File.write("#{shim_dir}/apt-cache", ac_script)
    File.chmod("#{shim_dir}/apt-cache", 0o755)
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

describe "package:/apt locate-miss failure shape (issues 194 and 195)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports No package matching for a state: present name apt can't locate" do
    with_failing_apt_get_shim(APT_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-no-such-pkg-194' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports No package matching for a state: latest name apt can't locate" do
    with_failing_apt_get_shim(APT_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'krikri-no-such-pkg-194' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports the earlier stub name when a later name is a locate miss (present)" do
    with_failing_apt_get_shim(APT_STUB_THEN_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-stub-pkg-647,krikri-no-such-pkg-647", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-stub-pkg-647' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports the earlier stub name when a later name is a locate miss (latest)" do
    with_failing_apt_get_shim(APT_STUB_THEN_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-stub-pkg-647,krikri-no-such-pkg-647", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'krikri-stub-pkg-647' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "names the earlier stub under check mode, where apt's simulate output carries the E: lines on stdout" do
    with_failing_apt_get_shim(APT_STUB_THEN_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-stub-pkg-647,krikri-no-such-pkg-647", "state" => "present", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-stub-pkg-647' is available")
    end
  end

  it "keeps the check-mode No package matching failure to ansible's bare msg" do
    # Issue #1040 (benibr.firewall, check-mode "install iptables"): apt.py
    # fails a name its cache cannot resolve BEFORE any apt-get run, so its
    # fail_json(msg) carries no rc/stderr keys - ansible's check-mode
    # result is {"changed": false, "msg": ...} alone (live-verified), and
    # attaching the simulate run's rc/stderr diverged from it.
    with_failing_apt_get_shim(APT_LOCATE_MISS_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "present", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-no-such-pkg-194' is available")
      result.as_h.has_key?("rc").must_equal(false)
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports apt.py's install failure shape for non-locate-miss failures (present)" do
    # Issue #440 (buluma.jitsi): real ansible's package: delegates to the
    # apt module, whose install() rc!=0 exit is fail_json(msg="'%s'
    # failed: %s" % (cmd, err), stdout=out, stderr=err, rc=rc) plus the
    # cache keys and the controller's *_lines pairs - NOT this engine's
    # old own-wrapped "Failed to install X: <stderr>" wording with a bare
    # stderr key and no rc/stdout. The msg's command is apt.py's install()
    # format with the resolved candidate pinned onto the plain name.
    with_failing_apt_get_shim(APT_BROKEN_REPO_STDERR, "Reading package lists...\nBuilding dependency tree...", apt_cache_candidate: "1.2.3-1") do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_INSTALL_CMD_TAIL)}'krikri-no-such-pkg-194=1\.2\.3-1'' failed: #{Regex.escape(APT_BROKEN_REPO_STDERR)}\z/)
      result["stdout"].as_s.must_equal("Reading package lists...\nBuilding dependency tree...\n")
      result["stdout_lines"].as_a.must_equal(["Reading package lists...", "Building dependency tree..."])
      result["stderr"].as_s.must_equal(APT_BROKEN_REPO_STDERR)
      result["stderr_lines"].as_a.must_equal([APT_BROKEN_REPO_STDERR.chomp])
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
    end
  end

  it "reports apt.py's install failure shape for non-locate-miss failures (latest)" do
    # state: latest routes through the same install() in real apt.py, so
    # the failure shape (and its command text) is identical.
    with_failing_apt_get_shim(APT_BROKEN_REPO_STDERR, "", apt_cache_candidate: "1.2.3-1") do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_INSTALL_CMD_TAIL)}'krikri-no-such-pkg-194=1\.2\.3-1'' failed: #{Regex.escape(APT_BROKEN_REPO_STDERR)}\z/)
      result.as_h.has_key?("stdout_lines").must_equal(true)
      result.as_h.has_key?("stderr_lines").must_equal(true)
    end
  end

  it "reports No package matching for a virtual package whose providers all lack candidates (present)" do
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_VIRTUAL_ALL_NOT_CANDIDATE_STDOUT) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-195' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports No package matching for a virtual package whose providers all lack candidates (latest)" do
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_VIRTUAL_ALL_NOT_CANDIDATE_STDOUT) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-195' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports No package matching when the listing shows an untagged provider with no repo candidate" do
    # An untagged provider line is an installed provider with no repo
    # candidate - the old stdout-based gate wrongly fell through to the
    # raw result here, while real ansible maps the E: line.
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_UNTAGGED_PROVIDER_STDOUT) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-195' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports No package matching for a no-candidate failure without a provider listing" do
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_NO_LISTING_STDOUT) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-195' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports No package matching for a no-candidate name whose dpkg record has no version" do
    # A versionless dpkg record (`unknown ok not-installed`) still makes
    # python-apt's cache[X] raise KeyError, so ansible fails with its
    # own No package matching message despite the record existing.
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_NO_LISTING_STDOUT, "") do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-195' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports apt.py's install failure shape when the dpkg record carries a version (rc remnant)" do
    # A rc remnant (deinstall ok config-files) has a Version in dpkg, so
    # python-apt's cache lookup succeeds and ansible says something
    # else - the raw result stays (issue #440 gave it apt.py's own
    # install-failure shape).
    with_failing_apt_get_shim(APT_NO_CANDIDATE_STDERR, APT_NO_LISTING_STDOUT, "1.0-1", "1.2.3-1") do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-195", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_INSTALL_CMD_TAIL)}'krikri-virtual-pkg-195=1\.2\.3-1'' failed: #{Regex.escape(APT_NO_CANDIDATE_STDERR)}\z/)
      result.as_h.has_key?("stderr").must_equal(true)
    end
  end
end

# Issue #790 (jesperberth.el_httpd, `package: {name: httpd, state:
# latest}`): "E: Package 'httpd' has no installation candidate" used to
# map onto "No package matching 'httpd' is available" whenever no dpkg
# record carried a version, but apt-get emits that line for a purely
# virtual name with provider candidates too (it never auto-selects a
# provider), and real ansible's package_status passes such a name
# through (get_providing_packages non-empty -> version_installable=True)
# so the task fails with the raw rc-100 "'cmd' failed" shape.
APT_VIRTUAL_790_STDERR = "E: Package 'krikri-virtual-pkg-790' has no installation candidate\n"
APT_790_PROVIDER_NAME  = "krikri-fake-provider-790"

# Issue #790's apt-cache shim: `policy` answers "(none)" for the virtual
# name and a real candidate for the provider; `showpkg` lists the
# provider with the version that provides the name. `provider_candidate`
# and `providing_version` are separate so the candidate_only semantics
# (providing version == candidate version) can be tested with a stale
# provide too.
private def apt_790_cache_script(provider_candidate : String, providing_version : String) : String
  <<-SH
    #!/bin/sh
    if [ "$1" = "showpkg" ]; then
      printf 'Package: krikri-virtual-pkg-790\nVersions: \n\nReverse Provides: \n#{APT_790_PROVIDER_NAME}:amd64 #{providing_version} (= )\n'
    else
      case "$2" in
        krikri-virtual-pkg-790) printf '%s:\n  Installed: (none)\n  Candidate: (none)\n' "$2";;
        #{APT_790_PROVIDER_NAME}) printf '%s:\n  Installed: (none)\n  Candidate: #{provider_candidate}\n' "$2";;
      esac
    fi
    SH
end

describe "package:/apt provider-bearing virtual names keep apt-get's own failure (issue 790)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "keeps the raw rc-100 failure when a provider's providing version is its candidate (latest)" do
    with_failing_apt_get_shim(APT_VIRTUAL_790_STDERR, "", apt_cache_script: apt_790_cache_script("2.0-1", "2.0-1")) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-790", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(100)
      # The virtual name stays BARE in the msg's package list - apt.py's
      # version_installable=True path never pins a resolved candidate.
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_INSTALL_CMD_TAIL)}'krikri-virtual-pkg-790'' failed: #{Regex.escape(APT_VIRTUAL_790_STDERR)}\z/)
      result["stderr"].as_s.must_equal(APT_VIRTUAL_790_STDERR)
      result["stderr_lines"].as_a.must_equal([APT_VIRTUAL_790_STDERR.chomp])
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
    end
  end

  it "keeps the raw rc-100 failure for state: present too" do
    with_failing_apt_get_shim(APT_VIRTUAL_790_STDERR, "", apt_cache_script: apt_790_cache_script("2.0-1", "2.0-1")) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-790", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_INSTALL_CMD_TAIL)}'krikri-virtual-pkg-790'' failed: #{Regex.escape(APT_VIRTUAL_790_STDERR)}\z/)
      result.as_h.has_key?("stderr").must_equal(true)
    end
  end

  it "still maps the E: line when the only provider's providing version is not its candidate" do
    # python-apt's candidate_only check compares the PROVIDING version
    # with the provider's candidate version - a provider whose candidate
    # dropped the Provides no longer satisfies the name.
    with_failing_apt_get_shim(APT_VIRTUAL_790_STDERR, "", apt_cache_script: apt_790_cache_script("3.0-1", "2.0-1")) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-790", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'krikri-virtual-pkg-790' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  # Issue #2289 (ryandaniels.connectivity_test, ubuntu, round
  # round29938538): the same provider-bearing virtual name UNDER --check.
  # apt.py runs its cache resolution before any apt-get command in check
  # mode too, resolves the name through its providers and lets apt-get
  # --simulate report the failure - so the check-mode result is the raw
  # rc-100 shape with the command that ran, not a "No package matching"
  # guess. The check-mode branch used to claim the mapping for any
  # simulate failure no requested name matched, dropping apt-get's
  # stdout/stderr/rc.
  it "keeps the raw check-mode --simulate failure for a provider-bearing virtual name (present)" do
    with_failing_apt_get_shim(APT_VIRTUAL_790_STDERR, "", apt_cache_script: apt_790_cache_script("2.0-1", "2.0-1")) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-790", "state" => "present", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(100)
      # apt.py's check_arg slot carries --simulate, and the empty
      # fixed/only_upgrade/force/autoremove/no-remove slots keep their
      # separators - six spaces after the lock timeout.
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_SIMULATE_CMD_TAIL)}'krikri-virtual-pkg-790'' failed: #{Regex.escape(APT_VIRTUAL_790_STDERR)}\z/)
      result["stderr"].as_s.must_equal(APT_VIRTUAL_790_STDERR)
      result["stderr_lines"].as_a.must_equal([APT_VIRTUAL_790_STDERR.chomp])
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
    end
  end

  it "keeps the raw check-mode --simulate failure for a provider-bearing virtual name (latest)" do
    # state: latest routes through the same install() in real apt.py, and
    # its check-mode run must fail the task rather than fall through to
    # the changed/already-at-latest verdict.
    with_failing_apt_get_shim(APT_VIRTUAL_790_STDERR, "", apt_cache_script: apt_790_cache_script("2.0-1", "2.0-1")) do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-virtual-pkg-790", "state" => "latest", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_SIMULATE_CMD_TAIL)}'krikri-virtual-pkg-790'' failed: #{Regex.escape(APT_VIRTUAL_790_STDERR)}\z/)
    end
  end

  it "reports install()'s failure shape in check mode for an apt-get failure apt.py's resolution cannot explain" do
    # A repo-level failure (a name that DOES resolve, apt-get breaking for
    # its own reasons) is install()'s rc-100 result in check mode as well;
    # claiming "No package matching" for it invented a resolution failure
    # real ansible never reported (issue #2289).
    with_failing_apt_get_shim(APT_BROKEN_REPO_STDERR, "Reading package lists...\nBuilding dependency tree...", apt_cache_candidate: "1.2.3-1") do
      result = PluginSpecHelper.run("package",
        {"name" => "krikri-no-such-pkg-194", "state" => "present", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["rc"].as_i.must_equal(100)
      result["msg"].as_s.must_match(/\A'[^']*apt-get#{Regex.escape(APT_FAIL_SIMULATE_CMD_TAIL)}'krikri-no-such-pkg-194=1\.2\.3-1'' failed: #{Regex.escape(APT_BROKEN_REPO_STDERR)}\z/)
      result["stdout"].as_s.must_equal("Reading package lists...\nBuilding dependency tree...\n")
      result["stderr"].as_s.must_equal(APT_BROKEN_REPO_STDERR)
    end
  end
end

# Issue #288: apt-get consumes a trailing '+' as its install modifier
# (`apt-get install foo+` forces installing foo), so a '+'-suffixed
# requested name fails on stderr as the name with exactly one '+'
# stripped - `gcc-c++` fails as "E: Unable to locate package gcc-c+" -
# while ansible's apt.py resolves the literal `gcc-c++` against the
# cache in list order and fails that name. Missing-list matching must
# therefore accept the one-'+'-shorter token AND still return the FULL
# requested name, or the first-unresolvable walk skips gcc-c++ and
# reports a later list member (bison-devel) instead.
APT_PLUS_MODIFIER_STDERR = "E: Unable to locate package gcc-c+\n" \
                           "E: Couldn't find any package by glob 'gcc-c+'\n" \
                           "E: Couldn't find any package by regex 'gcc-c+'\n" \
                           "E: Unable to locate package bison-devel\n"

describe "package:/apt plus-modifier name mapping (issue 288)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "reports the full plus-suffixed name instead of the stripped token or a later list name" do
    with_failing_apt_get_shim(APT_PLUS_MODIFIER_STDERR) do
      # A literal YAML list (`name: [gcc-c++, bison-devel]`) reaches the
      # plugin comma-joined (see package.cr's comma-split branch), so the
      # walk sees the same two-name list ansibleparsers hand apt.py.
      result = PluginSpecHelper.run("package",
        {"name" => "gcc-c++,bison-devel", "state" => "present", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching 'gcc-c++' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "reports the full plus-suffixed name for state: latest" do
    with_failing_apt_get_shim(APT_PLUS_MODIFIER_STDERR) do
      result = PluginSpecHelper.run("package",
        {"name" => "gcc-c++", "state" => "latest", "use" => "apt"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'gcc-c++' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end
end

# Issue #1238 (`package: {name: 1}`, check mode): apt's boolean options
# take an immediately following boolean-looking token as their value, so
# `apt-get install --simulate 1` parses "1" as simulate=true, installs
# nothing and exits 0 - this backend reported changed where ansible's
# apt.py fails the task while resolving the name against the apt cache
# ("No package matching '1' is available"). Real apt.py places its
# check_arg BEFORE the operation (`apt-get ... --simulate install
# <pkgs>`), so the shim reproduces apt's own parse: a boolean token
# right after --simulate means an empty package list and exit 0, any
# other first package name is the unresolvable one.
private def with_simulate_value_apt_get_shim(&)
  shim_dir = PluginSpecHelper.tmp_path("fake-apt-get-simulate-value")
  Dir.mkdir_p(shim_dir)
  File.write("#{shim_dir}/apt-get", <<-SH)
    #!/bin/sh
    prev=
    for arg in "$@"; do
      if [ "$prev" = "--simulate" ]; then
        case "$arg" in
          0|1|true|false|yes|no|on|off) exit 0 ;;
        esac
      fi
      prev="$arg"
    done
    echo "E: Unable to locate package 1" >&2
    exit 100
    SH
  File.chmod("#{shim_dir}/apt-get", 0o755)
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

describe "package:/apt check-mode simulate flag ordering (issue 1238)" do
  exclusive! # PATH is process-wide: a serial! window leaked it to concurrent tests' children

  it "fails a boolean-looking name instead of reporting a simulated change (present)" do
    with_simulate_value_apt_get_shim do
      result = PluginSpecHelper.run("package",
        {"name" => "1", "state" => "present", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching '1' is available")
      result.as_h.has_key?("stderr").must_equal(false)
    end
  end

  it "fails a boolean-looking name instead of reporting already-at-latest (latest)" do
    with_simulate_value_apt_get_shim do
      result = PluginSpecHelper.run("package",
        {"name" => "1", "state" => "latest", "use" => "apt", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("No package matching '1' is available")
    end
  end
end
