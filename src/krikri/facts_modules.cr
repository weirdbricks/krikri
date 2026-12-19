require "json"
require "./ansible_config_definitions_data"
require "./playbook_parser"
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
