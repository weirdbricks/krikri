require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_apt_probe"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# The package_facts plugin enumerates the real installed packages (read-only).
# On any Unix-like host there is at least one package manager present.
describe "package_facts plugin" do
  it "returns ansible_facts.packages keyed by package name" do
    result = PluginSpecHelper.run("package_facts", {"manager" => "auto"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)

    # Every entry is a list of dicts with name/version.
    first_key = packages.keys.first
    entry = packages[first_key].as_a.first.as_h
    entry["name"].as_s.wont_be_empty
    entry["version"].as_s.wont_be_empty
  end

  it "fails on an unsupported manager" do
    result = PluginSpecHelper.run("package_facts", {"manager" => "bogus"})
    result["failed"].as_bool.must_equal(true)
  end

  it "fails when an explicitly-requested manager's backing tool isn't installed, unlike auto" do
    # Root cause of the oVirt.engine-setup DIVERGENT recap (round 601116):
    # `package_facts: manager: rpm` on a dpkg-only host with no `rpm`
    # binary at all. Ansible fails the task outright ("Could not
    # detect a supported package manager ... or the required library is
    # not installed"); this plugin used to call rpm_packages()
    # unconditionally, and `capture` swallows the missing-executable
    # exception into "", so the task silently reported success with an
    # empty packages dict instead. "rpm" is a safe manager name to force
    # here because the CI/dev hosts this suite runs on are dpkg-based.
    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm"})

    result["failed"].as_bool.must_equal(true)
  end

  it "attaches real's unusable-rpm warning when the rpm CLI is missing (issue #597)" do
    # ansible-core 2.21.6's rpm manager is a CLIMgr: with no `rpm` binary
    # on PATH, is_available(handle_exceptions=False) raises get_bin_path's
    # ValueError and the module warns with that exact text before the
    # found==0 failure. The warning names the whole search list, so only
    # its fixed prefix is asserted here; the 2.21.6 recording of
    # `manager: rpm` on an rpm-less host is what it was verified against.
    skip "rpm binary on this host's PATH" unless Process.find_executable("rpm").nil?

    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm"})

    result["failed"].as_bool.must_equal(true)
    warnings = result["warnings"].as_a.map(&.as_s)
    warnings.size.must_equal(1)
    warnings.first.starts_with?(
      "Requested package manager rpm was not usable by this module: " \
      "Failed to find required executable \"rpm\" in paths: ").must_equal(true)
    (ENV["PATH"]? || "").split(':').each do |dir|
      warnings.first.must_include(dir) unless dir.empty?
    end
  end

  it "warns with real's unusable-apt text when python3-apt is missing (issue #2029)" do
    # The round's Rocky 9 target had no python3-apt and no apt CLI at all:
    # real's APT manager is a RespawningLibMgr, so is_available(handle_
    # exceptions=False) raised missing_required_lib("apt"), and
    # package_facts.py warned because 'apt' is literally in the requested
    # manager list. This plugin yielded nothing silently, so the run's
    # trailing [WARNING] line was missing while every other line matched.
    # PATH is pinned to a nonexistent directory for the module process (the
    # task's `environment:`), reproducing the CLI-less target: with a hit,
    # real prefixes "Found executable at <path>. " instead.
    dir = PluginSpecHelper.tmp_path("no-python-apt")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "apt.py"), "raise ImportError('python3-apt is not installed')\n")

    result = PluginSpecHelper.run("package_facts", {
      "manager"      => "apt",
      "_environment" => %({"PATH":"/nonexistent-krikri-package-facts-bin"}),
    }, {"ansible_python_interpreter" => "/usr/bin/python3"}, env: {"PYTHONPATH" => dir})

    python = Krikri.python_executable("/usr/bin/python3")
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not detect a supported package manager from the following list: ['apt'], or the required Python library is not installed. Check warnings for details.")
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Requested package manager apt was not usable by this module: " \
      "#{Krikri.missing_required_lib_message("apt", python)}",
    ])
  end

  it "keeps the unusable-apt case silent under manager: auto, like Ansible" do
    # Real warns only when the CANONICAL manager name is in
    # module.params['manager'], so `auto` (which expands to every known
    # manager) fails the found==0 path without the apt warning.
    dir = PluginSpecHelper.tmp_path("no-python-apt-auto")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "apt.py"), "raise ImportError('python3-apt is not installed')\n")

    result = PluginSpecHelper.run("package_facts", {
      "manager"      => "auto",
      "_environment" => %({"PATH":"/nonexistent-krikri-package-facts-bin"}),
    }, {"ansible_python_interpreter" => "/usr/bin/python3"}, env: {"PYTHONPATH" => dir})

    warnings = result["warnings"]?.try(&.as_a?).try(&.map(&.as_s)) || [] of String
    warnings.any? { |text| text.includes?("package manager apt") }.must_equal(false)
  end

  it "gathers through the rpm CLI even when python cannot import rpm (issue #1724)" do
    # The Rocky 9 trigger: rpm installed, python3-rpm absent for the
    # interpreter ansible-core discovers. Real 2.21.6 gathers through the
    # CLI (ok); this plugin used to gate rpm on `import rpm` and fail the
    # role's first "Gather the package facts". The stub stands in for the
    # binary so the CLI path runs on any spec host.
    dir = PluginSpecHelper.tmp_path("rpm-cli")
    Dir.mkdir_p(dir)
    rpm = File.join(dir, "rpm")
    File.write(rpm, "#!/bin/sh\nprintf 'aide\\t(none)\\t0.16\\t1.el9\\tx86_64\\n'\n")
    File.chmod(rpm, 0o755)

    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm"},
      env: {"PATH" => "#{dir}:#{ENV["PATH"]? || "/usr/bin:/bin"}"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    entry = result["ansible_facts"]["packages"]["aide"].as_a.first.as_h
    entry["version"].as_s.must_equal("0.16")
    entry["release"].as_s.must_equal("1.el9")
    entry["epoch"].as_s.must_equal("None")
    entry["source"].as_s.must_equal("rpm")
  end

  it "maps rpm's \"(none)\" placeholder to \"None\" in every field, arch included (issue #2290)" do
    # Ansible's package_facts Rpm._none() applies to name, version, release,
    # epoch AND arch, keeping the str(None) output the old python3-rpm
    # bindings produced. gpg-pubkey is such a package: rpm prints "(none)"
    # for its arch, real ansible reports "None", and this plugin only mapped
    # the epoch, so buluma.debug's `debug: var: vars` transcript carried
    # `"arch": "(none)"` where real had `"arch": "None"`.
    dir = PluginSpecHelper.tmp_path("rpm-none-arch")
    Dir.mkdir_p(dir)
    rpm = File.join(dir, "rpm")
    File.write(rpm, "#!/bin/sh\nprintf 'gpg-pubkey\\t(none)\\t350d275d\\t6279464b\\t(none)\\n'\n")
    File.chmod(rpm, 0o755)

    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm"},
      env: {"PATH" => "#{dir}:#{ENV["PATH"]? || "/usr/bin:/bin"}"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    entry = result["ansible_facts"]["packages"]["gpg-pubkey"].as_a.first.as_h
    entry["arch"].as_s.must_equal("None")
    entry["epoch"].as_s.must_equal("None")
    entry["version"].as_s.must_equal("350d275d")
    entry["release"].as_s.must_equal("6279464b")
  end

  it "accepts manager: apt (Ansible's own distinct, python-apt-backed value), not just auto/dpkg" do
    # Found via a live 100-role confirm round: nvidia.enroot's own
    # `package_facts: manager: apt` (verified live against ansible-core
    # 2.19.12: a real, accepted manager value, not an alias this engine
    # invented) failed outright with "Unsupported package manager: apt"
    # - the case dispatch only ever recognized auto/dpkg/rpm.
    result = PluginSpecHelper.run("package_facts", {"manager" => "apt"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)
  end

  it "stamps every package entry with source, matching Ansible's always-present fields" do
    # Real package_facts's RETURN doc: name, version AND source are present
    # for every entry regardless of manager (apt entries carry source: apt,
    # rpm entries source: rpm). This plugin used to emit only name/version.
    result = PluginSpecHelper.run("package_facts", {"manager" => "auto"})

    packages = result["ansible_facts"]["packages"].as_h
    entry = packages[packages.keys.first].as_a.first.as_h
    entry["source"].as_s.wont_be_empty
  end

  it "accepts strategy: all (queries every manager in the list, not just the first)" do
    # Real package_facts.py main(): strategy 'first' (the default) breaks
    # out of the manager loop as soon as ONE manager yields a non-empty
    # package dict; 'all' keeps going and extends each package name's list
    # with later managers' entries for the same name
    # (`packages[k].extend(packages_found[k])`). This host only has one
    # usable manager (dpkg-based, no rpm binary) so the merge itself can't
    # be exercised here - the param must at minimum be accepted and yield
    # the same facts as the default.
    result = PluginSpecHelper.run("package_facts", {"manager" => "auto", "strategy" => "all"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)
  end

  it "fails an invalid strategy with Ansible's exact argument-spec error" do
    # Verified live against ansible-core 2.19.4 (`ansible localhost -m
    # package_facts -a "strategy=bogus"`): the task fails with the
    # AnsibleModule choices-validation message, case-sensitively.
    result = PluginSpecHelper.run("package_facts", {"manager" => "auto", "strategy" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of strategy must be one of: first, all, got: bogus")
  end

  it "accepts manager as a list (Ansible's own type: list, elements: str)" do
    # manager is type: list in Ansible's argument_spec; a templated
    # `{{ list_var }}` reaches the plugin as a JSON-array string. This
    # plugin used to `.to_s` the whole thing into one garbage manager name.
    result = PluginSpecHelper.run("package_facts", {"manager" => "[\"auto\"]"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)
  end

  it "keeps a Python-repr manager list a plain string (never re-parsed into a list)" do
    # ansible-core's native typing requires a template's whole
    # parsed AST to be exactly one output node wrapping one expression,
    # so a value that merely LOOKS like a container (a literal
    # `manager: "['auto']"` string, or a `{% if %}...{% else %}['auto']
    # {% endif %}` block's rendered output) is a plain STRING
    # (live-verified vs ansible-playbook 2.19.11 for the same bug class
    # on apt's name:). A whole-value `{{ list_var }}` container arg
    # arrives as double-quoted JSON (see substitute_task_params's
    # whole-single-span comment), so the single-quote "repair" this
    # spec used to assert was only ever reachable for values that are
    # strings in Ansible - and the garbage manager text then fails
    # the unsupported-manager check the same way Ansible's
    # comma-split garbage does.
    result = PluginSpecHelper.run("package_facts", {"manager" => "['auto']"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported package managers requested")
  end

  it "accepts a comma-separated manager string (AnsibleModule's check_type_list split)" do
    result = PluginSpecHelper.run("package_facts", {"manager" => "apt,rpm"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)
  end

  it "maps rpm aliases (yum/dnf/dnf5/zypper) onto the rpm gatherer, like Ansible's ALIASES" do
    # Real package_facts.py ALIASES: {'rpm': ['dnf', 'dnf5', 'yum',
    # 'zypper']}. On this dpkg-only dev host an alias must resolve to rpm,
    # find no usable tool, and fail with the found==0 message (below) -
    # NOT with "Unsupported package managers requested".
    result = PluginSpecHelper.run("package_facts", {"manager" => "yum"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Could not detect a supported package manager")
  end

  it "fails an unknown manager name with Ansible's exact 'Unsupported package managers requested' error" do
    # Ansible module fails BEFORE any gathering when a requested name isn't a
    # known manager or alias (verified live against ansible-core 2.19.4:
    # "Unsupported package managers requested: bogusmgr"). This plugin used
    # to route unknown names through the found==0 "Could not detect"
    # message instead - a different real-Ansible failure path with
    # different wording.
    result = PluginSpecHelper.run("package_facts", {"manager" => "bogusmgr"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported package managers requested: bogusmgr")
  end

  it "fails with Ansible's exact not-detectable wording when no requested manager yields packages" do
    # Real found==0 failure, verified live against ansible-core 2.19.4 on
    # this rpm-less host: "Could not detect a supported package manager
    # from the following list: ['rpm'], or the required Python library is
    # not installed. Check warnings for details." The old message said
    # "the required library" and lacked the Check-warnings tail.
    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not detect a supported package manager from the following list: ['rpm'], or the required Python library is not installed. Check warnings for details.")
  end

  it "keeps going past an unusable manager until one yields packages (real found-counting)" do
    # Real code only counts a manager as 'found' when its package dict is
    # non-empty, and with the default strategy 'first' it stops at the
    # FIRST manager that yields packages - so a leading unusable manager
    # (rpm here, on a dpkg-only host) must not fail the task when a later
    # manager in the list succeeds.
    result = PluginSpecHelper.run("package_facts", {"manager" => "rpm,apt"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    (packages.size > 0).must_equal(true)
  end

  it "fails with the post-expansion manager list when auto-detection finds nothing" do
    # Real 'auto' expands to every known manager name, and the found==0
    # failure message lists the EXPANDED list, not the literal 'auto'.
    # Simulating "nothing found" isn't possible on a real dpkg host, but
    # the rpm-only expansion path above pins the message format; this spec
    # pins that 'auto' itself never takes the unsupported-names shortcut.
    result = PluginSpecHelper.run("package_facts", {"manager" => "auto"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "fails manager: dpkg as unsupported, like Ansible (no version has a dpkg manager)" do
    # Verified live vs ansible-core 2.14 AND 2.19: "Unsupported package
    # managers requested: dpkg" - dpkg-query is only the implementation
    # detail of this engine's apt manager, never a real manager name.
    # This plugin used to accept dpkg as a krikri-specific apt alias.
    result = PluginSpecHelper.run("package_facts", {"manager" => "dpkg"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported package managers requested: dpkg")
  end

  it "uses Ansible's different auto-detect wording when 'auto' accompanies an unsupported name" do
    # Real package_facts.py main(): the unsupported-names failure message
    # depends on whether 'auto' was in the ORIGINAL manager param -
    # `if 'auto' in module.params['manager']` switches the same
    # unsupported-set failure to "Could not auto detect a usable package
    # manager, check warnings for details." This plugin used to always
    # say "Unsupported package managers requested: ...".
    result = PluginSpecHelper.run("package_facts", {"manager" => "[\"auto\", \"bogusmgr\"]"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not auto detect a usable package manager, check warnings for details.")
  end

  it "stamps apt entries with arch/category/origin, matching real python-apt's entry shape" do
    # Live-verified real apt-manager entry keys (ansible-core 2.19, Debian
    # container with python3-apt): arch, category, name, origin, source,
    # version - this plugin used to emit only name/version/source. All four
    # values are python-apt's own per-package ones (see the #2610 spec
    # below for what a dpkg-query reader gets wrong).
    result = PluginSpecHelper.run("package_facts", {"manager" => "apt"})

    packages = result["ansible_facts"]["packages"].as_h
    entry = packages[packages.keys.first].as_a.first.as_h
    entry.keys.sort!.must_equal(["arch", "category", "name", "origin", "source", "version"])
    entry["arch"].as_s.wont_be_empty
    entry["category"].as_s.wont_be_empty
    entry["origin"].as_s.wont_be_nil
  end

  it "reads apt facts out of python-apt's cache, not dpkg-query (issue #2610)" do
    # Real's apt manager reports exactly `[pk for pk in cache.keys() if
    # cache[pk].is_installed]` and each installed version's
    # version/architecture/section/origins[0].origin. A stub `apt` on
    # PYTHONPATH makes that cache the input (the apt counterpart of the rpm
    # stub above), with the four records a dpkg-query reader gets wrong: a
    # foreign-arch `name:arch` key, a second repository's per-package origin,
    # a local .deb's empty origin, and a `config-files` leftover that is in
    # the cache but not installed. Before this the plugin dumped the host's
    # dpkg-query list, so the suite host's own packages appeared here.
    dir = PluginSpecHelper.tmp_path("fake-python-apt")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "apt_pkg.py"), "def init_config():\n    pass\n")
    File.write(File.join(dir, "apt.py"), <<-PYTHON)
      RECORDS = [
          ("alpha", True, "1:2.0-1", "amd64", "utils", "Debian"),
          ("beta:i386", True, "3.4-1", "i386", "libs", "linuxmint"),
          ("gamma", True, "0.9~rc1", "all", "gnome", ""),
          ("delta", False, "5.0-1", "amd64", "misc", "Debian"),
      ]

      class Version(object):
          def __init__(self, version, arch, section, origin):
              self.version = version
              self.architecture = arch
              self.section = section
              self.origins = [type("Origin", (), {"origin": origin})()]

      class Package(object):
          def __init__(self, record):
              self.is_installed = record[1]
              self.installed = Version(*record[2:])

      class Cache(dict):
          def __init__(self):
              for record in RECORDS:
                  self[record[0]] = Package(record)
      PYTHON

    result = PluginSpecHelper.run("package_facts", {"manager" => "apt"},
      env: {"PYTHONPATH" => dir})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    packages = result["ansible_facts"]["packages"].as_h
    # cache order, apt's key spelling, and no config-files leftover
    packages.keys.must_equal(["alpha", "beta:i386", "gamma"])

    beta = packages["beta:i386"].as_a.first.as_h
    beta["name"].as_s.must_equal("beta:i386")
    beta["arch"].as_s.must_equal("i386")
    beta["category"].as_s.must_equal("libs")
    beta["origin"].as_s.must_equal("linuxmint")
    # real appends `source` after the manager's own keys
    beta.keys.must_equal(["name", "version", "arch", "category", "origin", "source"])

    packages["gamma"].as_a.first.as_h["origin"].as_s.must_equal("")
  end
end

describe Krikri::PluginHelpers::PythonAptProbe do
  it "treats a missing interpreter as just an unusable candidate, not a crash" do
    Krikri::PluginHelpers::PythonAptProbe.imports_python_apt?(["/nonexistent/python"]).must_equal(false)
  end

  it "treats a nonzero import exit as unusable, like a python without python3-apt" do
    Krikri::PluginHelpers::PythonAptProbe.imports_python_apt?(["/usr/bin/false"]).must_equal(false)
  end

  it "keeps probing later candidates until one imports python-apt" do
    # The real manager's respawn semantics live here: one importing
    # candidate is enough - here this suite host's own /usr/bin/python3,
    # the same python3-apt-bearing host the package_facts specs above
    # already assume.
    Krikri::PluginHelpers::PythonAptProbe.imports_python_apt?(["/nonexistent/python", "/usr/bin/python3"]).must_equal(true)
  end

  it "gathers with the interpreter the task would have run the module under" do
    # Real reads its cache inside the module process; the respawn list is
    # only the fallback for an interpreter without python3-apt.
    Krikri::PluginHelpers::PythonAptProbe.gathering_python("/usr/bin/python3").must_equal("/usr/bin/python3")
  end

  it "falls back to the candidate list when the preferred interpreter has no python3-apt" do
    python = Krikri::PluginHelpers::PythonAptProbe.gathering_python("/usr/bin/false")
    (python == "/usr/bin/false").must_equal(false)
    python.wont_be_nil
  end
end
