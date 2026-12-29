require "../playbook_parser"

module Krikri
  class PlaybookParser
    # TaskInclude/HandlerTaskInclude allowlist (VALID_INCLUDE_KEYWORDS): any other
    # key aborts the run ('X' is not a valid attribute for a TaskInclude, rc=4) -
    # notably become* and notify: (issues #2893). import_* are NOT validated this
    # way (full Task FieldAttributes); consulted only by parse_include_* below.
    TASK_INCLUDE_VALID_KEYWORDS = Set{
      # The include-task keyword set ansible-core 2.21.6 accepts
      # (compatibility surface).
      "action", "args", "collections", "debugger", "ignore_errors",
      "loop", "loop_control", "loop_with", "name", "no_log",
      "register", "run_once", "tags", "timeout", "vars", "when",
      # FQCN forms of the include directive itself, accepted by
      # parse_task's `directive()` helper for "include_tasks" /
      # "include_role". The bare-name skip in validate_include_keys
      # matches the directive key passed in; the FQCN form
      # alongside has to be on the allowlist, otherwise
      # `ansible.builtin.include_tasks:` fails the same way
      # `become:` would. Same for include_role.
      "ansible.builtin.include_tasks", "ansible.builtin.include_role",
      "ansible.legacy.include_tasks", "ansible.legacy.include_role",
      # `with_<lookup>:` keys are legacy loop spellings that
      # Task.preprocess_data rewrites into loop:/loop_with: BEFORE the
      # include allowlist is consulted, so real never sees one in its
      # set difference - any lookup the loader can resolve is accepted
      # however it is spelled (githubixx.ansible_role_wireguard's
      # with_first_found, f5devcentral's with_subelements, ...). The
      # with_* route in allowed_include_key? answers that for every
      # lookup krikri's baked table knows; the names below are the ones
      # roles have hit in practice, listed explicitly so a stale table
      # cannot start rejecting them. An unresolvable name (with_groups:)
      # is not a loop keyword to real at all and stays refused here
      # (issue #2800).
      "with_first_found", "with_items", "with_dict", "with_nested", "with_together",
      "with_sequence", "with_indexed_items", "with_fileglob", "with_file",
      "with_subelements",
      # Everything else a plain Task accepts (delegate_to:, changed_when:,
      # environment:, until:, retries:, connection:, port:, ...) is
      # deliberately absent: real's TaskInclude/IncludeRole allowlist is
      # this set, and accepting one here would run the include where real
      # refuses it (rc 0 vs 4, issue #2893).
    }

    # HandlerTaskInclude's allowlist is TaskInclude's plus `listen:`
    # (handler_task_include.py's own union): a handler's include_tasks:
    # may be notified by topic, an ordinary task's include_tasks: may
    # not.
    HANDLER_TASK_INCLUDE_VALID_KEYWORDS = TASK_INCLUDE_VALID_KEYWORDS | Set{"listen"}

    # Typed whole-run refusal bypassing parse_tasks' per-task rescue (as
    # RemovedActionError does) - otherwise the offending task is silently
    # dropped. Also used for role meta unknown keys (issue #81) and non-attribute
    # wordings (issue #2893).
    class InvalidIncludeAttributeError < OptionalRenderError
      getter key : String
      getter kind : String

      def initialize(@key : String, @kind : String, render : String? = nil, message : String? = nil)
        super(message || "'#{@key}' is not a valid attribute for a #{@kind}", render)
      end
    end

    # Non-mapping `vars:` at any scope: Base._load_vars refuses the whole run
    # rc=4 ("Vars in a <class> must be specified as a dictionary.", Origin at
    # the value; live-verified vs 2.19.11). Carries the rendered stderr block.
    class NonDictVarsError < RenderedError
      def initialize(render : String)
        super(render, fallback: "vars must be a dictionary")
      end
    end

    # loop_control: refusals at task load, rc=4 before any banner (live-verified
    # vs 2.21.6, issue #1768): non-mapping, unknown key, non-string isa fields.
    # Carries the rendered stderr block.
    class LoopControlError < RenderedError
      def initialize(render : String)
        super(render, fallback: "invalid loop_control")
      end
    end

    # Validates include_tasks:/include_role: keys against the allowlist above;
    # offenders abort the whole play (AnsibleParserError, rc=4). Origin is at
    # the task mapping start, not the key (live-verified vs 2.19.11).
    private def self.validate_include_keys(task_hash : Hash(YAML::Any, YAML::Any), kind : String, directive_key : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, task_pos_prefix : String = "") : Nil
      key_strings = task_hash.keys.map(&.to_s)
      key_strings.each { |key_str| raise_loop_lookup_tombstone(key_str) if key_str.starts_with?("with_") }
      illegal = key_strings.reject { |key_str| allowed_include_key?(key_str, directive_key, kind) }
      return if illegal.empty?

      # Ansible raises on the first member of
      # `set(ds.keys()).difference(VALID_INCLUDE_KEYWORDS)`'s iteration order,
      # which is a hash-slot artifact of the KEY SET, not the playbook's own
      # key order (issue #2161: a `become:` + `become_user:` include line is
      # reported as `become_user` by Ansible even though `become:` is written
      # first). One offending key needs no ordering - both sides name it.
      key_str = illegal.size == 1 ? illegal.first : PythonSetOrder.first_rejected(key_strings, illegal)
      # Match Ansible's exact error message so any tooling
      # that greps for it stays compatible, and the user sees a
      # familiar shape pointing them at the offending key. The
      # typed exception (vs a bare `raise "..."`) is what the
      # parse_tasks rescue chain looks for to bypass the
      # graceful-degradation "Skipping task" path.
      render = nil
      if source_map && (pos = source_map.at?(task_pos_prefix))
        render = origin_error_render_at(
          "'#{key_str}' is not a valid attribute for a #{kind}",
          source_file, source_map, pos)
      end
      raise InvalidIncludeAttributeError.new(key_str, kind, render)
    end

    # load_list_of_tasks runs ModuleArgsParser(skip_action_validation=True) first
    # (live-verified vs 2.21.6, issue #2931): a second non-field key beside an
    # include/import directive is a conflicting-action refusal.
    private def self.raise_include_conflicting_action(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      hash = yaml.as_h?
      return unless hash
      # A block dict never reaches mod_args - helpers.py hands it straight to
      # Block.load, whose own attribute validation answers for stray keys.
      return if hash.has_key?("block")
      return unless hash.each_key.any? { |key| INCLUDE_DIRECTIVE_KEYS.includes?(key.to_s) }

      # mod_args resolves an action:/local_action: directive BEFORE walking the
      # keys, so it leads the message by its MODULE name, not `action`
      # (real: "conflicting action statements: debug, include_tasks").
      action = hash["action"]?.try { |value| old_style_directive_action(value) } ||
               hash["local_action"]?.try { |value| old_style_directive_action(value) }

      hash.each do |key, value|
        key_str = key.to_s
        # Field attributes are never action candidates; with_* keys are loop
        # keywords.
        next if NON_ACTION_TASK_KEYS.includes?(key_str)
        include_directive = INCLUDE_DIRECTIVE_KEYS.includes?(key_str)
        next unless include_directive || (!SPECIAL_KEYS.includes?(key_str) && !key_str.starts_with?("with_"))
        if chosen = action
          message = "conflicting action statements: #{chosen}, #{key_str}"
          raise ConflictingActionStatementsError.new(message,
            origin_error_render(message, source_file, source_map,
              task_source_prefix(source_prefix, index)))
        end
        # A stray key written BEFORE the directive is the action itself, so
        # mod_args type-checks its value: `foo: yes` is "unexpected parameter
        # type in action: <class 'bool'>", not a conflict (#parse_task's module
        # walk has the same rule). The directive's own value is left to the
        # include argument validation.
        if !include_directive && (class_name = unexpected_meta_param_type(value))
          message = unexpected_parameter_message(class_name)
          raise MetaActionTypeError.new(origin_error_render(message, source_file, source_map,
            task_source_prefix(source_prefix, index)))
        end
        action = key_str
      end
    end

    # An old-style action:/local_action: directive's module name as mod_args
    # splits it (`<module> [k=v ...]`, or the mapping form's module:), which
    # is what a conflict message names. The raw string is split, never
    # rendered, so a templated name stays literal there too.
    private def self.old_style_directive_action(value : YAML::Any) : String?
      text = value.as_s?
      if text.nil? && (mapping = value.as_h?)
        text = mapping["module"]?.try(&.as_s?)
      end
      return nil unless text
      stripped = text.strip
      return nil if stripped.empty?
      token = stripped[/\A(?:[^\s{]|\{\{.*?\}\})+/]?
      return token if token && !token.empty?
      first = stripped.split(/\s+/, 2)[0]?
      first && !first.empty? ? first : nil
    end

    private def self.allowed_include_key?(key_str : String, directive_key : String, kind : String) : Bool
      # The include directive key itself ("include_tasks",
      # "include_role") is the task's "action" - not a sibling
      # attribute, and not in Ansible's allowlist, so skip
      # it explicitly. Same for "name", which is on the
      # allowlist anyway but the same skip-by-exception would
      # land here; the allowlist check below covers it.
      return true if key_str == directive_key
      # A `with_<lookup>:` key that real's lookup loader can resolve is a
      # legacy loop keyword (with_url:, with_lines:, ...) - accepted on an
      # include the same way loop: is, and converted to a lookup loop at
      # execution time. A name the loader cannot resolve is not a loop and
      # stays an ordinary key, so the include-family attribute validation
      # refuses it (issue #2800: "'with_groups' is not a valid attribute
      # for a TaskInclude").
      return true if key_str.starts_with?("with_") && registered_loop_lookup?(key_str)
      valid_keywords = kind == "HandlerTaskInclude" ? HANDLER_TASK_INCLUDE_VALID_KEYWORDS : TASK_INCLUDE_VALID_KEYWORDS
      valid_keywords.includes?(key_str)
    end

    # Base.validate's only parse-time type check, run after every field
    # loader: an isa='string' attribute holding a list or a dict. Task
    # declares `loop_with:` that way, and the include-family allowlists
    # carry the key, so real aborts the whole run (rc=4) with "The field
    # 'loop_with' is supposed to be a string type, however the incoming
    # data structure is a <class ...>" - the Origin points at the VALUE,
    # not the key (live-verified vs 2.21.6, issue #2893). A scalar value
    # stays legal there: it names a lookup plugin, the legacy
    # `loop_with: <name>` spelling (executing it is issue #2920's job).
    private def self.validate_loop_with_type(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, task_pos_prefix : String) : Nil
      value = task_hash["loop_with"]?
      return unless value
      return unless value.as_a? || value.as_h?
      message = "The field 'loop_with' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(value.raw)}'>"
      render = nil
      if source_map && (pos = source_map.at?("#{task_pos_prefix}/loop_with"))
        render = origin_error_render_at(message, source_file, source_map, pos)
      end
      raise InvalidIncludeAttributeError.new("loop_with", kind, render, message)
    end

    # Parses an include directive's `apply:` mapping into the include
    # statement's include_apply_* fields. The mapping's own shape (a dict,
    # valid keys, include_tasks-only) has already been validated by
    # validate_task_include_options/validate_include_role_args, so what
    # happens here is exactly what parse_block_task does for a block's own
    # keyword list: resolve the values once, ready for the executor to
    # merge into the tasks the include loads.
    private def self.parse_include_apply(task : Task, apply_yaml : YAML::Any?, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, directive_key : String? = nil) : Nil
      return unless apply_yaml
      args = apply_yaml.as_h? || return

      if given = parse_become_value(args["become"]?)
        task.include_apply_become = given
      end
      if args.has_key?("become")
        task.include_apply_become_written = true
        task.include_apply_become_invalid = invalid_bool_keyword_text(args["become"]?)
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/become")
            task.include_apply_become_origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
      end
      if written_no_log = args["no_log"]?
        origin = nil
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/no_log")
            origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
        task.include_apply_no_log_scope = no_log_scope_for(written_no_log, origin)
      end
      task.include_apply_become_user = args["become_user"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_become_flags = args["become_flags"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_become_method = args["become_method"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_check_mode = parse_optional_bool_or_template(args["check_mode"]?)
      task.include_apply_check_mode_expr = template_expression(args["check_mode"]?)
      task.include_apply_templated_keywords = layer_templated_keywords(Hash(String, String).new, args)
      if vars_yaml = args["vars"]?.try(&.as_h?)
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
        task.include_apply_vars = vars
      end
      task.include_apply_when = args["when"]?.try { |v| optional_condition_to_string(v) }
      task.include_apply_when_list = args["when"]?.try { |v| condition_to_list(v) }
      if tags_yaml = args["tags"]?
        task.include_apply_tags = load_tag_list(tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/tags")
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/tags")
            task.include_apply_tags_origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
      end
    end

    private def self.register_from_hash(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      task_hash["register"]?.try do |v|
        register_value = safe_yaml_to_string(v)
        validate_register_name(register_value, source_file, source_map, task_source_prefix(source_prefix, source_index), v)
        register_value
      end
    end

    private def self.include_vars_value(task_hash : Hash(YAML::Any, YAML::Any)) : Hash(String, JSON::Any)?
      return nil unless vars_yaml = task_hash["vars"]?.try(&.as_h?)
      vars = Hash(String, JSON::Any).new
      vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
      vars
    end

    # The loop source of a dynamic include statement, shared by
    # include_tasks:/include_role:: template first, then literal
    # loop:/with_items:/with_list:, a bare scalar with_*, the native
    # legacy keywords, then any other with_<lookup>: source.
    private def self.parse_include_loop_source(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      if template_loop = find_loop_template(task_hash)
        task.loop_kw.template_kind = template_loop[0]
        task.loop_kw.template = template_loop[1]
        task.loop_kw.template_array_wrapped = template_loop[2]
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop_kw.items = loop_yaml.map { |item| JSON.parse(item.to_json) }
        task.loop_kw.literal_kind = "loop"
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        task.loop_kw.items = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_kw.items_needs_flatten = true
        task.loop_kw.literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        task.loop_kw.items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        task.loop_kw.items = [with_items_scalar]
      elsif parse_native_loop_keywords(task, task_hash)
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        task.loop_kw.lookup_plugin = generic_lookup[0]
        task.loop_kw.lookup_terms = generic_lookup[1]
        task.loop_kw.lookup_scalar = generic_lookup[2]
      end
    end

    # Parse an include_tasks: task - unlike import_tasks (spliced into the
    # task list at parse time), this is resolved at EXECUTION time: the
    # file path may be templated, and when:/tags:/loop: apply to the include
    # statement itself.
    private def self.parse_include_tasks(name : String, task_hash : Hash(YAML::Any, YAML::Any), file_rel : String, play : Play, file_dir : String, include_file_native : JSON::Any? = nil, ctx : ParseContext? = nil, merged_args : Hash(String, YAML::Any)? = nil) : Task
      ctx ||= ParseContext.new(play: play, file_dir: file_dir)
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      source_index = ctx.source_index
      handler = ctx.handler
      # A handler's include_tasks: is real's HandlerTaskInclude, so its
      # attribute refusals name that class (live-verified vs 2.21.6:
      # `static:` on a handler include_tasks: prints
      # "'static' is not a valid attribute for a HandlerTaskInclude").
      validate_include_keys(task_hash, handler ? "HandlerTaskInclude" : "TaskInclude", "include_tasks", source_file, source_map, task_source_prefix(source_prefix, source_index))

      task = Task.new(name, Task::INCLUDE_TASKS_MODULE)
      task.include_file = file_rel
      task.include_file_native = include_file_native
      task.include_file_dir = file_dir
      # The apply: real honors is the merged one: a sibling
      # `args: {apply: ...}` takes effect on the included tasks exactly
      # like an inline apply: (issue #2921).
      parse_include_apply(task, merged_args.try(&.["apply"]?), source_file, source_map, source_prefix, source_index, written_directive_key(task_hash, "include_tasks"))

      parse_common_task_attributes(task, task_hash, play, handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, source_prefix, source_index)
      apply_become_keywords(task, task_hash, play)

      # register: on the include statement itself - real's TaskInclude
      # carries it like any task and registers the include's own result
      # ({changed, include, include_args}) when the file loads (issue #888);
      # include-family parsers skip parse_task's register: handling.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)

      if vars = include_vars_value(task_hash)
        task.statement_vars = vars
        # include_tasks: vars: also go to task.vars so the statement's OWN loop:/when:
        # see them (buluma.bitbucket first_found loop) - include_vars propagation
        # alone left its own loop resolving zero items.
        task.vars = vars
      end

      # loop:/with_items: repeats the whole include once per item (unlike
      # import_tasks, which doesn't support loop: at all). with_first_found:
      # is the other real-world combination - githubixx.ansible_role_
      # wireguard's own "Include tasks depending on OS" picks the file
      # itself this way (`include_tasks: {file: "{{ item }}"}` paired
      # with `with_first_found: [...]` candidates) - previously
      # unparsed, so `item` stayed completely unbound and the include's
      # own `{{ item }}" file path rendered to the literal text
      # "undefined", always "file not found". Not the full with_dict/
      # with_nested/etc set a normal task gets - a reasonable scope
      # limit given how rarely those combine with include_tasks in
      # practice.
      parse_include_loop_source(task, task_hash)

      # loop_control.loop_var - expose each item under the custom name
      # (e.g. `mount` instead of `item`), as dev-sec os_hardening does for
      # its per-mountpoint include_tasks loop.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      # Base.validate runs after the field loaders, so a bad vars:/loop_control:
      # on the same line is reported first (live-verified vs 2.21.6).
      validate_loop_with_type(task_hash, handler ? "HandlerTaskInclude" : "TaskInclude",
        source_file, source_map, task_source_prefix(source_prefix, source_index))

      task
    end
  end
end
