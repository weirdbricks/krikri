require "base64"
require "json"

module Krikri
  module PluginHelpers
    # Issue #1020 (archf.packages, round29903334, Rocky 9): a failed
    # install whose unresolvable specs land in `failures` still reports
    # the transaction the survivors WOULD run - Ansible's
    # "Failed to install some of the specified packages" fail_json
    # carries `results` with one "Installed: <nevra>" per package the
    # resolved transaction installs (dependency closure included) and
    # "Removed: <nevra>" per package it replaces, while this engine
    # reported results []. The entries come from
    # base.transaction.install_set / .remove_set - Python SETS of the
    # libdnf packages - so their order is CPython's set-slot iteration
    # over the packages' sack ids (verified live in a rockylinux:9
    # container: the order is deterministic per host state but
    # unreproducible from any CLI output - `dnf install --assumeno`'s
    # table sorts by name, `dnf repoquery` cannot even see the
    # module-hidden solvables that occupy ids in the middle of the
    # range). Byte-parity with ansible on the same host therefore needs
    # the same computation in the same runtime, so the dnf bindings'
    # own marking + resolution is replayed here by a small python
    # program run ON THE TARGET - a faithful port of the parts of
    # ansible-core 2.21's module_utils/_embed/dnf.py that build
    # `results` (_ensure_impl, _mark_package_install,
    # _is_newer_version_installed, _parse_spec_group_file,
    # _install_remote_rpms_helper; GPL-3.0+, same license as this
    # repo). It only ever READS the host - it marks and resolves, never
    # downloads or runs the transaction (exactly where ansible's own
    # fail_json returns), so a failing task mutates nothing under it.
    # The module builds `results` from the resolved transaction BEFORE
    # its --check stop (dnf.py raises the canned failure right where the
    # real run does), so the same list rides the failure under --check
    # too - issue #1038 (the check phase of the same round), where this
    # engine also reported results [].
    #
    # python3-dnf is the same requirement ansible's own dnf module has
    # (its _ensure_dnf respawns the interpreter until `import dnf`
    # works); when no interpreter on the target can import it the probe
    # answers nil and the caller keeps its historical results [] shape.
    module DnfTransactionProbe
      # Ansible's own module-respawn probe order
      # (dnf.py _ensure_dnf's system_interpreters) - `python3` first so
      # the spec suite's PATH shims can stand in for the probe, then
      # the platform-python RHEL 8 ships the dnf bindings under.
      PROBE_INTERPRETERS = ["python3", "/usr/libexec/platform-python", "/usr/bin/python3"]

      # The transaction computation itself: config in, the
      # failure-shape `results` entries out. Mirrors the embedded
      # script's response['results'] composition up to its
      # "Failed to install some of the specified packages" raises -
      # the pre-transaction entries (fetched filenames, groups,
      # update_only's skip messages, a glob miss's own msg) followed,
      # when the goal resolved to a real transaction, by the
      # install_set/remove_set entries. Any error after the imports
      # prints {"error": ...} so the caller can tell "the bindings
      # loaded but this goal is not answerable" (stop) from "this
      # interpreter cannot run the probe" (try the next one) - a dnf
      # import failure dies before that and leaves no JSON at all.
      PROBE_PROGRAM = <<-PYTHON
        import json

        import dnf
        import dnf.const
        import dnf.exceptions
        import dnf.package
        import dnf.subject
        import dnf.util


        _probe_state = {'changed': False, 'failed_any': False}


        def _mark_fail(msg):
            _probe_state['failed_any'] = True
            return {'failed': True, 'msg': msg}


        def _is_package_installed(base, package_spec):
            return bool(dnf.subject.Subject(package_spec).get_best_query(sack=base.sack).installed())


        def _is_newer_version_installed(base, pkg_spec):
            try:
                if isinstance(pkg_spec, dnf.package.Package):
                    installed = sorted(base.sack.query().installed().filter(name=pkg_spec.name, arch=pkg_spec.arch))[-1]
                    return installed.evr_gt(pkg_spec)
                solution = dnf.subject.Subject(pkg_spec).get_best_solution(base.sack)
                query = solution['query']
                nevra = solution['nevra']
                if not query or not nevra or nevra.has_just_name() or not nevra.version:
                    return False
                filter_kwargs = {'name': nevra.name}
                if nevra.arch:
                    filter_kwargs['arch'] = nevra.arch
                installed = base.sack.query().installed().filter(**filter_kwargs)
                if not installed:
                    return False
                return installed[0].evr_gt(query[0])
            except IndexError:
                return False


        def _mark_package_install(base, pkg_spec, upgrade, allow_downgrade):
            msg = ''
            strict = base.conf.strict
            try:
                if dnf.util.is_glob_pattern(pkg_spec):
                    if upgrade:
                        try:
                            base.upgrade(pkg_spec)
                        except dnf.exceptions.PackagesNotInstalledError:
                            pass
                    try:
                        base.install(pkg_spec, strict=strict)
                    except dnf.exceptions.MarkingError:
                        msg = 'No package %s available.' % pkg_spec
                        if strict:
                            return _mark_fail(msg)
                    except dnf.exceptions.DepsolveError:
                        return _mark_fail('Depsolve Error occurred for package %s.' % pkg_spec)
                    except dnf.exceptions.Error:
                        return _mark_fail('Unknown Error occurred for package %s.' % pkg_spec)
                elif _is_newer_version_installed(base, pkg_spec):
                    if allow_downgrade:
                        try:
                            base.install(pkg_spec, strict=strict)
                        except dnf.exceptions.MarkingError:
                            msg = 'No package %s available.' % pkg_spec
                            if strict:
                                return _mark_fail(msg)
                elif _is_package_installed(base, pkg_spec):
                    if upgrade:
                        try:
                            base.upgrade(pkg_spec)
                        except dnf.exceptions.PackagesNotInstalledError:
                            pass
                else:
                    try:
                        base.install(pkg_spec, strict=strict)
                    except dnf.exceptions.MarkingError:
                        msg = 'No package %s available.' % pkg_spec
                        if strict:
                            return _mark_fail(msg)
                    except dnf.exceptions.DepsolveError:
                        return _mark_fail('Depsolve Error occurred for package %s.' % pkg_spec)
                    except dnf.exceptions.Error:
                        return _mark_fail('Unknown Error occurred for package %s.' % pkg_spec)
            except Exception:
                return _mark_fail('Unknown Error occurred for package %s.' % pkg_spec)
            return {'failed': False, 'msg': msg}


        def _parse_spec_group_file(base, names, update_only):
            pkg_specs, grp_specs, filenames = [], [], []
            already_loaded_comps = False
            for name in names:
                if '://' in name:
                    filenames.append(name)
                elif name.endswith('.rpm'):
                    filenames.append(name)
                elif name.startswith('/'):
                    installed = base.sack.query().filter(provides=name, file=name).installed().run()
                    if installed:
                        pkg_specs.append(installed[0].name)
                    elif not update_only:
                        pkg_specs.append(name)
                elif name.startswith('@') or ('/' in name):
                    if not already_loaded_comps:
                        base.read_comps()
                        already_loaded_comps = True
                    grp_specs.append(name[1:].strip())
                else:
                    pkg_specs.append(name)
            return pkg_specs, grp_specs, filenames


        def _update_only_helper(base, pkgs):
            not_installed = []
            for pkg in pkgs:
                pkg_nevra = str(pkg) if isinstance(pkg, dnf.package.Package) else pkg
                if _is_package_installed(base, pkg_nevra):
                    if isinstance(pkg, dnf.package.Package):
                        base.package_upgrade(pkg)
                    else:
                        base.upgrade(pkg)
                else:
                    not_installed.append(pkg)
            return not_installed


        def _install_remote_rpms_helper(base, filenames, update_only, allow_downgrade):
            pkgs = base.add_remote_rpms(filenames)
            if update_only:
                _update_only_helper(base, pkgs)
            else:
                for pkg in pkgs:
                    if not (_is_newer_version_installed(base, pkg) and not allow_downgrade):
                        base.package_install(pkg, strict=base.conf.strict)


        def _configure_base(base, cfg):
            conf = base.conf
            if cfg.get('conf_file'):
                conf.config_file_path = cfg['conf_file']
            conf.read()
            conf.gpgcheck = not cfg.get('disable_gpg_check', False)
            conf.localpkg_gpgcheck = not cfg.get('disable_gpg_check', False)
            conf.assumeyes = True
            conf.sslverify = cfg.get('sslverify', True)
            conf.installroot = cfg.get('installroot', '/')
            conf.substitutions.update_from_etc(cfg.get('installroot', '/'))
            if cfg.get('exclude'):
                excludes = list(conf.exclude)
                excludes.extend(cfg['exclude'])
                conf.exclude = excludes
            if cfg.get('disable_excludes'):
                disable_excludes = list(conf.disable_excludes)
                if cfg['disable_excludes'] not in disable_excludes:
                    disable_excludes.append(cfg['disable_excludes'])
                conf.disable_excludes = disable_excludes
            if cfg.get('releasever') is not None:
                conf.substitutions['releasever'] = cfg['releasever']
            for opt in ('cachedir', 'logdir', 'persistdir'):
                conf.prepend_installroot(opt)
            if cfg.get('skip_broken'):
                conf.strict = 0
            if cfg.get('nobest') is not None:
                conf.best = not cfg['nobest']
            elif cfg.get('best') is not None:
                conf.best = cfg['best']
            if cfg.get('download_only'):
                conf.downloadonly = True
                if cfg.get('download_dir'):
                    conf.destdir = cfg['download_dir']
            if cfg.get('cacheonly'):
                conf.cacheonly = True
            conf.clean_requirements_on_remove = cfg.get('autoremove', False)
            conf.install_weak_deps = cfg.get('install_weak_deps', True)


        def _transaction_results(base, response_results, has_changes, download_only):
            _probe_state['changed'] = bool(has_changes)
            results = list(response_results)
            if has_changes:
                install_action = 'Downloaded' if download_only else 'Installed'
                for package in base.transaction.install_set:
                    results.append('%s: %s' % (install_action, package))
                for package in base.transaction.remove_set:
                    results.append('Removed: %s' % package)
            return results


        def main(response_results):
            base = dnf.Base()
            _configure_base(base, cfg)

            base.setup_loggers()
            base.init_plugins(set(cfg.get('disable_plugin', [])), set(cfg.get('enable_plugin', [])))
            base.pre_configure_plugins()
            base.read_all_repos()
            for repo_pattern in cfg.get('disablerepo', []):
                if repo_pattern:
                    for repo in base.repos.get_matching(repo_pattern):
                        repo.disable()
            for repo_pattern in cfg.get('enablerepo', []):
                if repo_pattern:
                    for repo in base.repos.get_matching(repo_pattern):
                        repo.enable()
            base.configure_plugins()
            if cfg.get('update_cache'):
                base.update_cache()
            base.fill_sack(load_system_repo='auto')

            add_security_filters = getattr(base, 'add_security_filters', None)
            if callable(add_security_filters):
                filters = {}
                if cfg.get('bugfix'):
                    filters.setdefault('types', []).append('bugfix')
                if cfg.get('security'):
                    filters.setdefault('types', []).append('security')
                if filters:
                    add_security_filters('eq', **filters)
            else:
                filters = []
                if cfg.get('bugfix'):
                    filters.append(base.sack.query().upgrades().filter(advisory_type__eq='bugfix'))
                if cfg.get('security'):
                    filters.append(base.sack.query().upgrades().filter(advisory_type__eq='security'))
                if filters:
                    base._update_security_filters = filters

            state = cfg.get('state') or 'installed'
            update_only = cfg.get('update_only', False)
            allow_downgrade = cfg.get('allow_downgrade', False)
            download_only = cfg.get('download_only', False)
            allowerasing = cfg.get('allowerasing', False)
            names = cfg.get('names', [])

            if names == ['*'] and state == 'latest':
                base.upgrade_all()
                return _transaction_results(base, response_results, base.resolve(allow_erasing=allowerasing), download_only)

            pkg_specs, grp_specs, filenames = _parse_spec_group_file(base, names, update_only)
            pkg_specs = [p.strip() for p in pkg_specs]
            filenames = [f.strip() for f in filenames]
            groups = []
            environments = []
            for group_spec in (g.strip() for g in grp_specs):
                group = base.comps.group_by_pattern(group_spec)
                if group:
                    groups.append(group.id)
                else:
                    environment = base.comps.environment_by_pattern(group_spec)
                    if environment:
                        environments.append(environment.id)
                    else:
                        raise RuntimeError('No group %s available.' % group_spec)

            if state in ('installed', 'present'):
                if filenames:
                    _install_remote_rpms_helper(base, filenames, update_only, allow_downgrade)
                    for filename in filenames:
                        response_results.append('Installed %s' % filename)
                for group in groups:
                    count = base.group_install(group, dnf.const.GROUP_PACKAGE_TYPES)
                    if count == 0:
                        response_results.append('Group %s already installed.' % group)
                    else:
                        response_results.append('Group %s installed.' % group)
                for environment in environments:
                    base.environment_install(environment, dnf.const.GROUP_PACKAGE_TYPES)
                if update_only:
                    for pkg in _update_only_helper(base, pkg_specs):
                        response_results.append('Packages providing %s not installed due to update_only specified' % pkg)
                else:
                    for pkg_spec in pkg_specs:
                        install_result = _mark_package_install(base, pkg_spec, False, allow_downgrade)
                        if not install_result['failed'] and install_result['msg']:
                            response_results.append(install_result['msg'])
            elif state == 'latest':
                if filenames:
                    _install_remote_rpms_helper(base, filenames, update_only, allow_downgrade)
                    for filename in filenames:
                        response_results.append('Installed %s' % filename)
                for group in groups:
                    try:
                        base.group_upgrade(group)
                        response_results.append('Group %s upgraded.' % group)
                    except dnf.exceptions.CompsError:
                        count = base.group_install(group, dnf.const.GROUP_PACKAGE_TYPES)
                        if count == 0:
                            response_results.append('Group %s already installed.' % group)
                        else:
                            response_results.append('Group %s installed.' % group)
                for environment in environments:
                    try:
                        base.environment_upgrade(environment)
                    except dnf.exceptions.CompsError:
                        base.environment_install(environment, dnf.const.GROUP_PACKAGE_TYPES)
                if update_only:
                    for pkg in _update_only_helper(base, pkg_specs):
                        response_results.append('Packages providing %s not installed due to update_only specified' % pkg)
                else:
                    for pkg_spec in pkg_specs:
                        install_result = _mark_package_install(base, pkg_spec, True, allow_downgrade)
                        if not install_result['failed'] and install_result['msg']:
                            response_results.append(install_result['msg'])
            elif state in ('absent', 'removed'):
                for group in groups:
                    try:
                        base.group_remove(group)
                    except dnf.exceptions.CompsError as e:
                        response_results.append('%s' % e)
                for environment in environments:
                    try:
                        base.environment_remove(environment)
                    except dnf.exceptions.CompsError as e:
                        response_results.append('%s' % e)
                for pkg_spec in pkg_specs:
                    try:
                        base.remove(pkg_spec)
                    except dnf.exceptions.MarkingError as e:
                        response_results.append('%s: %s' % (e.value, pkg_spec))
                # ansible's absent path forces allow_erasing=True whatever
                # the task's allowerasing value (dnf.py _ensure_impl sets
                # `allowerasing = True` right before resolve()), so the
                # solver may keep a dependent package installed by adding
                # an alternative provider from the repos.
                allowerasing = True
                if cfg.get('autoremove'):
                    base.autoremove()
            else:
                raise RuntimeError('state %s has no transaction' % state)

            return _transaction_results(base, response_results, base.resolve(allow_erasing=allowerasing), download_only)

        _response_results = []

        try:
            print(json.dumps({'ok': True, 'results': main(_response_results),
                              'changed': _probe_state['changed'], 'failed_any': _probe_state['failed_any']}))
        except dnf.exceptions.DepsolveError as exc:
            # Ansible's module raises its failure AFTER marking the request
            # (dnf.py's _ensure raises _DnfScriptError(msg=, failures=,
            # results=response['results']) from its base.resolve() catch),
            # so the entries marked before the raise - "Group <id>
            # installed." for a group in `name:`, issue #2216 - ride the
            # fatal dict's `results`.
            print(json.dumps({'error': str(exc), 'results': _response_results,
                              'depsolve_error': 'Depsolve Error occurred: %s' % exc}))
        except Exception as exc:
            print(json.dumps({'error': str(exc), 'results': _response_results}))
        PYTHON

      # The `results` entries Ansible's dnf module would carry on its
      # "Failed to install some of the specified packages" fail_json for
      # THIS request - empty when the probe cannot answer (no python
      # dnf bindings on the target, a goal this port cannot mirror),
      # which keeps the caller's historical results [] shape.
      def dnf_transaction_probe_results(names : Array(String)) : Array(String)
        dnf_transaction_probe_results_optional(names) || [] of String
      end

      # The same answer with the "no python-dnf / goal not answerable"
      # case kept distinct (nil), so a caller can fall back to its
      # CLI-parsed entries instead of silently dropping them. state_override
      # lets the autoremove / upgrade-all paths ask about their inferred
      # state before @params carries one.
      def dnf_transaction_probe_results_optional(names : Array(String), state_override : String? = nil) : Array(String)?
        return nil unless transaction_probe_dnf4?
        config = dnf_transaction_probe_config(names, state_override)
        run_dnf_transaction_probe(config)
      end

      # The success-path outcome: results plus whether the replay resolved
      # a real transaction or marked any requested spec unresolvable - nil
      # when the probe could not answer (so the caller runs the CLI).
      def dnf_transaction_probe_outcome_optional(names : Array(String), state_override : String? = nil) : NamedTuple(changed: Bool, failed_any: Bool, results: Array(String), depsolve_error: String?)?
        return nil unless transaction_probe_dnf4?
        config = dnf_transaction_probe_config(names, state_override)
        run_dnf_transaction_probe_outcome(config)
      end

      # A depsolve failure's `results` are only the entries the module had
      # already marked before resolve() raised. Plain package specs mark
      # silently, so the answer is [] without replaying the whole solve in
      # a second interpreter; skipping that redundant solve also keeps a
      # real host's async dnf failure inside its first poll tick instead of
      # printing an extra ASYNC POLL line real never prints (issue #2973).
      def dnf_depsolve_failure_results(names : Array(String)) : Array(String)
        return [] of String if plain_specs_provably_empty?(names)
        dnf_transaction_probe_results(names)
      end

      # An install failure whose every requested spec is a plain package
      # the repos cannot name marks nothing before resolve(), so ansible's
      # fail_json carries results [] without a second solve; skipping that
      # probe is the install-failure twin of the depsolve shortcut above
      # (issue #2994: the same extra ASYNC POLL line on a missing-package
      # install).
      def dnf_install_failure_results(names : Array(String), failures : Array(String)) : Array(String)
        return [] of String if install_results_provably_empty?(names, failures)
        dnf_transaction_probe_results(names)
      end

      private def install_results_provably_empty?(names : Array(String), failures : Array(String)) : Bool
        return false unless plain_specs_provably_empty?(names)
        return false if names.empty?
        missing = missing_specs_from_failures(failures)
        return false if missing.empty?
        names.all? { |name| name.in?(missing) }
      end

      private def plain_specs_provably_empty?(names : Array(String)) : Bool
        return false if true?(@params["update_only"]?)
        return false if true?(@params["skip_broken"]?)
        return false unless (@params["state"]? || "installed").in?("installed", "present", "latest")
        names.all? { |name| !pre_resolve_result_spec?(name) }
      end

      private def pre_resolve_result_spec?(name : String) : Bool
        name.starts_with?('@') || name.includes?("://") || name.ends_with?(".rpm") || name.includes?('/')
      end

      # The transaction ansible's dnf module resolves for a REMOVAL, as its
      # own `results` entries ("Installed: <nevra>" for providers the
      # solver adds, "Removed: <nevra>" for everything it erases) - nil
      # when the probe cannot answer, so the caller keeps the historical
      # bare-`dnf remove` behavior.
      #
      # This is the case the `dnf remove` CLI cannot reproduce: ansible's
      # absent goal fill_sack()s the available repos and resolves with
      # allow_erasing forced on (dnf.py _ensure_impl), so a removal that
      # would strand an installed package's requirement keeps that package
      # and installs an alternative provider from the repos. shomatan.cron
      # (issue #1794): `yum: name=cronie-anacron state=absent` installs
      # cronie-noanacron to satisfy cronie's `dailyjobs`, leaving cronie -
      # and crond - untouched, while the CLI deliberately drops the
      # available repos ("disable all available repos to delete whole
      # dependency tree instead of replacing removable package with
      # available packages", dnf/cli/commands/remove.py) and erases cronie
      # along with it.
      def dnf_removal_transaction(names : Array(String)) : Array(String)?
        return nil unless transaction_probe_dnf4?
        # --downloadonly/download_only resolves a download-only plan this
        # replay does not model.
        return nil if true?(@params["download_only"]?)
        config = dnf_transaction_probe_config(names)
        config["state"] = JSON::Any.new("absent")
        # An empty answer means the bindings loaded but the goal itself was
        # not answerable ({"error": ...}); a real removal of installed names
        # always resolves at least one "Removed:" entry, so nil here keeps
        # the caller's historical bare-`dnf remove` behavior.
        answer = run_dnf_transaction_probe(config)
        answer.nil? || answer.empty? ? nil : answer
      end

      # Runs the embedded replay with *config* through the target's first
      # interpreter that can import python-dnf. nil means no interpreter
      # could run it; an empty list means the bindings loaded but the goal
      # itself was not answerable (parse_probe_output's {"error": ...}).
      private def run_dnf_transaction_probe(config : Hash(String, JSON::Any)) : Array(String)?
        payload = Base64.strict_encode(config.to_json)
        program = "import base64,json\ncfg=json.loads(base64.b64decode('#{payload}').decode())\n" + PROBE_PROGRAM
        # base64 keeps the -c script free of quotes/metacharacters of its
        # own: it rides through remote_exec's shell path untouched.
        wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(program)}\"))"
        PROBE_INTERPRETERS.each do |interpreter|
          result = remote_exec("#{interpreter} -c '#{wrapped}'")
          parsed = parse_probe_output(result[:stdout])
          return parsed if parsed
        end
        nil
      end

      # dnf5's module resolves through libdnf5 and reports ITS OWN
      # results shapes (plugins/dnf5.cr), so the dnf4 replay above must
      # not answer for that backend even on a host where the dnf4
      # bindings happen to be importable too. Overridden in plugins/dnf5.cr
      # and by the dnf/yum plugins' own dnf5 dispatch (issue #3119).
      private def transaction_probe_dnf4? : Bool
        true
      end

      # The module's own request/options as the embedded script sees
      # them - state defaults to "installed" exactly like dnf.py's run()
      # does when the task omits it.
      private def dnf_transaction_probe_config(names : Array(String), state_override : String? = nil) : Hash(String, JSON::Any)
        config = {
          "names"             => JSON::Any.new(names.map { |name| JSON::Any.new(name) }),
          "state"             => JSON::Any.new(state_override || @params["state"]? || "installed"),
          "update_only"       => JSON::Any.new(true?(@params["update_only"]?)),
          "allow_downgrade"   => JSON::Any.new(true?(@params["allow_downgrade"]?)),
          "download_only"     => JSON::Any.new(true?(@params["download_only"]?)),
          "allowerasing"      => JSON::Any.new(true?(@params["allowerasing"]?)),
          "update_cache"      => JSON::Any.new(true?(@params["update_cache"]?)),
          "download_dir"      => JSON::Any.new(@params["download_dir"]?),
          "conf_file"         => JSON::Any.new(@params["conf_file"]?),
          "installroot"       => JSON::Any.new(@params["installroot"]? || "/"),
          "releasever"        => JSON::Any.new(@params["releasever"]?),
          "disable_gpg_check" => JSON::Any.new(true?(@params["disable_gpg_check"]?)),
          "sslverify"         => JSON::Any.new(!false?(@params["sslverify"]?)),
          "enablerepo"        => param_list("enablerepo"),
          "disablerepo"       => param_list("disablerepo"),
          "exclude"           => param_list("exclude"),
          "disable_excludes"  => JSON::Any.new(@params["disable_excludes"]?),
          "skip_broken"       => JSON::Any.new(true?(@params["skip_broken"]?)),
          "nobest"            => tri_state_param("nobest"),
          "best"              => tri_state_param("best"),
          "cacheonly"         => JSON::Any.new(true?(@params["cacheonly"]?)),
          "install_weak_deps" => JSON::Any.new(!false?(@params["install_weak_deps"]?)),
          "autoremove"        => JSON::Any.new(true?(@params["autoremove"]?)),
          "security"          => JSON::Any.new(true?(@params["security"]?)),
          "bugfix"            => JSON::Any.new(true?(@params["bugfix"]?)),
          "disable_plugin"    => param_list("disable_plugin"),
          "enable_plugin"     => param_list("enable_plugin"),
        } of String => JSON::Any
        config
      end

      # A list-shaped option as yumdnf's argument spec accepts it: a
      # JSON array or a comma-separated string (build_dnf_options'
      # enablerepo parsing), else empty.
      private def param_list(key : String) : JSON::Any
        raw = @params[key]?
        return JSON::Any.new([] of JSON::Any) unless raw
        begin
          if parsed = JSON.parse(raw).as_a?
            return JSON::Any.new(parsed)
          end
        rescue
        end
        JSON::Any.new(raw.split(",").reject(&.strip.empty?).map { |entry| JSON::Any.new(entry.strip) })
      end

      # nobest/best are tri-state in the module (unset keeps the distro
      # default; only an explicit value forces conf.best) - absent is
      # Python None, never False.
      private def tri_state_param(key : String) : JSON::Any
        raw = @params[key]?
        return JSON::Any.new(nil) unless raw
        JSON::Any.new(true?(raw))
      end

      # The `list:` query twin of PROBE_PROGRAM: ansible's dnf module
      # builds its list results from python-dnf's own sack queries (order,
      # installed+available rows, epoch-prefixed envra/nevra, repo ids and
      # yumstate), which no dnf CLI listing reproduces byte for byte.
      # Mirrors _embed/dnf.py's list_items/_setup_base/_package_to_dict
      # against the same request config.
      LIST_PROBE_PROGRAM = <<-PYTHON
        import json

        import dnf
        import dnf.const
        import dnf.exceptions
        import dnf.package
        import dnf.subject
        import dnf.util


        def _configure_base(base, cfg):
            warnings = []
            conf = base.conf
            conf_file = cfg.get('conf_file')
            if conf_file:
                conf.config_file_path = conf_file
            conf.read()
            conf.debuglevel = 0
            disable_gpg_check = cfg.get('disable_gpg_check', False)
            conf.gpgcheck = not disable_gpg_check
            conf.localpkg_gpgcheck = not disable_gpg_check
            conf.assumeyes = True
            conf.sslverify = cfg.get('sslverify', True)
            installroot = cfg.get('installroot', '/')
            conf.installroot = installroot
            conf.substitutions.update_from_etc(installroot)
            if cfg.get('exclude'):
                excludes = list(conf.exclude)
                excludes.extend(cfg['exclude'])
                conf.exclude = excludes
            if cfg.get('disable_excludes'):
                disable_excludes = list(conf.disable_excludes)
                if cfg['disable_excludes'] not in disable_excludes:
                    disable_excludes.append(cfg['disable_excludes'])
                    conf.disable_excludes = disable_excludes
            if cfg.get('releasever') is not None:
                conf.substitutions['releasever'] = cfg['releasever']
            if conf.substitutions.get('releasever') is None:
                warnings.append('Unable to detect release version (use "releasever" option to specify release version)')
                conf.substitutions['releasever'] = ''
            for opt in ('cachedir', 'logdir', 'persistdir'):
                conf.prepend_installroot(opt)
            if cfg.get('skip_broken'):
                conf.strict = 0
            if cfg.get('nobest') is not None:
                conf.best = not cfg['nobest']
            elif cfg.get('best') is not None:
                conf.best = cfg['best']
            if cfg.get('download_only'):
                conf.downloadonly = True
                if cfg.get('download_dir'):
                    conf.destdir = cfg['download_dir']
            if cfg.get('cacheonly'):
                conf.cacheonly = True
            conf.clean_requirements_on_remove = cfg.get('autoremove', False)
            conf.install_weak_deps = cfg.get('install_weak_deps', True)
            return warnings


        def _package_to_dict(package):
            result = {
                'name': package.name,
                'arch': package.arch,
                'epoch': '%s' % package.epoch,
                'release': package.release,
                'version': package.version,
                'repo': package.repoid,
            }
            result['envra'] = '%s:%s-%s-%s.%s' % (package.epoch, package.name, package.version, package.release, package.arch)
            result['nevra'] = result['envra']
            if package.installtime == 0:
                result['yumstate'] = 'available'
            else:
                result['yumstate'] = 'installed'
            return result


        def main():
            base = None
            try:
                base = dnf.Base()
                warnings = _configure_base(base, cfg)
                base.setup_loggers()
                base.init_plugins(set(cfg.get('disable_plugin', [])), set(cfg.get('enable_plugin', [])))
                base.pre_configure_plugins()
                base.read_all_repos()
                for repo_pattern in cfg.get('disablerepo', []):
                    if repo_pattern:
                        for repo in base.repos.get_matching(repo_pattern):
                            repo.disable()
                for repo_pattern in cfg.get('enablerepo', []):
                    if repo_pattern:
                        for repo in base.repos.get_matching(repo_pattern):
                            repo.enable()
                if cfg.get('disable_gpg_check'):
                    for repo in base.repos.iter_enabled():
                        repo.gpgcheck = False
                        repo.repo_gpgcheck = False
                base.configure_plugins()
                if cfg.get('update_cache'):
                    base.update_cache()
                base.fill_sack(load_system_repo='auto')
                if cfg.get('bugfix') or cfg.get('security'):
                    add_security_filters = getattr(base, 'add_security_filters', None)
                    if callable(add_security_filters):
                        filters = {}
                        if cfg.get('bugfix'):
                            filters.setdefault('types', []).append('bugfix')
                        if cfg.get('security'):
                            filters.setdefault('types', []).append('security')
                        if filters:
                            add_security_filters('eq', **filters)
                    else:
                        filters = []
                        if cfg.get('bugfix'):
                            filters.append(base.sack.query().upgrades().filter(advisory_type__eq='bugfix'))
                        if cfg.get('security'):
                            filters.append(base.sack.query().upgrades().filter(advisory_type__eq='security'))
                        if filters:
                            base._update_security_filters = filters
                command = cfg.get('list_command')
                if command == 'updates':
                    command = 'upgrades'
                if command == 'installed':
                    results = list(base.sack.query().installed())
                elif command == 'upgrades':
                    results = list(base.sack.query().upgrades())
                elif command == 'available':
                    results = list(base.sack.query().available())
                elif command in ['repos', 'repositories']:
                    results = [{'repoid': repo.id, 'state': 'enabled'} for repo in base.repos.iter_enabled()]
                else:
                    results = list(dnf.subject.Subject(command).get_best_query(base.sack))
                out = []
                for package in results:
                    if isinstance(package, dnf.package.Package):
                        out.append(_package_to_dict(package))
                    else:
                        out.append(package)
                return {'results': out, 'warnings': warnings}
            except Exception as e:
                return {'results': [], 'warnings': [], 'failed': True, 'msg': '%s' % e}
            finally:
                if base:
                    base.close()

        print(json.dumps(main()))
        PYTHON

      # The list answer as the probe emitted it (JSON object with results/
      # warnings, or failed/msg), nil when no interpreter can import dnf.
      def dnf_list_probe_answer(query : String) : JSON::Any?
        return nil unless transaction_probe_dnf4?
        config = dnf_transaction_probe_config([] of String)
        config["list_command"] = JSON::Any.new(query)
        payload = Base64.strict_encode(config.to_json)
        program = "import base64,json\ncfg=json.loads(base64.b64decode('#{payload}').decode())\n" + LIST_PROBE_PROGRAM
        wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(program)}\"))"
        PROBE_INTERPRETERS.each do |interpreter|
          result = remote_exec("#{interpreter} -c '#{wrapped}'")
          parsed = parse_probe_json_object(result[:stdout])
          return parsed if parsed
        end
        nil
      end

      # _configure_base's two pre-flight checks (ansible-core 2.21's
      # embedded dnf script): an unreadable conf_file and a missing
      # installroot both fail before any repo/sack work, with the
      # script's own msg and the empty-failures fail_json shape.
      # dnf.Base() seeds substitutions from the controller's own
      # os-release before _configure_base applies installroot, so an
      # installroot without its own os-release still resolves $releasever
      # from the host; the CLI derives it from --installroot instead and
      # leaves $releasever literal. Pass the host's major version to match.
      private def host_releasever(installroot : String? = nil) : String
        root_os = installroot && !installroot.empty? && installroot != "/" ? "#{installroot.chomp("/")}/etc/os-release" : nil
        script = String.build do |io|
          io << "rv=\"\"; "
          if path = root_os
            q = shell_single_quote(path)
            io << "if [ -r " << q << " ]; then . " << q << " 2>/dev/null; rv=\"${VERSION_ID%%.*}\"; fi; "
          end
          io << "if [ -z \"$rv\" ]; then . /etc/os-release 2>/dev/null; rv=\"${VERSION_ID%%.*}\"; fi; "
          io << "if [ -z \"$rv\" ]; then rv=$(rpm -E %{rhel} 2>/dev/null); fi; printf '%s' \"$rv\""
        end
        remote_exec(script)[:stdout].strip
      end

      private def dnf_config_precheck_failure : PluginResult?
        if conf_file = @params["conf_file"]?
          unless conf_file.empty?
            if remote_exec("test -r #{shell_single_quote(conf_file)}")[:exit_code] != 0
              return PluginResult.new(
                changed: false, failed: true,
                msg: "cannot read configuration file: #{conf_file}",
                results: [] of String, rc: 1,
                key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
              )
            end
          end
        end
        if installroot = @params["installroot"]?
          if remote_exec("test -d #{shell_single_quote(installroot)}")[:exit_code] != 0
            return PluginResult.new(
              changed: false, failed: true,
              msg: "Installroot #{installroot} must be a directory",
              results: [] of String, rc: 1,
              key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
            )
          end
        end
        nil
      end

      private def parse_probe_json_object(stdout : String) : JSON::Any?
        line = stdout.strip.lines.last?
        return nil unless line
        parsed = JSON.parse(line)
        parsed.as_h? ? parsed : nil
      rescue JSON::ParseException
        nil
      end

      private def run_dnf_transaction_probe_outcome(config : Hash(String, JSON::Any)) : NamedTuple(changed: Bool, failed_any: Bool, results: Array(String), depsolve_error: String?)?
        payload = Base64.strict_encode(config.to_json)
        program = "import base64,json\ncfg=json.loads(base64.b64decode('#{payload}').decode())\n" + PROBE_PROGRAM
        wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(program)}\"))"
        PROBE_INTERPRETERS.each do |interpreter|
          result = remote_exec("#{interpreter} -c '#{wrapped}'")
          parsed = parse_probe_outcome(result[:stdout])
          return parsed if parsed
        end
        nil
      end

      private def parse_probe_outcome(stdout : String) : NamedTuple(changed: Bool, failed_any: Bool, results: Array(String), depsolve_error: String?)?
        parsed = JSON.parse(stdout.strip.lines.last? || "")
        raw = parsed.as_h? || return nil
        if depsolve_error = raw["depsolve_error"]?.try(&.as_s?)
          results = raw["results"]?.try(&.as_a?) || return nil
          return {changed: false, failed_any: true, results: results.map(&.as_s), depsolve_error: depsolve_error}
        end
        return nil unless raw["ok"]?.try(&.as_bool?) == true
        results = raw["results"]?.try(&.as_a?) || return nil
        {changed:        raw["changed"]?.try(&.as_bool?) || false,
         failed_any:     raw["failed_any"]?.try(&.as_bool?) || false,
         results:        results.map(&.as_s),
         depsolve_error: nil}
      rescue JSON::ParseException
        nil
      end

      # A probe that ran prints exactly one JSON object: {"results": [...]}
      # on an answer, {"error": ..., "results": [...]} when the goal is
      # not answerable (the entries the module had already marked ride
      # along, see the PROBE_PROGRAM's exception handler). Anything else
      # (no output at all, a traceback) means THIS interpreter could not
      # run the probe - try the next one.
      private def parse_probe_output(stdout : String) : Array(String)?
        parsed = JSON.parse(stdout.strip.lines.last? || "")
        return nil unless parsed.as_h?
        if error = parsed["error"]?
          return nil unless error.as_s?
          marked = parsed["results"]?.try(&.as_a?)
          return marked ? marked.map(&.as_s) : [] of String
        end
        results = parsed["results"]?.try(&.as_a?) || return nil
        results.map(&.as_s)
      rescue JSON::ParseException
        nil
      end
    end
  end
end
