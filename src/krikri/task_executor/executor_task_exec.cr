require "./executor"
require "../needle_lookup"
require "../local_tmp"
require "../unsafe_values"
require "../surrogate_escape"
require "krikri-jinja/krikri_jinja"
require "../jinja_host_context"
require "../plugin_helpers/ansible_splitlines"
require "../plugin_helpers/script_remote_staging"
require "../plugin_helpers/script_command_line"
require "../plugin_helpers/interpreter_probe"
require "../plugin_helpers/python_pattern"
require "../argument_spec_validation"
require "../plugin_helpers/bool_conversion"
require "../py_dump"
require "../yaml_user_data"

module Krikri
  class TaskExecutor
    private def notify_hosts_if_changed(task : Task, hosts : Array(Host), changed_before : Hash(String, Int32)) : Nil
      notify_list = task.notify
      return if notify_list.nil? || notify_list.empty?

      hosts.each do |host|
        next unless @results[host.name]["changed"] > changed_before[host.name]
        notify_handlers(task, host, notify_list)
      end
    end

    # Hosts' vars_files results are cached per (host, hostvars generation),
    # since a path templated against facts re-resolves per generation.
    private def vars_files_cache_key(host : Host) : String
      "#{host.name}\u0000#{@hv_generation}"
    end

    # The one-time "skipping vars_files item" warnings already printed
    # (ansible's Display dedupes an identical warning message per run).
    @@vars_files_undefined_warnings = Set(String).new

    # A found vars_files entry the loader cannot read (a directory, EACCES):
    # the same whole-run refusal, rc 4, as an imported playbook it cannot
    # read (WholeRunLoadRefusal handles that class, so the run ends there).
    class VarsFilesUnreadableRefusal < ImportedPlaybookUnreadableError
    end

    # The failure classes a template raises out of the substitutor and its
    # engines (an unknown filter or test, a syntax error, a failing lookup,
    # an undecryptable vault value). Rescues that turn a failed template
    # into a fallback match these and re-raise everything else, so a
    # programming error is never mistaken for a template failure.
    def self.template_failure_class?(ex : Exception) : Bool
      ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError) ||
        ex.is_a?(VariableSubstitutor::UnknownTestError) ||
        ex.is_a?(VariableSubstitutor::TemplateSyntaxError) ||
        ex.is_a?(VariableSubstitutor::TemplateRecursionError) ||
        ex.is_a?(RenderExpressionError) ||
        ex.is_a?(FilterPluginError) ||
        ex.is_a?(TestPluginError) ||
        ex.is_a?(KrikriJinja::TemplateError) ||
        ex.is_a?(LookupPluginError) ||
        ex.is_a?(FirstFoundLookupError) ||
        ex.is_a?(PipeLookupError) ||
        ex.is_a?(PythonLookupRunner::LookupError) ||
        ex.is_a?(IpAddrCore::IpError) ||
        ex.is_a?(VarSubstitutor::UndecryptableVaultError)
    end

    # Loads and merges this host's vars_files into one hash (later files
    # win), for the vars-context builders (executor_vars_context.cr and its parts).
    # Cached per (host, hostvars generation) - see vars_files_cache_key.
    private def load_vars_files(host : Host, task : Task? = nil) : Hash(String, JSON::Any)
      # Keyed on the hostvars generation, not just the host: this runs
      # for "Gathering Facts" too, BEFORE any fact exists, and a path
      # templated against a fact (`vars-{{ ansible_os_family }}.yml`)
      # resolves to nothing at that point. Caching that empty result per
      # host would poison every later task.
      cache_key = vars_files_cache_key(host)
      if cached = @vars_files_cache[cache_key]?
        return cached
      end
      if @vars_files_in_progress.includes?(cache_key)
        return Hash(String, JSON::Any).new
      end
      @vars_files_in_progress.add(cache_key)
      begin
        merged = Hash(String, JSON::Any).new
        merged_origins = Hash(String, VarOrigin).new
        # Real's get_vars vars_files stage: role defaults (play roles, then
        # this task's role) < inventory host vars < facts < play vars, then
        # each found file's data overlays before the next entry is templated
        # (so earlier vars_files can template later ones). Registered vars,
        # set_fact, include_vars and rescue failure vars are NOT in scope
        # at this stage.
        base = Hash(String, JSON::Any).new(initial_capacity: 128)
        @all_role_defaults.each { |key, value| base[key] = value }
        @dyn_public_defaults.each { |key, value| base[key] = value }
        if task && (defaults = task.role_defaults)
          defaults.each { |key, value| base[key] = value }
        end
        base_context_a_for(host).each { |key, value| base[key] = value }

        @vars_files.each do |candidates|
          # temp_vars for one vars_files item: all_vars so far, overlaid by
          # extra vars and then magic vars (magic wins over -e in real).
          context = base.dup
          @extra_vars.each { |key, value| context[key] = value }
          overlay_vars_files_magic(context, host)
          # vars_files paths are play/task-arg-grade templating, not loop-
          # source resolution - Ansible's legacy-alias synthesis applies
          # here (see #synthesize_legacy_ssh_aliases).
          synthesize_legacy_ssh_aliases(context)
          substitutor = VarSubstitutor.new(vars: context, host_name: host.name)

          candidates.each do |raw|
            begin
              rendered = substitutor.substitute(raw, strict: true)
            rescue UndefinedVariableError
              # Ansible drops the WHOLE vars_files item on an undefined name -
              # its later candidates are never tried - and warns once
              # (vars/manager.py). Warned on every host's pass, printed once.
              line = "[WARNING]: skipping vars_files item due to an undefined variable"
              STDERR.puts line if @@vars_files_undefined_warnings.add?(line)
              break
            rescue ex
              # Any other template failure (an unknown filter, a bad test, a
              # syntax error) is ansible's whole-run refusal, not a missing file:
              # rc 1 with the error line, as real prints it.
              if TaskExecutor.template_failure_class?(ex)
                message = ex.message || ""
                message = "Syntax error in template: #{message}" if ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError)
                STDOUT.flush
                STDERR.print "[ERROR]: #{message}\n"
                STDERR.flush
                Process.exit(1)
              end
              raise ex
            end
            # ansible searches <play dir>/vars/<entry> before
            # <play dir>/<entry> (path_dwim_relative_stack, issue #2796) -
            # same candidate list the parse-time checks use, so the file
            # read here is the one real reads.
            path = PlaybookParser.vars_files_candidate_paths(rendered, @vars_files_dir).find { |candidate| File.exists?(candidate) }
            next unless path

            begin
              text = Vault.maybe_decrypt(File.read(path))
              UnsafeValues.mark_yaml_text(text, path)
              parsed = begin
                Krikri::YamlUserData.parse(text)
              rescue ex : YAML::ParseException
                raise YamlSyntaxError.new(path, text, ex)
              end
              if parsed.raw.nil?
                # An empty/null vars file is an empty mapping in ansible.
              elsif hash = parsed.as_h?
                hash.each do |key, value|
                  key_str = key.to_s
                  # Inline `!vault` values (ansible-vault encrypt_string)
                  # arrive here as plain vault-blob strings, exactly like in
                  # group_vars/host_vars - decrypt them at load time so a
                  # vars_files entry behaves like the same value in any
                  # other vars source.
                  loaded = Vault.maybe_decrypt_json(JSON.parse(value.to_json))
                  merged[key_str] = loaded
                  # Earlier files overlay later entries' templating context.
                  base[key_str] = loaded
                  # The later file's value wins, so its origin travels with
                  # it (mirroring the value merge).
                  VarOrigin.vars_file_origins(path, [key_str]).each { |k, origin| merged_origins[k] = origin }
                end
                # A path templated against host facts is only resolvable per
                # host at runtime, so the reserved-name warning cannot have
                # happened at play-parse time (literal paths already warned
                # there, and the per file+key dedup set makes this second
                # call a no-op for them).
                PlaybookParser.warn_reserved_toplevel_vars(path, hash.keys.map(&.to_s))
              elsif items = parsed.as_a?
                # ansible accepts a list of mappings, merged in order; a
                # non-mapping item refuses the run the way the parse-time
                # check does (issue #3444).
                PlaybookParser.check_vars_file_node(path, parsed, text)
                items.each do |item|
                  next if item.raw.nil?
                  item.as_h.each do |key, value|
                    key_str = key.to_s
                    loaded = Vault.maybe_decrypt_json(JSON.parse(value.to_json))
                    merged[key_str] = loaded
                    base[key_str] = loaded
                    VarOrigin.vars_file_origins(path, [key_str]).each { |k, origin| merged_origins[k] = origin }
                  end
                  PlaybookParser.warn_reserved_toplevel_vars(path, item.as_h.keys.map(&.to_s))
                end
              else
                PlaybookParser.check_vars_file_node(path, parsed, text)
              end
            rescue ex : Vault::Error
              # Only a path resolved late (templated against host facts)
              # can still hit this: a decryption failure is ansible's
              # whole-run refusal, not a tolerated missing/invalid file
              # (issue #1462).
              raise VarsFilesVaultError.new(path, Vault.decrypt_failure_message(ex), deferred: true)
            rescue ex : IO::Error
              # A found entry that cannot be read (a directory, EACCES) is the
              # loader's refusal, not a skip: real raises it at the same point
              # (a MISSING file is still tolerated - it never reaches here).
              raise VarsFilesUnreadableRefusal.new(path, ex)
            end
            break
          end
        end

        @vars_files_cache[cache_key] = merged
        @vars_files_origins_cache[cache_key] = merged_origins
        # Only a host's CURRENT generation entry is ever looked up (the key
        # embeds the generation, which only ever increases), so the host's
        # previous entry is unreachable garbage. Every register:/fact write
        # bumps the generation - without this eviction the cache grows one
        # full vars_files set per bump for the whole run. The previous key
        # is tracked per host, so eviction stays O(1) instead of sweeping
        # every cache key on every load. Other hosts' latest entries are
        # kept; they still serve if their own generation hasn't moved.
        if previous_key = @vars_files_cache_keys[host.name]?
          @vars_files_cache.delete(previous_key)
          @vars_files_origins_cache.delete(previous_key)
        end
        @vars_files_cache_keys[host.name] = cache_key
        merged
      ensure
        @vars_files_in_progress.delete(cache_key)
      end
    end

    # The magic-variable subset real's get_vars exposes while templating
    # vars_files entries: identity vars stay at host-vars tier (fill only),
    # while the true magic keys overwrite extra vars and earlier files.
    # No registered/set_fact/include_vars/failure values are present.
    private def overlay_vars_files_magic(context : Hash(String, JSON::Any), host : Host) : Nil
      context["inventory_hostname"] ||= JSON::Any.new(host.name)
      context["inventory_hostname_short"] ||= JSON::Any.new(host.name.split('.').first)
      if inv = @inventory
        context["group_names"] ||= JSON::Any.new(inv.groups_for(host.name).map { |name| JSON::Any.new(name) })
      end
      context["ansible_host"] ||= JSON::Any.new(implicit_localhost?(host) ? "127.0.0.1" : host.name)
      unless context.has_key?("ansible_facts")
        context["ansible_facts"] = JSON::Any.new(facts_dict_for(host.name))
      end
      context["hostvars"] = JSON::Any.new(build_hostvars)
      context["groups"] = JSON::Any.new(build_groups)
      run_option_magic_vars.each { |key, value| context[key] = value }
      apply_path_magic_vars(context, host)
    end

    private def first_existing(roots : Array(String), candidate : String) : String?
      roots.each do |root|
        path = File.join(root, candidate)
        next unless File.exists?(path)
        return normalize_found_path(path)
      end
      nil
    end

    private def normalize_found_path(path : String) : String
      # Ansible runs a found path through normpath/unfrackpath, so the
      # surfaced path (a with_first_found: loop item, the loaded file's
      # name) is the collapsed one. A relative join is left alone -
      # normalising could flip leading ../ out of the root's meaning.
      path.starts_with?("/") ? Path.new(path).normalize.to_s : path
    end

    # include_vars' own resolution: Ansible's _find_needle('vars', src)
    # walks path_dwim_relative_stack, so each search-path base offers
    # <base>/vars/<src> before <base>/<src>. A play-level bare
    # `include_vars: Debian-vars.yml` therefore finds the playbook
    # directory's vars/Debian-vars.yml (live-verified vs ansible-core
    # 2.21.6, issue #1194); only the failure message's "Searched in:"
    # list knew about that join before.
    private def first_existing_include_vars(roots : Array(String), candidate : String) : String?
      # Ansible's candidate list never has <base>/vars/vars/<src>: the
      # dirname join is skipped when the source already starts with vars/,
      # and resolve_include_vars_path also omits the synthetic vars/ roots
      # for such a source, while a root that IS a vars/ dir (a role's own
      # vars/) must not get a second one glued on for other sources either.
      add_vars_dir = candidate.split('/')[0] != "vars"
      roots.each do |root|
        if add_vars_dir && File.basename(root) != "vars"
          path = File.join(root, "vars", candidate)
          return normalize_found_path(path) if File.exists?(path)
        end
        path = File.join(root, candidate)
        return normalize_found_path(path) if File.exists?(path)
      end
      nil
    end

    # Carries the LEAF path (spec option name excluded) of the provided
    # argument whose own template failed, so the reported Origin can name the
    # exact nested default holding the undefined name.
    class SpecArgValueTemplateError < Exception
      getter leaf : Array(String)

      def initialize(message : String, @leaf : Array(String))
        super(message)
      end
    end

    # True when templating the value could change anything - any leaf string
    # with template markers, at whatever depth.
    private def spec_arg_value_templated?(value : JSON::Any) : Bool
      case raw = value.raw
      when String then raw.includes?("{{") || raw.includes?("{%")
      when Hash   then raw.each_value.any? { |item| spec_arg_value_templated?(item) }
      when Array  then raw.any? { |item| spec_arg_value_templated?(item) }
      else             false
      end
    end

    # Real's ActionModule.get_args_from_task_vars hands the collected spec
    # options to the templar as ONE dict, so the templar RECURSES into nested
    # containers and renders every string leaf, not just the option's
    # top-level value (validate_argument_spec.py: `self._templar.template(
    # args)`). Templating only the top level let an option that is a dict
    # ship its nested templates through validation untouched, so a role
    # default naming an undefined variable one level down passed validation
    # here (issue #2202).
    private def render_spec_arg_value(substitutor : VarSubstitutor, value : JSON::Any, leaf : Array(String) = [] of String) : JSON::Any
      case raw = value.raw
      when String
        return value unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
        begin
          # A leaf of a container option lets a top-level fact read deprecate
          # at that leaf's own declaration, the way real attributes a read
          # inside a stored value (issue #2481).
          VarSubstitutor.with_preparing_leaf(raw) do
            rendered = substitutor.substitute(raw, strict: true)
            next VariableSubstitutor::Rerender.rendered_value(raw, rendered) if VariableSubstitutor::Rerender.zero_output_blank?(raw, rendered)
            Krikri.parse_json_or_python_literal(rendered)
          end
        rescue ex : UndefinedVariableError
          raise SpecArgValueTemplateError.new(ex.message || "", leaf)
        end
      when Hash
        rendered = Hash(String, JSON::Any).new
        raw.each { |key, item| rendered[key] = render_spec_arg_value(substitutor, item, leaf + [key]) }
        JSON::Any.new(rendered)
      when Array
        JSON::Any.new(raw.map_with_index { |item, index| render_spec_arg_value(substitutor, item, leaf + [index.to_s]) })
      else
        value
      end
    end

    # One role spec option's whole subtree rendered the way real templates
    # the synthesized validate_argument_spec task's args during
    # post_validate (issue #2510): a `default:` leaf
    # renders with the option's own `default:` value token registered as the
    # templating site so a fact read inside it deprecates at that
    # declaration (issue #1435), every other leaf like any nested stored
    # value.
    private def render_spec_option_tree(substitutor : VarSubstitutor, spec_file : String, spec_lines : Array(String), option_name : String, spec : JSON::Any) : JSON::Any
      spec_hash = spec.as_h?
      return render_spec_arg_value(substitutor, spec) unless spec_hash

      begin
        scan_spec_tree_refs(substitutor, spec)
      rescue ex : UndefinedVariableError
        raise SpecArgValueTemplateError.new(ex.message || "", [option_name])
      end

      rendered = Hash(String, JSON::Any).new
      spec_hash.each do |key, item|
        rendered[key] = if key == "default" && (raw_default = item.raw).is_a?(String) && spec_arg_value_templated?(item)
                          with_spec_default_origin(spec_file, spec_lines, option_name, raw_default) do
                            render_spec_arg_value(substitutor, item)
                          end
                        else
                          render_spec_arg_value(substitutor, item, [key])
                        end
      end
      JSON::Any.new(rendered)
    end

    # The strict ref scan real's finalization runs before rendering a leaf:
    # a reference that can only resolve to a dict miss fails the task even
    # though the plain substitute would render it leniently (lablabs.rke2's
    # `default: "{{ groups[rke2_servers_group_name] }}"`, whose failure real
    # reports as "object of type 'dict' has no attribute 'masters'").
    private def scan_spec_tree_refs(substitutor : VarSubstitutor, value : JSON::Any) : Nil
      case raw = value.raw
      when String then substitutor.scan_strict_expression_refs(raw) if raw.includes?("{{")
      when Hash   then raw.each_value { |item| scan_spec_tree_refs(substitutor, item) }
      when Array  then raw.each { |item| scan_spec_tree_refs(substitutor, item) }
      end
    end

    private def execute_validate_argument_spec(task : Task, host : Host) : Nil
      handled, vars_context, options, substitutor = validate_args_guard_phase(task, host)
      return if handled

      inline_source = task.validate_argument_spec_kw.c_inline? ? inline_spec_source(task) : nil
      spec_handled, options = validate_args_render_spec_phase(task, host, substitutor, options, vars_context, inline_source)
      return if spec_handled

      provided_handled, provided = validate_args_provided_phase(task, host, substitutor, vars_context, inline_source)
      return if provided_handled

      validate_args_finish_phase(task, host, substitutor, vars_context, options, provided)
    end

    # validate_argument_spec guards (when:, keyword post-validation,
    # missing-args and non-mapping-spec checks), moved verbatim out of
    # execute_validate_argument_spec (issue #3445). Returns
    # {handled, vars_context, options, substitutor}; handled=true means
    # the task already finished and the caller must return.
    private def validate_args_guard_phase(task : Task, host : Host)
      vars_context = build_vars_context(task, host)

      # Real ansible runs a validate_argument_spec task's `when:` like any
      # other task's. The auto-inserted "Validating arguments against arg
      # spec" task carries the role's/dependency's `when:` (apply_role_when
      # tags every role task with it), so a false condition skips it with
      # "skipping:" and a recap skipped= bump - and no validation happens at
      # all, so invalid arguments can't fail a validation that never ran.
      begin
        unless when_passes?(task, vars_context, host)
          # A when:-false task still sets its register: (to the skipped
          # shape, like every other task), so a
          # later `when: <reg> is not skipped` sees the var, not an
          # undefined-name error.
          register_skip_result(task, host)
          return {true, vars_context, {} of String => JSON::Any, VarSubstitutor.new(vars: vars_context, host_name: host.name)}
        end
      rescue ex : WhenEvaluationError
        swallow_when_error(task, host, ex)
        return {true, vars_context, {} of String => JSON::Any, VarSubstitutor.new(vars: vars_context, host_name: host.name)}
      end

      # validate_argument_spec: is an ordinary action in real, so its
      # become:/run_once:/check_mode:/diff: keywords are post-validated
      # right after the conditional (live-verified vs 2.21.6, issues
      # #1467 and #1505).
      if error = boolean_keyword_invalid_error(task, host, vars_context)
        finish_single_task(task, host, keyword_failure_json(error, task), vars_context: vars_context,
          delegate_target: delegate_display_target(task, host, vars_context))
        return {true, vars_context, {} of String => JSON::Any, VarSubstitutor.new(vars: vars_context, host_name: host.name)}
      end

      options = task.validate_argument_spec_kw.c_options || Hash(String, JSON::Any).new
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Real's action plugin raises for a task with no `argument_spec` arg at
      # all ('"argument_spec" arg is required in args: ...') before its type
      # checks; the message carries the FINALIZED task args, whose keys this
      # engine captured at parse time (keywords excluded).
      if missing_args = task.validate_argument_spec_kw.c_missing_args
        if rendered_args = render_validate_args_missing_args(task, host, substitutor, missing_args)
          validate_args_action_failure(task, host, rendered_args)
          return {true, vars_context, options, substitutor}
        end
        # The args' own templating failed first, in the finalization shape -
        # that failure already finished the task.
        return {true, vars_context, options, substitutor}
      end

      # Real's action plugin raises an AnsibleError for a non-mapping
      # argument_spec BEFORE any option validation runs (issue #764,
      # live-verified vs 2.21.6) - the collapsed one-segment [ERROR]
      # chain at the task's own Origin, fatal msg "Task failed: <msg>".
      # The parser captures the literal-value shapes' class name; the
      # string shapes are decided here.
      if inline_type = task.validate_argument_spec_kw.c_non_dict_type
        validate_args_spec_type_failure(task, host, inline_type)
        return {true, vars_context, options, substitutor}
      end

      {false, vars_context, options, substitutor}
    end

    # validate_argument_spec's spec rendering phase, moved verbatim out
    # of execute_validate_argument_spec (issue #3445). Returns {handled, options}.
    private def validate_args_render_spec_phase(task : Task, host : Host, substitutor : VarSubstitutor, options : Hash(String, JSON::Any), vars_context : Hash(String, JSON::Any), inline_source) : {Bool, Hash(String, JSON::Any)}
      rendered_options : Hash(String, JSON::Any)? = nil
      if raw_spec = task.validate_argument_spec_kw.c_raw_options
        # The real-world idiom
        # `"{{ (lookup('ansible.builtin.file', role_path ~
        # '/meta/argument_specs.yml') | from_yaml).argument_specs.main.options }}"`
        # rides the finalization templar as ONE string. A plain string
        # without template markers rides it UNCHANGED - it is never
        # re-parsed as JSON/YAML, so even a JSON-shaped one
        # (`'{"a": {...}}'`) stays a tagged str and fails the dict check
        # (live-verified vs 2.21.6).
        unless raw_spec.includes?("{{") || raw_spec.includes?("{%")
          validate_args_spec_type_failure(task, host, "ansible.module_utils._internal._datatag._AnsibleTaggedStr")
          return {true, options}
        end
        begin
          rendered = substitutor.substitute(raw_spec, strict: true)
        rescue ex : UndefinedVariableError
          validate_args_inline_finalization_value_failure(task, host, "argument_spec", ex.message || "", inline_source)
          return {true, options}
        end
        parsed = if rendered.empty?
                   VariableSubstitutor::Rerender.whole_span_structured(vars_context, raw_spec) ||
                     VariableSubstitutor::Rerender.rendered_value(raw_spec, rendered)
                 else
                   Krikri.parse_json_or_python_literal(rendered)
                 end
        if spec_hash = parsed.as_h?
          options = spec_hash
        else
          # The template resolved to a non-mapping value; the reported
          # class follows the RESOLVED type (a `{{ spec }}` resolving to
          # a string fails as _AnsibleTaggedStr, null as NoneType -
          # live-verified vs 2.21.6).
          validate_args_spec_type_failure(task, host, datatag_class_name(parsed))
          return {true, options}
        end
      elsif task.validate_argument_spec_kw.c_inline?
        # A literal `argument_spec:` dict: finalization renders it in place.
        failed_inline_spec_leaf : {String, String, Array(String)}? = nil
        inline_spec_resolutions = Hash(String, JSON::Any).new
        options.each do |option_name, spec|
          begin
            inline_spec_resolutions[option_name] = render_inline_spec_option_tree(substitutor, inline_source, option_name, spec)
          rescue ex : SpecArgValueTemplateError
            failed_inline_spec_leaf = {option_name, ex.message || "", ex.leaf}
            break
          end
        end
        if failure = failed_inline_spec_leaf
          validate_args_inline_finalization_dict_failure(task, host, "argument_spec", failure[1], failure[0], inline_source)
          return {true, options}
        end
        rendered_options = inline_spec_resolutions
      else
        # Same file resolution as the role loader (issue #603), shared
        # through RoleLoader.argument_spec_file so the origin lines name
        # the real spec file, whatever extension it ships. A play-level
        # validate_argspec: task carries the playbook meta path directly.
        spec_file = task.validate_argument_spec_kw.c_spec_file || task.role_path.try { |dir| RoleLoader.argument_spec_file(dir) }
        if spec_file.is_a?(String) && File.file?(spec_file)
          spec_lines = File.read_lines(spec_file)
          failed_role_spec_leaf : {String, String}? = nil
          role_spec_resolutions = Hash(String, JSON::Any).new
          options.each do |option_name, spec|
            begin
              role_spec_resolutions[option_name] = render_spec_option_tree(substitutor, spec_file, spec_lines, option_name, spec)
            rescue ex : SpecArgValueTemplateError
              failed_role_spec_leaf = {option_name, ex.message || ""}
              break
            end
          end
          if failure = failed_role_spec_leaf
            validate_args_spec_finalization_failure(task, host, failure[1], options, spec_file, spec_lines, failure[0])
            return {true, options}
          end
          rendered_options = role_spec_resolutions
        end
      end
      options = rendered_options if rendered_options

      {false, options}
    end

    # validate_argument_spec's provided_arguments phase, moved verbatim
    # out of execute_validate_argument_spec (issue #3445). Returns {handled, provided}.
    private def validate_args_provided_phase(task : Task, host : Host, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), inline_source) : {Bool, Hash(String, JSON::Any)?}
      provided = task.validate_argument_spec_kw.c_provided
      if provided_type = task.validate_argument_spec_kw.c_non_dict_provided_type
        validate_args_spec_type_failure(task, host, provided_type, "provided_arguments")
        return {true, provided}
      end
      # A Jinja-string provided_arguments is resolved during task-arg
      # finalization in real; the dict check then runs against the
      # RESOLVED value, so a template yielding a mapping validates
      # normally while one yielding anything else fails with that type's
      # class. The resolution keeps the value's own type rather than
      # re-parsing its TEXT: a variable holding the string '{"a": 1}'
      # stays a tagged str and fails (live-verified vs 2.21.6). An
      # undefined name fails in the finalization shape, like every other
      # task arg.
      if raw_provided = task.validate_argument_spec_kw.c_raw_provided
        unless raw_provided.includes?("{{") || raw_provided.includes?("{%")
          validate_args_spec_type_failure(task, host, "ansible.module_utils._internal._datatag._AnsibleTaggedStr", "provided_arguments")
          return {true, provided}
        end
        begin
          substitutor.substitute(raw_provided, strict: true)
          resolved = VariableSubstitutor::Rerender.if_templated(vars_context, JSON::Any.new(raw_provided)) || JSON::Any.new(raw_provided)
        rescue ex : UndefinedVariableError
          validate_args_inline_finalization_value_failure(task, host, "provided_arguments", ex.message || "", inline_source)
          return {true, provided}
        end
        if provided_hash = resolved.as_h?
          provided = Hash(String, JSON::Any).new
          provided_hash.each { |option_name, value| provided[option_name] = value }
        else
          validate_args_spec_type_failure(task, host, datatag_class_name(resolved), "provided_arguments")
          return {true, provided}
        end
      elsif provided && task.validate_argument_spec_kw.c_inline?
        # A literal `provided_arguments:` dict is finalized too - its
        # values are templated before the action plugin runs, so a failing
        # value fails the task in the finalization shape with the failing
        # argument key's Origin.
        failed_provided : {String, String}? = nil
        rendered_provided = Hash(String, JSON::Any).new
        provided.each do |provided_key, value|
          begin
            rendered_provided[provided_key] = render_spec_arg_value(substitutor, value)
          rescue ex : SpecArgValueTemplateError
            failed_provided = {provided_key, ex.message || ""}
            break
          end
        end
        if failure = failed_provided
          validate_args_inline_finalization_dict_failure(task, host, "provided_arguments", failure[1], failure[0], inline_source)
          return {true, provided}
        end
        provided = rendered_provided
      end

      {false, provided}
    end

    # validate_argument_spec's parameters build, in-plugin templating,
    # validation and result display/registration, moved verbatim out
    # of execute_validate_argument_spec (issue #3445).
    private def validate_args_finish_phase(task : Task, host : Host, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), options : Hash(String, JSON::Any), provided) : Nil
      parameters = validate_args_parameters_phase(task, host, substitutor, vars_context, options, provided)
      return unless parameters

      # conversion, choices, the recursive sub-spec walk, and the
      # unsupported-parameters message last - every error collected, in
      # that order (see Krikri::ArgumentSpecValidation).
      errors = begin
        ArgumentSpecValidation.validate(options, parameters)
      rescue ex : ArgumentSpecValidation::ActionFailure
        validate_args_action_failure(task, host, ex.message || "")
        return
      end

      # The action's own return value, in its insertion order: the success
      # path is {changed, msg, validate_args_context}, the failure path
      # adds {failed, msg, validate_args_context, argument_spec_data,
      # argument_errors} (the registered dict's key order is observable
      # through a loop item's repr / a later `keys()` read). The success
      # msg and context are present at -v and in the registered copy, but
      result = validate_args_result_phase(task, options, errors)

      # Real registers the action's own result on a user-written
      # validate_argument_spec task (changed / failed / msg /
      # validate_args_context on success, the full failure dict incl.
      # argument_errors + argument_spec_data on failure) - the
      # role-synthesized form never carries register:, so only the inline
      # form ever lands here (issue #1080).
      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end

      # Display/stats flow through the same pipeline as every other task
      # result so a failed validation shows Ansible's one-line
      # `fatal: [host]: FAILED! => {json}` dump (argument_errors included)
      # instead of the old multi-line `failed:`/`Message:` shape, and
      # ignore_errors: stats semantics (ok+ignored, not failed) stay
      # identical to the rest of the engine.
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: ignore_errors, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      book_failure_halt(host) if !errors.empty? && !ignore_errors
      # A register: on a user-written validate_argument_spec task still gets
      # set like any other task's - a later task's `when:` reads the var
      # a bare ok just produced (issue #1081). The passing
      # registered shape keeps the action's full result - the msg real
      # registers ("The arg spec validation passed") and validate_args_context
      # included, live-verified vs 2.21.6's registered debug-var shape - even
      # though the display-visible result above omits the msg (the callback
      # never surfaces it under the ok line). register_result backfills
      # changed/failed and the failing shape's exception placeholder.
      if register_name = task.register
        unless register_name.empty?
          registered = if errors.empty?
                         JSON::Any.new({
                           "changed"               => JSON::Any.new(false),
                           "failed"                => JSON::Any.new(false),
                           "msg"                   => JSON::Any.new("The arg spec validation passed"),
                           "validate_args_context" => JSON::Any.new(validate_args_context_hash(task)),
                         } of String => JSON::Any)
                       else
                         result
                       end
          register_result(host, register_name, registered)
        end
      end
    end

    # validate_args_finish_phase's parameters build and in-plugin templating,
    # moved verbatim out of it (issue #3445). Returns nil when a templating
    # failure was already reported.
    private def validate_args_parameters_phase(task : Task, host : Host, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), options : Hash(String, JSON::Any), provided) : Hash(String, JSON::Any)?
      # that task_vars defines; provided_arguments then overrides/extends
      # that dict (combine_vars). Every other var in the context is
      # invisible to the validator - it must not turn into an unsupported
      # parameter.
      parameters = Hash(String, JSON::Any).new
      options.each_key do |option_name|
        if value = vars_context[option_name]?
          parameters[option_name] = value
        end
      end
      if provided && !provided.empty?
        provided.each { |option_name, value| parameters[option_name] = value }
      end

      # The templar then renders that dict as ONE operation INSIDE the
      # plugin (ActionModule.get_args_from_task_vars:
      # `self._templar.template(args)`), before the spec's own
      # required/default checks ever run - a value whose own template fails
      # (the `undef(hint=...)` deliberately-failing default shape,
      # deekayen.cert_checker round 5460361) fails the task with the bare
      # template error wrapped "Task failed: <msg>", NOT the "Validation of
      # arguments failed:" spec-failure shape and NOT the "Finalization of
      # task args" wrapper (the failure happens post-finalization, inside
      # the action plugin).
      #
      # A fact read inside one of those values deprecates at the VALUE's own
      # declaration and the whole dict is ONE templating operation, keeping
      # only its FIRST such access (live-verified vs 2.21.6: systemli
      # .jitsi_meet's `jitsi_meet_nat_local_ip` prints its
      # INJECT_FACTS_AS_VARS block from this very task, Origin'd at
      # defaults/main.yml:148:26, and two spec options each reading a fact
      # print a single block, at the earlier declaration). The values come
      # straight out of the vars context, so nothing registered their Origin
      # the way the engine does for a variable it resolves itself.
      VarSubstitutor.with_arguments_dict_templating do
        options.each_key do |option_name|
          value = parameters[option_name]?
          next unless value
          # provided_arguments values were finalized above; the plugin's
          # templating dict is the task_vars-derived one.
          next if provided.try(&.has_key?(option_name))
          next unless spec_arg_value_templated?(value)
          begin
            parameters[option_name] = VarSubstitutor.with_value_declaration_origin(host.name, option_name, value) do
              render_spec_arg_value(substitutor, value)
            end
          rescue ex : SpecArgValueTemplateError
            # Ansible tags this value with its own YAML definition, so the
            # cause's Origin is THIS option's declaration site even when
            # several other variables fail with the same message (Rheinwerk
            # .update_postfix_config: every default naming the undefined
            # `SITE` fails alike, and the ambiguous scan finds none).
            value_origin = re_rendered_value_origin_block(task, host, option_name, ex.leaf)
            validate_args_templating_failure(task, host, ex.message || "", options, value_origin)
            return nil
          end
        end
      end
      parameters
    end

    # validate_args_finish_phase's action-result build, moved verbatim out of
    # it (issue #3445).
    private def validate_args_result_phase(task : Task, options : Hash(String, JSON::Any), errors : Array(String)) : JSON::Any
      validate_args_context = validate_args_context_hash(task)
      if errors.empty?
        JSON::Any.new({
          "changed"               => JSON::Any.new(false),
          "msg"                   => JSON::Any.new("The arg spec validation passed"),
          "validate_args_context" => JSON::Any.new(validate_args_context),
        } of String => JSON::Any)
      else
        message = "Validation of arguments failed:\n#{errors.join("\n")}"
        # Real prints the [ERROR] chain block before the fatal
        # line for this failure too - an <unknown>-Origin segment
        # for the role-synthesized task (the failure carries no
        # source location of its own), the task's own source
        # location for the inline form (live-captured 2.21.6).
        if task.validate_argument_spec_kw.c_inline?
          emit_validate_args_inline_failure_block(task, "Action failed: #{message}")
        else
          emit_validate_args_spec_failure_block(task, "Action failed: #{message}", options)
        end
        JSON::Any.new({
          "changed" => JSON::Any.new(false),
          "failed"  => JSON::Any.new(true),
          "msg"     => JSON::Any.new(message),
          # Real's failing action result carries the caller
          # context ({} for the inline form, the role context for
          # the synthesized one) and the spec it validated
          # against - both surface in the fatal JSON dump.
          "validate_args_context" => JSON::Any.new(validate_args_context),
          "argument_spec_data"    => JSON::Any.new(options),
          "argument_errors"       => JSON::Any.new(errors.map { |e| JSON::Any.new(e) }),
          # Internal: tells ResultDisplay the [ERROR] block was
          # already emitted above (stripped from the dump like
          # every _ansible_* key).
          "_ansible_validate_args_error_emitted" => JSON::Any.new(true),
        } of String => JSON::Any)
      end
    end

    # The failure shape for a validate-args var-value templating failure
    # (real's get_args_from_task_vars raises inside the action plugin, so
    # the task executor's own wrapper - not the plugin's own type-check
    # error path - builds the result): fatal msg "Task failed: <error>" with no
    # "Validation of arguments failed:" body and no argument_errors key
    # (deekayen.cert_checker's `cert_checker_email` default,
    # round 5460361, live-verified vs 2.21.6).
    private def validate_args_templating_failure(task : Task, host : Host, message : String, options : Hash(String, JSON::Any), value_origin : String? = nil) : Nil
      emit_validate_args_error_block(task, message, options, value_origin)
      result = JSON::Any.new({
        "changed"                              => JSON::Any.new(false),
        "failed"                               => JSON::Any.new(true),
        "msg"                                  => JSON::Any.new("Task failed: #{message}"),
        "_ansible_validate_args_error_emitted" => JSON::Any.new(true),
      } of String => JSON::Any)
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: ignore_errors, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      book_failure_halt(host) unless ignore_errors
      register_validate_args_result(task, host, result)
    end

    # Real's validate_argument_spec action plugin rejects a non-mapping
    # argument_spec (and, with the same shape, provided_arguments) with its
    # own AnsibleError before any option validation runs (issue #764,
    # live-verified vs 2.21.6): the collapsed one-segment [ERROR] chain at
    # the task's own Origin (the _ansible_action_level route in
    # ResultDisplay) and the "Task failed: " brief in the fatal msg - no
    # argument_errors/argument_spec_data keys, unlike the
    # spec-validation failure shape.
    private def validate_args_spec_type_failure(task : Task, host : Host, type_name : String, arg_name : String = "argument_spec") : Nil
      validate_args_action_failure(task, host, "Incorrect type for #{arg_name}, expected dict and got <class '#{type_name}'>")
    end

    # An AnsibleError the action plugin raises itself: a non-mapping
    # argument_spec/provided_arguments or a missing `argument_spec` arg.
    # The chain collapses to ONE segment carrying the message, Origin'd at
    # the task, and the fatal msg keeps the "Task failed: " brief with no
    # argument_errors/argument_spec_data keys (live-verified vs 2.21.6).
    private def validate_args_action_failure(task : Task, host : Host, message : String) : Nil
      if !task.validate_argument_spec_kw.c_inline? && task.source_file.nil?
        options = task.validate_argument_spec_kw.c_options || Hash(String, JSON::Any).new
        emit_validate_args_action_failure_block(task, message, options)
      end
      result = JSON::Any.new({
        "changed"               => JSON::Any.new(false),
        "failed"                => JSON::Any.new(true),
        "msg"                   => JSON::Any.new("Task failed: #{message}"),
        "_ansible_action_level" => JSON::Any.new(true),
        "_ansible_error_detail" => JSON::Any.new(message),
      } of String => JSON::Any)
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: ignore_errors, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      book_failure_halt(host) unless ignore_errors
      register_validate_args_result(task, host, result)
    end

    # The INLINE form's finalization source: the playbook that declares the
    # task, its lines, and the task's first line index (searches for the
    # spec's keys must not wander into an earlier task or play var).
    private def inline_spec_source(task : Task) : {String, Array(String), Int32}?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = File.read_lines(path)
      from = task.source_line > 0 ? task.source_line - 1 : 0
      {path, lines, from}
    end

    # Real's message for a task without `argument_spec`: the finalized task
    # args dict, Python-repr'd. Renders each captured value the way
    # finalization would; a value whose own template is undefined fails the
    # task in the finalization shape instead (and nil is returned).
    private def render_validate_args_missing_args(task : Task, host : Host, substitutor : VarSubstitutor,
                                                  missing_args : Hash(String, JSON::Any)) : String?
      source = inline_spec_source(task)
      rendered = Hash(String, JSON::Any).new
      # TaskArgsFinalizer rebuilds the args dict from ChainTemplar's SORTED
      # key set, so the repr is alphabetical whatever the YAML order was.
      missing_args.to_a.sort_by(&.[0]).each do |key, value|
        begin
          rendered[key] = render_spec_arg_value(substitutor, value)
        rescue ex : SpecArgValueTemplateError
          if value.as_h?
            validate_args_inline_finalization_dict_failure(task, host, key, ex.message || "", nil, source)
          else
            validate_args_inline_finalization_value_failure(task, host, key, ex.message || "", source)
          end
          return nil
        end
      end
      %("argument_spec" arg is required in args: #{ResultDisplay.python_repr(JSON::Any.new(rendered))})
    end

    # One inline (literal-dict) spec option's subtree rendered the way real's
    # task-arg finalization templates it, with `default:` leaves attributed
    # to the playbook's own value token when a fact read inside them warns.
    private def render_inline_spec_option_tree(substitutor : VarSubstitutor,
                                               source : {String, Array(String), Int32}?,
                                               option_name : String,
                                               spec : JSON::Any) : JSON::Any
      spec_hash = spec.as_h?
      return render_spec_arg_value(substitutor, spec) unless spec_hash

      begin
        scan_spec_tree_refs(substitutor, spec)
      rescue ex : UndefinedVariableError
        raise SpecArgValueTemplateError.new(ex.message || "", [option_name])
      end

      rendered = Hash(String, JSON::Any).new
      spec_hash.each do |key, item|
        rendered[key] = if key == "default" && (raw_default = item.raw).is_a?(String) && spec_arg_value_templated?(item)
                          if source
                            path, lines, from = source
                            with_spec_default_origin(path, lines, option_name, raw_default, from) do
                              render_spec_arg_value(substitutor, item)
                            end
                          else
                            render_spec_arg_value(substitutor, item)
                          end
                        else
                          render_spec_arg_value(substitutor, item, [key])
                        end
      end
      JSON::Any.new(rendered)
    end

    # Real's 4-stanza finalization chain for an undefined name INSIDE a dict
    # argument (`argument_spec:`/`provided_arguments:`): the task-level
    # segment, the finalization wrapper at the module key, the
    # "Error while resolving value for '<arg>'." stanza at the dict's first
    # key, and the undefined name at the failing value token.
    private def validate_args_inline_finalization_dict_failure(task : Task, host : Host, arg_name : String,
                                                               undef_message : String,
                                                               failed_key : String?,
                                                               source : {String, Array(String), Int32}?) : Nil
      message = "Finalization of task args for '#{finalization_module_name(task)}' failed: " \
                "Error while resolving value for '#{arg_name}': #{undef_message}"
      text = nil
      if source
        path, lines, _from = source
        if module_key = inline_module_key_position(lines, task)
          task_origin = inline_task_origin_position(lines, task, module_key)
          text = String.build do |io|
            io << "[ERROR]: Task failed: " << message << "\n"
            io << "\nTask failed.\n"
            io << origin_context_block(path, lines, task_origin[0] + 1, task_origin[1])
            io << "\n<<< caused by >>>\n\n"
            io << "Finalization of task args for '#{finalization_module_name(task)}' failed.\n"
            io << origin_context_block(path, lines, module_key[0] + 1, module_key[1])
            io << "\n<<< caused by >>>\n\n"
            io << "Error while resolving value for '#{arg_name}'.\n"
            if first_key = inline_container_first_key_position(lines, module_key[0], arg_name)
              io << origin_context_block(path, lines, first_key[0] + 1, first_key[1])
            end
            io << "\n<<< caused by >>>\n\n"
            io << undef_message << "\n"
            if pos = inline_leaf_value_position(lines, module_key[0], arg_name, failed_key)
              io << origin_context_block(path, lines, pos[0] + 1, pos[1])
            end
            io << "\n"
          end
        end
      end
      finish_validate_args_finalization_failure(task, host, message, text)
    end

    # The 3-stanza chain for a whole-value failure (`argument_spec:` itself
    # is a Jinja string): the task segment, the finalization wrapper, then
    # one stanza whose headline already carries the undefined message.
    private def validate_args_inline_finalization_value_failure(task : Task, host : Host, arg_name : String,
                                                                undef_message : String,
                                                                source : {String, Array(String), Int32}?) : Nil
      message = "Finalization of task args for '#{finalization_module_name(task)}' failed: " \
                "Error while resolving value for '#{arg_name}': #{undef_message}"
      text = nil
      if source
        path, lines, _from = source
        if module_key = inline_module_key_position(lines, task)
          task_origin = inline_task_origin_position(lines, task, module_key)
          text = String.build do |io|
            io << "[ERROR]: Task failed: " << message << "\n"
            io << "\nTask failed.\n"
            io << origin_context_block(path, lines, task_origin[0] + 1, task_origin[1])
            io << "\n<<< caused by >>>\n\n"
            io << "Finalization of task args for '#{finalization_module_name(task)}' failed.\n"
            io << origin_context_block(path, lines, module_key[0] + 1, module_key[1])
            io << "\n<<< caused by >>>\n\n"
            io << "Error while resolving value for '#{arg_name}': #{undef_message}\n"
            if pos = inline_arg_value_position(lines, module_key[0], arg_name)
              io << origin_context_block(path, lines, pos[0] + 1, pos[1])
            end
            io << "\n"
          end
        end
      end
      finish_validate_args_finalization_failure(task, host, message, text)
    end

    # Shared tail of the inline finalization failures: same result shape and
    # pipeline as the role form's (changed/failed/msg, halt, register).
    private def finish_validate_args_finalization_failure(task : Task, host : Host, message : String,
                                                          block_text : String?) : Nil
      if block_text
        if @@validate_args_error_blocks_seen.add?(block_text)
          puts block_text
        end
      end
      result = JSON::Any.new({
        "changed" => JSON::Any.new(false),
        "failed"  => JSON::Any.new(true),
        "msg"     => JSON::Any.new("Task failed: #{message}"),
      } of String => JSON::Any)
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: ignore_errors, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      book_failure_halt(host) unless ignore_errors
      register_validate_args_result(task, host, result)
    end

    # The inline task's module key line (the finalization chain's middle
    # stanza Origin), found through the FQCN's short name so either spelling
    # written in the playbook matches.
    private def inline_module_key_position(lines : Array(String), task : Task) : {Int32, Int32}?
      from = task.source_line > 0 ? task.source_line - 1 : 0
      locate_module_key_line(lines, from, "ansible.builtin.validate_argument_spec")
    end

    private def inline_task_origin_position(lines : Array(String), task : Task, module_key : {Int32, Int32}) : {Int32, Int32}
      locate_name_line(lines, task) || module_key
    end

    # The `key:` line under a task's module key (the argument itself).
    private def inline_key_line(lines : Array(String), from_idx : Int32, key : String) : Int32?
      needle = /\A#{Regex.escape(key)}[ \t]*:/
      ((from_idx + 1)...lines.size).each do |idx|
        break if idx > from_idx + 1 && next_task_marker?(lines, from_idx, lines[idx])
        return idx if needle.matches?(lines[idx].lstrip)
      end
      nil
    end

    # The first block key of the dict argument (the "Error while resolving
    # value for '<arg>'." stanza's Origin).
    private def inline_container_first_key_position(lines : Array(String), module_key_idx : Int32, arg_name : String) : {Int32, Int32}?
      arg_idx = inline_key_line(lines, module_key_idx, arg_name) || return nil
      arg_indent = inline_indent(lines[arg_idx])
      ((arg_idx + 1)...lines.size).each do |idx|
        content = lines[idx].lstrip
        next if content.empty? || content.starts_with?('#')
        break if inline_indent(lines[idx]) <= arg_indent
        next if content.starts_with?("- ")
        return {idx, lines[idx].size - content.size + 1} if content.matches?(/\A[^ \t:#][^:]*[ \t]*:/)
      end
      nil
    end

    # The failing argument's key line inside the dict (bounds the
    # value-token search to that argument's own block).
    private def inline_failing_key_position(lines : Array(String), module_key_idx : Int32, arg_name : String, failed_key : String?) : Int32?
      return nil unless failed_key
      arg_idx = inline_key_line(lines, module_key_idx, arg_name) || return nil
      arg_indent = inline_indent(lines[arg_idx])
      needle = /\A#{Regex.escape(failed_key)}[ \t]*:/
      ((arg_idx + 1)...lines.size).each do |idx|
        content = lines[idx].lstrip
        next if content.empty?
        break if inline_indent(lines[idx]) <= arg_indent
        return idx if needle.matches?(content)
      end
      nil
    end

    # The first template token in the failing argument's block - ansible's
    # Origin for the innermost cause (the opening quote when the value is
    # quoted, as `SourceContext` points at the YAML token).
    private def inline_leaf_value_position(lines : Array(String), module_key_idx : Int32, arg_name : String, failed_key : String?) : {Int32, Int32}?
      arg_idx = inline_key_line(lines, module_key_idx, arg_name) || return nil
      arg_indent = inline_indent(lines[arg_idx])
      key_idx = inline_failing_key_position(lines, module_key_idx, arg_name, failed_key) || (arg_idx + 1)
      return nil if key_idx >= lines.size
      key_indent = inline_indent(lines[key_idx])
      (key_idx...lines.size).each do |idx|
        line = lines[idx]
        content = line.lstrip
        next if content.empty?
        break if idx > key_idx && inline_indent(line) <= key_indent
        break if inline_indent(line) <= arg_indent
        if pos = template_token_position(line)
          return {idx, pos}
        end
      end
      nil
    end

    # The template token on the argument's own line (the whole-value form).
    private def inline_arg_value_position(lines : Array(String), module_key_idx : Int32, arg_name : String) : {Int32, Int32}?
      arg_idx = inline_key_line(lines, module_key_idx, arg_name) || return nil
      if pos = template_token_position(lines[arg_idx])
        return {arg_idx, pos}
      end
      ((arg_idx + 1)...lines.size).each do |idx|
        content = lines[idx].strip
        next if content.empty?
        break unless lines[idx].lstrip.starts_with?("- ") || inline_indent(lines[idx]) > inline_indent(lines[arg_idx])
        if pos = template_token_position(lines[idx])
          return {idx, pos}
        end
      end
      nil
    end

    # 1-based column of a `{{`/`{%` token, or of the opening quote right
    # before it (ansible Origins the YAML value token, not the braces).
    private def template_token_position(line : String) : Int32?
      pos = line.index("{{") || line.index("{%")
      return nil unless pos
      preceding = pos > 0 ? line[pos - 1] : nil
      preceding == '"' || preceding == '\'' ? pos : pos + 1
    end

    private def inline_indent(line : String) : Int32
      line.size - line.lstrip.size
    end

    # The Python class name real 2.21.6's datatag layer reports for a
    # RESOLVED value in "expected dict and got <class '...'>" (live-verified
    # vs 2.21.6 on the issue #764 matrix: strings/integers/lists ride the
    # tagged subclasses, bools stay plain and null is NoneType; floats
    # follow the same datatag rule).
    private def datatag_class_name(value : JSON::Any) : String
      case value.raw
      when Nil              then "NoneType"
      when Bool             then "bool"
      when Int64            then "ansible.module_utils._internal._datatag._AnsibleTaggedInt"
      when Float64          then "ansible.module_utils._internal._datatag._AnsibleTaggedFloat"
      when Array(JSON::Any) then "ansible.module_utils._internal._datatag._AnsibleTaggedList"
      else                       "ansible.module_utils._internal._datatag._AnsibleTaggedStr"
      end
    end

    # register: on a user-written validate_argument_spec task still lands
    # even on a failure path (see execute_validate_argument_spec's register
    # comment) - real registers the failed result, so later tasks can read
    # it under ignore_errors:.
    private def register_validate_args_result(task : Task, host : Host, result : JSON::Any) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?
      register_result(host, register_name, result)
    end

    # The failure for a REACHED `action:`/`local_action:` directive task
    # (string or mapping form) whose module name is definitively
    # unresolvable on the controller (Task#unresolvable_directive_module,
    # issues #666 and #2836). Ansible resolves a directive's module
    # lazily, per task, after its when: - so a reached task fails there
    # (rc=2) with the two-segment "Cannot resolve '...' to an action or
    # module." [ERROR] chain (task-level Origin at the task's name line,
    # cause's at the directive's module-name token - live-verified vs
    # 2.21.6), while a when:-false task is an ordinary
    # skip. The returned
    # result flows through the normal failure pipeline (display, stats,
    # halt) - the chain is emitted HERE so it precedes the fatal line,
    # deduped per exact text like Display._deduplicate; the result's
    # _ansible_unresolvable_module_emitted marker keeps the generic
    # failure display from printing a second, differently-shaped block.
    @@unresolvable_directive_blocks_seen = Set(String).new

    private def unresolvable_directive_module_failure(task : Task) : JSON::Any
      name = task.unresolvable_directive_name || task.action_name || task.module_name
      message = "Cannot resolve '#{name}' to an action or module."
      emit_unresolvable_directive_error_block(task, message)
      JSON.parse({
        "changed"                              => false,
        "failed"                               => true,
        "msg"                                  => "Task failed: #{message}",
        "_ansible_unresolvable_module_emitted" => true,
      }.to_json)
    end

    # The failure a reached task-level (or handler-level) import_playbook
    # produces (issue #762): ansible-core's module loader RESOLVES the
    # action to the doc-only stub (lib/ansible/modules/import_playbook.py)
    # and the base action plugin's _execute_module dies on its shebang
    # check, raising a controller-side AnsibleError. The fatal msg carries
    # the "Task failed: " brief, the [ERROR] block collapses to one
    # segment carrying the bare message with the task's own Origin (the
    # _ansible_action_level + _ansible_error_detail pair the action-plugin
    # exception path uses), and the registered result keeps failed: true,
    # changed: false (live-verified vs 2.21.6). The module name in the
    # message is the AS-WRITTEN spelling.
    private def import_playbook_missing_interpreter_failure(task : Task) : JSON::Any
      name = task.unavailable_module || task.module_name
      detail = "module (#{name}) is missing interpreter line"
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{detail}",
        "_ansible_error_detail" => detail,
        "_ansible_action_level" => true,
      }.to_json)
    end

    # Ansible 2.21's Task._post_validate_args refuses a free-form STRING
    # argument for an action that does not take raw params
    # (`supports_raw_params`/RAW_PARAM_MODULES), raising with the module
    # key as its obj before the action plugin runs. An `import_playbook:`
    # written inside tasks: therefore dies on its args and never reaches
    # the doc-only stub module's shebang check: "Action
    # 'ansible.builtin.import_playbook' does not support raw params." with
    # the two-segment [ERROR] chain (task Origin, then a caused-by Origin
    # on the module key), task rc=2 (live-verified vs 2.21.6, issue
    # #2782). The mapping form (`import_playbook: {file: child.yml}`) has
    # no `_raw_params` and keeps the stub module's own failure.
    private def import_playbook_raw_params_failure?(task : Task) : Bool
      task.module_args_string_form? && task.params.has_key?("_raw_params")
    end

    @@import_playbook_raw_params_blocks_seen = Set(String).new

    # The action names ansible's RAW_PARAM_MODULES covers (builtin raw-param
    # modules, the FREEFORM command family including the Windows moved
    # names, and their ansible.builtin/ansible.legacy FQCN spellings), plus
    # action plugins captured in the collection runtime tables that declare
    # supports_raw_params = True.
    RAW_PARAM_SUPPORTED_ACTIONS = begin
      names = Set(String).new
      %w[
        include_vars include_tasks include_role import_tasks import_role
        add_host group_by set_fact meta
        command raw script shell win_command win_shell
      ].each do |name|
        names << name
        names << "ansible.builtin.#{name}"
        names << "ansible.legacy.#{name}"
      end
      names << "ansible.windows.win_command"
      names << "ansible.windows.win_shell"
      names << "ngine_io.cloudstack.api_request"
      names
    end

    private def raw_params_supported_action?(action : String) : Bool
      RAW_PARAM_SUPPORTED_ACTIONS.includes?(action)
    end

    # Ansible's is_possibly_all_template: a value that starts and ends with
    # Jinja delimiters is finalized later and not refused as raw params.
    private def raw_params_all_template?(raw : String) : Bool
      stripped = raw.strip
      {"{{", "{%", "{#"}.any? { |open| stripped.starts_with?(open) } &&
        {"}}", "%}", "#}"}.any? { |close| stripped.ends_with?(close) }
    end

    private def raw_params_refusal_result(task : Task, params : Hash(String, String)) : JSON::Any?
      raw = params["_raw_params"]?
      return nil if raw.nil? || raw.empty?
      return nil if raw_params_all_template?(raw)
      # Task._post_validate_args runs on the UNTEMPLATED args, so a
      # template-delimited free-form value is finalized later instead of
      # being refused as raw params even after substitution resolves it.
      if original = task.params["_raw_params"]?
        return nil if raw_params_all_template?(original)
      end
      action = task.module_name
      return nil if raw_params_supported_action?(action)
      raw_params_raised_failure(task, "Action '#{action}' does not support raw params.")
    end

    private def import_playbook_raw_params_failure(task : Task) : JSON::Any
      raw_params_raised_failure(task, "Action 'ansible.builtin.import_playbook' does not support raw params.")
    end

    # The shared refusal result: emit the two-segment block (task Origin,
    # caused-by Origin on the module key) when the task's source position is
    # locatable, otherwise fall back to the collapsed action-level shape.
    # The raise happens before changed_when:/failed_when:, so the result is
    # marked as a raised action exception.
    private def raw_params_raised_failure(task : Task, detail : String) : JSON::Any
      unless emit_import_playbook_raw_params_block(task, detail)
        result = JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => "Task failed: #{detail}",
          "_ansible_error_detail" => detail,
          "_ansible_action_level" => true,
        }.to_json)
        return Krikri.mark_raised_action_exception(result)
      end
      result = JSON.parse({
        "changed"                                     => false,
        "failed"                                      => true,
        "msg"                                         => "Task failed: #{detail}",
        "_ansible_import_playbook_raw_params_emitted" => true,
      }.to_json)
      Krikri.mark_raised_action_exception(result)
    end

    private def emit_import_playbook_raw_params_block(task : Task, detail : String) : Bool
      if spelling = task.adhoc_module_spelling
        return false if ResultDisplay.adhoc_oneline? || Krikri::Oneline.enabled?
        text = String.build do |io|
          io << "[ERROR]: Task failed: " << detail << "\n"
          io << "\nTask failed.\n"
          io << ResultDisplay.description_origin_context("<adhoc #{ResultDisplay.python_repr_string(spelling)} task>", task.adhoc_task_repr) << "\n"
          io << "\n<<< caused by >>>\n\n"
          io << detail << "\n"
          io << ResultDisplay.description_origin_context("<CLI option '-m'>", spelling) << "\n"
          io << "\n"
        end
        return false unless @@import_playbook_raw_params_blocks_seen.add?(text)
        puts text
        return true
      end
      return false unless (task_pos = task_origin_position(task))
      path = task_pos[:path]
      lines = task_pos[:lines]
      name_idx = task_pos[:idx]
      name_col = task_pos[:col]
      position = module_key_position(lines, task)
      return false unless position
      cause_idx, cause_col = position

      text = String.build do |io|
        io << "[ERROR]: Task failed: " << detail << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << detail << "\n"
        io << origin_context_block(path, lines, cause_idx + 1, cause_col)
        io << "\n"
      end
      return false unless @@import_playbook_raw_params_blocks_seen.add?(text)
      puts text
      true
    end

    private def emit_unresolvable_directive_error_block(task : Task, message : String) : Nil
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)

      lines = File.read_lines(path)
      if located = locate_name_line(lines, task)
        name_idx, name_col = located
      else
        # A nameless task's origin is the module key line itself - the
        # same fallback emit_when_error_chain uses.
        return unless task.source_line > 0 && task.source_line <= lines.size
        name_idx = task.source_line - 1
        name_col = task.source_col > 0 ? task.source_col : (lines[name_idx].size - lines[name_idx].lstrip.size + 1)
      end

      text = String.build do |io|
        io << "[ERROR]: Task failed: " << message << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << message << "\n"
        if origin = task.unresolvable_directive_origin
          origin_path, origin_line, origin_col = origin
          if File.file?(origin_path)
            io << origin_context_block(origin_path, File.read_lines(origin_path), origin_line, origin_col)
          end
        end
        io << "\n"
      end
      return unless @@unresolvable_directive_blocks_seen.add?(text)
      puts text
    end

    # The [ERROR] block real 2.21.6 prints before the fatal line for
    # that same validate-args templating crash: the headline, a
    # "Task failed." segment whose Origin is <unknown> for the ROLE form
    # (the exception carries no tagged origin of its own, so the segment
    # body is the task's python-repr'd args run through
    # textwrap.shorten's 120-char event truncation) - or the task's own
    # source Origin, with no repr body, for the INLINE form - and the
    # bare template error with the DEFINING var layer's own Origin as
    # the cause (live-captured vs 2.21.6).
    # VALUE_ORIGIN is the block for the spec option whose value was being
    # templated, when the caller knows it: real tags that value with the
    # position it was defined at, so its own declaration is the answer even
    # when several variables fail with the same message. Without it the
    # cause falls back to the unique failing-definition scan.
    # Deduped by full text like every other block (Display._deduplicate).
    @@validate_args_error_blocks_seen = Set(String).new

    private def emit_validate_args_error_block(task : Task, message : String, options : Hash(String, JSON::Any), value_origin : String? = nil) : Nil
      inline_origin = task.validate_argument_spec_kw.c_inline? ? validate_args_task_origin_block(task) : nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << message << "\n"
        io << "\nTask failed.\n"
        if origin_block = inline_origin
          io << origin_block
        else
          io << "Origin: <unknown>\n"
          io << "\n" << Krikri::ResultDisplay.shorten_event_source(validate_args_action_repr(task, options)) << "\n"
        end
        io << "\n<<< caused by >>>\n\n"
        io << message << "\n"
        if value_origin
          io << value_origin << "\n"
        elsif origin = value_failure_var_origin(task, message)
          io << origin_context_block(origin.path, File.read_lines(origin.path), origin.line, origin.column)
        end
        io << "\n"
      end
      return unless @@validate_args_error_blocks_seen.add?(text)
      puts text
    end

    # The failure path for the ROLE form's argument_spec itself failing to
    # template while finalizing the synthesized task's own args (issue
    # #270, kliwniloc.borgbackup): same result hash / display / stats /
    # halt treatment as validate_args_templating_failure, with the
    # finalization wrapper's own message and [ERROR] block.
    private def validate_args_spec_finalization_failure(task : Task, host : Host, undef_message : String, options : Hash(String, JSON::Any), spec_file : String, spec_lines : Array(String), failed_option : String) : Nil
      message = "Finalization of task args for '#{finalization_module_name(task)}' failed: Error while resolving value for 'argument_spec': #{undef_message}"
      emit_validate_args_spec_finalization_block(task, undef_message, options, spec_file, spec_lines, failed_option)
      result = JSON::Any.new({
        "changed" => JSON::Any.new(false),
        "failed"  => JSON::Any.new(true),
        "msg"     => JSON::Any.new("Task failed: #{message}"),
      } of String => JSON::Any)
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: ignore_errors, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      book_failure_halt(host) unless ignore_errors
    end

    # The [ERROR] block real 2.21.6 prints before the fatal line when the
    # ROLE form's argument_spec itself fails to template during
    # finalization of the synthesized task's own args (issue #270,
    # kliwniloc.borgbackup: borg_server_host_url's `default: "{{ borg_
    # server_host }}"` with borg_server_host undefined): four chained
    # stanzas - the "Task failed." segment whose body is the action-call
    # repr and whose Origin is <unknown> (the exception carries no task
    # source of its own), a finalization-wrapper stanza whose body is the
    # bare action name (likewise Origin <unknown>), and two stanzas whose
    # Origins BOTH point into the spec file: the resolvable-argument
    # failure at the FIRST option's key line (not the failing option's -
    # same first-key anchoring as the finalization chain's block-style-
    # mapping case, live-captured on issue #265) and the undefined-
    # variable cause at the failing option's `default:` value token.
    # Deduped by full text like every other block (Display._deduplicate).
    private def emit_validate_args_spec_finalization_block(task : Task, undef_message : String, options : Hash(String, JSON::Any), spec_file : String, spec_lines : Array(String), failed_option : String) : Nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: Finalization of task args for '#{finalization_module_name(task)}' failed: Error while resolving value for 'argument_spec': " << undef_message << "\n"
        io << "\nTask failed.\n"
        io << "Origin: <unknown>\n"
        io << "\n" << Krikri::ResultDisplay.shorten_event_source(validate_args_action_repr(task, options)) << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << "Finalization of task args for '#{finalization_module_name(task)}' failed.\n"
        io << "Origin: <unknown>\n"
        io << "\n" << finalization_module_name(task) << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << "Error while resolving value for 'argument_spec'.\n"
        first_option = options.each_key.next
        if first_option.is_a?(String) && (pos = spec_option_key_position(spec_lines, first_option))
          io << origin_context_block(spec_file, spec_lines, pos[0] + 1, pos[1])
        end
        io << "\n<<< caused by >>>\n\n"
        io << undef_message << "\n"
        if pos = spec_option_default_value_position(spec_lines, failed_option)
          io << origin_context_block(spec_file, spec_lines, pos[0] + 1, pos[1])
        end
        io << "\n"
      end
      return unless @@validate_args_error_blocks_seen.add?(text)
      puts text
    end

    # Runs *block* (one spec option's default render) with the option's
    # `default:` value token registered as the templating site, so a fact
    # read inside it prints its INJECT_FACTS_AS_VARS deprecation Origin'd
    # at that value - ansible-core tags every stored YAML value with the
    # position it was defined at, and the argument_spec it templates here
    # is a stored value like any other (robertdebock.prosody's
    # `prosody_domain: default: "{{ ansible_fqdn }}"` warns at
    # argument_specs.yml's own `default:` quote, issue #1435). A default
    # whose position can't be located renders with no site and stays
    # silent, like every other unplaceable Origin.
    private def with_spec_default_origin(spec_file : String, spec_lines : Array(String), option_name : String, raw_default : String, from : Int32 = 0, &)
      return yield unless pos = spec_option_default_value_position(spec_lines, option_name, from)
      line_num = pos[0] + 1
      origin = ErrorBlock.origin_context(spec_file, line_num, pos[1])
      VarSubstitutor.set_current_task_param(spec_file, line_num, "default", raw_default, origin: origin)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # An option's key-line position in meta/argument_specs.yml (the
    # stanza-3 origin): the first BLOCK key line of that name - column at
    # the key's first character. Comment and flow-valued lines never
    # anchor an Origin, but a YAML node property (&anchor / !tag) after the
    # colon leaves the key's position intact (issue #3095).
    private def spec_option_key_position(lines : Array(String), option_name : String, from : Int32 = 0) : {Int32, Int32}?
      key_needle = /#{Regex.escape(option_name)}[ \t]*:/
      (from...lines.size).each do |idx|
        line = lines[idx]
        next if line.lstrip.starts_with?('#')
        m = key_needle.match(line)
        next unless m
        key_idx = m.begin(0)
        next unless key_idx == 0 || line[key_idx - 1].whitespace?
        remainder = line[m.end(0)..].strip
        next unless remainder.empty? || remainder.starts_with?('#') ||
                    remainder.starts_with?('&') || remainder.starts_with?('!')
        return {idx, line.size - line.lstrip.size + 1}
      end
      nil
    end

    # The failing option's `default:` value-token position (the stanza-4
    # origin): the first `default:` key under that option (deeper indent,
    # before the block ends at the option's own indent level), column at
    # the value token's first character, quote included. A default whose
    # template wraps to a later line (block scalar) gets no Origin rather
    # than a mislabeled one.
    private def spec_option_default_value_position(lines : Array(String), option_name : String, from : Int32 = 0) : {Int32, Int32}?
      return nil unless key_pos = spec_option_key_position(lines, option_name, from)
      key_idx = key_pos[0]
      key_indent = lines[key_idx].size - lines[key_idx].lstrip.size
      (key_idx + 1...lines.size).each do |idx|
        line = lines[idx]
        content = line.lstrip
        next if content.empty?
        break unless (line.size - content.size) > key_indent
        break if content.starts_with?("- ")
        next unless content.starts_with?("default:")
        value = line[(line.size - content.size + "default".size + 1)..]
        value_text = value.strip
        return nil unless value_text.includes?("{{")
        return {idx, line.size - content.size + "default:".size + (value.size - value.lstrip.size) + 1}
      end
      nil
    end

    # The python-repr'd action-call event text all validate-args [ERROR]
    # blocks embed as their Origin-less segment body: the action name plus
    # its args (spec, provided_arguments, validate_args_context). The
    # context is {} for the inline (user-written) form - real injects the
    # role context into the SYNTHESIZED task's args only.
    private def validate_args_action_repr(task : Task, options : Hash(String, JSON::Any)) : String
      argument_spec_value = non_dict_argument_spec_value(task) || JSON::Any.new(options)
      if task.validate_argument_spec_kw.c_play?
        return ResultDisplay.python_repr(JSON::Any.new({
          "name"   => JSON::Any.new(task.name),
          "action" => JSON::Any.new("ansible.builtin.validate_argument_spec"),
          "args"   => JSON::Any.new({
            "argument_spec"         => argument_spec_value,
            "validate_args_context" => JSON::Any.new(validate_args_context_hash(task)),
          } of String => JSON::Any),
        } of String => JSON::Any))
      end
      ResultDisplay.python_repr(JSON::Any.new({
        "action" => JSON::Any.new("ansible.builtin.validate_argument_spec"),
        "args"   => JSON::Any.new({
          "argument_spec"         => argument_spec_value,
          "provided_arguments"    => JSON::Any.new(task.validate_argument_spec_kw.c_provided || {} of String => JSON::Any),
          "validate_args_context" => JSON::Any.new(validate_args_context_hash(task)),
        } of String => JSON::Any),
      } of String => JSON::Any))
    end

    private def non_dict_argument_spec_value(task : Task) : JSON::Any?
      return nil unless task.validate_argument_spec_kw.c_non_dict_type
      raw = task.validate_argument_spec_kw.c_raw_options || return nil
      JSON.parse(raw)
    rescue JSON::ParseException
      nil
    end

    # The validate_args_context the failing result (and repr) carries:
    # the play or role machinery's context for the synthesized task, {} for
    # the inline form (real's action reads it from the task args, which
    # only the play iterator or role invocation populates).
    private def validate_args_context_hash(task : Task) : Hash(String, JSON::Any)
      if context = task.validate_argument_spec_kw.c_context
        context
      elsif task.validate_argument_spec_kw.c_inline?
        {} of String => JSON::Any
      else
        {
          "type"               => JSON::Any.new("role"),
          "name"               => JSON::Any.new(task.role_name || ""),
          "argument_spec_name" => JSON::Any.new("main"),
          "path"               => JSON::Any.new(task.role_path || ""),
        } of String => JSON::Any
      end
    end

    # The [ERROR] block real 2.21.6 prints before the fatal line when the
    # SPEC VALIDATION itself fails (not the templating crash above): a
    # single-level AnsibleActionFail with no cause chain, so the block is
    # just the headline, the <unknown>-Origin segment and the shortened
    # python-repr of the action call - no "Task failed." segment and no
    # "caused by" stanza (live-captured vs 2.21.6, issue #103 role repro).
    private def emit_validate_args_spec_failure_block(task : Task, message : String, options : Hash(String, JSON::Any)) : Nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << message << "\n"
        io << "Origin: <unknown>\n"
        io << "\n" << Krikri::ResultDisplay.shorten_event_source(validate_args_action_repr(task, options)) << "\n"
        io << "\n"
      end
      return unless @@validate_args_error_blocks_seen.add?(text)
      puts text
    end

    private def emit_validate_args_action_failure_block(task : Task, message : String, options : Hash(String, JSON::Any)) : Nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << message << "\n"
        io << "Origin: <unknown>\n"
        io << "\n" << Krikri::ResultDisplay.shorten_event_source(validate_args_action_repr(task, options)) << "\n"
        io << "\n"
      end
      return unless @@validate_args_error_blocks_seen.add?(text)
      puts text
    end

    # Same failure for the INLINE (user-written) task: real's segment
    # carries the task's own source location as the Origin (the name key's
    # position, like every other task-level error), with no repr body
    # (live-captured vs 2.21.6, issue #103 inline repro).
    private def emit_validate_args_inline_failure_block(task : Task, message : String) : Nil
      origin_block = validate_args_task_origin_block(task) || return
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << message << "\n"
        io << origin_block
        io << "\n"
      end
      return unless @@validate_args_error_blocks_seen.add?(text)
      puts text
    end

    # The task's own source-location context block (the name key's
    # position, like every other task-level error), or nil when the file
    # or position is unavailable. A nameless task's origin is the module
    # key line itself - the same fallback emit_when_error_chain uses.
    private def validate_args_task_origin_block(task : Task) : String?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = File.read_lines(path)
      if located = locate_name_line(lines, task)
        name_idx, name_col = located
      else
        return nil unless task.source_line > 0 && task.source_line <= lines.size
        name_idx = task.source_line - 1
        name_col = task.source_col > 0 ? task.source_col : (lines[name_idx].size - lines[name_idx].lstrip.size + 1)
      end
      origin_context_block(path, lines, name_idx + 1, name_col)
    end

    # Delegates to ResultDisplay.python_repr - the one shared Python repr()
    # (issue #3443): delegating here instead of a local copy is what gives
    # this path PyDump.py_float_str floats (1e-05, not Crystal's 1.0e-5),
    # bare bigint digits and key_marker bare-scalar keys, all live-verified
    # vs ansible-core 2.21.6 (see the 3443 corpus case).
    private def python_repr(value : JSON::Any) : String
      ResultDisplay.python_repr(value)
    end

    # Python's own str() of a resolved value, for the lookup-plugin and
    # loop type error wordings ("got 'False' of type <class 'bool'>)",
    # live-verified matrix vs 2.21.6). Python's str() of a container is
    # its repr(), so a list/dict renders single-quoted with ", " separators
    # - ansible's dict lookup interpolates one into its type refusal
    # ("got '['one', 'two']' of type ...", live-verified vs 2.21.6).
    private def python_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then Krikri::PyDump.py_float_str(raw)
      when String  then Krikri.bigint_digits(raw) || raw
      else              python_repr(value)
      end
    end

    # A fresh ExpressionEvaluator over *vars_context* (used by the loop
    # resolvers in executor_loops.cr; with_fileglob resolution itself is
    # resolve_fileglob, also there).
    private def expression_evaluator_for(vars_context : Hash(String, JSON::Any)) : VariableSubstitutor::ExpressionEvaluator
      VariableSubstitutor::ExpressionEvaluator.new(vars_context)
    end

    # Python's own type name for a resolved loop-source value, matching
    # Ansible's own error wording exactly ("not 'NoneType'", "not
    # 'str'"). 'int'/'float'/'bool'/'dict' follow the same CPython
    # type()/__name__ convention.
    private def python_type_name(value : JSON::Any) : String
      case value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when Hash    then "dict"
      when Array   then "list"
      else              "str"
      end
    end

    # Parse *result* (the string output of evaluating a loop template) into a
    # list of JSON items. The evaluator stringifies, so an already-JSON
    # encoded list comes back as JSON text and is parsed back here; any other
    # emissions are treated as unresolvable (nil), matching a nil lookup.
    private def parse_list_result(result : String, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      return nil if result.empty?
      text = result.strip
      parsed = begin
        JSON.parse(text)
      rescue JSON::ParseException
        nil
      end
      unless parsed
        # The ExpressionEvaluator stringifies list values as a Python repr
        # (single-quoted strings, "['docker']"), which JSON.parse rejects -
        # so a filter chain like `x or []` over a list var fell through to
        # with_items' scalar-wrapping and iterated once with the WHOLE repr
        # text as item. Ansible converts a template-resolved string that
        # looks like a Python list literal back into a real list and
        # iterates its elements (live-verified vs 2.21.6: item=docker), so
        # recover the list the same way. Only attempted for bracket-shaped
        # text: a genuine string value starting with '[' that is not a
        # literal stays a scalar (the repair fails and the text is kept).
        parsed = Krikri.parse_json_or_python_literal(text) if text.starts_with?('[')
      end
      return nil unless parsed
      parsed.as_a?
    end

    # Registers a when:-false skipped result under the task's register:
    # name (see the false_condition/deprecations notes inside).
    private def register_skip_result(task : Task, host : Host, false_condition_override : String? = nil, deprecations : Array(JSON::Any) = [] of JSON::Any) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?

      # false_condition: the when: expression that evaluated False (the bare
      # literal `false` stays a bool, like YAML gives real).
      #
      # Key order is Ansible's own (task_executor.py builds
      # `dict(changed=False, skipped=True,
      # skip_reason='Conditional result was False') | result_context`,
      # the conditional's false_condition landing last): a later
      # `to_json` of a skipped register - or a loop over a registered
      # loop's `results` - renders it verbatim.
      # false_condition_override: the batched include_tasks path registers
      # each skipped host AFTER partition_by_when has already evaluated
      # every host's when: in sequence, so @last_false_condition holds the
      # LAST host's clause by then - the caller supplies each host's own
      # failing clause instead (issue #888's skip half).
      #
      # deprecations: the controller deprecations this task's own when:
      # raised - real files them on the skipped result too, so a register
      # sees them (live-verified vs 2.21.6, issue #1351). Only the
      # plain-task skip path supplies them; the batched include path would
      # have to attribute one fiber-wide evaluation sequence to individual
      # hosts.
      condition = false_condition_override || @last_false_condition
      false_condition = (condition == "false" || condition == "False") ? JSON::Any.new(false) : JSON::Any.new(condition || "")
      skipped_result = {
        "changed"         => JSON::Any.new(false),
        "skipped"         => JSON::Any.new(true),
        "skip_reason"     => JSON::Any.new("Conditional result was False"),
        "false_condition" => false_condition,
      } of String => JSON::Any
      skipped_result["deprecations"] = JSON::Any.new(deprecations) unless deprecations.empty?
      register_result(host, register_name, JSON::Any.new(skipped_result))
    end

    # Plans TaskBatcher groups for one flat task list on first sight and
    # memoizes them in @task_group (see executor.cr); lists already
    # planned are skipped, so replanning per visit costs nothing.
    private def ensure_grouped(tasks : Array(Task)) : Nil
      return unless @batching_enabled

      key = tasks.object_id
      return if @grouped_lists.includes?(key)
      @grouped_lists << key

      TaskBatcher.plan(tasks, ->certainly_aborts_on_notify?(Task)).each do |group|
        next if group.size < 2
        group.each { |member| @task_group[member] = group }
      end
    end

    # group_by: - like reboot:, has no uploaded plugin binary at all
    # (listed in AVAILABLE_PLUGINS purely so the task isn't dropped at
    # parse time as "Plugin not available"). Ansible implements it
    # as an action plugin that mutates the live inventory rather than
    # running anything on the target - mirrored here by mutating the
    # shared Inventory instance krikri-playbook.cr passes to every play's
    # TaskExecutor (the SAME object across the whole per-play loop, not
    # a copy - a later play's `hosts:` pattern lookup sees whatever
    # group membership an earlier play's group_by: task added).
    # `parents:` is accepted and linked via HostGroup#add_child below,
    # so the new group resolves transitively through hosts_in_group
    # exactly like static inventory nesting does.
    #
    # group_by:'s controller-side implementation: creates/updates the
    # inventory group named by the `key:` template and returns its
    # result JSON (a failed result, not a raise, when `key:` is absent).
    private def execute_group_by(params : Hash(String, String), host : Host) : JSON::Any
      key = params["key"]?
      unless key
        return group_by_missing_key_phase(params) || JSON.parse("{}")
      end
      inventory = group_by_inventory_phase
      return inventory if inventory.is_a?(JSON::Any)
      inventory = inventory.as(Inventory)
      literal_result, marked_parents = group_by_literal_crash_phase(params, key)
      return literal_result.as(JSON::Any) if literal_result
      group_by_empty_key_abort_phase(key)
      add_group_name, parent_names = group_by_link_names_phase(params, key, marked_parents)
      group_by_membership_phase(inventory, key, parent_names, host, add_group_name)
    end

    # group_by's missing-key failure, moved verbatim out of
    # execute_group_by (issue #3445).
    private def group_by_missing_key_phase(params : Hash(String, String)) : JSON::Any?
      key = params["key"]?
      if key.nil?
        # Real group_by.py returns a failed RESULT for a missing key (no
        # raise): the fatal dump's msg stays bare while the [ERROR] chain
        # wraps it as "Task failed: Action failed: <msg>" - the same
        # shape include_vars's own failed results render through (see
        # ResultDisplay's _ansible_action_level + _ansible_error_detail
        # handling).
        failure = {
          "changed"               => JSON::Any.new(false),
          "failed"                => JSON::Any.new(true),
          "msg"                   => JSON::Any.new("the 'key' param is required when using group_by"),
          "_ansible_action_level" => JSON::Any.new(true),
          "_ansible_error_detail" => JSON::Any.new("Action failed: the 'key' param is required when using group_by"),
        } of String => JSON::Any
        Krikri.mark_failed_key_order(JSON::Any.new(failure), FAILED_KEY_ORDER_DEFAULT)
        return JSON.parse(failure.to_json)
      end
      nil
    end

    # group_by's inventory availability check, moved verbatim out of
    # execute_group_by (issue #3445).
    private def group_by_inventory_phase : Inventory? | JSON::Any
      inventory = @inventory
      unless inventory
        return JSON.parse({"changed" => false, "failed" => true, "msg" => "group_by: no inventory available in this context"}.to_json)
      end
      inventory
    end

    # group_by's non-string literal crash checks, moved verbatim out
    # of execute_group_by (issue #3445). Returns {crash_result,
    # marked_parents}; crash_result is non-nil when the task fails.
    private def group_by_literal_crash_phase(params : Hash(String, String), key : String) : {JSON::Any?, Array(String)?}
      # Ansible's group_by action crashes on non-string YAML literal args
      # (the parser marks those; see NON_STRING_PARAM_PREFIX) while
      # building its result dict: key hits `group_name.replace(' ', '-')`
      # - "'<type>' object has no attribute 'replace'" - and parents, a
      # non-list/non-string, hits the
      # `[name.replace(' ', '-') for name in parent_groups]` comprehension
      # - "'<type>' object is not iterable". Falsy literals crash too
      # (args.get returns the value whenever the key is present), a None
      # key (`key:` with no value - the parser wires literal nulls as
      # NONE_SENTINEL - included); the key crash precedes the parents
      # crash (add_group is assigned first).
      if key == Krikri::NONE_SENTINEL
        return {literal_crash_result("'NoneType' object has no attribute 'replace'"), nil}
      end
      if native = Krikri.non_string_native_scalar(key)
        return {literal_attribute_crash_result(native, "replace"), nil}
      end
      marked_parents : Array(String)? = nil
      if parents_raw = params["parents"]?
        if parents_raw == Krikri::NONE_SENTINEL
          return {literal_crash_result("'NoneType' object is not iterable"), nil}
        end
        if items = Krikri.list_param_members(parents_raw)
          items.each do |item|
            unless item.as_s?
              return {literal_crash_result("'#{Krikri.python_value_type_name(item)}' object has no attribute 'replace'"), nil}
            end
          end
          marked_parents = items.map(&.as_s)
        elsif native = Krikri.non_string_scalar(parents_raw)
          # A marked LIST literal (a list with dict/nested-list members
          # rides NON_STRING_PARAM_PREFIX as one JSON array - issue #2882)
          # is iterated by real's comprehension like any other list: a
          # non-string member crashes it at `replace`, and string members
          # are group names. Only a marked non-list is the comprehension's
          # own "object is not iterable" crash.
          if items = native.as_a?
            items.each do |item|
              unless item.as_s?
                return {literal_crash_result("'#{Krikri.python_value_type_name(item)}' object has no attribute 'replace'"), nil}
              end
            end
            marked_parents = items.map(&.as_s)
          else
            return {literal_crash_result("'#{Krikri.python_value_type_name(native)}' object is not iterable"), nil}
          end
        end
        # A LIST parents arg whose MEMBERS aren't all strings crashes the
        # same comprehension at the first non-string member - see
        # list_member_attribute_crash. (The key-"" inventory abort comes
        # only after this: real builds the whole result dict before the
        # executor's add_group processing touches the inventory.)
        if bare = list_member_attribute_crash(parents_raw, "replace")
          return {literal_crash_result(bare), nil}
        end
      end
      {nil, marked_parents}
    end

    # group_by's empty-key whole-run abort, moved verbatim out of
    # execute_group_by (issue #3445).
    private def group_by_empty_key_abort_phase(key : String) : Nil
      # An empty-string key passes the action's checks and aborts the
      # whole run in the executor's add_group processing - Ansible's
      # inventory layer, rc 1, no recap, no further output (same stage
      # and shape as add_host's empty-name abort below).
      if key.empty?
        STDERR.puts "[ERROR]: Invalid empty/false group name provided:".colorize(:red)
        STDOUT.flush
        STDERR.flush
        Process.exit(1)
      end
    end

    # group_by's reported-name/link-name derivation, moved verbatim
    # out of execute_group_by (issue #3445).
    private def group_by_link_names_phase(params : Hash(String, String), key : String, marked_parents : Array(String)?) : {String, Array(String)}
      # Ansible's group_by.py: the key is ONE group name (never split on
      # commas) and parents defaults to ["all"]; its result is exactly
      # {changed, add_group, parent_groups}, with spaces dashed in those
      # two reported fields only. The name it hands the inventory is the
      # RAW key - Group()'s to_safe_group_name then keeps it verbatim
      # under its `never` default and merely warns - so a key
      # `web grp tier` creates a group literally named `web grp tier`
      # (`group_names`/`groups` report it that way) while the registered
      # result says `web-grp-tier` (live-verified vs 2.21.6).
      add_group_name = key.gsub(' ', '-')
      explicit_parents = marked_parents || params["parents"]?.try do |raw|
        if members = Krikri.list_param_members(raw)
          members.map { |item| item.as_s? || Krikri.python_str_scalar(item) }
        else
          raw.split(",").map(&.strip).reject(&.empty?)
        end
      end
      parent_names = (explicit_parents || ["all"]).map(&.gsub(' ', '-'))

      {add_group_name, parent_names}
    end

    # group_by's group/parent creation, linking and host membership,
    # moved verbatim out of execute_group_by (issue #3445).
    private def group_by_membership_phase(inventory : Inventory, key : String, parent_names : Array(String), host : Host, add_group_name : String) : JSON::Any
      changed = false
      group_name = key
      unless inventory.groups.has_key?(group_name)
        group_name = safe_group_name(group_name)
        inventory.get_or_create_group(group_name)
      end
      group = inventory.get_or_create_group(group_name)

      # Real's add_dynamic_group creates a missing parent group (a change
      # in its own right) before linking the child under it, so naming a
      # brand-new parent for a group the host already belongs to still
      # prints `changed:` (live-verified vs 2.21.6).
      parent_names.each do |parent_name|
        next if inventory.groups.has_key?(parent_name)
        inventory.get_or_create_group(safe_group_name(parent_name))
        changed = true
      end
      parent_names.each do |parent_name|
        parent = inventory.groups[parent_name]?
        next unless parent
        # add_child_group's own graph guards: a self-edge and any edge
        # that would close a cycle fail the task instead of being stored
        # (live-verified vs 2.21.6 with `key: all`, whose default
        # parents: [all] is a self-edge, and with a key whose parent is
        # already one of its children).
        if parent_name == group_name
          return Krikri.add_host_inventory_failure("can't add group to itself")
        end
        if group_reaches?(inventory, group_name, parent_name)
          return Krikri.add_host_inventory_failure(
            "Adding group '#{group_name}' as child to '#{parent_name}' creates a recursive dependency loop.")
        end
        # krikri's inventory resolves 'all' implicitly (get_hosts and
        # build_groups special-case it) and every inventory-sourced
        # group is an 'all' child in real, so that one edge already
        # holds - materializing it would report a change real does not
        # see, whether the parent came from the default or was written
        # out (`parents: [all]`, live-verified vs 2.21.6).
        next if parent_name == "all"
        new_link = !parent.children.includes?(group_name)
        parent.add_child(group_name)
        changed = true if new_link
      end

      # Transitive membership: a key naming a parent group the host only
      # reaches through one of its children is NOT a change in real
      # (group.get_hosts() already lists the host), and real's own
      # group.add_host is skipped there (live-verified vs 2.21.6).
      unless inventory.hosts_in_group(group_name).any? { |member| member.name == host.name }
        group.add_host(host)
        changed = true
      end

      JSON.parse({"changed" => changed, "add_group" => add_group_name, "parent_groups" => parent_names, "failed" => false}.to_json)
    end

    # ansible-core's INVALID_VARIABLE_NAMES (`^[\d\W]|[^\w]`, with
    # Python's Unicode-aware \w, hence UCP) and the two
    # to_safe_group_name warnings. Only a NEWLY created group runs the
    # check, which is why the caller passes a name here only when it is
    # about to add that group.
    private GROUP_NAME_INVALID_CHARS    = Regex.new("(*UCP)^[\\d\\W]|[^\\w]")
    private GROUP_NAME_KEPT_WARNING     = "Invalid characters were found in group names but not replaced, use -vvvv to see details"
    private GROUP_NAME_REPLACED_WARNING = "Invalid characters were found in group names and automatically replaced, use -vvvv to see details"

    # ansible.cfg's [defaults] force_valid_group_names / the
    # ANSIBLE_TRANSFORM_INVALID_GROUP_CHARS override; documented values
    # are always|never|ignore|silently, default `never`.
    private def invalid_group_chars_mode : String
      raw = ENV["ANSIBLE_TRANSFORM_INVALID_GROUP_CHARS"]? ||
            Krikri::AnsibleConfig.get("defaults", "force_valid_group_names") ||
            "never"
      raw.strip.downcase
    end

    # The name a NEW group is stored under: real's to_safe_group_name
    # replaces invalid characters only under always/silently and
    # otherwise keeps the name as given, warning unless silenced.
    # ResultDisplay's shared dedupe prints the line once per run, exactly
    # like the Display.warning that raised it.
    private def safe_group_name(name : String) : String
      return name unless GROUP_NAME_INVALID_CHARS.matches?(name)

      case invalid_group_chars_mode
      when "always"
        ResultDisplay.emit_display_warning(GROUP_NAME_REPLACED_WARNING)
        name.gsub(GROUP_NAME_INVALID_CHARS, "_")
      when "silently"
        name.gsub(GROUP_NAME_INVALID_CHARS, "_")
      when "ignore"
        name
      else
        ResultDisplay.emit_display_warning(GROUP_NAME_KEPT_WARNING)
        name
      end
    end

    # Whether *target* is reachable from *group_name* through children
    # links - the graph test behind add_child_group's
    # recursive-dependency refusal.
    private def group_reaches?(inventory : Inventory, group_name : String, target : String,
                               seen = Set(String).new) : Bool
      return false unless seen.add?(group_name)
      children = inventory.groups[group_name]?.try(&.children) || return false

      children.any? do |child|
        child == target || group_reaches?(inventory, child, target, seen)
      end
    end

    # ansible.builtin.reboot - entirely unimplemented before (silently
    # dropped at parse time, "Plugin not available"). Architecturally
    # can't be a normal plugin binary the way every other module here
    # works: those get uploaded to and run ON the target host, but a
    # reboot module's own process would die the instant the machine it's
    # running on actually reboots, before it could ever report back.
    # Ansible's own reboot module is a controller-side ACTION
    # plugin for exactly this reason - it issues the reboot command,
    # then polls the CONNECTION (not the remote process) until the host
    # goes away and comes back. Handled entirely here instead: issues
    # reboot_command over one SSH call (tolerating the connection dying
    # mid-command, which is the expected/successful outcome), waits
    # post_reboot_delay, then polls a trivial remote command (test_command
    # if given, else a bare `whoami`) until it succeeds or reboot_timeout
    # is exceeded. Found via robertdebock.common's own "Reboot" handler
    # (notified by "Set hostname"/"Fill /etc/hosts", `common_reboot:
    # true` by default) and robertdebock.update's own reboot-on-upgrade
    # handler - both very common real-world idioms, not narrow ones.
    #
    # local connection is intentionally left alone (returns changed:
    # false, failed: true) - rebooting the controller process's own
    # machine out from under itself has no safe/sane implementation here
    # and Ansible's own module warns heavily against it too.
    #
    # reboot:'s controller-side implementation (no uploaded plugin
    # binary): drives the reboot/wait cycle over the connection and
    # returns its result JSON.
    # reboot:'s defaults: Ansible's DEFAULT_REBOOT_TIMEOUT (600s) and
    # ssh's own connect timeout (10s) when `connect_timeout:` is unset.
    REBOOT_TIMEOUT_DEFAULT      = 600
    SSH_CONNECT_TIMEOUT_DEFAULT =  10
    # Exit status of a probe SIGKILLed by the exec timeout (128 + SIGKILL).
    SSH_KILLED_EXIT_CODE = 137
    # ssh's connection-failure exit status (distinct from a remote
    # command's own non-zero status).
    SSH_CONNECTION_FAILURE_CODE = 255

    private def execute_reboot(params : Hash(String, String), exec_host : Host, vars_context : Hash(String, JSON::Any),
                               check_mode : Bool = @check_mode, task : Task? = nil, substitutor : VarSubstitutor? = nil,
                               origin_host : Host? = nil, context_first : Bool = false) : JSON::Any
      if preflight = reboot_preflight_result(task, exec_host, vars_context, check_mode, context_first)
        return preflight
      end

      reboot_cfg = reboot_params(params)
      reboot_timeout = reboot_cfg[:reboot_timeout]
      connect_timeout = reboot_cfg[:connect_timeout]
      pre_reboot_delay = reboot_cfg[:pre_reboot_delay]
      post_reboot_delay = reboot_cfg[:post_reboot_delay]
      test_command = reboot_cfg[:test_command]
      reboot_command = reboot_cfg[:reboot_command]
      boot_time_command = reboot_cfg[:boot_time_command]
      connection_host = PluginManager.get_connection_host(exec_host, vars_context)
      conn = ConnectionSettings.resolve(exec_host, vars_context)
      become_failure, become, become_user, become_flags, become_method, become_password = reboot_become_phase(task, substitutor, origin_host, exec_host, vars_context)
      return become_failure.as(JSON::Any) if become_failure
      user = conn.user
      identity_file = conn.identity_file
      # nil means "no answer yet": while a host reboots any connection attempt
      # may fail in any way, and the wait below just tries again.
      run_remote = ->(command : String, timeout : Int32) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)? do
        wrapper = PluginManager.become_shell_wrapper(command, become, become_user, conn.become_baseline_user, become_password, become_flags, become_method)
        begin
          if wrapper[:via_stdin]
            SSHManager.exec_script(connection_host, user, wrapper[:command], conn.port, timeout: timeout, identity_file: identity_file, extra_args: conn.ssh_extra_options, ssh_executable: conn.ssh_executable, connection: conn)
          else
            SSHManager.exec(connection_host, user, wrapper[:command], conn.port, timeout: timeout, identity_file: identity_file, extra_args: conn.ssh_extra_options, ssh_executable: conn.ssh_executable, connection: conn)
          end
        rescue
          # Deliberately broad: while a host is rebooting any connection
          # attempt may fail in any way (transport, wrapper, or a
          # half-missing connection setting); no answer yet is the retry cue.
          nil
        end
      end
      previous_boot_time_result = reboot_boot_time_phase(run_remote, boot_time_command, connect_timeout, task)
      return previous_boot_time_result if previous_boot_time_result.is_a?(JSON::Any)
      previous_boot_time = previous_boot_time_result.as(String)
      sleep pre_reboot_delay.seconds if pre_reboot_delay > 0
      # Ansible runs the shutdown command through the connection and reads
      # its exit status (a transport-level failure - the command killing
      # its own SSH session mid-response - counts as issued; only a clean
      # non-zero exit from the remote shell is a failed reboot). This used
      # to be backgrounded with its stderr discarded, so a rejected
      # `systemctl reboot` (no privileges, an absent systemd, ...) could
      # never be reported at all (issue #1305).
      issue_result = run_remote.call(reboot_command, 15)
      # Ansible stamps its elapsed clock the moment the shutdown command
      # returns (result['start'] in the action plugin) and reports elapsed as
      # integer seconds on EVERY path after that point - including when the
      # wait itself times out - so a registered rv.elapsed is always readable.
      # The failure dict of a rejected shutdown command is perform_reboot's
      # own result, which ALSO carries that `start` stamp (a UTC ISO
      # datetime; the controller's result printer drops it from the fatal
      # line but register: keeps it - live-verified vs 2.21.6, issue
      # #2556). Validate-reboot paths replace the dict wholesale, so only
      # this branch stamps it - every returned dict below keeps exactly
      # real's keys.
      reboot_started_at = Time.instant
      reboot_start_stamp = Time.utc.to_s("%Y-%m-%dT%H:%M:%S.%6N+00:00")
      if issue_result && issue_result[:exit_code] != 0 && issue_result[:exit_code] != SSH_CONNECTION_FAILURE_CODE
        return JSON.parse({
          "changed"  => false,
          "elapsed"  => (Time.instant - reboot_started_at).total_seconds.to_i,
          "failed"   => true,
          "msg"      => "Reboot command failed. Error was: '#{issue_result[:stdout].strip}, #{issue_result[:stderr].strip}'",
          "rebooted" => false,
          "start"    => reboot_start_stamp,
        }.to_json)
      end

      sleep post_reboot_delay.seconds if post_reboot_delay > 0

      boot_time_changed, last_result, last_attempt_timed_out = reboot_wait_boot_time_changed(run_remote, boot_time_command, connect_timeout, reboot_timeout, previous_boot_time)
      unless boot_time_changed
        return reboot_wait_timeout_result(last_result, last_attempt_timed_out, connection_host, conn.port, reboot_started_at, reboot_timeout, "Timed out waiting for last boot time check")
      end
      reconnected, last_result, last_attempt_timed_out = reboot_wait_test_command(run_remote, test_command, connect_timeout, reboot_timeout, last_result, last_attempt_timed_out)
      unless reconnected
        return reboot_wait_timeout_result(last_result, last_attempt_timed_out, connection_host, conn.port, reboot_started_at, reboot_timeout, "Timed out waiting for post-reboot test command")
      end
      # post_reboot_delay already elapsed above, inside Ansible's elapsed
      # window (its action plugin sleeps before validating, both after
      # start). Real's validate_reboot result is exactly
      # {rebooted, changed} (+ elapsed stamped by run()) - no msg key at
      # all (issue #2556, live-verified); the old invented
      # "Reboot complete" msg diverged on every successful reboot.
      JSON.parse({
        "changed"  => true,
        "elapsed"  => (Time.instant - reboot_started_at).total_seconds.to_i,
        "rebooted" => true,
      }.to_json)
    end

    # execute_reboot's local-connection refusal and check-mode early result,
    # moved verbatim out of it (issue #3445). Returns nil when the reboot
    # should proceed.
    private def reboot_preflight_result(task : Task?, exec_host : Host, vars_context : Hash(String, JSON::Any), check_mode : Bool, context_first : Bool) : JSON::Any?
      # Ansible's reboot ACTION plugin refuses a local connection before it
      # ever looks at check mode (run() tests `self._connection.transport ==
      # 'local'` first, and only then `self._task.check_mode`), so `--check`
      # over ansible_connection=local is still a FAILURE, not a silent
      # `changed`: live-verified against ansible-playbook 2.21, which reports
      # "Task failed: Action failed: Running ansible.builtin.reboot with
      # local connection would reboot the control node." and - because the
      # task failed rather than changed - never fires the handler it would
      # have notified (issue #1008, kpg playbooks 000019/23/27/35).
      # Real spells the refusal with the action AS WRITTEN
      # (`self._task.action` in the action plugin), so a bare `reboot:`
      # task reads "Running reboot with local connection..." where the
      # FQCN spelling keeps its full name (live-verified vs 2.21.6,
      # issue #2556).
      written_action = task.try(&.action_name) || "ansible.builtin.reboot"
      if PluginManager.local_connection?(exec_host, vars_context, context_first: context_first)
        return JSON.parse({
          "changed"  => false,
          "elapsed"  => 0,
          "failed"   => true,
          "msg"      => "Running #{written_action} with local connection would reboot the control node.",
          "rebooted" => false,
        }.to_json)
      end

      # Ansible's reboot module always returns an "elapsed" field (integer
      # seconds since the reboot command was issued) in its result, including in
      # check mode where it returns {'changed': True, 'elapsed': 0,
      # 'rebooted': True}, so a registered result always carries
      # `elapsed`. The check-mode
      # dict carries NO msg key (2.21.6 action plugin run(): the bare
      # {'changed': True, 'elapsed': 0, 'rebooted': True}), so this engine's
      # old invented "Would have rebooted" msg diverged on every
      # registered check-mode reboot (issue #2556, live-verified).
      return JSON.parse({"changed" => true, "elapsed" => 0, "rebooted" => true}.to_json) if check_mode

      nil
    end

    # reboot's numeric/command params, moved verbatim out of execute_reboot (issue #3445).
    private def reboot_params(params : Hash(String, String))
      # An unquoted YAML number (`reboot_timeout: 2`) reaches this
      # strings-only params wire carrying the parser's non-string marker,
      # so read the native scalar first - every unquoted value here used
      # to fall back to the default.
      int_param = ->(key : String) : Int32? do
        raw = params[key]?
        if raw
          if native = Krikri.non_string_scalar(raw)
            native.as_i64?.try(&.to_i32)
          else
            raw.to_i?
          end
        end
      end
      # Real's ActionBase.run rejects the `_sec` spellings as unknown
      # options ("Invalid options for ...: pre_reboot_delay_sec,...")
      # before a real (non-check) run reaches the action body, and check
      # mode returns before that validation; they are never a value
      # source, so do not read them here (live-verified vs 2.21.6, issue
      # #2556).
      reboot_timeout = int_param.call("reboot_timeout") || REBOOT_TIMEOUT_DEFAULT
      # Real's DEFAULT_CONNECT_TIMEOUT is None: the connection plugin's
      # own timeout (ssh's 10s) applies unless connect_timeout overrides
      # it for the wait probes (action plugin check_boot_time). This
      # engine's old hard-coded 5 pre-empted that (issue #2556).
      connect_timeout = int_param.call("connect_timeout") || SSH_CONNECT_TIMEOUT_DEFAULT
      # Real's _check_delay clamps negatives to 0; its
      # DEFAULT_PRE_REBOOT_DELAY is 0, not this engine's old 2.
      delay_param = ->(key : String) : Int32 do
        value = int_param.call(key) || 0
        value < 0 ? 0 : value
      end
      pre_reboot_delay = delay_param.call("pre_reboot_delay")
      post_reboot_delay = delay_param.call("post_reboot_delay")
      # A None test/reboot command (YAML `test_command:` with no value -
      # the parser wires literal nulls as NONE_SENTINEL - or a whole-span
      # null template) falls back to Ansible's argspec defaults, same as an
      # empty string always did.
      test_command = params["test_command"]?.try { |v| v == Krikri::NONE_SENTINEL || v.empty? ? nil : v } || "whoami"
      reboot_command = params["reboot_command"]?.try { |v| v == Krikri::NONE_SENTINEL || v.empty? ? nil : v } || "systemctl reboot"
      boot_time_command = params["boot_time_command"]?.try { |v| v == Krikri::NONE_SENTINEL || v.empty? ? nil : v } || "cat /proc/sys/kernel/random/boot_id"

      {reboot_timeout: reboot_timeout, connect_timeout: connect_timeout, pre_reboot_delay: pre_reboot_delay, post_reboot_delay: post_reboot_delay, test_command: test_command, reboot_command: reboot_command, boot_time_command: boot_time_command}
    end

    # reboot's become resolution, moved verbatim out of execute_reboot (issue #3445).
    # Returns {failure, become, become_user, become_flags, become_method, become_password}.
    private def reboot_become_phase(task : Task?, substitutor : VarSubstitutor?, origin_host : Host?, exec_host : Host, vars_context : Hash(String, JSON::Any))
      # Ansible's reboot action runs every command it issues through
      # `_low_level_execute_command(..., sudoable=True)`, so a `become:`
      # task's shutdown command is escalated exactly like a module's -
      # without that, the very common passwordless-sudo target ran
      # `systemctl reboot` as the login user, which fails, and the engine
      # still reported "Reboot complete" (issue #1305).
      become = false
      become_user = nil
      become_flags = nil
      become_method = nil
      become_password = nil
      if (t = task) && (sub = substitutor)
        resolve_host = origin_host || exec_host
        begin
          become = resolve_task_become(t, resolve_host, vars_context, sub)
          if become
            candidate = resolve_task_become_user(t, resolve_host, vars_context, sub)
            become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate
            unless PluginManager.valid_become_user?(become_user)
              return {JSON.parse({
                "changed" => false,
                "failed"  => true,
                "msg"     => "become_user #{become_user.inspect} is not a valid username",
              }.to_json), false, nil, nil, nil, nil}
            end
          end
          become_flags = resolve_task_become_flags(t, resolve_host, vars_context, sub)
          become_method = resolve_task_become_method(t, resolve_host, vars_context, sub)
          become_password = Passwords.become(vars_context, exec_host)
        rescue ex : UndefinedVariableError
          return {keyword_failure_json(ex, t), false, nil, nil, nil, nil}
        end
      end
      {nil, become, become_user, become_flags, become_method, become_password}
    end

    # reboot's pre-reboot boot-time capture, moved verbatim out of execute_reboot (issue #3445).
    # Returns the previous boot time string, or a failure JSON::Any.
    private def reboot_boot_time_phase(run_remote : Proc(String, Int32, NamedTuple(exit_code: Int32, stdout: String, stderr: String)?), boot_time_command : String, connect_timeout : Int32, task : Task?) : String | JSON::Any
      # Ansible captures the boot time BEFORE rebooting and fails the task
      # when that read fails. It is also what the wait below compares
      # against: a host that never actually went down keeps reporting the
      # same boot id, which is the whole difference between a real reboot
      # and this engine's old "one successful whoami means rebooted"
      # (issue #1305: `changed: true, rebooted: true, msg: "Reboot
      # complete", elapsed: 5` on a host whose boot id never changed,
      # where ansible-playbook reboots for ~65s and only then reports).
      boot_time_before = run_remote.call(boot_time_command, connect_timeout)
      if boot_time_before.nil? || boot_time_before[:exit_code] != 0
        rc = boot_time_before ? boot_time_before[:exit_code] : SSH_CONNECTION_FAILURE_CODE
        stdout = boot_time_before ? boot_time_before[:stdout] : ""
        stderr = boot_time_before ? boot_time_before[:stderr] : ""
        action_name = task.try(&.action_name) || "ansible.builtin.reboot"
        # Real's run() tail for this failure: it seeds the base result,
        # sets failed/msg and the misspelt result['reboot'] = False (NOT
        # 'rebooted'), and returns BEFORE any elapsed/start stamping
        # (live-verified vs 2.21.6, issue #2556) - krikri's old
        # rebooted/elapsed shape diverged on every boot-id read failure.
        return JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "#{action_name}: failed to get host boot time info, rc: #{rc}, stdout: #{stdout}, stderr: #{stderr}",
          "reboot"  => false,
        }.to_json)
      end
      boot_time_before[:stdout].strip
    end

    # reboot's boot-time-change wait loop, moved verbatim out of execute_reboot (issue #3445).
    private def reboot_wait_boot_time_changed(run_remote : Proc(String, Int32, NamedTuple(exit_code: Int32, stdout: String, stderr: String)?), boot_time_command : String, connect_timeout : Int32, reboot_timeout : Int32, previous_boot_time : String) : {Bool, NamedTuple(exit_code: Int32, stdout: String, stderr: String)?, Bool}
      # Phase one is Ansible's "last boot time check": poll the boot time
      # until it differs from the pre-reboot value. A reachable host that
      # answers with the SAME boot id has not rebooted, so it keeps
      # polling (and eventually times out) instead of being accepted by the
      # first successful probe.
      deadline = Time.instant + reboot_timeout.seconds
      boot_time_changed = false
      last_result = nil
      last_attempt_timed_out = false
      until Time.instant >= deadline
        # A probe killed by the exec timeout exits 137 with empty stderr,
        # so connection_level_failure? has nothing to match on - but
        # Ansible treats an expiring ssh ConnectTimeout as a transport
        # failure (UNREACHABLE), so time the attempt itself to catch that.
        attempt_started = Time.instant
        last_result = run_remote.call(boot_time_command, connect_timeout)
        last_attempt_timed_out = (Time.instant - attempt_started) >= connect_timeout.seconds
        if last_result && last_result[:exit_code] == 0
          current_boot_time = last_result[:stdout].strip
          # FreeBSD returns an empty string immediately before it goes
          # down; Ansible refuses that as "boot time has not changed" too.
          if !current_boot_time.empty? && current_boot_time != previous_boot_time
            boot_time_changed = true
            break
          end
        end
        sleep Math.min(connect_timeout, 5).seconds
      end

      {boot_time_changed, last_result, last_attempt_timed_out}
    end

    # reboot's post-reboot test-command wait loop, moved verbatim out of execute_reboot (issue #3445).
    private def reboot_wait_test_command(run_remote : Proc(String, Int32, NamedTuple(exit_code: Int32, stdout: String, stderr: String)?), test_command : String, connect_timeout : Int32, reboot_timeout : Int32, last_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)?, last_attempt_timed_out : Bool) : {Bool, NamedTuple(exit_code: Int32, stdout: String, stderr: String)?, Bool}
      # Phase two is Ansible's post-reboot test command, with its own full
      # timeout (each stage of the action plugin's
      # do_until_success_or_timeout starts a fresh deadline).
      deadline = Time.instant + reboot_timeout.seconds
      reconnected = false
      until Time.instant >= deadline
        attempt_started = Time.instant
        last_result = run_remote.call(test_command, connect_timeout)
        last_attempt_timed_out = (Time.instant - attempt_started) >= connect_timeout.seconds
        if last_result && last_result[:exit_code] == 0
          reconnected = true
          break
        end
        sleep Math.min(connect_timeout, 5).seconds
      end

      {reconnected, last_result, last_attempt_timed_out}
    end

    # reboot's wait-timeout result, moved verbatim out of execute_reboot (issue #3445).
    private def reboot_wait_timeout_result(last_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)?, last_attempt_timed_out : Bool, connection_host : String, port : Int32?, reboot_started_at, reboot_timeout : Int32, msg_tail : String) : JSON::Any
      # Ansible's reboot action runs the task-end tmpdir cleanup (the
      # `rm -f -r <tmpdir>` over ssh) AFTER the wait loop - so when the
      # wait times out on a host that never came back, that cleanup is
      # what fails at the transport level, and the raised
      # AnsibleConnectionFailure out of the executor's finally is what
      # ansible-playbook reports: UNREACHABLE (exit 4, unreachable=1
      # failed=0) carrying the ssh error, never its own timeout
      # message. A wait that timed out with the host still reachable
      # over ssh (the boot id simply never changed) keeps the cleanup
      # working and reports FAILED with the timeout message - that path
      # below stays as it always was.
      if ssh_error = TaskExecutor.reboot_wait_unreachable_error(last_result, last_attempt_timed_out, connection_host, port)
        # The plain lead even under pipelining (SSHUnreachableMsg's other
        # shape): the failure stands in for ansible's task-end tmpdir
        # cleanup exec, which carries no pipelined stdin, so its 255
        # exits through _handle_error's plain raise.
        timed_out_unreachable = {
          "changed"     => false,
          "unreachable" => true,
          "msg"         => "Failed to connect to the host via ssh: #{ssh_error}",
          "stderr"      => ssh_error,
        }
        return JSON.parse(timed_out_unreachable.to_json)
      end
      return JSON.parse({
        "changed"  => false,
        "elapsed"  => (Time.instant - reboot_started_at).total_seconds.to_i,
        "failed"   => true,
        "msg"      => "#{msg_tail} (timeout=#{reboot_timeout})",
        "rebooted" => true,
      }.to_json)
    end

    # The reboot wait loop's UNREACHABLE-vs-FAILED decision, kept pure and
    # public so the exit-137 / empty-stderr case (a probe killed by the
    # exec timeout) stays testable. Returns the ssh error line for the
    # UNREACHABLE result, or nil to keep the FAILED timeout path: Ansible
    # reports UNREACHABLE when its ssh ConnectTimeout expires (a transport
    # failure), but FAILED when the host is still reachable and only the
    # test command keeps failing.
    def self.reboot_wait_unreachable_error(last_result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)?, timed_out : Bool, host : String, port : Int32?) : String?
      r = last_result
      # Only a probe SIGKILLed by the exec timeout (137) is a hung connection;
      # a slow probe that finished with its own status is a live host.
      killed = timed_out && !r.nil? && r[:exit_code] == SSH_KILLED_EXIT_CODE
      return nil unless r.nil? || killed || SSHManager.connection_level_failure?(r[:exit_code], r[:stderr], r[:stdout])
      connect_timeout_error = "ssh: connect to host #{host} port #{port || 22}: Connection timed out"
      # A killed probe's stderr is whatever ssh printed before the kill
      # (often just "Warning: ..." lines), not Ansible's error - the
      # ConnectTimeout line itself is.
      return connect_timeout_error if killed
      stderr = r ? r[:stderr] : ""
      stderr.strip.empty? ? connect_timeout_error : stderr
    end

    # Whether *result* is a connection-level (SSH transport) failure
    # rather than a remote module failure - PluginManager's
    # `interpret_remote_result` stamps `unreachable: true` on exactly
    # those (see SSHManager.connection_level_failure? for what
    # qualifies), and nothing else ever sets that key on a task result.
    private def unreachable_task_result?(result : JSON::Any) : Bool
      result.as_h?.try(&.["unreachable"]?.try(&.as_bool?)) == true
    end

    # Override a task's own changed/failed verdict with changed_when:/
    # failed_when:, evaluated against vars_context plus the task's own result
    # (made available under its own register: name, mirroring Ansible -
    # a bare literal like "false" needs no register: at all; referencing a
    # result field like "result.rc" does). Same substitute-then-evaluate
    # pipeline as when_condition/until_condition.
    private def finish_single_task(task : Task, host : Host, result : JSON::Any, fact_host : Host = host,
                                   vars_context : Hash(String, JSON::Any)? = nil, exec_host : Host? = nil,
                                   item_label : String? = nil, loop_item : JSON::Any? = nil,
                                   loop_var_name : String? = nil, defer_stats : Bool = false,
                                   delegate_target : String? = nil,
                                   loop_index_var : String? = nil, loop_index : Int32? = nil) : Nil
      finish_single_pre_phase(task, fact_host, result)
      result = finish_single_attach_phase(task, result)
      finish_single_register_phase(task, host, result)
      return if finish_single_unreachable_phase(task, host, result, vars_context, exec_host)
      return if finish_single_skipped_phase(task, host, result, vars_context)
      finish_single_display_phase(task, host, result, vars_context, exec_host, item_label, loop_item, loop_var_name, defer_stats, delegate_target, loop_index_var, loop_index)
    end

    # finish_single_task's facts merge, moved verbatim out of it (issue #3445).
    private def finish_single_pre_phase(task : Task, fact_host : Host, result : JSON::Any) : Nil
      merge_ansible_facts(fact_host, result, task.module_name.ends_with?("set_fact"), task)
    end

    # finish_single_task's deprecation/shadow attachment, moved verbatim
    # out of it (issue #3445).
    private def finish_single_attach_phase(task : Task, result : JSON::Any) : JSON::Any
      # Real's TaskExecutor puts every controller-side deprecation the task
      # raised on the result itself (a when: clause reading a top-level
      # fact, issue #1351), so `register:` sees it - the console block is
      # only its display form. A batched member had its build-time blocks
      # seeded into this window at consumption (see
      # defer_captured_deprecations_for_display), so one attach covers both
      # paths.
      result = ResultDisplay.attach_pending_result_deprecations(result)
      # A role (or the playbook tree) shipping its OWN module_utils copy
      # SHADOWS ansible-core's for the module a task in it runs - see
      # attach_role_module_utils_shadow_deprecations.
      result = attach_role_module_utils_shadow_deprecations(task, result)
      attach_success_alias_warnings(task, result)
    end

    private def attach_success_alias_warnings(task : Task, result : JSON::Any) : JSON::Any
      return result if Krikri.result_failed_flag(result)
      return result if result["skipped"]?.try(&.as_bool?) == true
      return result if result["unreachable"]?.try(&.as_bool?) == true
      warnings = ArgspecValidator.alias_warnings(task.module_name, task.params)
      return result if warnings.empty?
      hash = result.as_h? || return result
      existing = hash["warnings"]?.try(&.as_a?)
      existing_texts = existing ? existing.compact_map(&.as_s?) : [] of String
      additions = warnings.reject { |warning| existing_texts.includes?(warning) }
      return result if additions.empty?
      merged = existing ? existing.to_a : [] of JSON::Any
      additions.each { |warning| merged << JSON::Any.new(warning) }
      updated = hash.dup
      updated["warnings"] = JSON::Any.new(merged)
      JSON::Any.new(updated)
    end

    # finish_single_task's register booking, moved verbatim out of it (issue #3445).
    private def finish_single_register_phase(task : Task, host : Host, result : JSON::Any) : Nil
      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end
    end

    # finish_single_task's unreachable booking, moved verbatim out of it
    # (issue #3445). Returns true when handled (caller must return).
    private def finish_single_unreachable_phase(task : Task, host : Host, result : JSON::Any, vars_context : Hash(String, JSON::Any)?, exec_host : Host?) : Bool
      # An SSH-transport-level failure (the result's own `unreachable`
      # marker, set by PluginManager.interpret_remote_result when the
      # stderr names ssh itself) is Ansible's UNREACHABLE, not a
      # failed task: book it the way the pre-run unreachable pass's
      # results are booked and remove the host from the rest of the run.
      # Without this, a host that dies mid-play (reboot that never came
      # back, network gone) kept running every later task and each one
      # was booked as a generic "Plugin execution failed on remote"
      # failed - found via robertdebock.common's warm rerun against a
      # host the cold run's reboot had killed: ansible-playbook
      # recap'd `unreachable=1 failed=0` and halted the host at
      # Gathering Facts, this engine booked `failed=2` and ran on.
      return false unless unreachable_task_result?(result)
      # A held deprecation window (a batch member's, seeded at
      # consumption - issue #1138) must not leak into a later task's
      # display: real shows the blocks with this result, ahead of the
      # UNREACHABLE line. A solo window was already replayed at
      # execution's end, so this is a no-op there.
      ResultDisplay.flush_task_deprecation_capture_for_display
      # The fatal line carries the `-> delegate` label for a delegated
      # task (CallbackBase.host_label) even though the unreachable is
      # booked on the origin host, and the msg names the DELEGATE's
      # connection host, not the origin's (issue #1681).
      delegate_host = exec_host.try { |delegate| delegate.name != host.name ? delegate : nil }
      # A become handshake that never escalated words its own failure
      # (ansible's local connection raises it with the collected streams
      # attached), so its message is shown verbatim instead of being
      # re-derived from an ssh transport error that never existed.
      handshake = result["_ansible_become_handshake"]?.try(&.as_bool?) == true
      report_unreachable(task, host, PluginManager.unreachable_ssh_error(result), no_log: resolve_task_no_log(task, vars_context), delegate_target: delegate_host.try(&.name), delegate_host: delegate_host, msg_override: handshake ? result["msg"]?.try(&.as_s?) : nil)
      # Only a host whose unreachability is FATAL (not
      # ignore_unreachable:'d away) is remembered: an ignored
      # unreachable keeps being retried per task, exactly like
      # Ansible, so it must not be pinned into the never-retry set.
      @unreachable_hosts << host.name unless task.ignore_unreachable?
      debug_if_requested(task, host, result)
      return true
    end

    # finish_single_task's plugin-reported skipped booking, moved
    # verbatim out of it (issue #3445). Returns true when handled.
    private def finish_single_skipped_phase(task : Task, host : Host, result : JSON::Any, vars_context : Hash(String, JSON::Any)?) : Bool
      return false unless result["skipped"]?.try(&.as_bool) == true
      # A plugin can voluntarily report itself skipped via a "skipped"
      # key in its own result JSON (currently only debug.cr's own
      # verbosity: gate: `verbosity: 2` with a run below that level).
      # PluginResult has no real `skipped` FIELD - the plugin's own
      # `skipped: true` kwarg just lands in its generic `@extra` bag
      # and gets serialized as an ordinary top-level JSON key - but
      # nothing downstream of THIS point ever checked for it: since
      # changed/failed both stay false, it fell straight into the
      # normal "ok" display/stats path, with the plugin's own literal
      # msg text ("skipped") printed as if it were real debug output,
      # and counted as `ok=`, never `skipped=`. Found benchmarking
      # evrardjp.keepalived's own `debug: var: keepalived_scripts
      # verbosity: 2` tasks (a standard verbosity-gated debug idiom) -
      # Ansible correctly shows these as `skipping:` and counts
      # them under `skipped=`, not `ok=`.
      # Same early-output cleanup as the unreachable branch above: real
      # shows the module's own warnings ahead of the skip line (a
      # check-mode `command:`'s remote_tmp fallback under a become_user
      # with no creatable home really printed, the module really ran),
      # and held deprecation blocks after those.
      ResultDisplay.emit_result_warnings(result)
      ResultDisplay.flush_task_deprecation_capture_for_display
      puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.skip_result_suffix(result, module_name: task.module_name, no_log: resolve_task_no_log(task, vars_context))).colorize(:cyan)
      @results[host.name]["skipped"] += 1
      debug_if_requested(task, host, result)
      return true
    end

    # finish_single_task's notify/display/stats tail, moved verbatim
    # out of it (issue #3445).
    private def finish_single_display_phase(task : Task, host : Host, result : JSON::Any, vars_context : Hash(String, JSON::Any)?, exec_host : Host?, item_label : String?, loop_item : JSON::Any?, loop_var_name : String?, defer_stats : Bool, delegate_target : String?, loop_index_var : String?, loop_index : Int32?) : Nil
      # A completed non-skipped result (ok/changed/failed/ignored - the
      # skip cases all returned above) marks the dependency identity "ran"
      # for this host in the run-time dedup tally (issue #320): real's
      # strategy only sets role._had_task_run on such results, so a later
      # identical occurrence gets silently skipped once any of these
      # flowed through.
      mark_role_dep_ran(task, host)
      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)
      # ansible only reads a task's notify: in its strategy's branch for
      # a result that is none of failed/unreachable/skipped: a task that
      # ends up failed never notifies, even when ignore_errors: lets the
      # play continue past it (live-verified vs 2.21.6).
      if changed && !failed && (notify_list = task.notify)
        notify_handlers(task, host, notify_list)
      end

      ignore_errors = resolve_failure_ignore_errors(task, result, vars_context)
      no_log = resolve_task_no_log(task, vars_context)
      # A batch-prepared finalization failure carries its [ERROR] chain
      # block stashed on the result (see stash_finalization_error_block) -
      # print it now, under this task's own banner and just before the
      # fatal/failed line, where Ansible puts it.
      TaskExecutor.flush_deferred_finalization_error_block(result)
      if @adhoc
        ResultDisplay.display_adhoc_result(host, result, @diff_mode, module_name: task.module_name, source_task: task)
        debug_if_requested(task, host, result)
      else
        # Ansible's debugger runs from the strategy AFTER the result went
        # through the callback, so the fatal line is already printed when
        # the prompt appears; a redo echoes its own result the same way.
        show = ->(res : JSON::Any) {
          ResultDisplay.display_result(host, res, resolve_task_diff_mode(task, vars_context), ignore_errors: ignore_errors, no_log: no_log, module_name: task.module_name, delegate_target: delegate_target || (exec_host && exec_host != host ? exec_host.name : nil), source_task: task, item_label: item_label, loop_item: loop_item, loop_var_name: loop_var_name, loop_index_var: loop_index_var, loop_index: loop_index)
        }
        show.call(result)
        result = debug_if_requested(task, host, result, show)
      end
      # A non-adhoc display already consumed the held deprecation window at
      # its own flush point (inside display_result, after the module's
      # warnings); the adhoc shape has no such point, so drop any window
      # here rather than leak it into a later task's display.
      ResultDisplay.flush_task_deprecation_capture_for_display
      # A looped caller books the whole task ONCE, after its last item
      # (real's loop aggregate) rather than per item.
      return if defer_stats
      failed = Krikri.result_failed_flag(result)
      ignore_errors = resolve_failure_ignore_errors(task, result, vars_context)
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      halt_if_failed(task, host, failed, result, ignore_errors: ignore_errors)
    end

    # Marks `host` as halted (no further tasks in this play run for it)
    # when `failed` and the task didn't opt out via ignore_errors:.
    #
    # *inherited_when* is the enclosing block:'s own when: text - a block
    # whose when: was False hands it to every child's skip line, whose -v
    # dump carries it as false_condition exactly like a task-level
    # when:-false skip (live-verified vs 2.21.6).
    private def print_skipped_tasks(tasks : Array(Task), host : Host, inherited_when : String? = nil, block_task : Task? = nil) : Nil
      tasks.each do |nested_task|
        print_skipped_one_task_phase(nested_task, host, inherited_when, block_task)
      end
    end

    # One child of print_skipped_tasks, moved verbatim out of it (issue #3445).
    private def print_skipped_one_task_phase(nested_task : Task, host : Host, inherited_when : String?, block_task : Task?) : Nil
      # Real reaches every child of a when:-false block (each one's
      # VariableManager.get_vars runs, then its conditional evaluates
      # False), so a reserved register:/vars: name inside it still
      # warns - derjd.icinga2downtime's `register: now` under
      # `when: i2d_add == "yes"` warned in 2.21.6 while krikri, which
      # prints these children without ever going through
      # run_task_batch's own flush, stayed silent.
      flush_pending_reserved_warning(nested_task)
      # A nested block is transparent - like Ansible, it gets no
      # "TASK [...]" banner of its own, only its members do.
      if nested_task.block?
        print_skipped_tasks(nested_task.block_tasks || [] of Task, host, inherited_when, block_task)
        print_skipped_tasks(nested_task.always_tasks || [] of Task, host, inherited_when, block_task)
        return
      end

      connection_host = host.name

      if nested_task.include_role? && nested_task.is_static_import?
        print_skipped_static_import_phase(nested_task, host, inherited_when, block_task)
        return
      end

      emit_action_plugin_import_deprecations(nested_task)
      Krikri::OutputBanner.banner("#{task_banner_kind} [#{render_task_display_label(nested_task, host)}]")
      # A block's false inherited condition still reaches each child's
      # TASK banner through the default callback, which prints the
      # `task path:` line for every banner at -vv and above.
      print_task_path(nested_task)
      # Real queues every child of a when:-false block too, and converts
      # its throttle as it does - before the worker ever post-validates
      # the rest of the keywords or evaluates the inherited conditional.
      # So a bad `throttle:` ends the run at this child's banner, exactly
      # like the unskipped path in run_task_batch, instead of the
      # `skipping:` line printing first (issue #2663).
      validate_throttle!(nested_task, [host])
      # Real post-validates the skipped child's play context - become:
      # included - before its conditional, so a fact read templating that
      # keyword prints its deprecation block here, ahead of the block's
      # own conditional below (issue #1845).
      if block_task
        emit_skipped_task_become_deprecation(nested_task, host)
      end
      # A skipped block's inherited when: IS evaluated per child in real
      # (once per child task's own conditional check), so a deprecation
      # it raises - the top-level fact alias read - prints after the
      # first child's banner, exactly here. Deduplicated per Origin, so
      # only the first child's call emits it.
      inherited_when_deprecation = -> {
        if (block = block_task) && (condition = inherited_when)
          emit_skipped_block_when_deprecation(block, condition, host)
        end
      }
      # A looped task inside a when:-false block does NOT print the
      # single bare line a non-looped task gets: the inherited
      # condition is evaluated per loop item, so real prints ONE
      # `skipping: [host] => (item=...)` line per item plus the usual
      # trailing `skipping: [host]` line (live-verified vs 2.21.6).
      # A looped meta: is the exception - real ignores its loop on the
      # skip path entirely and prints the single meta skip line (or
      # nothing at all for the actions that reject a when: outright).
      looped_child = task_has_loop?(nested_task) && nested_task.module_name != Task::META_MODULE
      # Real templates a task's loop source BEFORE the task's own
      # conditional (task_executor.py's run(): _get_loop_items, then
      # _run_loop/_execute), so a top-level fact read reached from a loop
      # value prints its block ahead of the inherited block when:'s - the
      # order. An
      # EMPTY loop never evaluates the conditional at all, so it
      # prints none of it (issue #2243, live-verified vs 2.21.6). A
      # looped child emits it from inside its own loop resolution.
      inherited_when_deprecation.call unless looped_child
      outcome = print_skipped_child_line_phase(nested_task, host, inherited_when, inherited_when_deprecation, looped_child, connection_host)
      return if outcome.failed?
      # A skipped meta: task (e.g. a named meta: flush_handlers inside
      # a when:-false block) prints its "skipping:" line but is NOT
      # counted in the PLAY RECAP - ansible-core ignores meta
      # tasks in stats entirely.
      unless nested_task.module_name == Task::META_MODULE
        @results[host.name]["skipped"] += 1
        register_skip_result(nested_task, host) unless outcome.registered?
      end
    end

    # print_skipped_one_task_phase's static import_role expansion, moved
    # verbatim out of it (issue #3445).
    private def print_skipped_static_import_phase(nested_task : Task, host : Host, inherited_when : String?, block_task : Task?) : Nil
      # A static import_role: (Task#is_static_import), like a block:,
      # produces no result of its own when skipped either -
      # Ansible's static splice means there's nothing here to show
      # "skipping" for (see is_static_import's own comment). The
      # included role's own tasks simply never got spliced in, with no
      # trace of the import_role: statement itself in the recap.
      # A block-level when: false still expands a static import in
      # real - its role tasks are spliced into the block at parse
      # time, so each prints its own skipping: line. Load them
      # (discarding bodies, like print_skipped_tasks' other paths)
      # and print each under the same inherited clause.
      if (rname = nested_task.include_role_kw.name)
        begin
          stamp_block_context_onto_static_imports(block_task, [nested_task]) if block_task
          loaded_tasks, _h = RoleLoader.load_single_role(
            rname,
            nested_task.include_role_kw.vars || Hash(String, JSON::Any).new,
            nested_task.tags,
            include_inherited_play(nested_task),
            nested_task.include_role_kw.dir.as(String),
            nested_task.include_role_kw.tasks_from,
            (nested_task.role_parent_names || [] of String) + (nested_task.role_name ? [nested_task.role_name.as(String)] : [] of String),
            (nested_task.role_parent_paths || [] of String) + (nested_task.role_path ? [nested_task.role_path.as(String)] : [] of String),
            nested_task.role_defaults || Hash(String, JSON::Any).new,
            nested_task.role_default_origins,
            Hash(String, VarOrigin).new,
            nested_task.include_role_kw.vars_from,
            nested_task.include_role_kw.defaults_from,
            nested_task.include_role_kw.handlers_from,
            public: nested_task.include_role_kw.public,
            allow_duplicates: nested_task.include_role_kw.allow_duplicates,
            dedup_via_play: true
          )
          print_skipped_tasks(loaded_tasks, host, inherited_when, block_task)
        rescue
          # A role that fails to load here keeps the old no-trace
          # behaviour - the running path reports it properly.
        end
      end
    end

    # print_skipped_one_task_phase's per-child skipping line and looped/meta
    # handling, moved verbatim out of it (issue #3445).
    private def print_skipped_child_line_phase(nested_task : Task, host : Host, inherited_when : String?, inherited_when_deprecation : (-> Nil), looped_child : Bool, connection_host : String) : SkippedLoopedOutcome
      if looped_child
        # A label that fails to template under the False block when:
        # converts this skip into a task FAILURE (see
        # print_skipped_looped_task) - the task is then fully booked
        # there (failed stat, no skip, no register skip result), so
        # this method's skipped bookkeeping below must not run for it.
        outcome = print_skipped_looped_task(nested_task, host, inherited_when, inherited_when_deprecation)
        return outcome if outcome.failed?
        # A loop source that RESOLVED to a list (even an empty one)
        # registers real's loop aggregate there; only an undefined or
        # unrenderable source keeps the flat conditional-skip register
        # below (live-verified vs 2.21.6, issue #1733).
        return outcome
      elsif nested_task.module_name == Task::META_MODULE
        # Real aborts on an unrecognized meta action before its own
        # conditional handling, so the block's false condition never
        # turns it into a skip line (see validate_meta_action).
        validate_meta_action(nested_task)
        # Real still raises its "does not support when conditional"
        # warning for a meta: action reached under a False block
        # condition - the block's clause makes the child's own
        # `task.when` truthy, and _execute_meta warns before deciding
        # anything (live-verified vs 2.21.6, issue #1003). This printer
        # deliberately leaves that clause out of `when_condition`, so the
        # block's own condition is handed over explicitly.
        warn_meta_when_unsupported(nested_task, inherited_when)
        unless meta_ignores_when?(nested_task)
          meta_dump = skipped_no_log?(nested_task) ? Krikri::ResultDisplay.no_log_censored_suffix(false) : meta_skip_dump(nested_task, host)
          puts Krikri::Oneline.skip_line(connection_host, meta_dump).colorize(:cyan)
        end
        SkippedLoopedOutcome::FlatSkip
      else
        # Real templates a skipped task's no_log: too (ansible-core
        # templates every keyword before deciding the task ran), and any
        # core deprecation that templating raises still prints here -
        # a bare skip otherwise hides it (real: `no_log: "{{ '' | bool
        # }}"` under when: false emits the bool-filter deprecation line
        # before the skipping line). Only the templated form needs this
        # probe; a literal no_log raises nothing.
        nested_no_log = if nested_task.no_log_expr
                          skipped_no_log?(nested_task, build_vars_context(nested_task, host, include_legacy_ssh_aliases: false))
                        else
                          skipped_no_log?(nested_task)
                        end
        puts Krikri::Oneline.skip_line(connection_host, skipped_line_suffix_for(nested_task, host, inherited_when, no_log: nested_no_log)).colorize(:cyan)
        SkippedLoopedOutcome::FlatSkip
      end
    end

    # What a skipped looped task inside a when:-false block still owes:
    # real resolves the loop source and registers a per-item loop
    # aggregate whenever it resolves to a list (an EMPTY list gets the
    # "No items in the list" aggregate), but collapses an UNDEFINED or
    # unrenderable source to the flat conditional-skip register, and a
    # loop_control.label that fails to render to a task FAILURE
    # (live-verified vs 2.21.6).
    private enum SkippedLoopedOutcome
      FlatSkip
      Registered
      Failed
    end

    # The skipped display for a looped task inside a when:-false block:
    # real evaluates the block-inherited condition per loop item, so the
    # skip prints ONE `skipping: [host] => (item=...)` line per item
    # followed by the usual trailing `skipping: [host]` line - not the
    # single bare line a non-looped task gets (live-verified vs
    # 2.21.6). The loop source is still resolved and rendered here,
    # exactly like the executed path would, because the per-item labels
    # show the RENDERED items - with the same two collapses real does
    # instead of printing per-item lines:
    #   - a source that resolves to zero items collapses to the single
    #     "No items in the list" skip line, and
    #   - a source that cannot resolve/render at all (undefined variable,
    #     unrenderable item) collapses to the plain false_condition skip
    #     line - real never fails a task on its loop source once the
    #     inherited when: is already False (live-verified: undefined
    #     `loop:` under a False block when prints `skipping:`, rc=0).
    # Returns :failed when the task was converted into a FAILURE by a
    # loop_control.label that could not template (already fully booked
    # here), :registered when the loop source resolved to a list and the
    # aggregate was written here, :flat_skip when it stayed the plain
    # conditional skip the caller registers.
    #
    # *on_conditional* prints whatever the inherited block when: itself
    # owes at the point real evaluates it - after the loop source
    # rendered, before the first per-item line - so a fact read inside the
    # loop values keeps its real position ABOVE the condition's own block
    # (issue #2243). It is deliberately not called for the two collapses
    # real reaches without ever evaluating the conditional: a source that
    # resolved to ZERO items (run() returns the "No items in the list"
    # skip straight from _get_loop_items) and a loop keyword whose
    # templating RAISED (the type error, also from _get_loop_items).
    private def print_skipped_looped_task(task : Task, host : Host, inherited_when : String?, on_conditional : (-> Nil)? = nil) : SkippedLoopedOutcome
      outcome, loop_items, vars_context, loop_vars_context, task_skipped_no_log = skipped_looped_source_phase(task, host, inherited_when, on_conditional)
      return outcome.as(SkippedLoopedOutcome) if outcome
      outcome, rendered_items, tagged_item_paths = skipped_looped_render_phase(task, host, inherited_when, on_conditional, loop_items, loop_vars_context, task_skipped_no_log)
      return outcome.as(SkippedLoopedOutcome) if outcome
      skipped_looped_items_phase(task, host, inherited_when, on_conditional, vars_context, task_skipped_no_log, rendered_items.as(Array(JSON::Any)), tagged_item_paths)
    end

    # print_skipped_looped_task's loop-source resolution, moved verbatim
    # out of it (issue #3445).
    private def skipped_looped_source_phase(task : Task, host : Host, inherited_when : String?, on_conditional : (-> Nil)?) : {SkippedLoopedOutcome?, Array(JSON::Any)?, Hash(String, JSON::Any), Hash(String, JSON::Any), Bool}
      connection_host = host.name
      begin
        vars_context = build_vars_context(task, host, loop_lenient_vars: true)
      rescue VariableSubstitutor::FilterEngine::UnknownFilterError
        # Same degrade-to-skip shape as execute_task's own build_vars_
        # context rescue, scoped to display: the child's own vars: render
        # failed, but the inherited when: is False anyway, so the task is
        # skipped - one line, like a non-looped child.
        on_conditional.try &.call
        puts Krikri::Oneline.skip_line(connection_host, skipped_line_suffix_for(task, host, inherited_when, no_log: skipped_no_log?(task))).colorize(:cyan)
        return {SkippedLoopedOutcome::FlatSkip, nil, {} of String => JSON::Any, {} of String => JSON::Any, false}
      end
      loop_vars_context = loop_source_vars_context(task, host, vars_context)
      task_skipped_no_log = skipped_no_log?(task, vars_context)
      loop_items = begin
        # The child's inherited clause is already False, and real prepends it
        # to the child's own when: list - so the conditional never reaches
        # those clauses, and a loop-source miss here is a plain skip
        # (issue #2092). resolve_task_loop_items is the one shared
        # loop-source chain every looped task form uses (issue #3497).
        resolve_task_loop_items(task, host, loop_vars_context, enclosing_conditional_false: true)
      rescue ex : LoopTypeError | LoopLookupError
        # A loop source that IS defined but resolves to a non-list (or a
        # lookup term of the wrong type) FAILS the task even when the
        # inherited when: in play here is already False: real raises the
        # loop keyword's type error at task-keyword finalization, before
        # any when: verdict (live-verified vs 2.21.6, round 5410000 -
        # the plain-skip collapse below only covers an UNDEFINED source).
        # One clean failed task, banner already printed by the caller.
        emit_loop_source_error_block(task, ex)
        finish_single_task(task, host, loop_source_error_result(ex, task), vars_context: vars_context)
        return {SkippedLoopedOutcome::Failed, nil, vars_context, loop_vars_context, task_skipped_no_log}
      rescue
        # Display-only pass: any other failure of the loop source is left to
        # the executed path, which raises and reports it for real.
        nil
      end

      {nil, loop_items, vars_context, loop_vars_context, task_skipped_no_log}
    end

    # print_skipped_looped_task's nil/empty/render/flatten collapses, moved
    # verbatim out of it (issue #3445).
    private def skipped_looped_render_phase(task : Task, host : Host, inherited_when : String?, on_conditional : (-> Nil)?, loop_items : Array(JSON::Any)?, loop_vars_context : Hash(String, JSON::Any), task_skipped_no_log : Bool) : {SkippedLoopedOutcome?, Array(JSON::Any)?, Array(Array(Array(String)))}
      connection_host = host.name
      if loop_items.nil?
        # An undefined source leaves real's items None, so run() falls
        # through to _execute() and the conditional IS evaluated - then the
        # deferred loop error is dropped because the when: verdict is False.
        on_conditional.try &.call
        puts Krikri::Oneline.skip_line(connection_host, skipped_line_suffix_for(task, host, inherited_when, no_log: task_skipped_no_log)).colorize(:cyan)
        return {SkippedLoopedOutcome::FlatSkip, nil, [] of Array(Array(String))}
      end

      if loop_items.empty?
        puts Krikri::Oneline.skip_line(connection_host, Krikri::ResultDisplay.skip_line_suffix_empty_loop(no_log: task_skipped_no_log, has_changed: !debug_module?(task))).colorize(:cyan)
        register_skipped_loop_aggregate(task, host, [] of JSON::Any, inherited_when)
        return {SkippedLoopedOutcome::Registered, nil, [] of Array(Array(String))}
      end

      # The item render's fact-read probe, kept so the per-item label block
      # below can tell which items carry a tagged member: real labels every
      # skipped item too, and templating that label reads the member again.
      #
      # This display pass renders the items in the LOOP KEYWORD's own
      # templating operation, exactly like the executed path's render
      # (executor_loops' execute_looped_task): real templates the whole item
      # list in one templar call, whose shared deprecate tag keeps only the
      # FIRST fact access, so a container item whose several leaves each read
      # a fact prints ONE block - not one per leaf at each leaf's declaration
      # (issue #2477: adfinis.bareos_repository's bareos_repository_list holds
      # a dozen dict leaves reading ansible_distribution/ansible_os_family,
      # and every one of them printed its own block on the skip path while a
      # real run printed only the first, at bareos_repository_url's own
      # declaration).
      tagged_item_paths = [] of Array(Array(String))
      rendered = begin
        render_task_loop_items(task, host, loop_vars_context, loop_items, tagged_item_paths, take_tether: false, emit_when_error: false)
      rescue
        # Display-only pass (see the loop-source rescue above): a failed item
        # render falls back to the one-line skip, and the executed path
        # reports the real error.
        nil
      end
      # Display-only path: the payload-form twins (issue #3786) are not
      # carried here, only the rendered items are consumed.
      rendered_items = rendered.nil? ? nil : rendered[:items]
      if rendered_items.nil?
        on_conditional.try &.call
        puts Krikri::Oneline.skip_line(connection_host, skipped_line_suffix_for(task, host, inherited_when, no_log: task_skipped_no_log)).colorize(:cyan)
        return {SkippedLoopedOutcome::FlatSkip, nil, [] of Array(Array(String))}
      end
      # Same one-level flatten the executed loop applies (executor_loops).
      # Real never shows an unflattened element as an (item=...) label on
      # this skip path, and a source list that flattens to nothing
      # collapses to the bare "No items in the list" skip line (issue
      # #306, live-verified: with_items: ["{{ a | default([]) }}"] under a
      # when:-false block prints ONE bare skipping: line).
      if task.loop_kw.items_needs_flatten?
        rendered_items, tagged_item_paths = flatten_with_aligned_item_tags(rendered_items, tagged_item_paths)
        if rendered_items.empty?
          puts Krikri::Oneline.skip_line(connection_host, Krikri::ResultDisplay.skip_line_suffix_empty_loop(no_log: task_skipped_no_log, has_changed: !debug_module?(task))).colorize(:cyan)
          register_skipped_loop_aggregate(task, host, [] of JSON::Any, inherited_when)
          return {SkippedLoopedOutcome::Registered, nil, tagged_item_paths}
        end
      end

      # Real evaluates the inherited condition now - per item, before that
      # item's label - so its own block prints after the loop source's.
      {nil, rendered_items, tagged_item_paths}
    end

    # print_skipped_looped_task's per-item skip lines, moved verbatim
    # out of it (issue #3445).
    private def skipped_looped_items_phase(task : Task, host : Host, inherited_when : String?, on_conditional : (-> Nil)?, vars_context : Hash(String, JSON::Any), task_skipped_no_log : Bool, rendered_items : Array(JSON::Any), tagged_item_paths : Array(Array(Array(String)))) : SkippedLoopedOutcome
      connection_host = host.name
      # Real evaluates the inherited condition now - per item, before that
      # item's label - so its own block prints after the loop source's.
      on_conditional.try &.call
      # Only a loop_control.label needs the (expensive) per-item context;
      # without one the label is just the item's own Python repr.
      label_base_context = task.loop_kw.label ? build_vars_context(task, host) : nil
      # Real templates the skipped member's no_log: even when nothing shows
      # its label, so a deprecation that templating raises still prints
      # (the per-item label helper re-resolves it, but a zero-item loop
      # would otherwise never do so).
      resolve_task_no_log(task, vars_context)
      is_debug = debug_module?(task)
      # Real templates each item's loop_control.label even on this block-
      # skip path (the inherited when: is evaluated per item, then the
      # label for that item's result line), so a label that cannot render
      # warns here exactly as it does on the executed path and the item
      # keeps its raw value as its label. Skipped under no_log: the label
      # never renders there at all (an unrendered label could echo the
      # secret it hides). A raw-truthy no_log that resolves false censors
      # the item result too (see #skipped_loop_item_censored_label), which
      # likewise skips the label.
      rendered_items.each_with_index do |item, idx|
        item_no_log = task.no_log_raw_truthy? || resolve_loop_item_no_log(task, item, idx, rendered_items, vars_context, host)
        warn_skipped_no_log(task, vars_context)
        censored = skipped_loop_item_censored_label(task, vars_context)
        # Real labels the item it is about to display, and that render reads
        # a member ansible tagged as a deprecated fact's own value - so the
        # block lands here, between the previous item's line and this one's
        # (issue #2451: PeterMosmans.apache2's security-config loop sits in
        # a skipped block, so nothing but the label ever rendered its items,
        # and real still warned).
        emit_loop_item_label_fact_deprecation(task, loop_item_tagged_paths(task, host, idx, tagged_item_paths), vars_context) unless censored
        shown = censored || loop_item_display_label(task, item, idx, rendered_items, label_base_context, host)
        suffix = skipped_loop_item_suffix_for(task, inherited_when, item, idx, no_log: item_no_log, host_name: host.name)
        unless Krikri::Oneline.enabled?
          puts "skipping: [#{connection_host}] => (item=#{shown}) #{suffix}".colorize(:cyan)
        end
      end
      # Every item is condition-skipped here, so the trailing line is the
      # all-items-skipped aggregate, same as the executed loop path's
      # executed_count == 0 branch. Real's dump only carries "changed":
      # false for non-debug modules (see skip_line_suffix_all_skipped).
      puts Krikri::Oneline.skip_line(connection_host, Krikri::ResultDisplay.skip_line_suffix_all_skipped(changed: !is_debug, no_log: task_skipped_no_log)).colorize(:cyan)
      register_skipped_loop_aggregate(task, host, rendered_items, inherited_when)
      SkippedLoopedOutcome::Registered
    end

    # The registered result of a looped task a when:-false BLOCK skipped
    # once its loop source resolved: real records EVERY item in the loop
    # aggregate's `results` (each the ordinary per-item conditional skip
    # dict, carrying the block's clause as false_condition), so a later
    # `loop: "{{ registered.results }}"` iterates them and prints one
    # skipping line per item - registering the flat conditional skip
    # here left that downstream loop with zero items and a single bare
    # skipping line where real prints one per item (issue #1733). An
    # empty (or flattening-to-empty) source registers the distinct
    # "No items in the list" aggregate instead.
    private def register_skipped_loop_aggregate(task : Task, host : Host, items : Array(JSON::Any), inherited_when : String?) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?

      aggregate = {} of String => JSON::Any
      if items.empty?
        aggregate["skipped"] = JSON::Any.new(true)
        aggregate["skip_reason"] = JSON::Any.new("No items in the list")
        aggregate["skipped_reason"] = JSON::Any.new("No items in the list")
        aggregate["results"] = JSON::Any.new([] of JSON::Any)
        Krikri::ResultDisplay.mark_deprecated_skipped_reason("No items in the list")
      else
        entries = items.map_with_index { |item, idx| JSON::Any.new(loop_item_skip_result(task, item, idx, inherited_when, host_name: host.name)) }
        aggregate["skipped"] = JSON::Any.new(true)
        aggregate["msg"] = JSON::Any.new("All items skipped")
        aggregate["results"] = JSON::Any.new(entries)
      end
      ResultShape.normalize_registered!(aggregate, loop_results: true)
      store_registered_var(host, register_name, JSON::Any.new(aggregate))
      @hv_generation += 1
    end

    # The -v dump appended to a when:-false skipped line. Real keys the
    # shape on the MODULE, not on how the skip happened: a debug: skip's
    # displayed dump is just {false_condition[, item]}, while every other
    # module's is the full cleaned skip result - changed, skip_reason,
    # false_condition, plus ansible_loop_var + the item for loop items
    # (live-verified vs 2.21.6 across debug/fail/set_fact/assert/file/
    # command/include_tasks/include_role). A meta: child gets real's own
    # meta dump - msg/skip_reason naming the action and what was NOT done
    # (see meta_skip_dump).
    #
    # *index_var_name*/*index* are the caller's loop position, when it has
    # one: real's per-item export adds loop_control.index_var's pair, which
    # starts with ansible_index_var (live-verified vs 2.21.6).
    private def skipped_line_suffix_for(task : Task, host : Host, inherited_when : String?, item : JSON::Any? = nil, index_var_name : String? = nil, index : Int32? = nil, no_log : Bool = false) : String
      if no_log
        return Krikri::ResultDisplay.no_log_censored_suffix(debug_module?(task) ? nil : false)
      end
      if task.module_name == Task::META_MODULE
        meta_skip_dump(task, host)
      elsif debug_module?(task)
        Krikri::ResultDisplay.skip_line_suffix(inherited_when, item)
      else
        Krikri::ResultDisplay.skip_result_suffix(Krikri::ResultDisplay.skipped_result_dump(inherited_when), item, loop_var_for(task, host.name), index_var_name, index)
      end
    end

    # The meta: actions whose when: real REJECTS outright ("... task does
    # not support when conditional" warning, the task then simply runs -
    # never evaluated, so it cannot skip or fail, and printing NO skipping
    # line at all; live-verified vs 2.21.6 for noop/refresh_inventory/
    # reset_connection at task level, inside a when:-false block, and
    # through an inherited block:/role when:).
    # The actions real's _execute_meta never evaluates a `when:` for.
    # noop/refresh_inventory/reset_connection additionally WARN about it
    # (see meta_warns_unsupported_when?); role_complete has no conditional
    # branch at all in real, so its when: is silently ignored - it is not
    # one of the three that warn (issue #2633).
    private def meta_ignores_when?(task : Task) : Bool
      case task.meta_action
      when "noop", "refresh_inventory", "reset_connection", "role_complete" then true
      else                                                                       false
      end
    end

    # Whether this (task, host) is the run_once-shaped action's single
    # dispatch (see meta_per_host_dispatch?): true for the first caller,
    # nil-add for every later host.
    private def first_meta_dispatch?(task : Task) : Bool
      @meta_once_dispatched.add?(task)
    end

    # Real's _cond_not_supported_warn list - exactly the three actions
    # whose strategy branch warns instead of evaluating the conditional.
    private def meta_warns_unsupported_when?(task : Task) : Bool
      case task.meta_action
      when "noop", "refresh_inventory", "reset_connection" then true
      else                                                      false
      end
    end

    # Real's `_cond_not_supported_warn` (strategy/__init__.py's
    # _execute_meta), raised for exactly the actions meta_ignores_when?
    # names, before the action runs and before anything is evaluated:
    # `"<action> task does not support when conditional"`. Live-verified
    # vs 2.21.6 that a when:-FALSE `meta: noop` still warns (the
    # conditional is never evaluated at all, so no skipping line
    # follows), that a meta: child of a when:-false BLOCK warns through
    # the block's inherited condition - which arrives as *inherited_when*
    # there, since a false block hands its clause down at skip time
    # rather than merging it into the child's own when_condition - and
    # that `when: []` on its own does not (real tests `task.when` for
    # truthiness). Display dedupes the line, so two hosts or two such
    # tasks print it once (issue #1003).
    #
    # The two sources are tested SEPARATELY rather than falling back from
    # one to the other: real extends the child's `when` list with the
    # block's clause, so a child whose own `when: []` contributes nothing
    # still has the block's entry and warns (live-verified vs 2.21.6 - it
    # is the resulting list real tests for truthiness, not either source).
    private def warn_meta_when_unsupported(task : Task, inherited_when : String? = nil) : Nil
      action = task.meta_action
      return unless action && meta_warns_unsupported_when?(task)
      own = task.when_condition
      own_present = own ? !own.strip.empty? : false
      inherited_present = inherited_when ? !inherited_when.strip.empty? : false
      return unless own_present || inherited_present

      ResultDisplay.emit_display_warning("#{action} task does not support when conditional")
    end

    # The "msg"/"skip_reason" pair real's skipped meta: result carries -
    # every conditional-capable action names itself under "msg" and says
    # what was NOT done under "skip_reason" (live-verified vs 2.21.6 for
    # all of them; end_host's msg uniquely carries the lowercase
    # "evaluated to false" sentence). nil for a shape without a known
    # pair (an unrecognized action, which never gets this far).
    private def meta_skip_shape(task : Task, host : Host) : {String, String}?
      case task.meta_action
      when "flush_handlers"
        {"flush_handlers", "flush_handlers conditional evaluated to False, not running handlers for #{host.name}"}
      when "end_play"
        {"end_play", "end_play conditional evaluated to False, continuing play"}
      when "end_host"
        {"end_host conditional evaluated to false, continuing execution for #{host.name}",
         "end_host conditional evaluated to False, continuing execution for #{host.name}"}
      when "clear_facts"
        {"clear_facts", "clear_facts conditional evaluated to False, not clearing facts and fact cache for #{host.name}"}
      when "clear_host_errors"
        {"clear_host_errors", "clear_host_errors conditional evaluated to False, not clearing host error state for #{host.name}"}
      when "end_batch"
        {"end_batch", "end_batch conditional evaluated to False, continuing current batch"}
      when "end_role"
        {"end_role", "end_role conditional evaluated to False, continuing role #{task.role_name} for #{host.name}"}
      end
    end

    # The -v dump real appends to a skipped meta: line - the whole cleaned
    # result, whose "changed": false the old hand-built dump omitted
    # (issue #2633).
    private def meta_skip_dump(task : Task, host : Host) : String
      return "" unless RunOptions.verbosity >= 1
      shape = meta_skip_shape(task, host)
      return Krikri::ResultDisplay.skip_line_suffix(task.when_condition) unless shape
      msg, reason = shape
      json_dump = {
        "changed"     => JSON::Any.new(false),
        "msg"         => JSON::Any.new(msg),
        "skip_reason" => JSON::Any.new(reason),
      }
      " => #{Krikri::ResultDisplay.dump_suffix(JSON::Any.new(json_dump))}"
    end

    # Real's `META: <header>` annotation - display.vv, so -vv and above,
    # and the default stdout callback's line only (oneline has no verbose
    # rendering). The header is the action's own msg, or the skip_reason
    # when its `when:` skipped it (issue #2633).
    private def emit_meta_annotation(header : String) : Nil
      return unless RunOptions.verbosity >= 2
      return if Krikri::Oneline.enabled?
      puts "META: #{header}"
    end

    # The msg real's _execute_meta records for an action that RAN - its
    # per-action "msg" (or the leftover action name for the branches that
    # never reassign it), which is exactly what its META: vv line prints.
    private def meta_action_message(task : Task, host : Host) : String
      case task.meta_action
      when "flush_handlers"    then "triggered running handlers for #{host.name}"
      when "refresh_inventory" then "inventory successfully refreshed"
      when "clear_facts"       then "facts cleared"
      when "clear_host_errors" then "cleared host errors"
      when "end_batch"         then "ending batch"
      when "end_play"          then "ending play"
      when "end_host"          then "ending play for #{host.name}"
      when "end_role"          then "ending role #{task.role_name} for #{host.name}"
      when "reset_connection"  then "reset connection"
      when "noop"              then "noop"
      else                          (task.meta_action || "None")
      end
    end

    private def debug_module?(task : Task) : Bool
      task.module_name == "debug" || task.module_name.ends_with?(".debug")
    end

    # The -v dump appended to a when:-false skipped LOOP ITEM line: the
    # same module-keyed rule as skipped_line_suffix_for, with the loop
    # bindings - a debug: item shows {false_condition, [loop_var:] item
    # [, index_var: idx]}, any other module shows the full cleaned
    # per-item skip result (the exact dict the register path builds via
    # loop_item_skip_result, minus the private flags skip_result_suffix
    # strips). Shared by the skipped-block printer and the executed
    # loop's own aggregation.
    private def skipped_loop_item_suffix_for(task : Task, when_text : String?, item : JSON::Any, idx : Int32, no_log : Bool = false, host_name : String? = nil) : String
      if no_log
        return Krikri::ResultDisplay.no_log_censored_suffix(debug_module?(task) ? nil : false)
      end
      if debug_module?(task)
        Krikri::ResultDisplay.skip_line_suffix_debug(when_text, item, idx, loop_var_for(task, host_name), index_var_for(task, host_name))
      else
        Krikri::ResultDisplay.skip_result_suffix(JSON::Any.new(loop_item_skip_result(task, item, idx, when_text, host_name: host_name)), item, loop_var_for(task, host_name))
      end
    end

    # Loop-item safety by VALUE, not by name (see UnsafeValues' own
    # comment): when the task's own loop SOURCE is a DIRECT reference to an
    # execution-resolved (unsafe) root, the values the loop yields are
    # already rendered data by the time they reach the per-item pass -
    # that pass would be their SECOND render, and rendering data-derived
    # text is exactly the controller code-execution hole the taint closes
    # (ansible-core marks such items AnsibleUnsafe and never
    # re-templates them). Callers therefore skip the per-item pass for
    # such loops and instead mark the resulting item VALUES in the
    # UnsafeValues exact-text registry, so every later re-render
    # (`msg: "{{ item }}"`, a module arg, a when:) is refused on the value
    # itself. Taint lives on the data, never on the `item` name: a name
    # taint cannot distinguish the values a hostile result produced from
    # the author-written template text that PRODUCED an item, and
    # suppressing the first render of author text is wrong.
    #
    # "Direct reference" is deliberately narrow AND whole-source only: the
    # source must be template-expression ONLY (a single `{{ ... }}` span
    # with no author literal text around it - `{{ r.stdout_lines }}`,
    # `{{ hostvars[...].r.y }}`, `{{ r.x | map('upper') | list }}`),
    # collected from the whole-source loop templates only. The literal
    # elements of a loop LIST are author template text whose render is
    # the items' first and only render - they are never taint sources,
    # whatever they reference (see loop_source_expressions). Hostile
    # content that flows INTO such a rendered item stays verbatim anyway
    # through the value-level UnsafeValues registry and mark_derived.
    private def loop_items_derive_from_unsafe_data?(task : Task, host_name : String) : Bool
      # A generic `with_<lookup>:` loop's items ARE lookup results (a
      # command's stdout for with_lines, a URL body for with_url) -
      # Ansible marks every lookup result unsafe, so they are data, never
      # template text: rendering them ran `{{ lookup('pipe', ...) }}` that
      # a with_lines command merely printed.
      return true if task.loop_kw.lookup_plugin
      referenced = Set(String).new
      loop_source_expressions(task).each do |source|
        next unless inner = direct_reference_expression(source)
        inner.scan(/[A-Za-z_][A-Za-z0-9_]*/).each { |match| referenced.add(match[0]) }
      end
      return false if referenced.empty?
      referenced.any? { |name| VarSubstitutor.resolved_var_name?(host_name, name) }
    end

    # The task's whole-source loop template strings - everything EXCEPT
    # the literal elements of a loop list. A loop list's elements are
    # author template text (`"{{ paths | flatten }}"`,
    # `"{{ r.stdout }}"`, `"{{ ansible_os_family }}.yml"`) whose render
    # is the item's first and only render; only a WHOLE source that is
    # itself one bare direct reference (`loop: "{{ r.stdout_lines }}"`)
    # yields items that are already-rendered unsafe data.
    private def loop_source_expressions(task : Task) : Array(String)
      sources = [] of String
      if loop_template = task.loop_kw.template
        sources << loop_template
      end
      task.loop_kw.fileglob.try(&.each { |source| sources << source })
      task.loop_kw.file.try(&.each { |source| sources << source })
      task.loop_kw.first_found.try(&.each { |source| sources << source })
      task.loop_kw.first_found_paths.try(&.each { |source| sources << source })
      task.loop_kw.nested_sources.try(&.each { |source| sources << source })
      task.loop_kw.together_sources.try(&.each { |source| sources << source })
      task.loop_kw.filetree.try(&.each { |source| sources << source })
      # loop_kw.flattened's sources keep their YAML shape; only the string
      # ones are template source (a literal nested list is data).
      task.loop_kw.flattened.try(&.each do |source|
        if str = source.as_s?
          sources << str
        end
      end)
      if subelements_list = task.loop_kw.subelements_list
        sources << subelements_list
      end
      sources
    end

    # Publishes the final loop-item values of an unsafe-derived loop into
    # the value-level registry: any brace-bearing string in them is
    # verbatim data from here on, refused a re-render on every evaluation
    # path - the value-level replacement for the retired `item`-name
    # taint (see loop_items_derive_from_unsafe_data? and UnsafeValues).
    private def mark_unsafe_loop_items(items : Array(JSON::Any)) : Nil
      items.each { |item| UnsafeValues.mark_value(item) }
    end

    # *unsafe*: REMOVED - taint never suppresses a render. Loop items
    # taken from a whole-source direct reference to execution-resolved
    # data (see loop_items_derive_from_unsafe_data?) are skipped at the
    # call site (that pass would be their second render) and the resulting
    # values are marked in UnsafeValues instead; every item this method IS
    # called on is author-template text receiving its first render, with
    # hostile content inside it held verbatim by the UnsafeValues gates.
    # *path* is where in the loop item this value sits, so a tagged fact
    # value's own read can be traced back to the member holding it (see
    # VarSubstitutor.with_fact_read_probe).
    private def deep_render_item(item : JSON::Any, vars_context : Hash(String, JSON::Any), host_name : String, depth : Int32 = 0, strict : Bool = true, path : Array(String) = [] of String) : JSON::Any
      return item if depth > 10
      case raw = item.raw
      when Hash
        deep_render_hash_phase(raw, vars_context, host_name, strict, path)
      when Array
        deep_render_array_phase(raw, vars_context, host_name, strict, path)
      when String
        deep_render_string_phase(item, raw, vars_context, host_name, depth, strict, path)
      else
        item
      end
    end

    # deep_render_item's Hash branch, moved verbatim out of it (issue #3445).
    private def deep_render_hash_phase(raw : Hash, vars_context : Hash(String, JSON::Any), host_name : String, strict : Bool, path : Array(String)) : JSON::Any
      rendered = raw.each_with_object({} of String => JSON::Any) do |(key, value), acc|
        rendered_value = deep_render_item(value, vars_context, host_name, strict: strict, path: path + [key])
        # Ansible drops a loop item's key whose value is omit (issue
        # #664: xanmanning.k3s items print as {'name': ...} with no
        # `path`, so `item.path is defined` is False), rather than
        # keeping the marker as the value.
        next if rendered_value.as_s? == OMIT_SENTINEL
        acc[key] = rendered_value
      end
      JSON::Any.new(rendered)
    end

    # deep_render_item's Array branch, moved verbatim out of it (issue #3445).
    private def deep_render_array_phase(raw : Array, vars_context : Hash(String, JSON::Any), host_name : String, strict : Bool, path : Array(String)) : JSON::Any
      # Same finalization rule as the Hash branch above: an Omit member
      # drops out of the list holding it, so a nested list item loses it
      # too (live-verified vs ansible-core 2.21.6: `loop: [["{{ 'a' if
      # false else omit }}", "b"]]` iterates `['b']`, issue #2470).
      rendered_members = [] of JSON::Any
      raw.each_with_index do |value, index|
        rendered_member = deep_render_item(value, vars_context, host_name, strict: strict, path: path + [index.to_s])
        next if rendered_member.as_s? == OMIT_SENTINEL
        rendered_members << rendered_member
      end
      JSON::Any.new(rendered_members)
    end

    # deep_render_item's String branch, moved verbatim out of it (issue #3445).
    private def deep_render_string_phase(item : JSON::Any, raw : String, vars_context : Hash(String, JSON::Any), host_name : String, depth : Int32, strict : Bool, path : Array(String)) : JSON::Any
      return UnsafeValues.with_native_type(item) if UnsafeValues.verbatim?(raw)
      # A block-tag-only item (`"{% if x %}a{% else %}[]{% endif %}"`,
      # wangsha.ansible_role_lynis) is templated by Ansible like any
      # other loop-source string, so it must reach the renderer too.
      return item unless raw.includes?("{{") || raw.includes?("{%")

      # A raw value that's *exactly* one bare `{{ variable }}` span (no
      # surrounding text, no filter chain) resolves to the variable's
      # own native JSON type - matching Ansible's own templating,
      # which preserves the referenced value's type when the whole
      # input is a single expression, only falling back to string
      # concatenation for partial/mixed text. The general `substitute`
      # path below always stringifies (it has to - the general case
      # can mix literal text with an expression): a whole-span native
      # value must stay native (e.g. an int 0 reaching a
      # `default(500, true)` filter), not collapse to its string form.
      stripped = raw.strip
      # The span must also be the WHOLE value: whitespace beside it is
      # literal text to real's templar, which then hands back the
      # rendered TEXT, so the item stays a str even when the referenced
      # name holds a list (live-verified vs ansible-core 2.21.6, issue
      # #2493: hspaans.fd's `with_items: - "{{ fd_directories }} "`
      # over the empty default iterates the str "[] ", and its
      # `item.path` fails "object of type 'str' has no attribute
      # 'path'" where the stripped check flattened the loop away).
      # Rerender.whole_span_exact? is that whole-value rule, including
      # Jinja's own single trailing-newline drop.
      if VariableSubstitutor::Rerender.whole_span_exact?(raw)
        if result = deep_render_whole_span_phase(stripped, vars_context, host_name, depth, strict, path)
          return result
        end
      end

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host_name)
      # strict: true - Ansible templates the loop-source list itself
      # with module-arg (strict-undefined) semantics BEFORE any iteration
      # runs (igor_nikiforov.etcd: `loop: ["{{ etcd_conf_dir }}/certs",
      # "{{ etcd_config['data-dir'] }}"]` on a dict missing that key
      # fails the task with "object of type 'dict' has no attribute
      # 'data-dir'" - live-verified - where this engine used to render
      # the literal string "undefined" and run the whole play to
      # completion, rc=0, mkdir-ing directories named "undefined").
      # Callers that can't safely propagate the failure pass strict:
      # false (see each site's own comment).
      rendered_item = substitutor.substitute(raw, strict: strict)
      # Same observed ansible behaviour as JinjaRenderer#
      # rerender_string_value (GitHub issue #388): a template that
      # produces ZERO output nodes - block tags/comments only, no literal
      # text, no `{{ }}` spans - renders to None in real ansible, not "";
      # span-sourced emptiness (`{{ '' }}{{ '' }}`) stays the string "".
      return VariableSubstitutor::Rerender.rendered_value(raw, rendered_item)
    end

    # deep_render_string_phase's whole-span expression handling, moved
    # verbatim out of it (issue #3445). Returns nil when the generic
    # substitute path below should run instead.
    private def deep_render_whole_span_phase(stripped : String, vars_context : Hash(String, JSON::Any), host_name : String, depth : Int32, strict : Bool, path : Array(String)) : JSON::Any?
      expression = VarSubstitutor.whole_span_expression(stripped)
      # Ansible templates the loop-source list with module-arg
      # strict-undefined semantics (see the substitute call's own
      # comment at the bottom of this method), and that strictness
      # has to reach the nested re-templating of a referenced
      # variable's OWN value too (issue #421, ansibleguy.infra_mariadb:
      # a literal loop: item `{{ MARIADB_CONFIG.config.path_base }}`
      # whose MARIADB_CONFIG value is `combine(default_mariadb,
      # mariadb)` with `mariadb` set nowhere - real fails THIS task
      # with "'mariadb' is undefined", live-verified; the bare
      # lenient VariableLookup below collapsed the undefined combine
      # argument to null, handed back the default path, and the
      # looped task ran whole past Ansible's hard stop). Entering a
      # strict span lets Rerender.whole_span_structured's existing
      # probe render the value strictly, which raises on exactly the
      # consumed-undefined shape while `| default(...)` tolerations
      # stay silent; a `when:` that skips the task still wins over
      # it (render_loop_items_strict_or_raise's rescue).
      native = begin
        VarSubstitutor.enter_strict_span if strict
        VarSubstitutor.note_bare_fact_reference(expression, vars_context, path)
        VariableSubstitutor::VariableLookup.new(vars_context).resolve(expression)
      ensure
        VarSubstitutor.exit_strict_span if strict
      end
      # Audit pass (2026-08-11, following the ansible-vault/
      # prometheus/grafana rounds finding 5 independent copies of
      # this exact bug): a variable whose own raw value is itself
      # still unrendered Jinja (a role default computed from
      # another default) must NOT be returned directly here - that
      # would hand back the literal, unparsed "{{ ... }}" text as
      # the loop item's "native" value.
      if native
        return deep_render_resolved_string_item(native, expression, host_name, vars_context, depth, strict, path)
      end

      # `native` is nil here for anything past a bare/dotted
      # reference - notably a filter chain (`{{ some_list | flatten
      # }}`), which #resolve doesn't attempt at all. Falling straight
      # to the generic #substitute path below would stringify a
      # list/dict-valued filter result the same way it stringifies
      # everything else, losing its native type exactly like the
      # bare-reference case above already guards against. Evaluate
      # it through the filter-chain evaluator instead and re-parse
      # the result as JSON when it looks like a list/dict - mirrors
      # resolve_loop_template's own filter-chain fallback
      # (expression_evaluator_for + parse_list_result): a filtered
      # list must stay a real Array so `with_items:`'s one-level
      # flatten (which only unwraps an actual Array) fires.
      if evaluated = deep_render_filter_chain_phase(expression, vars_context, strict)
        return evaluated
      end
      nil
    end

    # deep_render_string_phase's resolved bare-reference item, moved verbatim
    # out of it (issue #3445).
    private def deep_render_resolved_string_item(native : JSON::Any, expression : String, host_name : String, vars_context : Hash(String, JSON::Any), depth : Int32, strict : Bool, path : Array(String)) : JSON::Any
      # A loop item that is exactly one bare `{{ name }}` reference
      # hands back *name*'s own stored value, and the render here is
      # the lazy one ansible-core performs at that moment - so a
      # top-level fact read inside it deprecates at that value's own
      # declaration, not at the loop keyword's line. This pathway
      # resolves the name directly (VariableLookup, no engine-side
      # variable preparation), so the value has to be registered here
      # or the read is attributed to an enclosing loop-source
      # container whose leaves cannot place it (jgeusebroek.mariadb's
      # `mariadb_python_client: "{% if ansible_distribution_major_version
      # ... %}"`, issue #1219). Only a plain name is registered: a
      # dotted/indexed reference renders a nested LEAF, whose own
      # declaration this record cannot name.
      ref = expression
      if ref.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) &&
         (native_text = native.raw.as?(String)) &&
         (native_text.includes?("{{") || native_text.includes?("{%") || native_text.includes?("{#"))
        VarSubstitutor.push_preparing_var(host_name, ref, native_text, native)
        begin
          return render_resolved_loop_item(native, vars_context, host_name, depth, strict, path)
        ensure
          VarSubstitutor.pop_preparing_var
        end
      end
      render_resolved_loop_item(native, vars_context, host_name, depth, strict, path)
    end

    # deep_render_string_phase's filter-chain evaluation, moved verbatim out
    # of it (issue #3445). Returns nil when the generic substitute path below
    # should run instead.
    private def deep_render_filter_chain_phase(expression : String, vars_context : Hash(String, JSON::Any), strict : Bool) : JSON::Any?
      begin
        # Same deferred filter_plugins trigger as the bridge entries -
        # this filter-chain eval hands the bare expression straight to
        # the engine and bypasses JinjaRenderer's parse-level gate, so
        # the span text decides here (issue #307).
        Krikri::PythonFilterRunner.scan_for_filter_expression(
          expression, vars_context["playbook_dir"]?.try(&.as_s?)
        )
        # Through JinjaRenderer (which evaluates against the lazy
        # JinjaVarResolver scope) rather than KrikriJinja's
        # evaluate_expression: that API converts the whole vars hash
        # eagerly, so a variable whose own stored value is unrendered
        # Jinja reached the chain as literal text - `{{
        # uwsgi_emperor_tyrant | bool }}` on cchurch.uwsgi's
        # `uwsgi_emperor_tyrant: "{{ (uwsgi_install == 'pip') | bool }}"`
        # coerced the template text itself (printing a spurious
        # "coerced invalid value" deprecation) and answered False for
        # every install method, where real renders the value first
        # (issue #1516).
        evaluated = VariableSubstitutor::JinjaRenderer.evaluate_structured(
          expression, vars_context, strict: strict
        )
        # A bool result stays a real bool for the same reason: the
        # stringified "True" would later fail a strict `when: item`
        # / `when: fact_set_from_item` where ansible's native-typed
        # loop item passes (live-verified, issue #469).
        # Ansible also types the other native scalars itself: a
        # whole-span `{{ httpd_ssl_port | default(omit) }}` binds a
        # real int, so the stringified "443" showed up in buluma.
        # httpd's seport result where real prints 443 (issue #2065).
        return evaluated if evaluated && !evaluated.as_s?
      rescue ex
        # Only a known render/template/parse failure means "this is not a
        # structured list/dict value" - fall through to the generic path
        # below unchanged; a programming error must not be swallowed here.
        raise ex unless render_failure?(ex)
      end
      nil
    end

    # Renders the value a loop item's bare `{{ name }}` reference resolved
    # to (see #deep_render_item), keeping its native type.
    private def render_resolved_loop_item(native : JSON::Any, vars_context : Hash(String, JSON::Any), host_name : String, depth : Int32, strict : Bool, path : Array(String) = [] of String) : JSON::Any
      if (raw2 = native.raw).is_a?(String) && raw2.includes?("{{")
        # RECURSE (round165: buluma.confluence) rather than
        # falling through to the generic #substitute path below,
        # which always stringifies - correct for exactly ONE
        # level of indirection (`role_var: "{{ inner_var }}"`,
        # the common case), but a SECOND level (a var resolving to another
        # unrendered "{{ }}" string) needs another #deep_render_item pass
        # to preserve the final dict's native Hash type instead of
        # collapsing it to a JSON-text STRING.
        # confluence: `loop: ["{{ confluence_download }}", "{{
        # postgresql_jdbc_download }}"]` (a real 2+-element loop -
        # a SINGLE-element array of one bare `{{ }}` expression
        # takes an entirely different, already-correct path via
        # #find_loop_template's own single-element special case,
        # which is why this only ever surfaced with 2+ items) -
        # `item` ended up bound to the STRINGIFIED dict text
        # instead of a real Hash, so `item.checksum` (a genuine
        # nested-hash dotted lookup) correctly reported
        # "undefined" against a value that was never actually a
        # Hash to begin with.
        return deep_render_item(JSON::Any.new(raw2), vars_context, host_name, depth + 1, strict: strict, path: path)
      end
      # A plain VARIABLE reference resolving to a container whose
      # string leaves are still unrendered templates (the real
      # shape behind issue 245: `envfiles_list: ["{{ _
      # envfile_default }}"]`, _envfile_default in vars/main.yml
      # holding `path: "{{ envfile_path_default }}"`) handed the
      # stored value back EXACTLY as written - the loop item was
      # bound with literal `{{ x }}` text where ansible-core's own
      # loop-source templating has every nested leaf RENDERED
      # before iteration (real's item header prints
      # item={'path': '/etc/environment', ...}). Rerendering those
      # leaves with the same engine-side recursive pass variable
      # preparation uses keeps the resolved container's native
      # type; a side-effecting leaf still runs exactly once (the
      # pass evaluates each leaf itself, never via substitute's
      # re-render probe twice). With strict: false such a leaf
      # keeps its raw form instead of failing, matching this
      # method's pre-existing leniency for mixed-text leaves.
      VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
        native,
        VarSubstitutor.new(vars: vars_context, host_name: host_name),
        defer_unresolved: !strict,
      )
    end

    # Substitute variables in task parameters
    private def inline_copy_source_content(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false, substitutor : VarSubstitutor? = nil) : Hash(String, String) | JSON::Any
      return params unless task.module_name == "ansible.builtin.copy"
      return params if remote_src_param?(params)

      # An explicit None content (`content:` with no value, or a whole-span
      # null template) must NOT be swallowed by the src inliner: real's
      # content is None there, so the SRC path runs with the task's own
      # src untouched (live-verified vs 2.21.6, issue #20) - an inlined
      # content would silently turn the task into a content copy. An
      # ABSENT content keeps inlining (the small-src optimization).
      return params if (inline_content = params["content"]?) && inline_content == Krikri::NONE_SENTINEL
      src_value = params["src"]?
      src_value = "" if src_value == Krikri::NONE_SENTINEL
      return params unless src_value && Krikri.python_param_truthy?(src_value)
      src = src_value
      resolve_result, params, src, local_connection = inline_copy_resolve_phase(task, params, src, host, vars_context, context_first)
      return resolve_result if resolve_result
      exist_result, is_directory = inline_copy_existence_phase(params, src, host, vars_context, local_connection)
      return exist_result if exist_result
      return params if is_directory && local_connection
      return stage_directory_copy_source(params, src, host, vars_context) if is_directory
      size = inline_copy_size_phase(src)
      return controller_missing_copy_result(src, [] of String) unless size
      vault_result = inline_copy_vault_phase(params, src, host, vars_context, size, task, substitutor)
      return vault_result if vault_result
      inline_copy_plain_phase(params, src, size, host, vars_context, task, substitutor)
    end

    # inline_copy_source_content's src resolution, moved verbatim out
    # of it (issue #3445). Returns {early_result, params, src, local_connection}.
    private def inline_copy_resolve_phase(task : Task, params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool) : {(Hash(String, String) | JSON::Any)?, Hash(String, String), String, Bool}
      # Ansible's copy action plugin resolves a relative src through
      # _find_needle (the role/task/playbook dwim stack, see
      # NeedleLookup). krikri only ever looked at absolute paths
      # here, so a playbook-relative `src: files/m4-tree/` reached the
      # plugin binary unresolved and failed on the target with "Source
      # file not found" (found live via modules_data.yml). Resolve it
      # against that same search, then rewrite src to the
      # absolute controller path so every downstream check (existence,
      # size, vault decrypt, directory staging) sees the real file.
      #
      # The resolution (and the missing-src failure) applies on a LOCAL
      # connection too: the target IS the controller there, so Ansible's
      # action plugin still fails a src: that exists nowhere with its
      # controller-side wording (not the plugin binary's own
      # "Source file not found" msg).
      local_connection = PluginManager.local_connection?(host, vars_context, context_first: context_first)
      # A leading `~` takes _find_needle's absolute branch: unfrackpath
      # expands it for the existence check, while a miss still reports the
      # literal `~` source with no searched list (live-verified vs 2.21.6).
      relative_src = !src.starts_with?('/') && !src.starts_with?('~')
      lookup = controller_src_lookup(task, src)
      if relative_src
        # Search EXACTLY the candidate list Ansible's _find_needle
        # searches (NeedleLookup.candidates - the same list the not-found
        # error reports), so the "Searched in:" list can never name a path
        # the lookup never actually opened. The search used to run over a
        # hand-picked roots list (role files/, task dir, playbook dir, cwd)
        # while the error listed the full dwim stack - so a candidate the
        # error itself advertised was never tried (path_dwim_relative_stack's
        # <role_root>/<src> entry included).
        if found_src = lookup.resolved
          src = File.expand_path(found_src)
          params = params.dup
          params["src"] = src
        else
          # Ansible's _find_needle miss on the controller - a relative src,
          # so the failure carries the full Searched-in list.
          return {controller_missing_copy_result(lookup.src, lookup.candidates), params, src, local_connection}
        end
      elsif found_src = lookup.resolved
        if src.starts_with?('~')
          src = File.expand_path(found_src)
          params = params.dup
          params["src"] = src
        end
        return {params, params, src, local_connection} if local_connection
      elsif local_connection
        # Absolute src on a local connection: the controller-side
        # existence check IS the whole story (same filesystem), so a
        # miss fails here with Ansible's wording instead of reaching the
        # plugin binary. An absolute src builds no searched-paths list
        # in real (its absolute lookup branch never populates one).
        return {controller_missing_copy_result(lookup.src, [] of String), params, src, local_connection}
      end

      {nil, params, src, local_connection}
    end

    # inline_copy_source_content's existence/directory probe, moved
    # verbatim out of it (issue #3445).
    private def inline_copy_existence_phase(params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any), local_connection : Bool) : {(Hash(String, String) | JSON::Any)?, Bool}
      # Ansible's copy action plugin fails the task on the
      # CONTROLLER before anything runs when src: names a file that
      # doesn't exist there ("Could not find or access '<src>' on the
      # Ansible Controller.") - including under --check, which reports
      # failed=1 on every host. Previously a missing src silently fell
      # through (the size check below returned params unchanged), the
      # plugin ran in check mode with nothing to compare, and the task
      # reported a green ok - a check-mode run that should have
      # hard-failed came out fully green.
      # A src the stat itself refuses (EACCES on a parent, a NUL byte)
      # is not a directory: the size probe below then reports it missing.
      is_directory = begin
        Dir.exists?(src)
      rescue File::Error | ArgumentError
        false
      end
      # Ansible's copy action plugin only stages a src: onto a REMOTE
      # target (copy.py's _copy_file/_transfer_file run through the
      # connection plugin). On a local connection the copy module already
      # runs on the controller, so src: is readable exactly where it is -
      # a directory copy must not open an SSH connection to this host. It
      # did before, and hung until the run deadline on a host whose
      # localhost:22 accepted TCP but never completed the handshake
      # (issue #2827); --check must not stage either, since real returns
      # changed without transferring anything there.
      return {params, is_directory} if is_directory && local_connection
      {nil, is_directory}
    end

    # inline_copy_source_content's size probe, moved verbatim out of it (issue #3445).
    private def inline_copy_size_phase(src : String) : Int64?
      size = begin
        File.size(src)
      rescue File::Error | ArgumentError
        nil
      end
      size
    end

    # inline_copy_source_content's vault handling, moved verbatim out
    # of it (issue #3445). Returns nil to fall through to the plain path.
    private def inline_copy_vault_phase(params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any), size : Int64, task : Task? = nil, substitutor : VarSubstitutor? = nil) : Hash(String, String) | JSON::Any?
      # Ansible's `copy:` auto-decrypts a vault-armored src on the
      # CONTROLLER before transfer (decrypt: true is the default;
      # decrypt: false keeps the ciphertext) - without this the
      # ciphertext was uploaded verbatim, i.e. krikri behaved like
      # decrypt: false on every run. A Vault::Error (missing/wrong
      # password) propagates, matching every other maybe_decrypt call
      # site: it aborts via krikri-playbook.cr's top-level rescue with
      # the clear decrypt-failure message.
      # Ansible's loader reads src for the vault check before anything else,
      # so an unreadable src fails here with the loader's read error.
      vaulted = begin
        copy_decrypt_enabled?(params) && vault_encrypted_file?(src)
      rescue ex : IO::Error
        return controller_unreadable_result(src, ex)
      end
      if vaulted
        decrypted = Vault.maybe_decrypt(File.read(src))
        # An oversized decrypted file - or a decrypted plaintext that is
        # itself binary (e.g. a vaulted keyring, which JSON-transported
        # content: would mangle the same way a plaintext binary src is
        # mangled) - takes the byte-safe SCP staging path: the decrypted
        # bytes are written to a scratch file NAMED AFTER the original
        # src so the basename-derived behavior downstream (dest-is-
        # directory appending, the checksum-first match) still sees the
        # real name.
        if size > INLINE_COPY_MAX_BYTES || !decrypted.valid_encoding?
          tmpdir = File.join(Dir.tempdir, "krikri-copy-vault-#{Random::Secure.hex(8)}")
          Dir.mkdir_p(tmpdir, 0o700)
          staged = File.join(tmpdir, File.basename(src))
          # Decrypted plaintext: restrict perms before the bytes land, and
          # guarantee cleanup even if the transfer raises mid-flight - a
          # leaked copy of the secret must not outlive this call.
          File.chmod(tmpdir, 0o700)
          File.open(staged, "w") do |file|
            file.chmod(0o600)
            file.write(decrypted.to_slice)
          end
          begin
            result = stage_large_copy_source(params, staged, host, vars_context, task, substitutor)
          ensure
            FileUtils.rm_r(tmpdir)
          end
          return result
        end

        resolved = params.dup
        resolved.delete("src")
        resolved["content"] = decrypted
        resolved["__original_src_basename"] = File.basename(src)
        # The controller src path rides along so copy.cr's --diff payload
        # can header the after side with it - Ansible's copy ACTION plugin
        # headers the after side of the diff with the controller src path
        # for a src: file (_get_diff_data's after_header = source branch).
        resolved["__original_src_path"] = src
        return resolved
      end
      nil
    end

    # inline_copy_source_content's oversized/plain inlining, moved
    # verbatim out of it (issue #3445).
    private def inline_copy_plain_phase(params : Hash(String, String), src : String, size : Int64, host : Host, vars_context : Hash(String, JSON::Any), task : Task? = nil, substitutor : VarSubstitutor? = nil) : Hash(String, String) | JSON::Any
      if size > INLINE_COPY_MAX_BYTES
        return stage_large_copy_source(params, src, host, vars_context, task, substitutor)
      end

      begin
        content = File.read(src)
      rescue ex : IO::Error
        return controller_unreadable_result(src, ex)
      end

      # BINARY (not valid UTF-8) source: never inline it as `content:`.
      # The params ride to the remote plugin as JSON, and JSON is a
      # UTF-8 format - serializing a String holding invalid byte
      # sequences mangles them (observed live: a 4702-byte OpenPGP
      # keyring round-tripped to 8394 bytes of U+FFFD-substituted
      # garbage), so the file installed on the target is corrupt even
      # though the task reports changed and every checksum comparison
      # against the equally-corrupt destination still "passes". Real
      # victim: systemli.apt_repositories' keyring copy
      # (`copy: {src: prosody-debian-packages.gpg, dest:
      # /usr/share/keyrings/...}`) - apt then failed "Update cache" with
      # NO_PUBKEY F7A37EB33D0B25D7, because the keyring it read was
      # garbage. Take the byte-safe SCP staging path instead, exactly
      # like an oversized file would.
      return stage_large_copy_source(params, src, host, vars_context, task, substitutor) unless content.valid_encoding?

      resolved = params.dup
      resolved.delete("src")
      resolved["content"] = content
      # copy.cr's own handle_content_copy needs this to append the
      # right basename when dest: is an existing directory - see that
      # call site's own comment for the full "Is a directory" story.
      resolved["__original_src_basename"] = File.basename(src)
      # Same controller-path passthrough as the vault branch above: the
      # wire no longer carries src, so the module could not otherwise
      # reproduce Ansible's src-path diff header.
      resolved["__original_src_path"] = src
      resolved
    end

    # Ansible's own failure text for a controller-side src: miss (copy action
    # plugin). NeedleLookup owns the wording, its action-level prefix and the
    # shape test the display side reads, so the two cannot drift. A relative
    # src carries the full Searched-in list (Ansible's AnsibleFileNotFound
    # paths); an absolute one carries none (Ansible's absolute lookup branch
    # never populates one).
    private def controller_missing_copy_result(src : String, candidates : Array(String)) : JSON::Any
      result = JSON.parse({
        "changed" => false,
        "failed"  => true,
        "msg"     => NeedleLookup.action_fail_message(src, candidates),
      }.to_json)
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_MSG_FIRST)
      Krikri.mark_raised_action_exception(result)
    end

    # The one controller-side src lookup every action plugin's _find_needle
    # consumer uses: build the task's search stack, then let NeedleLookup
    # own expansion, resolution and the not-found wording through the same
    # candidate list.
    private def controller_src_lookup(task : Task, src : String, dirname : String = "files", expand_user : Bool = false, cwd_fallback : Bool = false) : NeedleLookup::Lookup
      NeedleLookup.resolve(
        NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task)),
        File.expand_path(@playbook_dir), dirname, src,
        expand_user: expand_user, cwd_fallback: cwd_fallback)
    end

    # copy:'s decrypt: param (Ansible default true): only an
    # explicit falsy ("false"/"no"/"0"/"off") opts OUT of controller-side
    # vault decryption of src - the inverse of remote_src's truthy check
    # above, because the default points the other way.
    private def copy_decrypt_enabled?(params : Hash(String, String)) : Bool
      !["false", "no", "0", "off"].includes?(params["decrypt"]?.try(&.downcase))
    end

    # True if *path*'s first line carries the vault armor header - a
    # one-line peek, not a full read, so a large non-vault src never pays
    # for a whole-file read just to make the routing decision.
    # A read failure (EACCES, a directory) propagates as File::Error - the
    # caller reports it as ansible's loader error - and an empty file is
    # simply not vaulted.
    private def vault_encrypted_file?(path : String) : Bool
      File.open(path) { |file| file.gets.try(&.starts_with?(Vault::HEADER_PREFIX)) || false }
    end

    # The loader's read failure for a controller-side src (copy:, unarchive:,
    # script:): ansible raises it uncaught from the action plugin, with
    # Python's wording - "an error occurred while trying to read the file
    # '<path>': [Errno N] strerror: '<path>'".
    private def controller_unreadable_detail(path : String, error : IO::Error) : String
      read_error = "an error occurred while trying to read the file '#{path}': "
      if errno = error.os_error
        "#{read_error}[Errno #{errno.value}] #{errno.message || "Unknown error"}: '#{path}'"
      else
        "#{read_error}#{error.message || "Unknown error"}: '#{path}'"
      end
    end

    # copy: and unarchive: show the read failure as a task-level "Task failed:"
    # line with the task's Origin (one segment, no "Module failed." middle).
    private def controller_unreadable_result(path : String, error : IO::Error) : JSON::Any
      detail = controller_unreadable_detail(path, error)
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{detail}",
        "_ansible_error_detail" => detail,
        "_ansible_action_level" => true,
      }.to_json)
    end

    # True when *path* names a directory. A stat the OS refuses is not one.
    private def controller_directory?(path : String) : Bool
      Dir.exists?(path)
    rescue File::Error | ArgumentError
      false
    end

    # script: the same shape as a raised action-plugin crash that Python
    # chained onto an earlier exception (issue #1575): the brief names the
    # read error, then "Task failed." and the error under "<<< caused by >>>".
    private def controller_unreadable_script_result(path : String, error : IO::Error) : JSON::Any
      detail = controller_unreadable_detail(path, error)
      JSON.parse({
        "changed"                       => false,
        "failed"                        => true,
        "msg"                           => detail,
        "_ansible_error_detail"         => detail,
        "_ansible_action_level"         => true,
        "_ansible_action_crash_context" => true,
      }.to_json)
    end

    # Large-file counterpart to the inline `content` path above: SCPs
    # *src* straight to a remote scratch path (no content embedded in
    # the JSON config at all - just a path string, same size regardless
    # of how big the underlying file is) and points the module at that
    # instead. `copy.cr`'s own handle_file_copy already reads `src` from
    # whatever filesystem the plugin process is actually running on, so
    # once the file is really present on the target, no other change is
    # needed there beyond deleting the scratch copy afterward (via the
    # `__cleanup_after_copy` marker param).
    private def stage_large_copy_source(params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any), task : Task? = nil, substitutor : VarSubstitutor? = nil) : Hash(String, String) | JSON::Any
      conn = ConnectionSettings.resolve(host, vars_context)

      if match = precomputed_copy_match(params, src, host, vars_context, conn, task, substitutor)
        return match
      end

      remote_tmp = "/tmp/.krikri-playbook-copy-#{Random::Secure.hex(8)}"

      begin
        SSHManager.upload(
          conn.conn_host,
          conn.user,
          src,
          remote_tmp,
          conn.port,
          identity_file: conn.identity_file,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
      rescue ex : SSHManager::TransferFailureError
        # ansible's put_file failure: 255 is UNREACHABLE, any other status
        # FAILS the task with "failed to transfer file to ..." (issue
        # #3595) - never silently run the plugin against a controller path.
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class leaves src at the controller path,
        # as it always has; the plugin then reports its own error for it.
        return params
      end

      resolved = params.dup
      resolved["src"] = remote_tmp
      resolved["__cleanup_after_copy"] = "true"
      # copy.cr's own "dest is an existing directory" handling appends
      # File.basename(src) to dest - without this, that would append the
      # random scratch filename (".krikri-playbook-copy-<hex>") instead
      # of the real source's name, installing e.g. Vault's binary as
      # "/usr/local/bin/.krikri-playbook-copy-<hex>" rather than
      # "/usr/local/bin/vault". Real bug found immediately after adding
      # the staging path above, benchmarking the same ansible-vault role.
      resolved["__original_src_basename"] = File.basename(src)
      # Same controller-path passthrough as the inline branch: the staged
      # scratch path must never leak into the diff header - Ansible's
      # action plugin headers the after side with the controller src path.
      resolved["__original_src_path"] = src
      resolved
    end

    # Checksum-first skip for a large controller->remote `copy:` upload,
    # matching Ansible's own `copy:` behavior (it computes the
    # source checksum locally and stats the destination remotely before
    # ever transferring content, skipping the transfer entirely on a
    # match). Skipping the transfer on a match avoids re-uploading a
    # large binary on every warm rerun.
    #
    # One remote round trip (not two): resolves the real destination
    # path (appending the source's basename if `dest` is already an
    # existing directory - copy.cr's own `handle_file_copy` does the
    # same resolution once it actually runs, so this must match it
    # exactly or a mismatch would silently skip a needed copy) and
    # sha1sums it in the same script, only if it exists (SHA1 - the
    # compared value doubles as the result's `checksum:` field,
    # which Ansible reports as SHA1).
    #
    # Returns the resolved params for the caller to use as-is (with
    # `src` left pointing at the untouched local file - the plugin body
    # never reads it in the match case) when the checksums match, or
    # `nil` when they don't (or the match couldn't be determined),
    # telling the caller to fall through to its normal unconditional
    # upload path unchanged.
    private def precomputed_copy_match(params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any), conn : ConnectionSettings? = nil, task : Task? = nil, substitutor : VarSubstitutor? = nil) : Hash(String, String)?
      # force: false's own "dest exists at all -> unchanged, no
      # checksum involved" short-circuit lives entirely in copy.cr and
      # doesn't need src staged either way - simplest to just leave that
      # case to the normal (always-safe) unconditional-upload path
      # rather than teach this checksum-first optimization about it too.
      return nil if ["false", "no", "0", "off"].includes?(params["force"]?.try(&.downcase))

      dest = params["dest"]?
      return nil unless dest

      local_sha1 = begin
        Digest::SHA1.new.file(src).hexfinal
      rescue IO::Error
        return nil
      end

      basename = File.basename(src)
      script = <<-SCRIPT
        p=#{shell_single_quote(dest)}
        [ -d "$p" ] && p="$p/#{basename.gsub("'", "'\\''")}"
        if [ -f "$p" ]; then { sha1sum "$p" 2>/dev/null || shasum -a 1 "$p"; } | cut -d' ' -f1; else echo NOFILE; fi
        SCRIPT

      conn ||= ConnectionSettings.resolve(host, vars_context)
      wrapper = copy_probe_script_wrapper(script, task, substitutor, host, vars_context, conn)
      result = if wrapper[:command] == script
                 SSHManager.exec_script(
                   conn.conn_host,
                   conn.user,
                   script,
                   conn.port,
                   identity_file: conn.identity_file,
                   extra_args: conn.ssh_extra_options,
                   ssh_executable: conn.ssh_executable,
                   connection: conn
                 )
               elsif wrapper[:via_stdin]
                 SSHManager.exec_script(
                   conn.conn_host,
                   conn.user,
                   wrapper[:command],
                   conn.port,
                   identity_file: conn.identity_file,
                   extra_args: conn.ssh_extra_options,
                   ssh_executable: conn.ssh_executable,
                   connection: conn
                 )
               else
                 SSHManager.exec(
                   conn.conn_host,
                   conn.user,
                   wrapper[:command],
                   conn.port,
                   identity_file: conn.identity_file,
                   extra_args: conn.ssh_extra_options,
                   ssh_executable: conn.ssh_executable,
                   connection: conn
                 )
               end
      return nil unless result[:exit_code] == 0 && result[:stdout].strip == local_sha1

      resolved = params.dup
      resolved["__precomputed_match"] = "true"
      resolved["__precomputed_checksum"] = local_sha1
      resolved["__original_src_basename"] = basename
      resolved
    rescue
      # Deliberate: the checksum probe is only an optimisation, and any
      # failure in it (an unreachable host, an unresolvable connection
      # setting) means "not known to match" - the unconditional upload
      # below then runs and reports whatever really went wrong.
      nil
    end

    # Runs the checksum-first copy probe with the task's become escalation.
    # Ansible's copy action plugin reads the destination checksum through
    # the module over the same connection/become the copy itself uses, so
    # a destination under a root-only path (e.g. /root) is still readable
    # to the probe when become: true; a raw-user probe there reports NOFILE
    # and forces a full re-upload on every warm rerun.
    private def copy_probe_script_wrapper(script : String, task : Task?, substitutor : VarSubstitutor?, host : Host, vars_context : Hash(String, JSON::Any), conn : ConnectionSettings) : NamedTuple(command: String, via_stdin: Bool)
      return {command: script, via_stdin: false} unless task && substitutor
      become = resolve_task_become(task, host, vars_context, substitutor)
      return {command: script, via_stdin: false} unless become
      candidate = resolve_task_become_user(task, host, vars_context, substitutor)
      become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate
      PluginManager.become_shell_wrapper(
        script,
        true,
        become_user,
        conn.become_baseline_user,
        Passwords.become(vars_context, host),
        resolve_task_become_flags(task, host, vars_context, substitutor),
        resolve_task_become_method(task, host, vars_context, substitutor)
      )
    end

    # Single-quotes *str* for shell embedding, escaping any embedded
    # single quote - same convention as BasePlugin/BatchScript/
    # PluginManager's own copies of this helper (each kept separate
    # rather than shared across unrelated classes).
    private def shell_single_quote(str : String) : String
      "'" + str.gsub("'", "'\\''") + "'"
    end

    # Directory counterpart to #stage_large_copy_source: SCPs the whole
    # source directory tree to a remote scratch path (`scp -r`) instead
    # of leaving `src` pointing at a path that only exists on the
    # controller - `copy.cr`'s own directory-copy logic already reads
    # `src` from wherever the plugin process is actually running, so
    # once the directory is really present on the target, no other
    # change is needed there beyond deleting the scratch copy afterward.
    #
    # Note what this deliberately does NOT handle: per-file vault
    # decryption inside the tree. Ansible's directory copy runs each
    # file through the same decrypt: machinery as a single-file src:, but
    # this path `scp -r`s the directory without ever reading individual
    # files in Crystal, so a vault-encrypted file inside a copied
    # directory is transferred as ciphertext. Left unhandled - no real
    # role round has hit a vaulted file inside a directory copy.
    private def stage_directory_copy_source(params : Hash(String, String), src : String, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, String) | JSON::Any
      conn = ConnectionSettings.resolve(host, vars_context)
      remote_tmp = "/tmp/.krikri-playbook-copy-dir-#{Random::Secure.hex(8)}"

      begin
        SSHManager.upload(
          conn.conn_host,
          conn.user,
          src.rstrip('/'),
          remote_tmp,
          conn.port,
          mode: nil,
          identity_file: conn.identity_file,
          recursive: true,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class keeps src at the controller path,
        # as it always has; the plugin then reports its own error for it.
        return params
      end

      resolved = params.dup
      # `scp -r src remote_tmp` (remote_tmp not previously existing)
      # makes remote_tmp itself an exact copy of src's contents - the
      # trailing "/" on the ORIGINAL src: value still has to be
      # preserved here, since copy.cr's own directory-copy dispatch uses
      # it (Ansible's own convention) to decide whether src's
      # contents land directly in dest or as a dest/<basename> subdir.
      resolved["src"] = src.ends_with?('/') ? "#{remote_tmp}/" : remote_tmp
      # copy.cr's directory-copy path derives the dest/<basename> subdir
      # from File.basename(src) - on the target that is now the random
      # scratch name, so the tree landed at dest/<hex>/ instead of
      # dest/<real basename>/ (derbunman.debuild_rofi's `copy: src: debian`
      # created rofi/.krikri-playbook-copy-dir-<hex>/ and the role's
      # following `test -d debian` check failed where Ansible succeeds).
      # Hand the plugin the real basename, the same convention
      # stage_large_copy_source already uses for the file case.
      resolved["__original_src_basename"] = File.basename(src.rstrip('/'))
      resolved["__cleanup_after_copy_dir"] = "true"
      resolved
    end

    # unarchive:'s own Ansible default (remote_src: false, not
    # documented as such in this codebase before) means `src:` names a
    # file on the CONTROLLER, not the target - same category of gap
    # inline_copy_source_content/stage_large_copy_source already solve
    # for copy:, mirrored here via the same SCP-staging approach (an
    # archive is arbitrary binary data, so the "embed as content:"
    # shortcut copy: uses for small files doesn't apply; always stages
    # via SCP regardless of size, matching stage_large_copy_source's own
    # unconditional approach for a directory/big-file copy).
    #
    # unarchive.cr itself always runs its tar/unzip commands against
    # whatever filesystem it's actually executing on (the remote target,
    # once uploaded and run there like every other plugin), so a
    # controller-side `src:` must be staged onto the target first -
    # `remote_file_exists?(src)` would otherwise fail on a genuinely
    # remote host whenever the file only exists on the controller.
    # Ansible's unarchive action plugin checks `src:` against the
    # CONTROLLER only, unconditionally, when remote_src is false (the
    # default) - there is no "maybe it's already on the remote" fallback,
    # and a controller-side miss is a hard task failure:
    #   "Task failed: Could not find or access '<src>' on the Ansible
    #   Controller.\nIf you are using a module and expect the file to
    #   exist on the remote, see the remote_src option"
    # (verified live against ansible-core 2.21.6). A controller miss
    # must fail here rather than fall through to the plugin, whose
    # remote check could find a same-named file ON THE TARGET and
    # succeed where Ansible fails.
    #
    # Returns either the (possibly rewritten) params hash on success, or
    # a JSON::Any failed-task result the caller must turn into a task
    # failure via apply_changed_failed_when (same shape the param-
    # substitution rescue blocks build).
    private def stage_unarchive_controller_src(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false) : Hash(String, String) | JSON::Any
      return params unless task.module_name == "ansible.builtin.unarchive"
      return params if ansible_boolean_param?(params["remote_src"]?)
      # copy: is unarchive's OLDER param spelling, mutually exclusive
      # with remote_src: per Ansible's own argument_spec, and
      # INVERTED - copy: false means the same thing as remote_src: true
      # ("the file is already on the target, don't copy it from the
      # controller"). Without this check `copy: no` reads as remote_src:
      # false (the default), so staging would look for `src:` on the
      # CONTROLLER and fail where Ansible (which treats `copy: no`
      # identically to `remote_src: true`) succeeds.
      return params if params.has_key?("copy") && !ansible_boolean_param?(params["copy"]?)

      if creates = params["creates"]?
        if creates != Krikri::NONE_SENTINEL && !creates.empty? &&
           PluginManager.local_connection?(host, vars_context, context_first: context_first)
          expanded = creates
          if creates.starts_with?("~/")
            home = System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory) || ENV["HOME"]?
            expanded = "#{home}#{creates[1..]}" if home
          end
          # Python's os.path.exists answers False for an OSError or a
          # ValueError (a NUL byte), so a path the stat refuses is "absent".
          exists = begin
            File.exists?(expanded) || Dir.exists?(expanded)
          rescue File::Error | ArgumentError
            false
          end
          return params if exists
        end
      end

      src = params["src"]?
      # A None src (`src:` with no value - NONE_SENTINEL, same as a
      # whole-span null template) fails the module's own required-argument
      # check downstream, exactly like the empty string always did.
      src = "" if src == Krikri::NONE_SENTINEL
      return params if src.nil? || src.empty?
      # URL sources are handled by the plugin itself - never stage: a
      # fetch_file download for remote_src: true, or the action gate's
      # "Unsupported option, an URI src ..." refusal for remote_src:
      # false. `://` is the split real's own action uses (`'://' in
      # source`), so a file:// or ftp:// src must reach that same split
      # rather than die in this controller-side needle lookup with
      # "Could not find or access 'file://...'" (#3106 matrix).
      return params if src.includes?("://")

      # Ansible's unarchive action calls os.path.expanduser on src BEFORE
      # _find_needle (unarchive.py:75), unlike copy/template/script: so a
      # controller-side `~/Downloads/x` resolves against $HOME and a miss
      # reports the expanded absolute path (live-verified vs 2.21.6; #3074).
      # A bare relative src: still names a controller-side file in the role's
      # own files/ dir (the shared resolver searches the full _find_needle
      # candidate list); if none exists, Ansible's controller-side lookup has
      # run out of places to look and the task fails here, before the plugin
      # ever runs.
      lookup = controller_src_lookup(task, src, expand_user: true, cwd_fallback: true)
      return controller_missing_unarchive_result(lookup.src, lookup.candidates) unless local_src = lookup.resolved
      src = local_src
      original_base = File.basename(src)
      decrypted_staged : String? = nil
      vaulted = begin
        copy_decrypt_enabled?(params) && vault_encrypted_file?(src)
      rescue ex : IO::Error
        return controller_unreadable_result(src, ex)
      end
      if vaulted
        decrypted = Vault.maybe_decrypt(File.read(src))
        staged = File.join(Dir.tempdir, "krikri-unarchive-vault-#{Random::Secure.hex(8)}-#{original_base}")
        File.open(staged, "w", 0o600) { |file| file.write(decrypted.to_slice) }
        src = staged
        decrypted_staged = staged
      end

      # A local connection runs the plugin on the controller itself -
      # hand it the resolved ABSOLUTE path, no staging (the transfer-
      # related remote_src/__cleanup flags below are meaningless there).
      if PluginManager.local_connection?(host, vars_context, context_first: context_first)
        resolved = params.dup
        resolved["src"] = src
        resolved["__original_src_basename"] = original_base
        resolved["__cleanup_after_unarchive"] = "true" if decrypted_staged
        return resolved
      end

      conn = ConnectionSettings.resolve(host, vars_context)
      remote_tmp = "/tmp/.krikri-playbook-unarchive-src-#{Random::Secure.hex(8)}-#{original_base}"

      begin
        SSHManager.upload(
          conn.conn_host,
          conn.user,
          src,
          remote_tmp,
          conn.port,
          identity_file: conn.identity_file,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
      rescue ex : SSHManager::TransferFailureError
        remove_decrypted_staging(decrypted_staged)
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class keeps src at the controller path,
        # as it always has; the plugin then reports its own error for it.
        remove_decrypted_staging(decrypted_staged)
        return params
      end
      remove_decrypted_staging(decrypted_staged)

      resolved = params.dup
      resolved["src"] = remote_tmp
      resolved["remote_src"] = "true"
      resolved["__cleanup_after_unarchive"] = "true"
      resolved["__original_src_basename"] = original_base
      resolved
    end

    # Removes the decrypted plaintext copy unarchive staged. Best-effort:
    # a copy already gone is the normal end state, so only File::Error (an
    # IO failure on the delete itself) is tolerated here.
    private def remove_decrypted_staging(path : String?) : Nil
      return unless path
      File.delete(path)
    rescue File::Error
      nil
    end

    # Ansible's own failure text for a controller-side src: miss
    # (unarchive action plugin, remote_src: false) - byte-identical so
    # divergence triage compares cleanly against a ansible-playbook
    # run of the same role. A relative src carries the full Searched-in
    # list (live-verified against 2.21.6); an absolute one none.
    private def controller_missing_unarchive_result(src : String, candidates : Array(String)) : JSON::Any
      result = JSON.parse({
        "changed" => false,
        "failed"  => true,
        "msg"     => "Task failed: #{NeedleLookup.not_found_message(src, candidates)}",
      }.to_json)
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_EXCEPTION_FIRST)
      Krikri.mark_raised_action_exception(result)
    end

    # Every controller-side `src:`/`cmd:` an action plugin has to stage
    # before its module runs, in one place: unarchive:, script:, patch:
    # and assemble: each transfer (or resolve) their file here first.
    # Three call sites - the single-task path, the batched path and a
    # handler's own dispatch - so every new staging step lands in all
    # three at once; missing one is exactly the "task silently skipped
    # on one path" bug class these plugins were ported to fix. A
    # JSON::Any return is an already
    # complete task result (a controller-side failure or skip) the caller
    # must hand back instead of dispatching a module.
    private def stage_controller_side_src(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false) : Hash(String, String) | JSON::Any
      staged_unarchive = stage_unarchive_controller_src(task, params, host, vars_context, context_first: context_first)
      return staged_unarchive if staged_unarchive.is_a?(JSON::Any)
      staged_script = stage_script_src(task, staged_unarchive, host, vars_context, context_first: context_first)
      return staged_script if staged_script.is_a?(JSON::Any)
      staged_patch = stage_patch_src(task, staged_script, host, vars_context, context_first: context_first)
      return staged_patch if staged_patch.is_a?(JSON::Any)
      stage_assemble_dir(task, staged_patch, host, vars_context, context_first: context_first)
    end

    # ansible.posix.patch's action plugin half: unless `remote_src:` is
    # truthy, `src:` names a CONTROLLER-side patch file, looked up with
    # _find_needle('files', src) (the role's files/ dir, else the
    # playbook's) and transferred into the per-task tmp dir before the
    # module runs.
    #
    # A src: that resolves nowhere does NOT fail the task in real
    # ansible-core 2.21.6: the action raises AnsibleActionFail, whose
    # result dict is empty in that series (`as_task_result` carries the
    # message instead), so the plugin's own `except AnsibleAction:
    # result.update(e.result)` swallows it and the task reports
    # `ok: {"changed": false}` with no module run at all - live-verified
    # against ansible-core 2.21.6 with ansible.posix 2.1.0. Emulated
    # because a role's later tasks branch on that unchanged result.
    private def stage_patch_src(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false) : Hash(String, String) | JSON::Any
      return params unless task.module_name == "ansible.posix.patch"
      return params if remote_src_param?(params)
      src = params["src"]?
      src = "" if src == Krikri::NONE_SENTINEL
      return params if src.nil? || src.empty?

      lookup = controller_src_lookup(task, src, cwd_fallback: true)
      return JSON.parse({"changed" => false}.to_json) unless resolved_local = lookup.resolved

      # A local connection runs the plugin on the controller, so handing
      # it the resolved absolute path is the same thing real's transfer
      # into ansible-tmp accomplishes - nothing observable comes back
      # from the staged path (patch's result is `changed` alone).
      if PluginManager.local_connection?(host, vars_context, context_first: context_first)
        resolved = params.dup
        resolved["src"] = resolved_local
        return resolved
      end

      conn = ConnectionSettings.resolve(host, vars_context)
      remote_tmp = "/tmp/.krikri-playbook-patch-src-#{Random::Secure.hex(8)}-#{File.basename(resolved_local)}"
      begin
        upload_via_connection(conn, resolved_local, remote_tmp)
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class keeps the controller path, as it
        # always has; the module then reports its own error for it.
        return params
      end

      resolved = params.dup
      resolved["src"] = remote_tmp
      # The plugin deletes the staged copy once it is done - real's action
      # removes its whole tmp dir in a `finally`, whatever the module did.
      resolved["__cleanup_after_patch_src"] = remote_tmp
      resolved
    end

    # script:'s free-form `cmd` (or bare-string `_raw_params`, resolved to
    # `cmd` by RAW_COMMAND_MODULES parsing either way) is "<local path>
    # [args...]" - the path always names a file on the CONTROLLER, same
    # category of gap as unarchive:'s src: (see
    # #stage_unarchive_controller_src). Resolves the path against the
    # currently-executing role's own files/ dir first (Ansible's own
    # script: action plugin searches there, same convention copy:/
    # template: use), then falls back to whatever's resolvable relative to
    # the controller's own cwd. A local connection needs the path resolved
    # (a role-relative name isn't meaningful relative to the plugin
    # process's own cwd otherwise) and STILL staged: real's action plugin
    # runs its transferred copy even when controller == target
    # (live-verified vs 2.21.6 over ansible_connection=local, issue
    # #1016), so the script's own $0 - and every shell error line quoting
    # it - reads the ansible-tmp staged path, never the controller-side
    # source path.
    private def stage_script_src(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false) : Hash(String, String) | JSON::Any
      return params unless task.module_name == "ansible.builtin.script"
      parsed = stage_script_parse_phase(params)
      return parsed if parsed.is_a?(JSON::Any)
      return params if parsed.nil?
      raw_cmd, local_path = parsed.as({String, String})
      lookup_result = stage_script_lookup_phase(task, local_path, raw_cmd, params)
      return lookup_result if lookup_result.is_a?(JSON::Any)
      resolved_local = lookup_result
      if PluginManager.local_connection?(host, vars_context, context_first: context_first)
        return stage_script_local_phase(params, raw_cmd, local_path, resolved_local, host, vars_context, context_first)
      end
      stage_script_remote_phase(params, raw_cmd, local_path, resolved_local, host, vars_context)
    end

    # stage_script_src's cmd parsing, moved verbatim out of it (issue #3445).
    # Returns nil for no cmd/path, a failure result, or {raw_cmd, local_path}.
    private def stage_script_parse_phase(params : Hash(String, String)) : {String, String} | JSON::Any?
      cmd = params["cmd"]? || params["_raw_params"]?
      return nil unless cmd
      # Ansible's script action plugin runs the task args through
      # validate_argument_spec (type str) before the _find_needle lookup,
      # so a non-string YAML literal (the parser marks those; see
      # NON_STRING_PARAM_PREFIX) renders through Python str() there - bools
      # become "True"/"False" - and the file is searched for, and reported
      # missing ("Could not find or access '75'"), under that text. Without
      # this the internal marker prefix leaked into the message and every
      # Searched-in path (live-verified vs 2.21.6).
      if native = Krikri.non_string_scalar(cmd)
        cmd = Krikri.python_str_scalar(native)
      end

      raw_cmd = cmd.strip
      parts = begin
        PluginHelpers::ScriptCommandLine.split(raw_cmd)
      rescue ex : Shell::ShlexError
        # Python's shlex.split raises ValueError inside the action plugin,
        # so real reports it as an uncaught controller exception rather
        # than a loader lookup failure (issue #2559).
        detail = ex.message.to_s
        return Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => "Task failed: #{detail}",
          "_ansible_error_detail" => detail,
          "_ansible_action_level" => true,
        }.to_json), FAILED_KEY_ORDER_MSG_FIRST))
      end
      local_path = parts[0]?
      return nil if local_path.nil? || local_path.empty?

      {raw_cmd, local_path}
    end

    # stage_script_src's needle lookup, moved verbatim out of it (issue #3445).
    private def stage_script_lookup_phase(task : Task, local_path : String, raw_cmd : String, params : Hash(String, String)) : String | JSON::Any
      lookup = controller_src_lookup(task, local_path, cwd_fallback: true)
      resolved_local = lookup.resolved
      unless resolved_local
        # Ansible's script action plugin fails the task ON THE CONTROLLER
        # when _find_needle can't find the file - an AnsibleActionFail
        # carrying the loader's not-found text verbatim (no
        # "Task failed: " prefix; the Searched-in list for a relative
        # src, none for an absolute one - both live-verified against
        # 2.21.6). Previously the task fell through to the plugin
        # binary and failed with an unrelated transfer message.
        return Krikri.mark_raised_action_exception(JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => NeedleLookup.not_found_message(lookup.src, lookup.candidates),
        }.to_json))
      end

      # A directory is not a script: real's lookup hands back its absolute
      # path and the action then reports it as not found, with no
      # Searched-in list.
      if controller_directory?(resolved_local)
        return Krikri.mark_raised_action_exception(JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => NeedleLookup.not_found_message(File.expand_path(resolved_local), [] of String),
        }.to_json))
      end

      resolved_local
    end

    # stage_script_src's local-connection staging, moved verbatim out of it (issue #3445).
    private def stage_script_local_phase(params : Hash(String, String), raw_cmd : String, local_path : String, resolved_local : String, host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool) : Hash(String, String) | JSON::Any
      if PluginManager.local_connection?(host, vars_context, context_first: context_first)
        # An unreadable source is the controller's read error, not a reason
        # to run the source in place (which would only fail in the shell).
        staged = begin
          stage_script_local_copy(resolved_local, vars_context)
        rescue ex : IO::Error
          return controller_unreadable_script_result(resolved_local, ex)
        end
        if staged
          resolved = params.dup
          resolved["cmd"] = PluginHelpers::ScriptCommandLine.replace_path(raw_cmd, local_path, staged[:file])
          resolved["__cleanup_after_script"] = "true"
          resolved["__script_tmp_dir"] = staged[:dir]
          return resolved
        end

        # Staging failed - fall back to running the controller-side source
        # in place rather than inventing a transfer failure of our own.
        resolved = params.dup
        resolved["cmd"] = PluginHelpers::ScriptCommandLine.replace_path(raw_cmd, local_path, resolved_local)
        return resolved
      end
      params
    end

    # stage_script_src's remote staging, moved verbatim out of it (issue #3445).
    private def stage_script_remote_phase(params : Hash(String, String), raw_cmd : String, local_path : String, resolved_local : String, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, String) | JSON::Any
      conn = ConnectionSettings.resolve(host, vars_context)

      # Real grounds the transfer in its own per-task tmp dir
      # (`<remote_tmp>/ansible-tmp-<ts>-<pid>-<rand>/<basename>`,
      # remote_tmp defaulting to ~/.ansible/tmp and expanded REMOTE side;
      # live-verified vs 2.21.6 on the issue-#298 role). Staging in the
      # same shape matters threefold over the old /tmp/.krikri-playbook-
      # script-* path: the script's bash error lines quote the script's
      # OWN $0, so the tmp dir appeared verbatim inside stdout/stderr
      # (real's is the role-tester's ANSIBLE_REMOTE_TMP mask -
      # /.ansible/tmp/ansible-tmp-[\d.\-]+...); ansible removes the WHOLE
      # dir afterward (cleanup hands the plugin the dir to rm -rf;
      # a rm -f-the-file cleanup could not); and the successful staging
      # is what marks this as the remote-pty case for plugins/script.cr's
      # result shaping (__script_ssh_addr). The one-shot mkdir script
      # mirrors ansible shell.mkdtemp (umask 077 subshell, mkdir -p the
      # base then mkdir the per-task dir, echo the expanded path back). Any failure in
      # the mkdir/upload machinery keeps the old /tmp staging below, so
      # an unusable ~/.ansible inserts no transfer failure of its own.
      base = script_remote_tmp_base(vars_context)
      dir_name = PluginHelpers::ScriptRemoteStaging.tmp_dir_name
      if made = ssh_script_tmpdir(conn, PluginHelpers::ScriptRemoteStaging.mkdir_script(base, dir_name))
        begin
          staged_file = "#{made}/#{File.basename(resolved_local)}"
          upload_via_connection(
            conn,
            resolved_local,
            staged_file
          )

          resolved = params.dup
          resolved["cmd"] = PluginHelpers::ScriptCommandLine.replace_path(raw_cmd, local_path, staged_file)
          resolved["__cleanup_after_script"] = "true"
          resolved["__script_tmp_dir"] = made
          resolved["__script_ssh_addr"] = conn.conn_host
          # The controller's own TERM rides along with the address marker:
          # real's script command runs inside the `ssh -tt` pty session,
          # whose TERM is the ssh client's (the controller's) - the
          # target-side plugin process env carries none, and
          # terminfo-driven script code (`tput colors`, the nodesource
          # setup scripts' color block) renders differently without it
          # (issue #862, the script-side twin of raw's __raw_pty_term).
          if (term = ENV["TERM"]?) && !term.empty?
            resolved["__script_pty_term"] = term
          end
          return resolved
        rescue ex : SSHManager::TransferFailureError
          SSHManager.exec_script(
            conn.conn_host,
            conn.user,
            "rm -rf #{shell_single_quote(made)}",
            conn.port,
            identity_file: conn.identity_file,
            extra_args: conn.ssh_extra_options,
            ssh_executable: conn.ssh_executable,
            connection: conn
          )
          return PluginManager.transfer_failure_result(ex, vars_context, host)
        rescue
          # An upload through a freshly created per-task dir that never
          # completed (SSHManager.upload raises a plain Exception for a
          # failed transfer, so the rescue stays broad): rm the dir
          # best-effort (the cleanup exec_script itself never raises) so the
          # same half-uploaded footprint isn't left in ~/.ansible, then stage
          # like the mkdir failed.
          SSHManager.exec_script(
            conn.conn_host,
            conn.user,
            "rm -rf #{shell_single_quote(made)}",
            conn.port,
            identity_file: conn.identity_file,
            extra_args: conn.ssh_extra_options,
            ssh_executable: conn.ssh_executable,
            connection: conn
          )
        end
      end

      remote_tmp = "/tmp/.krikri-playbook-script-#{Random::Secure.hex(8)}-#{File.basename(resolved_local)}"

      begin
        upload_via_connection(conn, resolved_local, remote_tmp)
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class keeps the controller path, as it
        # always has (the shell then reports the missing file).
        return params
      end

      resolved = params.dup
      resolved["cmd"] = PluginHelpers::ScriptCommandLine.replace_path(raw_cmd, local_path, remote_tmp)
      resolved["__cleanup_after_script"] = "true"
      resolved
    end

    # The local-connection twin of the remote staging above (issue
    # #1016): real's script action makes its per-task tmp dir through the
    # SAME shell.mkdtemp one-shot script run over the connection's shell,
    # and for ansible_connection=local that shell is this very machine -
    # so running the same script here reproduces its `$(echo
    # <remote_tmp>)` expansion and its umask 077 mkdir shape exactly.
    # Returns nil on any staging failure so the caller falls back to
    # running the controller-side source in place (no transfer failure of
    # our own). The plugin's __script_tmp_dir cleanup removes the whole
    # per-task dir, the same footprint real's action leaves (none).
    # Raises File::Error when the source cannot be read (the caller reports
    # it as the controller's read error); any other staging failure is nil.
    private def stage_script_local_copy(resolved_local : String, vars_context : Hash(String, JSON::Any)) : NamedTuple(dir: String, file: String)?
      File.open(resolved_local, "rb") { }

      mkdir_script = PluginHelpers::ScriptRemoteStaging.mkdir_script(
        script_remote_tmp_base(vars_context),
        PluginHelpers::ScriptRemoteStaging.tmp_dir_name
      )

      made = begin
        output = IO::Memory.new
        status = Process.run("/bin/sh", ["-c", mkdir_script], output: output, error: Process::Redirect::Close)
        status.success? ? PluginHelpers::ScriptRemoteStaging.parsed_tmpdir(output.to_s) : nil
      rescue IO::Error
        # Process.run's spawn failure (File::Error is an IO::Error too).
        nil
      end
      return nil unless made

      staged_file = "#{made}/#{File.basename(resolved_local)}"
      begin
        File.copy(resolved_local, staged_file)
      rescue IO::Error
        # A copy that never completed (a directory src reads as an IO error
        # here): drop the half-staged dir so no partial footprint is left in
        # ~/.ansible/tmp, and run the source in place as before.
        FileUtils.rm_rf(made)
        return nil
      end
      {dir: made, file: staged_file}
    end

    # script:'s remote-staging tmp base: ansible_remote_tmp when the vars
    # carry one (the same override real's shell.get_option('remote_tmp')
    # picks up), otherwise real's DEFAULT_REMOTE_TMP ~/.ansible/tmp -
    # left UNEXPANDED either way: the per-task mkdir script expands a
    # leading ~ remotely and echoes the resolved path back (the same
    # remote-side resolution ansible's $(echo <remote_tmp>) does).
    private def script_remote_tmp_base(vars_context : Hash(String, JSON::Any)) : String
      configured = vars_context["ansible_remote_tmp"]?.try(&.as_s?)
      configured && !configured.empty? && configured != Krikri::NONE_SENTINEL ? configured : "~/.ansible/tmp"
    end

    # Whether *interpreter* is absent on *host*, plus whether the host's
    # /bin/sh words the miss the way dash does. One ssh round trip per
    # (host, interpreter) for the whole play: a play may pin the
    # interpreter once and run hundreds of module tasks against it.
    # Anything other than a clean transcript - an unreachable host, a
    # command the shell refused - reads as PRESENT, so a failed probe can
    # never invent real's interpreter-not-found failure (see
    # PluginHelpers::InterpreterProbe).
    private def remote_interpreter_probe(host : Host, vars_context : Hash(String, JSON::Any), interpreter : String) : {Bool, Bool}
      key = "#{host.name}\u0000#{interpreter}"
      if cached = @interpreter_probe_cache[key]?
        return cached
      end

      verdict = {false, true}
      begin
        conn = ConnectionSettings.resolve(host, vars_context)
        result = SSHManager.exec_script(
          conn.conn_host,
          conn.user,
          PluginHelpers::InterpreterProbe.script(interpreter),
          conn.port,
          identity_file: conn.identity_file,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
        verdict = PluginHelpers::InterpreterProbe.parse(result[:stdout]) if result[:exit_code] == 0
      rescue
        # Deliberate: any failure of the probe itself (including a template
        # failure resolving the connection) reads as PRESENT, so it can never
        # invent real's interpreter-not-found failure.
        verdict = {false, true}
      end
      @interpreter_probe_cache[key] = verdict
      verdict
    end

    # Runs PluginHelpers::ScriptRemoteStaging.mkdir_script over ssh
    # (SSHManager.exec_script, stdin-fed like every direct staging round
    # trip) and returns the per-task dir path from its own echo line.
    # nil when the script didn't cleanly confirm (the &&-chained subshell
    # makes any mkdir failure a nonzero exit and the echo never fires) -
    # callers treat that as the /tmp-fallback trigger.
    private def ssh_script_tmpdir(conn : ConnectionSettings, mk_script : String) : String?
      result = SSHManager.exec_script(
        conn.conn_host,
        conn.user,
        mk_script,
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
      return nil unless result[:exit_code] == 0
      PluginHelpers::ScriptRemoteStaging.parsed_tmpdir(result[:stdout])
    end

    # The staging scp call both new-dir and /tmp-fallback branches make,
    # extracted so each branch reads one line instead of re-spelling the
    # connection getters.
    private def upload_via_connection(conn : ConnectionSettings, local_path : String, remote_path : String) : Nil
      SSHManager.upload(
        conn.conn_host,
        conn.user,
        local_path,
        remote_path,
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
    end

    # Resolves script:'s leading path token against (in order) the
    # currently-executing role's own files/ dir, then the controller's own
    # cwd (an absolute path, or a relative one for a playbook invoked from
    # its own directory - the common case). nil if it can't be found
    # anywhere, in which case the caller leaves params untouched and the
    # normal "file not found on target" failure surfaces from script.cr
    # itself once uploaded/executed.
    # assemble with a remote_src the action plugin treats as falsy
    # (boolean(strict=False) - see Krikri.lenient_boolean_true?): Ansible's
    # action assembles the fragments on the CONTROLLER and delegates the
    # placement to the copy module, so the action's controller-side touch
    # points run before anything else - live-verified vs 2.21.6:
    # - _find_needle('files', src): a src that resolves nowhere fails the
    #   task right there with the loader's not-found text ("Task failed:
    #   Could not find or access ..." - Searched-in list for a relative
    #   src, none for an absolute one), BEFORE the isdir() check and
    #   before any module-level argument validation;
    # - the fragment loop's codecs.escape_decode(delimiter): a TRUTHY
    #   non-string literal delimiter raises TypeError
    #   "a bytes-like object is required, not '<type>'" - but only once a
    #   SECOND fragment is reached (the delimiter write is gated on the
    #   previous fragment), so a single-fragment src assembles fine;
    # - the isdir() failure ("Source (...) is not a directory") sits
    #   between the two, so the plugin's own action-level emission still
    #   wins over the delimiter crash for a src that exists but is not a
    #   directory (guarded here by Dir.exists?).
    private def stage_assemble_dir(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), context_first : Bool = false) : Hash(String, String) | JSON::Any
      return params unless task.module_name == "ansible.builtin.assemble"
      return params if params["remote_src"]?.nil? || Krikri.lenient_boolean_true?(params["remote_src"]?)

      src = params["src"]?
      if src && !src.empty? && src != Krikri::NONE_SENTINEL
        lookup = controller_src_lookup(task, src, cwd_fallback: true)
        unless resolved_dir = lookup.resolved
          bare = NeedleLookup.not_found_message(lookup.src, lookup.candidates)
          return Krikri.mark_raised_action_exception(JSON.parse({
            "changed"               => false,
            "failed"                => true,
            "msg"                   => "Task failed: #{bare}",
            "_ansible_error_detail" => bare,
            "_ansible_action_level" => true,
          }.to_json))
        end
        src = resolved_dir
      end
      return params unless src && Dir.exists?(src)

      # re.compile(regexp) sits between the isdir() check and the fragment
      # loop: a non-string LITERAL regexp (any non-None value - the check
      # is `if regexp is not None`, so falsy literals crash too) fails
      # here, before the delimiter write could (live-verified vs 2.21.6).
      # An invalid regexp STRING raises Python's re.error bare error text
      # from the action plugin (live-verified vs 2.21.6: `regexp: "["`
      # fails `Task failed: unterminated character set at position 0`);
      # PythonPattern carries Python's parser wording for it.
      if (raw = params["regexp"]?) && raw != Krikri::NONE_SENTINEL &&
         Krikri.non_string_native_scalar(raw)
        return literal_crash_result("first argument must be string or compiled pattern")
      end

      if (raw = params["regexp"]?) && raw != Krikri::NONE_SENTINEL &&
         (err = Krikri::PythonPattern.python_error(raw))
        return literal_crash_result(err)
      end

      if crash = assemble_delimiter_escape_crash(params, src)
        return crash
      end

      if crash = assemble_delimiter_literal_crash(params, src)
        return crash
      end

      # Ansible's assemble action assembles the fragments into a
      # tempfile.mkstemp file in the CONTROLLER's DEFAULT_LOCAL_TMP and
      # headers the diff's after side with that staged path - so the path is
      # decided here, on the controller, not by the plugin process (which
      # runs on the target for an ssh connection, where ~ is a different
      # home). See assemble.cr's own comment (issue #1536).
      resolved = params.dup
      resolved["src"] = src
      resolved["__assemble_staged_path"] = Krikri::LocalTmp.staged_file
      return resolved if PluginManager.local_connection?(host, vars_context, context_first: context_first)

      conn = ConnectionSettings.resolve(host, vars_context)
      remote_tmp = "/tmp/.krikri-playbook-assemble-#{Random::Secure.hex(8)}"

      begin
        SSHManager.upload(
          conn.conn_host,
          conn.user,
          src.rstrip('/'),
          remote_tmp,
          conn.port,
          mode: nil,
          identity_file: conn.identity_file,
          recursive: true,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue
        # A failed transfer of any class keeps src at the controller path,
        # as it always has; the module then reports its own error for it.
        return params
      end

      resolved["src"] = remote_tmp
      resolved["__cleanup_after_assemble"] = "true"
      resolved
    end

    # The delimiter crash Ansible's assemble action hits on a TRUTHY
    # non-string YAML literal delimiter (the parser marks those; see
    # NON_STRING_PARAM_PREFIX): codecs.escape_decode(delimiter) inside
    # _assemble_from_fragments raises TypeError "a bytes-like object is
    # required, not '<type>'" - but only when a second fragment follows
    # the first (the delimiter is written BETWEEN fragments), so the
    # fragment filters (isfile, ignore_hidden truthiness, regexp) decide
    # whether the crash fires at all. A falsy literal (0/0.0/false/None)
    # skips the `if delimiter:` branch entirely, and a plain string
    # decodes fine. Not emulated here: the regexp compile crash real
    # raises first for a non-string/invalid regexp (its sre error text
    # has no Crystal equivalent) - with both broken, real names the
    # regexp, krikri the delimiter.
    private def assemble_delimiter_literal_crash(params : Hash(String, String), src : String) : JSON::Any?
      return nil unless native = Krikri.non_string_native_scalar(params["delimiter"]?)
      return nil unless Krikri.python_param_truthy?(params["delimiter"]?)
      ignore_hidden = params["ignore_hidden"]?
      ignore_hidden = "" if ignore_hidden == Krikri::NONE_SENTINEL
      ignore_hidden_truthy = Krikri.python_param_truthy?(ignore_hidden)
      regexp = params["regexp"]?.try { |raw| compile_assemble_regexp(raw) }
      fragments = Dir.children(src).sort.count do |name|
        next false if ignore_hidden_truthy && name.starts_with?('.')
        full = File.join(src, name)
        next false unless File.file?(full)
        regexp.nil? || regexp.matches?(name)
      end
      return nil unless fragments >= 2
      literal_crash_result("a bytes-like object is required, not '#{Krikri.python_value_type_name(native)}'")
    end

    # The plain-string delimiter goes through codecs.escape_decode at the
    # SECOND fragment write on the controller; a trailing backslash or a
    # bad \x escape raises there (live-verified vs 2.21.6: `Trailing \
    # in string` / `invalid \x escape at position 0`), before any copy.
    private def assemble_delimiter_escape_crash(params : Hash(String, String), src : String) : JSON::Any?
      delim = params["delimiter"]?
      return nil unless delim && delim != Krikri::NONE_SENTINEL
      return nil if Krikri.non_string_native_scalar(delim)
      return nil if delim.empty?
      ignore_hidden = params["ignore_hidden"]?
      ignore_hidden = "" if ignore_hidden == Krikri::NONE_SENTINEL
      ignore_hidden_truthy = Krikri.python_param_truthy?(ignore_hidden)
      regexp_raw = params["regexp"]?
      regexp = nil
      if regexp_raw && regexp_raw != Krikri::NONE_SENTINEL && !Krikri.non_string_native_scalar(regexp_raw)
        regexp = compile_assemble_regexp(Krikri::PythonPattern.scan(regexp_raw).translated)
      end
      fragments = Dir.children(src).sort.count do |name|
        next false if ignore_hidden_truthy && name.starts_with?('.')
        full = File.join(src, name)
        next false unless File.file?(full)
        regexp.nil? || regexp.matches?(name)
      end
      return nil if fragments < 2
      if err = assemble_escape_decode_error(delim)
        return literal_crash_result(err)
      end
      # A delimiter whose first decode leaves a trailing backslash (or a
      # bad \x) crashes at the THIRD fragment's write.
      if fragments >= 3
        first = assemble_escape_decode_bytes(delim)
        if first && (err = assemble_escape_decode_error_bytes(first))
          return literal_crash_result(err)
        end
      end
      nil
    end

    # The fragment filter's regexp, nil when Crystal cannot compile it (Regex.new
    # raises ArgumentError for one): the count then ignores the regexp.
    private def compile_assemble_regexp(raw : String) : Regex?
      Regex.new(raw)
    rescue ArgumentError
      nil
    end

    private def assemble_escape_decode_bytes(text : String) : Bytes?
      io = IO::Memory.new
      bytes = text.to_slice
      i = 0
      while i < bytes.size
        b = bytes[i]
        if b != '\\'.ord.to_u8
          io.write_byte(b); i += 1; next
        end
        return nil if i + 1 >= bytes.size
        nxt = bytes[i + 1].chr
        case nxt
        when 'a' then io.write_byte('\a'.ord.to_u8); i += 2
        when 'b' then io.write_byte('\b'.ord.to_u8); i += 2
        when 'f' then io.write_byte('\f'.ord.to_u8); i += 2
        when 'n' then io.write_byte('\n'.ord.to_u8); i += 2
        when 'r' then io.write_byte('\r'.ord.to_u8); i += 2
        when 't' then io.write_byte('\t'.ord.to_u8); i += 2
        when 'v' then io.write_byte('\v'.ord.to_u8); i += 2
        when '\\', '\'', '"'
          io.write_byte(nxt.ord.to_u8); i += 2
        when 'x'
          high = escape_hex_digit_at(bytes, i + 2)
          low = escape_hex_digit_at(bytes, i + 3)
          return nil unless high && low
          io.write_byte((high * 16 + low).to_u8); i += 4
        when '0', '1', '2', '3', '4', '5', '6', '7'
          j = i + 1
          digits = ""
          while j < bytes.size && digits.bytesize < 3 && bytes[j].chr.in?('0', '1', '2', '3', '4', '5', '6', '7')
            digits += bytes[j].chr; j += 1
          end
          io.write_byte((digits.to_i(8) & 0xFF).to_u8); i = j
        else
          io.write_byte(b); io.write_byte(bytes[i + 1]); i += 2
        end
      end
      io.to_slice
    end

    # The value of the ASCII hex digit at *index*, nil past the end or for
    # any other byte. Works on bytes, so invalid UTF-8 is just "not a digit".
    private def escape_hex_digit_at(bytes : Bytes, index : Int32) : Int32?
      return nil if index >= bytes.size
      case char = bytes[index].chr
      when '0'..'9' then char.ord - '0'.ord
      when 'a'..'f' then char.ord - 'a'.ord + 10
      when 'A'..'F' then char.ord - 'A'.ord + 10
      end
    end

    private def assemble_escape_decode_error(text : String) : String?
      assemble_escape_decode_error_bytes(text.to_slice)
    end

    private def assemble_escape_decode_error_bytes(bytes : Bytes) : String?
      i = 0
      while i < bytes.size
        if bytes[i] == '\\'.ord.to_u8
          return "Trailing \\ in string" if i + 1 >= bytes.size
          nxt = bytes[i + 1].chr
          if nxt == 'x'
            high = escape_hex_digit_at(bytes, i + 2)
            low = escape_hex_digit_at(bytes, i + 3)
            return "invalid \\x escape at position #{i}" unless high && low
            i += 4
            next
          end
          if nxt.in?('0', '1', '2', '3', '4', '5', '6', '7')
            i += 2
            count = 1
            while i < bytes.size && count < 3 && bytes[i].chr.in?('0', '1', '2', '3', '4', '5', '6', '7')
              i += 1; count += 1
            end
            next
          end
          i += 2
          next
        end
        i += 1
      end
      nil
    end

    # The modules krikri runs natively through RpmPackage's dnf ACTION
    # emulation, the only ones that read `_ansible_action_facts` (see
    # build_plugin_config). A python-dispatched module validates its args
    # against a real argspec and would reject the key as unsupported.
    DNF_FAMILY_MODULES = %w[dnf dnf5 yum]

    # Build plugin configuration
    # build_plugin_config's base wire params (check/diff mode, module/action
    # spellings, verbosity), moved verbatim out of it (issue #3445).
    private def plugin_config_base_params(task : Task, vars_context : Hash(String, JSON::Any), final_params : Hash(String, String)) : Nil
      final_params["_ansible_check_mode"] = resolve_task_check_mode(task, vars_context).to_s
      # A task-level `diff:` keyword overrides --diff for that task
      # (live-verified vs 2.21.6: `diff: true` diffs without --diff,
      # `diff: false` suppresses the diff under --diff), so the plugin
      # computes its diff payload from the effective mode, not the CLI
      # flag alone; nil (keyword unset) keeps the flag. A templated
      # diff: re-renders against live vars (resolve_task_diff_mode).
      final_params["_ansible_diff"] =
        resolve_task_diff_mode(task, vars_context).to_s
      # The module name exactly as the playbook invoked it -
      # Ansible's check-mode skip message echoes it ("remote module
      # (ansible.builtin.tempfile) does not support check mode", see
      # tempfile.cr), and the plugin has no other way to recover the
      # invoked spelling after FQCN-stripping dispatch.
      final_params["_module_name"] = task.module_name
      # The spelling the task WROTE (bare or FQCN), which is the name real
      # reports in a module's own messages: the action layer passes
      # "_ansible_module_name = self._task.action" when no action plugin
      # names a module itself (plugins/action/__init__.py) and basic.py
      # promotes it to self._name, so an FQCN task's
      # "Unsupported parameters for (...)" quotes the FQCN while a
      # `collections:`-scoped bare `deploy_helper:` quotes the bare name
      # (live-verified vs 2.21.6, issue #2159). `_module_name` cannot
      # serve: dispatch stores the RESOLVED name there, which is the
      # collection FQCN for both spellings.
      final_params["_ansible_action_name"] = task.action_name || task.module_name
      # debug.cr's own verbosity: gate reads this back out, so a
      # role's `debug: ... verbosity: 2` compares against the real
      # -v/-vv/-vvv flags (see debug.cr's own comment on `_verbosity`).
      final_params["_verbosity"] = @verbosity.to_s
    end

    private def build_plugin_config(
      task : Task,
      host : Host,
      params : Hash(String, String),
      vars_context : Hash(String, JSON::Any),
      become_user : String? = task.become_kw.user,
      substituted_env : Hash(String, String)? = nil,
      become_flag : Bool? = nil,
      become_flags : String? = task.become_kw.flags,
      become_method : String? = task.become_kw.method,
    ) : String
      # Module-side consumers see JSON-stringified YAML keys; the key's
      # native tagged type only matters to controller-side validation and
      # task-args finalization (issue #3627).
      final_params = Krikri.demote_non_string_param_keys(params).dup
      plugin_config_base_params(task, vars_context, final_params)

      # Spec seam (never set by real playbooks): specs that drive the
      # real binary against shim binaries thread the dnf bindings
      # verdict through the environment - mirroring the plugin-side
      plugin_config_spec_seam_params(final_params)
      plugin_config_facts_params(task, host, params, vars_context, final_params)
      plugin_config_family_params(task, vars_context, final_params, substituted_env)
      # Binary (invalid-UTF-8) param values - a slurp+b64decode'd authkey
      # templated into `copy: content:` (bloxberg.corosync_pacemaker, issue
      # #835) - cannot ride the JSON wire raw: the plugin process's
      # JSON.parse mangles invalid byte sequences into U+FFFD-substituted
      # text, so the plugin's own content-vs-dest checksum comparison saw
      # different bytes than the file held and every run reported changed.
      # Base64-wrapping the affected values under BINARY_WIRE_PREFIX keeps
      # the wire pure ASCII (lossless through this config's own to_json,
      # the unsafe-registry re-serialization below, the remote transport's
      # base64 envelope, AND the plugin-side parse); BasePlugin demotes
      # them back to the exact original bytes. Valid-UTF-8 values - the
      # overwhelming majority - pass through untouched.
      final_params.transform_values! do |value|
        Krikri.encode_binary_wire_value(value)
      end

      typed_args, wire_vars = plugin_config_typed_wire(task, final_params, vars_context)
      # An external/third-party plugin never sees BasePlugin's demotion, so
      # the user-text escape tokens on the internal `params`/`args` wire are
      # restored here (issue #3622); krikri's own plugins decode them in
      # BasePlugin#demote_wire_param after their marker checks.
      if PluginManager.runtime_plugin?(task.module_name)
        raw_params = Hash(String, JSON::Any).new(initial_capacity: final_params.size)
        final_params.each { |k, v| raw_params[k] = JSON::Any.new(v) }
        final_params = Krikri.unescape_user_markers_json(JSON::Any.new(raw_params)).as_h
        typed_args = typed_args.try { |args| Krikri.unescape_user_markers_json(JSON::Any.new(args)).as_h }
      end

      # The host entry carries the task's EFFECTIVE connection settings:
      # a controller-side plugin (fetch:) or any plugin that dials back
      # out over SSH must connect the way this task's connection vars
      # say, not the inventory's. remote transport dispatch resolves its
      # own settings from the full vars; this only has to agree.
      task_conn = ConnectionSettings.resolve(host, vars_context)
      config = {
        "host" => {
          "name" => host.name,
          "user" => task_conn.user,
          "port" => task_conn.port,
        },
        "params" => final_params,
        "args"   => typed_args,
        "vars"   => wire_vars,
        # Read by the plugin binary (BasePlugin#resolved_collection_version):
        # the pinned release whose module source this task's name resolves
        # to, from krikri's OWN baked per-module release pins
        # (collection_runtime_data.cr) - not from whatever collections this
        # controller has. Plugins that model release-dependent module
        # behavior (the ansible.posix 2.1.x-vs-2.2.x deprecation surface,
        # issue #1060) decide from this; null when no release is pinned
        # (ansible-core's own modules, role-private library/ sources, a
        # captured release without a MANIFEST.json).
        "collection_version" => CollectionIndex.module_provider_version(task.module_name, @playbook_dir),
        # Read by PluginManager, not by the plugin binary itself - become:
        # wraps the *whole* plugin process (local spawn or the remote SSH
        # command) in `sudo -n -u <user> --`, rather than being something
        # each plugin has to know about individually. Carried as plain
        # top-level config fields (not nested under "params") so this
        # round-trips through async:'s job file (written verbatim from this
        # same config) without __async_run needing any extra plumbing.
        "become"      => (become_flag.nil? ? task.become_kw.value? : become_flag).to_s,
        "become_user" => become_user,
        # Same audience as become/become_user above (PluginManager, not the
        # plugin binary) - carried so the async job-file path (__async_run
        # reads become back out of the serialized config) can also resolve
        # the become_flags the sudo wrapper needs (issue #716) and the
        # become_method that picks the escalation command line (issue
        # #2509).
        "become_flags"  => become_flags,
        "become_method" => become_method,
      }

      # The per-host unsafe-name registry rides every config: an `async:`
      # task runs its module in a DETACHED process (`__async_run`, or the
      # uploaded binary on a remote target) whose own
      # VarSubstitutor/UnsafeValues registries start empty, so without
      # this snapshot that process's re-render gates are blind and a
      # hostile module result could be re-templated there.
      # VarSubstitutor.hydrate_unsafe_registry_from_config rebuilds both
      # registries from it before the plugin runs. (It used to ride only
      # the removed full-vars branch - issue #3470 - which no dispatched
      # plugin could reach, so the detached-process gate was blind for
      # every module that actually dispatched.)
      config_hash = Krikri.plugin_config_any(config).as_h
      config_hash["unsafe_registry"] = JSON::Any.new({
        "host"  => JSON::Any.new(host.name),
        "hosts" => JSON::Any.new(VarSubstitutor.resolved_names_snapshot.transform_values do |names|
          JSON::Any.new(names.map { |name| JSON::Any.new(name) })
        end),
      })
      Krikri.plugin_config_json(JSON::Any.new(config_hash))
    end

    # build_plugin_config's typed-args/wire-vars computation, moved verbatim
    # out of it (issue #3445).
    private def plugin_config_typed_wire(task : Task, final_params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : {Hash(String, JSON::Any)?, Hash(String, JSON::Any)}
      # The typed counterpart of `params` for an externally supplied
      # plugin (issue #1758): the same arguments with the JSON types the
      # playbook wrote, so a plugin taking a bool/number/list/dict - or a
      # string that merely looks like one - does not have to
      # reverse-engineer the flattened strings-only wire. protocol: 1
      # promises unknown keys are ignored, so adding one is compatible.
      # nil (no key typed) for krikri's own compiled plugins, whose
      # plugins were all written against `params`.
      typed_args = PluginManager.runtime_plugin?(task.module_name) ? typed_plugin_params(task, final_params, vars_context) : nil
      wire_vars = plugin_config_wire_vars(task, vars_context)
      {typed_args, wire_vars}
    end

    # Spec seam (never set by real playbooks): see the block moved
    # verbatim out of build_plugin_config (issue #3445).
    private def plugin_config_spec_seam_params(final_params : Hash(String, String)) : Nil
      # python3-dnf-less spec host can model a dnf-capable target
      # (issue #2538). Absent env means the real probe runs.
      if seam = ENV["KRIKRI_DNF_PROBE"]?
        final_params["_dnf_probe"] = seam
      end
      if seam = ENV["KRIKRI_LIBDNF5_PROBE"]?
        final_params["_libdnf5_probe"] = seam
      end
    end

    # setup:/gather_facts: params for build_plugin_config, moved verbatim
    # out of it (issue #3445).
    private def plugin_config_facts_params(task : Task, host : Host, params : Hash(String, String), vars_context : Hash(String, JSON::Any), final_params : Hash(String, String)) : Nil
      # setup:'s discovered_interpreter_python stamp - Ansible emits
      # it on the host's FIRST module invocation that runs interpreter
      # discovery, never after (see first_gather_for_host?); the gate is
      # executor state, so it is threaded to the gatherer here and in the
      # implicit Gathering Facts path. A direct gather_facts: task is the
      # same thing (an action plugin delegating to setup), so it gets the
      # identical gate - on a gather_facts: false play its invocation IS
      # the host's first gather.
      if facts_module_task?(task)
        final_params["_first_gather"] = first_gather_for_host?(host).to_s
        # Real's discovered_interpreter_python stamp rides a result only
        # when the task was not delegated or carried `delegate_facts: true`
        # (the same rule stamp_interpreter_discovery applies to every other
        # module's discovery stamp, issue #2680) - live-verified vs 2.21.6:
        # a delegated setup's register and the origin's fact store both
        # stay free of it.
        final_params["_stamp_discovery_fact"] = (!task.delegate_to || task.delegate_facts?).to_s
        # Real runs setup under the host's pinned ansible_python_interpreter
        # and never discovers an interpreter then, so no first-gather
        # discovery warning appears. That name is an unsupported setup
        # ARGUMENT, so the pin rides as an internal key the gatherer reads
        # (issue #2379).
        if interpreter = effective_python_interpreter(host, vars_context)
          final_params["_ansible_python_interpreter"] = interpreter
        end
      end
      # Whether the gather_facts ACTION would run its fact modules async
      # (`parallel:`): the failed-module payload it reports for an unknown
      # task arg differs between the two forms (see gather_async_param).
      # The same gate carries the FACTS_MODULES dispatch plan (issue
      # #3117): the action dispatches every listed module - the fact
      # gatherer for a setup-family entry, the entry's own plugin for
      # anything else - and the plan holds each non-setup entry's own
      # popped task args and pop warnings.
      if task.module_name.split(".").last == "gather_facts"
        entries, entries_error = FactsModules.dispatch_entries(params, native_task_args(params), task.role_path, source_root,
          check_mode: resolve_task_check_mode(task, vars_context), verbosity: @verbosity, vars: vars_context)
        final_params["_facts_action_call"] = "true"
        if entries && !entries_error
          final_params["_facts_modules"] = entries.to_json
          final_params["_ansible_gather_async"] = gather_async_param(task, params, vars_context, entries)
        else
          final_params["_ansible_gather_async"] = gather_async_param(task, params, vars_context)
        end
      end

      # environment: - substituted STRICTLY (UndefinedVariableError on an
      # undefined reference) ahead of this call, inside the same protected
      # "finalization of task args" block as substitute_task_params - see
      # substitute_task_environment. Forwarded as a single JSON blob under
      # a reserved param key; BasePlugin#remote_exec/#local_exec read it
      # back out and prefix whatever command the plugin shells out with
      # the equivalent `export K=V; ...` - applies uniformly to every
      # plugin that shells out (command/shell/apt/systemctl/...) rather
      # than needing separate wiring per plugin.
    end

    # environment:/dnf/async_status params for build_plugin_config, moved
    # verbatim out of it (issue #3445).
    private def plugin_config_family_params(task : Task, vars_context : Hash(String, JSON::Any), final_params : Hash(String, String), substituted_env : Hash(String, String)?) : Nil
      final_params["_environment"] = substituted_env.to_json if substituted_env
      # Real's dnf ACTION plugin stamps the pkg_mgr fact it fetched onto
      # the task result only when the task is not delegated, or was
      # delegated with delegate_facts: true (`not self._task.delegate_to
      # or self._task.delegate_facts` in plugins/action/dnf.py) - a plain
      # `delegate_to:` dnf failure therefore carries no ansible_facts at
      # all. The module binary emulating that attach (RpmPackage) has no
      # task to inspect, so the verdict rides the wire like
      # _ansible_check_mode - only for the dnf-family plugins that read it,
      # because python-dispatched modules validate their args against a
      # real argspec and would reject an unknown key.
      if DNF_FAMILY_MODULES.includes?(PluginManager.simple_plugin_name(task.module_name))
        final_params["_ansible_action_facts"] = (!task.delegate_to || task.delegate_facts?).to_s
      end

      # The async_status ACTION plugin computes _async_dir itself from
      # the shell option (its `ansible_async_dir` var outranks
      # ANSIBLE_ASYNC_DIR and the ini tier) and hands it to the module
      # as a reserved param - the plugin process cannot see the play's
      # vars, so the resolved value rides the wire the same way. Only
      # when the var is actually set: an unset var leaves the plugin's
      # own env/ini/default resolution in charge.
      if PluginManager.simple_plugin_name(task.module_name) == "async_status" &&
         (async_dir_var = vars_context["ansible_async_dir"]?.try(&.as_s?)) &&
         !async_dir_var.empty?
        final_params["_async_dir"] = async_dir_var
      end
    end

    # The pruned wire vars for build_plugin_config, moved verbatim out
    # of it (issue #3445).
    private def plugin_config_wire_vars(task : Task, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      # Every dispatched plugin reads only this handful of keys (BasePlugin
      # itself only ever pulls the connection keys out of the vars context
      # - see PluginManager::WIRE_VAR_KEYS, which is also the list this
      # pruning walks), never the full context: for a typical
      # templating-heavy task the full context is tens to hundreds of KB of
      # JSON (up to ~570 KB seen after a package_facts: task) that would
      # otherwise be base64'd over SSH and immediately discarded by the
      # plugin that receives it. The two plugins that historically read
      # the full context (`debug`/`assert`, issue #3470) are
      # controller-side action plugins
      # (ActionPluginManager::CONTROLLER_ONLY_MODULES) that return
      # `ActionResult.final` before this config is ever built - on every
      # dispatch path (task, batch, handler, templated action) - and
      # neither has a target-side module in ansible-core 2.21.6, so no
      # full-vars branch survives here; `plugins/debug.cr`/`assert.cr`
      # remain only for direct manual invocation. `ansible_ssh_common_args`/
      # `ansible_ssh_extra_args` are in that handful because a
      # controller-only plugin's own ssh (fetch, wait_for_connection -
      # issue #2) resolves its connection from exactly this payload.
      # `playbook_dir` is a non-connection key: it is the module's own
      # working directory
      # under a local connection (Ansible's local connection plugin
      # runs every module with cwd = the playbook's directory, so any
      # relative path a module resolves - tempfile's `path:`, for one -
      # is relative to the playbook, not to the shell the playbook was
      # launched from), and tempfile.cr needs it to reproduce that.
      # `ansible_pkg_mgr` is another carve-out: the dnf/yum plugins' real
      # controller-side analogue - the dnf ACTION plugin every `dnf:`/`yum:`
      # task runs through (round 5310001) - resolves its backend dispatch
      # from the pkg_mgr fact, so the plugin binary needs that one plainly,
      # not the whole context.
      pruned = Hash(String, JSON::Any).new
      PluginManager::WIRE_VAR_KEYS.each do |key|
        if v = vars_context[key]?
          pruned[key] = v
        end
      end
      # INTERPRETER_PYTHON's env/ini sources: the ansible_python_interpreter
      # variable outranks them, so a plugin that resolves the interpreter
      # from its wire vars still gets the configured value when the play
      # did not pin one (issue #3582).
      unless vars_context.has_key?("ansible_python_interpreter")
        if setting = AnsibleConfig.python_interpreter_setting
          pruned["ansible_python_interpreter"] = JSON::Any.new(setting)
        end
      end
      # The shell plugin's remote_tmp option has the same controller-side
      # env/ini sources (ANSIBLE_REMOTE_TMP / [defaults] remote_tmp), but the
      # target plugin binary cannot see the controller's environment or
      # ansible.cfg; the ansible_remote_tmp var outranks both, so fall back
      # to the configured value only when the play did not pin one (issue
      # #3749).
      unless vars_context.has_key?("ansible_remote_tmp")
        if setting = AnsibleConfig.remote_tmp_setting
          pruned["ansible_remote_tmp"] = JSON::Any.new(setting)
        end
      end
      # The dnf-family backend resolution and its result-fact
      # attach mirror the dnf ACTION plugin's own
      # `ansible_facts.pkg_mgr` resolve - the NESTED spelling
      # (RpmPackage#pkg_mgr_fact): a fact ANOTHER task's
      # result ansible_facts merged into the host answers it,
      # so real skips its on-demand `setup` fetch and attaches
      # no `{"pkg_mgr": ...}` to that task's result (issue
      # #3107). The flat `ansible_pkg_mgr` injection above
      # misses exactly that merge, so the nested value rides
      # beside it - the single key only, never the whole
      # facts dict the pruned payload deliberately withholds.
      if merged_facts = vars_context["ansible_facts"]?.try(&.as_h?)
        extracted = Hash(String, JSON::Any).new
        if merged_pkg = merged_facts["pkg_mgr"]?
          extracted["pkg_mgr"] = merged_pkg
        end
        if merged_svc = merged_facts["service_mgr"]?
          extracted["service_mgr"] = merged_svc
        end
        pruned["ansible_facts"] = JSON::Any.new(extracted) unless extracted.empty?
      end
      # A controller-only plugin (fetch:) opens its own SSM
      # session back to the target, so it needs the same
      # connection options this task resolved.
      PluginManager::SSM_WIRE_VAR_KEYS.each do |key|
        if v = vars_context[key]?
          pruned[key] = v
        end
      end
      if PluginManager.controller_only?(task.module_name)
        PluginManager::SSM_CREDENTIAL_WIRE_VAR_KEYS.each do |key|
          if v = vars_context[key]?
            pruned[key] = v
          end
        end
      end
      pruned
    end

    # The typed counterpart of an external plugin's `params` (issue
    # #1758): one entry per argument, with the JSON type the playbook
    # actually wrote. Built here rather than plugin-side because the
    # strings-only wire has already erased the type by then - see
    # LiteralParam for the parse-time record and #typed_plugin_param for
    # how a value the playbook did not write as a literal is recovered.
    private def typed_plugin_params(
      task : Task,
      params : Hash(String, String),
      vars_context : Hash(String, JSON::Any),
    ) : Hash(String, JSON::Any)
      typed = Hash(String, JSON::Any).new
      params.each do |key, value|
        typed[key] = typed_plugin_param(task, key, value, vars_context)
      end
      typed
    end

    private def typed_plugin_param(
      task : Task,
      key : String,
      value : String,
      vars_context : Hash(String, JSON::Any),
    ) : JSON::Any
      # krikri's injected keys (`_ansible_check_mode`, `_module_name`,
      # `_verbosity`, `_environment`, ...) stay the strings `params`
      # documents them as: they are engine bookkeeping, not task args.
      return JSON::Any.new(value) if key.starts_with?('_')
      # A literal the playbook wrote keeps its YAML type - the ONLY exact
      # source for a dict/list, since the flat wire turns both into text a
      # genuine string argument can match. The wire-text comparison
      # rejects a param the executor replaced after parsing
      # (module_defaults, a templated action's re-parse), so those fall
      # through to the recovery rules below instead of being typed from a
      # stale literal.
      if literal = task.literal_params.try(&.[key]?)
        if literal.wire == task.params[key]?
          if native = literal.value
            return native
          elsif members = literal.members
            return typed_plugin_list_members(members, value, vars_context)
          elsif literal.container
            return json_container_param(value) || JSON::Any.new(value)
          end
        end
      end
      return JSON::Any.new(nil) if value == Krikri::NONE_SENTINEL
      if value.starts_with?(Krikri::BINARY_WIRE_PREFIX)
        return JSON::Any.new(Krikri.decode_binary_wire_value(value))
      end
      if native = Krikri.non_string_scalar(value)
        return native
      end
      if members = Krikri.list_param_members(value)
        return JSON::Any.new(members)
      end
      if members = Krikri.non_string_list_members(value)
        return JSON::Any.new(members)
      end
      if value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        decoded = begin
          Krikri.decode_native_wire_json(value[Krikri::NATIVE_TYPED_PREFIX.size..])
        rescue JSON::ParseException
          nil
        end
        return decoded if decoded
      end
      # A whole-span `{{ var }}` argument: Ansible native-types it, and a
      # pure indirection resolves to the referenced value's own type with
      # no rendering at all - so no lookup can run a second time here.
      raw = task.params[key]?
      if raw && (native = VariableSubstitutor::Rerender.bare_indirection_value(vars_context, raw))
        return native
      end
      # A whole-span `{{ expr }}` whose rendered result was a container
      # travels as JSON text (and a literal container without templates
      # never gets here - see LiteralParam); type it back the same way the
      # py-module args do. Gated to a WHOLE-value template: mixed text that
      # happens to render into valid JSON is still a string in Ansible.
      if raw && VarSubstitutor.single_top_level_span?(raw) && (container = json_container_param(value))
        return container
      end
      JSON::Any.new(value)
    end

    # A flat list's comma-joined wire, rebuilt as an array from its
    # parse-time member texts (LiteralParam#members). Substitution only
    # ever ADDS separators - a rendered member containing a comma splits
    # into extra parts - so a part count equal to the member count proves
    # no member rendered one and every part is that member's value. A
    # mismatch keeps the wire text, the one shape this recovery cannot
    # resolve (the plugin still has `params`).
    private def typed_plugin_list_members(
      members : Array(String),
      wire : String,
      vars_context : Hash(String, JSON::Any),
    ) : JSON::Any
      parts = wire.split(',')
      return JSON::Any.new(wire) unless parts.size == members.size
      typed = parts.map_with_index do |part, index|
        if native = Krikri.non_string_member_scalar(part)
          native
        elsif (member = members[index]?) && (native = VariableSubstitutor::Rerender.bare_indirection_value(vars_context, member))
          native
        else
          JSON::Any.new(part)
        end
      end
      JSON::Any.new(typed)
    end

    # The JSON container behind a param value that IS one (a whole-span
    # `{{ expr }}`'s rendered dict/list), or nil for anything else. A
    # container the parser marked (NON_STRING_PARAM_PREFIX, issue #2882)
    # is the same JSON text behind the marker, and the typed `args` copy
    # handed a plugin the marker verbatim instead of the dict it names
    # (issue #1758's `a_dict_tmpl` reaching the plugin as text).
    private def json_container_param(value : String) : JSON::Any?
      if members = Krikri.list_param_members(value)
        return JSON::Any.new(members)
      end
      if native = Krikri.non_string_scalar(value)
        return native if native.raw.is_a?(Hash) || native.raw.is_a?(Array)
      end
      stripped = value.lstrip
      return nil unless stripped.starts_with?('{') || stripped.starts_with?('[')
      parsed = begin
        Krikri::BigJson.parse(stripped)
      rescue JSON::ParseException
        nil
      end
      parsed && (parsed.raw.is_a?(Hash) || parsed.raw.is_a?(Array)) ? parsed : nil
    end

    # Matches Ansible's `stdout_lines`/`stderr_lines` (built from
    # Python's `str.splitlines()`), not Crystal's plain `String#split("\n")`.
    # The rationale (empty input, trailing-newline cases - and the UFW role
    # that found them) lives with the shared implementation in
    # plugin_helpers/ansible_splitlines.cr, which the command/shell plugins
    # now also use for their own module-side *_lines keys.
    private def ansible_splitlines(text : String) : Array(String)
      PluginHelpers::AnsibleSplitlines.split(text)
    end

    # Whether copy's `content` counts as GIVEN: Ansible reads it with
    # `.get('content', None)` and every check is `content is not None`/`is
    # None`, so an explicit null (`content:` with no value, or a whole-span
    # `{{ expr }}` that natively resolved to Python null - both riding
    # NONE_SENTINEL on the string wire) is NOT given, while an empty
    # string content is (an empty FILE is a legitimate thing to write).
    private def copy_content_given?(params : Hash(String, String)) : Bool
      content = params["content"]?
      !content.nil? && content != Krikri::NONE_SENTINEL
    end

    # Ansible's copy action plugin rejects its internal parameters with a
    # raised AnsibleActionFail before its required/mutex checks.
    private def copy_internal_param_failure(task : Task, params : Hash(String, String)) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.copy"
      internal = Krikri.copy_internal_param_name(params)
      return nil unless internal
      result = JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => %(Invalid parameter specified: "#{internal}"),
        "_ansible_action_level" => true,
      }.to_json)
      Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(result, Krikri::FAILED_KEY_ORDER_MSG_FIRST))
    end

    # Ansible's copy action plugin rejects src+content together before the
    # src file is even looked at (live-verified: the mutual-exclusion
    # error wins over a MISSING src too, and an EMPTY src is simply
    # ignored - `src: ""` + content runs the content path, no conflict).
    # Runs before inline_copy_source_content so the task's own src wins
    # the conflict detection instead of being consumed by the inliner.
    private def copy_src_content_conflict(task : Task, params : Hash(String, String)) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.copy"
      src = params["src"]?
      # Ansible's check is Python truthiness (`source and content is not
      # None`): a falsy non-string literal src (false/0/0.0 - the parser
      # marks those) is simply ignored and the content path runs, and so
      # is a None one (a YAML `src:` with no value - the parser wires
      # literal nulls as NONE_SENTINEL, same as a whole-span null
      # template).
      return nil unless src && src != Krikri::NONE_SENTINEL && Krikri.python_param_truthy?(src)
      return nil unless copy_content_given?(params)
      JSON.parse({"changed" => false, "failed" => true, "msg" => "src and content are mutually exclusive"}.to_json)
    end

    # Real copy.py's action-plugin crashes on non-string YAML literal
    # dest/src values (the parser marks those; see NON_STRING_PARAM_PREFIX):
    # Python evaluates `dest.endswith(...)`/`source.endswith(...)` on the
    # NATIVE int/float/bool and raises AttributeError, which the task
    # executor wraps as fatal msg "Task failed: '<type>' object has no
    # attribute '<attr>'" (live-verified vs 2.21.6: ints report
    # _AnsibleTaggedInt, floats _AnsibleTaggedFloat, bools plain 'bool').
    # Mirrors the three crash points that precede src resolution/content
    # inlining, in Ansible's order:
    # - content + truthy non-string dest: `dest.endswith("/")` in the
    #   required/conflict elif chain (copy.py:433);
    # - no content, not remote_src: `source.endswith(os.path.sep)` before
    #   find_needle (copy.py:469) - the src crash wins over a missing src;
    # - a real directory src: `_shell.path_has_trailing_slash(dest)`
    #   (copy.py:494) after find_needle succeeds.
    # The remaining crash point - `_remote_expand_user(dest)`'s
    # `user_path.startswith('~')` (copy.py:511) - fires only after the src
    # lookup succeeded, so it is checked after inline_copy_source_content
    # (copy_dest_expand_failure below): a missing src fails with Ansible's
    # "Could not find or access" wording first, exactly like real.
    private def copy_literal_type_failure(task : Task, params : Hash(String, String)) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.copy"
      if copy_content_given?(params)
        if Krikri.python_param_truthy?(params["dest"]?) &&
           (native = Krikri.non_string_native_scalar(params["dest"]?))
          return literal_attribute_crash_result(native, "endswith")
        end
        return nil
      end
      return nil if remote_src_param?(params)
      if (native = Krikri.non_string_native_scalar(params["src"]?))
        return literal_attribute_crash_result(native, "endswith")
      end
      if Krikri.python_param_truthy?(params["dest"]?) &&
         (native = Krikri.non_string_native_scalar(params["dest"]?)) &&
         (src = params["src"]?) && !src.empty? && Dir.exists?(src)
        return literal_attribute_crash_result(native, "endswith")
      end
      nil
    end

    # The last of real copy.py's non-string-literal crash points
    # (`_remote_expand_user`, copy.py:511) - reached only when the src
    # resolved fine, so it runs after inline_copy_source_content's own
    # missing-src failure would have returned. See
    # copy_literal_type_failure for the message shapes.
    #
    # `remote_src: true` never reaches it: Ansible's copy.py hands the whole
    # task to the copy MODULE on the target the moment remote_src is
    # truthy (the `elif remote_src:` branch right after the content
    # tempfile), so the local path is never walked and no dest/src
    # attribute is ever touched. That module's own argspec validation is
    # then the FIRST thing to inspect the literal - a wrong-type bool or
    # an unsupported key fails there, and a dest that survives
    # validation is coerced by the module's `type: path` spec
    # (check_type_path -> str()) rather than crashing. Live-verified vs
    # 2.21.6: `remote_src: true` + `dest: 89` + `backup: notabool`
    # reports the bool error, while the same dest with remote_src absent
    # or false crashes with startswith.
    private def copy_dest_expand_failure(task : Task, params : Hash(String, String)) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.copy"
      return nil if remote_src_param?(params)
      return nil unless Krikri.python_param_truthy?(params["dest"]?)
      return nil unless native = Krikri.non_string_native_scalar(params["dest"]?)
      literal_attribute_crash_result(native, "startswith")
    end

    private def literal_attribute_crash_result(native : JSON::Any, attribute : String) : JSON::Any
      literal_crash_result("'#{Krikri.python_value_type_name(native)}' object has no attribute '#{attribute}'")
    end

    # Ansible's assemble action plugin, on the branch that assembles the
    # fragments on the controller (remote_src present and falsy, see
    # assemble_action_local_path?), expands the destination's user path
    # itself - `dest = self._remote_expand_user(dest)` - right after the
    # fragments are assembled and BEFORE it hands the task to the copy
    # module, and that expand calls path.startswith('~') on the value. A
    # non-string YAML literal dest therefore crashes the ACTION plugin
    # there, and that crash is what the task reports: the copy module's
    # own spec checks (a typo'd option, a wrong-typed option) never run,
    # so krikri must not let them report first (live-verified vs 2.21.6:
    # an int dest crashes with '_AnsibleTaggedInt' and a bool one with
    # plain 'bool' - and EVERY non-string literal crashes, 0 and false
    # included, because the action's presence check is a None check, not a
    # truthiness one). It fires only after the src lookup, the isdir check
    # and the fragment assembly, which is why this runs after
    # stage_assemble_dir and not next to the src crash above.
    private def assemble_dest_expand_failure(task : Task, params : Hash(String, String)) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.assemble"
      return nil unless assemble_action_local_path?(params)
      dest = params["dest"]?
      return nil if dest.nil? || dest == Krikri::NONE_SENTINEL
      return nil unless native = Krikri.non_string_native_scalar(dest)
      literal_attribute_crash_result(native, "startswith")
    end

    # Python's "'<type>' is not iterable" TypeError from `'://' in source`
    # on a non-string YAML literal - the crash Ansible's unarchive action
    # hits on a non-string src with remote_src falsy (unarchive.py, live-
    # verified vs 2.21.6, issue #940).
    private def literal_iterable_crash_result(native : JSON::Any) : JSON::Any
      literal_crash_result("argument of type '#{Krikri.python_value_type_name(native)}' is not iterable")
    end

    # The shared shape every literal-crash builder above returns: a
    # bare "Task failed: <bare>" action-level failure (see
    # Krikri.add_host_inventory_failure in base_action_plugin.cr).
    private def literal_crash_result(bare : String) : JSON::Any
      Krikri.add_host_inventory_failure(bare)
    end

    # add_host's "Groups must be specified as a list." AnsibleActionFail -
    # the un-prefixed fatal msg plus the two-segment [ERROR] block whose
    # cause carries the failing param VALUE's own Origin
    # (emit_task_error_block's _ansible_fail_param branch).
    private def groups_must_be_a_list_failure(group_key : String, param_origin : String? = nil) : JSON::Any
      result = JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Groups must be specified as a list.",
        "_ansible_action_level" => true,
        "_ansible_error_detail" => "Groups must be specified as a list.",
        "_ansible_fail_param"   => group_key,
      }.to_json)
      if param_origin
        result.as_h["_ansible_fail_param_origin"] = JSON::Any.new(param_origin)
      end
      Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_MSG_FIRST))
    end

    private def add_host_groups_failure(task : Task, host : Host, key : String, native : JSON::Any?, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : JSON::Any
      origin = if raw_arg = task.params[key]?
                 templated_value_lineage_origin_block(task, host, raw_arg, "", vars_context, substitutor, rendered_native: native)
               end
      groups_must_be_a_list_failure(key, origin)
    end

    # Whether *raw* is a JSON mapping with no keys - the wire form
    # stringify_value gives a literal `{}` param, which Python's
    # truthiness treats like any other empty container.
    private def empty_json_mapping?(raw : String) : Bool
      parsed = JSON.parse(raw)
      parsed.as_h?.try(&.empty?) || false
    rescue JSON::ParseException
      false
    end

    # convert_bool()-shaped truthiness for a param Ansible reads through
    # boolean(..., strict=False): a parser-marked non-string literal
    # contributes its NATIVE truthiness (1/1.0/true truthy, 0/0.0/false
    # falsy), a plain string the boolean-literal spelling check the plain
    # wire always used.
    private def ansible_boolean_param?(value : String?) : Bool
      return false unless value
      return Krikri.python_param_truthy?(value) if Krikri.non_string_scalar(value)
      ["true", "yes", "1", "on"].includes?(value.downcase)
    end

    # Ansible's unarchive/assemble action plugins crash on non-string YAML
    # literal args (the parser marks those; see NON_STRING_PARAM_PREFIX)
    # at their own controller-side touch points, before the module or the
    # "dest must be an existing dir"/isdir checks - all live-verified vs
    # 2.21.6:
    # - unarchive creates (when truthy): _remote_expand_user(creates)'s
    #   `startswith('~')` - "'<type>' object has no attribute 'startswith'";
    # - unarchive dest: the same _remote_expand_user call (unarchive.py:66),
    #   firing for EVERY non-string literal dest, falsy ones included (the
    #   presence check is a None check, not a truthiness check);
    # - unarchive src: ansible-core 2.21.6 moved `os.path.expanduser(source)`
    #   INSIDE the `if not remote_src:` block and after the URL probe
    #   `if '://' in source`. So a falsy remote_src (the default) crashes in
    #   that probe first with Python's "'<type>' is not iterable" TypeError
    #   (issue #940), while a truthy remote_src never enters the block and
    #   lets the module's own path-typed spec coerce the literal. (Older
    #   ansible-core releases ran expanduser before the probe for BOTH
    #   flavors - "expected str, bytes or os.PathLike object, not <type>"
    #   - which this used to mirror);
    # - assemble src (only when the action takes its controller-side
    #   branch - remote_src present and boolean(strict=False) falsy, see
    #   assemble_action_local_path?; the default delegates to the module,
    #   whose path-typed spec coerces the literal to text instead):
    #   path_dwim_relative_stack's `source.split('/')` for a truthy
    #   non-string ("'<type>' object has no attribute 'split'"), and
    #   os.path.join's TypeError for a falsy one (0/0.0/false):
    #   "join() argument must be str, bytes, or os.PathLike object, not
    #   '<type>'".
    # Checked before the src staging paths so the marker text can never
    # leak into a Searched-in list or an upload path; the src/dest presence
    # guards keep Ansible's ordering when either is genuinely absent (real
    # fails "src (or content) and dest are required" / "src and dest are
    # required" before touching any of them), as does skipping the
    # unarchive checks when the copy/remote_src mutual exclusion applies.
    private def unarchive_assemble_literal_type_failure(task : Task, params : Hash(String, String)) : JSON::Any?
      if task.module_name == "ansible.builtin.unarchive"
        return nil unless params.has_key?("src") && params.has_key?("dest")
        return nil if params.has_key?("copy") && params.has_key?("remote_src")
        if ansible_boolean_param?(params["creates"]?) && (native = Krikri.non_string_native_scalar(params["creates"]?))
          return literal_attribute_crash_result(native, "startswith")
        end
        if native = Krikri.non_string_native_scalar(params["dest"]?)
          return literal_attribute_crash_result(native, "startswith")
        end
        if native = Krikri.non_string_native_scalar(params["src"]?)
          # copy: (deprecated) is mutually exclusive with remote_src; when
          # only copy: is given it sets remote_src to `not boolean(copy)`.
          # A truthy effective remote_src skips the local branch entirely,
          # so src reaches the module (coerced by its path-typed spec) and
          # there is no controller-side crash here.
          effective_remote_src = if params.has_key?("copy")
                                   !ansible_boolean_param?(params["copy"]?)
                                 else
                                   remote_src_param?(params)
                                 end
          return literal_iterable_crash_result(native) unless effective_remote_src
        end
        return nil
      end
      if task.module_name == "ansible.builtin.assemble"
        return nil unless params.has_key?("src") && params.has_key?("dest")
        return nil unless assemble_action_local_path?(params)
        if native = Krikri.non_string_native_scalar(params["src"]?)
          if Krikri.python_param_truthy?(params["src"]?)
            return literal_attribute_crash_result(native, "split")
          end
          return literal_crash_result("join() argument must be str, bytes, or os.PathLike object, not '#{Krikri.python_value_type_name(native)}'")
        end
      end
      nil
    end

    # The assemble action's controller-side branch: remote_src is PRESENT
    # and boolean(remote_src, strict=False) is not True - falsy spellings,
    # invalid spellings ('timjjr'), explicit None and non-1 native numbers
    # all land here (see Krikri.lenient_boolean_true? for the exact
    # predicate, live-verified vs 2.21.6). An ABSENT remote_src takes the
    # module branch (the action's default is the string 'yes').
    private def assemble_action_local_path?(params : Hash(String, String)) : Bool
      return false unless params.has_key?("remote_src")
      !Krikri.lenient_boolean_true?(params["remote_src"]?)
    end

    private def remote_src_param?(params : Hash(String, String)) : Bool
      # Ansible's own predicate for the action plugin's remote_src branch
      # (copy.py:422): boolean(value, strict=False) - the full
      # BOOLEANS_TRUE spelling list (y/yes/on/1/true/t and the native
      # true/1/1.0), everything else - invalid spellings, explicit None,
      # other natives - falsy. Previously a narrower four-spelling
      # string check that missed both the 'y'/'t' spellings and the
      # parser's marked non-string literal form of `remote_src: true`.
      Krikri.lenient_boolean_true?(params["remote_src"]?)
    end

    # Ansible's add_host: non-string YAML literal args (the parser marks
    # those; see NON_STRING_PARAM_PREFIX) - all live-verified vs
    # ansible-core 2.21.6:
    #
    # - groups/group/groupname (real precedence, FIRST PRESENT wins even
    #   when the value is None - so a `groupname: ~` means "no groups"
    #   and the `groups:` after it is never validated at all): a TRUTHY
    #   non-list/non-string fails the task inside the action plugin with
    #   AnsibleActionFail "Groups must be specified as a list." - an
    #   un-prefixed fatal msg plus a two-segment [ERROR] block whose
    #   cause carries the failing param value's own Origin (see
    #   emit_task_error_block's _ansible_fail_param branch). A falsy
    #   source (0/0.0/false, an empty mapping, an empty string) is
    #   skipped by the action's `if groups:` truthiness check entirely. A
    #   LIST whose MEMBERS aren't all strings crashes the member loop's
    #   `group_name.strip()` at the first non-string member - see
    #   list_member_attribute_crash. A groups failure precedes the
    #   non-string-name validation and the empty-name crash below (the
    #   action handles groups before it constructs its AddHost result),
    #   while the None-name check is the action's first raise and
    #   precedes all of them.
    # - name/hostname/host (real precedence, the FIRST PRESENT key wins -
    #   args.get returns a present key's value even when it is None or
    #   ""): a None value - the key absent everywhere, a YAML `name:`
    #   with no value (the parser wires literal nulls as NONE_SENTINEL),
    #   or a whole-span null template - raises AnsibleActionFail "name,
    #   host or hostname needs to be provided" BEFORE the groups
    #   handling: an un-prefixed fatal msg plus the collapsed one-segment
    #   "Task failed: <msg>" block.
    # - any OTHER non-string name (int/float/bool/dict/list, truthy or
    #   falsy) passes the action's `is None` check and then dies in the
    #   `host_name: str` field validation of Ansible's own AddHost result
    #   dataclass (ActionBase#add_host -> _task.AddHost): a TASK failure,
    #   NOT a whole-run abort, with "Task failed: AddHost.host_name must
    #   be <class 'str'> instead of <class '<type>'>". Older releases
    #   aborted the run at inventory.add_host instead ("Invalid host name
    #   supplied, expected a string but got ..."), so that older shape is
    #   a version difference, not a dropped branch.
    # - an empty-STRING name passes every check above (it IS a str) and
    #   fails inside inventory's add_dynamic_host - again a task failure,
    #   with "Task failed: Invalid empty host name provided:", the bare
    #   colon carrying no trailing space (live-verified byte-for-byte).
    private def add_host_literal_type_failure(task : Task, params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : JSON::Any?
      return nil unless task.module_name == "ansible.builtin.add_host" || task.module_name == "add_host"

      effective_name : String? = nil
      {"name", "hostname", "host"}.each do |name_key|
        if raw = params[name_key]?
          effective_name = raw
          break
        end
      end

      if effective_name.nil? || effective_name == Krikri::NONE_SENTINEL
        return Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => "name, host or hostname needs to be provided",
          "_ansible_action_level" => true,
        }.to_json), FAILED_KEY_ORDER_MSG_FIRST))
      end

      group_key : String? = nil
      group_raw : String? = nil
      {"groupname", "groups", "group"}.each do |key|
        if (value = params[key]?)
          group_key = key
          group_raw = value
          break
        end
      end

      if key = group_key
        raw = group_raw || ""
        if raw == Krikri::NONE_SENTINEL
          # None is falsy: the action's `if groups:` skips the whole
          # block, so a `groups:` after a null `groupname:` is never even
          # type-checked (live-verified vs 2.21.6, issue #2630).
        elsif native = Krikri.non_string_scalar(raw)
          # A parser-marked literal: its NATIVE type decides, exactly as
          # in real's `isinstance(groups, list/str)` chain.
          case native.raw
          when Array
            if bare = list_member_attribute_crash(native.to_json, "strip")
              return literal_crash_result(bare)
            end
          when Hash
            # An empty mapping is falsy and skips the block; a non-empty
            # one is neither list nor str (live-verified vs 2.21.6).
            return add_host_groups_failure(task, host, key, native, vars_context, substitutor) unless native.as_h.empty?
          when Nil, Bool, Int64, Float64
            return add_host_groups_failure(task, host, key, native, vars_context, substitutor) if Krikri.python_param_truthy?(raw)
          end
          # A marked STRING is a real str: comma-split, never a type error.
        elsif raw.starts_with?('{')
          # A literal YAML mapping (stringify_value's yaml.to_json) is
          # neither a list nor a str. An EMPTY mapping is falsy and skips
          # the block like any other falsy source; a non-empty one takes
          # real's AnsibleActionFail (live-verified vs 2.21.6, issue
          # #2630).
          return groups_must_be_a_list_failure(key) unless empty_json_mapping?(raw)
        elsif bare = list_member_attribute_crash(raw, "strip")
          return literal_crash_result(bare)
        end
      end

      # A NON_STRING_PARAM_PREFIX-marked STRING (a whole-span `{{ var }}`
      # whose value is the text "[]", see substitute_task_params' "[]"
      # case) is a real host name to Ansible, so only a genuinely
      # non-string native value takes the AddHost validation failure.
      if (native = Krikri.non_string_scalar(effective_name)) && !native.raw.is_a?(String)
        return literal_crash_result("AddHost.host_name must be <class 'str'> instead of <class '#{Krikri.python_value_class_path(native)}'>")
      end
      if effective_name.empty?
        # The bare colon carries no trailing space - the name's Python
        # str() renders nothing for an empty string (live-verified
        # byte-for-byte vs 2.21.6).
        return Krikri.add_host_inventory_failure("Invalid empty host name provided:")
      end
      nil
    end

    # Ansible's gather_facts ACTION plugin (2.13's `parallel:` option) pops
    # the option off the task args - `task_vars.pop('ansible_facts_parallel',
    # self._task.args.pop('parallel', None))`, so the var wins over the task
    # arg when both exist - and runs the survivor through
    # convert_bool.boolean() with its strict=True default BEFORE any fact
    # module runs. A value outside Ansible's BOOLEANS set raises the plain
    # TypeError "The value '<x>' is not a valid boolean. Valid booleans
    # include: ..." which fails the whole task (live-verified vs 2.21.6:
    # 'gedqpg' and the int 5 fail with that message, while the float 1.0 and
    # an explicit YAML null pass - null hits the `parallel is None` branch
    # and takes the module-count default without converting). The failure's
    # [ERROR] block is the same single collapsed segment set_fact's
    # `cacheable:` TypeError produces (see ResultDisplay#task_error_chain).
    # krikri's gather_facts plugin binary never saw the option, so the task
    # ran ok where real failed (issue #760).
    private def gather_facts_parallel_failure(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return nil unless task.module_name.split(".").last == "gather_facts"
      native = if var = vars_context["ansible_facts_parallel"]?
                 var
               else
                 parallel_arg_native(task, params, vars_context)
               end
      # Neither set, or an explicit Python None (YAML `parallel:`, a
      # templated null): the action's `parallel is None` branch picks the
      # module-count default and never reaches the conversion.
      return nil if native.nil? || native.raw.nil?
      return nil unless error = PluginHelpers::BoolConversion.strict_value_error(native)
      Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(JSON.parse({
        "changed" => false,
        "failed"  => true,
        "msg"     => "Task failed: #{error}",
      }.to_json), FAILED_KEY_ORDER_EXCEPTION_FIRST))
    end

    # The gather_facts action resolves its fact modules from FACTS_MODULES
    # (the `ansible_facts_modules` variable outranks ANSIBLE_FACTS_MODULES,
    # whose default is ['smart']) and dispatches every one of them. A name
    # that resolves to no module fails the task with the loader's own "The
    # module <name> was not found in configured module paths" instead of
    # gathering with setup - krikri only ever ran setup, so a bogus
    # configured module reported ok (issue #2898). The failure is raised on
    # the CONTROLLER inside the action plugin, which is why its [ERROR]
    # block is the single collapsed "Task failed: <message>" segment (see
    # ResultDisplay's _ansible_action_level route).
    private def gather_facts_modules_failure(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return nil unless task.module_name.split(".").last == "gather_facts"
      _, message = FactsModules.resolve(params, vars_context, task.role_path, source_root)
      return nil unless message
      Krikri.mark_raised_action_exception(Krikri.mark_failed_key_order(JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{message}",
        "_ansible_error_detail" => message,
        "_ansible_action_level" => true,
      }.to_json), FAILED_KEY_ORDER_CHANGED_FIRST))
    end

    # The `parallel` value's native JSON::Any, decoded from the strings-only
    # param wire exactly like SetFactActionPlugin#cacheable_native does for
    # `cacheable:` (same three wire shapes: the literal-null sentinel, the
    # parser's non-string-literal marker, and the whole-span templated
    # expression's native-type prefix). nil when the task arg is absent.
    private def parallel_arg_native(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : JSON::Any?
      raw = params["parallel"]? || return nil
      if raw == Krikri::NONE_SENTINEL
        JSON::Any.new(nil)
      elsif raw.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        begin
          Krikri.decode_native_wire_json(raw[Krikri::NATIVE_TYPED_PREFIX.size..])
        rescue JSON::ParseException
          JSON::Any.new(raw)
        end
      elsif native = Krikri.non_string_scalar(raw)
        native
      elsif members = Krikri.list_param_members(raw)
        JSON::Any.new(members)
      elsif task.literal_params.try(&.["parallel"]?)
        # A literal container/scalar the playbook wrote keeps its YAML
        # type in LiteralParam, but the flat wire comma-joins a scalar
        # list (issue #3443) - typed_plugin_param recovers the native
        # value (with its wire-staleness guard) so boolean() sees the
        # list real sees, not flattened text.
        typed_plugin_param(task, "parallel", raw, vars_context)
      else
        JSON::Any.new(raw)
      end
    end

    # The `_ansible_gather_async` wire value a gather_facts: task carries
    # into the gatherer: Ansible's action runs its fact module under
    # async_wrapper whenever `parallel` (a task arg, or the
    # ansible_facts_parallel var, which wins) resolves truthy, and only
    # that form's failed module result carries the discovery warning and
    # the job-id/finished keys. An unset (or null) parallel falls back to
    # the action's module-count default, which is a single setup module
    # here, i.e. serial. An invalid value never reaches this: the strict
    # conversion failed the task first (gather_facts_parallel_failure).
    private def gather_async_param(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any), entries : JSON::Any? = nil) : String
      native = vars_context["ansible_facts_parallel"]? || parallel_arg_native(task, params, vars_context)
      # Unset, the action defaults `parallel` to True for more than one
      # FACTS_MODULES entry and False for one (gather_facts.py's run()).
      return ((entries.try(&.as_a?).try(&.size) || 0) > 1).to_s if native.nil? || native.raw.nil?
      (PluginHelpers::BoolConversion.strict_value(native) || false).to_s
    end

    # The task's wire-string params as native values - the shape the
    # gather_facts action's `_get_module_args` pops read (a marked
    # non-string literal or a whole-span native template decodes to its
    # JSON value, the None sentinel to nil, everything else stays the
    # string it is). Mirrors parallel_arg_native's wire decoding for a
    # whole arg map.
    private def native_task_args(params : Hash(String, String)) : Hash(String, JSON::Any)
      native = Hash(String, JSON::Any).new
      params.each do |key, value|
        native[key] = if value == Krikri::NONE_SENTINEL
                        JSON::Any.new(nil)
                      elsif members = Krikri.list_param_members(value)
                        JSON::Any.new(members)
                      elsif parsed = Krikri.native_typed_scalar(value) || Krikri.non_string_scalar(value)
                        parsed
                      else
                        JSON::Any.new(value)
                      end
      end
      native
    end

    # Ansible's group_by/add_host action plugins iterate a YAML list arg's
    # members with plain string ops (group_by's
    # `[name.replace(' ', '-') for name in parent_groups]`, add_host's
    # `group_name.strip()`), so a non-string MEMBER crashes the action -
    # "'<type>' object has no attribute '<attr>'" - at the FIRST such
    # member in list order (live-verified vs 2.21.6 for
    # int/float/bool/nil/dict/list members on both params). Members reach
    # these hooks as either the parser's JSON array wire (a dict/container
    # member, or any add_host group list - see parse_module_params' own
    # add_host branch - keeps the native member types in the JSON itself)
    # or its comma-joined wire with NON_STRING_MEMBER_PREFIX-marked
    # non-string members. Returns the bare crash message, or nil when
    # every member is a string (or the value is a plain string that merely
    # looks like a list - the same JSON-decode ambiguity the add_host
    # plugin's own parse_group_names already accepts).
    private def list_member_attribute_crash(raw : String, attribute : String) : String?
      if members = Krikri.list_param_members(raw)
        members.each do |item|
          unless item.as_s?
            return "'#{Krikri.python_value_type_name(item)}' object has no attribute '#{attribute}'"
          end
        end
        return nil
      end
      parsed = begin
        raw.starts_with?('[') ? JSON.parse(raw) : nil
      rescue JSON::ParseException
        nil
      end
      if parsed && (items = parsed.as_a?)
        items.each do |item|
          unless item.as_s?
            return "'#{Krikri.python_value_type_name(item)}' object has no attribute '#{attribute}'"
          end
        end
        return nil
      end
      return nil unless raw.includes?(Krikri::NON_STRING_MEMBER_PREFIX)
      raw.split(',').each do |part|
        next if part.empty? || !part.starts_with?(Krikri::NON_STRING_MEMBER_PREFIX)
        if native = Krikri.non_string_member_scalar(part)
          return "'#{Krikri.python_value_type_name(native)}' object has no attribute '#{attribute}'"
        end
      end
      nil
    end

    # Data-driven module argument validation (see ArgspecValidator): the
    # failing result JSON for this task's module args, or nil when
    # validation passes or does not apply. Ansible runs these checks
    # inside the module's own AnsibleModule init - i.e. after the action
    # plugin stage, before any module-side file access - which is exactly
    # where the two callers of this hook sit.
    # Modules that ship an ACTION plugin declaring _supports_check_mode =
    # False: ActionBase#run raises AnsibleActionSkip for those before the
    # module binary is ever dispatched, so not even the module's own
    # argument validation runs (uri, live-verified against 2.21.6: an
    # unsupported parameter or a bogus status_code element SKIPS under
    # --check). A module WITHOUT such an action plugin - tempfile,
    # wait_for and community.mysql's - does run its AnsibleModule init
    # under --check: basic.py validates the argument spec first and only
    # then hits its supports_check_mode exit_json gate, so those modules'
    # spec rejections must still fire in check mode.
    ACTION_SKIPS_CHECK_MODE_MODULES = %w[
      ansible.builtin.uri
    ]

    private def argspec_validation_result(
      task : Task,
      params : Hash(String, String),
      vars_context : Hash(String, JSON::Any),
      action_level_only : Bool,
      check_mode : Bool = false,
      task_environment : Hash(String, String)? = nil,
    ) : JSON::Any?
      if handled = argspec_guard_phase(task, params, vars_context, action_level_only, check_mode)
        return handled
      end
      failure = argspec_filter_phase(task, params, vars_context, action_level_only, check_mode, task_environment)
      return nil unless failure
      argspec_build_failure_phase(task, params, action_level_only, failure)
    end

    # argspec_validation_result's action-level guards, moved verbatim
    # out of it (issue #3445). Returns a failure result when one fires.
    private def argspec_guard_phase(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any), action_level_only : Bool, check_mode : Bool) : JSON::Any?
      # Task._post_validate_args refuses a free-form `_raw_params` argument
      # for an action that does not declare supports_raw_params before any
      # action plugin or module argspec runs.
      if action_level_only
        if refusal = raw_params_refusal_result(task, params)
          return refusal
        end
      end
      # Role-private library/ modules and the py_module runner run real
      # Python whose spec we don't know - nothing to validate against.
      return nil if task.unavailable_module
      # The service ACTION plugin calls args.get('use', 'auto').lower()
      # before it resolves a backend or validates any module arg: a native
      # non-string `use` (a list of strings flattens to plain text on the
      # params wire, so the plugin cannot see it) is an uncaught
      # AttributeError reported as a bare "Task failed: '<type>' object has
      # no attribute 'lower'". Python tags literal scalars/containers.
      if action_level_only
        if failure = service_use_literal_type_failure(task)
          return failure
        end
      end
      action_name = task.action_name || task.module_name
      # ActionBase.run's async refusal precedes the action's own argument
      # validation for every dispatched action BUT debug, whose plugin
      # validates its spec before calling super().run() (action/debug.py;
      # assert/template/set_fact/fail/pause/add_host and ansible.posix's
      # synchronize all call super() first). A typo'd option beside async:
      # therefore reports the async refusal for those and the spec error
      # for debug (live-verified vs 2.21.6, issue #2790). debug is covered
      # once its spec passes, by ActionPluginManager.execute_action.
      if action_level_only && (ActionPluginManager.has_action_plugin?(task.module_name) ||
         task.module_name.split(".").last == "async_status") &&
         !debug_module?(task) && !ActionPluginManager.supports_async?(task.module_name)
        if (seconds = task.async_seconds) && seconds != 0
          return action_failure_result("This action (#{action_name}) does not support async.")
        end
      end
      # uri is the one module krikri ships whose Ansible side opts out of
      # check mode at the ACTION layer (`_supports_check_mode = False` in
      # plugins/action/uri.py), so ActionBase.run raises AnsibleActionSkip
      # before the action plugin body - before the src: staging and
      # form-multipart guard that uri_action_failure emulates below, and
      # long before the module's own argument-spec validation. Under
      # --check an invalid bool:, a missing url: or an unreachable src:
      # therefore skips instead of failing (live-verified vs 2.21.6; the
      # registered result is exactly {changed, failed, skipped, msg}).
      if check_mode && action_level_only && task.module_name == "ansible.builtin.uri"
        return JSON.parse({
          "skipped" => true,
          "msg"     => "This action (#{action_name}) does not support check mode.",
          "changed" => false,
          "failed"  => false,
        }.to_json)
      end
      # wait_for_connection's action plugin runs its int() conversions of the
      # four numeric args BEFORE its check-mode return, which itself precedes
      # ActionBase.run's async and _VALID_ARGS rejections (issue #2567,
      # live-verified vs 2.21.6). Reproduce that exact order:
      #
      # - a conversion failure wins over everything (and over typo'd options,
      #   issue #1283/#1284), reported with int()'s own exception text;
      # - then check mode returns dict(skipped=True) with no msg (issue
      #   #1084/#2678);
      # - then async is refused - the action does not support it;
      # - only after that does the _VALID_ARGS option rejection run, so an
      #   unknown option like `slepe` fails "Invalid options for ..." once
      #   the numeric args converted cleanly.
      #
      # The conversion helper is shared with plugins/wait_for_connection.cr
      # and is Python's int() over the param's YAML TYPE, not its text: an
      # unquoted `timeout: 5` is a marked native int (the normal spelling),
      # and the old text-only probe here treated every such literal as
      # "not convertible", bailing out of the option rejection entirely -
      # a typo'd/hallucinated option beside an ordinary `timeout: 5` was
      # silently accepted where real fails.
      if action_level_only && task.module_name == "ansible.builtin.wait_for_connection"
        if error = wait_for_connection_int_conversion_error(params)
          return action_failure_result("Task failed: #{error}")
        end
        if check_mode
          return JSON.parse({"skipped" => true, "failed" => false, "changed" => false}.to_json)
        end
        if error = wait_for_connection_async_error(task, vars_context, action_name)
          return action_failure_result(error)
        end
      end
      nil
    end

    # argspec_validation_result's post-validate filtering, moved
    # verbatim out of it (issue #3445). Returns the surviving failure.
    private def argspec_filter_phase(task : Task, params : Hash(String, String), vars_context : Hash(String, JSON::Any), action_level_only : Bool, check_mode : Bool, task_environment : Hash(String, String)?) : ArgspecValidator::Failure?
      action_name = task.action_name || task.module_name
      failure = ArgspecValidator.validate(action_name, task.module_name, params, vars_context, task_environment, task.args_supplied_keys, module_level_only: !action_level_only)
      return nil unless failure
      # The pre-action hook (action_level_only) takes only the
      # action-plugin-level failures; the post-action hook takes only
      # the module-level ones.
      return nil if failure.action_level? != action_level_only
      # Ansible's copy action - which template: delegates to - short-circuits
      # in check mode the moment the checksums differ (copy.py:288-293:
      # "result['changed'] = True; return result"), so the copy module's
      # own spec never rejects the template-only leftovers under --check
      # (live-verified vs 2.21.6). The module-level failures of the
      # template: delegation are therefore skipped in check mode; the
      # action-level ones (src/dest presence) still fire, exactly like
      # Ansible's action plugin. A truthy remote_src is the one exception:
      # that branch dispatches the copy module right away (copy.py:466),
      # so its spec - unsupported parameters included - does run under
      # --check too.
      return nil if check_mode && !action_level_only &&
                    task.module_name == "ansible.builtin.template" && !remote_src_param?(params)
      # A module whose ACTION plugin declares _supports_check_mode = False
      # never reaches its AnsibleModule init under --check (ActionBase#run
      # raises AnsibleActionSkip "This action (...) does not support check
      # mode." before any argument validation), so its module-level spec
      # checks are skipped too. Modules without such an action plugin are
      # NOT in this set: their module binary runs and validates first.
      return nil if check_mode && !action_level_only && ACTION_SKIPS_CHECK_MODE_MODULES.includes?(task.module_name)
      # ... and outside check mode the copy MODULE only runs when the
      # bytes actually have to move. See copy_module_never_runs?.
      return nil if !action_level_only && copy_module_never_runs?(task, params, check_mode)
      failure
    end

    # argspec_validation_result's failure-result construction, moved
    # verbatim out of it (issue #3445).
    private def argspec_build_failure_phase(task : Task, params : Hash(String, String), action_level_only : Bool, failure : ArgspecValidator::Failure) : JSON::Any
      if failure.key_join_crash? || failure.serialization_crash? || failure.action_crash?
        # Uncaught controller-side Python exceptions (issues #3627 and
        # #3909): their fatal msg carries the "Task failed: " brief while
        # the [ERROR] block shows the bare detail under the task Origin.
        detail = failure.msg
        result = {} of String => JSON::Any
        result["changed"] = JSON::Any.new(false) unless failure.omit_changed?
        result["failed"] = JSON::Any.new(true)
        result["msg"] = JSON::Any.new("Task failed: #{detail}")
        result["_ansible_error_detail"] = JSON::Any.new(detail)
        result["_ansible_action_level"] = JSON::Any.new(true)
        built = JSON.parse(result.to_json)
        return Krikri.mark_raised_action_exception(built)
      end
      # Ansible's fail_json shape for an argument-spec rejection: the
      # module's own kwargs lead (a copy module's always-present diff:[],
      # then failed+msg), then the controller backfills changed and
      # exception ("(traceback unavailable)") - the same order
      # PluginResult's own failed_default_order emits. Built in that order
      # here rather than insertion-ordered by assignment; registered
      # output then passes through ResultShape.normalize_registered!,
      # which restacks it into 2.21.6's UnifiedTaskResult order
      # (live-verified vs 2.21.6: changed, failed, warnings,
      # ansible_facts, exception, msg, diff, checksum for a copy spec
      # failure).
      result = {} of String => JSON::Any
      # copy's module-level failure keeps Ansible's always-present "diff" key
      # (an empty LIST): a registered failed copy shows "diff": [] for the
      # argspec case too (live-verified vs 2.21.6) - the plugin's own
      # post-processing adds it to every copy result that reaches the
      # module binary, so the controller-simulated ones need it here.
      result["diff"] = JSON::Any.new([] of JSON::Any) if task.module_name == "ansible.builtin.copy" && !action_level_only
      result["failed"] = JSON::Any.new(true)
      result["msg"] = JSON::Any.new(failure.msg)
      # copy/template: Ansible's action plugin computes the source SHA1
      # before the module runs and merges it into the failed result, so
      # the fatal dump carries "checksum" for these two modules - but
      # only where Ansible's action plugin actually reaches the
      # checksum-merging tail (live-verified vs 2.21.6): template:'s
      # delegation reaches it unless the delegated copy took ITS
      # remote_src branch, which returns the module result directly
      # (copy.py:466-468) and never adds a checksum - only the _copy_file
      # path (content:, or a controller-side src with remote_src falsy)
      # does. (Only for MODULE-level failures: the action plugin's own
      # required-argument checks fail before it computes any checksum.)
      if !action_level_only &&
         ((task.module_name == "ansible.builtin.template" && !remote_src_param?(params)) ||
         (task.module_name == "ansible.builtin.copy" &&
         (params.has_key?("content") || !remote_src_param?(params))))
        if checksum = copy_source_checksum(params)
          result["checksum"] = JSON::Any.new(checksum)
        end
      end
      # A controller-side failure with no changed key at all (the
      # omit_changed shape) skips the backfill entirely - see
      # PluginResult#omit_changed.
      unless failure.omit_changed?
        result["changed"] = JSON::Any.new(false)
        result["exception"] = JSON::Any.new("(traceback unavailable)")
      end
      # The module whose payload real ansible imports for this task
      # deprecates its ansible.module_utils._text imports BEFORE its own
      # argument validation, so a spec rejection like this one still carries
      # those deprecations - on the result (for register) and on the console
      # marker (live-verified vs 2.21.6: a `mount:` task missing src/fstype
      # prints both import lines and registers both entries) - when the
      # resolved release still makes those imports (see
      # Krikri::ModuleUtilsDeprecations' own 2.1.x-vs-2.2.x gate). Only
      # module-level failures take this path: an action-plugin-level one
      # never reaches the module at all.
      unless action_level_only
        # The module's AnsibleModule init would have emitted
        # _handle_aliases's option/alias warning before reaching the
        # failing spec check; a module CRASH result drops it (its wrapper
        # rebuilds the result without the collected warnings).
        unless failure.module_crash?
          alias_warnings = ArgspecValidator.alias_warnings(task.module_name, params)
          result["warnings"] = JSON::Any.new(alias_warnings.map { |text| JSON::Any.new(text) }) unless alias_warnings.empty?
        end
        collection_version = CollectionIndex.module_provider_version(task.module_name, @playbook_dir)
        if texts = module_utils_import_deprecation_texts(task.module_name, collection_version)
          result["deprecations"] = JSON::Any.new(
            ModuleUtilsDeprecations.text_import_deprecation_result_entries(task.module_name, collection_version))
          result["_ansible_core_deprecations"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
        end
      end
      built = JSON.parse(result.to_json)
      # An action-plugin-level rejection is a RAISED AnsibleActionFail
      # (ActionBase.run's _VALID_ARGS/async checks, uri's controller-side src
      # probe, template's arg checks): real never reaches its changed_when:/
      # failed_when: evaluation for it (see
      # Krikri::RAISED_ACTION_EXCEPTION_KEY).
      Krikri.mark_raised_action_exception(built) if failure.action_level?
      built
    end

    # Ansible-core 2.21's deprecated ansible.module_utils import warnings for
    # one module, nil when it imports none - for this release line or at all
    # (see Krikri::ModuleUtilsDeprecations).
    private def module_utils_import_deprecation_texts(module_name : String, collection_version : String?) : Array(String)?
      texts = ModuleUtilsDeprecations.text_import_deprecation_texts(module_name, collection_version)
      texts.empty? ? nil : texts
    end

    # Real's AnsiballZ builder searches a role's own module_utils/ BEFORE
    # ansible-core's, so a role that vendors `module_utils/urls.py` - the
    # usual way a role pinned itself against an older core's urls helpers -
    # REPLACES core's copy inside every module payload a task in that role
    # runs. The vendored file's own imports then execute with the module,
    # and its deprecated `_text` imports deprecate exactly like the
    # module's own would, however deep the module sits from the import
    # statement that pulled it in (live-verified vs 2.21.6,
    # issue #2217). A native plugin has no python payload to import the
    # file with, so the model lands on the result here, controller-side,
    # where the role tree is visible.
    private def attach_role_module_utils_shadow_deprecations(task : Task, result : JSON::Any) : JSON::Any
      return result unless ModuleUtilsDeprecations.payload_shadows_role_module_utils?(task.module_name)
      hash = result.as_h? || return result
      # Only a payload that really ran imports anything: an unreachable
      # host, a dispatch-level failure that produced no module JSON, and a
      # skipped result - which every plugin here reports from the ACTION
      # layer, before a module exists - all leave the import unexecuted.
      return result if hash["unreachable"]?.try(&.as_bool?)
      return result if hash["_connection_failure"]?.try(&.as_bool?)
      return result if hash["skipped"]?.try(&.as_bool?)
      files = PythonModuleRunner.collect_module_utils_files(task.role_path, @playbook_dir)
      return result if files.empty?
      texts = ModuleUtilsDeprecations.role_shadow_import_deprecation_texts(task.module_name, files)
      return result if texts.empty?

      existing_entries = hash["deprecations"]?.try(&.as_a?) || [] of JSON::Any
      existing_msgs = existing_entries.compact_map { |entry| entry["msg"]?.try(&.as_s?) }
      fresh_entries = ModuleUtilsDeprecations
        .role_shadow_import_deprecation_result_entries(task.module_name, files)
        .reject { |entry| existing_msgs.includes?(entry["msg"].as_s) }
      unless fresh_entries.empty?
        hash["deprecations"] = JSON::Any.new(existing_entries.to_a + fresh_entries)
      end

      existing_texts = hash["_ansible_core_deprecations"]?.try(&.as_a?) || [] of JSON::Any
      fresh_texts = texts.reject do |text|
        existing_texts.any? { |present| present.as_s? == text }
      end
      unless fresh_texts.empty?
        hash["_ansible_core_deprecations"] = JSON::Any.new(
          existing_texts.to_a + fresh_texts.map { |text| JSON::Any.new(text) })
      end
      JSON::Any.new(hash)
    end

    # The first Python int() failure among wait_for_connection's four
    # numeric args, converted in the action plugin's own order
    # (connect_timeout, delay, sleep, timeout); nil when all four convert.
    # Shared with the plugin so the pre-action hook and the direct-dispatch
    # body can never disagree about which values survive (issue #2567).
    private def wait_for_connection_int_conversion_error(params : Hash(String, String)) : String?
      {"connect_timeout", "delay", "sleep", "timeout"}.each do |name|
        _, error = Krikri.python_int_arg(params[name]?, 0)
        return error if error
      end
      nil
    end

    # Real's ActionBase.run refuses async for wait_for_connection ("This
    # action (...) does not support async.") - its action plugin never sets
    # _supports_async - but only after the action plugin's own int()
    # conversions and check-mode return, hence this gate's position. The
    # keyword can still be raw text here (the executor resolves templated
    # async after this point), so resolve it the way the async dispatch
    # does.
    private def wait_for_connection_async_error(task : Task, vars_context : Hash(String, JSON::Any), action_name : String) : String?
      seconds = task.async_seconds
      if seconds.nil? && (raw = task.async_raw)
        begin
          seconds = substitute_async_value(VarSubstitutor.new(vars: vars_context).substitute(raw))
        rescue ex
          # An unresolvable async value is left to the async dispatch, which
          # reports it; only a template failure is answered here (no error
          # yet, so no async refusal).
          raise ex unless ex.is_a?(UndefinedVariableError) || TaskExecutor.template_failure_class?(ex)
          return nil
        end
      end
      return nil unless seconds && seconds != 0
      "This action (#{action_name}) does not support async."
    end

    # The service ACTION plugin's `use:` must be a string: `.lower()` on a
    # literal scalar/container raises an uncaught AttributeError (the
    # task-arg values arrive tagged in real Ansible). Matched to 2.21.6.
    private def service_use_literal_type_failure(task : Task) : JSON::Any?
      return nil unless task.module_name.split(".").last == "service"
      literal = task.literal_params.try(&.["use"]?)
      return nil unless literal
      native = literal.value
      return nil unless native
      type_name = case native.raw
                  when Bool    then "bool"
                  when Int64   then "_AnsibleTaggedInt"
                  when Float64 then "_AnsibleTaggedFloat"
                  when Array   then "_AnsibleTaggedList"
                  when Hash    then "_AnsibleTaggedDict"
                  when Nil     then "NoneType"
                  end
      return nil unless type_name
      wording = "'#{type_name}' object has no attribute 'lower'"
      Krikri.mark_raised_action_exception(JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{wording}",
        "exception"             => "(traceback unavailable)",
        "_ansible_error_detail" => wording,
        "_ansible_action_level" => true,
      }.to_json))
    end

    # The action-level failure shape Ansible's controller gives a result the
    # action plugin never produced through a module: failed/msg plus the
    # backfilled changed and "(traceback unavailable)" marker (the same
    # shape the argument-spec rejection tail builds below).
    private def action_failure_result(msg : String) : JSON::Any
      Krikri.mark_raised_action_exception(JSON.parse({
        "failed"    => true,
        "msg"       => msg,
        "changed"   => false,
        "exception" => "(traceback unavailable)",
      }.to_json))
    end

    # Whether Ansible's copy ACTION plugin leaves the copy MODULE unexecuted
    # for this task - in which case the copy module's own argument spec
    # (its `type: bool` conversions, its unsupported-parameter check)
    # never runs and can never fail the task. The ways that happens
    # (copy.py, live-verified vs 2.21.6):
    #
    # - remote_src is truthy: the opposite - the action plugin hands the
    #   whole task straight to the module (copy.py:466), so the module
    #   always runs and its spec always applies;
    # - the action plugin's own _copy_file decides nothing has to be
    #   transferred: under --check it returns changed=True as soon as the
    #   checksums differ (copy.py:288-293), and when the destination
    #   already holds the source's content it skips the transfer
    #   altogether and dispatches ansible.legacy.file - with copy's
    #   copy-only options (backup, local_follow, remote_src, validate,
    #   checksum, directory_mode, content, src) STRIPPED, so they are
    #   never validated either;
    # - force is falsy and the destination already exists: _copy_file's
    #   dest stat is the first thing it reads, and the exists-and-not-force
    #   branch returns before any transfer (copy.py:280-283), so the
    #   module - and the unsupported-parameter rejection a typo'd option
    #   would trigger there - never runs either (issue #1805: `content:` +
    #   `force: false` against an existing 0444 file, with dest_bogus and
    #   group_bogus alongside, reports ok on real).
    #
    # The checksum comparison and the dest probe are only made when both
    # paths are readable on the controller (a local connection, or a
    # destination the executor can stat); for a genuinely remote
    # destination the branch is left undecided, which keeps the module's
    # spec applied.
    private def copy_module_never_runs?(task : Task, params : Hash(String, String), check_mode : Bool) : Bool
      return false unless {"ansible.builtin.copy", "ansible.builtin.template"}.includes?(task.module_name)
      return false if remote_src_param?(params)
      return true if check_mode
      return true if copy_force_false_against_existing_dest?(params)
      return false if copy_content_given?(params)
      src = params["src"]?
      dest = params["dest"]?
      return false unless src && dest && Krikri.non_string_native_scalar(src).nil? && Krikri.non_string_native_scalar(dest).nil?
      # Both probes must never RAISE: a controller path the invoking user
      # cannot read (dest like /root/... on a non-root controller, EACCES
      # up the path) makes Crystal's File.file? throw instead of returning
      # false, and a throw here escaped as a controller-side crash
      # (geometrylabs.polkadot_library, round 1500139 - the same
      # exception class as ArgspecValidator#defers_to_unarchive_action?'s).
      # Unreadable means "cannot confirm equal content" - the branch stays
      # undecided, exactly like a genuinely remote destination.
      return false unless both_readable_files?(src, dest)
      Digest::SHA1.hexdigest(File.read(src)) == Digest::SHA1.hexdigest(File.read(dest))
    end

    # Whether _copy_file's exists-and-not-force branch would return before
    # the module runs (issue #1805, see copy_module_never_runs?). Ansible
    # reads force through boolean(strict=False) with a default of yes, so
    # every present spelling that is not a boolean-true one - a typo like
    # `false`-with-a-typo included - counts as false there; only force's
    # absence keeps the module's spec applied. A dir dest is left
    # undecided: the src: path re-stats dest/<basename> before this check,
    # so the module can still run.
    private def copy_force_false_against_existing_dest?(params : Hash(String, String)) : Bool
      force = params["force"]?
      return false if force.nil? || Krikri.lenient_boolean_true?(force)
      dest = params["dest"]?
      return false unless dest && Krikri.non_string_native_scalar(dest).nil?
      readable_file?(dest)
    end

    # File.file? over one controller path, false on any unreadable path
    # instead of raising (see copy_module_never_runs?).
    private def readable_file?(path : String) : Bool
      File.file?(path)
    rescue File::Error
      false
    end

    # File.file? over two controller paths, false on any unreadable path
    # instead of raising (see copy_module_never_runs?).
    private def both_readable_files?(src : String, dest : String) : Bool
      readable_file?(src) && readable_file?(dest)
    end

    # SHA1 of the source content a copy/template task would deploy - the
    # value Ansible's copy action plugin puts in its result (live-verified:
    # sha1 of the content string, or of the source FILE's bytes when src
    # is a controller file; nothing when src is remote or missing).
    private def copy_source_checksum(params : Hash(String, String)) : String?
      content = params["content"]?
      # Same predicate as copy_content_given? without re-walking Hash#[]'s
      # nilable union, so no not_nil! is needed to satisfy the linter.
      if content && content != Krikri::NONE_SENTINEL
        # A template whose source was not valid UTF-8 carries one
        # private-use twin per undecodable byte. Real stages the action
        # plugin's tempfile with the original bytes restored
        # (template.py's to_bytes(..., errors='surrogate_or_strict'), a
        # utf-8 output_encoding) and hashes THAT file, so the
        # twin-escaped string's own bytes report an SHA1 no file has
        # (live-verified vs 2.21.6: a binary template rejected by the
        # copy spec, issue #1619).
        # The content still carries the param wire's escape tokens for
        # marker-namespace characters (NUL included); real hashes the actual
        # deployed bytes, so restore them before hashing.
        real_content = Krikri.unescape_user_markers(content)
        if params["_template_surrogate_escape"]?.presence
          return Digest::SHA1.hexdigest(Krikri::SurrogateEscape.encode(real_content))
        end
        return Digest::SHA1.hexdigest(real_content)
      end
      # A truthy remote_src (in whatever spelling, marked literal
      # included) means the action plugin handed the task to the module
      # without ever computing a local checksum.
      return nil if Krikri.lenient_boolean_true?(params["remote_src"]?)
      src = params["src"]?
      return nil unless src && File.exists?(src) && !directory_or_unreadable?(src)
      Digest::SHA1.hexdigest(File.read(src))
    end

    # File.directory? for a controller path, true when the path cannot be
    # read at all (EACCES must not escape as a controller-side crash the
    # way a bare File.directory? would - same exception class as
    # ArgspecValidator#defers_to_unarchive_action?'s probe).
    private def directory_or_unreadable?(path : String) : Bool
      File.directory?(path)
    rescue File::Error
      true
    end

    # Adds stdout_lines/stderr_lines (Ansible behavior - each module
    # that has stdout/stderr sets these itself; krikri derives them
    # centrally here instead) to a plugin result. Shared by register_result
    # below (for later tasks referencing the registered var) AND
    # apply_changed_failed_when (executor_run_loop.cr) building its own
    # eval_context for the SAME task's own changed_when:/failed_when: -
    # those must see the identical augmented shape, not the plugin's raw
    # result.
    private def with_command_lines_augmented(result : JSON::Any) : JSON::Any
      result_hash = result.as_h.dup

      # ansible-core 2.21.6 derives stdout_lines/stderr_lines for EVERY
      # result carrying stdout/stderr (ansible._internal._task.
      # UnifiedTaskResult.as_result_dict), pause included - a registered
      # pause result carries both (live-verified vs 2.21.6, issue #2657).
      #
      # Only derive a *_lines companion the result does not already
      # carry (real's as_result_dict guard): a job file's own
      # stdout_lines - even null - rides verbatim over the derived
      # split, and a falsy non-string stdout derives the empty list
      # while a truthy non-string one crashed earlier in the result
      # build, never reaching this derivation.
      if !result_hash.has_key?("stdout_lines") && result_hash.has_key?("stdout")
        stdout = result_hash["stdout"]
        text = stdout.as_s? || (Krikri::AsyncJobs.python_truthy?(stdout) ? nil : "")
        if text
          result_hash["stdout_lines"] = JSON::Any.new(ansible_splitlines(text).map { |line| JSON::Any.new(line) })
        end
      end

      if !result_hash.has_key?("stderr_lines") && result_hash.has_key?("stderr")
        stderr = result_hash["stderr"]
        text = stderr.as_s? || (Krikri::AsyncJobs.python_truthy?(stderr) ? nil : "")
        if text
          result_hash["stderr_lines"] = JSON::Any.new(ansible_splitlines(text).map { |line| JSON::Any.new(line) })
        end
      end

      JSON::Any.new(result_hash)
    end

    # Register task result as a variable
    private def register_result(host : Host, register_name : String, result : JSON::Any) : Nil
      registered = exported_result(result)
      store_registered_var(host, register_name, registered)
      # Write-time unsafe marking - the per-task context build marks these
      # stores too, but a host that never executes again would otherwise
      # never get its write marked, and a cross-host hostvars read of this
      # result would re-render its text on the reading host (see
      # VarSubstitutor.add_resolved_var_name's comment).
      UnsafeValues.mark_value(registered)
      VarSubstitutor.add_resolved_var_name(host.name, register_name)
      @hv_generation += 1
    end

    # Keys krikri rides on a live result for its own control flow but Ansible
    # exposes nowhere: `_ansible_*` controller markers and the transport's
    # `_connection_failure` flag (issue #3083: a debug: of a failed become
    # task's registered result printed it).
    private def strip_private_result_keys(hash : Hash(String, JSON::Any)) : Nil
      hash.reject! { |key, _| key.starts_with?("_ansible_") || key == "_connection_failure" }
    end

    # A task result as the play gets to see it, through register: and
    # through rescue:'s ansible_failed_result alike (both are ansible's
    # one exported form of the result).
    private def exported_result(result : JSON::Any) : JSON::Any
      # Strip private result keys before register: - Ansible never lets
      # them through (live-verified: assert:'s own `_ansible_verbose_always`
      # is absent from the registered var), and the assert plugins'
      # `_ansible_quiet` display marker is likewise controller-internal, not
      # part of the registered shape; `_connection_failure` is krikri's own
      # transport flag with no Ansible counterpart.
      #
      # `invocation` is stripped here too, when the 2.21 INJECT_INVOCATION
      # setting is off (its default): ansible-core's strategy plugin
      # (strategy/__init__.py, "register final results" block) deletes a
      # top-level `invocation` key from the clean copy it registers, and
      # 2.21 relaxed that strip for solo results exactly when the setting
      # is on (see the gated delete below for the live evidence). A
      # NON-looped register never exposes
      # `invocation` (stripped here), while each per-item entry inside a
      # LOOPED+registered task's `results[]` keeps its own `invocation`
      # intact (the strategy strip only touches the top-level dict) - so
      # this must stay out of the loop aggregation path in
      # executor_loops.cr.
      result_hash = result.as_h.dup
      apply_failed_key_order(result_hash)
      # The retry loop's "module succeeded, until never matched" marker has
      # to be read BEFORE the blanket _ansible_* strip below.
      no_exception_backfill = result_hash.has_key?("_ansible_no_exception_backfill")
      # An async_status result's registered order is its ACTION merge
      # order (the seeded base dict with the job file merged over it),
      # which the generic field-lead restack would scramble (the
      # started/stdout block would sink behind the tail) - the plugin
      # marks exactly those results to keep their wire order.
      strip_private_result_keys(result_hash)
      # Backstop for the module-exception projection: any result that
      # reached register: without passing normalize_module_result (a
      # python action plugin's returned dict, a loop aggregate built in
      # the executor, a controller-side builder) must still register
      # real 2.21.6's literal placeholder, never a genuine exception
      # string it happened to carry (issue #2671). The display twin was
      # already consumed by the [ERROR] block above, so replacing the
      # value in place (key order preserved) is all that remains.
      failed_now = result_hash["failed"]?
      if failed_now && Krikri.result_failed_flag(JSON::Any.new({"failed" => failed_now} of String => JSON::Any))
        detail = result_hash["exception"]?.try(&.as_s?)
        if detail && !detail.empty? && detail != "(traceback unavailable)"
          result_hash["exception"] = JSON::Any.new("(traceback unavailable)")
        end
      end
      # ansible-core 2.21's UnifiedTaskResult export: `changed` and
      # `failed` are plain bool properties - EVERY exported result carries
      # both (false included; live-verified vs 2.21.6 on when:-skipped solo
      # and loop-item registers), while `skipped`/`unreachable` export
      # only when true (`result or None`).
      result_hash["changed"] = JSON::Any.new(false) unless result_hash.has_key?("changed")
      result_hash["failed"] = JSON::Any.new(false) unless result_hash.has_key?("failed")
      # 2.21 keeps the controller-added `exception` placeholder on every
      # actually-failed registered result - live-verified on raw nonzero
      # and raw executable-not-found ignore_errors registers - regardless
      # of whether the result carried a key-order marker (the executable-
      # not-found branch builds its result without one). Suppressed
      # failures carry no `exception`; the failed_when handler moved it to
      # failed_when_suppressed_exception (or synthesized it there).
      backfill_failure_exception(result_hash, suppress: no_exception_backfill)
      # ansible-core 2.21 flipped INJECT_INVOCATION's default to false AND
      # relaxed the strategy's top-level strip with it: with the setting
      # off no module result carries `invocation` in the first place, and
      # with it on a solo (non-looped) registered result KEEPS its
      # `invocation` (live-verified vs 2.21.6: stat solo + looped, env and
      # `ansible_inject_invocation` var) while a LOOPED register's
      # top-level aggregate still never carries one. The env tier only
      # here - the `ansible_inject_invocation` var tier is honored where
      # vars_context exists (the attach sites), not at every one of this
      # function's 27 call sites.
      result_hash.delete("invocation") unless InvocationInjection.enabled?
      # ansible-core 2.21 rebuilds every registered result on the
      # UnifiedTaskResult dataclass: declared fields lead (changed, failed,
      # msg, rc, ...), the changed_when/failed_when verdicts follow, a loop
      # item's wrapper keys move ahead of the module payload, and the
      # module's own keys keep their relative order in the tail (see
      # ResultShape's comment for the live-verified shape table). Applied
      # here, at the single point every registered result passes through -
      # the slot apply_failed_key_order occupies for the legacy
      # module-order restore, whose tail this partition now wraps.
      ResultShape.normalize_registered!(result_hash)
      with_command_lines_augmented(JSON::Any.new(result_hash))
    end

    # Applies the real key order a controller-side action failure's
    # REGISTERED result carries (see Krikri::FAILED_KEY_ORDER_DEFAULT):
    # the order the action's builder marked the result with, plus the
    # `exception: "(traceback unavailable)"` key Ansible's fail_json adds on
    # every failure - including these, which krikri's own result builders
    # left out. Applied here, at the single point every registered result
    # passes through, so no individual builder has to know the rule.
    # The controller-added `exception: "(traceback unavailable)"` belongs
    # only to results that actually failed - an until-exhausted result whose
    # module SUCCEEDED carries none in 2.21 (live-verified: command:/bin/true
    # and debug: under `until: false` register changed/failed/msg/attempts
    # and no exception, while an until on a failing module does have one).
    # The retry loop marks such a result with _ansible_no_exception_backfill,
    # which this consumes.
    private def backfill_failure_exception(hash : Hash(String, JSON::Any), suppress : Bool = false) : Nil
      return if suppress
      return if hash.has_key?("exception")
      # A native non-bool failed that reads falsy (the async_status
      # job-file shapes: failed: 0/""/null) is no failure at all, so
      # no exception placeholder - its truthiness, not its type, is
      # the verdict (live-verified vs 2.21.6).
      failed = hash["failed"]?
      return unless failed
      return unless Krikri.result_failed_flag(JSON::Any.new({"failed" => failed} of String => JSON::Any)) ||
                    (failed.raw.is_a?(Bool) && failed.as_bool)
      hash["exception"] = JSON::Any.new("(traceback unavailable)")
    end

    private def apply_failed_key_order(hash : Hash(String, JSON::Any)) : Nil
      order = hash["_ansible_key_order"]?.try(&.as_a) || return
      # ansible-core 2.21 dropped the controller-added
      # `exception: "(traceback unavailable)"` from results the failed_when
      # suppression un-fails (live-verified: a suppressed `fail:` register
      # under 2.21.6 carries no `exception`) - the key belongs only to
      # results that are actually failed.
      backfill_failure_exception(hash, suppress: !hash.delete("_ansible_no_exception_backfill").nil?)
      # A result whose display shape omits `changed` (debug:'s own
      # fatalization failure) but whose registered shape carries it - see
      # the `_ansible_register_changed` marker.
      if hash.delete("_ansible_register_changed")
        hash["changed"] = JSON::Any.new(false)
      end
      ordered = Hash(String, JSON::Any).new
      order.each do |entry|
        key = entry.as_s?
        ordered[key] = hash[key] if key && hash.has_key?(key)
      end
      hash.each { |key, value| ordered[key] = value unless ordered.has_key?(key) }
      hash.clear
      ordered.each { |key, value| hash[key] = value }
    end

    # Run all notified handlers
  end
end
