require "json"
require "base64"
require "./ansible_config_definitions_data"
require "./argspec_validator"
require "./async_jobs"
require "./invocation_injection"
require "./playbook_parser"
require "./plugin_manager"
require "./python_module_runner"

module Krikri
  # ansible-core's gather_facts ACTION - the implicit "Gathering Facts" task
  # and an explicit `gather_facts:` task alike - chooses the modules it runs
  # from the FACTS_MODULES configuration (plugins/action/gather_facts.py:
  # `C.config.get_config_value('FACTS_MODULES', variables=task_vars)`). The
  # `ansible_facts_modules` variable outranks ANSIBLE_FACTS_MODULES and the
  # baked `['smart']` default; `smart` is then replaced by the network OS's
  # fact module (when ansible_network_os names one) or by
  # `ansible.legacy.setup`, and every remaining name is dispatched as a
  # module. A name that resolves to no module fails the whole task with the
  # loader's "The module <name> was not found in configured module paths"
  # rather than silently falling back to setup (issue #2898).
  module FactsModules
    # ansible-core's C._ACTION_SETUP (constants.py's
    # `add_internal_fqcns(('setup',))`): the names whose module IS setup, so
    # the only ones that take setup's gather_subset/gather_timeout/filter/
    # fact_path arguments.
    SETUP_MODULES = {"setup", "ansible.builtin.setup", "ansible.legacy.setup"}

    # The FACTS_MODULES default (base.yml).
    DEFAULT_MODULES = ["smart"]

    # `smart` is a sentinel, not a module: _handle_smart pops it and appends
    # the network OS's fact module, or setup when no setup spelling is in
    # the list already.
    SMART = "smart"

    # The setup module _handle_smart appends - real's own spelling, not the
    # short name, so the not-found message and module dispatch use it too.
    SMART_SETUP_MODULE = "ansible.legacy.setup"

    def self.setup_module?(name : String) : Bool
      SETUP_MODULES.includes?(name)
    end

    # The modules real would run, plus the failure real raises instead:
    # {modules, nil} when every name resolves, {modules, message} when one
    # name names no module (or a `smart` with a network OS nothing maps).
    #
    # *task_args* is the gather_facts task's own arguments (only
    # `network_os` is read here); *role_path*/*playbook_dir* are the search
    # roots module resolution needs for a role-private or playbook-level
    # `library/` module, exactly like a normal task's name resolution.
    def self.resolve(
      task_args : Hash(String, String),
      vars : Hash(String, JSON::Any),
      role_path : String?,
      playbook_dir : String?,
    ) : {Array(String), String?}
      modules, smart_error = handle_smart(configured(vars), task_args, vars)
      return {modules, smart_error} if smart_error
      if missing = modules.find { |name| !resolvable?(name, role_path, playbook_dir) }
        return {modules, not_found_message(missing)}
      end
      {modules, nil}
    end

    # The per-module dispatch plan the gather_facts ACTION runs: one entry
    # per FACTS_MODULES name, mirroring real's plugins/action/gather_facts.py
    # (`_get_module_args` + the serial/async loops). A setup-family entry is
    # the fact gatherer itself (it keeps every gather argument); every other
    # entry gets the task args with the setup-specific ones popped - and the
    # "Not passing subset(...)"-style warnings the pops emit - plus the
    # payload its own plugin needs. Returns the wire JSON for the gather's
    # `_facts_modules` param, or the same not-found message #resolve raises.
    #
    # *task_args* is the strings-only param wire (the pops drop None values
    # exactly like real's `mod_args` filter); *native_args* is the same map
    # as native values (absent key = the arg is unset), because the pop
    # warnings render the popped VALUE through Python's str() - `min` bare,
    # `['min']` for a list - which the wire's marked strings cannot.
    # *check_mode*/*verbosity* ride only into a python-source entry's own
    # module args (the native plugins read them off their config).
    def self.dispatch_entries(
      task_args : Hash(String, String),
      native_args : Hash(String, JSON::Any),
      role_path : String?,
      playbook_dir : String?,
      check_mode : Bool = false,
      verbosity : Int32 = 0,
      vars : Hash(String, JSON::Any)? = nil,
    ) : {JSON::Any?, String?}
      modules, error = resolve(task_args, vars || {} of String => JSON::Any, role_path, playbook_dir)
      return {nil, error} if error
      entries = [] of JSON::Any
      modules.each do |name|
        entry = {} of String => JSON::Any
        entry["name"] = JSON::Any.new(name)
        if setup_module?(name)
          entry["kind"] = JSON::Any.new("setup")
          entries << JSON::Any.new(entry)
          next
        end
        entry["kind"] = JSON::Any.new("module")
        mod_args, warnings = pop_setup_args(name, task_args, native_args)
        entry["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) })
        plugin, resolved, py_params, target_error = dispatch_target(name, mod_args, role_path, playbook_dir, check_mode, verbosity, vars)
        return {nil, target_error} if target_error
        entry["plugin"] = JSON::Any.new(plugin)
        # The same controller-side argument-spec rejection a direct task
        # takes (executor_run_loop's ArgspecValidator gate): a module whose
        # spec rejects a popped-around argument - fact_path reaching
        # package_facts - fails this entry with the module's own wording,
        # "Unsupported parameters for (<entry>) module: ...". python-source
        # entries validate inside their own AnsibleModule at run time.
        if plugin != "py_module" && resolved &&
           (failure = ArgspecValidator.validate(name, resolved, mod_args, vars || {} of String => JSON::Any))
          entry["fail"] = JSON::Any.new(failure.msg)
        end
        py_params.try &.each { |key, value| mod_args[key] = value }
        entry["params"] = JSON.parse(mod_args.to_json)
        entries << JSON::Any.new(entry)
      end
      {JSON::Any.new(entries), nil}
    end

    # `_get_module_args`'s setup-specific pops for a non-setup fact module,
    # with the display warnings they emit (plugins/action/gather_facts.py):
    # gather_subset warns unless it is 'all'/['all']/None, gather_timeout
    # and filter warn whenever set, and fact_path is NOT popped at all (so
    # it reaches the module's own argument spec and fails there). The
    # warning text is Python's `%s`-format of the popped value - a string
    # bare, a container its repr. This engine has no network_cli/httpapi/
    # netconf connection (the one family where real keeps the args), so the
    # pops always apply here.
    def self.pop_setup_args(name : String, task_args : Hash(String, String), native_args : Hash(String, JSON::Any)) : {Hash(String, String), Array(String)}
      mod_args = Hash(String, String).new
      warnings = [] of String
      task_args.each do |key, value|
        next if key.starts_with?('_') || key == "parallel" || key == "ansible_python_interpreter"
        # The gather_facts action strips every task arg whose value is None
        # before the module's spec sees it.
        next if value == Krikri::NONE_SENTINEL
        next if native_args[key]?.try(&.raw.nil?)
        mod_args[key] = value
      end
      {"gather_subset" => "subset", "gather_timeout" => "timeout", "filter" => "filter"}.each do |key, label|
        native = native_args[key]?
        # The pops always drop the key; only the warning is conditional.
        mod_args.delete(key)
        next if native.nil? || native.raw.nil?
        # Only gather_subset has a silent value: 'all' and ['all'] mean
        # "no subset restriction", so stripping them is not worth a note.
        if key == "gather_subset"
          next if native.as_s? == "all"
          next if native.as_a?.try { |list| list.size == 1 && list[0]?.try(&.as_s?) == "all" }
        end
        warnings << "Not passing #{label}(#{AsyncJobs.python_str(native)}) to #{name}"
      end
      {mod_args, warnings}
    end

    # The plugin a non-setup fact module dispatches through, plus the extra
    # params that path needs. A name only a python source answers runs the
    # py_module plugin with the source embedded (the same payload shape the
    # task path builds in executor_run_loop's execute_python_module); a name
    # nothing can run reports the loader's not-found message as the error.
    def self.dispatch_target(
      name : String,
      mod_args : Hash(String, String),
      role_path : String?,
      playbook_dir : String?,
      check_mode : Bool,
      verbosity : Int32,
      vars : Hash(String, JSON::Any)?,
    ) : {String?, String?, Hash(String, String)?, String?}
      resolved = PlaybookParser.resolve_module_name(name, nil, playbook_dir)
      if resolved && resolved != "ansible.builtin.py_module"
        return {PluginManager.simple_plugin_name(resolved), resolved, nil, nil}
      end
      source_path = PythonModuleRunner.find_source(PythonModuleRunner.short_name(name), role_path, playbook_dir) ||
                    PythonModuleRunner.collection_source(name, nil, playbook_dir)
      return {nil, nil, nil, not_found_message(name)} unless source_path
      source = File.read(source_path)
      source = PythonModuleRunner.modularize(source)
      new_style = PythonModuleRunner.new_style?(source)
      module_name = PythonModuleRunner.short_name(name)
      py_params = Hash(String, String).new
      py_params["module_name"] = module_name
      py_params["module_source"] = Base64.strict_encode(source)
      py_params["new_style"] = new_style.to_s
      if new_style
        py_params["module_args"] = PythonModuleRunner.build_module_args(mod_args, check_mode, module_name, verbosity)
      else
        py_params["kv_argv"] = PythonModuleRunner.build_kv_argv(mod_args).to_json
      end
      py_params["_ansible_inject_invocation"] = InvocationInjection.enabled?(vars).to_s
      module_utils_files = PythonModuleRunner.collect_module_utils_files(role_path, playbook_dir)
      unless module_utils_files.empty?
        py_params["module_utils_files"] = module_utils_files
          .to_a.map { |rel, path| {rel, Base64.strict_encode(File.read(path))} }
          .to_h.to_json
      end
      collection_utils = PythonModuleRunner.resolve_collection_module_utils(source)
      if unresolved = collection_utils.missing
        detail = PythonModuleRunner.module_support_code_error("ansible.legacy.#{module_name}", unresolved)
        return {nil, nil, nil, detail}
      end
      unless collection_utils.files.empty?
        py_params["collection_module_utils_files"] = collection_utils.files
          .to_a.map { |rel, path| {rel, Base64.strict_encode(File.read(path))} }
          .to_h.to_json
      end
      {"py_module", nil, py_params, nil}
    rescue File::Error
      {nil, nil, nil, not_found_message(name)}
    end

    # The configured list as real's config manager resolves FACTS_MODULES:
    # the variable layer (cast through the option's list type, so a bare
    # string is comma-split with whitespace stripped and items unquoted),
    # then the environment layer, then the baked ['smart'] default.
    def self.configured(vars : Hash(String, JSON::Any)) : Array(String)
      if raw = vars["ansible_facts_modules"]?
        return list_value(raw)
      end
      if env = ENV["ANSIBLE_FACTS_MODULES"]?
        return list_string(env)
      end
      DEFAULT_MODULES.dup
    end

    # _handle_smart: pop one `smart`, then append the network OS's fact
    # module or setup. A `smart` naming an OS no CONNECTION_FACTS_MODULES
    # entry covers raises when it was the only module - real's
    # AnsibleActionFail.
    def self.handle_smart(
      modules : Array(String),
      task_args : Hash(String, String),
      vars : Hash(String, JSON::Any),
    ) : {Array(String), String?}
      index = modules.index(SMART) || return {modules, nil}
      modules = modules.dup
      modules.delete_at(index)
      network_os = network_os(task_args, vars)
      if network_os
        if target = network_facts_module(network_os)
          modules << target
        elsif modules.empty?
          return {modules, "No fact modules available and we could not find a fact module for your network OS (#{network_os}), try setting one via the `FACTS_MODULES` configuration."}
        end
        {modules, nil}
      else
        modules << SMART_SETUP_MODULE unless modules.any? { |name| setup_module?(name) }
        {modules, nil}
      end
    end

    def self.not_found_message(name : String) : String
      "The module #{name} was not found in configured module paths"
    end

    # Whether the name is something real's module loader would find: a
    # setup spelling, one of this engine's own plugins (or an external
    # plugin registration/alias/redirect it resolves), or a role-private /
    # playbook-adjacent `library/` source the Python runner executes.
    private def self.resolvable?(name : String, role_path : String?, playbook_dir : String?) : Bool
      return true if setup_module?(name)
      resolved = PlaybookParser.resolve_module_name(name, nil, playbook_dir)
      # py_module is krikri's own internal dispatch name, not a module
      # real's FACTS_MODULES can name (issue #3114) - it counts as found
      # only when a role-private library/ source shadows it, exactly the
      # parse-time rule for a task written with the name.
      return !PythonModuleRunner.find_source(name, role_path, playbook_dir).nil? if resolved == "ansible.builtin.py_module"
      return true unless resolved.nil?
      !PythonModuleRunner.find_source(name, role_path, playbook_dir).nil?
    end

    private def self.network_os(task_args : Hash(String, String), vars : Hash(String, JSON::Any)) : String?
      value = task_args["network_os"]? ||
              vars["ansible_network_os"]?.try(&.as_s?) ||
              vars["ansible_facts"]?.try(&.as_h?).try(&.["network_os"]?).try(&.as_s?)
      return nil if value.nil? || value.empty?
      value
    end

    private def self.network_facts_module(network_os : String) : String?
      table = AnsibleConfigDefinitions::TABLE["CONNECTION_FACTS_MODULES"]?
      table.try(&.["default"]?).try(&.as_h?).try(&.[network_os]?).try(&.as_s?)
    end

    private def self.list_value(raw : JSON::Any) : Array(String)
      case raw.raw
      when Array
        raw.as_a.compact_map(&.as_s?)
      when String
        list_string(raw.as_s)
      else
        [] of String
      end
    end

    # ensure_type's list branch for a string: split on ',' with each item
    # stripped and unquoted.
    private def self.list_string(text : String) : Array(String)
      text.split(',').map { |item| unquote(item.strip) }
    end

    private def self.unquote(value : String) : String
      return value if value.size < 2
      quoted = (value.starts_with?('\'') && value.ends_with?('\'')) ||
               (value.starts_with?('"') && value.ends_with?('"'))
      quoted ? value[1..-2] : value
    end
  end
end
