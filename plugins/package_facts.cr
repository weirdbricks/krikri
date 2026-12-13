#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/python_apt_probe"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # PackageFacts Plugin - populate the ansible_facts.packages dict with the
  # installed packages, matching ansible.builtin.package_facts (manager:
  # auto). The fact shape follows Ansible: a dict keyed by package name
  # with each value a list of one-or-more dicts describing an installed
  # version, e.g. {
  #   "libpam-modules" => [{"name" => "libpam-modules", "version" => "1.4.0-19"}]
  # }.
  #
  # manager: auto resolves to apt on Debian/Ubuntu (the facts are read
  # from python-apt's cache, the same library the module uses); rpm is used
  # on EL/RedHat-family hosts. Read-only, so it's safe under --check.
  #
  # Param coverage matches Ansible's argument_spec:
  #   manager:  type list (default ['auto']), lowercased, with Ansible's
  #             ALIASES (dnf/dnf5/yum/zypper -> rpm; added in ansible-core
  #             2.18). There is deliberately NO "dpkg" manager:
  #             Ansible - every version - fails "Unsupported package
  #             managers requested: dpkg" (dpkg-query is this engine's
  #             implementation detail of the apt manager, not a real
  #             manager name).
  #             'auto' expands to Ansible's full PKG_MANAGER_NAMES (only apt
  #             and rpm are gatherable here), keeping user order (real
  #             appends the full sorted name list and drops 'auto' - same
  #             shape, restricted to managers this engine can actually
  #             query).
  #   strategy: 'first' (default) stops at the first manager that yielded a
  #             NON-EMPTY package list; 'all' queries every manager in the
  #             list. When several managers report the SAME package name,
  #             Ansible (package_facts.py main(), the
  #             `packages[k].extend(packages_found[k])` branch) appends the
  #             later manager's entries onto the existing name's list - the
  #             package appears once in the dict, with entries from every
  #             manager that reported it, not under a separate key and not
  #             overwritten. strategy 'first' therefore never shows a
  #             cross-manager collision; 'all' does. This plugin mirrors
  #             that extend-per-name merge exactly.
  #
  # Failure paths also match Ansible's wording (verified live against
  # ansible-core 2.19.4):
  #   - an unknown manager name fails immediately with "Unsupported package
  #     managers requested: <names>" (real code's unsupported-set check,
  #     before any gathering) - or, when the request also contained 'auto',
  #     with Ansible's different "Could not auto detect a usable package
  #     manager, check warnings for details." wording for the same
  #     unsupported-name condition;
  #   - known-but-unusable managers just gather nothing (real code's warn
  #     + keep-going path), and only if NO manager yielded packages does
  #     the task fail with "Could not detect a supported package manager
  #     from the following list: [...], or the required Python library is
  #     not installed. Check warnings for details." The apt manager is
  #     unusable whenever no system python can import python3-apt - real
  #     respawns into /usr/bin/python3 to find it, and when nothing can,
  #     the apt manager gathers nothing (issue #276, robertdebock.debug)
  #     and warns with its missing-library text whenever `apt` itself was
  #     requested (issue #2029, ANXS.postgresql).
  class PackageFactsPlugin < BasePlugin
    # krikri's gatherable set, in Ansible's sorted-name order (apt
    # before rpm) so 'auto' expansion order matches the Ansible module's
    # iteration order.
    AUTO_DETECT_MANAGERS = ["apt", "rpm"]

    # Ansible's full auto-detection name set (package_facts.py's
    # PKG_MANAGER_NAMES): the sorted get_all_pkg_managers class names
    # (apk, apt, pacman, pkg, pkg_info, portage, rpm) with ALIASES
    # appended in ALIASES-dict order (rpm's dnf/dnf5/yum/zypper, pkg's
    # pkg5/pkgng, pkg_info's openbsd_pkg). Querying still iterates this
    # engine's gatherable pair (AUTO_DETECT_MANAGERS), but the found==0
    # failure message prints the FULL set: real builds its message from
    # its own PKG_MANAGER_NAMES, and on a python3-apt-less host real
    # listed all 14 names where the gatherable pair would have shown
    # ['apt', 'rpm'] (issue #276, robertdebock.debug).
    ANSIBLE_PKG_MANAGER_NAMES = ["apk", "apt", "pacman", "pkg", "pkg_info", "portage",
                                 "rpm", "dnf", "dnf5", "yum", "zypper", "pkg5", "pkgng", "openbsd_pkg"]

    # package_facts.py's APT.CLI_BINARIES, in real's probe order. Each one
    # is a package-manager install hint to the RespawningLibMgr
    # availability check, so its presence changes the unusable message
    # (see apt_unavailable_message).
    APT_CLI_BINARIES = ["apt", "apt-get", "aptitude"]

    # Canonical names this engine can gather + Ansible's ALIASES
    # (package_facts.py, added in ansible-core 2.18). No "dpkg":
    # Ansible has no dpkg manager and fails it as unsupported (verified
    # live vs ansible-core 2.14 AND 2.19), and dpkg-query is only this
    # engine's implementation detail of the apt manager.
    CANONICAL_MANAGERS = {
      "apt"    => "apt",
      "rpm"    => "rpm",
      "dnf"    => "rpm",
      "dnf5"   => "rpm",
      "yum"    => "rpm",
      "zypper" => "rpm",
    }

    def execute : PluginResult
      strategy = (@params["strategy"]? || "first").to_s
      unless ["first", "all"].includes?(strategy)
        # AnsibleModule argument_spec choices error, verified live:
        # `value of strategy must be one of: first, all, got: bogus`.
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "value of strategy must be one of: first, all, got: #{strategy}"
        )
      end

      requested = parse_manager_list((@params["manager"]? || "auto").to_s).map(&.downcase)

      bad = requested.reject { |mgr_name| CANONICAL_MANAGERS.has_key?(mgr_name) || mgr_name == "auto" }
      unless bad.empty?
        # Ansible module fails BEFORE gathering anything, and the message
        # differs depending on whether 'auto' was among the requested
        # names (real code's `if 'auto' in module.params['manager']`
        # branch, verified live): with 'auto' present it's
        # "Could not auto detect a usable package manager, check warnings
        # for details.", without it "Unsupported package managers
        # requested: bogusmgr".
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: requested.includes?("auto") ? "Could not auto detect a usable package manager, check warnings for details." \
                                              : "Unsupported package managers requested: #{bad.join(", ")}"
        )
      end

      # 'auto' expands in place: real code appends every known manager name
      # after the user's entries then removes 'auto', preserving user order.
      # Querying runs this engine's gatherable pair (real's other names
      # aren't implemented here at all); the failure message instead keeps
      # real's own expansion, built below into failure_managers.
      managers = requested.dup
      if requested.includes?("auto")
        managers.concat(AUTO_DETECT_MANAGERS)
        managers.delete("auto")
      end

      # Real's found==0 failure prints its own post-expansion list: the
      # user's names plus the FULL PKG_MANAGER_NAMES set (aliases
      # included), with the first 'auto' removed, so plain 'auto' prints
      # all 14 names (and 'rpm,auto' would print 'rpm' twice). Limiting
      # the message to this engine's gatherable pair diverged on the
      # python3-apt-less robertdebock.debug host (issue #276): real said
      # ['apk', 'apt', ..., 'openbsd_pkg'] on the identical failure.
      failure_managers = managers
      if requested.includes?("auto")
        failure_managers = requested.dup.concat(ANSIBLE_PKG_MANAGER_NAMES)
        if first_auto = failure_managers.index("auto")
          failure_managers.delete_at(first_auto)
        end
      end

      packages = Hash(String, JSON::Any).new
      found = 0
      seen = Set(String).new
      # Real's unusable-manager warning text, collected and attached to
      # whichever result shape the run ends in (success or the found==0
      # failure) - same key real's module.warn feeds its result with.
      warnings = [] of String
      managers.each do |mgr|
        break if strategy == "first" && found > 0

        canonical = CANONICAL_MANAGERS[mgr]? || mgr
        next if seen.includes?(canonical)
        seen << canonical

        # ansible-core 2.21.6's RPM manager is a CLIMgr: usable whenever
        # the `rpm` binary is on the target's PATH (get_bin_path), with
        # no python3-rpm requirement - that binding was the 2.9-era
        # LibMgr. A Rocky 9 target has the CLI but not python3-rpm for
        # the interpreter ansible-core discovers there, so requiring the
        # import skipped the only usable manager and failed "Gather the
        # package facts" where real gathered them (issue #1724,
        # anssi_bp28_intermediary).
        if canonical == "rpm" && !rpm_available?
          # is_available(handle_exceptions=False) lets get_bin_path's
          # ValueError out, and real only warns when the CANONICAL name
          # 'rpm' is literally in the requested list - so `auto` and an
          # alias like `dnf` fail silently while `manager: rpm` warns.
          if requested.includes?("rpm")
            warnings << "Requested package manager rpm was not usable by this module: #{missing_executable_message("rpm")}"
          end
          next
        end

        # Real's APT manager is a RespawningLibMgr too: when no candidate
        # python can import python3-apt, is_available(handle_exceptions=
        # false) raises its missing-library text, and main() turns that
        # into the same "Requested package manager ..." warning - again
        # only for the CANONICAL name in the requested list. This used to
        # be silent here, so a Rocky target failed the found==0 path with
        # the warning line missing entirely (issue #2029,
        # ANXS.postgresql's `package_facts: manager: apt`). The resolved
        # interpreter is the one the facts are then read with, so a target
        # with several pythons queries the same one real would have run
        # the module under.
        if canonical == "rpm"
          entries = rpm_packages
        else
          apt_python = PluginHelpers::PythonAptProbe.gathering_python(
            Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
          if apt_python.nil?
            if requested.includes?("apt")
              warnings << "Requested package manager apt was not usable by this module: #{apt_unavailable_message}"
            end
            next
          end
          entries = apt_packages(apt_python)
        end
        # Real code only counts a manager as 'found' when it yields a
        # non-empty dict; an unusable one just warns and keeps going.
        next if entries.empty?
        found += 1

        entries.each do |name, list|
          if existing = packages[name]?
            packages[name] = JSON::Any.new(existing.as_a + list.as_a)
          else
            packages[name] = list
          end
        end
      end

      return with_warnings(no_manager_result(failure_managers), warnings) if found == 0

      # Ansible 2.19.11 registered package_facts result (live-verified):
      # ansible_facts, failed, changed - the module's exit_json passes no
      # changed, so the task executor backfills the failed, changed tail;
      # the wire omits changed (omit_changed) to match. No msg: Ansible's
      # exit_json passes none either (an earlier krikri-only
      # "Gathered N package facts" msg key sat between ansible_facts and
      # failed - Ansible has no msg at all, live-verified via
      # `{{ r.keys() | list | to_json }}`).
      result = PluginResult.new(
        changed: false,
        failed: false,
        omit_changed: true,
        ansible_facts: JSON::Any.new({"packages" => JSON::Any.new(packages)}),
        key_order: ["ansible_facts"]
      )
      return with_warnings(result, warnings)
    end

    private def with_warnings(result : PluginResult, warnings : Array(String)) : PluginResult
      result.extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) }) unless warnings.empty?
      result
    end

    # Ansible's `manager` is a list; in YAML a scalar string is also
    # accepted (single element, or comma-separated - AnsibleModule's
    # check_type_list splits those). A templated expression that resolved
    # to a real list reaches the plugin as a JSON-array string (same
    # convention unarchive.cr's parse_list_param documents). ONLY valid
    # JSON - never a Python-repr repair pass: a value that merely LOOKS
    # like a container is a plain STRING in ansible-core
    # (live-verified vs ansible-playbook 2.19.11, see apt.cr's
    # parse_package_names); a `{% if %}`-rendered "list" is such a
    # string.
    private def parse_manager_list(raw : String) : Array(String)
      return ["auto"] if raw.empty?
      if raw.starts_with?('[')
        (Array(String).from_json(raw) rescue nil).try { |parsed| return parsed }
      end
      raw.split(",").map(&.strip).reject(&.empty?)
    end

    # Real's unusable-apt message, from APT.is_available(handle_exceptions=
    # false) on a host whose pythons cannot import python3-apt.
    # RespawningLibMgr probes the manager's CLI_BINARIES
    # (apt/apt-get/aptitude) through get_bin_path: whichever it finds is
    # named in "Found executable at <path>. " before the missing-library
    # text, because real still raises from inside that loop. With none of
    # them installed (the issue's Rocky target) the raise happens after
    # the loop and the text is bare.
    private def apt_unavailable_message : String
      # sys.executable of the interpreter the module would have run under,
      # as missing_required_lib reports it - the task's pin first, else
      # Ansible's own discovery order on the target. A pin that cannot run
      # at all would fail the task before real reached this warning, so the
      # bare path is reported rather than letting the probe crash.
      interpreter = Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python || "/usr/bin/python3"
      python = begin
        Krikri.python_executable(interpreter)
      rescue File::Error
        interpreter
      end
      message = Krikri.missing_required_lib_message("apt", python)
      if binary = apt_cli_binary
        "Found executable at #{binary}. #{message}"
      else
        message
      end
    end

    # package_facts.py's APT.CLI_BINARIES in real's probe order, each
    # resolved the way get_bin_path does (module process PATH plus its sbin
    # fallbacks), returning the first hit.
    private def apt_cli_binary : String?
      search_paths = missing_executable_search_paths
      APT_CLI_BINARIES.each do |name|
        search_paths.each do |dir|
          next if dir.empty?
          candidate = File.join(dir, name)
          return candidate if File.file?(candidate) && File::Info.executable?(candidate)
        end
      end
      nil
    end

    # The rpm manager's CLIMgr availability check (get_bin_path), which
    # searches the same list. Empty PATH entries are skipped, as real
    # skips them.
    private def rpm_available? : Bool
      missing_executable_search_paths.each do |dir|
        next if dir.empty?
        candidate = File.join(dir, "rpm")
        return true if File.file?(candidate) && File.executable?(candidate)
      end
      false
    end

    # Ansible's found==0 failure, phrased with real code's own
    # post-expansion manager list (for 'auto' requests that's Ansible's
    # FULL PKG_MANAGER_NAMES + ALIASES, see execute) and verified live
    # against ansible-core 2.19.4:
    # "Could not detect a supported package manager from the following
    # list: ['rpm'], or the required Python library is not installed.
    # Check warnings for details."
    private def no_manager_result(managers : Array(String)) : PluginResult
      listed = managers.map { |mgr_name| "'#{mgr_name}'" }.join(", ")
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Could not detect a supported package manager from the following list: [#{listed}], or the required Python library is not installed. Check warnings for details."
      )
    end

    # The apt manager's facts ARE python-apt's cache, which is why real
    # reads them there instead of shelling out: `[pk for pk in cache.keys()
    # if cache[pk].is_installed]`, then each installed version's
    # version/architecture/section and origins[0].origin.
    #
    # dpkg-query cannot reproduce that, in three ways a plain Debian/Mint
    # host hits (#2610):
    #   - `dpkg-query -W` also lists packages whose dpkg state is
    #     `deinstall ok config-files`, the leftovers a removal leaves
    #     behind. python-apt's is_installed is false for exactly those, so
    #     real omits them (four on the host that reported this, 2755 vs
    #     2751 facts);
    #   - `Section` in dpkg's status file is the one the installed .deb
    #     carried, while apt merges the archive's Packages index over it, so
    #     a package that moved section reports the ARCHIVE's (caribou:
    #     python-apt says "gnome", dpkg says "oldlibs");
    #   - origin is PER PACKAGE: the Release-file Origin of the first apt
    #     index holding that exact version, "" when no index does. Reading
    #     one lists Release file for every package (what this used to do)
    #     reports a single repository for a host that has several - on the
    #     reporting host 145 Linux Mint packages all claimed "Debian", and
    #     the 24 packages no index lists claimed a repository they never
    #     came from (169 origin fields and 51 categories wrong, 4 extra
    #     packages: 220 of 2751 entries).
    # apt keeps those indexes in whatever compression Acquire::GzipIndexes
    # and the mirror offered (lz4 in container images), so re-deriving them
    # from the files would mean a second libapt. python3-apt is not an
    # extra dependency either: the gate above already refuses this manager
    # unless a target python imports it, exactly like real. Entry order and
    # the ":arch" keys apt qualifies foreign-arch packages with also come
    # straight from the cache - both are visible in the facts' debug output.
    APT_CACHE_SCRIPT = <<-PYTHON
      import json
      import apt

      cache = apt.Cache()
      packages = []
      for key in cache.keys():
          package = cache[key]
          if not package.is_installed:
              continue
          installed = package.installed
          origins = installed.origins
          packages.append([
              key,
              installed.version,
              installed.architecture,
              installed.section,
              origins[0].origin if origins else "",
          ])
      print(json.dumps(packages))
      PYTHON

    private def apt_packages(python : String) : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      rows = begin
        JSON.parse(capture(python, ["-c", APT_CACHE_SCRIPT])).as_a?
      rescue JSON::ParseException
        nil
      end
      return result unless rows
      rows.each do |row|
        fields = row.as_a? || next
        next unless fields.size == 5
        name = fields[0].as_s? || next
        version = fields[1].as_s? || next
        arch = fields[2].as_s? || next
        category = fields[3].as_s? || next
        origin = fields[4].as_s? || next
        next if name.empty?
        entry = JSON::Any.new({
          "name"     => JSON::Any.new(name),
          "version"  => JSON::Any.new(version),
          "arch"     => JSON::Any.new(arch),
          "category" => JSON::Any.new(category),
          "origin"   => JSON::Any.new(origin),
          "source"   => JSON::Any.new("apt"),
        })
        list = result[name]?.try(&.as_a?) || [] of JSON::Any
        list << entry
        result[name] = JSON::Any.new(list)
      end
      result
    end

    # rpm prints "(none)" for a field a package does not carry, and Ansible's
    # package_facts runs every rpm field through its Rpm._none() helper, which
    # turns that placeholder into the string "None" (what the retired
    # python3-rpm bindings' str(None) used to produce). gpg-pubkey carries no
    # arch, so real reports `"arch": "None"` there while this plugin printed
    # rpm's raw "(none)" (buluma.debug's `debug: var: vars`, issue #2290).
    private def rpm_field(value : String) : String
      value == "(none)" ? "None" : value
    end

    # Ansible's rpm manager reports version and release separately plus arch
    # and epoch; an absent epoch is the string "None" (rpm prints "(none)"),
    # not null or "0".
    private def rpm_packages : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      stdout = capture("rpm", ["-qa", "--qf=%{NAME}\\t%{EPOCH}\\t%{VERSION}\\t%{RELEASE}\\t%{ARCH}\\n"])
      stdout.each_line do |line|
        line = line.strip
        parts = line.split("\t")
        next unless parts.size == 5
        name, epoch, version, release, arch = parts
        next if name.empty?
        entry = JSON::Any.new({
          "name"    => JSON::Any.new(rpm_field(name)),
          "version" => JSON::Any.new(rpm_field(version)),
          "release" => JSON::Any.new(rpm_field(release)),
          "epoch"   => JSON::Any.new(rpm_field(epoch)),
          "arch"    => JSON::Any.new(rpm_field(arch)),
          "source"  => JSON::Any.new("rpm"),
        })
        list = result[name]?.try(&.as_a?) || [] of JSON::Any
        list << entry
        result[name] = JSON::Any.new(list)
      end
      result
    end

    # Run *command* with *args* (no shell), capturing stdout only; "" on
    # failure.
    private def capture(command : String, args : Array(String)) : String
      output = IO::Memory.new
      Process.run(command, args, output: output, error: Process::Redirect::Close)
      output.to_s.strip
    rescue
      ""
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PackageFactsPlugin.new(config)
plugin.run
