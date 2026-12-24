#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/apt_lock_retry"
require "../src/krikri/plugin_helpers/apt_deb_install"
require "../src/krikri/plugin_helpers/apt_locale"
require "../src/krikri/plugin_helpers/apt_package_glob"
require "../src/krikri/plugin_helpers/apt_package_name"
require "../src/krikri/plugin_helpers/dnf_install_failures"
require "../src/krikri/plugin_helpers/dnf_transaction_probe"
require "../src/krikri/plugin_helpers/fill_sack_probe"
require "../src/krikri/plugin_helpers/pkg_mgr_fact"
require "../src/krikri/plugin_helpers/zypper_package"
require "../src/krikri/plugin_helpers/python_dnf_probe"
require "../src/krikri/plugin_helpers/repo_cache_refresh"
require "../src/krikri/plugin_helpers/remote_rpm_staging"
require "../src/krikri/plugin_helpers/rpm_spec_probe"
require "../src/krikri/plugin_helpers/yumdnf_name_request"

module Krikri
  # Package Plugin - OS-agnostic package management
  #
  # Auto-detects package manager (dnf, yum, apt) and delegates
  #
  # Parameters:
  #   name (required): Package name
  #   state (optional): present, absent, latest (default: present)
  #   use (optional): Override the auto-detected package manager (apt,
  #     dnf, yum) - Ansible's documented third option
  #   check_mode (optional): Dry-run mode
  #
  # Examples:
  #   package:
  #     name: nginx
  #     state: present
  class PackagePlugin < BasePlugin
    # Ansible's package: action plugin forwards the call to the detected
    # backend module, whose own argspec validates every provided param -
    # so the engine's package plugin validates the UNION of its backends'
    # `type: bool` options (apt + dnf; ansible-doc -j). Validated by
    # BasePlugin#validate_bool_params! - see its block comment. A bool
    # param only the OTHER family's backend has fails here with the bool
    # wording where Ansible would fail it as an unsupported param - same
    # outcome, different message, accepted edge. 2.21 dropped the retired
    # `install_repoquery` from the shared yumdnf spec, so it left this
    # union too (both backends now reject it as unsupported).
    protected def bool_params : Array(String)
      %w[allow_change_held_packages allow_downgrade allow_unauthenticated
        auto_install_module_deps autoclean autoremove best bugfix cacheonly clean
        disable_gpg_check download_only fail_on_autoremove force force_apt_get
        install_weak_deps nobest only_upgrade purge security skip_broken
        sslverify update_cache update_only validate_certs]
    end

    protected def bool_param_aliases : Hash(String, String)
      {
        "allow-downgrade"       => "allow_downgrade",
        "allow_downgrades"      => "allow_downgrade",
        "allow-downgrades"      => "allow_downgrade",
        "allow-unauthenticated" => "allow_unauthenticated",
        "install-recommends"    => "install_recommends",
        "update-cache"          => "update_cache",
        "expire-cache"          => "update_cache",
      }
    end

    # These default to None in Ansible's argspec, so an explicit null skips
    # type validation there (see StrictBoolValidation#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[best install_recommends nobest update_cache]
    end

    include AptLockRetry
    include AptDebInstall
    include AptLocale
    include AptPackageGlob
    include AptPackageName

    # Real apt.py's module-wide run_command_environ_update (see the
    # AptLocale helper): probed once per invocation like Ansible's
    # get_best_parsable_locale, then reused by every apt command below.
    @apt_env_prefix : String? = nil
    @apt_mark_bin : String? = nil
    # Per-run probe memos for the shared AptDebInstall helpers
    # (apt.cr declares the same pair on AptPlugin; PackagePlugin
    # never fills the candidate memo - no apt_candidate probe of
    # its own - but the shared forget helper assigns it).
    @dpkg_status_memo : Hash(String, {Bool, String?, String})? = nil
    @apt_candidate_memo : Hash(String, {Bool, String?})? = nil
    @apt_policy_memo : Hash(String, {Int32, String})? = nil

    private def apt_environment_prefix : String
      @apt_env_prefix ||= apt_env_prefix { |cmd| remote_exec(cmd) }
    end

    # The rpm branch's install-failure shape (dnf's own module wording
    # and key order) is parsed by the same shared helper the dnf/yum
    # plugins use - one source of truth for a live-verified shape.
    include PluginHelpers::DnfInstallFailures
    include PluginHelpers::DnfTransactionProbe
    include PluginHelpers::PythonDnfProbe
    include PluginHelpers::FillSackProbe
    include PluginHelpers::RemoteRpmStaging
    include PluginHelpers::RepoCacheRefresh
    include PluginHelpers::RpmSpecProbe
    include PluginHelpers::ZypperPackage
    property? check_mode : Bool
    # Resolved remote path of apt-get (see #apt_get_bin), nil until first
    # needed.
    @apt_get_bin : String? = nil

    # The backend modules this engine ships - what a `use:` name can
    # resolve to. Ansible's package action plugin checks its
    # controller-side module library before the task runs and fails
    # anything not in it; this engine's module set is its equivalent.
    PACKAGE_BACKEND_MODULES = ["apt", "dnf", "yum", "zypper"]

    # The dnf4 module's registered response-dict key order - msg, changed,
    # results, rc, with the controller-appended `failed` last (the same
    # order plugins/dnf.cr's RpmPackage#transaction_result emits, see
    # DNF_TRANSACTION_ORDER there).
    DNF_RESPONSE_ORDER = %w[msg changed results rc failed]

    # rpm's queryformat spelling of the full NEVRA the dnf module's own
    # results entries carry ("Installed: tar-2:1.34-13.el9_8.x86_64") -
    # the epoch included, which rpm -q's default output omits.
    DNF_NEVRA_QF = "%{NAME}-%|EPOCH?{%{EPOCH}:}|%{VERSION}-%{RELEASE}.%{ARCH}"

    # The dnf module's check-mode msg (dnf.py's own wording, live-verified
    # vs ansible-core 2.19.11 on Rocky 9).
    DNF_CHECK_MODE_MSG = "Check mode: No changes made, but would have if not in check mode"

    # How a requested `name:` spec resolved against the host, per dnf's
    # own view: an RPM the database names (:installed), a name the repos
    # carry (:available), a purely virtual Provides: match (:virtual -
    # satisfied but not owned), or nothing anywhere (:missing).
    private enum DnfSpecResolution
      Installed
      Available
      Virtual
      Missing
    end

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    def execute : PluginResult
      # A `use:` naming a module this engine doesn't ship fails before
      # anything else runs - Ansible's action plugin validates its
      # backend selection ahead of module execution too, so even a
      # no-name invocation with a bogus `use:` fails rather than no-ops.
      if (use = requested_package_manager) && !PACKAGE_BACKEND_MODULES.includes?(use)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Could not find a matching action for the \"#{use}\" package manager."
        )
      end

      # A `package:` task dispatches to the dnf (or yum, which redirects to
      # dnf) MODULE on an RPM host, and that module's constructor probes for
      # python-dnf before its body runs - see probe_python_dnf_bindings. The
      # apt backend has no such probe, and a dnf5 host dispatches to dnf5.py,
      # whose bootstrap is a different ladder. Real's module raises its own
      # argument-spec errors ahead of the constructor, while this engine's
      # null-name and deb-on-a-non-apt-backend gates sit below: those two
      # requests would carry a probe traceback in an async result where real's
      # argspec failure has none.
      package_backend = requested_package_manager || detect_package_manager()
      if package_backend == "zypper"
        return execute_package_zypper
      end

      # Backend-argspec bool validation (see the bool_params comment above).
      validate_bool_params!

      if package_backend.in?("dnf", "yum") && (gate = python_dnf_bindings_gate)
        return gate
      end

      if (list_value = @params["list"]?) && !list_value.strip.empty? &&
         package_backend.in?("dnf", "yum") && !@params.has_key?("name") && !@params.has_key?("pkg")
        if rejection = package_rpm_mutual_exclusion_rejection
          return rejection
        end
        if rejection = package_rpm_null_list_rejection
          return rejection
        end
        if rejection = package_rpm_lock_timeout_rejection
          return rejection
        end
        if rejection = package_rpm_state_rejection
          return rejection
        end
        if rejection = package_rpm_unsupported_rejection
          return rejection
        end
        if rejection = dnf_config_precheck_failure
          return rejection
        end
        return package_dnf_list_result(list_value.strip)
      end

      # `name:` isn't required when update_cache: true is given with
      # nothing else (Ansible's cache-refresh-only idiom), and `pkg:` is
      # a documented alias of `name:` for package:/dnf:/yum:. Ansible's
      # apt/dnf backends never hard-fail a missing/empty name: a no-name
      # invocation falls through to a graceful changed=false exit; a
      # cache-refresh-only invocation still runs update_cache below.
      name : String? = @params["name"]? || @params["pkg"]?
      update_cache = true?(@params["update_cache"]?)
      # An EXPLICIT None name (a whole-span `{{ template }}` arg whose
      # native result is Python None, riding the wire as NONE_SENTINEL
      # like a literal `name:` with no value) is backend-specific at the
      # BACKEND MODULE's argspec: apt's `package` param is neither
      # required nor defaulted, so the None is skipped and the module
      # runs nameless (ok, changed: false); dnf/yum's `name` has
      # default=[], so the None reaches check_type_list and fails with
      # the generic NoneType list-conversion message. The demoted
      # @params text is "" for both the null and the genuinely-empty-string
      # shape, so this must consult the null bookkeeping, not the text.
      if name && (explicit_null_param?("name") || explicit_null_param?("pkg"))
        if package_backend != "apt"
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "argument 'name' is of type NoneType and we were unable to convert to list: " \
                 "<class 'NoneType'> cannot be converted to a list"
          )
        end
        name = nil
      end
      unless name
        # A `deb:` install (URL or local .deb) carries no name: - the
        # package action plugin forwards deb: verbatim to the apt module,
        # which dispatches it before any name handling. A deb: on a
        # non-apt backend is an unknown-param failure there (dnf's own
        # argspec has no deb:).
        if deb_param = @params["deb"]?
          if package_backend != "apt"
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "Unsupported parameters for (#{package_backend || "unknown"}) module: deb"
            )
          end
          if (@params["state"]? || "present") != "present"
            return PluginResult.new(changed: false, failed: true, msg: "deb only supports state=present")
          end
          return handle_deb(deb_param, @params["lock_timeout"]?.try(&.to_i) || AptLockRetry::APT_LOCK_TIMEOUT_DEFAULT)
        end
        # Ansible's dnf module fill_sack()s every enabled repo before it
        # resolves anything, so even a nameless `package:` on a dnf
        # backend reaches that load before its "Nothing to do" - an
        # unloadable repo fails the task with libdnf's bare metadata msg
        # instead (issue #1031). update_cache-only carries its own
        # makecache, and apt has no such load; both the genuinely nameless
        # request and the RPM family's collapsed `name: ""` share
        # #no_package_request_result.
        # `package: {upgrade: dist}` with no `name:` forwards `upgrade:`
        # to the apt module, which upgrades the whole pending set and
        # exits changed when apt actually upgraded something (issue #2250).
        if (upgrade_mode = apt_upgrade_mode) && package_backend == "apt"
          # apt.py's get_cache(), ahead of the refresh and upgrade() alike
          # (issue #2365).
          if failure = apt_cache_open_failure
            return failure
          end
          # apt.py's main() refreshes the cache before upgrade() runs
          # whenever update_cache: is set, and fails the task rather than
          # upgrading off the unrefreshed lists.
          if update_cache && !@check_mode
            refresh = update_cache_only
            return refresh if refresh.failed?
          end
          return handle_apt_upgrade(upgrade_mode, expand_dpkg_options, @params["lock_timeout"]?.try(&.to_i) || AptLockRetry::APT_LOCK_TIMEOUT_DEFAULT)
        end
        return no_package_request_result(update_cache)
      end

      # `name: "{{ some_list_var }}"` templates a *list* var through a
      # plain `{{ }}` substitution, so it arrives as the var's JSON form
      # (`["systemd"]`) rather than a bare name. Space-joining the parsed
      # list below lets apt-get/dpkg see distinct names; per-package
      # idempotency for long multi-package lists remains a limitation of
      # this module's single-name-string design. Group names legitimately
      # contain a literal space (dnf's `@Server with GUI`), which must
      # not be split.
      trimmed = name.strip
      # A whole-span `{{ item }}`/`{{ var }}` name whose template's native
      # result is the STRING "[]" arrives marked (NON_STRING_PARAM_PREFIX;
      # see substitute_task_params) because its demoted wire text is the
      # same plain "[]" a real empty-LIST name renders as. Ansible keeps
      # the str a str: dnf receives name "[]" whole and fails with its
      # own shape. Every other param and plugin demotes the marker back
      # to plain text, so this is the one consult; a marked value rides
      # `name:` or its `pkg:` alias.
      native_name = @params.has_key?("name") ? non_string_param("name") : non_string_param("pkg")
      native_name_list = if native_name
                           native_name.raw.is_a?(Array)
                         else
                           trimmed.starts_with?('[') && trimmed.ends_with?(']') && trimmed != "[]"
                         end
      # `names` is built directly (never re-derived by re-splitting the
      # space-joined `name` display string below) so a group spec element
      # containing a literal space (dnf's own `@Development tools`) is not
      # re-fragmented alongside another list element. The split itself is
      # shared with apt.cr so a bracket branch that fails JSON parsing
      # (issue #2979) cannot drift between the two plugins.
      names = parse_package_name_list(trimmed, decode_json: native_name_list)
      name = names.join(" ") if names != [trimmed]

      # An empty LIST (`name: '{{ ntp_packages_removed }}'` with the var
      # defaulting to `[]`, arriving as "[]" and JSON-decoded above, or a
      # literal `name: []`) is a no-op, not a package operation: Ansible's
      # apt backend exits changed=false for an empty package list for both
      # state present and absent. A `deb:` install carries no name: - exempt
      # it from the empty-name no-op gate so the apt backend's deb: dispatch
      # below can run. An empty LIST is the nameless request to apt.py, so it
      # takes the same per-backend no-request exit as a missing `name:`.
      return no_package_request_result(update_cache) if names.empty? && !@params["deb"]?

      state = @params["state"]? || "present"

      # The backend is resolved before validating state: Ansible's
      # `package:` dispatches validation to the DELEGATED module, so the
      # accepted state choices are host-dependent. On a Debian-family
      # host `state: installed` fails with apt's choices list; dnf/yum
      # accept installed/removed on RedHat-family hosts.
      unless package_backend
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Could not detect a package manager on this host"
        )
      end

      if package_backend == "apt"
        apt_states = %w[absent build-dep fixed latest present]
        unless apt_states.includes?(state)
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "value of state must be one of: #{apt_states.join(", ")}, got: #{state}"
          )
        end
      else
        if package_backend.in?("dnf", "yum")
          if rejection = package_rpm_mutual_exclusion_rejection
            return rejection
          end
          if rejection = package_rpm_null_list_rejection
            return rejection
          end
          if rejection = package_rpm_lock_timeout_rejection
            return rejection
          end
          if rejection = package_rpm_name_dict_rejection
            return rejection
          end
          if rejection = package_rpm_state_rejection
            return rejection
          end
          if rejection = package_rpm_unsupported_rejection
            return rejection
          end
          if rejection = package_rpm_space_separated_rejection(names)
            return rejection
          end
          if rejection = package_rpm_autoremove_rejection
            return rejection
          end
        end
        state = "present" if state == "installed"
        state = "absent" if state == "removed"
      end

      # An empty name that SURVIVED parsing (`name: ""`, or an empty
      # comma segment) is BACKEND-specific. The RPM family's shared
      # module_utils (yumdnf.py) collapses a request that is EXACTLY one
      # empty name into no request at all - in the module constructor, so
      # for every state - and `name: ""` there is the nameless invocation
      # above (issue #2469). A request with an empty segment ALONGSIDE
      # real names is not collapsed: `dnf: {name: ","}` fails with one
      # ` No match for argument` per empty spec. apt's own module treats
      # an empty segment as ONE invalid package name and fails install
      # with "No package matching '' is available"; state: absent
      # tolerates an empty segment on both backends.
      if rpm_family_backend?(package_backend) &&
         PluginHelpers::YumdnfNameRequest.collapse(names).empty?
        return no_package_request_result(update_cache)
      end

      if state != "absent" && names.any?(&.empty?)
        # Only the managers this plugin actually dispatches to get a
        # verdict here; a detected-but-unsupported one (dnf5 via
        # ansible_package_use, zypper, ...) keeps the dispatch below's own
        # "not supported by this engine" answer.
        return dnf_empty_segment_failure(names) if package_backend.in?("dnf", "yum")

        if package_backend == "apt"
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "No package matching '' is available"
          )
        end
      end

      # Delegate to appropriate package manager
      case package_backend
      when "dnf", "yum"
        handle_dnf(name, state, names)
      when "apt"
        handle_apt(name, state, names)
      else
        # Detected, but this engine ships no backend for it - say which
        # one, rather than claiming none was found. zypper/pacman/apk are
        # documented scope cuts (see KNOWN_MISSING.md), not oversights.
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "package manager '#{package_backend}' is not supported by this engine"
        )
      end
    end

    private def execute_package_zypper : PluginResult
      execute_zypper_package("ansible.legacy.zypper", ["use", "_dnf_probe", "_libdnf5_probe"],
        "package manager 'zypper' is not supported by this engine")
    end

    # Ansible's apt module runs EVERY package operation with its own
    # default dpkg options (apt.py's DPKG_OPTIONS = "force-confdef,
    # force-confold", overridable via dpkg_options:). Without them an
    # install whose package ships an existing unowned conffile prompts
    # dpkg on stdin and fails with "end of file on stdin at conffile
    # prompt"; Ansible's flags resolve it silently to "keep current".
    private def expand_dpkg_options : String
      (@params["dpkg_options"]? || "force-confdef,force-confold").split(",")
        .map(&.strip).reject(&.empty?)
        # Real apt passes each option as its own argv element
        # (-o Dpkg::Options::=--<opt>), where a hostile opt is inert;
        # quote_arg keeps the well-formed comma list byte-identical.
        .map { |opt| "-o Dpkg::Options::=--#{Shell.quote_arg(opt)}" }.join(" ")
    end

    # apt.py's package_status() resolution of a PURELY VIRTUAL name: a
    # name the apt cache only knows as virtual (Candidate: (none)) that
    # exactly one package Provides: counts as INSTALLED, carrying that
    # provider's version, when the lone provider is (issue #2039). Only
    # the requested names are asked of dpkg; a virtual name with more than
    # one provider reaches apt-get's bare-spec path and is changed in
    # check mode. Mirrors apt.cr's own helper (issue #1102).
    private def with_virtual_provider_installs(installed_status : Hash(String, {Bool, String?, String}), base_names : Array(String)) : Hash(String, {Bool, String?, String})
      missing = base_names.uniq.select do |name|
        next false if name.empty?
        status = installed_status[name]?
        status.nil? || !status[0]
      end
      return installed_status if missing.empty?

      candidates = apt_candidates_batch(missing)
      virtual = missing.select do |name|
        candidate = candidates[name]?
        candidate && candidate[0] && candidate[1].nil?
      end
      return installed_status if virtual.empty?

      providers = apt_reverse_provides_batch(virtual)
      lone_providers = virtual.compact_map do |name|
        found = providers[name]? || [] of String
        found.size == 1 ? {name, found[0]} : nil
      end
      return installed_status if lone_providers.empty?

      provider_status = dpkg_installed_status(lone_providers.map(&.[1]).uniq!)
      lone_providers.each do |(name, provider)|
        status = provider_status[provider]?
        next unless status && status[0]
        installed_status[name] = status
      end
      installed_status
    end

    # A `@Group Name` spec (dnf's own comps-group syntax) is not an RPM
    # package: `rpm -q` can never match it, so the pre-install check always
    # said not installed and reran `dnf install` forever even though dnf
    # itself no-ops. `dnf group list installed` prints the installed group
    # names indented, one per line, under either an "Installed Environment
    # Groups:" or "Installed Groups:" header (verified live against dnf 4
    # on Rocky 9.6).
    private def dnf_group_installed?(spec : String) : Bool
      group_name = spec.lstrip('@')
      result = remote_exec("dnf group list installed 2>/dev/null")
      # Case-insensitive: dnf's own group matching is, and `@Development
      # tools` does not share comps metadata's capitalization
      # (`Development Tools`).
      result[:stdout].split("\n").any? { |line| line.strip.downcase == group_name.downcase }
    end

    # The file/URL spec predicates (url_or_file?, rpm_file_spec?,
    # local_rpm_file?) live in the shared RemoteRpmStaging module, so
    # package: and the dnf:/yum: plugins classify a name the way real's
    # _parse_spec_group_file does - by the `.rpm` SUFFIX, never the
    # leading '/', which is what makes a relative `./foo.rpm` a file
    # (issue #2485).

    # The full NEVRA (epoch where present) the rpm FILE's own header
    # carries, nil when the header cannot be read. Plain `rpm -q <path>`
    # cannot answer this: rpm treats a path argument as a package FILE
    # to query and reports the header's NEVRA with exit 0 whether or not
    # that package is installed (see handle_dnf's own comment). An
    # http(s)/ftp spec is passed through as-is: rpm reads the header off
    # the URL itself, the same file real's fetch_file would have staged.
    private def rpm_file_header_nevra(pkg : String) : String?
      path = pkg.strip.lchop("file://")
      result = remote_exec("rpm -qp --qf '#{DNF_NEVRA_QF}' #{shell_single_quote(path)} 2>/dev/null")
      nevra = result[:stdout].strip
      return nil if result[:exit_code] != 0 || nevra.empty? || nevra.includes?('\n')
      nevra
    end

    # An rpm FILE whose own header NEVRA is already installed resolves
    # to dnf's EMPTY transaction - "Nothing to do", changed: false, in
    # check mode exactly as in a real run (issues #781, #1187, #1973).
    # The lookup compares the full NEVRA because `rpm -q` parses only a
    # name-version-release spec - an epoch-only difference must still
    # count as a different package to dnf.
    private def rpm_file_already_installed?(pkg : String) : Bool
      nevra = rpm_file_header_nevra(pkg) || return false
      result = remote_exec("rpm -q --qf '#{DNF_NEVRA_QF}' #{shell_single_quote(nevra.sub(/\A\d+:/, ""))} 2>/dev/null")
      result[:exit_code] == 0 && result[:stdout].strip == nevra
    end

    # update_cache: true with no name: - just refresh the package
    # manager's own index, matching Ansible's own cache-refresh-
    # only idiom for package:/apt:.
    private def update_cache_only : PluginResult
      package_manager = requested_package_manager || detect_package_manager()
      unless package_manager
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Could not detect package manager (tried: dnf, yum, apt)"
        )
      end

      if rpm_family_backend?(package_manager)
        if failure = dnf_config_precheck_failure
          return failure
        end
      end

      command = case package_manager
                when "dnf", "yum" then repo_cache_refresh_command(package_manager)
                else                   "apt-get update"
                end

      # Ansible's `package:` delegates to the apt module on apt hosts,
      # whose module-start auto-install puts python3-apt in place on the
      # FIRST invocation, so cache-refresh-only changed-reporting is
      # decided by the mtime-diff path on every subsequent one. Mirror
      # that here; `update_cache: true` is not explicitly false here, so
      # the auto-install runs its prefetch too, and an all-Hit second pass
      # still reports changed=false. Check mode must never perform that
      # auto-install - it mutates the target - so mirror apt.cr's refusal
      # (see AptLockRetry#apt_auto_install_python_apt).
      if package_manager == "apt"
        if refusal = apt_check_mode_python_apt_refusal(@check_mode, ->remote_exec(String), @vars)
          return PluginResult.new(changed: false, failed: true, msg: refusal)
        end
        unless @check_mode
          if failure = apt_auto_install_python_apt(false, ->remote_exec(String), vars: @vars)
            # Raw fail_json shape (msg = stderr.rstrip, no prefix, no
            # cache_updated key) plus the pre-failure warning - shared
            # with apt.cr so the shape can't drift (issue #522).
            return apt_auto_install_failure_result(failure)
          end
        end
        # apt.py's get_cache() opens the python-apt cache - which parses
        # apt's source list - before the refresh this task asked for, so a
        # list apt refuses fails here (issue #2365).
        if failure = apt_cache_open_failure
          return failure
        end
      end

      # Ansible's apt module gates this refresh on `cache_valid_time:`
      # staleness (apt.py's Cache.update(cache_valid_time=...)): a
      # positive window still covering the stamp/lists mtime skips
      # `apt-get update` and exits changed=false. Same shared helper
      # apt.cr's update-cache path uses.
      if package_manager == "apt"
        cache_valid_time = @params["cache_valid_time"]?.try(&.to_i) || 0
        unless apt_cache_stale?(cache_valid_time, ->remote_exec(String))
          # Inside the window apt.py never reaches its cache-only exit at
          # all - it falls through to install([])/remove([]), which is the
          # same per-state no-request answer a nameless task gets (the
          # invented "Cache up to date" msg matched neither).
          return apt_no_request_result
        end
      end

      # Real apt.py never runs `cache.update()` under check mode but once
      # the refresh was DUE it still claims it happened
      # (updated_cache=True), so a check-mode cache-only exit is always
      # changed=true. This path used to run the real `apt-get update`
      # anyway (a persistent mutation on a check run - issue #1831).
      # apt.py's cache-only exit is exit_json(changed=updated_cache,
      # cache_updated=updated_cache, cache_update_time=updated_cache_time)
      # with no msg.
      if package_manager == "apt" && @check_mode
        return apt_cache_only_result(true)
      end

      pre_update_mtime = package_manager == "apt" ? apt_cache_mtime(->remote_exec(String)) : 0
      result = package_manager == "apt" ? apt_get_update_with_retry(command, AptLockRetry::DEFAULT_UPDATE_CACHE_RETRIES, AptLockRetry::DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY, ->remote_exec(String)) : remote_exec(command)
      unless result[:exit_code] == 0
        # ansible's fill_sack()-time failure surfaces as libdnf's bare
        # metadata text - no "Failed to update package cache:" wrapper
        # around the raw dump (issue #1031; same wording
        # rpm_package's cache_failure_msg extracts for the dnf/yum
        # modules' own update_cache path).
        if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
          return repo_metadata_failure_result(metadata_msg)
        end
        if lock_failure = malformed_lock_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code])
          return lock_failure
        end
        return PluginResult.new(changed: false, failed: true, msg: "Failed to update package cache: #{result[:stderr]}")
      end

      # Real dnf.py's update_cache_only reports changed=False in practice
      # (its internal helper never sets a `changed` key), not visible from
      # `dnf makecache`'s stdout. apt's `changed` here depends on whether
      # python3-apt is present and the cache mtime moved, exactly like
      # apt.cr's cache-refresh-only path (see
      # AptLockRetry#apt_cache_refresh_changed?). This module previously
      # hardcoded `changed: true` for apt, duplicating and drifting from
      # apt.cr's logic (issue #1831).
      if package_manager == "apt"
        cache_updated = apt_cache_refresh_changed?(pre_update_mtime, apt_cache_mtime(->remote_exec(String)), ->remote_exec(String), @vars)
        return apt_cache_only_result(cache_updated)
      end
      dnf_cache_updated_result
    end

    private def dnf_cache_updated_result : PluginResult
      PluginResult.new(
        changed: false,
        failed: false,
        msg: "Cache updated",
        include_empty_msg: true,
        results: [] of String,
        rc: 0,
        key_order: DNF_RESPONSE_ORDER
      )
    end

    # apt.py's cache-refresh-only exit, the one place in main() that
    # reports the cache pair without a msg: exit_json(changed=updated_cache,
    # cache_updated=updated_cache, cache_update_time=updated_cache_time).
    # `changed` and `cache_updated` always agree there.
    private def apt_cache_only_result(changed : Bool) : PluginResult
      PluginResult.new(
        changed: changed,
        failed: false,
        cache_updated: changed,
        cache_update_time: apt_cache_mtime(->remote_exec(String)),
        key_order: %w[changed cache_updated cache_update_time]
      )
    end

    # Ansible's `package:` action plugin dispatches on the `ansible_pkg_mgr`
    # fact, falling back to an on-demand setup fetch only when the play
    # gathered no facts. Probing binaries per task instead re-decided the
    # manager after any task changed the host (vi7.docker's apt install of
    # `dnf-plugins-core` gave Ubuntu /usr/bin/dnf, flipping the next package
    # task to the dnf backend where Ansible kept its gathered apt fact).
    # Both the fact and the on-demand fetch use the same shared collector
    # as FactsGatherer (PluginHelpers::PkgMgrFact) and the dnf/yum action.

    # Backend resolution order, mirroring Ansible's package action
    # plugin: an explicit `use:` task option wins; otherwise the
    # `ansible_package_use` variable (Ansible 2.17+) overrides
    # auto-detection; otherwise detection runs (Ansible reads the
    # `ansible_pkg_mgr` fact). An explicit `use: auto` (the documented
    # default) participates in the same fall-through - the action plugin
    # only consults the variable and facts when the option is "auto".
    private def requested_package_manager : String?
      use = @params["use"]?
      return use if use && use != "auto"
      variable = @vars["ansible_package_use"]?.try(&.as_s?)
      return nil if variable.nil? || variable.empty?
      variable
    end

    # The managers whose modules share ansible/module_utils/yumdnf.py (and
    # with it the empty-name collapse and the sack load before any verdict).
    # A detected-but-unsupported manager (zypper, pacman, apk) is not one of
    # them.
    private def rpm_family_backend?(manager : String?) : Bool
      manager.in?("dnf", "yum", "dnf4", "dnf5", "yum4")
    end

    # A `package:` request that names no packages at all - no `name:` key, an
    # empty `name:` list, or the RPM family's collapsed `name: ""`
    # (YumdnfNameRequest). Ansible's dnf module still fill_sack()s every
    # enabled repo before answering (issue #1031), then reports the nameless
    # no-op, or refreshes the cache when that is what the task asked for;
    # apt has no such load, and its own nameless answer is the backend
    # module's - see #apt_no_request_result.
    private def no_package_request_result(update_cache : Bool) : PluginResult
      return update_cache_only if update_cache

      manager = requested_package_manager || detect_package_manager()
      if rpm_family_backend?(manager)
        if failure = dnf_config_precheck_failure
          return failure
        end
        if failure = dnf_fill_sack_metadata_failure
          return failure
        end
        return dnf_real_transaction_result(false, [] of String)
      end
      return apt_no_request_result if manager == "apt"

      PluginResult.new(
        changed: false,
        failed: false,
        msg: "Nothing to do"
      )
    end

    # Ansible's apt.py with an empty package list. install() answers the bare
    # `dict(changed=False)` and main() then appends cache_updated/
    # cache_update_time for the install-family states, while remove() (state
    # absent) exits inside itself with nothing but `changed` - live-verified
    # vs 2.21.6 in both check and real mode (`package: {state: present}` and
    # `package: {name: [], state: absent}`). This module's own
    # "Nothing to do" msg, an RPM-family shape, was the only answer for both.
    #
    # autoclean/autoremove/clean reach apt.py's cleanup() instead, whose exit
    # shape is the cleanup command's own stdout/diff - a path this backend
    # does not port, so those requests keep the previous no-op answer rather
    # than claiming an install-family result.
    private def apt_no_request_result : PluginResult
      if true?(@params["autoclean"]?) || true?(@params["autoremove"]?) || true?(@params["clean"]?)
        return PluginResult.new(changed: false, failed: false, msg: "Nothing to do")
      end
      if (@params["state"]? || "present") == "absent"
        return PluginResult.new(
          changed: false,
          failed: false,
          key_order: %w[changed]
        )
      end
      PluginResult.new(
        changed: false,
        failed: false,
        cache_updated: false,
        cache_update_time: apt_cache_mtime(->remote_exec(String)),
        key_order: %w[changed cache_updated cache_update_time]
      )
    end

    # apt's own argspec choices for `upgrade:` (ansible-doc apt) - the
    # package action plugin forwards the value verbatim to that module.
    APT_UPGRADE_MODES = %w[dist full no safe yes]

    # The `upgrade:` mode this task asks the apt backend to run, nil when
    # it asks for none. `upgrade: no` is apt's argspec default spelled
    # out, which apt.py maps to no upgrade at all (`if p['upgrade'] ==
    # 'no': p['upgrade'] = None`). A value outside the argspec's choices
    # is left to the existing no-op exit rather than guessed at: real
    # rejects it at argspec time, which is the argspec-validation gap
    # this module already has for every backend-specific parameter.
    private def apt_upgrade_mode : String?
      return nil unless (mode = @params["upgrade"]?) && mode != "no"
      APT_UPGRADE_MODES.includes?(mode) ? mode : nil
    end

    # apt.py's get_cache(), which the module this backend delegates to runs
    # before any of its own work: the python-apt cache open is what parses
    # apt's source list, so a list apt refuses ("The list of sources could not
    # be read.") fails the task with the exception's text - in check mode and
    # with no cache flag alike (issue #2365; the classifier is
    # AptLockRetry#apt_cache_open_crash). nil on a non-apt backend, whose own
    # module opens no such thing.
    private def apt_cache_open_failure : PluginResult?
      return nil unless (requested_package_manager || detect_package_manager()) == "apt"
      return nil unless crash = apt_cache_open_crash(->remote_exec(String), @vars)
      # get_cache()'s fail_json(msg=to_native(e)): the exception's own text IS
      # the task's msg, and main()'s retvals assignment never runs, so the
      # result carries neither the "Task failed: Module failed:" prefix a
      # module death reports nor any cache key.
      @omit_cache_updated = true
      PluginResult.new(changed: false, failed: true, msg: crash)
    end

    # One detection per plugin process: a single task asks several times (an
    # explicit `use:` short-circuits every one of them), and each miss is a
    # target round trip for the same answer.
    @detected_package_manager : String? = nil
    @package_manager_detected = false

    private def detect_package_manager : String?
      return @detected_package_manager if @package_manager_detected
      @package_manager_detected = true
      @detected_package_manager = package_manager_fact || probe_package_manager
    end

    # Real's package action checks `ansible_facts.pkg_mgr` first (the
    # nested spelling another task's merged result can supply), with the
    # flat gathered `ansible_pkg_mgr` beside it.
    private def package_manager_fact : String?
      value = @vars["ansible_facts"]?.try(&.as_h?).try(&.[]?("pkg_mgr")).try(&.as_s?) ||
              @vars["ansible_pkg_mgr"]?.try(&.as_s?)
      normalize_package_manager(value)
    end

    # A fact-less play (gather_facts: false) gets the same on-demand
    # `setup filter=ansible_pkg_mgr` result real fetches, computed by the
    # shared pkg_mgr collector on the target.
    private def probe_package_manager : String?
      result = remote_exec(PluginHelpers::PkgMgrFact.probe_command)
      normalize_package_manager(PluginHelpers::PkgMgrFact.parse_probe(result[:stdout].to_s))
    rescue
      nil
    end

    private def normalize_package_manager(value : String?) : String?
      return nil if value.nil? || value.empty? || value == "auto" || value == "unknown"
      value
    end

    # Ansible's dnf module fill_sack()s every enabled repo before it
    # resolves anything at all, so a repo whose repomd.xml cannot be
    # downloaded fails the task with libdnf's bare metadata msg whatever
    # the request was - state: absent, a nameless invocation, an
    # already-satisfied install, in --check too - and never reaches its own
    # per-request verdicts. This module's dnf backend forms several of
    # those verdicts without ever loading the repo metadata (the
    # classification probes answer "No package X available." for names a
    # dead repo hides, a check-mode plan whose only remainder is an
    # installed rpm file resolves nothing at all, and `dnf remove` resolves
    # from the installed set alone), so check mode ended per-spec failed/ok
    # where ansible failed on the metadata for every item (issue #1031,
    # aaditya2801.k8s_master's loop under --check; issue #2474, an
    # installed URL/file spec). The probe itself and its expiry reasoning
    # live in FillSackProbe; here the command is the RPM-family spelling,
    # because this plugin has not detected the host's manager yet.
    private def dnf_fill_sack_metadata_failure : PluginResult?
      fill_sack_probe(rpm_family_repo_metadata_load_command)
    end

    # dnf's own --allowerasing transaction flag: the CLI spelling of
    # `base.resolve(allow_erasing=self.allowerasing)` ansible-core's dnf
    # module runs for every resolution it makes (issue #2245). Empty
    # unless the task asks for it.
    private def dnf_allowerasing_option : String
      true?(@params["allowerasing"]?) ? " --allowerasing" : ""
    end

    # dnf.py forces `conf.localpkg_gpgcheck = not disable_gpg_check` for
    # local/URL package installs, overriding dnf's own default; this is
    # the CLI spelling every dnf/yum compound below uses.
    private def dnf_gpg_option : String
      true?(@params["disable_gpg_check"]?) ? "--nogpgcheck" : "--setopt=localpkg_gpgcheck=1"
    end

    private def package_dnf_exec(cmd : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      result = remote_exec(cmd)
      if result[:exit_code] != 0 && (m = result[:stderr].match(/Unknown repo: '([^']+)'/))
        stripped_cmd = cmd.gsub("--enablerepo=#{m[1]}", "").gsub(/  +/, " ")
        return package_dnf_exec(stripped_cmd) if stripped_cmd != cmd
      end
      result
    end

    private def package_dnf_list_param(key : String) : Array(String)
      raw = @params[key]?
      return [] of String if raw.nil? || raw.strip.empty?
      begin
        if parsed = JSON.parse(raw).as_a?
          return parsed.compact_map(&.as_s?).map(&.strip).reject(&.empty?)
        end
      rescue JSON::ParseException
      end
      raw.split(",").map(&.strip).reject(&.empty?)
    end

    private def dnf_cli_options(goal_filters : Bool = true, include_exclude : Bool = true) : String
      opts = [] of String
      package_dnf_list_param("enablerepo").each { |repo| opts << "--enablerepo=#{repo}" }
      package_dnf_list_param("disablerepo").each { |repo| opts << "--disablerepo=#{repo}" }
      opts << "--security" if goal_filters && true?(@params["security"]?)
      opts << "--bugfix" if goal_filters && true?(@params["bugfix"]?)
      opts << "--setopt=install_weak_deps=False" if false?(@params["install_weak_deps"]?)
      opts << "--skip-broken" if true?(@params["skip_broken"]?)
      if nobest = @params["nobest"]?
        unless nobest.strip.empty?
          opts << (true?(nobest) ? "--nobest" : "--best")
        end
      elsif best = @params["best"]?
        unless best.strip.empty?
          opts << (true?(best) ? "--best" : "--nobest")
        end
      end
      opts << "--cacheonly" if true?(@params["cacheonly"]?)
      if conf = @params["conf_file"]?
        opts << "--config=#{shell_single_quote(conf)}" unless conf.strip.empty?
      end
      if disable_excludes = @params["disable_excludes"]?
        opts << "--disableexcludes=#{disable_excludes}" unless disable_excludes.strip.empty?
      end
      package_dnf_list_param("enable_plugin").each { |plugin| opts << "--enableplugin=#{plugin}" }
      package_dnf_list_param("disable_plugin").each { |plugin| opts << "--disableplugin=#{plugin}" }
      if include_exclude
        package_dnf_list_param("exclude").each { |pkg| opts << "--exclude=#{shell_single_quote(pkg)}" }
      end
      if root = @params["installroot"]?
        opts << "--installroot=#{shell_single_quote(root)}" unless root.strip.empty? || root == "/"
      end
      if releasever = @params["releasever"]?
        opts << "--releasever=#{shell_single_quote(releasever)}" unless releasever.strip.empty?
      elsif (installroot = @params["installroot"]?) && !installroot.empty? && installroot != "/"
        rv = host_releasever
        opts << "--releasever=#{shell_single_quote(rv)}" unless rv.empty?
      end
      opts << "--setopt=sslverify=False" if false?(@params["sslverify"]?)
      if true?(@params["download_only"]?)
        opts << "--downloadonly"
        if dir = @params["download_dir"]?
          opts << "--downloaddir=#{shell_single_quote(dir)}" unless dir.strip.empty?
        end
      end
      opts.empty? ? "" : " " + opts.join(" ")
    end

    private def package_rpm_mutual_exclusion_rejection : PluginResult?
      groups = [["name", "list"], ["best", "nobest"]]
      collisions = groups.select do |group|
        group.count { |key| @params.has_key?(key) || (key == "name" && @params.has_key?("pkg")) } > 1
      end
      return nil if collisions.empty?
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "parameters are mutually exclusive: #{collisions.map { |group| group.join("|") }.join(", ")}"
      )
    end

    private def package_dnf_list_result(query : String) : PluginResult
      unless probe = dnf_list_probe_answer(query)
        return PluginResult.new(changed: false, failed: true, msg: "Could not list packages")
      end
      if probe["failed"]?.try(&.as_bool?) == true
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: probe["msg"]?.try(&.as_s?) || "",
          results: [] of String,
          rc: 1,
          key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
        )
      end
      results = probe["results"]?.try(&.as_a?) || [] of JSON::Any
      result = PluginResult.new(
        changed: false,
        failed: false,
        msg: "",
        include_empty_msg: true,
        results: results,
        key_order: %w[msg results]
      )
      if warnings = probe["warnings"]?.try(&.as_a?)
        unless warnings.empty?
          result.extra["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning.as_s? || warning.to_s) })
        end
      end
      result
    end

    private def package_rpm_null_list_rejection : PluginResult?
      %w[disable_plugin disablerepo enable_plugin enablerepo exclude].each do |key|
        next unless explicit_null_param?(key)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "argument '#{key}' is of type NoneType and we were unable to convert to list: " \
               "<class 'NoneType'> cannot be converted to a list"
        )
      end
      nil
    end

    private def package_rpm_name_dict_rejection : PluginResult?
      key = @params.has_key?("name") ? "name" : "pkg"
      return nil unless @params.has_key?(key)
      native = non_string_param(key)
      return nil unless native && native.raw.is_a?(Hash)
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "argument 'name' is of type dict and we were unable to convert to list: " \
             "<class 'dict'> cannot be converted to a list"
      )
    end

    private def package_rpm_lock_timeout_rejection : PluginResult?
      return nil unless @params.has_key?("lock_timeout")
      if explicit_null_param?("lock_timeout")
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "argument 'lock_timeout' is of type NoneType and we were unable to convert to int: " \
               "\"None\" cannot be converted to an int"
        )
      end
      return nil unless raw = @config["params"]?.try(&.as_h?).try(&.["lock_timeout"]?)
      native = if marked = non_string_param("lock_timeout")
                 marked
               elsif !raw.as_s?
                 raw
               end
      if native
        case v = native.raw
        when Bool, Int64, Int32
          return nil
        when Float64
          return nil if v.finite? && v == v.trunc
          return package_lock_timeout_error("float", v.to_s)
        when Nil
          return package_lock_timeout_error("NoneType", "None")
        when Array(JSON::Any)
          return package_lock_timeout_error("list", package_python_repr(native))
        when Hash(String, JSON::Any)
          return package_lock_timeout_error("dict", package_python_repr(native))
        else
          return nil
        end
      end
      text = raw.as_s?
      return nil if text.nil? || text.strip.matches?(/\A[+-]?\d+\z/)
      package_lock_timeout_error("str", "'#{text}'")
    end

    private def package_lock_timeout_error(type_name : String, shown : String) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "argument 'lock_timeout' is of type #{type_name} and we were unable to convert to int: " \
             "\"#{shown}\" cannot be converted to an int"
      )
    end

    private def package_python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil                     then "None"
      when Bool                    then raw ? "True" : "False"
      when String                  then "'#{raw}'"
      when Array(JSON::Any)        then "[#{raw.map { |item| package_python_repr(item) }.join(", ")}]"
      when Hash(String, JSON::Any) then "{#{raw.map { |k, v| "'#{k}': #{package_python_repr(v)}" }.join(", ")}}"
      else                              raw.to_s
      end
    end

    private def package_rpm_state_rejection : PluginResult?
      return nil unless @params.has_key?("state")
      got = if explicit_null_param?("state")
              "None"
            else
              @params["state"]? || ""
            end
      return nil if %w[absent installed latest present removed].includes?(got)
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "value of state must be one of: absent, installed, latest, present, removed, got: #{got}"
      )
    end

    private def package_rpm_unsupported_rejection : PluginResult?
      dnf_supported = {"allow_downgrade", "allowerasing", "autoremove", "bugfix",
                       "cacheonly", "conf_file", "disable_excludes", "disable_gpg_check",
                       "disable_plugin", "disablerepo", "download_dir", "download_only",
                       "enable_plugin", "enablerepo", "exclude",
                       "install_weak_deps", "installroot", "list", "lock_timeout",
                       "name", "best", "nobest", "releasever", "security", "skip_broken",
                       "sslverify", "state", "update_cache", "update_only",
                       "validate_certs", "use_backend", "expire-cache", "pkg"}
      internal = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment"}
      unsupported = @params.keys.reject { |k| dnf_supported.includes?(k) || internal.includes?(k) || k.starts_with?("_") || k == "use" }
      return nil if unsupported.empty?
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Unsupported parameters for (ansible.legacy.dnf) module: #{unsupported.sort.join(", ")}. " \
             "Supported parameters include: " \
             "allow_downgrade, allowerasing, autoremove, best, bugfix, cacheonly, conf_file, disable_excludes, " \
             "disable_gpg_check, disable_plugin, disablerepo, download_dir, download_only, enable_plugin, " \
             "enablerepo, exclude, install_weak_deps, installroot, list, lock_timeout, " \
             "name, nobest, releasever, security, skip_broken, sslverify, state, update_cache, update_only, " \
             "use_backend, validate_certs (expire-cache, pkg)."
      )
    end

    private def package_rpm_space_separated_rejection(names : Array(String)) : PluginResult?
      return nil unless names.any? { |name| name.includes?(' ') && !name.includes?('@') && !name.includes?('>') && !name.includes?('<') && !name.includes?('=') }
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "It appears that a space separated string of packages was passed in as an argument. To operate on several packages, pass a comma separated string of packages or a list of packages."
      )
    end

    private def package_rpm_autoremove_rejection : PluginResult?
      return nil unless true?(@params["autoremove"]?)
      state = @params["state"]?
      return nil if state.nil? || state == "absent"
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Autoremove should be used alone or with state=absent",
        results: [] of String,
        key_order: ["results", "failed", "msg", "changed"]
      )
    end

    # A request whose specs are ALL already installed is not an early ok:
    # Ansible's dnf module builds its Base and fill_sack()s every enabled
    # repo before resolving anything, so an unloadable repo fails the task
    # with libdnf's bare metadata msg even in --check (issue #1019). The
    # probe is that metadata load and resolution and nothing more: dnf.py
    # never upgrades an already-installed spec under present, so --nobest
    # pins the empty resolution, and tsflags=test keeps an unexpectedly
    # non-empty resolution from touching the host. Its failure parser is the
    # ordinary install path's, so every failure shape reports like the
    # install this request never needed.
    private def dnf_present_noop_probe_failure(name : String, shell_pkg : String, names : Array(String)) : PluginResult?
      gpg_opt = dnf_gpg_option
      probe = package_dnf_exec(
        "dnf install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options(goal_filters: false)} --nobest --setopt=tsflags=test #{shell_pkg} || " \
        "yum install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options(goal_filters: false)} --nobest --setopt=tsflags=test #{shell_pkg}"
      )
      return nil if probe[:exit_code] == 0
      if (probe[:stdout] + "\n" + probe[:stderr]).includes?("There are no enabled repositories")
        return nil
      end
      dnf_install_failure_result(name, probe, names)
    end

    # Ansible's dnf module resolves the whole transaction before its
    # check-mode stop, so a goal the solver can't satisfy fails under
    # --check like the real install (issue #1050). probe_cmd is the real
    # install/upgrade compound with --assumeno standing in for the
    # check-mode stop: the goal marks and depsolves, then aborts at the
    # confirmation prompt before any download or transaction step can
    # touch the host. Only a failure class the real run's parser reports
    # surfaces here - the abort and any output none of them claims is a
    # resolvable goal, never an invented failure.
    private def dnf_check_mode_resolve_probe(name : String, probe_cmd : String, names : Array(String), gpg_opt : String) : NamedTuple(pending: Bool, failure: PluginResult?)
      probe = package_dnf_exec(probe_cmd)
      # --assumeno never prompts when the goal resolves to dnf's empty
      # transaction, so exit 0 is real's "Nothing to do" no-op - e.g. a
      # repo-named spec an installed package already Provides:
      # (`mariadb-server` beside an installed MariaDB-server). Real's
      # --check reports ok there; only a goal with work to do aborts with
      # "Operation aborted." (rc 1).
      return {pending: false, failure: nil} if probe[:exit_code] == 0
      output = probe[:stdout] + "\n" + probe[:stderr]
      local_files = names.select { |pkg| local_rpm_file?(pkg) }
      unless gpg_validation_failure_msg(output, names) || depsolve_failure_msg(output) ||
             repo_metadata_failure_msg(output) || group_not_available_msg(output) ||
             local_rpm_load_failure_result(output, local_files) ||
             download_failure_msg(output) || commandline_key_failure_msg(output) ||
             blanket_error_failure_msg(output) ||
             parse_dnf_install_failures(probe[:stdout], probe[:stderr], names)
        return {pending: true, failure: nil}
      end
      failure = dnf_depsolve_retry_failure(probe, names, gpg_opt) ||
                dnf_install_failure_result(name, probe, names)
      {pending: true, failure: failure}
    end

    # The failure shape real ansible's dnf module reports for a transaction
    # that couldn't install some requested specs: the canned msg with one
    # deduped `failures` entry per unresolvable spec and no stderr key -
    # the raw stderr dump only fits outputs nothing parses. Shared by the
    # "present" and "latest" branches because ansible fails them identically.
    private def dnf_install_failure_result(name : String, install_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), names : Array(String)) : PluginResult
      # Issue #329: ansible's dnf module validates the signature of a
      # downloaded rpm BEFORE the transaction and fails with "Failed to
      # validate GPG signature for <nevra>: <key error>". That check raises
      # before any per-spec failure is recorded, so the dict has no stderr
      # and no failures key - only results [] and rc 1 (issue #980).
      if (install_result[:stdout] + "\n" + install_result[:stderr]).includes?("There are no enabled repositories")
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG,
          include_empty_msg: true,
          failures: names.map { |pkg| "No package #{pkg} available." },
          results: [] of String,
          rc: install_result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_INSTALL_FAILURE_ORDER
        )
      end
      if gpg_msg = gpg_validation_failure_msg(install_result[:stdout] + "\n" + install_result[:stderr], names)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: gpg_msg,
          results: [] of String,
          rc: 1,
          key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
        )
      end
      # A depsolve failure ("Problem: ..." block) matches none of the
      # parse_dnf_install_failures lines, so it used to fall through to the
      # raw stderr dump with the Problem block duplicated. Real ansible's
      # depsolve catch reports the whole block once as msg with no
      # per-spec failures recorded, leaving failures out entirely: changed,
      # msg, rc, results (issues #216, #989; #2216 for a group result).
      if depsolve_msg = depsolve_failure_msg(install_result[:stdout] + "\n" + install_result[:stderr])
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: depsolve_msg,
          results: dnf_transaction_probe_results(names),
          rc: install_result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_EMPTY_FAILURE_ORDER
        )
      end
      # A repo-metadata download failure matches none of the
      # parse_dnf_install_failures lines either: real reports libdnf's
      # "Failed to download metadata for repo ..." text, results [], rc 1,
      # and neither stderr nor failures (issue #267).
      if metadata_msg = repo_metadata_failure_msg(install_result[:stdout] + "\n" + install_result[:stderr])
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: metadata_msg,
          results: [] of String,
          rc: install_result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
        )
      end
      # An unknown group spec fails as "No group <spec> available.",
      # msg/results/rc only, not the raw-dump fallback (issue #958).
      if group_msg = group_not_available_msg(install_result[:stdout] + "\n" + install_result[:stderr])
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: group_msg,
          results: [] of String,
          rc: install_result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
        )
      end
      # An existing local .rpm file dnf cannot parse reaches ansible's
      # dnf module as the remote-rpm wrap (see DnfInstallFailures);
      # package: dispatches to that same module on an RPM host (issue #3030).
      local_files = names.select { |pkg| local_rpm_file?(pkg) }
      if failure = local_rpm_load_failure_result(install_result[:stdout] + "\n" + install_result[:stderr], local_files)
        return failure
      end
      # A failed transaction test names the conflicting files rather than
      # a missing spec, reported once without the CLI's "Error: " prefix
      # (issue #1729).
      if transaction_failure = transaction_test_failure_result(
           install_result[:stdout] + "\n" + install_result[:stderr], install_result[:exit_code])
        return transaction_failure
      end
      # A transaction that resolved and then failed while rpm ran it (a
      # package's scriptlet exiting nonzero) reports the transaction's own
      # output in `failures` and the resolved install set in `results`
      # under the canned msg (issue #2425).
      if scriptlet_failure = failed_transaction_result(install_result[:stdout], install_result[:stderr], install_result[:exit_code])
        return scriptlet_failure
      end
      if failures = parse_dnf_install_failures(install_result[:stdout], install_result[:stderr], names)
        # Ansible checks the unresolvable specs off into `failures` and
        # STILL depsolves the survivors, so this failure carries the whole
        # would-transaction in `results` (issues #1038, #1020). Entries
        # come from the dnf-marking replay (see DnfTransactionProbe); an
        # empty probe answer keeps the historical empty list.
        PluginResult.new(
          changed: false,
          failed: true,
          msg: PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG,
          include_empty_msg: true,
          failures: failures,
          results: dnf_transaction_probe_results(names),
          rc: install_result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_INSTALL_FAILURE_ORDER
        )
      else
        # Issue #3028: ansible's dnf module reports failure classes its own
        # handlers do not claim - a download failure ("Failed to download
        # packages: <errmap>" with resolved results) or a blanket libdnf
        # exception - through its own fail_json shapes, never a raw stderr
        # dump under an invented msg. Only unclaimed output keeps that dump.
        if last_resort = last_resort_failure_result(
             install_result[:stdout] + "\n" + install_result[:stderr], install_result[:exit_code], -> { dnf_transaction_probe_results(names) })
          return last_resort
        end
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to install #{name}: #{install_result[:stderr]}",
          stderr: install_result[:stderr]
        )
      end
    end

    # Issue #321: real's dnf module checks off every spec no repo can name
    # into its failures list FIRST and then STILL depsolves the survivors -
    # a DepsolveError there fails the task with the depsolve msg AND the
    # per-spec failures list. This compound's CLI aborts at the missing
    # spec instead, so the Problem block is hunted out by stripping the
    # missing specs and re-running with --assumeno. nil when nothing was
    # stripped / everything stripped / the survivors re-resolve clean.
    private def dnf_depsolve_retry_failure(install_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), names : Array(String), gpg_opt : String) : PluginResult?
      failures = parse_dnf_install_failures(install_result[:stdout], install_result[:stderr], names) || return nil
      remaining = specs_without_missing(names, failures)
      return nil if remaining.empty? || remaining.size == names.size
      retry_pkg = dnf_pkg_tokens(remaining)
      retry_result = package_dnf_exec(
        "dnf install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{retry_pkg} || " \
        "yum install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{retry_pkg}"
      )
      depsolve_msg = depsolve_failure_msg(retry_result[:stdout] + "\n" + retry_result[:stderr]) || return nil
      PluginResult.new(
        changed: false,
        failed: true,
        msg: depsolve_msg,
        failures: failures,
        results: dnf_transaction_probe_results(names),
        rc: install_result[:exit_code],
        key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_FAILURE_ORDER
      )
    end

    # A shell glob spec - dnf's own package-argument pattern syntax.
    private def dnf_glob_spec?(spec : String) : Bool
      spec.includes?('*') || spec.includes?('?') || spec.includes?('[')
    end

    # Per-name resolution of the requested specs against the host:
    #
    # - Try a plain `rpm -q <name>` first - matches both a bare name and a
    #   NEVRA-style "name-version" specifier - queried in the full-NEVRA
    #   queryformat. Fall back to `--whatprovides` (a Provides:/capability
    #   lookup) only for a VIRTUAL package name, which `rpm -q <name>`
    #   never has its own entry for. `--whatprovides` alone regresses the
    #   NEVRA case, so both checks are needed.
    # - Never let a Provides: hit stand in for a name the repos carry
    #   themselves (issue #280): Ansible hands `name:` to python-dnf
    #   untouched, which resolves it to the repo package of that exact
    #   name. A same-name repo row means not-installed so the install batch
    #   runs and dnf reports its own failure; a purely virtual name has no
    #   repo row and keeps the fallback.
    # - A capability spec (issue #907) is a legitimate install target (see
    #   dnf_available_provides_nevra).
    #
    # A URL/local-path spec is never looked up this way and always proceeds
    # to the transaction, like a group the comps metadata can't confirm.
    private def classify_dnf_names(names : Array(String)) : NamedTuple(statuses: Hash(String, DnfSpecResolution), installed: Hash(String, String), available: Hash(String, String))
      statuses = Hash(String, DnfSpecResolution).new
      installed = Hash(String, String).new
      available = Hash(String, String).new

      # Batched probes (issue #904): resolve the whole `name:` list in one
      # depsolve shape - RPM database side in one round trip, repo rows in
      # one dnf invocation; only a spec the batch framing cannot carry (a
      # glob) keeps the per-spec path.
      batchable = names.select { |pkg| rpm_probe_batchable?(pkg) }.to_set
      probes = rpm_spec_probes(batchable.to_a, DNF_NEVRA_QF)
      repo_rows = dnf_repo_rows(batchable.reject { |pkg| probes[pkg]?.try(&.[:installed]) || false }.to_a)

      names.each do |pkg|
        if url_or_file?(pkg)
          statuses[pkg] = DnfSpecResolution::Available
          available[pkg] = pkg
        elsif pkg.starts_with?('@')
          if dnf_group_installed?(pkg)
            statuses[pkg] = DnfSpecResolution::Installed
            installed[pkg] = pkg
          else
            statuses[pkg] = DnfSpecResolution::Available
            available[pkg] = pkg
          end
        else
          has_glob = dnf_glob_spec?(pkg)
          probe = batchable.includes?(pkg) ? probes[pkg]? : nil
          if probe.nil?
            classify_dnf_name_individually(pkg, has_glob, statuses, installed, available)
          elsif probe[:installed]
            statuses[pkg] = DnfSpecResolution::Installed
            installed[pkg] = probe[:nevra] unless probe[:nevra].empty?
          elsif row = repo_rows.find { |candidate| rpm_repo_row_matches?(candidate[0], pkg) }
            statuses[pkg] = DnfSpecResolution::Available
            available[pkg] = row[1]
          elsif probe[:provides]
            statuses[pkg] = DnfSpecResolution::Virtual
          elsif !@check_mode
            # Only the check-mode branches read Available-vs-Missing for a
            # spec this host neither has nor provides: the install
            # transaction resolves it either way. The repo-wide provides
            # probe is a full dnf CLI startup per unresolvable name, which
            # pushed async poll loops over a 5s boundary (issue #1217).
            statuses[pkg] = DnfSpecResolution::Missing
          elsif (provides_nevra = dnf_available_provides_nevra(pkg))
            statuses[pkg] = DnfSpecResolution::Available
            available[pkg] = provides_nevra
          else
            statuses[pkg] = DnfSpecResolution::Missing
          end
        end
      end
      {statuses: statuses, installed: installed, available: available}
    end

    # The per-spec probe chain #classify_dnf_names keeps for a spec the
    # batched framing cannot carry (a glob, whose row listing would be the
    # whole archive, or anything with a newline).
    #
    # A glob spec skips the repo-row probe, exactly as this check always
    # did (`dnf list --available '*'` would list every package in the
    # archive) - an unmatched glob keeps the transaction proceeding (the
    # real install either matches or fails on its own) instead of a
    # missing-spec failure no plain name is involved in.
    private def classify_dnf_name_individually(pkg : String, has_glob : Bool, statuses : Hash(String, DnfSpecResolution), installed : Hash(String, String), available : Hash(String, String)) : Nil
      rpm_probe = remote_exec("rpm -q --qf '#{DNF_NEVRA_QF}' #{shell_single_quote(pkg)}")
      if rpm_probe[:exit_code] == 0
        statuses[pkg] = DnfSpecResolution::Installed
        nevra = rpm_probe[:stdout].strip
        installed[pkg] = nevra if !nevra.empty? && !nevra.includes?('\n')
        return
      end

      if !has_glob
        available_probe = remote_exec("dnf -q list --available #{shell_single_quote(pkg)} 2>/dev/null || yum -q list --available #{shell_single_quote(pkg)} 2>/dev/null")
        row = dnf_check_update_rows(available_probe[:stdout]).first?
        if available_probe[:exit_code] == 0
          statuses[pkg] = DnfSpecResolution::Available
          available[pkg] = row ? row[1] : pkg
          return
        end
      end

      if remote_exec("rpm -q --whatprovides #{shell_single_quote(pkg)}")[:exit_code] == 0
        statuses[pkg] = DnfSpecResolution::Virtual
      elsif has_glob
        statuses[pkg] = DnfSpecResolution::Available
        available[pkg] = pkg
      elsif !@check_mode
        # Same check-mode-only repo probe as classify_dnf_names' batch
        # path (issue #1217): the install transaction resolves the spec.
        statuses[pkg] = DnfSpecResolution::Missing
      elsif (provides_nevra = dnf_available_provides_nevra(pkg))
        statuses[pkg] = DnfSpecResolution::Available
        available[pkg] = provides_nevra
      else
        statuses[pkg] = DnfSpecResolution::Missing
      end
    end

    # The `dnf list --available` rows for a whole list of specs in ONE
    # invocation (issue #904). A batch answers rc 0 when ANY spec matched,
    # so each spec's verdict comes from the rows' own package names. The
    # `yum` fallback only runs when dnf answered nothing at all: on every
    # host where both exist, yum IS dnf.
    private def dnf_repo_rows(specs : Array(String)) : Array({String, String})
      return [] of {String, String} if specs.empty?
      quoted = dnf_pkg_tokens(specs)
      result = remote_exec("dnf -q list --available #{quoted} 2>/dev/null || yum -q list --available #{quoted} 2>/dev/null")
      dnf_check_update_rows(result[:stdout])
    end

    # The installed NEVRA rpm names for one package, epoch included (see
    # DNF_NEVRA_QF). Falls back to the spec when rpm cannot name it.
    private def dnf_installed_nevra(pkg : String) : String
      result = remote_exec("rpm -q --qf '#{DNF_NEVRA_QF}' #{shell_single_quote(pkg)}")
      out = result[:stdout].strip
      result[:exit_code] == 0 && !out.empty? && !out.includes?('\n') ? out : pkg
    end

    # Every installed NEVRA a glob spec matches, epoch included - the
    # expansion ansible's dnf module gets from base.remove(), which marks
    # each installed package whose name the pattern matches (live-verified
    # on Rocky 9: `name: "nmap*" state: absent` removes and reports both
    # nmap and nmap-ncat).
    #
    # `rpm -q <glob>` cannot answer it: rpm pattern-matches the installed
    # database only for `rpm -qa`, and `rpm -q 'nmap*'` prints "package
    # nmap* is not installed" and exits 1 even on a host with nmap
    # installed - which is why a wildcard removal never reached dnf.
    private def dnf_installed_glob_nevras(spec : String) : Array(String)
      result = remote_exec("rpm -qa --qf '#{DNF_NEVRA_QF}\\n' #{shell_single_quote(spec)}")
      return [] of String if result[:exit_code] != 0
      result[:stdout].each_line.map(&.strip).reject(&.empty?).to_a
    end

    # What a `state: absent` request removes and the results entries to
    # report for it: one "Removed: <nevra>" per installed RPM (every match
    # for a glob, see dnf_installed_glob_nevras), the spec text itself when
    # rpm cannot name it, and none for the Virtual specs whose removal the
    # transaction still attempts. `matched` names the specs that produced a
    # removal entry, so the caller reports every other spec as "No match
    # for argument: <spec>".
    private def dnf_absent_removal_plan(names : Array(String), statuses : Hash(String, DnfSpecResolution), installed : Hash(String, String)) : NamedTuple(targets: Array(String), removed: Array(String), matched: Set(String))
      targets = [] of String
      removed = [] of String
      matched = Set(String).new
      names.each do |pkg|
        case statuses[pkg]?
        when DnfSpecResolution::Installed
          targets << pkg
          matched << pkg
          removed << "Removed: #{installed[pkg]? || pkg}"
        when DnfSpecResolution::Virtual
          targets << pkg
        else
          matches = dnf_glob_spec?(pkg) ? dnf_installed_glob_nevras(pkg) : [] of String
          next if matches.empty?
          targets << pkg
          matched << pkg
          matches.each { |nevra| removed << "Removed: #{nevra}" }
        end
      end
      {targets: targets, removed: removed.sort!, matched: matched}
    end

    # A `dnf list`/`dnf check-update` package row ("tar.x86_64
    # 2:1.34-13.el9_8 baseos", aligned columns or single spaces) parsed
    # into {name, nevra} - the NEVRA spelling the dnf module's own
    # results entries carry, epoch included. Section headers
    # ("Available Packages") and cache-timestamp notices never
    # shape-match and are skipped.
    private def dnf_list_row(line : String) : {String, String}?
      tokens = line.strip.split
      return nil unless tokens.size >= 2
      name_arch = tokens[0]
      dot_index = name_arch.rindex('.') || return nil
      name = name_arch[0...dot_index]
      arch = name_arch[(dot_index + 1)..]
      return nil if name.empty? || arch.empty? || !arch.matches?(/\A[A-Za-z0-9_]+\z/)
      evr = tokens[1]
      return nil unless evr.matches?(/\A(\d+:)?\d[^\s]*-[^\s]+\z/)
      # Some listings put the epoch in the name column (`1:foo.x86_64`).
      if (colon = name.index(':')) && !name[0...colon].empty? && name[0...colon].chars.all?(&.ascii_number?)
        name = name[(colon + 1)..]
      end
      {name, "#{name}-#{evr}.#{arch}"}
    end

    private def dnf_check_update_rows(output : String) : Array({String, String})
      output.each_line.compact_map { |line| dnf_list_row(line) }.to_a
    end

    # The newest NEVRA the repos satisfy a capability spec with (issue #907).
    # `dnf list --available` only answers package NAMES, and
    # `rpm -q --whatprovides` only sees installed providers, so an
    # available-but-uninstalled capability fell through to Missing in
    # check mode. `dnf provides` is dnf's own provides-aware query and
    # exits 1 for a spec nothing provides.
    private def dnf_available_provides_nevra(spec : String) : String?
      result = remote_exec("dnf -q provides #{shell_single_quote(spec)} 2>/dev/null || yum -q provides #{shell_single_quote(spec)} 2>/dev/null")
      return nil if result[:exit_code] != 0
      # dnf lists a provider's versions ascending, so the last row is
      # the newest - the release the transaction would pick.
      nevra = nil
      result[:stdout].each_line do |line|
        row = dnf_provides_row_nevra(line)
        nevra = row if row
      end
      nevra
    end

    # The NEVRA a `dnf provides` row names ("perl-DBI-1.643-9.el9.x86_64
    # : A database access API for perl"), or nil for the block headers
    # sharing that line shape ("Repo : appstream", "Provide : perl(DBI)
    # = 1.643", "Matched from:").
    private def dnf_provides_row_nevra(line : String) : String?
      m = line.match(/\A(\S+-\S+-\S+\.[A-Za-z0-9_]+)\s+:\s/) || return nil
      m[1]
    end

    # A requested spec matches a check-update row when both name the same
    # package - exact for a plain spec, fnmatch for a glob spec (dnf's
    # own shell-glob semantics for package arguments).
    private def dnf_spec_matches?(spec : String, row_name : String) : Bool
      if dnf_glob_spec?(spec)
        pattern = Regex.escape(spec).gsub("\\*", ".*").gsub("\\?", ".")
        Regex.new("\\A#{pattern}\\z").matches?(row_name)
      else
        spec == row_name
      end
    end

    # The dnf module's check-mode result shape: rc 0 and `results` naming
    # every RPM the transaction WOULD have touched, with DNF_CHECK_MODE_MSG
    # - or the ordinary no-op shape when nothing would change. A real run's
    # empty transaction uses the same exit_json(**response) shape
    # (issue #1243); playbooks reading result.results rely on it (issue #753).
    private def dnf_check_mode_transaction_result(changed : Bool, results : Array(String)) : PluginResult
      PluginResult.new(
        changed: changed,
        failed: false,
        msg: changed ? DNF_CHECK_MODE_MSG : "Nothing to do",
        results: results,
        rc: 0,
        key_order: DNF_RESPONSE_ORDER
      )
    end

    private def dnf_real_transaction_result(changed : Bool, results : Array(String)) : PluginResult
      PluginResult.new(
        changed: changed,
        failed: false,
        msg: changed ? "" : "Nothing to do",
        include_empty_msg: true,
        results: results,
        rc: 0,
        key_order: DNF_RESPONSE_ORDER
      )
    end

    # The check-mode planning facts the present/latest branches share for
    # rpm-file specs: real's "Installed <filename>" results entries, one per
    # local file spec in `name:` order, appended whether or not the
    # transaction has anything else to do (issue #844), and the specs that
    # still enter the plan - a file whose own header NEVRA is already
    # installed resolves to dnf's empty transaction and drops out.
    #
    # A remote URL drops out on the same verdict (issue #1973); it owns no
    # file_entries row because real's entry names the random fetch temp
    # path, which this engine does not invent.
    #
    # noop_specs are those dropped specs; their caller still owes real's
    # fill_sack metadata load before reporting the no-op (issue #2474).
    private def dnf_check_mode_file_plan(names : Array(String)) : NamedTuple(file_entries: Array(String), pending_specs: Array(String), noop_specs: Array(String))
      noop_files = names.select { |pkg| rpm_file_spec?(pkg) && rpm_file_already_installed?(pkg) }
      file_entries = names.select { |pkg| local_rpm_file?(pkg) }.map { |pkg| "Installed #{pkg.strip}" }
      {file_entries: file_entries, pending_specs: names - noop_files, noop_specs: noop_files}
    end

    # One "Installed: <nevra>" entry for a spec the transaction would
    # install. A local rpm FILE names its own header NEVRA - real's
    # entry is the package the file resolves to, never the path
    # (live-verified vs 2.15.13: `package: name:
    # /tmp/tmux-3.2a-5.el9.x86_64.rpm state: present` under --check
    # reports results ["Installed /tmp/tmux-3.2a-5.el9.x86_64.rpm",
    # "Installed: tmux-3.2a-5.el9.x86_64"]). Anything else keeps the
    # resolved available NEVRA (or the bare spec when nothing else
    # names it).
    private def dnf_check_mode_install_entry(pkg : String, available_nevras : Hash(String, String)) : String
      if local_rpm_file?(pkg)
        nevra = rpm_file_header_nevra(pkg)
        return "Installed: #{nevra}" if nevra
      end
      "Installed: #{available_nevras[pkg]? || pkg}"
    end

    # The failure shape real's dnf module reports when a requested spec
    # resolves to nothing - in CHECK mode too, where the transaction
    # resolution fails the task exactly like the real install would
    # (live-verified vs ansible-core 2.19.11 on Rocky 9). Same per-spec
    # canned wording and key order dnf_install_failure_result emits.
    private def dnf_missing_spec_failure(missing : Array(String), names : Array(String)) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG,
        include_empty_msg: true,
        failures: missing.map { |pkg| "No package #{pkg} available." },
        # Same `results` computation as the install path's canned shape
        # (issue #1020) - real's fail_json carries whatever
        # response['results'] holds at its raise, which is the resolved
        # transaction's entries when the survivors resolve to one.
        results: dnf_transaction_probe_results(names),
        rc: 1,
        key_order: PluginHelpers::DnfInstallFailures::DNF_INSTALL_FAILURE_ORDER
      )
    end

    # An empty name segment the RPM family does NOT collapse (`name: ","`,
    # `name: "bash,"`, `name: ["", "bash"]`): real's dnf module marks the
    # empty spec, libdnf answers "No match for argument", and the module
    # raises with one entry per empty spec before its transaction resolves
    # anything - so `results` stays empty while a resolvable sibling name
    # is requested (live-verified vs ansible-core 2.21.6 on Rocky 9:
    # `{"msg": "Failed to install some of the specified packages",
    # "failures": [" No match for argument"], "results": [], "rc": 1}`,
    # the entry keeping the script's own leading space because the
    # sanitizer only rewrites the "no package matched"/"No match for
    # argument:" wordings).
    private def dnf_empty_segment_failure(names : Array(String)) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG,
        include_empty_msg: true,
        failures: names.select(&.empty?).map { " No match for argument" },
        results: dnf_transaction_probe_results(names),
        rc: 1,
        key_order: PluginHelpers::DnfInstallFailures::DNF_INSTALL_FAILURE_ORDER
      )
    end

    # Handle DNF/YUM package management
    #
    # Ansible's `package:` action plugin dispatches to the dnf module on a
    # dnf host, so a `://` name reaches the same fetch_file staging every
    # other dnf entry point performs - the local path it produces is the
    # file dnf names in "Public key for <file> is not installed" (issue
    # #2468). The staged copy replaces the URL only on the COMMAND line;
    # `names` stays the parsed specs, because the classification probes and
    # the registered `results` entries speak about the specs the playbook
    # asked for.
    private def handle_dnf(name : String, state : String, names : Array(String)) : PluginResult
      with_staged_remote_rpms(names) do |local_names|
        handle_dnf_staged(name, state, names, dnf_pkg_tokens(local_names))
      end
    end

    # Per-element shell quoting for the actual package-manager command
    # line - each element quoted as its own atomic token, since a
    # legit element can itself contain a space (dnf's
    # `@Development tools` group syntax).
    private def dnf_pkg_tokens(names : Array(String)) : String
      names.map { |pkg| shell_single_quote(pkg) }.join(" ")
    end

    private def handle_dnf_staged(name : String, state : String, names : Array(String), pkg_tokens : String) : PluginResult
      if failure = dnf_config_precheck_failure
        return failure
      end
      # Check each name individually (not `rpm -q #{name}` combined) so one
      # installed package can't mask another that isn't. A URL/local-path
      # `name:` is never checked this way: `rpm -q <url-or-path>` treats a
      # URL/path as a PACKAGE FILE and reports its embedded NEVRA with exit
      # 0 regardless of whether it is installed, which silently skipped the
      # real `dnf install`. Matches dnf.cr's own `url_or_file?`-gated
      # handling. The classification is captured into per-name maps so the
      # check-mode result builders can reuse the same probes instead of
      # re-running them.
      dnf_resolution = classify_dnf_names(names)
      installed_status = dnf_resolution[:statuses]
      installed_nevras = dnf_resolution[:installed]
      available_nevras = dnf_resolution[:available]
      is_installed = names.all? do |pkg|
        status = installed_status[pkg]?
        status == DnfSpecResolution::Installed || status == DnfSpecResolution::Virtual
      end
      shell_pkg = pkg_tokens

      if true?(@params["update_only"]?) && (state == "present" || state == "latest")
        if pr = dnf_transaction_probe_results_optional(names, state)
          changed = pr.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
          if @check_mode
            return dnf_check_mode_transaction_result(changed, pr)
          end
          if changed
            upgrade_names = names.select { |pkg| installed_status[pkg]?.in?(DnfSpecResolution::Installed, DnfSpecResolution::Virtual) }
            unless upgrade_names.empty?
              gpg_opt = dnf_gpg_option
              tokens = dnf_pkg_tokens(upgrade_names)
              up = package_dnf_exec("dnf upgrade -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} #{tokens} || yum upgrade -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} #{tokens}")
              if up[:exit_code] != 0
                return dnf_install_failure_result(name, up, names)
              end
            end
          end
          return dnf_real_transaction_result(changed, pr)
        end
      end

      case state
      when "present"
        if @check_mode
          # Real's check-mode result carries the dnf module's own response
          # shape - rc 0 and `results` naming every RPM the transaction
          # WOULD have installed, or the ordinary "Nothing to do" no-op
          # when every spec is already satisfied (issue #753). An
          # unresolvable spec fails in check mode exactly like the real
          # install: the module's transaction resolution runs before any
          # check-mode stop.
          missing = names.select { |pkg| installed_status[pkg]? == DnfSpecResolution::Missing }
          # The file-plan comments carry the whole issue #781/#844/#1187
          # story: an already-installed rpm FILE is a no-op, and every
          # file spec keeps real's "Installed <filename>" entry.
          plan = dnf_check_mode_file_plan(names)
          # An rpm FILE spec the plan classified out still went through
          # real's fill_sack(): dnf.py fetch_file()s the name and hands the
          # LOCAL file to base.add_remote_rpms only after every enabled
          # repo's metadata loaded, so a converged host can still fail
          # --check on an unloadable repo (issue #2474). Only the metadata
          # verdict surfaces, so a host whose repos all load keeps the ok
          # no-op (issue #781).
          unless plan[:noop_specs].empty?
            if failure = dnf_fill_sack_metadata_failure
              return failure
            end
          end
          results = plan[:pending_specs].select { |pkg| installed_status[pkg]? == DnfSpecResolution::Available }
            .map { |pkg| dnf_check_mode_install_entry(pkg, available_nevras) }.sort!
          # The noop probe (issue #1019's metadata load) models real
          # resolving an already-satisfied request; mirror rpm_package's
          # gate - only installed plain-name specs get it, the file specs
          # classified out above had theirs just now.
          resolved = plan[:pending_specs].all? do |pkg|
            status = installed_status[pkg]?
            status == DnfSpecResolution::Installed || status == DnfSpecResolution::Virtual
          end
          plain_installed = plan[:pending_specs].any? do |pkg|
            !url_or_file?(pkg) &&
              (installed_status[pkg]? == DnfSpecResolution::Installed || installed_status[pkg]? == DnfSpecResolution::Virtual)
          end
          if resolved && plain_installed
            failure = dnf_present_noop_probe_failure(name, shell_pkg, names)
            return failure if failure
          end
          # A pending transaction resolves before the check-mode stop,
          # like the noop probe above (issue #1050's curl-vs-curl-minimal
          # Depsolve Error fails the task under --check on real ansible).
          # A batch the CLI aborts at for a missing spec still depsolves
          # its survivors through the retry chain, matching real's
          # mark-then-resolve order (issue #321).
          unless results.empty?
            gpg_opt = dnf_gpg_option
            probe = dnf_check_mode_resolve_probe(name,
              "dnf install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{shell_pkg} || " \
              "yum install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{shell_pkg}",
              names, gpg_opt)
            failure = probe[:failure]
            return failure if failure
            # The goal resolves to dnf's empty transaction: a spec the
            # repo list names can still be satisfied by an installed
            # package's Provides: (MariaDB-server provides both
            # `mariadb-server` and `mariadb-server-utils` while AppStream
            # lists same-named packages), so real's --check is the
            # ordinary "Nothing to do" no-op, not a would-install plan.
            return dnf_check_mode_transaction_result(false, plan[:file_entries]) unless probe[:pending]
          end
          unless missing.empty?
            # ansible's fill_sack() fails the task before its per-spec
            # "No package X available." failures are ever recorded, so an
            # unloadable repo's metadata msg beats that canned list - the
            # classification probes above answer Missing without ever
            # loading the repo metadata that cannot load here (issue
            # #1031, the role's kubeadm/docker loop items under --check).
            if failure = dnf_fill_sack_metadata_failure
              return failure
            end
            return dnf_missing_spec_failure(missing, names)
          end
          if pr = dnf_transaction_probe_results_optional(names)
            changed = !results.empty? || pr.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
            return dnf_check_mode_transaction_result(changed, pr.empty? ? plan[:file_entries] + results : pr)
          end
          return dnf_check_mode_transaction_result(!results.empty?, plan[:file_entries] + results)
        end
        if is_installed
          if !names.empty?
            failure = dnf_present_noop_probe_failure(name, shell_pkg, names)
            return failure if failure
          end
          # The dnf module's empty transaction exits through
          # exit_json(**response), so a real run on an already-installed
          # spec still registers rc 0 and results [] with msg "Nothing to
          # do" (issue #1243).
          dnf_check_mode_transaction_result(false, [] of String)
        else
          # --setopt=localpkg_gpgcheck=1 unless disable_gpg_check: - see
          # dnf_gpg_option.
          gpg_opt = dnf_gpg_option
          outcome = async_mode? ? nil : dnf_transaction_probe_outcome_optional(names)
          probe_results = if async_mode?
                            nil
                          elsif outcome
                            outcome[:results]
                          else
                            dnf_transaction_probe_results_optional(names)
                          end
          if outcome && !outcome[:changed] && !outcome[:failed_any]
            return dnf_real_transaction_result(false, outcome[:results])
          end
          install_result = package_dnf_exec(
            "dnf install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} #{shell_pkg} || " \
            "yum install -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} #{shell_pkg}"
          )
          if install_result[:exit_code] == 0
            # dnf prints "Nothing to do" when the whole goal resolves to
            # its empty transaction, which is never a change. Two ways a
            # plain name reaches it despite the pre-check: a URL/path
            # `name:` (never queried by the pre-check), and a name the
            # repos list but an installed package already Provides:.
            # Real reports ok, msg "Nothing to do", results [], rc 0;
            # trusting exit 0 alone reported changed on every warm rerun.
            # dnf.cr's shared run_install_batch reaches the same verdict.
            if install_result[:stdout].includes?("Nothing to do")
              results = probe_results || [] of String
              return dnf_real_transaction_result(false, results)
            end
            if pr = probe_results
              return dnf_real_transaction_result(true, pr) unless pr.empty?
            end
            plan = dnf_check_mode_file_plan(names)
            install_entries = plan[:pending_specs].select { |pkg| installed_status[pkg]? == DnfSpecResolution::Available }
              .map { |pkg| dnf_check_mode_install_entry(pkg, available_nevras) }.sort!
            dnf_real_transaction_result(true, plan[:file_entries] + install_entries)
          else
            # Same Ansible-shaped failure the "latest" branch reports -
            # see dnf_install_failure_result for why.
            #
            # Before that canned shape, hunt out #321's combination: the
            # module marks the missing specs then STILL depsolves the
            # rest, so a depsolve failure WITH the missing-spec
            # failures list beats this CLI's missing-spec abort.
            dnf_depsolve_retry_failure(install_result, names, gpg_opt) ||
              dnf_install_failure_result(name, install_result, names)
          end
        end
      when "absent"
        # ansible's fill_sack() fails a removal request on an unloadable
        # repo before its own remove logic runs - in --check too - where
        # this case would otherwise plan (or no-op) the removal from
        # rpm's view alone (issue #1031).
        if failure = dnf_fill_sack_metadata_failure
          return failure
        end
        absent_outcome = dnf_transaction_probe_outcome_optional(names, "absent")
        absent_probe = absent_outcome ? absent_outcome[:results] : dnf_transaction_probe_results_optional(names, "absent")
        if (outcome = absent_outcome) && (depsolve_error = outcome[:depsolve_error])
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: depsolve_error,
            results: outcome[:results],
            rc: 1,
            key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_EMPTY_FAILURE_ORDER
          )
        end
        # What this request removes and how real reports it - see
        # dnf_absent_removal_plan. Real's absent path calls base.remove()
        # for EVERY spec and keeps going when one is a MarkingError ("No
        # match for argument: <spec>" lands in results), so only the
        # INSTALLED half of a mixed list reaches the transaction
        # (issue #2173).
        plan = dnf_absent_removal_plan(names, installed_status, installed_nevras)
        no_match = names.reject { |pkg| plan[:matched].includes?(pkg) }
          .map { |pkg| "No match for argument: #{pkg}" }
        if @check_mode
          # Real's check-mode result (issue #753): "Removed: <installed
          # nevra>" entries for every owned RPM, "No match for argument:
          # <spec>" lines for everything else - dnf's own arg-parse
          # misses lead the transaction's removals in the `results` list,
          # and the msg is the ordinary "Nothing to do" no-op when
          # nothing was owned.
          if pr = absent_probe
            changed = pr.any? { |entry| entry.starts_with?("Removed: ") || entry.starts_with?("Installed: ") }
            return dnf_check_mode_transaction_result(changed, pr.empty? ? no_match + plan[:removed] : pr)
          end
          return dnf_check_mode_transaction_result(!plan[:removed].empty?, no_match + plan[:removed])
        end
        remove_pkg = dnf_pkg_tokens(plan[:targets])
        if plan[:targets].empty?
          results = if pr = absent_probe
                      pr.empty? ? no_match : pr
                    else
                      no_match
                    end
          dnf_real_transaction_result(false, results)
        else
          # Ansible's dnf module sets `conf.clean_requirements_on_remove =
          # autoremove` - False for every plain `state: absent` - while
          # dnf's CLI default erases unneeded dependencies too (issue #2323).
          setopt = true?(@params["autoremove"]?) ? "" : "--setopt=clean_requirements_on_remove=False "
          remove_result = package_dnf_exec("dnf remove -y #{setopt}#{dnf_cli_options} #{remove_pkg} || yum remove -y #{setopt}#{dnf_cli_options} #{remove_pkg}")
          if remove_result[:exit_code] == 0
            results = if pr = absent_probe
                        pr.empty? ? no_match + plan[:removed] : pr
                      else
                        no_match + plan[:removed]
                      end
            dnf_real_transaction_result(true, results)
          elsif lock_failure = malformed_lock_failure_result(remove_result[:stdout] + "\n" + remove_result[:stderr], remove_result[:exit_code])
            lock_failure
          else
            PluginResult.new(
              changed: false,
              failed: true,
              msg: "Failed to remove #{name}: #{remove_result[:stderr]}"
            )
          end
        end
      when "latest"
        wildcard_latest = names == ["*"]
        # Ansible's check-mode twin of the bare upgrade-all goal reads the
        # WHOLE upgrade set, so check-update runs without a name spec; a
        # named spec keeps its own.
        check_arg = wildcard_latest ? "" : " #{shell_pkg}"
        if @check_mode
          # Real's check-mode result (issue #753): check-update rows name
          # each pending upgrade's new NEVRA, and the transaction would also
          # remove the installed one - real reports every "Installed: <new
          # nevra>" first, then every "Removed: <old nevra>". An installed
          # spec with no pending row contributes nothing; unresolvable specs
          # fail like the real install, after the resolution probe below.
          missing = names.select { |pkg| installed_status[pkg]? == DnfSpecResolution::Missing }
          # check-update returns 100 if updates are available. Capture dnf's
          # rc explicitly and only fall through to yum when dnf itself
          # failed; yum's own 100 propagates as the exit code.
          check_update = package_dnf_exec(
            "dnf check-update#{check_arg}; rc=$?; " \
            "if [ $rc -eq 100 ]; then exit 100; fi; " \
            "if [ $rc -ne 0 ]; then yum check-update#{check_arg} || exit $?; fi"
          )
          # ansible's fill_sack() runs before its per-spec resolution, so
          # an unloadable repo's metadata msg - which this check-update
          # just printed - preempts every verdict below (issue #1031:
          # `state: latest` reported "Nothing to do"/missing-spec verdicts
          # where ansible failed on the metadata).
          if metadata_msg = repo_metadata_failure_msg(check_update[:stdout] + "\n" + check_update[:stderr])
            return repo_metadata_failure_result(metadata_msg)
          end
          pending = dnf_check_update_rows(check_update[:stdout])
          installs = [] of String
          removals = [] of String
          # Same file-plan facts as the present branch: an rpm file whose
          # header NEVRA is already installed is a no-op under `state:
          # latest` too, and every local file spec keeps its "Installed
          # <filename>" results entry (issue #844).
          plan = dnf_check_mode_file_plan(names)
          if wildcard_latest
            pending.each do |row_name, new_nevra|
              installs << "Installed: #{new_nevra}"
              removals << "Removed: #{dnf_installed_nevra(row_name)}"
            end
          else
            plan[:pending_specs].each do |pkg|
              case installed_status[pkg]?
              when DnfSpecResolution::Available
                installs << dnf_check_mode_install_entry(pkg, available_nevras)
              when DnfSpecResolution::Installed
                if row = pending.find { |row_name, _| dnf_spec_matches?(pkg, row_name) }
                  installs << "Installed: #{row[1]}"
                  removals << "Removed: #{installed_nevras[pkg]? || pkg}"
                end
              end
            end
          end
          results = installs.sort + removals.sort
          # A pending named goal resolves before the check-mode stop,
          # like the present branch's probe (issue #1050). The wildcard
          # upgrade-all goal keeps its check-update-only modeling (its
          # best=False resolution is pinned by its own harness, issue
          # #299).
          unless results.empty? || wildcard_latest
            probe = dnf_check_mode_resolve_probe(name,
              "dnf install -y#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{shell_pkg} || " \
              "yum install -y#{dnf_allowerasing_option}#{dnf_cli_options} --assumeno #{shell_pkg}",
              names, dnf_gpg_option)
            failure = probe[:failure]
            return failure if failure
          end
          return dnf_missing_spec_failure(missing, names) unless missing.empty?
          if pr = dnf_transaction_probe_results_optional(names, "latest")
            changed = !results.empty? || pr.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
            return dnf_check_mode_transaction_result(changed, pr.empty? ? plan[:file_entries] + results : pr)
          end
          return dnf_check_mode_transaction_result(!results.empty?, plan[:file_entries] + results)
        end

        # Ansible's `package:` delegates to ansible.builtin.dnf, whose dnf.py
        # routes this form through a bare base.upgrade_all() on the Python
        # API; that Base() never reads /etc/dnf/dnf.conf, so conf.best stays
        # False and conflicting updates are dropped. The CLI reads dnf.conf
        # (Rocky ships best=True) and dies with a Depsolve Error the Python
        # path never sees - --nobest reproduces the API's resolution
        # (issue #299). gpg_opt carries the same forcing as dnf_gpg_option.
        latest_outcome = async_mode? ? nil : dnf_transaction_probe_outcome_optional(names, "latest")
        latest_probe = if async_mode?
                         nil
                       elsif latest_outcome
                         latest_outcome[:results]
                       else
                         dnf_transaction_probe_results_optional(names, "latest")
                       end
        if latest_outcome && !latest_outcome[:changed] && !latest_outcome[:failed_any]
          return dnf_real_transaction_result(false, latest_outcome[:results])
        end
        update_result = if wildcard_latest
                          gpg_opt = dnf_gpg_option
                          package_dnf_exec(
                            "dnf upgrade -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --nobest || " \
                            "yum upgrade -y #{gpg_opt}#{dnf_allowerasing_option}#{dnf_cli_options} --nobest"
                          )
                        else
                          package_dnf_exec(
                            "dnf install -y#{dnf_allowerasing_option}#{dnf_cli_options} #{shell_pkg} || " \
                            "yum install -y#{dnf_allowerasing_option}#{dnf_cli_options} #{shell_pkg}"
                          )
                        end
        # Real ansible fails `state: latest` for unresolvable specs exactly
        # like `state: present` - a nonzero dnf/yum exit is a failed task,
        # never changed: true.
        return dnf_install_failure_result(name, update_result, names) if update_result[:exit_code] != 0

        if pr = latest_probe
          changed = pr.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
          return dnf_real_transaction_result(changed, pr)
        end

        # Check if actually updated
        was_updated = !update_result[:stdout].includes?("Nothing to do")

        latest_installs = [] of String
        latest_removals = [] of String
        if was_updated && !wildcard_latest
          names.each do |pkg|
            case installed_status[pkg]?
            when DnfSpecResolution::Available
              latest_installs << dnf_check_mode_install_entry(pkg, available_nevras)
            when DnfSpecResolution::Installed
              latest_installs << "Installed: #{dnf_installed_nevra(pkg)}"
              latest_removals << "Removed: #{installed_nevras[pkg]? || pkg}"
            end
          end
        end
        dnf_real_transaction_result(was_updated, latest_installs.sort + latest_removals.sort)
      else
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Invalid state: #{state}. Must be present, absent, or latest"
        )
      end
    end

    # Handle APT package management
    # Real apt's check-mode simulate exit shape (live-verified 2.19.11 via
    # package: check mode on this apt host): the simulate run's raw
    # stdout/stderr under changed: true, an empty diff object, and the
    # cache pair - with stdout_lines/stderr_lines emitted here so they
    # land between cache_update_time and the executor's failed backfill,
    # exactly where Ansible's registered result shows them.
    private def simulate_result(stdout : String, stderr : String) : PluginResult
      PluginResult.new(
        changed: true,
        failed: false,
        stdout: stdout,
        stderr: stderr,
        diff: JSON.parse("{}"),
        cache_updated: false,
        cache_update_time: apt_cache_mtime(->remote_exec(String)),
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr),
        key_order: %w[changed stdout stderr diff cache_updated cache_update_time stdout_lines stderr_lines]
      )
    end

    # AptDebInstall hook - the .deb dependency pre-install: a
    # noninteractive apt-get install of the resolved dep names behind
    # the lock/implicit-cache retry, changed only when apt's own summary
    # says something was installed. apt.cr keeps its own full-fidelity
    # handle_install; only this shape is needed here.
    private def handle_install(packages : Array(String), _changed : Bool, lock_timeout : Int32, build_dep : Bool = false, fixed_state : Bool = false, deb_deps : Bool = false) : PluginResult
      pkg_list = packages.map { |pkg| Process.quote(pkg) }.join(" ")
      # Ansible's apt module runs apt-get under its module-wide
      # run_command_environ_update (locale chosen by
      # get_best_parsable_locale, see the AptLocale helper), so maintainer
      # scripts never see the host's unsupported LANG=en_US.UTF-8
      # (eddyhub.gnome_shell: dpkg failed here, ok there). The env prefix
      # is execution plumbing only - real Ansible passes these through a
      # dict and its "'%s' failed" msg quotes the bare apt-get command.
      cmd = "#{apt_get_bin} -y #{expand_dpkg_options} install #{pkg_list}".squeeze(' ')
      result = apt_install_with_implicit_cache_retry("#{apt_environment_prefix} #{cmd}", lock_timeout, ->remote_exec(String))
      if result[:exit_code] != 0
        failed_result = PluginResult.new(
          changed: false,
          failed: true,
          msg: "#{cmd.chomp(' ')} failed: #{result[:stderr]}"
        )
        failed_result.extra["stdout"] = JSON::Any.new(result[:stdout])
        failed_result.extra["stderr"] = JSON::Any.new(result[:stderr])
        failed_result.extra["rc"] = JSON::Any.new(result[:exit_code].to_i64)
        return failed_result
      end
      # apt's "0 upgraded, 0 newly installed" summary = a genuine no-op
      # (all deps already installed); unparseable output defaults to
      # had-an-effect, the fail-toward-changed bias apt.cr uses too.
      summary_match = result[:stdout].match(/(\d+) upgraded, (\d+) newly installed/)
      had_effect = summary_match.nil? || summary_match[1] != "0" || summary_match[2] != "0"
      ok_result = PluginResult.new(changed: had_effect, failed: false)
      ok_result.extra["stdout"] = JSON::Any.new(result[:stdout])
      ok_result.extra["stderr"] = JSON::Any.new(result[:stderr])
      ok_result
    end

    # Ansible's package action plugin delegates to apt.py, which resolves
    # every requested name against the apt cache BEFORE apt-get runs and
    # fails with apt.py's own "No package matching 'X' is available" (no
    # stderr key) when a name can't be located. apt-get only surfaces the
    # same miss as non-zero exit with "E: Unable to locate package X", so
    # the install/latest failure branches map that stderr shape onto
    # apt.py's message. Only a requested name counts: a missing dependency
    # keeps the raw "Failed to install" result. Returns the first requested
    # name in list order apt reported missing, nil otherwise (issue #194).
    #
    # The name is the rest of the line, not a `\S+` token: apt's own list
    # split is commas only, so a requested spec may contain a space and
    # apt-get echoes the whole spec in its locate-miss line (issue #2614).
    private def apt_unlocatable_name(stderr : String, names : Array(String)) : String?
      missing = stderr.scan(/E: Unable to locate package ([^\n]+)/).map(&.[1].strip)
      names.each do |requested|
        base_name = requested.split('=').first
        return base_name if missing.includes?(base_name)
        # apt-get consumes a trailing '+' as its install modifier, so a
        # name ending in '+' fails as the name WITHOUT its last character:
        # for `gcc-c++` the stderr holds "E: Unable to locate package gcc-c+".
        # Accepting that stripped token keeps the walk on ansible's list
        # order (issue #288).
        return base_name if base_name.ends_with?("+") && missing.includes?(base_name[0..-2])
      end
      nil
    end

    # ansible resolves each `NAME=VER` pin against the apt cache before
    # apt-get runs, and a version with no candidate fails the task with
    # its own "no available installation candidate for NAME=VER" -
    # apt-get's "E: Version 'VER' for 'NAME' was not found" never
    # reaches the registered result. The install-failure branch maps
    # that stderr shape back onto ansible's message (exact text match -
    # apt-get emits it verbatim for an unresolvable pin). Returns the
    # first requested pinned name (list order, ansible's resolution
    # order) whose version apt reported as not found; nil otherwise.
    private def apt_unresolvable_version_name(stderr : String, names : Array(String)) : String?
      names.each do |requested|
        next unless requested.includes?('=')
        base_name, version = requested.split('=', 2)
        return requested if stderr.includes?("E: Version '#{version}' for '#{base_name}' was not found")
      end
      nil
    end

    # apt-get has a second unresolvable-name shape: exit 100 with
    # "E: Package 'X' has no installation candidate" on stderr. ansible's
    # apt.py resolves the name itself before apt-get runs: for a missing
    # cache[X] it calls get_providing_packages(name) with
    # candidate_only=True, and when that comes back empty it fails with
    # "No package matching 'X' is available". A non-empty provider list
    # makes it pass the name through instead, so the E: line does NOT
    # imply the provider side is exhausted - apt-get never auto-selects a
    # provider (issue #790). One case must NOT map: a name with a dpkg
    # status record that carries a Version but no repo candidate prints
    # the same E: line, but python-apt's cache lookup succeeds for it and
    # real ansible says "no available installation candidate for X" -
    # call sites keep that on the raw result with a dpkg-record-has-a-version
    # guard (issue #195).
    private def apt_no_candidate_name(stderr : String, names : Array(String)) : String?
      names.each do |requested|
        base_name = requested.split('=').first
        return base_name if stderr.includes?("E: Package '#{base_name}' has no installation candidate")
      end
      nil
    end

    # True when python-apt's get_providing_packages(name) (candidate_only
    # default True, as apt.py calls it) would come back non-empty: some
    # provider's REVERSE-PROVIDES VERSION equals that provider's own
    # candidate version. A non-empty list makes apt.py's package_status
    # return version_installable=True and let apt-get deal with the name
    # (issue #790); an empty one is the pre-apt-get "No package matching"
    # failure (issue #195). apt-cache showpkg's Reverse Provides lines
    # carry the providing version; candidate_only requires it.
    private def apt_virtual_provider_with_candidate?(base_name : String) : Bool
      show = remote_exec("apt-cache showpkg #{shell_single_quote(base_name)} 2>/dev/null")
      providers = {} of String => Array(String)
      in_reverse = false
      show[:stdout].each_line do |line|
        stripped = line.strip
        if stripped == "Reverse Provides:"
          in_reverse = true
        elsif in_reverse
          if stripped.empty?
            in_reverse = false
          else
            tokens = stripped.split
            provider = tokens[0]?.try(&.split(":").first)
            version = tokens[1]?
            if provider && version
              arr = providers[provider]?
              arr ? arr << version : (providers[provider] = [version])
            end
          end
        end
      end
      return false if providers.empty?
      candidates = apt_candidates_batch(providers.keys)
      providers.any? do |provider, versions|
        candidate = candidates[provider]?.try(&.[1])
        candidate ? versions.includes?(candidate) : false
      end
    end

    # apt.py resolves names in LIST order and fails the first one it can't
    # resolve - and a stub name reported as "has no installation candidate"
    # is a miss just like a locate miss. Each requested name gets both
    # checks before the walk moves on (issue #647). The
    # dpkg-record-has-a-version guard stops the walk and returns nil so the
    # caller keeps the raw result; a no-candidate name that still has a
    # provider candidate (issue #790) is not a miss at all, so the walk
    # continues past it.
    private def apt_first_missing_name(stderr : String, names : Array(String)) : String?
      names.each do |requested|
        if missing = apt_unlocatable_name(stderr, [requested])
          return missing
        end
        if missing = apt_no_candidate_name(stderr, [requested])
          return nil if apt_dpkg_has_version?(missing)
          next if apt_virtual_provider_with_candidate?(missing)
          return missing
        end
      end
      nil
    end

    # Real apt.py's install() resolves every spec against the python-apt
    # cache BEFORE it builds an apt-get line: package_status() fails with
    # "No package matching 'X' is available" for a name the cache has never
    # heard of (and no package Provides:), even ahead of the only_upgrade
    # skip, and with "no available installation candidate for NAME=VER" for
    # a pin no cache version matches (install()'s own retval, so cache keys
    # ride along). Dispatch used to defer both to apt-get's stderr mapping,
    # which broke when apt-get failed earlier (issue #3107). Resolving up
    # front matches real's failure ORDER too. Mirrors apt.cr's own
    # pre-apt-get resolution loop.
    #
    # Returns the failure to exit with, or nil when every spec resolves.
    private def apt_pre_resolve_failures(apt_names : Array(String), installed_status : Hash(String, {Bool, String?, String}), cache_updated : Bool) : PluginResult?
      # keyed by base name: the probe answers per NAME, and a pinned spec
      # resolves through its own base (apt_candidates_batch echoes the
      # names it is handed in its marker lines, so handing it the raw
      # specs would key the answers by "name=version").
      candidates = apt_candidates_batch(apt_names.map { |pkg| split_name_version(pkg)[0] }.uniq!)
      apt_names.each do |pkg|
        base_name, cmp, pinned_version = split_name_version(pkg)
        installed_probe, installed_ver_probe, _ = installed_status[base_name]? || {false, nil, ""}
        satisfied = installed_probe && (pinned_version.nil? || ((iv = installed_ver_probe) && pin_satisfied?(cmp, pinned_version, iv)))
        unless satisfied
          # The cache-miss verdict runs for every spec real's
          # package_status() runs on - the only_upgrade skip below comes
          # AFTER it in real's loop. An installed name is never a miss
          # (its own version sits in the cache's version table), and the
          # dpkg-record-has-a-version remnant keeps its historical raw
          # result (apt_no_candidate_name's exception).
          cached, candidate = candidates[base_name]? || {false, nil}
          providers = candidate.nil? && !(apt_reverse_provides_batch([base_name])[base_name]? || [] of String).empty?
          if apt_cache_unknown?(cached: cached, candidate: candidate, providers: providers, installed: installed_probe)
            return nil if apt_dpkg_has_version?(base_name)
            return PluginResult.new(changed: false, failed: true, msg: no_package_msg(base_name))
          end
        end
        next if satisfied
        next if true?(@params["only_upgrade"]?) && !installed_probe
        if pinned_version
          unless resolve_version_requirement(base_name, cmp, pinned_version)
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: no_candidate_msg(pkg),
              cache_updated: cache_updated,
              cache_update_time: apt_cache_mtime(->remote_exec(String)),
              key_order: %w[cache_updated cache_update_time failed msg]
            )
          end
        end
      end
      nil
    end

    # True when dpkg has a status record for the name that carries a
    # Version - the config-files "rc" remnant case behind
    # apt_no_candidate_name's exception. A dpkg record WITHOUT a Version
    # still makes python-apt's cache[X] raise KeyError, so real fails "No
    # package matching 'X' is available" there and the mapping must fire.
    # Failure path only.
    private def apt_dpkg_has_version?(base_name : String) : Bool
      dpkg = remote_exec("dpkg-query -W -f='${Version}' #{shell_single_quote(base_name)} 2>/dev/null")
      dpkg[:exit_code] == 0 && !dpkg[:stdout].strip.empty?
    end

    # apt.py's spec parsing (`package_split`: split on the FIRST '=' or
    # '>=') - the raw dpkg-query calls in this file inline the name half
    # only.
    private def split_name_version(pkg : String) : {String, String, String?}
      idx = pkg.index('=')
      return {pkg, "", nil} unless idx
      if idx > 0 && pkg[idx - 1] == '>'
        {pkg[0...(idx - 1)], ">=", pkg[(idx + 1)..]}
      else
        {pkg[0...idx], "=", pkg[(idx + 1)..]}
      end
    end

    private def pin_satisfied?(cmp : String, pin : String, installed : String) : Bool
      cmp == ">=" ? apt_version_at_least?(installed, pin) : version_pin_matches?(pin, installed)
    end

    private def apt_version_at_least?(candidate : String, floor : String) : Bool
      remote_exec("dpkg --compare-versions #{shell_single_quote(candidate)} ge #{shell_single_quote(floor)}")[:exit_code] == 0
    end

    # Real apt.py quotes package specs with plain Python "'%s'" formatting
    # - no shell escaping - and the quoted text is part of the registered
    # failure msg, so the same naive wrap is load-bearing here.
    private def naive_single_quote(value : String) : String
      "'#{value}'"
    end

    # Real main()'s dpkg_options value - the expand_dpkg_options form above
    # (with REAL's double-quoted -o values, not shell-quoted ones) plus the
    # lock-timeout override it appends: `-o "Dpkg::Options::=--force-confdef"
    # -o "Dpkg::Options::=--force-confold" -o DPkg::Lock::Timeout=60`. The
    # exact text is quoted verbatim inside Ansible's "'cmd' failed" failure
    # msg, so the quoting is load-bearing (mirrors apt.cr's own helper).
    private def real_dpkg_options(lock_timeout : Int32) : String
      apt_dpkg_options_bundle(@params["dpkg_options"]? || DPKG_OPTIONS_DEFAULT, lock_timeout)
    end

    # Real install()'s spec construction for one package: a pinned spec
    # keeps its pin, a plain name gets the resolved candidate version
    # pinned on ("sl" -> "sl=5.02-1+b1"), and a purely virtual name
    # (Candidate: (none)) stays bare (mirrors apt.cr's own helper).
    private def install_spec(pkg : String, candidates : Hash(String, String?)) : String
      base_name, cmp, pinned_version = split_name_version(pkg)
      version = candidates[pkg]? || (cmp == "=" ? pinned_version : nil) || candidates[base_name]?
      version ? "#{base_name}=#{version}" : base_name
    end

    # fnmatch.fnmatch semantics for an apt version pin (mirrors apt.cr's
    # own helper): `*`, `?` and `[...]` classes; a pin without a wildcard
    # is an exact comparison.
    private def version_pin_matches?(pin : String, candidate : String) : Bool
      return pin == candidate unless pin.matches?(/[*?\[]/)
      regex = String.build do |io|
        io << "\\A"
        pin.each_char do |char|
          case char
          when '*'      then io << ".*"
          when '?'      then io << '.'
          when '[', ']' then io << char
          else               io << Regex.escape(char.to_s)
          end
        end
        io << "\\z"
      end
      Regex.new(regex).matches?(candidate)
    rescue Regex::Error
      pin == candidate
    end

    # Ansible hands apt-get the concrete cache version a wildcard pin
    # matched first (`unifi=5.6.42*` -> `'unifi=5.6.42-10376-1'`), never
    # the raw pattern (mirrors apt.cr's own helper).
    private def resolve_version_requirement(name : String, cmp : String, version : String) : String?
      return resolve_pinned_version(name, version) unless cmp == ">="
      _, candidate = apt_candidates_batch([name])[name]? || {false, nil}
      return nil unless candidate
      apt_version_at_least?(candidate, version) ? candidate : nil
    end

    private def resolve_pinned_version(name : String, version : String) : String?
      probe = remote_exec("apt-cache policy #{shell_single_quote(name)}")
      return nil unless probe[:exit_code] == 0
      lines = probe[:stdout].split('\n')
      start = lines.index(&.includes?("Version table:")) || return nil
      table_indent : Int32? = nil
      lines[(start + 1)..].each do |raw|
        line = raw.gsub("***", "   ")
        stripped = line.strip
        indent = line.size - line.lstrip.size
        table_indent = indent if table_indent.nil? && !stripped.empty?
        base = table_indent
        break if base.nil? || stripped.empty? || indent < base
        next if indent > base
        next unless first = stripped.split.first?
        return first if version_pin_matches?(version, first)
      end
      nil
    end

    # Real install()'s apt-get command line, which ansible's "'cmd' failed"
    # msg quotes verbatim: only specs that still need installing (an
    # already-satisfied name stays off the list), each plain name carrying
    # its resolved candidate version ("sl" -> "'sl=5.02-1+b1'"), and seven
    # flag slots with empty ones KEEPING their separators. Check mode runs
    # the same command with --simulate in apt.py's own check_arg slot.
    private def apt_install_command(specs : Array(String), installed_status : Hash(String, {Bool, String?, String}), lock_timeout : Int32, upgrade : Bool = false) : String
      candidates = {} of String => String?
      plain_names = specs.reject { |pkg| split_name_version(pkg)[2] }
        .map { |pkg| split_name_version(pkg)[0] }
      plain_candidates = apt_candidates_batch(plain_names)
      specs.each do |pkg|
        base_name, cmp, pinned_version = split_name_version(pkg)
        if pinned_version
          candidates[pkg] = resolve_version_requirement(base_name, cmp, pinned_version) || pinned_version
        else
          candidates[base_name] = plain_candidates[base_name]?.try(&.[1])
        end
      end
      only_upgrade = true?(@params["only_upgrade"]?)
      to_install = specs.select do |pkg|
        base_name, cmp, pinned_version = split_name_version(pkg)
        installed, installed_ver, _ = installed_status[base_name]? || {false, nil, ""}
        next false if only_upgrade && !installed
        if pinned_version
          installed_matches = installed && (iv = installed_ver) && pin_satisfied?(cmp, pinned_version, iv)
          !(cmp == "=" && installed_matches) && !candidates[pkg].nil?
        elsif upgrade
          candidate = candidates[base_name]?
          installed ? (candidate != nil && candidate != installed_ver) : !candidate.nil?
        else
          !installed
        end
      end
      # An empty selection is "nothing to do" - real's install() leaves
      # packages empty and exits changed=False without running apt-get - so
      # the fallback below must never resurrect specs only_upgrade skipped,
      # nor an installed spec already at its candidate (issue #2614). A spec
      # apt's cache cannot resolve is handed to apt-get because that is
      # where the "No package matching"/"no available installation candidate"
      # failure comes from.
      if to_install.empty? && !only_upgrade
        to_install = specs.reject do |pkg|
          base_name, _, pinned_version = split_name_version(pkg)
          installed, installed_ver, _ = installed_status[base_name]? || {false, nil, ""}
          pinned_version.nil? && installed && candidates[base_name]? == installed_ver
        end
      end
      return "" if to_install.empty?
      pkg_list = to_install.map { |pkg| naive_single_quote(install_spec(pkg, candidates)) }.join(" ")
      flags = [
        real_dpkg_options(lock_timeout),
        true?(@params["only_upgrade"]?) ? "--only-upgrade" : "",
        "", # state=fixed's --fix-broken slot
        true?(@params["force"]?) ? "--force-yes" : "",
        true?(@params["autoremove"]?) ? "--auto-remove" : "",
        true?(@params["fail_on_autoremove"]?) ? "--no-remove" : "",
        @check_mode ? "--simulate" : "",
      ]
      trailing = ""
      trailing += " --allow-unauthenticated" if true?(@params["allow_unauthenticated"]?)
      trailing += " --allow-downgrades" if true?(@params["allow_downgrade"]?)
      trailing += " --allow-change-held-packages" if true?(@params["allow_change_held_packages"]?)
      "#{apt_get_bin} -y #{flags.join(" ")} install #{pkg_list}#{trailing}"
    end

    # Real apt.py's install() rc!=0 failure shape: fail_json(msg="'%s'
    # failed: %s", stdout=out, stderr=err, rc=rc), then main() appends the
    # cache keys and the controller the *_lines pairs. package: delegates
    # to apt, so its failure must be the apt module's (issue #440).
    private def apt_install_failure_result(specs : Array(String), installed_status : Hash(String, {Bool, String?, String}), lock_timeout : Int32, cache_updated : Bool, install_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), upgrade : Bool = false) : PluginResult
      install_cmd = apt_install_command(specs, installed_status, lock_timeout, upgrade: upgrade)
      # apt.py's install() runs its trailing mark_installed before
      # returning even the rc!=0 data, and that fail_json preempts it
      # (see apt_mark_manual_failure).
      if mark_failure = apt_mark_manual_failure(specs)
        return mark_failure
      end
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "'#{install_cmd}' failed: #{install_result[:stderr]}",
        stdout: install_result[:stdout],
        stderr: install_result[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(install_result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(install_result[:stderr]),
        rc: install_result[:exit_code],
        cache_updated: cache_updated,
        cache_update_time: apt_cache_mtime(->remote_exec(String)),
        key_order: ["stdout", "stderr", "rc", "cache_updated", "cache_update_time", "failed", "msg", "stdout_lines", "stderr_lines"]
      )
    end

    # apt.py's mark_installed(m, package_names, manual=True): one
    # `apt-mark manual <names>` run over every requested spec's base name,
    # whose failure is a fail_json of its own shape ("Command '<cmd>'
    # failed." plus stdout/stderr/rc, no cache keys) that PREEMPTS the
    # result this backend was about to return. Duplicated from apt.cr's own
    # apt_mark_manual_failure (separate plugin binaries). Skipped in check
    # mode because apt.py gates it on `not m.check_mode` (issue #1023).
    private def apt_mark_manual_failure(packages : Array(String)) : PluginResult?
      return nil if @check_mode
      names = packages.map { |pkg| split_name_version(pkg)[0] }.reject(&.empty?)
      return nil if names.empty?
      mark_bin = apt_mark_bin
      return nil if mark_bin.empty?
      cmd = "#{mark_bin} manual #{names.map { |name| shell_single_quote(name) }.join(" ")}"
      mark_result = remote_exec(cmd)
      return nil if mark_result[:exit_code] == 0
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Command '#{mark_bin} manual #{names.join(" ")}' failed.",
        stdout: mark_result[:stdout],
        stderr: mark_result[:stderr],
        rc: mark_result[:exit_code],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(mark_result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(mark_result[:stderr]),
        key_order: ["stdout", "stderr", "rc", "failed", "msg", "stdout_lines", "stderr_lines"]
      )
    end

    # apt.py's get_bin_path("apt-mark") - empty when the host has no
    # apt-mark at all, in which case real mark_installed() only warns and
    # the install result stands.
    private def apt_mark_bin : String
      @apt_mark_bin ||= command_path("apt-mark")
    end

    private def command_path(name : String, fallback : String = "") : String
      probe = remote_exec("command -v #{name}")
      path = probe[:stdout].strip
      path.empty? ? fallback : path
    end

    private def handle_apt(name : String, state : String, names : Array(String)) : PluginResult
      # Ansible's apt module fails at module start in check mode when
      # python3-apt is missing (its only recovery is a real host mutation),
      # no matter what the task asked for - mirror that refusal before
      # anything else. In a real run apt.py auto-installs the bindings at
      # module start and RESPAWNS; the respawned module re-runs the whole
      # task against a host that now HAS them, so a request for python3-apt
      # itself exits changed=false ok instead of counting the auto-install
      # as a change (issue #433). Mirrors apt.cr's module-start block.
      # `_python_apt_absent` is a spec seam only (never set by real
      # playbooks), forcing the absent path on a dev box that has them.
      if refusal = apt_check_mode_python_apt_refusal(@check_mode, ->remote_exec(String), @vars)
        return PluginResult.new(changed: false, failed: true, msg: refusal)
      end
      unless @check_mode
        explicitly_no_cache = @params["update_cache"]? ? !true?(@params["update_cache"]?) : false
        if failure = apt_auto_install_python_apt(explicitly_no_cache, ->remote_exec(String), force_absent: true?(@params["_python_apt_absent"]?), vars: @vars)
          # Raw fail_json shape (msg = stderr.rstrip, no prefix, no
          # cache_updated key) plus the pre-failure warning - shared
          # with apt.cr so the shape can't drift (issue #522).
          return apt_auto_install_failure_result(failure)
        end
      end
      # apt.py's get_cache() - the python-apt cache open every apt-module task
      # performs before its own work, ahead of the deb:, cache and package
      # branches below, so a source list apt refuses fails the task with the
      # exception's text here too (issue #2365).
      if failure = apt_cache_open_failure
        return failure
      end
      # A `deb:` install (URL or local .deb) carries no name: - the package
      # action plugin forwards deb: verbatim to apt.py, whose main()
      # dispatches it before the name path. Shared with apt.cr via
      # AptDebInstall; `deb: + update_cache:` still refreshes the cache first
      # through the update_cache block below, matching apt.py's ordering.
      if deb_param = @params["deb"]?
        if state != "present"
          return PluginResult.new(changed: false, failed: true, msg: "deb only supports state=present")
        end
        lock_timeout = @params["lock_timeout"]?.try(&.to_i) || AptLockRetry::APT_LOCK_TIMEOUT_DEFAULT
        return handle_deb(deb_param, lock_timeout)
      end

      # apt.py's main() runs the cache refresh BEFORE install() whenever
      # update_cache: is set (or any cache_valid_time: is) - even when every
      # requested package is already installed. Without it a stale index
      # resolves names to long-superseded versions and apt 404s fetching
      # their .debs from the live mirror. Check mode skips the refresh:
      # apt.py's `if not module.check_mode: cache.update()` skips it too.
      update_cache = true?(@params["update_cache"]?)
      cache_valid_time = @params["cache_valid_time"]?.try(&.to_i) || 0
      refresh_due = (update_cache || cache_valid_time > 0) && apt_cache_stale?(cache_valid_time, ->remote_exec(String))
      # Real apt.py's get_updated_cache_time() reads the stamp/lists mtime
      # before cache.update() and compares it after: an all-Hit refresh
      # leaves both untouched, so updated_cache is false even though the
      # update ran. Check mode skips the update but still claims a due
      # refresh, which every cache-carrying exit reports there (issue #1142).
      pre_cache_mtime = refresh_due && !@check_mode ? apt_cache_mtime(->remote_exec(String)) : 0
      if failure = apt_update_cache_before_operation(
           update_cache, cache_valid_time,
           @params["update_cache_retries"]?.try(&.to_i) || AptLockRetry::DEFAULT_UPDATE_CACHE_RETRIES,
           @params["update_cache_retry_max_delay"]?.try(&.to_i) || AptLockRetry::DEFAULT_UPDATE_CACHE_RETRY_MAX_DELAY,
           @check_mode, ->remote_exec(String))
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to update apt cache: #{failure[:stderr]}"
        )
      end
      cache_updated = if @check_mode
                        refresh_due
                      else
                        refresh_due && apt_cache_mtime(->remote_exec(String)) != pre_cache_mtime
                      end

      # apt.py's main() drops a bare `*` from the name list for every state
      # but latest's own upgrade-all path - `state: present`/`absent` with
      # `name: "*"` is a no-package no-op in real, never a glob. Real
      # install()/remove() run every spec through expand_pkgspec_from_fnmatches
      # first, so a wildcard NAME acts on the apt cache's matches and a
      # pattern matching nothing fails there (issue #2338).
      wildcard_latest = state == "latest" && names.includes?("*")
      apt_names = wildcard_latest ? names : names.reject { |pkg| pkg.strip == "*" }
      unless wildcard_latest
        expanded = expand_package_globs(apt_names)
        return expanded if expanded.is_a?(PluginResult)
        apt_names = expanded
      end

      # Check if package is installed - each name checked individually
      # (see handle_dnf's own comment for why: a single combined `dpkg -l
      # pkg1 pkg2 | grep '^ii'` matches as soon as *any* one of them is
      # installed, not all of them).
      # One batched dpkg-query for the whole list instead of one
      # `dpkg -l <pkg>` per package (mirrors apt.cr's own
      # dpkg_installed_status; the two are separate plugin binaries, so
      # the helper is duplicated rather than shared).
      installed_status = dpkg_installed_status(apt_names)
      # install()'s per-spec installed check resolves a purely virtual name
      # to its lone provider (see with_virtual_provider_installs). remove()
      # passes state='absent' to package_status, which answers a name with
      # no cache entry as simply not installed and never consults providers,
      # so a virtual name must not become a removal target here.
      if state.in?("present", "latest")
        installed_status = with_virtual_provider_installs(installed_status, apt_names.map { |pkg| split_name_version(pkg)[0] })
        # `name: "*"` + `state: latest` is apt.py's upgrade-all branch,
        # which never runs install()'s per-spec resolution - the `*` must
        # not reach the cache-miss check below (real would fail
        # "No package matching '*' is available" if it did).
        unless wildcard_latest
          if failure = apt_pre_resolve_failures(apt_names, installed_status, cache_updated)
            return failure
          end
        end
      end
      # apt.py's install() appends a spec to the apt-get list only while the
      # package still needs it, so a MIXED request reaches apt-get as just
      # its unsatisfied half; passing the whole list would UPGRADE the
      # already-installed names too (issue #2216). A `NAME=VER` pin is part
      # of that installed question: package_status() fnmatches the installed
      # version against the pin, so a mismatched pin proceeds to candidate
      # resolution and fails "no available installation candidate for NAME=VER"
      # rather than being reported ok (issue #1128).
      needs_install = apt_names.reject do |pkg|
        base_name, cmp, pinned_version = split_name_version(pkg)
        installed, installed_ver, _ = installed_status[base_name]? || {false, nil, ""}
        (installed && (pinned_version.nil? || ((iv = installed_ver) && pin_satisfied?(cmp, pinned_version, iv)))) ||
          (true?(@params["only_upgrade"]?) && !installed)
      end
      is_installed = needs_install.empty?
      # Only the present branch narrows to the missing names: state=latest
      # is apt.py's upgrade=True, which appends every spec. Matching
      # apt.cr's lock_timeout retry (default 60s, same param name as
      # Ansible's apt module) so a held dpkg lock is waited out.
      lock_timeout = @params["lock_timeout"]?.try(&.to_i) || AptLockRetry::APT_LOCK_TIMEOUT_DEFAULT
      # Ansible's own default dpkg options, expanded once for the
      # install/remove/upgrade commands below (see expand_dpkg_options).
      dpkg_opts = expand_dpkg_options

      case state
      when "present"
        if is_installed
          # apt.py's install() still runs its trailing mark_installed for
          # an all-already-satisfied list, and that fail_json preempts the
          # unchanged-present exit (see apt_mark_manual_failure).
          if mark_failure = apt_mark_manual_failure(apt_names)
            return mark_failure
          end
          # Ansible's unchanged-present exit is exit_json(changed=False,
          # cache_updated=..., cache_update_time=...) - NO msg.
          PluginResult.new(
            changed: false,
            failed: false,
            cache_updated: cache_updated,
            cache_update_time: apt_cache_mtime(->remote_exec(String)),
            key_order: %w[changed cache_updated cache_update_time]
          )
        else
          if @check_mode
            # Real apt's check-mode install runs the same command with
            # --simulate and registers the simulate run's own shape:
            # changed, stdout, stderr, diff, cache_updated, cache_update_time,
            # stdout_lines, stderr_lines. apt.py resolves every requested
            # name against the apt cache BEFORE building that command: a name
            # its cache cannot satisfy fails at that resolution with a bare
            # fail_json(msg) - no rc/stderr key (issue #1040) - while an
            # unresolvable VERSION pin carries cache keys (issue #1128) and
            # anything apt-get rejects is install()'s rc-100 result.
            # --simulate goes BEFORE the operation: apt's boolean options
            # consume an immediately following boolean-looking token as
            # their value, so `apt-get install --simulate 1` installs
            # nothing and exits 0 (issue #1238). A virtual name with a
            # provider candidate reaches apt-get and its "no installation
            # candidate" failure is the raw result (issue #2289).
            install_cmd = apt_install_command(apt_names, installed_status, lock_timeout)
            sim = remote_exec("#{apt_environment_prefix} #{install_cmd}")
            if sim[:exit_code] == 0
              return simulate_result(sim[:stdout], sim[:stderr])
            end
            folded = sim[:stdout] + sim[:stderr]
            if bad_version = apt_unresolvable_version_name(folded, apt_names)
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: no_candidate_msg(bad_version),
                cache_updated: cache_updated,
                cache_update_time: apt_cache_mtime(->remote_exec(String)),
                key_order: %w[cache_updated cache_update_time failed msg]
              )
            end
            # apt.py names the first unresolvable list member, not the
            # whole joined name it was handed.
            if missing = apt_first_missing_name(folded, apt_names)
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: no_package_msg(missing)
              )
            end
            return apt_install_failure_result(apt_names, installed_status, lock_timeout, cache_updated, sim)
          end

          install_command = apt_install_command(apt_names, installed_status, lock_timeout)
          # An empty command line means install() never ran apt-get: its
          # bare changed=False retvals plus main()'s cache keys, no msg -
          # the same exit #apt_no_request_result spells (`only_upgrade`
          # with nothing left to upgrade is the way to get here).
          if install_command.empty?
            if mark_failure = apt_mark_manual_failure(apt_names)
              return mark_failure
            end
            return PluginResult.new(
              changed: false,
              failed: false,
              cache_updated: cache_updated,
              cache_update_time: apt_cache_mtime(->remote_exec(String)),
              key_order: %w[changed cache_updated cache_update_time]
            )
          end
          install_result = apt_install_with_implicit_cache_retry("#{apt_environment_prefix} #{install_command}", lock_timeout, ->remote_exec(String))
          if install_result[:exit_code] == 0
            # A requested name can be a virtual package already satisfied
            # by something else installed - `is_installed` only looks up the
            # literal name, which a purely virtual name has no dpkg entry
            # for. apt-get exits 0 either way, so trusting exit_code alone
            # always reported changed: true; apt's own "0 upgraded, 0 newly
            # installed" summary marks the no-op (mirrors apt.cr).
            summary = install_result[:stdout].match(/(\d+) upgraded, (\d+) newly installed/)
            had_no_effect = summary && summary[1] == "0" && summary[2] == "0"
            if mark_failure = apt_mark_manual_failure(apt_names)
              return mark_failure
            end
            PluginResult.new(
              changed: !had_no_effect,
              failed: false,
              msg: had_no_effect ? "Package #{name} already satisfied" : "Package #{name} installed"
            )
          else
            # An unresolvable version pin is ansible's own pre-apt-get
            # resolution failing (see apt_unresolvable_version_name) -
            # it fails the task with its own message before the raw
            # name-miss and "Failed to install" shapes can apply.
            # cache_updated follows apt.py's pre/post mtime comparison;
            # cache_update_time reads the live mtime like the
            # already-installed path above.
            if bad_version = apt_unresolvable_version_name(install_result[:stderr], apt_names)
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: no_candidate_msg(bad_version),
                cache_updated: cache_updated,
                cache_update_time: apt_cache_mtime(->remote_exec(String)),
                key_order: %w[cache_updated cache_update_time failed msg]
              )
            end
            # A locate miss on a requested name is apt.py's own candidate
            # resolution failing (see apt_unlocatable_name and
            # apt_no_candidate_name) - the raw "Failed to install" result
            # is for everything else. The dpkg-record-has-a-version guard
            # keeps the "rc"-remnant case (dpkg record with a Version, no
            # repo candidate) on the raw result, matching ansible (see
            # apt_no_candidate_name).
            missing = apt_first_missing_name(install_result[:stderr], apt_names)
            if missing
              PluginResult.new(
                changed: false,
                failed: true,
                msg: no_package_msg(missing)
              )
            else
              apt_install_failure_result(apt_names, installed_status, lock_timeout, cache_updated, install_result)
            end
          end
        end
      when "absent"
        # apt.py's remove() builds the `apt-get remove` list from ONLY the
        # packages whose dpkg status shows installed - uninstalled names are
        # silently skipped - and exits changed=False when that list is
        # empty. `is_installed` is the wrong question here: a mixed absent
        # list removes only its installed half.
        #
        # purge: true widens the list the way apt.py's
        # `installed_version or (has_files and purge)` gate does: a package
        # dpkg still has config files for (`rc`) is a removal target and the
        # run carries --purge (issue #2108).
        purge = true?(@params["purge"]?)
        to_remove = apt_names.select do |pkg|
          base_name, cmp, pinned_version = split_name_version(pkg)
          installed, installed_ver, abbrev = installed_status[base_name]? || {false, nil, ""}
          pin_matches = installed && (pinned_version.nil? || ((iv = installed_ver) && pin_satisfied?(cmp, pinned_version, iv)))
          pin_matches || (purge && (installed || abbrev.includes?('c')))
        end
        pkg_list = to_remove.map { |pkg| naive_single_quote(pkg) }.join(" ")
        if to_remove.empty?
          # Ansible 2.19.11 (live-verified via package: state=absent on a
          # not-installed name): a bare exit_json(changed=False) - no msg,
          # no cache keys (the absent-nochange exit skips them entirely).
          PluginResult.new(
            changed: false,
            failed: false,
            key_order: %w[changed]
          )
        else
          flags = [
            real_dpkg_options(lock_timeout),
            purge ? "--purge" : "",
            true?(@params["force"]?) ? "--force-yes" : "",
            true?(@params["autoremove"]?) ? "--auto-remove" : "",
            @check_mode ? "--simulate" : "",
            true?(@params["allow_change_held_packages"]?) ? "--allow-change-held-packages" : "",
          ]
          remove_cmd = "#{apt_get_bin} -q -y #{flags.join(" ")} remove #{pkg_list}"
          remove_result = with_policy_rc_d { apt_with_lock_retry("#{apt_environment_prefix} #{remove_cmd}", lock_timeout, ->remote_exec(String)) }
          if remove_result[:exit_code] != 0
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "'apt-get remove #{pkg_list}' failed: #{remove_result[:stderr]}",
              stdout: remove_result[:stdout],
              stderr: remove_result[:stderr],
              rc: remove_result[:exit_code],
              key_order: ["stdout", "stderr", "rc", "failed", "msg", "stdout_lines", "stderr_lines"]
            )
          end
          PluginResult.new(
            changed: true,
            failed: false,
            stdout: remove_result[:stdout],
            stderr: remove_result[:stderr],
            diff: @diff_mode ? apt_install_diff(remove_result[:stdout]) : JSON.parse("{}"),
            key_order: ["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"]
          )
        end
      when "latest"
        # `name: "*"` + `state: latest` - apt.py takes its own
        # `if latest and all_installed:` branch and calls upgrade(module,
        # 'yes', ...), NEVER a per-package `apt-get install *`. apt-get
        # treats a bare `*` as a glob over the whole archive and can fail
        # with "you have held broken packages" where Ansible reports a clean
        # upgrade. Mirrors apt.cr's handle_wildcard_latest.
        if names.includes?("*")
          # apt.py's own fail_json message verbatim - Ansible refuses
          # to mix "*" with real package names rather than guessing
          # which one the caller meant.
          if names.size > 1
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "unable to install additional packages when upgrading all installed packages"
            )
          end
          return handle_apt_upgrade("yes", dpkg_opts, lock_timeout)
        end
        # apt.py's install() builds an apt-get line only for a spec whose
        # candidate differs from the installed version (and, under
        # only_upgrade, only for an installed one); a name it appends is
        # passed as a `name=candidate` pin. An EMPTY line means apt-get
        # never runs: install() returns its bare changed=False retvals and
        # main() appends only the cache keys - no "already at latest
        # version" msg (live-verified vs 2.21.6 in check and real mode).
        upgrade_command = apt_install_command(apt_names, installed_status, lock_timeout, upgrade: true)
        if upgrade_command.empty?
          if mark_failure = apt_mark_manual_failure(apt_names)
            return mark_failure
          end
          return PluginResult.new(
            changed: false,
            failed: false,
            cache_updated: cache_updated,
            cache_update_time: apt_cache_mtime(->remote_exec(String)),
            key_order: %w[changed cache_updated cache_update_time]
          )
        end

        if @check_mode
          # --simulate before the operation: apt's boolean options eat a
          # following boolean-looking token, so `install --simulate 1`
          # would simulate nothing and exit 0 (issue #1238, `name: 1`).
          sim = remote_exec("#{apt_environment_prefix} #{upgrade_command}")
          folded = sim[:stdout] + sim[:stderr]
          # ansible's install() resolves names against the apt cache before
          # apt-get runs, check mode included, so an unresolvable name fails
          # instead of reaching a simulate run - same mapping as the present
          # branch. A simulate run apt-get rejected must not be judged as a
          # change verdict (issue #2289).
          if sim[:exit_code] != 0
            if missing = apt_first_missing_name(folded, apt_names)
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: no_package_msg(missing)
              )
            end
            return apt_install_failure_result(apt_names, installed_status, lock_timeout, cache_updated, sim, upgrade: true)
          end
          # The simulate run's own raw shape under changed: true, exactly as
          # install() returns it; the command line was non-empty, so real's
          # changed flag is unconditionally true for this exit.
          return simulate_result(sim[:stdout], sim[:stderr])
        end

        # `--only-upgrade` skips a package that isn't already installed
        # entirely, but Ansible's state: latest installs a not-yet-present
        # package too (plain apt-get install does both). Wrapped with the
        # same implicit cache-update retry on corrupt/unparseable lists that
        # apt.cr's install/latest paths get; a plain locate-miss on an
        # otherwise-valid cache is not retried by ansible-playbook either.
        upgrade_result = apt_install_with_implicit_cache_retry("#{apt_environment_prefix} #{upgrade_command}", lock_timeout, ->remote_exec(String))

        # apt-get prints its "N upgraded, M newly installed" summary line
        # during dependency RESOLUTION, before any package is actually
        # fetched or installed - so a later fetch failure still leaves that
        # summary line in stdout and exit_code alone was never checked here.
        # Real apt-get exits non-zero in that case and nothing was installed;
        # trusting the summary reported "changed" for a failed upgrade.
        if upgrade_result[:exit_code] != 0
          # Same locate-miss mapping as the present-state branch above
          # (same dpkg-record-has-a-version guard - see
          # apt_no_candidate_name).
          missing = apt_first_missing_name(upgrade_result[:stderr], apt_names)
          if missing
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: no_package_msg(missing)
            )
          end
          return apt_install_failure_result(apt_names, installed_status, lock_timeout, cache_updated, upgrade_result, upgrade: true)
        end

        # install()'s success retvals are dict(changed, stdout, stderr,
        # diff) with changed unconditionally true once its command line is
        # non-empty; main() appends the cache pair and the controller the
        # stdout/stderr_lines. No msg.
        if mark_failure = apt_mark_manual_failure(apt_names)
          return mark_failure
        end
        PluginResult.new(
          changed: true,
          failed: false,
          stdout: upgrade_result[:stdout],
          stderr: upgrade_result[:stderr],
          diff: JSON.parse("{}"),
          cache_updated: cache_updated,
          cache_update_time: apt_cache_mtime(->remote_exec(String)),
          key_order: %w[changed stdout stderr diff cache_updated cache_update_time stdout_lines stderr_lines]
        )
      else
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Invalid state: #{state}. Must be present, absent, or latest"
        )
      end
    end

    # apt.py's upgrade(module, mode, ...) for every `upgrade:` mode - a bare
    # `upgrade:` (no `name:`) and `name: "*"` + state: latest both route
    # here. Command shape is apt.py's format string: apt-get -y
    # <dpkg_options> <force> <fail_on_autoremove> <allow_unauthenticated>
    # <allow_downgrade> [--simulate] <upgrade_command> [--auto-remove]
    # [-t '<release>']. Result shape is apt.py's upgrade() exit:
    # exit_json(changed, msg=out, stdout=out, stderr=err, diff={}) or its
    # APT_GET_ZERO exit without diff, and fail_json on non-zero rc.
    private def handle_apt_upgrade(mode : String, dpkg_opts : String, lock_timeout : Int32) : PluginResult
      # `upgrade: full` and `upgrade: dist` both spell apt-get's
      # dist-upgrade (apt.py's full branch additionally installs what the
      # resolution can still not upgrade, which only aptitude's
      # spelling expresses); safe/yes are the plain upgrade that may pull
      # in new dependencies, apt.py's `upgrade --with-new-pkgs`.
      upgrade_command = mode.in?("dist", "full") ? "dist-upgrade" : "upgrade --with-new-pkgs"
      autoremove = true?(@params["autoremove"]?) ? "--auto-remove" : ""
      upgrade_command += " #{autoremove}" unless autoremove.empty?
      flags = [
        dpkg_opts,
        true?(@params["force"]?) ? "--force-yes" : "",
        true?(@params["fail_on_autoremove"]?) ? "--no-remove" : "",
        true?(@params["allow_unauthenticated"]?) ? "--allow-unauthenticated" : "",
        true?(@params["allow_downgrade"]?) ? "--allow-downgrades" : "",
        @check_mode ? "--simulate" : "",
      ].reject(&.empty?).join(" ")
      cmd = "#{apt_get_bin} -y #{flags} #{upgrade_command}"
      cmd += " -t '#{@params["default_release"]?}'" if @params["default_release"]?

      result = apt_with_lock_retry("#{apt_environment_prefix} #{cmd}".squeeze(' '), lock_timeout, ->remote_exec(String))
      if result[:exit_code] != 0
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "'#{apt_get_bin} #{upgrade_command}' failed: #{result[:stderr]}",
          stdout: result[:stdout],
          rc: result[:exit_code],
          key_order: ["stdout", "rc", "failed", "msg"]
        )
      end

      # apt.py's APT_GET_ZERO, leading-newline match so a summary whose
      # upgraded count ends in 0 doesn't false-match at an inner offset.
      zero_effect = result[:stdout].includes?("\n0 upgraded, 0 newly installed, 0 to remove")
      PluginResult.new(
        changed: !zero_effect,
        failed: false,
        msg: result[:stdout],
        stdout: result[:stdout],
        stderr: result[:stderr],
        diff: JSON.parse("{}"),
        key_order: zero_effect ? ["changed", "msg", "stdout", "stderr", "stdout_lines", "stderr_lines"] : ["changed", "msg", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"]
      )
    end

    # Real apt.py resolves apt-get through get_bin_path, so the absolute
    # path is what its "'<cmd>' failed" messages quote (mirrors apt.cr's
    # own resolver; falls back to the bare name when not found).
    private def apt_get_bin : String
      @apt_get_bin ||= command_path("apt-get", "apt-get")
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PackagePlugin.new(config)
plugin.run
