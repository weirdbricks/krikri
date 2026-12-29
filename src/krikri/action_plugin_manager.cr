require "json"
require "./needle_lookup"
require "./module_utils_deprecations"
require "./plugin_helpers/module_crash_wording"
require "./variable_substitutor"
require "./base_action_plugin"
require "./template_action_plugin"
require "./action_plugins/debug_action_plugin"
require "./action_plugins/assert_action_plugin"
require "./action_plugins/fail_action_plugin"
require "./action_plugins/set_fact_action_plugin"
require "./action_plugins/pause_action_plugin"
require "./action_plugins/synchronize_action_plugin"
require "./action_plugins/add_host_action_plugin"

module Krikri
  # Action Plugin Manager
  # Detects which plugins have action components and runs them on the controller
  # before delegating to the regular plugin on the remote

  class ActionPluginManager
    # Map of module names to their action plugin classes
    ACTION_PLUGINS = {
      "ansible.builtin.template" => TemplateActionPlugin,
      "template"                 => TemplateActionPlugin,
      # These 7 return an ActionResult.final (see base_action_plugin.cr)
      # instead of modified_params - the caller never invokes a module
      # (local or remote) afterward at all. ansible-core's own
      # debug/assert/fail/set_fact/pause/add_host have always been
      # action-plugin only (no target-side module) - this closes that
      # architectural gap while also removing an SSH round trip + upload
      # per task for remote hosts. synchronize (ansible.posix) joins them
      # with the same shape: Ansible's own synchronize runs rsync
      # from the controller/delegate, never on the target. See each
      # action_plugins/*_action_plugin.cr for the per-module rationale.
      "ansible.builtin.debug"    => DebugActionPlugin,
      "debug"                    => DebugActionPlugin,
      "ansible.builtin.assert"   => AssertActionPlugin,
      "assert"                   => AssertActionPlugin,
      "ansible.builtin.fail"     => FailActionPlugin,
      "fail"                     => FailActionPlugin,
      "ansible.builtin.set_fact" => SetFactActionPlugin,
      "set_fact"                 => SetFactActionPlugin,
      "ansible.builtin.pause"    => PauseActionPlugin,
      "pause"                    => PauseActionPlugin,
      "ansible.builtin.add_host" => AddHostActionPlugin,
      "add_host"                 => AddHostActionPlugin,
      # synchronize: controller-side action plugin (Ansible's own
      # synchronize runs its rsync subprocess from the controller/delegate
      # with rsync dialing out itself - see SynchronizeActionPlugin's own
      # comment) - ActionResult.final, no module dispatch afterward.
      "ansible.posix.synchronize" => SynchronizeActionPlugin,
      "synchronize"               => SynchronizeActionPlugin,
    }

    # Check if a module has an action plugin
    def self.has_action_plugin?(module_name : String) : Bool
      ACTION_PLUGINS.has_key?(module_name)
    end

    # Whether the action plugin dispatched for *module_name* opts into
    # async - ansible-core's ActionBase._supports_async, False unless the
    # plugin sets it (see ActionPlugin.supports_async?). A module with no
    # action plugin here is never refused: it runs real's normal action,
    # which supports async.
    def self.supports_async?(module_name : String) : Bool
      return false if module_name.split(".").last == "async_status"
      plugin_class = ACTION_PLUGINS[module_name]?
      plugin_class.nil? || plugin_class.supports_async?
    end

    # ActionBase.run refuses `async:` for an action plugin that never set
    # _supports_async (action/__init__.py): an uncaught AnsibleActionFail
    # whose text names the action AS WRITTEN, raised before the plugin body
    # ever runs. krikri's plugins all leave the flag unset in ansible-core
    # 2.21.6 / ansible.posix 2.2.2 (see ActionPlugin.supports_async?), so a
    # task like `debug: ... async: 5` fails here instead of running
    # synchronously (live-verified against 2.21.6, issue #2790). 0 is falsy,
    # exactly like real's async_val.
    def self.async_refusal(module_name : String, action_name : String?, async_seconds : Int32?) : ActionResult?
      seconds = async_seconds
      return nil if seconds.nil? || seconds == 0
      return nil if supports_async?(module_name)
      ActionResult.action_failure("This action (#{action_name || module_name}) does not support async.")
    end

    # Modules whose action plugin ALWAYS returns ActionResult.final - no
    # module ever runs afterward, local or remote (unlike template:,
    # whose action plugin only rewrites params before a real module still
    # executes to actually write the file). PluginManager's own
    # pre-upload pass (collect_required_plugins) uses this to skip
    # putting these 7 in a remote host's upload set entirely - nothing
    # in the normal execution path ever calls get_local_plugin_path for
    # them, so uploading them was pure waste. Kept as a fixed set rather
    # than derived from ACTION_PLUGINS, since template: is a real
    # counter-example living in the same map. Unlike the others, add_host
    # has no plugins/*.cr binary at all (there is nothing a target-side
    # add_host process could ever do), so it relies on this set.
    CONTROLLER_ONLY_MODULES = Set{
      "ansible.builtin.debug", "debug",
      "ansible.builtin.assert", "assert",
      "ansible.builtin.fail", "fail",
      "ansible.builtin.set_fact", "set_fact",
      "ansible.builtin.pause", "pause",
      "ansible.posix.synchronize", "synchronize",
      "ansible.builtin.add_host", "add_host",
    }

    # The action plugins that need the parser's non-string-literal markers
    # (NON_STRING_PARAM_PREFIX / NON_STRING_MEMBER_PREFIX) INTACT instead of
    # the demoted plain text every other action plugin gets - each for a
    # different reason, so keep their individual rationale at the call site.
    MARKER_KEPT_MODULES = Set{
      "ansible.builtin.set_fact", "set_fact",
      "ansible.builtin.template", "template",
      "ansible.builtin.fail", "fail",
      "ansible.builtin.pause", "pause",
      "ansible.posix.synchronize", "synchronize",
      "ansible.builtin.add_host", "add_host",
    }

    def self.skips_module_dispatch?(module_name : String) : Bool
      CONTROLLER_ONLY_MODULES.includes?(module_name)
    end

    # Execute action plugin on controller
    # Returns ActionResult with modified params or error
    # `inventory` is the run's shared Inventory, passed only so plugins
    # that mutate run-scoped state (add_host:) reach the same object
    # every play's hosts:-pattern resolution reads from.
    # `deadline` is the task's own `timeout:` wall-clock limit as an
    # absolute instant (nil when the task carries none) - real's
    # TASK_TIMEOUT alarm covers the action plugin too (it wraps all of
    # handler.run), so a long-running action gets the deadline handed to
    # it (only pause: reads it today; the executor additionally guards
    # the whole dispatch itself, see
    # TaskExecutor#execute_action_with_deadline).
    # `action_name` is the module spelling AS WRITTEN in the task - the
    # modules that validate their own args against the real spec
    # (synchronize) print it in the Unsupported-parameters message like
    # real does; nil only from contexts without a task (tests).
    def self.execute_action( # ameba:disable Metrics/CyclomaticComplexity
module_name : String,
                            params : Hash(String, String),
                            vars : Hash(String, JSON::Any),
                            host : Host,
                            inventory : Inventory? = nil,
                            task_host : Host? = nil,
                            check_mode : Bool = false,
                            deadline : Time::Instant? = nil,
                            action_name : String? = nil,
                            task_source_file : String? = nil,
                            task_source_line : Int32 = 0,
                            task_raw_params : Hash(String, String)? = nil,
                            become : Bool = false,
                            become_user : String? = nil,
                            diff_mode : Bool = false,
                            async_seconds : Int32? = nil,) : ActionResult
      # Get action plugin class
      plugin_class = ACTION_PLUGINS[module_name]?
      unless plugin_class
        # No action plugin for this module - pass through
        return ActionResult.pass_through
      end

      # ActionBase.run refuses `async:` before the action plugin's body -
      # see self.async_refusal.
      if refusal = async_refusal(module_name, action_name, async_seconds)
        return refusal
      end

      # The parser's non-string-literal markers (NON_STRING_PARAM_PREFIX)
      # are plugin-wire dressing: in-process action plugins that never
      # consult the native type get the demoted plain string, the same
      # contract BasePlugin's param parse gives the plugin binaries
      # (otherwise `debug: verbosity: 2` / `assert: quiet: true` /
      # `pause: minutes: 5` would read the marker-prefixed text as their
      # value). template: opts OUT - its action plugin coerces a marked
      # non-string src through Python str() itself (a bool src must be
      # searched for as "True", not "true"), so it needs the marker intact.
      # fail: opts out too - its action puts the task arg into
      # result['msg'] VERBATIM (real action/fail.py has no coercion), so a
      # marked non-string literal must reach it marked for the native type
      # to land in the wire result/fatal dump/registered var (live-verified
      # vs 2.19.11: `fail: {msg: 50}` fails with {"msg": 50}).
      # pause: opts out for the same reason, on a different param: its
      # minutes/seconds ride Ansible's int CALLABLE, under which a Python
      # bool IS an int (`seconds: true` waits 1s, `seconds: false`
      # clamps up to the same 1s minimum - both live-verified vs
      # 2.19.11) and a float truncates (int(1.9) == 1). The demoted text
      # alone makes "true" an unparseable string, so the native type has
      # to survive the trip to the plugin.
      # add_host: opts out entirely - its host_vars are the task args
      # VERBATIM (Ansible hands the action the YAML types, so
      # `ansible_port: 2222` becomes an int host var and `foo: ~` None,
      # issue #2630), and its group source has to keep both its native
      # type (a `groups: 0`/false is falsy, a mapping raises) and the
      # literal-list shape the parser now JSON-encodes.
      # synchronize: opts out for the src/dest native type only - its
      # action plugin mirrors the real action's path-munging crashes on a
      # non-string YAML literal (see
      # SynchronizeActionPlugin#munging_literal_type_failure) and demotes
      # the markers itself once those probes are done.
      # set_fact: opts out because its plugin decodes NATIVE_TYPED_PREFIX
      # values itself (cacheable:/fact values) and, since issue #2673,
      # reads each fact key's native YAML type behind
      # VARNAME_KEY_TYPE_PREFIX - the demotion would erase both before
      # validate_variable_name's refusal could name the key's type.
      # For the opt-out modules only QUOTED_STRING_PARAM_PREFIX markers are
      # demoted here (`strip_quoted_string_markers`); the NON_STRING_* and
      # key-type markers stay intact for the plugin's own native readers.
      unless MARKER_KEPT_MODULES.includes?(module_name)
        params = Krikri.strip_non_string_param_markers(params)
      else
        params = Krikri.strip_quoted_string_markers(params)
      end

      # debug:'s own verbosity: gate (DebugActionPlugin) reads this back
      # out - previously never set on THIS path (only build_plugin_config's
      # remote-dispatch path set it, which the normal debug:/assert:/...
      # task-execution flow never reaches anymore now that they're
      # controller-only action plugins - see CONTROLLER_ONLY_MODULES's
      # own comment). A role's `debug: ... verbosity: N` always compared
      # against a hardcoded 0 regardless of real -v/-vv/-vvv flags.
      # Sourced from vars (ansible_verbosity, already set by the
      # executor's own build_vars_context) rather than adding a new
      # parameter to this method and every one of its 3 call sites.
      params = params.dup
      params["_verbosity"] = (vars["ansible_verbosity"]?.try(&.as_i64?) || 0_i64).to_s
      # Same pattern for the task's resolved check mode - the
      # controller-only plugins never go through build_plugin_config's
      # own check_mode injection, so synchronize (whose check-mode
      # behavior IS the rsync --dry-run flag, Ansible module's own shape)
      # reads it back from here.
      params["_ansible_check_mode"] = check_mode.to_s
      # set_fact templates its keys inside the action plugin (real
      # set_fact.py's templar.template(k)), so the plugin needs the task's
      # source position for the invalid/undefined key's Origin chain.
      if module_name == "ansible.builtin.set_fact" || module_name == "set_fact"
        if task_source_file
          params["_krikri_setfact_source_file"] = task_source_file
        end
        params["_krikri_setfact_source_line"] = task_source_line.to_s if task_source_line > 0
      end

      # Execute action on controller. debug:'s `var:` is resolved inside
      # the plugin (real's action/debug.py evaluates it through the
      # Templar), so the param's own source position has to be registered
      # here for a deprecation that read trips to carry the Origin real
      # prints - the task-param substitution sites that normally provide
      # it have already been popped by this point. The site's TEXT always
      # names the variable the read resolved, because a read's Origin is
      # only claimed for a site whose template NAMES it
      # (VarSubstitutor#deprecation_site_names?) - see #debug_var_site.
      var_site = debug_var_site(task_raw_params, params, vars, host, task_source_file, task_source_line)
      # debug's `var:` is special-cased by ansible's task-arg finalizer: the
      # action evaluates its FINALIZED text as an expression, and whether
      # that text is trusted depends on how it was built. The plugin cannot
      # reconstruct that from the substituted string alone (a literal
      # `{{ 'foo' }}` and a bare `{{ foo }}` both arrive as plain text), so
      # hand it the raw argument and the value's defining Origin. Both are
      # internal bookkeeping and never reach the result.
      raw_var = task_raw_params.try(&.["var"]?)
      if debug_var_param?(module_name, params)
        params["_ansible_debug_raw_var"] = raw_var if raw_var
        if (origin = var_site.origin) && !origin.empty?
          params["_ansible_debug_var_origin"] = origin
        end
      end

      # Create and execute action plugin
      # The task's EFFECTIVE diff mode (a task-level `diff:` keyword
      # overrides --diff), the same value build_plugin_config hands a
      # dispatched module. It travels as a constructor argument rather
      # than a param: some action plugins (set_fact) turn every leftover
      # param into data, so injecting an engine-only key would leak it.
      action_plugin = plugin_class.new(params, vars, host, inventory, task_host, deadline, action_name, become, become_user, diff_mode)

      # Check if should run
      unless action_plugin.should_run?
        return ActionResult.pass_through
      end

      result = if debug_var_param?(module_name, params) && task_source_file
                 VarSubstitutor.set_current_task_param(task_source_file, task_source_line, "var", var_site.text, var_site.origin)
                 begin
                   action_plugin.execute
                 ensure
                   VarSubstitutor.pop_current_task_param
                 end
               else
                 action_plugin.execute
               end
      attach_module_utils_import_deprecations(module_name, result, vars["playbook_dir"]?.try(&.as_s?))
      result
    end

    private def self.debug_var_param?(module_name : String, params : Hash(String, String)) : Bool
      return false unless module_name == "ansible.builtin.debug" || module_name == "debug"
      var = params["var"]?
      !var.nil? && !var.empty?
    end

    # The site a top-level fact read inside debug's `var:` is blamed on.
    record DebugVarSite, text : String? = nil, origin : String? = nil

    # debug:'s `var:` argument is read as a VALUE, not as a template that
    # names the variable: real hands the argument's resolved value to
    # evaluate_expression (action/debug.py), so the deprecation is Origin'd
    # at that value's own defining position.
    #
    # A literal argument IS the value, and its token in the task is that
    # position (publicarray.unbound's `var: ansible_service_mgr`, issue
    # #1770, live-verified against 2.21.6). A TEMPLATED argument passes the
    # stored value through, so the block lands where THAT value is defined:
    # a `{{ name }}` on name's declaration, a loop item's `{{ item }}` on
    # the item's own YAML scalar (eendroroy.rbenv's with_items list of fact
    # names, issue #1904, live-verified against 2.21.6). A template that
    # BUILDS the name instead (`var: "ansible_{{ 'os_family' }}"`) makes
    # real fail the task outright ("Encountered untrusted template or
    # expression"), so those stay silent rather than mislabel the Origin.
    private def self.debug_var_site(
      raw_params : Hash(String, String)?,
      params : Hash(String, String),
      vars : Hash(String, JSON::Any),
      host : Host,
      task_source_file : String?,
      task_source_line : Int32,
    ) : DebugVarSite
      raw = raw_params.try(&.["var"]?)
      return DebugVarSite.new unless raw
      unless raw.includes?("{{") || raw.includes?("{%")
        return DebugVarSite.new(raw, nil)
      end
      rendered = params["var"]?
      return DebugVarSite.new unless rendered
      origin = templated_var_value_origin(raw, rendered, vars, host, task_source_file, task_source_line)
      origin ? DebugVarSite.new(rendered, origin) : DebugVarSite.new
    end

    # The Origin of the stored value a templated `var:` passed through.
    # Only a bare variable access can be placed: the value it resolved to
    # has to BE the text the argument rendered, and both possible sources
    # name their own defining position - a declared variable its
    # declaration, a loop variable the item's YAML scalar.
    private def self.templated_var_value_origin(raw : String, rendered : String, vars : Hash(String, JSON::Any), host : Host, task_source_file : String?, task_source_line : Int32) : String?
      match = raw.strip.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/)
      return nil unless match
      name = match[1]
      return nil unless (value = vars[name]?) && (text = value.as_s?) && text == rendered
      VarSubstitutor.published_var_origin(host.name, name) ||
        ResultDisplay.loop_item_scalar_origin(task_source_file, task_source_line, rendered)
    end

    # A controller-side action plugin standing in for a module real ansible
    # runs as a python payload still leaves the import deprecations that
    # payload's module_utils imports would produce - synchronize is the one
    # catalogued case (its module imports to_bytes/to_native even though this
    # engine never runs it, see ModuleUtilsDeprecations). They ride the
    # finished result's `deprecations` list and console marker exactly as
    # BasePlugin#finalize_result gives the natively run modules, ahead of
    # anything the action already recorded (the imports happen first), and
    # are skipped when no module would have run at all - a skipped task, a
    # pass-through, or an unrescued crash - which real's own result shapes
    # carry no deprecations for - or when the resolved release no longer
    # makes those imports (ModuleUtilsDeprecations' own release gate).
    private def self.attach_module_utils_import_deprecations(module_name : String, action_result : ActionResult, playbook_dir : String?) : Nil
      hash = action_result.final_result.try(&.as_h?)
      return unless hash
      collection_version = CollectionIndex.module_provider_version(module_name, playbook_dir)
      texts = ModuleUtilsDeprecations.text_import_deprecation_texts(module_name, collection_version)
      return if texts.empty?
      return if module_never_ran?(hash)

      prepend_deprecations(hash, ModuleUtilsDeprecations.text_import_deprecation_result_entries(module_name, collection_version))
      prepend_core_deprecation_texts(hash, texts)
    end

    # Whether real's own result shapes prove no module ran for this task, in
    # which case they carry no collected deprecations at all: a skipped task,
    # an unreachable host, a connection failure, or an uncaught module
    # exception (ansible's crash wrapper rebuilds that result without the
    # deprecations the module had collected - the same shape
    # ResultDisplay.module_crash_result? recognizes).
    private def self.module_never_ran?(hash : Hash(String, JSON::Any)) : Bool
      return true if hash["skipped"]?.try(&.as_bool?)
      return true if hash["unreachable"]?.try(&.as_bool?)
      return true if hash["_connection_failure"]?.try(&.as_bool?)
      # An action plugin that answers the task with its own failed dict
      # before it ever calls _execute_module (synchronize's src/dest guard)
      # never imports the module payload, so real prints only the action
      # plugin's own deprecations and registers none (live-verified vs
      # ansible-core 2.21.6 + ansible.posix 2.1.0, issue #1306).
      return true if hash["_ansible_module_never_ran"]?.try(&.as_bool?)
      hash["failed"]?.try(&.as_bool?) == true &&
        ModuleCrashWording.crash_msg?(hash["msg"]?.try(&.as_s?) || "")
    end

    # Puts *entries* ahead of the deprecations the result already lists (the
    # imports happen before the module body, so before anything it records
    # itself) while leaving an entry whose msg is already there alone - real
    # answers each deprecated name exactly once.
    private def self.prepend_deprecations(hash : Hash(String, JSON::Any), entries : Array(JSON::Any)) : Nil
      existing = hash["deprecations"]?.try(&.as_a?) || [] of JSON::Any
      fresh = entries.reject do |entry|
        entry_msg = entry["msg"]?.try(&.as_s?)
        existing.any? { |present| present["msg"]?.try(&.as_s?) == entry_msg }
      end
      return if fresh.empty?
      hash["deprecations"] = JSON::Any.new(fresh + existing.to_a)
    end

    # The console half of the same pair: the engine-internal marker
    # ResultDisplay prints before the task's status line, prepended and
    # deduped the same way.
    private def self.prepend_core_deprecation_texts(hash : Hash(String, JSON::Any), texts : Array(String)) : Nil
      existing = hash["_ansible_core_deprecations"]?.try(&.as_a?) || [] of JSON::Any
      fresh = texts.reject { |text| existing.any? { |present| present.as_s? == text } }
      return if fresh.empty?
      hash["_ansible_core_deprecations"] = JSON::Any.new(
        fresh.map { |text| JSON::Any.new(text) } + existing.to_a)
    end
  end
end
