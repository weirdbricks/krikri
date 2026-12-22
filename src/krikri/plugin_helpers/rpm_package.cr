require "json"
require "./dnf_install_failures"
require "./dnf_transaction_probe"
require "./facts_gatherer"
require "./fill_sack_probe"
require "./python_dnf_probe"
require "./remote_rpm_staging"
require "./repo_cache_refresh"
require "./rpm_spec_probe"
require "./yumdnf_name_request"
require "../base_plugin"

module Krikri
  module PluginHelpers
    # Shared implementation for the RPM-family package-manager plugins
    # (`plugins/yum.cr`, `plugins/dnf.cr`): every method here was a
    # byte-identical (modulo the binary name / comment verbosity) copy
    # in both files, and the copies had already drifted once (yum's
    # install path gained the classify/batch refactor dnf never got).
    # Included as INSTANCE methods into both plugin classes, so they
    # dispatch through the includer's own remote_exec/@params/true? -
    # the only per-plugin input is #pkg_manager_binary, which each
    # plugin defines as a one-liner.
    #
    # NOTE: the two plugins' `execute` and install/absent handling are
    # still per-plugin (yum's install path has the newer classify/batch
    # shape; dnf's is the older monolith) - unify those only as part of
    # a deliberate behavioral alignment, not by wholesale deletion.
    module RpmPackage
      # The dnf-module failure wording/key order for a failed install
      # batch comes from the shared DnfInstallFailures parser
      # (plugin_helpers/dnf_install_failures.cr) - plugins/package.cr's
      # own dnf/yum shell-out needs the identical shape and can't include
      # this module (it also serves apt).
      include DnfInstallFailures
      include DnfTransactionProbe
      include PythonDnfProbe
      include RemoteRpmStaging
      include RepoCacheRefresh
      include RpmSpecProbe
      # ----- shared execution path (moved verbatim from yum.cr, whose
      # install path was the more-refactored of the two; dnf.cr now
      # delegates to the same methods instead of carrying an older,
      # drifted copy) -----

      private alias BatchOutcome = NamedTuple(changed: Bool, message: String?, output: String, failure: PluginResult?)

      # ------------------------------------------------------------------
      # ansible-core 2.19.11 registered-result shapes for the
      # dnf-family backends (each observed through `{{ r | to_json }}` on
      # a registered task - fedora:41 container for dnf5, Rocky Linux 9
      # for dnf, one FRESH host per engine so both engines saw identical
      # host state):
      #
      #   The `dnf:` ACTION plugin dispatches on the host's pkg_mgr fact
      #   (or an explicit use_backend), so the SAME task registers a
      #   DIFFERENT key order per backend:
      #   - dnf4 (Rocky 9, `dnf.py`): the module's own `response` dict,
      #     initialized msg/changed/results/rc and exited via
      #     exit_json(**response): msg, changed, results, rc, failed -
      #     msg "Nothing to do" on a no-op, "" on a real transaction,
      #     results holding "Installed: <nevra>" / "Removed: <nevra>"
      #     entries.
      #   - dnf5 (Fedora 41, `dnf5.py`): a literal
      #     exit_json(results=, changed=, msg=, rc=) call, so THAT path
      #     keeps the kwargs order: results, changed, msg, rc, failed.
      #   update_cache only is a literal exit_json(msg=, changed=,
      #   results=, rc=) call on BOTH backends, so that path keeps the
      #   module's kwargs order: msg, changed, results, rc, failed - msg
      #   "Cache updated".
      #   `list:` (list_items' exit_json(msg="", results=results); dnf5
      #   adds rc=0): msg, results[, rc], with `changed` backfilled by
      #   the CONTROLLER after `failed`.
      #   failure (failure_response = msg/failures/results/rc): msg,
      #   failures, results, rc, failed.
      #
      # `ansible_facts` and `warnings` also appear in Ansible's registered
      # result (the interpreter-discovery warning and the fact the
      # controller merges in) but have no krikri equivalent - same as
      # every other plugin pinned in this sweep.
      DNF_TRANSACTION_ORDER  = %w[msg changed results rc failed]
      DNF5_TRANSACTION_ORDER = %w[results changed msg rc failed]
      DNF_CACHE_ORDER        = %w[msg changed results rc failed]
      # `list:` - Ansible's exit_json(msg="", results=results) carries no
      # `changed`, so the CONTROLLER backfills it after `failed`; dnf4
      # passes no rc at all, dnf5 passes rc=0 (both observed live, in
      # this order, on their respective hosts).
      DNF4_LIST_ORDER   = %w[msg results]
      DNF5_LIST_ORDER   = %w[msg results rc]
      DNF_FAILURE_ORDER = %w[msg failures results rc failed]

      # The 2.21 dnf module's blanket-handler failure order (see
      # unknown_error_failure and DnfInstallFailures::
      # DNF_UNKNOWN_ERROR_ORDER, where it is defined for every
      # blanket-shape emitter): msg, results and rc from the embedded
      # script's own dict, `changed` from the module wrapper and `failed`
      # from the controller - with no `failures` key, which the wrapper
      # only forwards when the list is non-empty (issue #932).

      # The transaction success key order an includer emits - dnf4/yum
      # (the response-dict order) by default, dnf5's kwargs order where
      # the backend resolves to dnf5 (plugins/dnf5.cr always;
      # plugins/dnf.cr and plugins/yum.cr when the action's backend
      # resolution gets there - an explicit use/use_backend: dnf5 or a
      # pkg_mgr fact of dnf5).
      private def transaction_key_order : Array(String)
        @dnf5_backend ? DNF5_TRANSACTION_ORDER : DNF_TRANSACTION_ORDER
      end

      # The key order an includer uses for a `list:` query result - dnf's
      # own list_items() passes no rc, dnf5's does.
      private def list_result_key_order : Array(String)
        @dnf5_backend ? DNF5_LIST_ORDER : DNF4_LIST_ORDER
      end

      # The msg Ansible reports for a cache-only refresh. dnf and dnf5 both
      # use "Cache updated" (their own run() early-exit).
      private def cache_updated_msg : String
        "Cache updated"
      end

      # Ansible's `results` entries are built from the RPM database, not
      # from the requested spec: "Installed: sl-5.02-22.fc41.x86_64".
      # Ask rpm for the installed NEVRA of `pkg` (name-version-release
      # .arch, epoch omitted when zero) and fall back to the requested
      # spec for anything rpm cannot name (a group, a URL/local RPM, a
      # virtual provide) - a stable, deterministic string either way.
      private def rpm_nevra(pkg : String) : String
        # A downloaded remote RPM is staged to a local file (see handle_install),
        # which the RPM database does not know by path: `rpm -q <path>` falls
        # back to the path and leaks the temp name into "Installed:". Ansible's
        # remote-rpm results name the package from the file's own header, so
        # query the file with `rpm -qp` instead.
        query = local_rpm_file?(pkg) ? "rpm -qp" : "rpm -q"
        result = remote_exec_tolerating_unknown_repo(
          "#{query} --qf '#{RPM_GLOB_NEVRA_QUERYFORMAT}' #{quote_package(pkg)}"
        )
        out = result[:stdout].strip
        return pkg if result[:exit_code] != 0 || out.empty? || out.includes?("not installed")
        out
      end

      # The dnf module's results entries spell a package with its epoch
      # ("Removed: nmap-3:7.92-5.el9.x86_64"); RPM_NEVRA_QUERYFORMAT omits
      # it, so the glob expansion below asks for the epoch-carrying form.
      RPM_GLOB_NEVRA_QUERYFORMAT = "%{NAME}-%|EPOCH?{%{EPOCH}:}|%{VERSION}-%{RELEASE}.%{ARCH}"

      # Every installed NEVRA a glob spec matches, epoch included - the
      # expansion ansible's dnf module gets from base.remove(), which marks
      # each installed package whose name the pattern matches (live-verified
      # on Rocky 9: `dnf: name: "nmap*" state: absent` removes and reports
      # both nmap and nmap-ncat).
      #
      # `rpm -q <glob>` cannot answer it: rpm pattern-matches the installed
      # database only for `rpm -qa`, and `rpm -q 'nmap*'` prints "package
      # nmap* is not installed" and exits 1 even on a host with nmap
      # installed - which is why a wildcard removal matched nothing before.
      private def rpm_installed_glob_nevras(spec : String) : Array(String)
        result = remote_exec("rpm -qa --qf '#{RPM_GLOB_NEVRA_QUERYFORMAT}\\n' #{shell_single_quote(spec)} 2>/dev/null")
        return [] of String if result[:exit_code] != 0
        result[:stdout].each_line.map(&.strip).reject(&.empty?).to_a
      end

      # The transaction success shape: results, changed, msg, rc, failed.
      # Real leaves msg EMPTY on a transaction it performed and says
      # "Nothing to do" when the transaction resolved to nothing, so an
      # empty msg must actually be emitted (include_empty_msg).
      private def transaction_result(changed : Bool, results : Array(String) = [] of String) : PluginResult
        PluginResult.new(
          changed: changed,
          failed: false,
          msg: changed ? "" : "Nothing to do",
          include_empty_msg: true,
          results: results,
          rc: 0,
          key_order: transaction_key_order
        )
      end

      # Real's `dnf:` ACTION plugin fetches the pkg_mgr fact on demand for a
      # fact-less host (gather_facts: false) and puts it on the RESULT, so
      # the registered task carries `ansible_facts: {pkg_mgr: <backend>}` -
      # issue #844's registered `r` had exactly that, and a task that only
      # checks `r.results | length > 0` is unaffected by it but any
      # `r.ansible_facts.pkg_mgr` reference is. A task that pinned the
      # backend itself (use_backend:) never runs that fetch in real, and a
      # module result that ships its own ansible_facts (interpreter
      # discovery) replaces the action plugin's on the wire, so it never
      # surfaces here.
      #
      # The attach rides FAILED results too (issue #1063): real's action
      # sets `result['ansible_facts']` BEFORE running the backend module,
      # and `result.update(module_result)` only replaces it when the
      # payload ships an `ansible_facts` key of its own - so a dnf failure
      # like "Failed to install some of the specified packages" carries
      # the fetched fact whenever its payload has none (issue #1063's
      # 2.21.5 capture, live-verified vs 2.21.6 on AL2023 where the failed
      # fatal AND registered dicts both read {"pkg_mgr": "dnf"}). The two
      # shapes without the fact are the payload-with-its-own-facts replace
      # above and a fetch that never ran (the fact already known from
      # vars); the earlier "failed results never carry it" reading (#894)
      # over-generalized runs where one of those two applied. A third
      # shape without the fact is a delegated task lacking
      # `delegate_facts: true` (real's action gates the attach on it,
      # issue #1498). The backend-resolution tuple failure keeps its own
      # ansible_facts the same way - real's action-level fatal carries it
      # (#768), unless the task is delegated without delegate_facts.
      # Only the module invocations real ansible routes through its dnf
      # ACTION plugin (`dnf:`, and `yum:` via its redirect to dnf) ever
      # carry this attach: upstream ships no plugins/action/dnf5.py, so the
      # dnf5 MODULE runs under the controller's `normal` action, which
      # fetches no pkg_mgr fact and attaches none - a dnf5 task's
      # registered and failed dicts carry no ansible_facts even on a
      # gather_facts: false host (issue #1114's podman kpg diffs vs
      # ansible). Includers whose real counterpart is NOT action-dispatched
      # override this to false.
      private def attaches_pkg_mgr_fact? : Bool
        true
      end

      # WHICH fact the payload carries: when the on-demand fetch ran, real's
      # action instance has usually ALSO run interpreter discovery, and that
      # fact replaces the pkg_mgr one on the backend module's payload.
      # Discovery runs on the FETCH itself (the host's first module
      # execution) and `_execute_module` then stamps
      # `ansible_facts.discovered_interpreter_python` onto EVERY module
      # result of that action instance (the key is never reset) - so the
      # backend module's payload carries its own ansible_facts and
      # `result.update(module_result)` REPLACES the action's {"pkg_mgr": ...}
      # with exactly that one key. Live-verified vs 2.21.6 on a Rocky 10
      # podman pair: both the failed unsupported-params fatal AND a
      # successful registered result read
      # {"discovered_interpreter_python": "/usr/bin/python3.12"} (issue
      # #1113/#1116, the same signature #894 split from). modify_module only
      # raises InterpreterDiscoveryRequiredError for an unset or auto*
      # interpreter, so two shapes keep the action's pkg_mgr fact instead:
      # a configured ansible_python_interpreter (#1063's AL2023 capture -
      # the role-tester inventories pin the interpreter), and a host whose
      # discovery already ran earlier in the run (the fact persisted from
      # that first task's result; #894's later-task shape, where the fetch
      # still runs and the pkg_mgr fact survives).
      private def module_payload_ansible_facts : JSON::Any
        return JSON::Any.new({"pkg_mgr" => JSON::Any.new(pkg_mgr_fact)}) unless interpreter_discovery_runs?
        JSON::Any.new({"discovered_interpreter_python" => JSON::Any.new(discovered_interpreter_path)})
      end

      private def interpreter_discovery_runs? : Bool
        return false if @vars["discovered_interpreter_python"]?.try(&.as_s?)
        interpreter = @vars["ansible_python_interpreter"]?.try(&.as_s?)
        return true if interpreter.nil? || interpreter.empty?
        interpreter.starts_with?("auto")
      end

      # Runs ansible's discovery bootstrap on the machine this plugin
      # executes on - the same "the plugin RUNS ON the target" premise the
      # pkg_mgr probe above relies on, so the value matches what real's
      # discover_interpreter resolves through the connection.
      protected def discovered_interpreter_path : String
        FactsGatherer.discover_python_interpreter[0]
      end

      # _handle_aliases's both-spellings warnings, snapshotted before
      # yumdnf_resolve_aliases! folded the aliases into their canonical
      # keys (a purely `pkg:`-spelled task has no `name` on the wire, so
      # real does not warn about it).
      @yumdnf_alias_warnings = [] of String

      # Real's _handle_aliases (module_utils/common/parameters.py),
      # which AnsibleModule runs before any other argument check: a
      # present `pkg` overwrites `name` and a present `expire-cache`
      # overwrites `update_cache` - value, explicit-null marker and
      # native non-string value alike - while both spellings stay in
      # the params dict (the warnings below key off that). Resolving
      # once here keeps every later check (null-list gate, name-dict
      # gate, space-separated check, cache refresh) reading the same
      # winning values real reads. Live-verified vs 2.21.6, issue
      # #2553: `name: "htop vim"` with `pkg: zed` proceeds (zed wins),
      # `pkg: "a b"` with a clean name fails the space check,
      # `pkg: null` fails the NoneType list gate, `name: {a: b}` with a
      # scalar pkg passes while the reverse fails as dict-typed name.
      private def yumdnf_resolve_aliases! : Nil
        # _handle_aliases only WARNS when both spellings were in the task
        # args (`if k in parameters` before the overwrite adds the
        # canonical key). Snapshot that here, before the fold below adds
        # `name`/`update_cache`: a task spelling only `pkg:` must not warn
        # (issue #2553, live-verified vs 2.21.6).
        @yumdnf_alias_warnings = [] of String
        if @params.has_key?("pkg") && @params.has_key?("name")
          @yumdnf_alias_warnings << "Both option name and its alias pkg are set."
        end
        if @params.has_key?("expire-cache") && @params.has_key?("update_cache")
          @yumdnf_alias_warnings << "Both option update_cache and its alias expire-cache are set."
        end
        if @params.has_key?("pkg")
          @params["name"] = @params["pkg"]
          if explicit_null_param?("pkg")
            @null_params << "name"
          else
            @null_params.delete("name")
          end
          if (native = non_string_param("pkg"))
            @non_string_params["name"] = native
          else
            @non_string_params.delete("name")
          end
        end
        if @params.has_key?("expire-cache")
          @params["update_cache"] = @params["expire-cache"]
          if explicit_null_param?("expire-cache")
            @null_params << "update_cache"
          else
            @null_params.delete("update_cache")
          end
          if (native = non_string_param("expire-cache"))
            @non_string_params["update_cache"] = native
          else
            @non_string_params.delete("update_cache")
          end
        end
      end

      # AnsibleModule's _handle_aliases warn()s "Both option <opt> and
      # its alias <alias> are set." during argument validation when a
      # task gives both spellings, and the warning rides EVERY result
      # (fail_json exits included) in the `warnings` list the controller
      # appends after the module dict (live-verified vs 2.21.6 for
      # name+pkg, issue #2538). yumdnf's two aliased options are name/pkg
      # and update_cache/expire-cache.
      private def yumdnf_alias_warnings : Array(String)
        @yumdnf_alias_warnings
      end

      private def attach_yumdnf_alias_warnings(result : PluginResult) : PluginResult
        return result if @backend_resolution_failed
        warnings = yumdnf_alias_warnings
        return result if warnings.empty?
        existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
        texts = existing.map { |entry| entry.as_s? || entry.to_s }
        warnings.each { |warning| texts << warning unless texts.includes?(warning) }
        result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
        result
      end

      def finalize_result(result : PluginResult) : PluginResult
        return attach_yumdnf_alias_warnings(result) unless attaches_pkg_mgr_fact?
        # A backend-resolution failure never dispatched the backend
        # module, so there is no module payload whose facts could join
        # the action-level one.
        return attach_yumdnf_alias_warnings(result) if @backend_resolution_failed
        return attach_yumdnf_alias_warnings(result) unless action_fallback_ran?
        return attach_yumdnf_alias_warnings(result) if result.extra.has_key?("ansible_facts")
        # With `delegate_to:` and no `delegate_facts: true` real attaches
        # neither fact: the action's pkg_mgr attach is gated on it, and
        # interpreter discovery is stashed in ansible_delegated_vars
        # instead of being propagated onto the result (see
        # action_pkg_mgr_fact_allowed?).
        return attach_yumdnf_alias_warnings(result) unless action_pkg_mgr_fact_allowed?
        result.extra["ansible_facts"] = module_payload_ansible_facts
        if order = result.key_order
          result.key_order = ["ansible_facts"] + order
        end
        attach_yumdnf_alias_warnings(result)
        result
      end

      # Real's dnf ACTION plugin skips its `result['ansible_facts'] =
      # {'pkg_mgr': module}` attach when the task is delegated without
      # `delegate_facts: true` (`(not self._task.delegate_to or
      # self._task.delegate_facts)` in plugins/action/dnf.py), so such a
      # task's fatal carries no ansible_facts at all - issue #1498's
      # podman diff had krikri adding {"pkg_mgr": "apt"} to a delegated
      # dnf failure. The executor threads the verdict over the wire
      # (build_plugin_config) because the module binary cannot see the
      # task; absent means attached, the pre-#1498 behavior.
      private def action_pkg_mgr_fact_allowed? : Bool
        @params["_ansible_action_facts"]? != "false"
      end

      # Real's `use`-preferred backend request (plugins/action/dnf.py's
      # `self._task.args.get('use', self._task.args.get('use_backend',
      # 'auto'))`): `use` wins whenever it is present (a null use is
      # present, so it demotes to "" and falls through to the fetch, never
      # to use_backend - same demotion as a null use_backend, #2538). The
      # both-present pair never reaches here: the action raises its
      # mutually-exclusive failure first.
      private def use_or_use_backend : String
        if @params.has_key?("use")
          @params["use"]? || ""
        else
          @params["use_backend"]? || "auto"
        end
      end

      # Whether the request resolved to the dnf5 backend. Ansible's `dnf:`
      # ACTION plugin rewrites the module name from use/use_backend
      # (default "auto") - and for auto/yum resolves the host's
      # ansible_pkg_mgr fact, running the dnf5 MODULE on a host whose
      # package manager is dnf5 (Fedora 41+) and the dnf4 module everywhere
      # else. The two backends' registered results differ in key order (see
      # the shape notes above) and their module bodies differ (dnf5's list
      # flags, its `upgrade` verb, its best/nobest normalization), so this
      # engine resolves the same way: an explicit use/use_backend wins, then
      # the pkg_mgr fact when gathered, then the on-demand detection real's
      # own setup fetch performs. yum4/dnf4/dnf ALWAYS map to the dnf4
      # module in real (plugins/action/dnf.py's yum4/dnf4 -> dnf rewrite),
      # so only dnf5 and a dnf5 fact reach the dnf5 backend.
      @dnf5_backend = false

      private def resolve_backend : Nil
        @dnf5_backend = case use_or_use_backend
                        when "dnf5"
                          true
                        when "auto", "yum"
                          # Same pkg_mgr fact the action-level resolution
                          # above dispatches on: the gathered fact, or the
                          # on-demand detection when the play never gathered.
                          (vars_pkg_mgr_lookup || pkg_mgr_fact) == "dnf5"
                        else
                          false
                        end
      end

      # Real's dnf5 module forces get_best_parsable_locale into every child's
      # env (dnf5.py's _ensure_dnf), while the dnf4 module only repairs a
      # broken locale (AnsibleModule#_check_locale) - true for the dnf5
      # backend so the auto-install and transaction children format dnf's own
      # output text exactly like real's (issue #3119's capture round).
      protected def force_parsable_locale? : Bool
        @dnf5_backend
      end

      # The dnf4 bindings' transaction replay must not answer for the dnf5
      # backend (plugins/dnf5.cr pins its own false; this covers the dnf/yum
      # plugins' own dnf5 dispatch, issue #3119 - and stays out of
      # DnfTransactionProbe's default, which plugins/package.cr also
      # includes without this module's @dnf5_backend).
      private def transaction_probe_dnf4? : Bool
        !@dnf5_backend
      end

      # The module name the backend's own argument-spec error carries. Real's
      # dnf ACTION plugin rewrites the delegation target to
      # 'ansible.legacy.' + backend before _execute_module
      # (plugins/action/dnf.py: "eliminate collisions with collections search
      # while still allowing local override"), so the module's argspec error
      # names ansible.legacy.dnf (or ansible.legacy.dnf5) no matter how the
      # task spelled `dnf:`/`yum:` - live-verified vs 2.21.6: the bare,
      # ansible.builtin.- and ansible.legacy.-qualified spellings all print
      # (ansible.legacy.dnf), and use/use_backend: dnf5 prints
      # (ansible.legacy.dnf5) (issue #3119: `yum:` printed
      # (ansible.builtin.yum) here, a 2.19-era modules/yum.py shape that
      # 2.21's yum->dnf redirect can no longer produce).
      private def backend_module_name : String
        @dnf5_backend ? "ansible.legacy.dnf5" : "ansible.legacy.dnf"
      end

      # The `ansible_facts.pkg_mgr` lookup real's action makes for the
      # auto/yum backends (the NESTED spelling first - the flat
      # `ansible_pkg_mgr` stays a secondary source for a gathered-facts host
      # whose fact injection carries only it, #3107). Nil when neither is
      # known - the point where real's own templar lookup raises and leaves
      # the requested backend untouched.
      private def vars_pkg_mgr_lookup : String?
        value = @vars["ansible_facts"]?.try(&.as_h?).try(&.[]?("pkg_mgr")).try(&.as_s?) ||
                @vars["ansible_pkg_mgr"]?.try(&.as_s?)
        return nil if value.nil? || value.empty? || value == "auto"
        value
      end

      # Real's setup-fallback branch (`if module not in VALID_BACKENDS:`
      # around the on-demand `setup` fetch): the ONLY place the action
      # stamps `result['ansible_facts'] = {'pkg_mgr': <fetch>}`. A backend
      # resolved from an explicit valid use/use_backend skips it (no fact
      # ever rides such a result), and so does an explicit 'yum' whose fact
      # lookup failed - that one dispatches the missing ansible.legacy.yum
      # instead of fetching (issue #3119: real attaches the fetched fact
      # even when `use_backend` is garbage and the task then SUCCEEDS,
      # while krikri attached it only for auto/yum requests whose fact came
      # from a probe). Delegated gating and the interpreter-discovery
      # replacement live at the attach site (#finalize_result).
      private def action_fallback_ran? : Bool
        backend = use_or_use_backend
        return false if backend.in?("dnf", "dnf4", "dnf5", "yum4")
        return true unless backend.in?("auto", "yum")
        lookup = vars_pkg_mgr_lookup
        return backend == "auto" if lookup.nil?
        !VALID_ACTION_BACKENDS.includes?(lookup)
      end

      # True when pkg_mgr_fact came from a probe on the target, i.e. the
      # fetch real's action plugin would have performed.
      def pkg_mgr_fact_fetched? : Bool
        pkg_mgr_fact
        !@pkg_mgr_fact_from_vars
      end

      # Real's dnf.py appends "Installed <filename>" for EVERY file/URL spec
      # right after _install_remote_rpms, before the transaction's own
      # "Installed: <nevra>" entries, and on its no-op path too - so an
      # already-installed local rpm under --check still reports
      # results: ["Installed <path>"] (issue #844). Failures return before
      # that append in real.
      private def with_installed_filename_results(result : PluginResult, names : Array(String)) : PluginResult
        return result if result.failed?
        filenames = names.select { |name| local_rpm_file?(name) }
        return result if filenames.empty?
        existing = result.extra["results"]?.try(&.as_a?) || [] of JSON::Any
        appended = filenames.map { |name| JSON::Any.new("Installed #{name.strip}") }
        result.extra["results"] = JSON::Any.new(appended + existing)
        result
      end

      # Ansible's check-mode shape: the module runs the SAME transaction
      # planning but stops before touching the host, so it reports what
      # it WOULD have done - `results` naming the RPMs involved and msg
      # "Check mode: No changes made, but would have if not in check
      # mode" (dnf.py) - with the same key order as the real
      # transaction. This engine used to run the transaction for real
      # under --check (installing/removing packages on the target!), and
      # reported the ordinary transaction msg on top of that.
      private def check_mode? : Bool
        true?(@params["_ansible_check_mode"]?)
      end

      private def check_mode_msg : String
        "Check mode: No changes made, but would have if not in check mode"
      end

      # The NEVRA the backend WOULD settle on for `pkg`, without
      # installing it: the installed one when the package is already
      # there, otherwise the newest row `dnf list --available` reports.
      private def candidate_nevra(pkg : String) : String
        return rpm_nevra(pkg) if package_installed?(pkg)
        listed = remote_exec("#{pkg_manager_binary} list --available #{quote_package(pkg)}")
        row = parse_dnf_list_output(listed[:stdout]).first?
        row && (nevra = row["nevra"].as_s?) ? dnf_package_str_nevra(nevra) : pkg
      end

      private def dnf_package_str_nevra(nevra : String) : String
        nevra.starts_with?("0:") ? nevra.lchop("0:") : nevra
      end

      # Batched #candidate_nevra for a whole pending list (check mode):
      # the rpm side in one round trip and every repo lookup in ONE dnf
      # invocation, instead of re-probing each name one at a time (issue
      # #904). *states* is the classification the caller already computed,
      # so nothing is probed twice. Specs the batch framing can't carry (a
      # glob, a group, a URL/file) keep the per-name path.
      private def candidate_nevras(pending : Array(String), states : Hash(String, Bool)) : Array(String)
        batched = pending.select { |pkg| rpm_probe_batchable?(pkg) && !package_group?(pkg) && !url_or_file?(pkg) }.to_set
        installed_nevras = rpm_nevras(pending.select { |pkg| batched.includes?(pkg) && states[pkg]? })
        available_rows = dnf_available_rows(pending.select { |pkg| batched.includes?(pkg) && !states[pkg]? })

        pending.map do |pkg|
          unless batched.includes?(pkg)
            next candidate_nevra(pkg)
          end
          if states[pkg]?
            installed_nevras[pkg]? || pkg
          else
            row = available_rows.find { |candidate| candidate["name"].as_s? == pkg.strip }
            row && (nevra = row["nevra"].as_s?) ? dnf_package_str_nevra(nevra) : pkg
          end
        end
      end

      # An rpm FILE (a fetched URL or a local path) whose own NEVRA is
      # already installed is a NO-OP, not an install: real feeds the file
      # to base.package_install and dnf resolves an identical installed
      # package to an empty transaction - "Nothing to do", changed: false,
      # in check mode too (issue #781: real ansible --check said ok where
      # this engine classified the file as "would install" and said
      # changed). Plain `rpm -q <path>` cannot do this lookup: rpm answers
      # a path argument straight from the file's own header (rc 0 whether
      # installed or not), so read the header with -qp first and look the
      # NEVRA up in the database. A header-read failure (unreadable or
      # corrupt file) keeps the install classification - the batch's own
      # failure shapes carry the module's error text.
      private def rpm_file_already_installed?(pkg : String) : Bool
        # A file:// URL is dnf's own local-path spelling (real fetch_file
        # copies it) - rpm wants the bare path.
        path = pkg.strip.lchop("file://")
        header = remote_exec("rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' #{shell_single_quote(path)} 2>/dev/null")
        nevra = header[:stdout].strip
        return false if header[:exit_code] != 0 || nevra.empty?
        remote_exec("rpm -q #{shell_single_quote(nevra)} 2>/dev/null")[:exit_code] == 0
      end

      # The check-mode twin of #transaction_result: same keys and order,
      # but the "would have" msg and, crucially, no host mutation.
      private def check_mode_transaction_result(changed : Bool, results : Array(String) = [] of String) : PluginResult
        return transaction_result(false, results) unless changed

        PluginResult.new(
          changed: true,
          failed: false,
          msg: check_mode_msg,
          results: results,
          rc: 0,
          key_order: transaction_key_order
        )
      end

      # Ansible's failure shape: msg, failures, results, rc, failed. The
      # backend's own error text is what goes in `failures`; `results`
      # carries the resolved transaction's entries where ansible's
      # fail_json does (issue #1038's "Failed to install some of the
      # specified packages" failure - see DnfTransactionProbe), empty
      # elsewhere.
      private def failure_result(msg : String, failures : Array(String), rc : Int32 = 1, results : Array(String) = [] of String) : PluginResult
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          include_empty_msg: true,
          failures: failures,
          results: results,
          rc: rc,
          key_order: DNF_FAILURE_ORDER
        )
      end

      # Backends the `dnf:` ACTION plugin can dispatch to (upstream
      # plugins/action/dnf.py's VALID_BACKENDS frozenset). Every `dnf:` task
      # runs through that action plugin, and so does `yum:` - ansible-core
      # 2.19.11's ansible_builtin_runtime.yml redirects yum to the dnf module,
      # whose module file was then dropped entirely (no modules/yum.py in
      # 2.19.11), so yum exists only as this action plugin on modern installs.
      private VALID_ACTION_BACKENDS = {"yum", "yum4", "dnf", "dnf4", "dnf5"}

      # Real's dnf ACTION plugin resolves which backend module to dispatch to
      # from `use` (preferred) or `use_backend`, falling back to the host's
      # pkg_mgr fact for auto/yum. The fact comes from the hostvars when it
      # was gathered; on a fact-less host (gather_facts: false) the action
      # plugin fetches it ON DEMAND - `setup` with filter=ansible_pkg_mgr -
      # before deciding (ansible-core 2.21.6's plugins/action/dnf.py). When
      # the resolved value is not a dnf-family backend (pkg_mgr: apt on an
      # Ubuntu 22.04 target, round 5310001, kyleabenson.mssql's "Install the
      # EPEL repo rpm" yum: task), it returns a failed result carrying its
      # TWO-ELEMENT tuple msg and never dispatches the module: krikri used
      # to shell the yum binary instead and fail differently ("Failed to
      # install packages", a module-level failure). The tuple words
      # (including the stray `})` inside the second element - upstream
      # source's own typo, live-captured) render as the action-level
      # "Task failed: Action failed: (...)" [ERROR] block via
      # _ansible_error_detail, while the wire msg keeps the tuple's JSON
      # array form and ansible_facts mirrors real's on-result setup refresh
      # (dropped for a delegated task without delegate_facts: - see
      # #action_pkg_mgr_fact_allowed?).
      #
      # The whole chain is real's `run()` in order (issue #3119's capture
      # round vs 2.21.6 on this Debian dev host and the kpg Rocky golden):
      #
      # 1. `use` + `use_backend` together raises the mutually-exclusive
      #    failure BEFORE any resolution (both-garbage values still raise).
      # 2. resolved = use ?: use_backend ?: 'auto'; only 'auto' and 'yum'
      #    consult `ansible_facts.pkg_mgr` (the NESTED spelling) - when that
      #    lookup resolves, its value REPLACES the requested backend, whatever
      #    it is; when it does not, 'auto' falls through to the fetch below
      #    while an explicit 'yum' stays 'yum' and reaches the dispatch as
      #    `ansible.legacy.yum` - which ansible-core 2.21.6 no longer ships,
      #    so the task FAILS "Could not find a dnf module backend for
      #    ansible.legacy.yum." (live-captured: `use_backend: yum` on a
      #    fact-less host fails that way on BOTH spellings, where krikri used
      #    to probe the target and run the dnf CLI).
      # 3. A value outside VALID_ACTION_BACKENDS falls through to the
      #    on-demand fetch: `use_backend: banana`, a non-string
      #    `use_backend: 5`, a null demoted to "" (issue #2538), and a
      #    fact-less 'auto' alike. The fetched verdict is attached as
      #    result ansible_facts ({pkg_mgr: <fetch>}) and dispatches the
      #    backend - so a garbage use_backend on a dnf host RUNS the task
      #    with the fact attached (issue #3119's addendum capture).
      # 4. A verdict outside VALID_ACTION_BACKENDS after the fetch fails
      #    with the tuple.
      #
      # The tuple is built by #dnf_backend_tuple_failure below so both entry
      # points share it; the not-found shape by #backend_module_not_found_failure.
      private def dnf_backend_resolution_failure : PluginResult?
        # Real raises the action-level use/use_backend conflict first
        # (plugins/action/dnf.py's `raise AnsibleActionFail(...)` precedes
        # the backend variable entirely) - a both-garbage pair still gets
        # this wording, never a tuple (live-verified vs 2.21.6, #3119).
        if @params.has_key?("use") && @params.has_key?("use_backend")
          # Real raises before the backend variable exists, so no setup
          # fetch runs and the result carries NO ansible_facts (#3119's
          # capture round) - the same no-payload shape as the not-found
          # failure below, so it reuses that gate.
          @backend_resolution_failed = true
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "parameters are mutually exclusive: ('use', 'use_backend')",
            _ansible_action_level: true,
            _ansible_error_detail: "parameters are mutually exclusive: ('use', 'use_backend')"
          )
        end

        backend = use_or_use_backend
        # Explicit valid backends dispatch directly; auto/yum resolve
        # through the fact lookup, and anything else (banana, 5, null
        # demoted to "") falls through to the fact fetch like real's.
        return nil if backend.in?("dnf", "dnf4", "dnf5", "yum4")
        if backend.in?("auto", "yum")
          lookup = vars_pkg_mgr_lookup
          if lookup.nil?
            # Real leaves an unresolvable 'yum' as 'yum': the VALID set
            # accepts it, so no fetch runs and the dispatch below finds no
            # `ansible.legacy.yum` module (2.21 dropped modules/yum.py).
            return backend_module_not_found_failure if backend == "yum"
            # 'auto' is not VALID: the fetch below decides.
          else
            # The lookup's value replaces the request - a non-dnf verdict
            # goes to the fetch below, a valid one dispatches as-is.
            return nil if VALID_ACTION_BACKENDS.includes?(lookup)
          end
        end
        # The setup-fallback branch: real fetches the fact on demand here,
        # attaches it to the result (see #action_fallback_ran?) and
        # dispatches whatever it says.
        fact = pkg_mgr_fact
        return nil if VALID_ACTION_BACKENDS.includes?(fact)
        dnf_backend_tuple_failure(fact)
      end

      # The action plugin's "could not find a dnf module backend" failure
      # (issue #3119's capture round vs 2.21.6): an explicit `use`/
      # `use_backend: yum` whose `ansible_facts.pkg_mgr` lookup fails keeps
      # 'yum' as the dispatch target - VALID, so no fetch runs - and the
      # `ansible.legacy.yum` module name resolves nowhere on a 2.21 install
      # (modules/yum.py is gone and the ansible.builtin.yum redirect does
      # not cover the legacy namespace, which only a playbook-adjacent
      # library/yum.py could still shadow). Real fail_jsons at the ACTION
      # level with this one-line msg - no ansible_facts on the result, and
      # the [ERROR] block reads "Action failed: " + the msg - where krikri
      # used to probe the target and run the dnf CLI. A playbook that ships
      # its own library/yum.py is the one case real would still run here;
      # this engine always fails instead (deliberate limit, NOTES.md).
      private def backend_module_not_found_failure : PluginResult?
        msg = "Could not find a dnf module backend for ansible.legacy.yum."
        @backend_resolution_failed = true
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          _ansible_action_level: true,
          _ansible_error_detail: "Action failed: #{msg}"
        )
      end

      # The action plugin's "could not detect which major revision"
      # tuple failure (see #dnf_backend_resolution_failure's comment):
      # the literal two-element msg (second element carries upstream's
      # stray `})`), the fetched pkg_mgr fact riding ansible_facts
      # unless the task is delegated without delegate_facts, and the
      # _ansible_error_detail twin the [ERROR] block renders.
      private def dnf_backend_tuple_failure(fact : String) : PluginResult
        msg1 = "Could not detect which major revision of dnf is in use, " \
               "which is required to determine module backend."
        msg2 = "You should manually specify use_backend to tell the module " \
               "whether to use the dnf4 or dnf5 backend})"
        result = PluginResult.new(
          changed: false,
          failed: true,
          native_msg: JSON::Any.new([JSON::Any.new(msg1), JSON::Any.new(msg2)]),
          ansible_facts: JSON::Any.new({"pkg_mgr" => JSON::Any.new(fact)}),
          _ansible_action_level: true,
          _ansible_error_detail: "Action failed: ('#{msg1}', '#{msg2}')"
        )
        # No backend module ran here, so no module-payload fact can
        # replace or join this one - the action's own pkg_mgr attach is
        # the whole ansible_facts story on this path.
        @backend_resolution_failed = true
        result.extra.delete("ansible_facts") unless action_pkg_mgr_fact_allowed?
        result
      end

      # The pkg_mgr fact the backend resolution dispatches on: the gathered
      # `ansible_pkg_mgr` when the play collected facts, otherwise the
      # on-demand value real's action plugin fetches with its `setup` call.
      # A remote module binary cannot run setup, but it RUNS ON the target,
      # so the detection below reproduces pkg_mgr.py's collector decision
      # directly. Memoized per plugin process - one task, one probe round
      # trip, shared by the failure verdict above and dnf.cr's dnf5-vs-dnf4
      # backend pick (so a fact-less dnf5 host keeps the dnf5 result shapes
      # the old symlink probe produced).
      @pkg_mgr_fact : String? = nil
      @pkg_mgr_fact_from_vars = false
      # Set when the action-level backend resolution failed (see
      # #dnf_backend_resolution_failure): the backend module never ran,
      # so #finalize_result must not model a module payload's facts.
      @backend_resolution_failed = false

      protected def pkg_mgr_fact : String
        @pkg_mgr_fact ||= begin
          # Real's dnf/yum action plugin resolves `ansible_facts.pkg_mgr`
          # (the NESTED spelling - `hostvars[delegate_to].ansible_facts.
          # pkg_mgr` when the task is delegated) before it ever fetches the
          # fact with a `setup` call of its own: a fact another task's
          # result `ansible_facts` merged into the host answers that
          # lookup, so the backend is already VALID and the result carries
          # NO `result['ansible_facts'] = {'pkg_mgr': ...}` attach (issue
          # #3107's amtega.tomcat/package shapes: reading only the
          # top-level `ansible_pkg_mgr` injection re-probed and re-attached
          # `{"pkg_mgr": "dnf"}` on every dnf/package task after the
          # first, where real attaches it only on the task whose own
          # fetch ran - verified vs 2.21.6 on Rocky 9). The top-level
          # spelling stays the secondary source for a gathered-facts host
          # whose fact injection carries it.
          fact = @vars["ansible_facts"]?.try(&.as_h?).try(&.[]?("pkg_mgr")).try(&.as_s?) ||
                 @vars["ansible_pkg_mgr"]?.try(&.as_s?)
          if fact.nil? || fact.empty? || fact == "auto"
            detect_pkg_mgr_fact
          else
            @pkg_mgr_fact_from_vars = true
            fact
          end
        end
      end

      # pkg_mgr.py's PKG_MGRS scan list (absolute paths only, which is why
      # `which`-style probes diverged from the fact elsewhere - see
      # package.cr's own detection note) - LAST existing entry wins, the
      # collector loop keeps overwriting.
      PKG_MGR_SCAN_PATHS = {
        "/usr/bin/rpm-ostree"    => "atomic_container",
        "/usr/bin/yum"           => "dnf",
        "/usr/bin/dnf-3"         => "dnf",
        "/usr/bin/dnf5"          => "dnf5",
        "/usr/bin/apt-get"       => "apt",
        "/usr/bin/zypper"        => "zypper",
        "/usr/sbin/urpmi"        => "urpmi",
        "/usr/bin/pacman"        => "pacman",
        "/bin/opkg"              => "opkg",
        "/usr/pkg/bin/pkgin"     => "pkgin",
        "/opt/local/bin/pkgin"   => "pkgin",
        "/opt/tools/bin/pkgin"   => "pkgin",
        "/opt/local/bin/port"    => "macports",
        "/usr/local/bin/brew"    => "homebrew",
        "/opt/homebrew/bin/brew" => "homebrew",
        "/sbin/apk"              => "apk",
        "/usr/sbin/pkg"          => "pkgng",
        "/usr/sbin/swlist"       => "swdepot",
        "/usr/bin/emerge"        => "portage",
        "/usr/sbin/pkgadd"       => "svr4pkg",
        "/usr/bin/pkg"           => "pkg5",
        "/usr/bin/xbps-install"  => "xbps",
        "/usr/local/sbin/pkg"    => "pkgng",
        "/usr/bin/swupd"         => "swupd",
        "/usr/sbin/sorcery"      => "sorcery",
        "/usr/bin/installp"      => "installp",
      }

      # os-release IDs Ansible's distribution facts map to the Debian family
      # (the only family whose pkg_mgr override the dnf action's fetch can
      # hit in practice, besides RedHat's own _check_rh_versions below).
      DEBIAN_FAMILY_IDS = {"debian", "ubuntu", "linuxmint", "kali", "devuan",
                           "raspbian", "pop", "deepin", "uos", "parrot",
                           "elementary", "zorin", "neon", "mx", "antix"}

      REDHAT_FAMILY_IDS = {"rhel", "centos", "rocky", "almalinux", "ol",
                           "fedora", "amzn", "openEuler", "alinux",
                           "tencentos", "cloudlinux", "virtuozzo", "rosa"}

      private def detect_pkg_mgr_fact : String
        result = remote_exec(<<-SH)
          if [ -e /run/ostree-booted ]; then
            echo "fact:atomic_container"
          elif [ -e /usr/bin/dnf ] || [ -e /usr/bin/microdnf ]; then
            if [ -e /usr/bin/dnf ]; then bin=/usr/bin/dnf; else bin=/usr/bin/microdnf; fi
            if [ "$(readlink -f "$bin")" = "/usr/bin/dnf5" ]; then echo "fact:dnf5"; else echo "fact:dnf"; fi
          else
            echo "fact:probe"
            . /etc/os-release 2>/dev/null
            echo "id:${ID:-}"
            echo "like:${ID_LIKE:-}"
            for p in #{PKG_MGR_SCAN_PATHS.keys.join(" ")}; do
              [ -e "$p" ] && echo "path:$p"
            done
            if [ -e /usr/bin/rpm ] && rpm -q --whatprovides /usr/bin/apt-get >/dev/null 2>&1; then
              echo "apt_rpm"
            fi
          fi
          SH
        parse_pkg_mgr_probe(result[:stdout].to_s)
      rescue ex : SpawnError
        # #704: a spawn failure must not read as "not dnf5" and silently
        # pick the wrong package-manager backend - re-raise.
        raise ex
      rescue
        "unknown"
      end

      private def parse_pkg_mgr_probe(output : String) : String
        fact_line = output.lines.map(&.strip).find { |line| line.starts_with?("fact:") }
        return "unknown" unless fact_line
        fact = fact_line.lchop("fact:")
        return fact unless fact == "probe"

        id = ""
        id_like = ""
        paths = [] of String
        apt_rpm = false
        output.each_line do |line|
          line = line.strip
          when_id = line.lchop("id:")
          if when_id != line
            id = when_id
            next
          end
          when_like = line.lchop("like:")
          if when_like != line
            id_like = when_like
            next
          end
          when_path = line.lchop("path:")
          if when_path != line
            paths << when_path
            next
          end
          apt_rpm = true if line == "apt_rpm"
        end

        # The family overrides, in pkg_mgr.py collect()'s order: RedHat's
        # _check_rh_versions only ever reads the dnf/microdnf symlinks (the
        # branches above), so a RedHat-family host without either reports
        # "unknown" even when /usr/bin/yum exists; Debian forces "apt"
        # regardless of what the scan found (upgraded to apt_rpm only when
        # rpm itself owns /usr/bin/apt-get); Altlinux turns its apt into
        # apt_rpm. Everything else keeps the scan's last-match value.
        return "unknown" if redhat_family?(id, id_like)
        if debian_family?(id, id_like)
          return apt_rpm ? "apt_rpm" : "apt"
        end
        return "apt_rpm" if altlinux_family?(id, id_like) && paths.includes?("/usr/bin/apt-get")

        name = "unknown"
        PKG_MGR_SCAN_PATHS.each do |path, mgr|
          name = mgr if paths.includes?(path)
        end
        name
      end

      private def debian_family?(id : String, id_like : String) : Bool
        return true if DEBIAN_FAMILY_IDS.includes?(id)
        id_like.split(/[ ,]+/).includes?("debian")
      end

      private def redhat_family?(id : String, id_like : String) : Bool
        return true if REDHAT_FAMILY_IDS.includes?(id)
        like = id_like.split(/[ ,]+/)
        like.includes?("rhel") || like.includes?("fedora") || like.includes?("centos")
      end

      private def altlinux_family?(id : String, id_like : String) : Bool
        id == "altlinux" || id_like.split(/[ ,]+/).includes?("altlinux")
      end

      # Ansible's dnf module surfaces libdnf's own repo error text
      # ("Failed to download metadata for repo ...", "Cannot find a valid
      # baseurl for repo: ...") as the msg, without the CLI's "Error: "
      # prefix, the warning lines it printed first, or a
      # "Failed to update package cache:" wrapper (issue #2148).
      private def cache_failure_msg(stderr : String) : String
        if msg = repo_metadata_failure_msg(stderr)
          return msg
        end
        "Failed to update package cache: #{stderr}"
      end

      # Ansible's dnf module fill_sack()s every enabled repo before it
      # resolves anything at all, so a repo whose repomd.xml cannot be
      # downloaded fails the task with libdnf's bare metadata msg whatever
      # the request was - state: absent, a nameless invocation, `list:`,
      # an already-satisfied install, in --check too - and never reaches
      # its own per-request verdicts. Several verdict sites below form
      # theirs without that load (rpm -q reads the database, `dnf remove`
      # resolves from the installed set alone and would even remove where
      # ansible never gets that far), so they ask FillSackProbe for the
      # metadata verdict first (issue #1031, aaditya2801.k8s_master's
      # `package:` loop under --check). The probe itself, its command
      # spellings and the expiry reasoning live in the shared module - here
      # the command is the one for the manager this plugin runs.
      include FillSackProbe

      private def fill_sack_metadata_failure : PluginResult?
        fill_sack_probe(repo_metadata_load_command(pkg_manager_binary))
      end

      # An rpm FILE/URL spec drops out of a check-mode plan when its own
      # header NEVRA is already installed (see #rpm_file_already_installed?),
      # and it drops out AFTER real's module has already filled its sack:
      # dnf.py's _parse_spec_group_file fetch_file()s the name, hands the
      # LOCAL file to base.add_remote_rpms, and base.fill_sack() loaded every
      # enabled repo's metadata before any of that. So a converged host that
      # already has the release rpm still fatal'd real --check on a repo
      # whose repodata cannot load (issue #2474:
      # kevincoakley.postgres's check phase runs on the host its own cold
      # run converged - the pgdg-redhat-repo rpm installed, its pgdg-common
      # repomd unreachable - where this engine said ok and played on into
      # tasks real never reached). Only the metadata verdict surfaces, so a
      # converged host whose repos all load keeps the ok no-op (issue #781).
      private def file_noop_metadata_failure(file_noops : Array(String)) : PluginResult?
        return nil if file_noops.empty?
        fill_sack_metadata_failure
      end

      # The download-time cache verification failure under cacheonly - the
      # one plain dnf.exceptions.Error in practice. dnf 2.21's dnf module
      # is a thin wrapper over an embedded script (module_utils/_embed/
      # dnf.py) whose body catches only DownloadError around
      # base.download_packages(); the verification (dnf/base.py
      # _select_remote_pkgs) raises a PLAIN dnf.exceptions.Error, so it
      # escapes that catch AND the resolve()-only dnf.exceptions.Error
      # handler below it, landing in the script's blanket
      # `except Exception`, which reports msg = str(e) verbatim - NO
      # "Unknown Error occurred: " prefix, results [] and rc 1. That
      # script's dict also carries `failures: []`, but the module wrapper
      # only forwards `failures` to fail_json when the list is non-empty,
      # so the fatal has NO failures key at all: changed/msg/rc/results
      # only (issue #932, live-verified against ansible-core 2.21.6 on
      # rockylinux:10). The prefixed msg with an empty failures list was
      # the pre-2.21 module's shape (issue #769), whose transaction tail
      # wrapped the download in the same prefixed handler. The CLI prints
      # the same error as log lines - the "Package ... has incorrect
      # checksum" criticals and a final "Error: ..." - which are never
      # module JSON, so shelling the CLI must repack the failure into the
      # module's shape instead of dumping the raw lines.
      private CACHEONLY_INVALID_CACHE_TEXT = "Some packages have invalid cache, but cannot be downloaded due to \"--cacheonly\" option"

      private def unknown_error_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult?
        combined = result[:stdout] + "\n" + result[:stderr]
        idx = combined.index(CACHEONLY_INVALID_CACHE_TEXT) || return nil
        line = combined[idx..].lines.first.strip
        PluginResult.new(
          changed: false,
          failed: true,
          msg: line,
          results: [] of String,
          rc: result[:exit_code],
          key_order: DNF_UNKNOWN_ERROR_ORDER
        )
      end

      private def early_result_for_empty_names(names : Array(String)) : PluginResult?
        return nil unless names.empty?

        if true?(@params["update_cache"]?)
          result = remote_exec(repo_cache_refresh_command(pkg_manager_binary))
          # changed: false even on success - same fix as dnf.cr's
          # identical branch (see its own comment): ansible-core's
          # dnf/yum module never reports changed for a cache-only
          # refresh. Found via round172's buluma.rpmfusion.
          # A failed refresh is ansible's fail_json from the libdnf
          # metadata error: rc 1 and the changed/msg/rc/results shape,
          # not the success shape's rc 0 (issue #301).
          if result[:exit_code] != 0
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: cache_failure_msg(result[:stderr]),
              include_empty_msg: true,
              results: [] of String,
              rc: 1,
              key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
            )
          end
          return PluginResult.new(
            changed: false,
            failed: false,
            msg: cache_updated_msg,
            include_empty_msg: true,
            results: [] of String,
            rc: 0,
            key_order: DNF_CACHE_ORDER
          )
        end

        # A `name:`/`pkg:` KEY present but templating down to nothing -
        # `name: "{{ redhat_repo_extra_packages }}"` with the var
        # defaulting to `[]` renders as the literal string "[]", which
        # `names_from_name_param` parses down to an empty array. That's
        # exactly as "nothing to install" as no name: at all, and
        # ansible-core's yum/dnf module reports ok/changed: false for it,
        # not a missing-parameter failure - found via trombik.redhat_repo's
        # "Install extra packages" task (round 601447), which failed here
        # outright while ansible-playbook reported ok. Mirrors
        # apt.cr's identical fix for the same bug class (round 84000).
        if @params["name"]?
          # ansible's fill_sack() runs before the empty-request "Nothing
          # to do" verdict, so an unloadable repo fails here too (issue
          # #1031) - the update_cache branch above already loads (and
          # reports) the same metadata through its own makecache.
          if failure = fill_sack_metadata_failure
            return failure
          end
          return PluginResult.new(
            changed: false,
            failed: false,
            msg: "Nothing to do",
            include_empty_msg: true,
            results: [] of String,
            rc: 0,
            key_order: transaction_key_order
          )
        end

        if failure = fill_sack_metadata_failure
          return failure
        end

        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: name"
        )
      end

      private def normalized_state : String
        state = @params["state"]? || "present"
        case state
        when "installed"
          "present"
        when "removed"
          "absent"
        else
          state
        end
      end

      private def special_case_result(names : Array(String), state : String) : PluginResult?
        return handle_autoremove if true?(@params["autoremove"]?) && names == ["*"]
        return handle_upgrade_all if names == ["*"] && state == "latest"
        nil
      end

      # The backend module's own unsupported-parameter rejection, shared by
      # dnf and yum (ansible-core 2.21.6 runs the SAME module file for both
      # spellings - modules/yum.py is gone and `yum:` resolves through the
      # action: yum -> ansible.builtin.dnf redirect). The error names the
      # DISPATCHED backend module and lists ITS spec: under use/use_backend:
      # dnf5 the action plugin strips use_backend before delegating (it
      # never reaches the backend module) and dnf5's spec adds
      # auto_install_module_deps while dropping use_backend - live-verified
      # vs 2.21.6 (`dnf: {use_backend: dnf5, <bogus>}` and
      # `yum: {use_backend: dnf5, <bogus>}` both report
      # (ansible.legacy.dnf5) with dnf5's list). `use` is stripped by the
      # action too and is in NO module's spec, so it is never rejected and
      # never listed. Ansible collects unsupported params but reports them
      # LAST, so callers run every other spec check first and return this
      # one after.
      private def unsupported_params_rejection : PluginResult?
        if @dnf5_backend
          dnf5_supported = {"allow_downgrade", "allowerasing", "auto_install_module_deps",
                            "autoremove", "best", "bugfix", "cacheonly", "conf_file",
                            "disable_excludes", "disable_gpg_check", "disable_plugin",
                            "disablerepo", "download_dir", "download_only", "enable_plugin",
                            "enablerepo", "exclude", "install_weak_deps",
                            "installroot", "list", "lock_timeout", "name", "nobest",
                            "releasever", "security", "skip_broken", "sslverify", "state",
                            "update_cache", "update_only", "validate_certs", "expire-cache", "pkg"}
          internal = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment"}
          unsupported = @params.keys.reject { |k| dnf5_supported.includes?(k) || internal.includes?(k) || k.starts_with?("_") || k.in?("use", "use_backend") }
          return nil if unsupported.empty?
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Unsupported parameters for (#{backend_module_name}) module: #{unsupported.sort.join(", ")}. " \
                 "Supported parameters include: " \
                 "allow_downgrade, allowerasing, auto_install_module_deps, autoremove, best, bugfix, " \
                 "cacheonly, conf_file, disable_excludes, disable_gpg_check, disable_plugin, disablerepo, " \
                 "download_dir, download_only, enable_plugin, enablerepo, exclude, install_weak_deps, " \
                 "installroot, list, lock_timeout, name, nobest, releasever, security, skip_broken, sslverify, " \
                 "state, update_cache, update_only, validate_certs (expire-cache, pkg)."
          )
        end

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
          msg: "Unsupported parameters for (#{backend_module_name}) module: #{unsupported.sort.join(", ")}. " \
               "Supported parameters include: " \
               "allow_downgrade, allowerasing, autoremove, best, bugfix, cacheonly, conf_file, disable_excludes, " \
               "disable_gpg_check, disable_plugin, disablerepo, download_dir, download_only, enable_plugin, " \
               "enablerepo, exclude, install_weak_deps, installroot, list, lock_timeout, " \
               "name, nobest, releasever, security, skip_broken, sslverify, state, update_cache, update_only, " \
               "use_backend, validate_certs (expire-cache, pkg)."
        )
      end

      # yumdnf_argument_spec's mutually_exclusive groups (ansible/module_utils/
      # yumdnf.py), shared by dnf, dnf5 and yum. AnsibleModule validates
      # mutually_exclusive groups right after the unsupported-parameter check
      # and BEFORE defaults are applied and type conversion runs
      # (module_utils/common/arg_spec.py: check_mutually_exclusive sits ahead
      # of _set_defaults and _validate_argument_types), so a collision needs
      # both keys EXPLICITLY passed - the `name: []` and `update_cache: False`
      # defaults do not count, which is also why the spec's required_one_of
      # (name, list, update_cache) can never fire. Presence is key presence
      # only: `best: false` + `nobest: false`, `list: ""` and even
      # `list: null` all collide (all live-verified against ansible-core
      # 2.19.11), and the `pkg` alias counts as `name`. Every colliding
      # group is reported in one message, groups joined by ", ", members by
      # "|": "parameters are mutually exclusive: name|list, best|nobest".
      private def yumdnf_mutual_exclusion_rejection : PluginResult?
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

      # yumdnf.py's YumDnf.__init__ sanity check, which runs after the whole
      # argument-spec validation (choices included) and before any module
      # body (the dnf5 backend's libdnf5 import probe included): an omitted
      # state defaults to "absent" when autoremove is set, and an explicit
      # state other than the literal "absent" fails - the "removed" alias
      # does NOT satisfy it because the check compares the raw parameter.
      # The fail_json carries an empty `results` list (yumdnf.py), so a
      # registered result has it between the fail_json kwargs and the
      # controller's changed: `results, failed, msg, changed`
      # (live-verified vs ansible-core 2.14.18 in a Rocky 9 container; the
      # check lives in the shared module_utils, so dnf and dnf5 fail alike).
      # Ansible's argspec choices failure for ONE value, the way real
      # renders it: a plain string as-is, any other typed value by
      # Python str() (99 -> "99", True -> "True", a list -> "['present']",
      # an explicit null -> "None"), live-verified vs 2.21.6 (issue
      # #2538: `state: ~/['present']` choices-failed on real while this
      # engine demoted them to ""/the JSON text and either passed them
      # through or printed them bare). Shared by dnf/dnf5/yum.
      private def yumdnf_state_choices_rejection : PluginResult?
        return nil unless @params.has_key?("state")

        if explicit_null_param?("state")
          got = "None"
        elsif (native = non_string_param("state"))
          got = native.raw.is_a?(Hash) || native.raw.is_a?(Array) ? python_repr_value(native) : Krikri.python_str_scalar(native)
        elsif (raw_state = @config["params"]?.try(&.as_h?).try(&.["state"]?)) && !raw_state.as_s?
          got = python_repr_value(raw_state)
        elsif (container = Krikri.native_typed_scalar(@params["state"]?))
          got = python_repr_value(container)
        else
          got = @params["state"]? || ""
        end
        return nil if ["absent", "installed", "latest", "present", "removed"].includes?(got)

        PluginResult.new(
          changed: false,
          failed: true,
          msg: "value of state must be one of: absent, installed, latest, present, removed, got: #{got}"
        )
      end

      # Python repr() of a JSON value, the spelling Ansible's own
      # conversion/choices errors embed (str members single-quoted,
      # bools True/False, null None).
      private def python_repr_value(value : JSON::Any) : String
        case raw = value.raw
        when Nil                     then "None"
        when Bool                    then raw ? "True" : "False"
        when String                  then python_repr_string(raw)
        when Array(JSON::Any)        then "[#{raw.map { |item| python_repr_value(item) }.join(", ")}]"
        when Hash(String, JSON::Any) then "{#{raw.map { |k, v| "#{python_repr_string(k)}: #{python_repr_value(v)}" }.join(", ")}}"
        else                              raw.to_s
        end
      end

      # Python escapes control characters in repr, so a raw newline in a
      # container member cannot leak into the one-line failure text.
      private def python_repr_string(raw : String) : String
        quote = raw.includes?("'") && !raw.includes?('"') ? '"' : '\''
        escaped = String.build do |io|
          raw.each_char do |char|
            case char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            when quote then io << '\\' << char
            else
              if char.ord < 0x20 || char.ord == 0x7F
                io << "\\x" << char.ord.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
        end
        "#{quote}#{escaped}#{quote}"
      end

      # AnsibleModule's check_type_int for yumdnf's one int option,
      # lock_timeout (default 30): a plain int, a bool (an int subclass),
      # an integral float and an integer-shaped string convert; anything
      # else fails at module setup with the generic conversion message
      # (live-verified vs 2.21.6, issue #2538: "abc"/1.5/[30]/{a: b}/null
      # all failed on real while this engine ignored the value and ran
      # its transaction). The quoted slot names the value the way
      # Ansible's parameters.py does - `"'abc'"` for a string, `"1.5"`
      # for a float, `"[30]"`/`"{'a': 'b'}"` for containers, `"None"`
      # for an explicit null.
      private def yumdnf_lock_timeout_rejection : PluginResult?
        return nil unless @params.has_key?("lock_timeout")
        return nil unless raw = @config["params"]?.try(&.as_h?).try(&.["lock_timeout"]?)

        return lock_timeout_error("NoneType", "None") if explicit_null_param?("lock_timeout")

        native = if (marked = non_string_param("lock_timeout"))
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
            return lock_timeout_error("float", v.to_s)
          when Array(JSON::Any)
            return lock_timeout_error("list", python_repr_value(native))
          when Hash(String, JSON::Any)
            return lock_timeout_error("dict", python_repr_value(native))
          when Nil
            return lock_timeout_error("NoneType", "None")
          else
            return nil
          end
        end

        text = raw.as_s?
        return nil if text && text.strip.matches?(/\A[+-]?\d+\z/)
        return lock_timeout_error("str", "'#{text}'") if text

        nil
      end

      # The `type: list` options carrying an effective explicit None, in
      # argument-spec order. yumdnf_resolve_aliases! has already copied a
      # present `pkg` onto `name` (both value and null marker), so
      # `pkg: null` makes name None (and a non-null pkg rescues a null
      # name) - live-verified vs 2.21.6, issue #2553. The caller reports
      # the first entry, matching real's first-recorded type error.
      private def yumdnf_effective_null_list_params(canonicals : Array(String)) : Array(String)
        canonicals.select { |key| explicit_null_param?(key) }
      end

      # AnsibleModule's check_type_list rejects a dict value outright
      # ("<class 'dict'> cannot be converted to a list"),
      # live-verified vs 2.21.6 for `name: {a: b}` (issue #2538: real
      # failed at argspec while this engine demoted the dict to JSON
      # text and ran its transaction). yumdnf_resolve_aliases! folds
      # `pkg` into `name` first, so only the winning value is checked
      # (issue #2553). Only the dict shape is pinned here - every other
      # non-list value's coercion stays as-is.
      private def yumdnf_name_dict_rejection : PluginResult?
        return nil unless native = non_string_param("name")
        return nil unless native.raw.is_a?(Hash)

        PluginResult.new(
          changed: false,
          failed: true,
          msg: "argument 'name' is of type dict and we were unable to convert to list: " \
               "<class 'dict'> cannot be converted to a list"
        )
      end

      private def lock_timeout_error(type_name : String, shown : String) : PluginResult
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "argument 'lock_timeout' is of type #{type_name} and we were unable to convert to int: " \
               "\"#{shown}\" cannot be converted to an int"
        )
      end

      # yumdnf.py YumDnf.__init__'s space-separated-name sanity check,
      # which runs after the autoremove check and before the module body
      # (the dnf4 bindings probe included): a name containing a space
      # without any of @ > < = in it fails outright (it looks like a
      # space-separated package string where the module wants a comma-
      # separated one or a list). Live-verified vs 2.21.6 (issue #2538:
      # `name: htop vim` failed on real with this message while this
      # engine ran its transaction). fail_json carries NO results key.
      private def yumdnf_space_separated_rejection(names : Array(String)) : PluginResult?
        return nil unless names.any? { |name| name.includes?(' ') && !name.includes?('@') && !name.includes?('>') && !name.includes?('<') && !name.includes?('=') }

        PluginResult.new(
          changed: false,
          failed: true,
          msg: "It appears that a space separated string of packages was passed in as an argument. To operate on several packages, pass a comma separated string of packages or a list of packages."
        )
      end

      private def yumdnf_autoremove_rejection : PluginResult?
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

      # The request as written, before parse_package_names dedupes it.
      @requested_names : Array(String)? = nil

      private def parse_package_names : Array(String)
        names = names_from_name_param || [] of String

        # Try 'list' parameter (array of packages). A scalar `list:` is a
        # QUERY (list_query_result intercepts it before this runs on the
        # transaction paths), never a package spec - so it must not feed
        # the space-separated-name sanity check either: real's
        # YumDnf.__init__ checks only `names`, and a dict-shaped `list:`
        # demoted here to '{"a": "b"}' carries a space that read as a
        # bogus space-separated name (live-verified vs 2.21.6, issue
        # #2553: `list: {a: b}` reached the libdnf5 gate on real).
        if list_param = @params["list"]?
          begin
            list_names = JSON.parse(list_param).as_a.map(&.as_s)
            names.concat(list_names)
          rescue
            # Not a JSON array: leave names alone (scalar list query).
          end
        end

        # Try free-form parameter
        if names.empty? && (raw_param = @params["_raw_params"]?)
          names = raw_param.split.reject(&.empty?)
        end

        # The install/remove commands take the deduped list, but the install
        # failure's `failures` entries follow the request as written - Ansible
        # reports one "No package X available." per requested spec, duplicates
        # kept (see DnfInstallFailures#parse_dnf_install_failures).
        @requested_names = names
        names.uniq
      end

      private def names_from_name_param : Array(String)?
        # yumdnf_resolve_aliases! has already folded `pkg` into `name`
        # (issue #2553); the demoted empty string of an explicit-null
        # name is not a request (the null-list gate rejects it first).
        name_param = @params["name"]?
        return if name_param.nil? || name_param.empty?

        parsed_json = parse_name_param_as_json(name_param.strip)

        names =
          if parsed_json
            parsed_json
          elsif name_param.includes?(",")
            name_param.split(",").map(&.strip)
          else
            [name_param.strip]
          end

        # yumdnf#listify_comma_sep_strings_in_list turns a request that is a
        # single empty name into no request at all, so `name: ""` - what an
        # unset `lookup("env", ...)` hands back (inverse_inc.gitlab_buildpkg_tools'
        # "install packages from RPM repos", issue #2090) - has to fall
        # through to the update_cache-only / "Nothing to do" paths instead of
        # running `yum install` with no PACKAGE argument, which real ansible
        # never does. The rule itself is shared with the package action
        # plugin's dispatcher (YumdnfNameRequest), so both sites can never
        # disagree about which requests are nameless.
        YumdnfNameRequest.collapse(names)
      end

      # ----- `list:` query mode -----
      # Ansible.builtin.dnf/yum treat a scalar `list:` value as a
      # QUERY, never as packages to act on: `dnf: {list: updates}`
      # lists available updates and returns {"changed": false,
      # "results": [...]} where each result carries name/arch/epoch/
      # version/release/repo (+ nevra/envra). This plugin family
      # previously concatenated a scalar `list:` into the package
      # names (parse_package_names' rescue), so `dnf: {list: updates}`
      # ran `dnf install updates` and failed with "Error: Unable to
      # find a match: updates" where Ansible succeeded - found
      # via oatakan.rhel_upgrade's own "check for missing updates
      # (dnf)" task (round 310183). A JSON-array `list:` keeps the
      # old package-list behavior below, so this only intercepts the
      # scalar form.
      private def list_query_result : PluginResult?
        list_value = @params["list"]?
        return nil unless list_value

        begin
          return nil if JSON.parse(list_value).as_a
        rescue
          # Not a JSON array - this is the scalar query spec.
        end

        query = list_value.strip
        return nil if query.empty?

        if probe = dnf_list_probe_answer(query)
          if probe["failed"]?.try(&.as_bool?) == true
            return list_failure_result(probe["msg"]?.try(&.as_s?) || "")
          end
          results = probe["results"]?.try(&.as_a?) || [] of JSON::Any
          result = list_success_result(results)
          if warnings = probe["warnings"]?.try(&.as_a?)
            unless warnings.empty?
              result.extra["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning.as_s? || warning.to_s) })
            end
          end
          return result
        end

        if query.in?("repos", "repositories")
          repos = remote_exec("#{pkg_manager_binary} -q repolist --enabled")
          if repos[:exit_code] == 0
            entries = [] of JSON::Any
            repos[:stdout].each_line do |line|
              stripped = line.strip
              next if stripped.empty? || stripped.starts_with?("repo id") || stripped.starts_with?("Repo-id")
              next if stripped.starts_with?("repo name") || stripped.starts_with?("Repo-name")
              repoid = stripped.split(/\s+/).first?
              next unless repoid
              entries << JSON::Any.new({"repoid" => JSON::Any.new(repoid), "state" => JSON::Any.new("enabled")})
            end
            return list_success_result(entries)
          end
        end

        result = remote_exec("#{pkg_manager_binary} #{list_args(query)}")

        # The magic query words are POSITIONAL subcommands on the dnf4
        # CLI, but Fedora 41's dnf4 (libdnf5-backed) rejects them -
        # `dnf list installed` exits 1 with "No matching packages to
        # list", where the equivalent FLAG form works. Ansible's dnf module
        # goes through the libdnf API and lists the installed set either
        # way, so retry the magic words as flags before giving up.
        if result[:exit_code] != 0 && (flag = list_flag(query))
          retry_result = remote_exec("#{pkg_manager_binary} list #{flag}")
          result = retry_result if retry_result[:exit_code] == 0
        end

        if result[:exit_code] != 0 && list_no_match_output?(result[:stdout] + "\n" + result[:stderr])
          return list_success_result([] of JSON::Any)
        end

        # ansible's list_items() goes through the same fill_sack() as
        # every other dnf-module path, so an unloadable repo fails with
        # libdnf's bare metadata msg before any listing exists. The probe
        # is needed even though the listing ran: `dnf list installed`
        # answers from the installed set alone and exits 0 without ever
        # touching the dead repo's metadata, where ansible's fill_sack()
        # fails the task anyway (issue #1031). The metadata line this
        # listing did print - `list: available` and friends fail on it -
        # preempts both the raw "Failed to list packages" fallback below
        # and a parser handed no rows to parse.
        if failure = fill_sack_metadata_failure
          return failure
        end
        if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
          return repo_metadata_failure_result(metadata_msg)
        end

        results = parse_dnf_list_output(result[:stdout])
        return list_failure_result("Failed to list packages: #{result[:stderr]}") if result[:exit_code] != 0
        list_success_result(results)
      end

      private def list_no_match_output?(output : String) : Bool
        output.downcase.includes?("no matching packages to list")
      end

      private def list_success_result(results : Array(JSON::Any)) : PluginResult
        result = PluginResult.new(
          changed: false,
          failed: false,
          msg: "",
          include_empty_msg: true,
          results: results,
          key_order: list_result_key_order
        )
        result.extra["rc"] = JSON::Any.new(0_i64) if @dnf5_backend
        result
      end

      private def list_failure_result(msg : String) : PluginResult
        PluginResult.new(
          changed: false,
          failed: true,
          msg: msg,
          results: [] of String,
          rc: 1,
          key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER
        )
      end

      # The flag spelling of dnf's magic list words, or nil for a plain
      # package spec (which has no flag form).
      private def list_flag(query : String) : String?
        case query
        when "installed"           then "--installed"
        when "available"           then "--available"
        when "updates", "upgrades" then "--upgrades"
        when "extras"              then "--extras"
        when "obsoletes"           then "--obsoletes"
        end
      end

      # Parses `dnf list <spec>` / `yum list <spec>` output into result
      # dicts shaped like Ansible's own dnf module list results:
      # name/arch/epoch/version/release/repo/nevra/envra. Package lines
      # look like `name.arch  epoch:version-release  repo` (fields
      # separated by runs of 2+ spaces; the repo column may be absent
      # and an installed line's repo is prefixed `@`); anything else
      # (section headers like "Available Upgrades", cache-timestamp
      # notices) is skipped. Section headers additionally tell spec
      # queries ("Installed Packages" vs "Available Packages") whether
      # a match is installed or available.
      private def parse_dnf_list_output(output : String) : Array(JSON::Any)
        results = [] of JSON::Any
        state : String? = nil

        output.each_line do |line|
          stripped = line.strip
          next if stripped.empty?

          lowered = stripped.downcase
          if !stripped.starts_with?(' ') && lowered.includes?("installed")
            state = "installed"
            next
          elsif !stripped.starts_with?(' ') && (lowered.includes?("available") || lowered.includes?("updated") || lowered.includes?("upgrade"))
            state = "available"
            next
          end

          # dnf pads each column to the widest value it prints, so the gap
          # between two columns is 2+ spaces UNLESS the left value fills
          # its column exactly - then only ONE space is left, as on Rocky
          # 9's `texlive-collection-fontsrecommended.noarch
          # 9:20200406-26.el9_2 appstream` row (issue #2436), and a spec
          # query on Fedora separates every column with one space anyway
          # (`bash.x86_64 5.2.32-1.fc41 @System`). No column value ever
          # contains a space, so splitting on any whitespace run reads all
          # three layouts; splitting on runs of 2+ alone glued a long
          # name to its version column.
          fields = stripped.split(/\s+/)
          next unless fields.size >= 2

          name_arch = fields[0]
          dot_index = name_arch.rindex('.')
          next unless dot_index
          name = name_arch[0...dot_index]
          arch = name_arch[(dot_index + 1)..]
          next unless !name.empty? && !arch.empty? && arch.matches?(/\A[A-Za-z0-9_]+\z/)

          # Some listings put the epoch in the name column
          # (`1:openssl-libs.x86_64`) - strip it; the version column is
          # the authoritative source below.
          if (name_colon = name.index(':')) && !name[0...name_colon].empty? && name[0...name_colon].chars.all?(&.ascii_number?)
            name = name[(name_colon + 1)..]
          end

          version_field = fields[1]
          epoch = nil
          if (colon = version_field.index(':')) && !version_field[0...colon].empty? && version_field[0...colon].chars.all?(&.ascii_number?)
            epoch = version_field[0...colon]
            version_field = version_field[(colon + 1)..]
          end

          # A package row's version column is always version-release. A
          # line without that dash is not a row at all: dnf wraps an
          # over-wide row onto a second line whose "version" position
          # actually holds the repo name, and reading it as one invented
          # a bogus entry whose destructuring below raised
          # "Index out of bounds" (issue #2436).
          next unless version_field.includes?('-')

          version, release = version_field.split("-", 2)

          repo = fields[2]?
          repo = "@System" if repo && repo.starts_with?('@')
          epoch_text = epoch || "0"
          envra = "#{epoch_text}:#{name}-#{version}-#{release}.#{arch}"

          # Ansible's own per-package dict (dnf.py's _package_dict in
          # ansible-core 2.21.6): name, arch, epoch (ALWAYS a string, "0"
          # when unset), release, version, repo ("@System" for an
          # installed row), envra/nevra both spelled
          # epoch:name-version-release.arch, and yumstate naming which
          # side of the query matched the row - there is no "state" key.
          entry = {
            "name"     => JSON::Any.new(name),
            "arch"     => JSON::Any.new(arch),
            "epoch"    => JSON::Any.new(epoch_text),
            "release"  => JSON::Any.new(release),
            "version"  => JSON::Any.new(version),
            "repo"     => repo ? JSON::Any.new(repo) : JSON::Any.new(nil),
            "envra"    => JSON::Any.new(envra),
            "nevra"    => JSON::Any.new(envra),
            "yumstate" => JSON::Any.new(state || "available"),
          }

          results << JSON::Any.new(entry)
        end

        results
      end

      private def parse_name_param_as_json(trimmed : String) : Array(String)?
        return unless trimmed.starts_with?('[') && trimmed.ends_with?(']')

        # A native YAML/template list (NON_STRING_PARAM_PREFIX, parser or
        # whole-span template) is authoritative. A plain STRING that merely
        # looks like a list - `name: "[]"`, a block-tag rendered "[]" - is
        # ONE package spec in ansible-core; decoding it read "[]" as an
        # empty list and no-op'd where real fails "No package [] available."
        if native = non_string_param("name")
          return nil unless list = native.as_a?
          return list.compact_map(&.as_s?)
        end
        return nil if trimmed == "[]"
        begin
          JSON.parse(trimmed).as_a?.try(&.compact_map(&.as_s?))
        rescue JSON::ParseException
          nil
        end
      end

      private def strip_probe_filename_entries(results : Array(String), names : Array(String)) : Array(String)
        file_entries = names.select { |pkg| local_rpm_file?(pkg) }.map { |pkg| "Installed #{pkg.strip}" }
        return results if file_entries.empty?
        results.reject { |entry| file_entries.includes?(entry) }
      end

      # An empty spec the yumdnf listify does not collapse (name: ",") fails
      # at Ansible's mark-time with " No match for argument" while the
      # resolvable siblings still depsolve into `results`; the CLI cannot
      # take the empty argv element, so probe the non-empty half with
      # --assumeno and replay the marking result from python-dnf.
      private def empty_name_specs_failure(names : Array(String), options : String) : PluginResult?
        requested = @requested_names || names
        return nil unless requested.any?(&.empty?)
        non_empty = names.reject(&.empty?)
        probe_output = ""
        probe_err = ""
        unless non_empty.empty?
          pkg_list = non_empty.map { |pkg| quote_package(pkg) }.join(" ")
          probe = remote_exec_tolerating_unknown_repo("#{pkg_manager_binary} install #{options} --assumeno #{pkg_list}")
          probe_output = probe[:stdout]
          probe_err = probe[:stderr]
        end
        failures = parse_dnf_install_failures(probe_output, probe_err, requested) ||
                   requested.select(&.empty?).map { " No match for argument" }
        results = dnf_transaction_probe_results(requested)
        failure_result(PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG, failures, 1, results)
      end

      private def no_enabled_repositories_output?(output : String) : Bool
        output.includes?("There are no enabled repositories")
      end

      # A name containing '://' is a remote RPM: ansible's dnf module
      # downloads it itself (dnf.py _parse_spec_group_file calls fetch_file
      # for every such name) before any transaction runs, so a failed fetch
      # surfaces as urllib-shaped "Failure downloading <url>, <msg>" with
      # the module's own msg-only result. Staging the file here hands dnf
      # the local path, as ansible does, instead of letting dnf's libdnf/curl
      # stack fetch the URL and fail with its own wording.
      private def handle_install(names : Array(String), options : String) : PluginResult
        with_staged_remote_rpms(names) do |local_names|
          with_installed_filename_results(handle_install_local(local_names, options), local_names)
        end
      end

      private def handle_install_local(names : Array(String), options : String) : PluginResult
        # Check if update_only is set
        update_only = true?(@params["update_only"]?)

        # A name ending .rpm (or a fetched URL) is a LOCAL RPM FILE: real's
        # dnf.py routes those through _install_remote_rpms
        # (base.add_remote_rpms), whose except wraps ANY failure -
        # including dnf's own "Could not open: <path>" for a file that
        # isn't there - as "Error occurred attempting remote rpm operation:
        # <e>" with results=[] and rc=1, NOT the failures-list shape
        # (robertdebock.atom, round 5410000; dnf.py:801/854-863). The
        # readability pre-check reproduces the witnessed shape.
        if rpm_file = names.find { |name| file_spec_missing?(name) }
          return remote_rpm_failure_result(rpm_file.strip)
        end
        if empty_failure = empty_name_specs_failure(names, options)
          return empty_failure
        end

        classified = classify_install_packages(names, update_only)
        to_install = classified[:to_install]
        to_update = classified[:to_update]
        pending = to_install + to_update

        # Issue #1019 (aaditya2801.k8s_master): a request whose plain-name
        # packages are ALL already installed is not an early ok. Ansible's
        # dnf module builds its dnf Base and fill_sack()s every enabled
        # repo before it resolves anything, so a repo whose repomd.xml
        # cannot be downloaded fails the task with libdnf's bare metadata
        # msg even though there is no transaction left to run - in --check
        # too. Live-verified against ansible-core 2.21 on Rocky 10:
        # `package: {name: iproute-tc, state: present}` with the role's
        # unreachable kubernetes repo fails under ansible-playbook (also
        # with a pre-existing repo file and --check) while this engine
        # said ok without ever invoking dnf. The probe below is that
        # metadata load and resolution and nothing more. dnf.py's present
        # path marks NOTHING for a spec that is already installed - it
        # never upgrades it - so --nobest pins the empty resolution it
        # arrives at (plain `dnf install --best` of an installed-but-
        # outdated name upgrades it, verified live, which would mutate
        # the host behind an unchanged result), and --setopt=tsflags=test
        # keeps even an unexpectedly non-empty resolution (a glob or a
        # version constraint the probe's installed answer doesn't cover)
        # from ever touching the host. Names counted as installed only
        # because update_only skipped them are excluded (dnf WOULD install
        # those), as are URL/file specs - the classification above already
        # routes those into the batch, and a file spec it classified out
        # still owes real's fill_sack metadata load (see below).
        if pending.empty?
          if failure = file_noop_metadata_failure(classified[:already_installed].select { |pkg| url_or_file?(pkg) })
            return failure
          end
          specs = classified[:already_installed].select { |pkg| classified[:states][pkg]? }
          unless specs.empty?
            # The probe models real's "mark nothing for an installed spec,
            # resolve the empty goal" flow (issue #1019) - but exclude is
            # applied at the sack level (conf.exclude makes the installed
            # spec invisible, so real raises the exclude-filtering
            # MarkingError), while security/bugfix advisories are inert on
            # an unmarked goal. Keep --exclude on the probe, skip only the
            # advisory filters.
            failure = run_install_batch(specs, "#{build_dnf_options(force_nobest: true, goal_filters: false)} --setopt=tsflags=test", names)[:failure]
            return failure if failure
          end
          if update_only
            if probe_results = dnf_transaction_probe_results_optional(names)
              return transaction_result(false, strip_probe_filename_entries(probe_results, names))
            end
          end
          return transaction_result(false)
        end

        # --check: report what the transaction WOULD have done without
        # running it - but only after the resolution Ansible's module
        # runs before it stops (issue #1050: a DepsolveError real reports
        # under --check used to read as a clean "would install" here, and
        # issue #1055 the same for a package the repos cannot name; see
        # check_mode_resolve_probe).
        if check_mode?
          # `update_only` with `state: present`: an installed name is only
          # changed when an upgrade is actually available - see
          # check_mode_update_probe (real says ok with msg "Nothing to do"
          # for an already-latest batch, --check too).
          unless to_update.empty?
            probe = check_mode_update_probe(to_update, options)
            failure = probe[:failure]
            return failure if failure
            to_update = [] of String unless probe[:pending]
            pending = to_install + to_update
            return transaction_result(false) if pending.empty?
          end
          probe = check_mode_resolve_probe(pending, options, names)
          failure = probe[:failure]
          return failure if failure
          # An empty goal is real's ok no-op (see the probe) - but
          # `update_only` can leave an upgrade the update probe above
          # already found pending, and this install-shaped probe cannot
          # see it: with `nobest: true` its --nobest pin reads an
          # installed-but-outdated name as an empty resolution too (see
          # the pending.empty? branch). That upgrade is still a change.
          return transaction_result(false) if !probe[:pending] && to_update.empty?
          probe_results = dnf_transaction_probe_results_optional(names)
          results = if probe_results && !probe_results.empty?
                      strip_probe_filename_entries(probe_results, names)
                    else
                      candidate_nevras(pending, classified[:states]).map { |nevra| "Installed: #{nevra}" }
                    end
          return check_mode_transaction_result(true, results)
        end

        install_probe_results : Array(String)? = nil
        unless async_mode?
          outcome = dnf_transaction_probe_outcome_optional(names)
          install_probe_results = outcome ? outcome[:results] : nil
          if outcome && !outcome[:changed] && !outcome[:failed_any]
            return transaction_result(false, strip_probe_filename_entries(outcome[:results], names))
          end
        end
        changed = false
        installed = [] of String
        all_output = [] of String

        # Install new packages
        unless to_install.empty?
          outcome = run_install_batch(to_install, options, names)
          all_output << outcome[:output]

          failure = outcome[:failure]
          return failure if failure

          if outcome[:changed]
            changed = true
            # Real builds `results` from the transaction's own package
            # set, i.e. the RPM NEVRA that actually landed - not the
            # requested spec (see #rpm_nevra). One batched lookup for the
            # whole batch (issue #904).
            nevras = rpm_nevras(to_install)
            installed.concat(to_install.map { |pkg| "Installed: #{nevras[pkg]? || pkg}" })
          end
        end

        # Update packages (if update_only mode)
        unless to_update.empty?
          outcome = run_update_batch(to_update, options)
          all_output << outcome[:output]

          failure = outcome[:failure]
          return failure if failure

          if outcome[:changed]
            changed = true
            nevras = rpm_nevras(to_update)
            installed.concat(to_update.map { |pkg| "Installed: #{nevras[pkg]? || pkg}" })
          end
        end

        if changed && install_probe_results.nil? && !async_mode?
          outcome = dnf_transaction_probe_outcome_optional(names)
          install_probe_results = outcome ? outcome[:results] : dnf_transaction_probe_results_optional(names)
        end
        # Ansible's no-op path reports NOTHING about the packages that were
        # already there (msg "Nothing to do", empty results) - the
        # "Already installed: ..." summary this used to build is a
        # krikri-only shape, dropped to match. Real's results come from the
        # resolved transaction's own package sets (dependency closure and
        # CPython set order included), which the marking replay answers.
        final_results = if pr = install_probe_results
                          stripped = strip_probe_filename_entries(pr, names)
                          changed && stripped.empty? ? installed : stripped
                        else
                          installed
                        end
        transaction_result(changed, final_results)
      end

      # The failure shape for a failed install batch - every failure
      # class Ansible's own dnf module reports, or nil when the output
      # matches none of them. run_install_batch keeps its raw-dump
      # fallback for that case (a real install must never silently
      # succeed); the check-mode resolution probe reads the same nil as
      # a clean resolution instead (see check_mode_resolve_probe).
      private def install_batch_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), to_install : Array(String), options : String, all_names : Array(String)) : PluginResult?
        combined = result[:stdout] + "\n" + result[:stderr]
        if no_enabled_repositories_output?(combined)
          installed = installed_states(to_install)
          missing = to_install.reject { |pkg| installed[pkg]? }
          return nil if missing.empty?
          return failure_result(PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG,
            missing.map { |pkg| "No package #{pkg} available." }, result[:exit_code])
        end
        # Ansible's dnf module reports a partially-unresolvable install
        # batch with its own canned msg ("Failed to install some of the
        # specified packages") and one "No package X available." entry
        # per requested spec (duplicates kept - dnf itself prints each
        # missing spec once) parsed out of dnf's output - NOT the
        # raw dnf stderr/stdout dump the fallback keeps for
        # outputs nothing in parses (repo metadata/404-class errors).
        # Ansible's dnf fails the GPG check with no per-spec failures
        # list (the check raises before any is recorded) but still
        # with results [] and rc 1 - 2.21's backend re-reports an
        # empty-failures failure through fail_json(msg=, results=,
        # rc=), giving its alphabetical key order (issue #980).
        if gpg_msg = gpg_validation_failure_msg(result[:stdout] + "\n" + result[:stderr], all_names)
          return PluginResult.new(changed: false, failed: true, msg: gpg_msg, results: [] of String, rc: 1, key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER)
        end
        # A bare depsolve error records no per-spec failure at all, so
        # it goes through that same empty-failures fail_json wrapper:
        # msg/results/rc and no failures key (issue #989; #216 saw the
        # key only because its case also marked a spec unresolvable).
        # `results` still carries whatever the module had marked before
        # its resolve() raised - "Group <id> installed." when `name:`
        # held a group, which the round's own ansible dict showed for a
        # `@Development Tools` batch whose depsolve failed (issue #2216,
        # markosamuli.linuxbrew) - so it comes from the same marking
        # replay as every other entry of this shape.
        if depsolve_msg = depsolve_failure_msg(result[:stdout] + "\n" + result[:stderr])
          return PluginResult.new(changed: false, failed: true, msg: depsolve_msg, results: dnf_depsolve_failure_results(all_names), rc: result[:exit_code], key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_EMPTY_FAILURE_ORDER)
        end
        # A repo-metadata download failure (the repo's repomd.xml
        # 404s) matches none of the parse lines and used to reach the
        # error-lines dump below; ansible's module reports just
        # libdnf's "Failed to download metadata for repo ..." text
        # with neither a stderr nor a failures key (issue #267).
        if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
          return PluginResult.new(changed: false, failed: true, msg: metadata_msg, results: [] of String, rc: result[:exit_code], key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER)
        end
        # An unknown group spec fails here the way ansible's module's own
        # comps lookup does - "No group <spec> available.", msg/results/rc
        # only (the module drops the empty failures list) - instead of the
        # generic raw-dump fallback below (issue #958).
        if group_msg = group_not_available_msg(result[:stdout] + "\n" + result[:stderr])
          return PluginResult.new(changed: false, failed: true, msg: group_msg, results: [] of String, rc: result[:exit_code], key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER)
        end
        # A local rpm FILE that exists but cannot be parsed as an RPM reaches
        # the CLI as "Can not load RPM file: <path>." + "Could not open:
        # <path>"; libdnf's add_remote_rpms raises the same "Could not open"
        # exception ansible wraps as "Error occurred attempting remote rpm
        # operation: <e>" (robertdebock.atom, issue #3030). The missing-file
        # pre-check above never sees this case.
        local_files = all_names.select { |name| local_rpm_file?(name) }
        if failure = local_rpm_load_failure_result(result[:stdout] + "\n" + result[:stderr], local_files)
          return failure
        end
        # A failed transaction test (the resolved packages' files conflict
        # with what is already installed) matches none of the parsers above
        # and used to reach the raw-dump fallback: real reports libdnf's own
        # error text once, without the CLI's "Error: " prefix (issue #1729).
        if transaction_failure = transaction_test_failure_result(
             result[:stdout] + "\n" + result[:stderr], result[:exit_code])
          return transaction_failure
        end
        # A transaction that resolved and then FAILED while rpm ran it (a
        # package's %pre/%post scriptlet exiting nonzero, issue #2425)
        # matches none of the parsers above and used to reach the raw-dump
        # fallback; ansible's module fails it with the same canned msg,
        # the transaction's own output in `failures` and the resolved
        # install set in `results`.
        if scriptlet_failure = failed_transaction_result(result[:stdout], result[:stderr], result[:exit_code])
          return scriptlet_failure
        end
        if failures = parse_dnf_install_failures(result[:stdout], result[:stderr], @requested_names)
          # Ansible's module marks the missing specs into `failures`
          # first and then STILL depsolves the survivors (issue #321)
          # - a DepsolveError raised there beats the canned
          # install-failure msg for that task. The CLI's own
          # missing-spec abort hides that verdict, so the retry below
          # goes and re-resolves without the specs it can't name.
          if depsolve_failure = depsolve_retry_failure(failures, to_install, options, result, all_names)
            return depsolve_failure
          end
          # Ansible's fail_json for this shape carries the survivors'
          # resolved transaction in `results` (issue #1020, with issue
          # #1038 pinning its --check twin) - the same dnf-marking
          # replay every other entry of this shape uses (see
          # DnfTransactionProbe), skipped when every requested spec is
          # missing and nothing could have been marked (issue #2994).
          return failure_result(PluginHelpers::DnfInstallFailures::INSTALL_FAILURE_MSG, failures, result[:exit_code], dnf_install_failure_results(all_names, failures))
        end
        # Ansible's dnf module reports every failure its own handlers do
        # not claim through fail_json(msg=, results=, rc=) with the
        # libdnf exception text as the msg - the DownloadError catch
        # ("Failed to download packages: <errmap>") and the blanket
        # `except Exception` (the CLI's "Error: <text>" line, the staged
        # rpm "Unable to retrieve a key for a commandline package" text)
        # alike, never a raw CLI dump (issue #3028). Only output none of
        # those classes claims keeps the caller's raw-dump fallback.
        unknown_error_failure(result) ||
          last_resort_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code], -> { dnf_transaction_probe_results(all_names) })
      end

      # Issue #1050 (kurron.resilio-sync, Rocky 9 --check): ansible's dnf
      # module resolves the whole transaction BEFORE its check-mode stop
      # (dnf.py's base.resolve() runs ahead of the "Check mode: No
      # changes made" exit), so a goal the solver can't satisfy - `curl`
      # against the installed curl-minimal - fails the task with the
      # Depsolve Error block under --check exactly like the real
      # install, and a spec the repos cannot name fails it with the
      # per-spec "No package X available." failures the real install
      # reports (issue #1055: officel.mysql56's mysql-community-server
      # read as "changed" here where ansible fatal'd). The check-mode
      # branches used to report the would-install
      # shape for anything pending without ever running that resolution,
      # so check mode ended changed (rc 0) where real ended failed. The
      # probe is the real install command plus --assumeno standing in for
      # the check-mode stop: the goal marks and depsolves exactly like
      # the module's resolve, then aborts at the confirmation prompt
      # before any download or transaction step can touch the host
      # (live-verified vs dnf 4 on Rocky 9: a resolvable goal ends
      # "Operation aborted." rc 1 with nothing installed). Only a failure
      # class ansible itself reports surfaces - install_batch_failure
      # returns nil for the abort and for any output none of its parsers
      # claims, and that is a resolvable goal, never an invented failure.
      #
      # The probe's other answer is real's EMPTY transaction: a goal that
      # resolves to nothing never reaches the confirmation prompt, so dnf
      # exits 0 with "Nothing to do" - real's changed=false, msg "Nothing
      # to do" response, resolved before the check-mode stop like every
      # other goal (issue #1574: AnwarYagoub.glusterfs's `glusterfs-libs`
      # is satisfied through libglusterfs0's Provides: while the repos
      # also carry a package of that exact older name, so
      # installed_states' carried arm can only answer "not installed" and
      # this engine invented a would-install where real --check said ok;
      # live-verified on Rocky 9, `dnf install --assumeno glusterfs
      # glusterfs-libs glusterfs-server` prints "Nothing to do." and
      # exits 0 there). So exit 0 is "no transaction", never
      # "resolvable" - and a non-zero exit none of the parsers claims is
      # normally the abort at the prompt, i.e. a pending change.
      #
      # An ALREADY-INSTALLED package GROUP is that rule's exception
      # (issue #2069, geerlingguy.ruby on Rocky 10 --check: `yum: {name:
      # [ruby, ruby-devel, rubygems, "@development tools"], state:
      # present}` reported changed where ansible said ok). The API
      # ansible's module drives resolves the group away - live-verified
      # on that target, libdnf's Base.group_install marks the group's 33
      # packages and Base.resolve() still reports no changes, giving
      # real its "Nothing to do" no-op - while the CLI puts a group
      # RECORD of its own in its transaction and so aborts at the prompt
      # with nothing left to install. The abort's Transaction Summary is
      # what tells the two apart: an empty one is the CLI's already-
      # installed group shape, so only a summary carrying an
      # install/upgrade/remove count line is a pending change.
      private def check_mode_resolve_probe(specs : Array(String), options : String, all_names : Array(String)) : NamedTuple(pending: Bool, failure: PluginResult?)
        pkg_list = specs.map { |pth| quote_package(pth) }.join(" ")
        result = remote_exec_tolerating_unknown_repo("#{pkg_manager_binary} install #{options} --assumeno #{pkg_list}")
        return {pending: false, failure: nil} if result[:exit_code] == 0
        failure = install_batch_failure(result, specs, "#{options} --assumeno", all_names)
        return {pending: false, failure: failure} if failure
        if specs.any? { |pkg| package_group?(pkg) } && empty_transaction_summary?(result[:stdout])
          return {pending: false, failure: nil}
        end
        {pending: true, failure: nil}
      end

      # The update-shaped twin of the probe above (`state: latest`, or
      # `update_only` with `state: present`): real resolves the whole goal
      # BEFORE its check-mode stop, so an already-installed name only reads
      # changed when an upgrade is actually available - an already-at-latest
      # batch resolves to dnf's empty transaction and reads ok (issue #1098:
      # acandid.bind's "Install DNS packages", bind/bind-utils already
      # latest, read changed under --check where ansible said ok). The probe
      # is the real update command plus --assumeno standing in for the
      # check-mode stop: a batch with an available upgrade aborts at the
      # confirmation prompt (rc 1, "Operation aborted.", nothing upgraded -
      # live-verified vs dnf4 on Rocky 9), an already-latest batch exits 0.
      # Only failure classes ansible itself reports surface -
      # install_batch_failure's output parsers, since a metadata/depsolve
      # error fails the task in --check exactly like the real update - so a
      # non-zero exit none of them claims is the abort, i.e. updates
      # pending, never an invented failure.
      private def check_mode_update_probe(to_update : Array(String), options : String) : NamedTuple(pending: Bool, failure: PluginResult?)
        pkg_list = to_update.map { |pth| quote_package(pth) }.join(" ")
        result = remote_exec_tolerating_unknown_repo("#{pkg_manager_binary} #{update_verb} #{options} --assumeno #{pkg_list}")
        return {pending: false, failure: nil} if result[:exit_code] == 0
        failure = install_batch_failure(result, to_update, "#{options} --assumeno", to_update)
        failure ? {pending: false, failure: failure} : {pending: true, failure: nil}
      end

      private def classify_install_packages(names : Array(String), update_only : Bool) : NamedTuple(to_install: Array(String), to_update: Array(String), already_installed: Array(String), states: Hash(String, Bool))
        to_install = [] of String
        to_update = [] of String
        already_installed = [] of String

        # Every name's already-installed answer in two round trips rather
        # than up to three per name (issue #904) - check mode reuses the
        # same answers for its NEVRA lookups.
        states = installed_states(names.reject { |pkg| package_group?(pkg) || url_or_file?(pkg) })

        names.each do |pkg|
          if package_group?(pkg)
            # For groups, always try to install (dnf handles idempotency)
            to_install << pkg
          elsif url_or_file?(pkg)
            # An rpm file already installed at the very NEVRA its header
            # carries resolves to dnf's empty transaction (see
            # rpm_file_already_installed?) - but that empty transaction
            # still has to RUN through dnf in a real run: ansible's module
            # feeds the file to base.package_install unconditionally, and
            # dnf loads every enabled repo's metadata before resolving, so
            # a repo whose repodata fails to download fails the task even
            # though the file itself is a no-op (issue #813:
            # ahu-services.postgresql, pgdg-common repomd 404 - real
            # ansible fatal'd, this engine said ok). Only check mode
            # classifies it out: real --check reports the empty
            # transaction as ok (issue #781), and this engine has no repo
            # state to model a metadata failure inside its would-be plan.
            if rpm_file_already_installed?(pkg) && check_mode?
              already_installed << pkg
            else
              # For URLs/files, always try to install
              to_install << pkg
            end
          else
            # Check if package is installed
            if states[pkg]?
              if update_only
                to_update << pkg
              else
                already_installed << pkg
              end
            else
              if update_only
                # Don't install new packages in update_only mode
                already_installed << pkg
              else
                to_install << pkg
              end
            end
          end
        end

        {to_install: to_install, to_update: to_update, already_installed: already_installed, states: states}
      end

      private def handle_remove(names : Array(String), options : String) : PluginResult
        # ansible's fill_sack() fails a removal request on an unloadable
        # repo before its own remove logic runs - in --check too - while
        # `dnf remove` itself resolves from the installed set and would
        # happily remove (or report the would-remove/no-op verdict this
        # method builds from rpm's view alone) where ansible never gets
        # that far (issue #1031).
        if failure = fill_sack_metadata_failure
          return failure
        end
        requested = @requested_names || names
        probe_results : Array(String)? = nil
        to_remove = [] of String
        states = installed_states(names.reject { |pkg| package_group?(pkg) })

        # Check which packages need to be removed
        handled = Set(String).new
        # The installed packages a glob spec expands to (see
        # rpm_installed_glob_nevras) - real's base.remove() patterns the
        # installed database, so `nmap*` is a removal target even though no
        # package is named that.
        glob_removals = Hash(String, Array(String)).new
        names.each do |pkg|
          if package_group?(pkg)
            # For groups, always try to remove (dnf handles if not installed)
            to_remove << pkg
            handled << pkg
          elsif states[pkg]?
            to_remove << pkg
            handled << pkg
          elsif rpm_glob_spec?(pkg) && !(matches = rpm_installed_glob_nevras(pkg)).empty?
            to_remove << pkg
            handled << pkg
            glob_removals[pkg] = matches.sort!
          end
        end
        # dnf4/yum's absent path calls base.remove() for EVERY spec and
        # records a MarkingError as a plain "No match for argument:
        # <spec>" entry before resolve, in request order, duplicates kept
        # (dnf5 does not - see transaction_probe_dnf4?).
        no_match = if transaction_probe_dnf4?
                     requested.reject { |pkg| handled.includes?(pkg) }
                       .map { |pkg| "No match for argument: #{pkg}" }
                   else
                     [] of String
                   end

        # Nothing to do - Ansible's no-op shape (msg "Nothing to do", rc 0)
        # still carrying the "No match for argument:" entries the specs
        # marked before resolve found nothing to change.
        if to_remove.empty?
          # With `autoremove: true` Ansible still runs the autoremove
          # transaction when every named package is already absent, so
          # leftover unneeded dependencies make the task `changed`
          # (antmelekhin.docker's cold run on Rocky).
          return handle_autoremove(no_match, requested) if true?(@params["autoremove"]?)
          return transaction_result(false, no_match)
        end

        # Ansible's `results` entries name the RPM that was removed, so the
        # NEVRA has to be read BEFORE the transaction erases it - in one
        # batched lookup for the whole removal list (issue #904).
        nevras = rpm_nevras(to_remove)
        removals = to_remove.flat_map do |pkg|
          if matches = glob_removals[pkg]?
            matches.map { |nevra| "Removed: #{nevra}" }
          else
            ["Removed: #{nevras[pkg]? || pkg}"]
          end
        end

        # A removal can break a requirement of an installed package. ansible's
        # absent goal fills the sack with the available repos and resolves
        # with allow_erasing forced on, so its solver keeps that package and
        # adds an alternative provider from the repos: shomatan.cron's
        # `yum: name=cronie-anacron state=absent` installs cronie-noanacron to
        # satisfy cronie's `dailyjobs`, leaving cronie (and crond) running
        # (issue #1794). The `dnf remove` CLI deliberately drops the
        # available repos there ("disable all available repos to delete whole
        # dependency tree instead of replacing removable package with
        # available packages", dnf/cli/commands/remove.py), erasing the
        # dependent cronie and stopping crond - which made the role's next
        # two tasks report changed where real said ok. `rpm -e --test` asks
        # rpm's own database the same question without loading any repo, so
        # the target's python-dnf replay (DnfTransactionProbe) only runs for
        # removals that can actually strand something.
        # `rpm -e --test` answers "what would erasing these break?", and like
        # `rpm -q` it does not pattern-match: a glob spec has to be spelled
        # as its own matched NEVRAs there. The replay below keeps the spec
        # itself - python-dnf expands a glob the way real's base.remove()
        # does.
        test_names = to_remove.flat_map { |pkg| glob_removals[pkg]? || [pkg] }
        strands_dependents = removal_strands_dependents?(test_names)
        needs_removal_probe = strands_dependents || to_remove.size > 1 || to_remove.any? { |pkg| glob_removals.has_key?(pkg) }
        if needs_removal_probe
          probe_outcome = dnf_transaction_probe_outcome_optional(requested, "absent")
          probe_results = probe_outcome ? probe_outcome[:results] : dnf_transaction_probe_results_optional(requested, "absent")
          if (outcome = probe_outcome) && (depsolve_error = outcome[:depsolve_error])
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: depsolve_error,
              results: outcome[:results],
              rc: 1,
              key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_EMPTY_FAILURE_ORDER
            )
          end
        end
        plan = strands_dependents ? dnf_removal_transaction(to_remove) : nil

        if check_mode?
          results = if pr = probe_results
                      pr.empty? ? no_match + (plan || removals) : pr
                    else
                      no_match + (plan || removals)
                    end
          return check_mode_transaction_result(true, results)
        end

        # The CLI cannot run ansible's single install+remove transaction, so
        # install the replacement providers the probe resolved FIRST: cronie
        # is then never erased, so crond is never stopped, and the removal
        # below erases only the packages ansible's own remove_set names.
        if plan
          replacements = plan.select(&.starts_with?("Installed: ")).map { |entry| entry.lchop("Installed: ") }
          unless replacements.empty?
            install_result = remote_exec_tolerating_unknown_repo(
              "#{pkg_manager_binary} install #{options} --allowerasing #{replacements.map { |pkg| quote_package(pkg) }.join(" ")}"
            )
            # A two-step replay that cannot install the replacement (a
            # genuine conflict, say) keeps the old bare-removal behavior
            # instead of failing a task ansible would have completed.
            plan = nil if install_result[:exit_code] != 0
          end
        end

        # Build remove command
        autoremove_flag = true?(@params["autoremove"]?) ? "" : "--setopt=clean_requirements_on_remove=False"
        pkg_list = to_remove.map { |pth| quote_package(pth) }.join(" ")
        cmd = "#{pkg_manager_binary} remove #{options} #{autoremove_flag} #{pkg_list}"

        result = remote_exec_tolerating_unknown_repo(cmd)

        success = result[:exit_code] == 0

        if success
          results = if pr = probe_results
                      pr.empty? ? no_match + (plan || removals) : pr
                    else
                      no_match + (plan || removals)
                    end
          PluginResult.new(
            changed: true,
            failed: false,
            msg: "",
            include_empty_msg: true,
            results: results,
            rc: 0,
            key_order: transaction_key_order
          )
        else
          if lock_failure = malformed_lock_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code])
            return lock_failure
          end
          failure_result(
            "Failed to remove packages",
            error_lines(result),
            result[:exit_code] == 0 ? 1 : result[:exit_code]
          )
        end
      end

      # Whether removing *names* would break an installed package's
      # requirement - `rpm -e --test`'s repo-free verdict, the cheap gate
      # that keeps the python-dnf replay off removals with no dependents.
      private def removal_strands_dependents?(names : Array(String)) : Bool
        result = remote_exec("rpm -e --test #{names.map { |pkg| shell_single_quote(pkg) }.join(" ")}")
        return false if result[:exit_code] == 0
        (result[:stdout] + result[:stderr]).includes?("Failed dependencies")
      end

      # Ansible's dnf/yum module `state: latest` installs a not-yet-
      # installed package (there is nothing to "update" yet) and upgrades
      # one that's already present - it never runs a bare `dnf/yum update
      # <name>` unconditionally, which fails outright ("No match for
      # argument", "No packages marked for upgrade") for any name not
      # already installed. Found via alvistack.openjdk (RHEL-family round
      # 60420): `dnf: {name: temurin-21-jdk, state: latest}` on a fresh
      # host installed fine under ansible-playbook but failed here.
      # Reuses the same classify/batch helpers `handle_install` already
      # gets right, just routing "not installed" to an install batch
      # instead of `already_installed`.
      private def handle_update(names : Array(String), options : String) : PluginResult
        with_staged_remote_rpms(names) do |local_names|
          handle_update_staged(local_names, options)
        end
      end

      private def handle_update_staged(names : Array(String), options : String) : PluginResult
        if empty_failure = empty_name_specs_failure(names, options)
          return empty_failure
        end
        to_install = [] of String
        to_update = [] of String
        file_noops = [] of String
        states = installed_states(names.reject { |pkg| package_group?(pkg) || url_or_file?(pkg) })

        names.each do |pkg|
          if package_group?(pkg)
            to_install << pkg
          elsif url_or_file?(pkg)
            # `latest` is "same as installed" for filenames in real's dnf.py:
            # the identical already-installed NEVRA still resolves to dnf's
            # empty transaction - but like the present path above, that
            # empty transaction still has to run through dnf in a real
            # run, where a failing repo-metadata download fails the task
            # instead of reading as a no-op ok (issue #813). Check mode
            # keeps the no-op classification (issue #781), after the same
            # metadata load the present path owes it (issue #2474).
            if rpm_file_already_installed?(pkg) && check_mode?
              file_noops << pkg
            else
              to_install << pkg
            end
          elsif states[pkg]?
            to_update << pkg
          else
            to_install << pkg
          end
        end

        if check_mode?
          # An installed name under `state: latest` is only changed when an
          # upgrade is actually available - see check_mode_update_probe.
          unless to_update.empty?
            probe = check_mode_update_probe(to_update, options)
            failure = probe[:failure]
            return failure if failure
            to_update = [] of String unless probe[:pending]
          end
          pending = to_install + to_update
          if pending.empty?
            if failure = file_noop_metadata_failure(file_noops)
              return failure
            end
            return with_installed_filename_results(transaction_result(false), names)
          end
          # Same check-mode resolution as the present path's: real marks
          # and resolves before stopping, so an unresolvable spec fails
          # the task instead of reading as "would install" (dnf.py's
          # `state: latest` path records the identical per-spec
          # failures) - and a goal that resolves to nothing is the ok
          # no-op, not a would-install (issue #1574, see the probe).
          unless to_install.empty?
            probe = check_mode_resolve_probe(to_install, options, names)
            failure = probe[:failure]
            return failure if failure
            unless probe[:pending]
              pending = to_update
              return with_installed_filename_results(transaction_result(false), names) if pending.empty?
            end
          end
          probe_results = dnf_transaction_probe_results_optional(names)
          results = if probe_results && !probe_results.empty?
                      strip_probe_filename_entries(probe_results, names)
                    else
                      candidate_nevras(pending, states).map { |nevra| "Installed: #{nevra}" }
                    end
          return with_installed_filename_results(check_mode_transaction_result(true, results), names)
        end

        outcome = dnf_transaction_probe_outcome_optional(names)
        probe_results = outcome ? outcome[:results] : dnf_transaction_probe_results_optional(names)
        if outcome && !outcome[:changed] && !outcome[:failed_any]
          return with_installed_filename_results(transaction_result(false, strip_probe_filename_entries(outcome[:results], names)), names)
        end
        changed = false
        installed = [] of String
        all_output = [] of String

        unless to_install.empty?
          outcome = run_install_batch(to_install, options, names)
          all_output << outcome[:output]

          failure = outcome[:failure]
          return failure if failure

          if outcome[:changed]
            changed = true
            nevras = rpm_nevras(to_install)
            installed.concat(to_install.map { |pkg| "Installed: #{nevras[pkg]? || pkg}" })
          end
        end

        unless to_update.empty?
          outcome = run_update_batch(to_update, options)
          all_output << outcome[:output]

          failure = outcome[:failure]
          return failure if failure

          if outcome[:changed]
            changed = true
            nevras = rpm_nevras(to_update)
            installed.concat(to_update.map { |pkg| "Installed: #{nevras[pkg]? || pkg}" })
          end
        end

        # `state: latest` on an already-latest host is Ansible's ordinary
        # no-op (results [], msg "Nothing to do") - not a "Packages
        # already at latest version" summary of this engine's own making.
        final_results = if pr = probe_results
                          stripped = strip_probe_filename_entries(pr, names)
                          changed && stripped.empty? ? installed : stripped
                        else
                          installed
                        end
        with_installed_filename_results(transaction_result(changed, final_results), names)
      end

      private def run_install_batch(to_install : Array(String), options : String, all_names : Array(String)) : BatchOutcome
        pkg_list = to_install.map { |pth| quote_package(pth) }.join(" ")
        cmd = "#{pkg_manager_binary} install #{options} #{pkg_list}"

        result = remote_exec_tolerating_unknown_repo(cmd)

        if result[:exit_code] != 0
          failure = install_batch_failure(result, to_install, options, all_names)
          if failure
            return {changed: false, message: nil, output: result[:stdout], failure: failure}
          end
          if no_enabled_repositories_output?(result[:stdout] + "\n" + result[:stderr])
            return {changed: false, message: nil, output: result[:stdout], failure: nil}
          end
          return {changed: false, message: nil, output: result[:stdout],
                  failure: failure_result("Failed to install packages", error_lines(result), result[:exit_code])}
        end

        # A requested name can be a virtual package already satisfied
        # by something else installed - `package_installed?`'s own
        # `dnf list installed <name>` pre-check only ever looks up the
        # literal requested name, which a purely virtual/Provides:-
        # satisfied name never has its own `dnf list installed` entry
        # for, so it always fell through to "needs install" here. dnf
        # itself prints a literal "Nothing to do." and still exits 0
        # for that case (a genuine no-op), so trusting exit_code alone
        # always reported changed: true even when nothing happened -
        # same bug class already fixed in apt.cr/package.cr's own
        # apt-get install handling (apt_summary_had_no_effect?), which
        # this handler never got ported to since it's a separate
        # RPM-based code path.
        if result[:stdout].includes?("Nothing to do")
          {changed: false, message: "Package#{to_install.size > 1 ? "s" : ""} #{to_install.join(", ")} already satisfied", output: result[:stdout], failure: nil}
        elsif to_install.any? { |pkg| package_group?(pkg) } && empty_transaction_summary?(result[:stdout])
          {changed: false, message: "Package#{to_install.size > 1 ? "s" : ""} #{to_install.join(", ")} already satisfied", output: result[:stdout], failure: nil}
        else
          {changed: true, message: "Installed: #{to_install.join(", ")}", output: result[:stdout], failure: nil}
        end
      end

      # Issue #321 (Rocky 9): ansible's dnf module never stops at the
      # missing-spec mark - every unresolvable spec is checked off into
      # `failures` and the transaction STILL depsolves the survivors, so
      # a DepsolveError in them (libcurl against the installed
      # libcurl-minimal) fails the task with the depsolve msg
      # "Depsolve Error occurred: \n Problem: ..." AND the per-spec
      # failures list, not the canned install-failure msg. The CLI
      # aborts at the missing spec before ever depsolving, so the
      # Problem block is hunted out with one re-install of the
      # remaining specs: --assumeno (no package can land, the
      # re-resolution still prints the block) - --setopt=strict=0 /
      # --skip-broken would suppress it, which is exactly what
      # ansible's depsolve catch reports as the msg. nil keeps the
      # caller's canned install-failure shape - nothing was stripped,
      # nothing remains, or the survivors re-resolve clean.
      private def depsolve_retry_failure(failures : Array(String), to_install : Array(String), options : String, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), all_names : Array(String)) : PluginResult?
        remaining = specs_without_missing(to_install, failures)
        return nil if remaining.empty? || remaining.size == to_install.size
        retry_list = remaining.map { |pth| quote_package(pth) }.join(" ")
        retry_result = remote_exec_tolerating_unknown_repo(
          "#{pkg_manager_binary} install #{options} --assumeno #{retry_list}"
        )
        depsolve_msg = depsolve_failure_msg(retry_result[:stdout] + "\n" + retry_result[:stderr]) || return nil
        PluginResult.new(
          changed: false,
          failed: true,
          msg: depsolve_msg,
          failures: failures,
          results: dnf_depsolve_failure_results(all_names),
          rc: result[:exit_code],
          key_order: PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_FAILURE_ORDER
        )
      end

      # One count line per transaction kind inside dnf's "Transaction
      # Summary" block - anything to install, upgrade or remove carries
      # at least one, an already-satisfied goal carries none.
      private TRANSACTION_COUNT_LINE = /\A(?:Install|Upgrade|Remove|Reinstall|Downgrade)\s+\d+\s+Packages?\z/

      # Real yum/dnf CLI's own no-op shape for an ALREADY-INSTALLED
      # package GROUP is different from a plain package's: the CLI never
      # prints "Nothing to do" for a group (verified live in a
      # rockylinux:9 container - a second `yum -y install
      # @"Development tools"` exits 0 with a full "Dependencies resolved."
      # run whose "Transaction Summary" section lists NO
      # `Install N Packages` / `Upgrade N Packages` count line at all,
      # just the `====` rule and then `Complete!`), while a transaction
      # that actually installs or upgrades anything always carries at
      # least one such count line right after the Transaction Summary
      # header. Round 900999 tcosta84.yum found the gap: its
      # `yum: {name: "@Development tools", state: present}` warm rerun
      # reported changed: false under ansible-playbook (whose module
      # uses the yum Python API and knows nothing needs installing) but
      # changed: true here on every run, because this handler trusted
      # exit_code plus the plain-package "Nothing to do" text alone.
      # Only consulted for batches that actually contained a group, so
      # plain-package batches keep the existing "Nothing to do"
      # detection untouched.
      #
      # The same block is the answer under --check, where the probe's
      # --assumeno abort replaces `Complete!` with `Operation aborted.`
      # (issue #2069, see check_mode_resolve_probe): the summary is
      # empty there too, so the first blank line after the rule stands
      # for the end of the block either way.
      private def empty_transaction_summary?(output : String) : Bool
        in_summary = false
        output.each_line do |line|
          stripped = line.strip
          if in_summary
            return false if stripped.matches?(TRANSACTION_COUNT_LINE)
            return true if stripped.empty? || stripped == "Complete!"
          else
            in_summary = true if stripped == "Transaction Summary"
          end
        end
        false
      end

      private def run_update_batch(to_update : Array(String), options : String) : BatchOutcome
        pkg_list = to_update.map { |pth| quote_package(pth) }.join(" ")
        cmd = "#{pkg_manager_binary} #{update_verb} #{options} #{pkg_list}"

        result = remote_exec_tolerating_unknown_repo(cmd)

        if result[:exit_code] != 0
          # A repo-metadata download failure reaches the update batch the
          # same way it reaches the install one (issue #857:
          # tvandeveire.ekstack_metricbeat_packetbeat's `state: latest` on
          # an already-installed jre): ansible's module loads every
          # enabled repo's metadata before resolving either transaction,
          # so its fatal carries just libdnf's "Failed to download
          # metadata for repo ..." text with no failures key - the same
          # shape run_install_batch already reports for this (issue #267).
          if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
            return {changed: false, message: nil, output: result[:stdout], failure: PluginResult.new(changed: false, failed: true, msg: metadata_msg, results: [] of String, rc: result[:exit_code], key_order: PluginHelpers::DnfInstallFailures::DNF_METADATA_FAILURE_ORDER)}
          end
          # An update transaction can fail its test the same way an install
          # can (issue #1729): same libdnf exception text as the msg.
          if transaction_failure = transaction_test_failure_result(
               result[:stdout] + "\n" + result[:stderr], result[:exit_code])
            return {changed: false, message: nil, output: result[:stdout], failure: transaction_failure}
          end
          # The update can also fail INSIDE the transaction - a package's
          # scriptlet exiting nonzero - which ansible reports through the
          # identical shape (issue #2425).
          if scriptlet_failure = failed_transaction_result(result[:stdout], result[:stderr], result[:exit_code])
            return {changed: false, message: nil, output: result[:stdout], failure: scriptlet_failure}
          end
          if failure = unknown_error_failure(result)
            return {changed: false, message: nil, output: result[:stdout], failure: failure}
          end
          # The same last-resort classes an install batch reports (issue
          # #3028): an update transaction's download failure and blanket
          # libdnf errors reach ansible's module exactly like an
          # install's, so only output none of them claims keeps the raw
          # "Failed to update packages" dump below.
          if failure = last_resort_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code], -> { dnf_transaction_probe_results(to_update) })
            return {changed: false, message: nil, output: result[:stdout], failure: failure}
          end
          return {changed: false, message: nil, output: result[:stdout], failure: failure_result("Failed to update packages", error_lines(result), result[:exit_code])}
        end

        # Check if anything was actually updated
        if result[:stdout].includes?("Upgraded:") || result[:stdout].includes?("Installed:")
          {changed: true, message: "Updated: #{to_update.join(", ")}", output: result[:stdout], failure: nil}
        else
          {changed: false, message: nil, output: result[:stdout], failure: nil}
        end
      end

      # Ansible's failure shape carries the backend's own error lines in
      # `failures` (failure_response['failures'] is appended to as the
      # transaction goes wrong) - stderr first, then any stdout error
      # lines, each stripped, so the list is deterministic.
      private def error_lines(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Array(String)
        lines = [] of String
        result[:stderr].each_line { |line| lines << line.strip }
        result[:stdout].each_line { |line| lines << line.strip }
        lines.reject(&.empty?)
      end

      # The package-manager command each includer shells out to ("yum"
      # / "dnf"). Defined by the including plugin class.
      abstract def pkg_manager_binary : String

      # The verb used to upgrade already-installed packages to their
      # latest version. yum/dnf accept "update"; dnf5 renamed it to
      # "upgrade" and no longer ships an "update" alias, so the dnf5
      # backend (plugins/dnf5.cr always; dnf/yum under a dnf5 dispatch)
      # uses it. handle_upgrade_all always uses "upgrade"
      # (valid on every backend).
      private def update_verb : String
        @dnf5_backend ? "upgrade" : "update"
      end

      # The `list <query>` argument string (everything after the binary)
      # for a scalar `list:` query. dnf/yum accept the query word as a
      # positional subcommand (`dnf list installed`); included as a hook so
      # dnf5 - whose `list` takes `--installed`/`--available`/`--upgrades`
      # FLAGS instead - can override it. Default keeps the existing
      # single-quoted-positional behavior byte-for-byte.
      # remote_exec hands the command to an ARGV splitter, not to a
      # shell, so shell-quoting the query here passed the literal quotes
      # through to dnf as part of the package spec: `list: installed`
      # became `dnf list 'installed'`, which matches nothing ("No
      # matching packages to list"), and `list: bash` silently returned
      # an EMPTY results list instead of the package Ansible's own
      # `dnf list bash` reports (both live-verified against
      # ansible-core 2.19.11 on fedora:41). Pass the spec through bare.
      private def list_args(query : String) : String
        @dnf5_backend ? dnf5_list_args(query) : "list #{query}"
      end

      # The dnf5 backend's `list` takes flags (--installed/--available/
      # --upgrades/--extras/--obsoletes) where dnf/yum take the same words
      # as positional subcommands; any other scalar query is still a
      # positional package-spec. `list: repos` is not reproduced (real
      # builds it from a RepoQuery; the dnf5 CLI form differs and no
      # package role uses it). Shared by plugins/dnf5.cr and by dnf/yum
      # under a dnf5 dispatch (issue #3119).
      private def dnf5_list_args(query : String) : String
        flag = case query
               when "installed" then "--installed"
               when "available" then "--available"
               when "extras"    then "--extras"
               when "obsoletes" then "--obsoletes"
               when "updates", "upgrades"
                 "--upgrades"
               end
        flag ? "list #{flag}" : "list #{query}"
      end

      private def remote_exec_tolerating_unknown_repo(cmd : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
        result = remote_exec(cmd)
        if result[:exit_code] != 0 && (m = result[:stderr].match(/Unknown repo: '([^']+)'/))
          stripped_cmd = cmd.gsub("--enablerepo=#{m[1]}", "").gsub(/  +/, " ")
          return remote_exec_tolerating_unknown_repo(stripped_cmd) if stripped_cmd != cmd
        end
        result
      end

      # A file-shaped spec whose LOCAL path is not there. Real's
      # base.add_remote_rpms raises dnf's own "Could not open: <path>" for
      # that, which _install_remote_rpms wraps as "Error occurred
      # attempting remote rpm operation: <e>" (robertdebock.atom, round
      # 5410000; dnf.py:801/854-863). A relative path resolves against the
      # plugin's own cwd, exactly as dnf's own open() would.
      private def file_spec_missing?(name : String) : Bool
        path = local_rpm_file_path(name)
        !path.nil? && !File.exists?(path)
      end

      private def quote_package(name : String) : String
        if name.includes?(" ") || name.includes?(">") || name.includes?("<")
          "'#{name}'"
        elsif rpm_glob_spec?(name)
          # A glob has to reach dnf itself (and never the shell, which
          # would expand it against the target's cwd): real's module hands
          # the pattern to python-dnf, so `dnf remove 'nmap*'` is the CLI
          # spelling of the same goal.
          shell_single_quote(name)
        else
          name
        end
      end

      private def package_group?(name : String) : Bool
        name.starts_with?("@")
      end

      # A shell glob spec - dnf's own package-argument pattern syntax.
      private def rpm_glob_spec?(spec : String) : Bool
        spec.includes?('*') || spec.includes?('?') || spec.includes?('[')
      end

      private def package_installed?(name : String) : Bool
        installed_states([name])[name]? || false
      end

      # Whether each of *names* is already satisfied on the host, in the
      # order the checks below have always run, but batched: Ansible's dnf
      # module resolves a whole `name:` list in ONE depsolve, so this
      # engine's per-name probing made capability-style names
      # (`perl(Foo::Bar)`) cost a full dnf4 CLI startup each - ~2.7s per
      # name, minutes for a long list (issue #904). One round trip now
      # answers the rpm side for the whole list, and only the repo-row
      # question needs a dnf invocation - also one for the whole list.
      private def installed_states(names : Array(String)) : Hash(String, Bool)
        states = Hash(String, Bool).new
        bases = Hash(String, String).new
        # Strip version specifiers for checking
        names.each { |name| bases[name] = name.split(/[<>=]/).first.strip }

        batchable = bases.values.uniq!.select { |base| rpm_probe_batchable?(base) }
        probes = rpm_spec_probes(batchable, RPM_NEVRA_QUERYFORMAT)
        # Only a Provides:-satisfied spec needs the repo-row disambiguation.
        # When nothing installed provides the name, both arms below answer
        # false, so asking dnf anyway costs a full CLI startup (~1-3s) that
        # ansible's single in-process depsolve never pays and pushes an
        # async install past its first poll tick (issue #2985).
        needs_carried = batchable.select do |base|
          probe = probes[base]?
          probe && !probe[:installed] && probe[:provides]
        end
        carried = repos_carrying(needs_carried)

        bases.each do |name, base_name|
          # Glob specs (whose row listing would be the whole archive) and
          # anything the batch framing cannot carry keep the per-name path.
          unless batchable.includes?(base_name)
            states[name] = package_installed_individually?(name)
            next
          end

          probe = probes[base_name]?
          states[name] = if probe.nil?
                           package_installed_individually?(name)
                         elsif probe[:installed]
                           # Try a plain `rpm -q <name>` first (correctly
                           # matches both a bare name and a NEVRA-style
                           # "name-version" specifier).
                           true
                         elsif carried.includes?(base_name)
                           # But never let a Provides: hit stand in for a
                           # name the repos carry themselves: Ansible's dnf
                           # module hands `name:` to python-dnf untouched,
                           # which resolves it to the repo package of that
                           # exact name - a depsolve-level fatal on Rocky 9,
                           # where `dnf: name: curl` on a host whose
                           # curl-minimal Provides: "curl" fails the task
                           # (curl conflicts with curl-minimal; zorlin.rust
                           # round round29879595, issue #280), not the
                           # already-installed no-op this fallback used to
                           # answer. A package of this exact name being
                           # available means not-installed, so the install
                           # batch runs and dnf reports its own failure
                           # through the already-shaped depsolve/no-match
                           # paths; a purely virtual name like RHEL 9's
                           # `php-json` has no repo row, that listing fails
                           # (like every other error: no binary, dead
                           # repos), and the `--whatprovides` answer keeps
                           # those.
                           false
                         else
                           # A VIRTUAL package name satisfied purely via
                           # another real package's `Provides:` (e.g.
                           # RHEL 9's `php-json`, bundled into `php-common`
                           # since PHP 8.0, or every `perl(Module)` name) -
                           # `--whatprovides` ALONE regresses any
                           # version-pinned NEVRA name (`rpm -q
                           # --whatprovides telegraf-1.18.2` fails even when
                           # that exact NEVRA is installed, verified live),
                           # which is why the exact-name query runs first.
                           probe[:provides]
                         end
        end
        states
      end

      # The one-spec form of the probe chain above, unchanged in behavior
      # for the specs the batched framing cannot carry.
      private def package_installed_individually?(name : String) : Bool
        base_name = name.split(/[<>=]/).first.strip

        result = remote_exec("rpm -q #{shell_single_quote(base_name)} 2>/dev/null")
        return true if result[:exit_code] == 0

        available = remote_exec("#{pkg_manager_binary} -q list --available #{shell_single_quote(base_name)} 2>/dev/null")
        return false if available[:exit_code] == 0

        result = remote_exec("rpm -q --whatprovides #{shell_single_quote(base_name)} 2>/dev/null")
        result[:exit_code] == 0
      end

      # The names among *specs* the enabled repos carry as a package of
      # exactly that name - ONE dnf invocation for the whole list.
      private def repos_carrying(specs : Array(String)) : Set(String)
        carried = Set(String).new
        dnf_available_rows(specs).each do |row|
          if name = row["name"].as_s?
            carried << name
          end
        end
        carried
      end

      # The `dnf list --available` rows for a whole list of specs, in one
      # invocation: a batch answers rc 0 when ANY spec matched, so the
      # per-spec verdict comes from the rows' own package names rather
      # than from the exit status.
      private def dnf_available_rows(specs : Array(String)) : Array(JSON::Any)
        return [] of JSON::Any if specs.empty?
        result = remote_exec("#{pkg_manager_binary} -q list --available #{specs.map { |spec| shell_single_quote(spec) }.join(" ")} 2>/dev/null")
        parse_dnf_list_output(result[:stdout])
      end

      # Batched #rpm_nevra over a whole list: ONE round trip for every
      # plain spec, the per-spec query only for a path/glob spec the batch
      # framing cannot carry.
      private def rpm_nevras(names : Array(String)) : Hash(String, String)
        plain = names.select { |pkg| rpm_probe_batchable?(pkg) && !local_rpm_file?(pkg) }.to_set
        probes = rpm_spec_probes(plain.to_a, RPM_GLOB_NEVRA_QUERYFORMAT)
        names.each_with_object({} of String => String) do |pkg, nevras_out|
          if !plain.includes?(pkg)
            nevras_out[pkg] = rpm_nevra(pkg)
            next
          end
          nevra = probes[pkg]?.try(&.[:nevra])
          nevras_out[pkg] = nevra.nil? || nevra.empty? ? pkg : nevra
        end
      end

      private def handle_autoremove(prefix : Array(String) = [] of String, names : Array(String)? = nil) : PluginResult
        probe_results = dnf_transaction_probe_results_optional(names || [] of String, "absent")
        if check_mode?
          if failure = fill_sack_metadata_failure
            return failure
          end
          results = probe_results || prefix
          changed = results.any? { |entry| entry.starts_with?("Removed: ") || entry.starts_with?("Installed: ") }
          return check_mode_transaction_result(changed, results)
        end
        options = build_dnf_options
        cmd = "#{pkg_manager_binary} autoremove #{options}"

        result = remote_exec_tolerating_unknown_repo(cmd)

        success = result[:exit_code] == 0

        if success
          if pr = probe_results
            changed = pr.any? { |entry| entry.starts_with?("Removed: ") || entry.starts_with?("Installed: ") }
            return transaction_result(changed, pr)
          end
          changed = result[:stdout].includes?("Removed:")
          # Ansible's autoremove has no prose summary of its own: it goes
          # through the very same transaction result as any other dnf
          # call, so a removal reports its `results` entries and a no-op
          # reports "Nothing to do". The "No match for argument:" entries a
          # no-op removal already marked ride in front of them.
          transaction_result(changed, prefix + autoremove_results(result[:stdout]))
        else
          # ansible's autoremove path fill_sack()s first, so an unloadable
          # repo reports libdnf's bare metadata msg - present in this
          # output - not the canned wrapper below (issue #1031).
          if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
            return repo_metadata_failure_result(metadata_msg)
          end
          if lock_failure = malformed_lock_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code])
            return lock_failure
          end
          failure_result("Autoremove failed", error_lines(result), result[:exit_code], prefix)
        end
      end

      # The packages an autoremove/upgrade transaction reported removing,
      # in Ansible's `results` spelling. The dnf transaction summary lists
      # them as "Removed:  <name>-<version>-<release>.<arch>", which is
      # already exactly the string Ansible's results array carries.
      private def autoremove_results(output : String) : Array(String)
        output.each_line.map(&.strip).select { |line| line.starts_with?("Removed:") }.map { |line| line.sub(/^Removed:\s*/, "") }.reject(&.empty?).to_a
      end

      private def handle_upgrade_all : PluginResult
        probe_results = dnf_transaction_probe_results_optional(["*"], "latest")
        if check_mode?
          if failure = fill_sack_metadata_failure
            return failure
          end
          results = probe_results || [] of String
          changed = results.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
          return check_mode_transaction_result(changed, results)
        end
        # ansible's dnf.py resolves `name: '*'` + `state: latest` via a bare
        # base.upgrade_all() on the Python API, whose Base() never reads
        # /etc/dnf/dnf.conf, so conf.best is False whatever `nobest` says
        # (the `conf.best = not self.nobest` forcing is per-package-spec
        # only). With best unset, conflicting updates are silently dropped
        # and the task succeeds; the CLI would pick up Rocky's dnf.conf
        # best=True and die with a Depsolve Error (issue #299).
        options = build_dnf_options(force_nobest: true)
        cmd = "#{pkg_manager_binary} upgrade #{options}"

        result = remote_exec_tolerating_unknown_repo(cmd)

        success = result[:exit_code] == 0

        if success
          if pr = probe_results
            changed = pr.any? { |entry| entry.starts_with?("Installed: ") || entry.starts_with?("Removed: ") || entry.starts_with?("Downloaded: ") }
            return transaction_result(changed, pr)
          end
          changed = result[:stdout].includes?("Upgraded:") ||
                    result[:stdout].includes?("Installed:")
          transaction_result(changed, upgrade_results(result[:stdout]))
        else
          # ansible's upgrade_all path fill_sack()s first, so an unloadable
          # repo reports libdnf's bare metadata msg - present in this
          # output - not the canned wrapper below (issue #1031).
          if metadata_msg = repo_metadata_failure_msg(result[:stdout] + "\n" + result[:stderr])
            return repo_metadata_failure_result(metadata_msg)
          end
          if lock_failure = malformed_lock_failure_result(result[:stdout] + "\n" + result[:stderr], result[:exit_code])
            return lock_failure
          end
          # Same blanket-handler wrap as the install/update batches
          # above: cacheonly's download-time cache verification failure is
          # the bare-message, no-`failures` shape, not the raw dump.
          unknown_error_failure(result) ||
            failure_result("Failed to upgrade system", error_lines(result), result[:exit_code])
        end
      end

      # The packages an upgrade transaction touched, in Ansible's `results`
      # spelling - the transaction summary's own "Upgraded:" /
      # "Installed:" lines, which are already the exact strings real
      # puts in that array.
      private def upgrade_results(output : String) : Array(String)
        output.each_line.map(&.strip).select { |line| line.starts_with?("Upgraded:") || line.starts_with?("Installed:") }.reject(&.empty?).to_a
      end

      # `best` and `nobest` share one meaning on the dnf5 backend (the
      # libdnf5 solver's "best" flag) and are mutually exclusive, so
      # normalize `best` onto the `nobest` handling build_dnf_options
      # implements (plugins/dnf5.cr always; dnf/yum under a dnf5 dispatch,
      # issue #3119). The dnf4 backend keeps best/nobest as the two
      # distinct flags it documents, so its callers skip this.
      private def normalize_best_param : Nil
        best = @params["best"]?
        return if best.nil? || best.strip.empty?
        @params["nobest"] = true?(best) ? "false" : "true"
      end

      private def build_dnf_options(force_nobest : Bool = false, goal_filters : Bool = true, include_exclude : Bool = true) : String
        options = [] of String

        # Always use -y for non-interactive
        options << "-y"

        # Enable/disable repos - a blank entry (e.g. `enablerepo: "{{ some_var
        # | default('') }}"` resolving empty) is Ansible's own no-op,
        # not a repo named "". Passing it through as `--enablerepo=` instead
        # makes dnf hard-fail with `Error: Unknown repo: ''` - found via
        # gabops.cron (RHEL-family round 60447). Both are list-typed in the
        # module, so a whole-value `{{ list_var }}` reaches this plugin as
        # the JSON array the wire serializes it to; comma-splatting that raw
        # text fused the members with their brackets and quotes and made the
        # task install without the repos real enables (issue #2426's
        # adfinis.icinga2_agent).
        string_list_param("enablerepo").each do |repo|
          options << "--enablerepo=#{repo}"
        end

        string_list_param("disablerepo").each do |repo|
          options << "--disablerepo=#{repo}"
        end

        # GPG check - Ansible's dnf module explicitly sets BOTH
        # conf.gpgcheck AND conf.localpkg_gpgcheck to `not disable_gpg_check`
        # (verified in ansible-core's own dnf.py: "conf.localpkg_gpgcheck =
        # not disable_gpg_check"), overriding dnf's own actual default for
        # local/URL package installs, which is gpgcheck-OFF regardless of
        # the repo gpgcheck=1 setting in dnf.conf. Plain `--nogpgcheck` only
        # covers the repo-package path; without also forcing
        # `--setopt=localpkg_gpgcheck=1` here, a `name: https://.../foo.rpm`
        # install silently skipped signature verification (inherited dnf's
        # own default), diverging from ansible-playbook which
        # correctly refuses an RPM whose signing key isn't imported. Found
        # benchmarking geerlingguy.selenium's "Install Chrome (if
        # configured, RedHat)" task (direct google-chrome-stable RPM URL,
        # no imported key) - Ansible failed with "Failed to validate
        # GPG signature", krikri-playbook installed it anyway.
        if true?(@params["disable_gpg_check"]?)
          options << "--nogpgcheck"
        else
          options << "--setopt=localpkg_gpgcheck=1"
        end

        # Security/bugfix updates. Skipped for the already-installed no-op
        # resolution probe (goal_filters: false): real marks nothing for a
        # spec that is installed and resolves an EMPTY goal, where the
        # advisory filters are inert - but the CLI probe names the specs
        # itself, so dnf's filter drops every match and fails (see the
        # probe site below).
        if goal_filters && true?(@params["security"]?)
          options << "--security"
        end

        if goal_filters && true?(@params["bugfix"]?)
          options << "--bugfix"
        end

        # Weak dependencies
        if false?(@params["install_weak_deps"]?)
          options << "--setopt=install_weak_deps=False"
        end

        # Skip broken packages
        if true?(@params["skip_broken"]?)
          options << "--skip-broken"
        end

        # Best/nobest. ansible-core's embedded dnf script sets
        # conf.best = not nobest when nobest is given, else conf.best =
        # best when best is given, else leaves the distro config alone
        # (--best here is the CLI's built-in default). allow_downgrade is
        # module logic in _mark_package_install, not a resolver flag, so
        # it emits no CLI option.
        nobest_raw = @params["nobest"]?
        best_raw = @params["best"]?
        if force_nobest
          options << "--nobest"
        elsif nobest_raw && !nobest_raw.strip.empty?
          options << (true?(nobest_raw) ? "--nobest" : "--best")
        elsif best_raw && !best_raw.strip.empty?
          options << (true?(best_raw) ? "--best" : "--nobest")
        elsif !true?(@params["skip_broken"]?)
          options << "--best"
        end

        # Allow erasing already-installed packages to resolve dependencies
        # (dnf's own --allowerasing transaction flag). Verified in
        # ansible-core's dnf.py: `allowerasing` goes straight into
        # `base.resolve(allow_erasing=self.allowerasing)`.
        if true?(@params["allowerasing"]?)
          options << "--allowerasing"
        end

        # Run entirely from the local cache - no metadata download/update
        # (dnf's -C/--cacheonly; ansible-core sets conf.cacheonly,
        # dnf.py _configure_base).
        if true?(@params["cacheonly"]?)
          options << "--cacheonly"
        end

        # Alternate dnf.conf path (dnf's -c/--config). ansible-core
        # points conf.config_file_path at it and fails when unreadable
        # (dnf.py _configure_base); the CLI pass-through relies on dnf's
        # own equivalent read failure.
        if conf_file = @params["conf_file"]?
          options << "--config=#{shell_single_quote(conf_file)}" unless conf_file.strip.empty?
        end

        # Disable dnf.conf excludes entirely ("all"), just [main]'s
        # ("main"), or one repo's ("<repoid>") for this transaction (dnf's
        # --disableexcludes; ansible-core appends to
        # conf.disable_excludes, dnf.py _configure_base).
        if disable_excludes = @params["disable_excludes"]?
          options << "--disableexcludes=#{disable_excludes}" unless disable_excludes.strip.empty?
        end

        # Per-transaction plugin enable/disable (dnf's
        # --enableplugin/--disableplugin). ansible-core passes these
        # sets to base.init_plugins (dnf.py _base) - never persisted
        # beyond the transaction, exactly like the CLI flags.
        string_list_param("enable_plugin").each do |plugin|
          options << "--enableplugin=#{plugin}"
        end

        string_list_param("disable_plugin").each do |plugin|
          options << "--disableplugin=#{plugin}"
        end

        # Package name(s) to exclude from present/latest operations (dnf's
        # --exclude; ansible-core appends to conf.exclude, dnf.py
        # _configure_base - a list or comma-separated string, listified
        # exactly like enablerepo/disablerepo already are above). Quoted
        # so a glob like `kernel*` reaches dnf without the target shell
        # expanding it.
        # Per-transaction excludes are goal filters too: skipped for the
        # no-op probe for the same reason as --security/--bugfix above
        # (an excluded-but-installed spec is unmarked in real, and the
        # CLI probe's own named goal would filter it out instead).
        if include_exclude
          string_list_param("exclude").each do |pkg|
            options << "--exclude=#{shell_single_quote(pkg)}"
          end
        end

        # Alternate install root, relative to which all packages install
        # (dnf's --installroot; ansible-core sets conf.installroot,
        # dnf.py _configure_base, defaulting to "/"). "/" is dnf's own
        # default, so it isn't emitted.
        installroot_value : String? = nil
        if installroot = @params["installroot"]?
          unless installroot.strip.empty? || installroot == "/"
            options << "--installroot=#{shell_single_quote(installroot)}"
            installroot_value = installroot
            varsdir = "#{installroot.chomp("/")}/etc/dnf/vars"
            options << "--setopt=varsdir=#{shell_single_quote(varsdir)}"
          end
        end

        # Install packages as if running a different OS release version
        # (dnf's --releasever; ansible-core overrides
        # conf.substitutions['releasever'], dnf.py _configure_base).
        if releasever = @params["releasever"]?
          options << "--releasever=#{shell_single_quote(releasever)}" unless releasever.strip.empty?
        elsif installroot_value
          rv = host_releasever(installroot_value)
          options << "--releasever=#{shell_single_quote(rv)}" unless rv.empty?
        end

        # Disable SSL validation of the repo servers for this transaction
        # (dnf's sslverify conf option via --setopt; ansible-core sets
        # conf.sslverify = sslverify, dnf.py _configure_base, default
        # true). Only the false case needs a flag - true is dnf's default.
        if false?(@params["sslverify"]?)
          options << "--setopt=sslverify=False"
        end

        # Download packages without installing (dnf's --downloadonly;
        # ansible-core sets conf.downloadonly, dnf.py _configure_base).
        if true?(@params["download_only"]?)
          options << "--downloadonly"
        end

        # Alternate package-download directory - only meaningful with
        # download_only, exactly as in ansible-core (conf.destdir is
        # only set when download_only is set, dnf.py _configure_base).
        if true?(@params["download_only"]?) && (download_dir = @params["download_dir"]?)
          options << "--downloaddir=#{shell_single_quote(download_dir)}" unless download_dir.strip.empty?
        end

        # Real dnf5 sets conf.skip_unavailable for the advisory-filtered
        # security/bugfix update path, so a package with no applicable
        # advisory is skipped (ok/changed:false) rather than hard-failing
        # "No match for argument ... in selected advisories"; the dnf5 CLI
        # needs an explicit --skip-unavailable to reproduce that. Appended
        # LAST, exactly where plugins/dnf5.cr's dispatch_state used to add
        # it per-call (moved here so dnf/yum's own dnf5 dispatch, issue
        # #3119, builds the identical command line).
        if @dnf5_backend && goal_filters && (true?(@params["security"]?) || true?(@params["bugfix"]?))
          options << "--skip-unavailable"
        end

        options.join(" ")
      end

      # List-typed params (`enablerepo:`, `disablerepo:`, `exclude:`,
      # `enable_plugin:`, `disable_plugin:`) arrive either as a JSON array
      # string (the PluginManager serializes list params with JSON's own
      # .to_s) or as the comma-separated string Ansible's
      # yumdnf.listify_comma_sep_strings_in_list still accepts for these
      # same options ("It's possible someone passed a comma separated
      # string since it used to be a string type"). ONLY valid JSON,
      # though - never a Python-repr repair pass: a value that merely LOOKS
      # like a container is a plain STRING in ansible-core (live-verified
      # vs ansible-playbook 2.19.11, see apt.cr's parse_package_names), and
      # a whole-value `{{ list_var }}` container arg arrives as the
      # double-quoted JSON the wire serialized it to (see
      # substitute_task_params's whole-single-span comment). This is the
      # ONE decoder for every list-typed option: a blank member is
      # Ansible's no-op, never an empty repo/plugin name to hand the
      # command line (see build_dnf_options's enablerepo comment), so both
      # wire forms drop it.
      private def string_list_param(key : String) : Array(String)
        raw = @params[key]?
        return [] of String if raw.nil? || raw.strip.empty?

        parsed = JSON.parse(raw).as_a.map(&.as_s) rescue nil
        return parsed.map(&.strip).reject(&.empty?) if parsed

        raw.split(",").map(&.strip).reject(&.empty?)
      end
    end
  end
end
