require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Normalizes an include_role:/import_role: directive's value into the
    # module-args mapping Ansible's mod_args produces: a mapping
    # passes through, a bare null becomes {} (so the required-name check
    # fires the way Ansible's does), and a free-form string is parsed as
    # key=value pairs (`include_role: name=testrole` - live-verified vs
    # 2.19.11: Ansible parses the k=v form and runs the named role, while a
    # non-k=v string still yields no usable args and errors on the
    # missing name). Any other shape is mod_args' own refusal -
    # "unexpected parameter type in action: <class ...>", rc=4.
    private def self.normalize_include_role_args(value : YAML::Any, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(YAML::Any, YAML::Any)
      if dict = value.as_h?
        dict
      elsif value.raw.nil?
        Hash(YAML::Any, YAML::Any).new
      elsif string_value = value.as_s?
        args = Hash(YAML::Any, YAML::Any).new
        kv_params, _leftover = parse_inline_kv_params(string_value)
        kv_params.each do |key, val|
          args[YAML::Any.new(key)] = YAML::Any.new(val)
        end
        args
      else
        type_name = unexpected_meta_param_type(value) || "#{DATATAG_PREFIX}_AnsibleTaggedDict"
        raise_include_directive_error(
          unexpected_parameter_message(type_name),
          true, source_file, source_map, source_prefix, source_index)
      end
    end

    # IncludeRole.load validation at LOAD, source order (name, unknown options,
    # *_from:, apply:, rescuable:), rc=4 (live-verified vs 2.19.11). Returns nil
    # for a non-string name (real trips later at role resolution).
    private def self.validate_include_role_args(action : String, role_args : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      # 1. name/role is required (real: ir._role_name = args.get('name',
      #    args.get('role')) - an explicit null counts as missing, and an
      #    absent name with a present role: alias is fine).
      role_name_yaml = role_args["name"]? || role_args["role"]?
      if role_name_yaml.nil? || role_name_yaml.raw.nil?
        raise_include_directive_error(
          "'name' is a required field for #{action}.",
          true, source_file, source_map, source_prefix, source_index)
      end
      role_name = role_name_yaml.as_s?

      # 2. unknown options are refused, not silently ignored.
      valid_role_args = {"name", "role", "tasks_from", "vars_from", "defaults_from",
                         "handlers_from", "apply", "public", "allow_duplicates",
                         "rolespec_validate", "rescuable"}
      bad_opts = role_args.keys.map(&.to_s).reject { |key| valid_role_args.includes?(key) }
      unless bad_opts.empty?
        # Real joins a frozenset here, so its key order is process-random
        # for 2+ unknown options (live-verified: the same playbook prints
        # both orders across runs); this engine emits the playbook's own
        # key order.
        raise_include_directive_error(
          "Invalid options for #{action}: #{bad_opts.join(",")}",
          true, source_file, source_map, source_prefix, source_index)
      end

      # 3. tasks_from/vars_from/defaults_from/handlers_from must be strings.
      {"tasks_from", "vars_from", "defaults_from", "handlers_from"}.each do |key|
        if value = role_args[key]?
          unless value.as_s?
            raise_include_directive_error(
              "Expected a string for #{key} but got <class '#{include_arg_type_name(value)}'> instead",
              false, source_file, source_map, source_prefix, source_index)
          end
        end
      end

      # 4. apply: must be a mapping, and is only valid on the include
      #    (dynamic) forms - import_role:'s apply: is refused outright.
      if apply_yaml = role_args["apply"]?
        if include_arg_truthy?(apply_yaml) && action.ends_with?("import_role")
          raise_include_directive_error(
            "Invalid options for #{action}: apply",
            true, source_file, source_map, source_prefix, source_index)
        elsif !apply_yaml.as_h?
          raise_include_directive_error(
            "Expected a dict for apply but got <class '#{include_arg_type_name(apply_yaml)}'> instead",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      # 5. rescuable: is only refused on the include (dynamic) forms when
      #    TRUTHY - real's `if resc_attr` is Python truthiness of the raw
      #    loaded value, so a falsy rescuable (false/0/""/[]) on
      #    import_role: is accepted outright (live-verified vs 2.21.6:
      #    `import_role: {rescuable: true}` refuses, `rescuable: false`
      #    does not). The raise carries obj=data, so it renders WITH an
      #    Origin block, like the apply one above.
      if resc_yaml = role_args["rescuable"]?
        if include_arg_truthy?(resc_yaml) && action.ends_with?("import_role")
          raise_include_directive_error(
            "Invalid options for #{action}: rescuable",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      role_name
    end

    # Python repr() of a non-string include_role name value - the
    # "<action> : <name>" display name of an unnamed task whose name: is
    # not a string (real's IncludeRole.get_name renders the value with
    # %s, and str() of a list/dict IS repr()). Scalars render bare
    # (str(50) -> "50", str(True) -> "True"), members keep repr's
    # quoting.
    private def self.include_role_bad_name_repr(yaml : YAML::Any?) : String
      return "" unless yaml
      case raw = yaml.raw
      when nil              then "None"
      when Int64, Float64   then raw.to_s
      when Bool             then python_bool_text(raw)
      when String           then "'#{raw}'"
      when Array(YAML::Any) then "[" + raw.map { |item| include_role_bad_name_repr(item) }.join(", ") + "]"
      else
        "{" + yaml.as_h.map { |key, value| "#{include_role_bad_name_repr(key)}: #{include_role_bad_name_repr(value)}" }.join(", ") + "}"
      end
    end

    # The collection scope a role-not-found search-path list shows for a
    # task. ansible-core RESETS each role's collection list to that role's
    # own meta/main.yml `collections:` - roles never inherit the play's -
    # so a task inside a role reports the role's list, and a role that
    # declares none reports NO prefix even when the play sets
    # `collections:` (live-verified vs 2.21.6, for import_role and the
    # runtime include_role alike). RoleLoader keeps the enclosing role's
    # list on the play for the duration of its task-file parse, marking a
    # meta-less role with an empty list rather than nil; nil therefore
    # means "not inside a role", where the play's list applies.
    private def self.role_task_collections(play : Play) : Array(String)
      play.role_meta_collections || play.collections
    end

    # The converted public: of a STATIC import_role: for the preload's
    # play-wide publishing decision - templated values resolve against
    # the play's static vars (real templates them at playbook load).
    private def self.static_import_public(role_args : Hash(YAML::Any, YAML::Any), play : Play) : Bool?
      pub_y = role_args["public"]?
      return nil unless pub_y
      if (pub_s = pub_y.as_s?) && pub_s.includes?("{{")
        nat = VariableSubstitutor::Rerender.whole_span_structured(play.vars, pub_s)
        return RoleBoolKeywords.convert_rendered(nat) if nat
        rendered = begin
          VarSubstitutor.new(vars: play.vars).substitute(pub_s)
        rescue
          pub_s
        end
        return RoleBoolKeywords.convert_rendered(JSON::Any.new(rendered))
      end
      RoleBoolKeywords.convert(pub_y)
    end

    # The position Ansible's role-recursion Origin names for a static
    # import_role: - the role name VALUE it declared, which is the tagged
    # string Role.load re-raises with (live-verified vs 2.21.6). The dict
    # role-definition form carries it on the inner name:/role: value.
    private def self.include_role_name_pos(role_args : Hash(YAML::Any, YAML::Any), action : String, source_prefix : String, source_index : Int32, source_map : YamlSourceMap?) : YamlSourceMap::Pos?
      return nil unless source_map
      base = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
      outer_key = role_args.has_key?("name") ? "name" : "role"
      if inner = role_args[outer_key]?.try(&.as_h?)
        inner_key = inner.has_key?("role") ? "role" : "name"
        source_map.at?("#{base}/#{outer_key}/#{inner_key}") || source_map.at?("#{base}/#{outer_key}")
      else
        source_map.at?("#{base}/#{outer_key}") || source_map.at?(base)
      end
    end

    # The pre-load's cycle raise carries no source context of its own;
    # Ansible's Origin points at the import_role: that re-entered a role
    # whose static expansion is already in flight, so attach it here. A
    # render already attached by a deeper import (and re-raised through
    # this one) wins, like the meta-dependency cycle path.
    private def self.raise_static_import_cycle(ex : RoleDependencyCycleError, role_args : Hash(YAML::Any, YAML::Any), action : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : NoReturn
      if ex.render.nil? && (pos = include_role_name_pos(role_args, action, source_prefix, source_index, source_map))
        ex.render = origin_error_render_at(ex.message.to_s, source_file, source_map, pos)
      end
      raise ex
    end

    private def self.parse_include_role(name : String?, task_hash : Hash(YAML::Any, YAML::Any), action : String, role_args : Hash(YAML::Any, YAML::Any), play : Play, file_dir : String, is_static : Bool = false, ctx : ParseContext? = nil) : Task
      ctx ||= ParseContext.new(play: play, file_dir: file_dir)
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      source_index = ctx.source_index
      playbook_dir = ctx.playbook_dir
      # See parse_include_tasks (include_tasks.cr) for the rationale; import_role:
      # (the is_static branch, also called from this same function) is
      # intentionally NOT validate_include_keys'd, mirroring Ansible's
      # ImportRole inheriting the full Task FieldAttributes. This check
      # only fires for the include_role: shape.
      validate_include_keys(task_hash, "IncludeRole", "include_role", source_file, source_map, task_source_prefix(source_prefix, source_index)) unless is_static
      role_name, bad_name_yaml, dict_name_params, dict_name_tags, dict_name_when = resolve_include_role_dict_name(role_args, action, source_file, source_map, source_prefix, source_index)
      validate_include_role_bad_name(bad_name_yaml, role_args, action, is_static, source_file, source_map, source_prefix, source_index)
      validate_static_include_role(role_name, role_args, action, play, file_dir, playbook_dir, source_file, source_map, source_prefix, source_index) if is_static

      # Real converts include_role:'s own boolean keywords (public,
      # allow_duplicates, rolespec_validate, rescuable) before it resolves the role,
      # in that order, and a value that is not a bool fails the task
      # (the executor's own path, before the role lookup). Checked last
      # so every other argument error is reported first, exactly like
      # real (live-verified vs 2.19.11). A STATIC import_role: gets the
      # same check at load time instead - see its own parse branch.
      if (bool_failure = RoleBoolKeywords.failure(role_args))
        if source_map && (pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{bool_failure.keyword}"))
          bool_failure.origin = pos
        end
      end

      # helpers.py refuses a looped import_role: right after
      # IncludeRole.load (so missing-name/bad-option refusals above
      # still win) but BEFORE the bool keywords convert in
      # post_validate (a bad public: loses to the loop refusal -
      # live-verified vs 2.21.6).
      if is_static && task_hash_has_loop?(task_hash)
        raise_static_import_loop_error("import_role", source_file, source_map, task_source_prefix(source_prefix, source_index))
      end
      task = build_include_role_task(name, role_args, action, play, file_dir, is_static, bool_failure, role_name, bad_name_yaml, dict_name_params, dict_name_tags, dict_name_when, source_map, source_prefix, source_index)

      if vars = include_vars_value(task_hash)
        task.include_role_kw.vars = vars
      end

      # register: on the include statement itself - real's IncludeRole
      # carries it like any task and registers the include's own result
      # ({changed, include_args}) when the role loads (issue #888);
      # include-family parsers skip parse_task's register: handling.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)
      parse_include_apply(task, role_args["apply"]?, source_file, source_map, source_prefix, source_index, action)

      parse_common_task_attributes(task, task_hash, play, "IncludeRole", source_file, source_map, source_prefix, source_index)
      apply_become_keywords(task, task_hash, play)

      # The statement's own delegate_to: is a parent-inherited attribute for
      # every task the role loads - and only a STATIC import_role: may carry
      # one at all: real refuses the dynamic form with "'delegate_to' is not
      # a valid attribute for a IncludeRole" (live-verified vs 2.21.6), so
      # only the static branch reads it (issue #2327).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) } if is_static

      apply_include_role_when_origins(task, task_hash, is_static, source_file, source_map, source_prefix, source_index)
      apply_include_role_loop_source(task, task_hash, source_map, source_prefix, source_index)

      # loop_control on the include/role statement itself: the same
      # load-time validation and attribute assignment as any other task.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      validate_loop_with_type(task_hash, "IncludeRole",
        source_file, source_map, task_source_prefix(source_prefix, source_index))

      task
    end

    private def self.resolve_include_role_dict_name(role_args : Hash(YAML::Any, YAML::Any), action : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : {String?, YAML::Any?, Hash(String, JSON::Any)?, Array(String), String?}
      role_name = validate_include_role_args(action, role_args, source_file, source_map, source_prefix, source_index)
      bad_name_yaml = role_name ? nil : (role_args["name"]? || role_args["role"]?)
      # A dict name/role: is real's dict role-definition form
      # (RoleInclude.load hands a mapping to RoleDefinition): the inner
      # role:/name: is the role name (role: wins, live-verified vs
      # 2.21.6), every other inner key is a role PARAM, and the inner
      # tags:/when: inherit like a roles: entry's. The effective name
      # stays the raw mapping for display ("<action> : {'name': 'r'}").
      dict_name_params = nil
      dict_name_tags = [] of String
      dict_name_when = nil
      if bad_name_yaml && (inner = bad_name_yaml.as_h?)
        inner_name = inner["role"]? || inner["name"]?
        directive_prefix_dn = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        name_path_dn = role_args.has_key?("name") ? "#{directive_prefix_dn}/name" : "#{directive_prefix_dn}/role"
        # RoleDefinition._load_role_name refuses a missing, null or
        # non-string inner name with rc=1 (AnsibleError, not the
        # parser-error 4 of the Invalid role definition below) - the
        # Origin points at the name: VALUE.
        if inner_name.nil? || inner_name.raw.nil? || !(inner_name_str = inner_name.as_s?)
          pos = source_map.try(&.at?(name_path_dn)) || source_map.try(&.at?(directive_prefix_dn))
          render = origin_error_render_at("role definitions must contain a role name", source_file, source_map, pos)
          raise DictRoleDefinitionError.new(render)
        end
        role_name = inner_name_str.as(String)
        params = Hash(String, JSON::Any).new
        inner.each do |k, v|
          ks = k.to_s
          next if ks == "role" || ks == "name"
          if ks == "tags"
            dict_name_tags = v.as_a?.try(&.map { |e| safe_yaml_to_string(e) }) || [] of String
            next
          end
          if ks == "when"
            dict_name_when = safe_yaml_to_string(v)
            next
          end
          params[ks] = Vault.yaml_value_to_json(v)
        end
        dict_name_params = params
        bad_name_yaml = nil
      end
      {role_name, bad_name_yaml, dict_name_params, dict_name_tags, dict_name_when}
    end

    private def self.validate_include_role_bad_name(bad_name_yaml : YAML::Any?, role_args : Hash(YAML::Any, YAML::Any), action : String, is_static : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      if bad_name_yaml
        # name/role is present but NOT a string (an absent or null value
        # raised inside validate_include_role_args already): real's
        # IncludeRole.load only requires the KEY to exist - the type check
        # happens later, in RoleInclude.load's "Invalid role definition.",
        # with the VALUE's own Origin (issue #761, live-verified vs
        # 2.19.11). A STATIC import_role: resolves the role during
        # playbook load, so the refusal is the usual load-time abort here
        # (rc=4, no play banner); a dynamic include_role: only reaches
        # RoleInclude.load at RUN time - after its task banner has printed
        # - so the task is built with the raw value (see
        # include_role_kw.nonstring_name) and the executor aborts the run
        # there, the way real's escaped exception does.
        name_key = role_args.has_key?("name") ? "name" : "role"
        directive_prefix = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        if is_static
          # A bool name carries no tagged origin in real (its YAML tag
          # is dropped, so the render is the bare "<unknown>" + value -
          # live-verified vs 2.21.6); every other bad shape points at
          # the value token.
          if bad_name_yaml.raw.is_a?(Bool)
            render = "[ERROR]: Invalid role definition.\n#{unknown_bool_origin(bad_name_yaml.raw.as(Bool))}\n\n"
            raise IncludeDirectiveError.new(render)
          end
          bad_name_pos = source_map.try(&.at?("#{directive_prefix}/#{name_key}")) || source_map.try(&.at?(directive_prefix))
          raise IncludeDirectiveError.new(origin_error_render_at("Invalid role definition.", source_file, source_map, bad_name_pos))
        end
      end
    end

    private def self.validate_static_include_role(role_name : String?, role_args : Hash(YAML::Any, YAML::Any), action : String, play : Play, file_dir : String, playbook_dir : String?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # A STATIC import_role:'s <subdir>_from: is resolved at parse time -
      # a file that does not exist refuses the WHOLE playbook the way
      # real does (see RoleTasksFromFileError's own comment for the
      # exact shape). Only when the argument is actually written: a role
      # with no tasks/main.yml at all loads as an empty task list, both
      # here and in real. A templated value is left for the runtime load
      # (real resolves it against the import's static vars; a value that
      # templates to nothing fails there, not here).
      # A static import with a non-string name raised above, so the
      # name here is always a real string.
      static_role_name = role_name.as(String)
      static_tasks_from = role_args["tasks_from"]?.try(&.as_s)
      # Real's Role._load_role_yaml fails the role compile for EVERY
      # *_from: naming a file the role lacks, not just tasks_from:,
      # and a static import is compiled at playbook load.
      {"tasks", "defaults", "vars", "handlers"}.each do |subdir|
        from = role_args["#{subdir}_from"]?.try(&.as_s)
        next if from.nil?
        if from.includes?("{{")
          # A templated *_from: renders against the play's static
          # vars at compile time in real (get_block_list templates
          # _from_files) - an undefined variable refuses the whole
          # playbook there (rc=1, Origin at the value), not a
          # runtime "tasks/undefined" miss.
          rendered_from = begin
            VarSubstitutor.new(vars: play.vars).substitute(from, strict: true)
          rescue ex : UndefinedVariableError
            msg_f = ex.message || "undefined"
            pos_f = source_map.try(&.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{subdir}_from"))
            raise StaticImportRoleUndefinedError.new(msg_f, origin_error_render_at(msg_f, source_file, source_map, pos_f))
          end
          if rendered_from.includes?("{{") || rendered_from.strip == "undefined" || rendered_from.strip.empty?
            first_var_f = from.match(/\{\{\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || from
            msg_f = "'#{first_var_f}' is undefined"
            pos_f = source_map.try(&.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{subdir}_from"))
            raise StaticImportRoleUndefinedError.new(msg_f, origin_error_render_at(msg_f, source_file, source_map, pos_f))
          end
          next
        end
        # The file has to be missing under EVERY root the role itself
        # resolves from before real refuses the run - the role-relative
        # check alone would falsely refuse a role-file import whose
        # target only resolves from the playbook dir (issue #742's
        # shape, with an explicit tasks_from: added).
        message = RoleLoader.role_from_file_missing_message(static_role_name, file_dir, subdir, from, play.collections, play.default_collection)
        # `role_from_file_missing_message` answers nil both when the role
        # does not resolve from this root and when the file is present,
        # so the two cases are separated with role_exists? - the refusal
        # needs the file absent from every root that DOES resolve the
        # role, and present in none.
        present_somewhere = !message && RoleLoader.role_exists?(static_role_name, file_dir, play.collections, play.default_collection)
        if playbook_dir
          root_message = RoleLoader.role_from_file_missing_message(static_role_name, playbook_dir, subdir, from, play.collections, play.default_collection)
          message ||= root_message
          present_somewhere ||= !root_message && RoleLoader.role_exists?(static_role_name, playbook_dir, play.collections, play.default_collection)
        end
        raise RoleTasksFromFileError.new(message) if message && !present_somewhere
      end
      if static_tasks_from && !static_tasks_from.includes?("{{")
        # Real compiles the whole static import tree at playbook-load
        # time, ignoring when:, so a removed `include:` in the role (or
        # in anything it statically imports) refuses the run here, not
        # at runtime - see preload_static_import_role. The search uses
        # the PLAYBOOK dir, not the parsed file's dir: an import_role:
        # inside a role's own tasks file names roles relative to the
        # playbook (issue #742's sgaunet.devbox -> sgaunet.gh_role_
        # installer chain), and resolving against the tasks dir found
        # nothing, which silently disabled the whole preload for it.
        # vars_from: travels so the preload sees exactly the vars file
        # the import names (see its own comment for why that matters
        # beyond the refusal check).
        begin
          RoleLoader.preload_static_import_role(static_role_name, play, playbook_dir || file_dir, static_tasks_from,
            handlers_from: role_args["handlers_from"]?.try(&.as_s),
            vars_from: role_args["vars_from"]?.try(&.as_s),
            defaults_from: role_args["defaults_from"]?.try(&.as_s),
            public: static_import_public(role_args, play))
        rescue ex : RoleDependencyCycleError
          raise_static_import_cycle(ex, role_args, action, source_file, source_map, source_prefix, source_index)
        end
      elsif static_tasks_from.nil?
        begin
          RoleLoader.preload_static_import_role(static_role_name, play, playbook_dir || file_dir, nil,
            handlers_from: role_args["handlers_from"]?.try(&.as_s),
            vars_from: role_args["vars_from"]?.try(&.as_s),
            defaults_from: role_args["defaults_from"]?.try(&.as_s),
            public: static_import_public(role_args, play))
        rescue ex : RoleDependencyCycleError
          raise_static_import_cycle(ex, role_args, action, source_file, source_map, source_prefix, source_index)
        end
      end
    end

    private def self.build_include_role_task(name : String?, role_args : Hash(YAML::Any, YAML::Any), action : String, play : Play, file_dir : String, is_static : Bool, bool_failure : RoleBoolKeywords::Failure?, role_name : String?, bad_name_yaml : YAML::Any?, dict_name_params : Hash(String, JSON::Any)?, dict_name_tags : Array(String), dict_name_when : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Task
      # Real IncludeRole.get_name: an unnamed include_role/import_role is
      # displayed as "<action> : <role name>" - with the action AS
      # WRITTEN (live-verified vs 2.19.11: `ansible.builtin.include_role:`
      # with no name: shows "TASK [ansible.builtin.include_role : ic]",
      # not the bare "include_role"). A non-string name still renders its
      # value the way Python's %s would (get_name runs before the
      # role-definition refusal - the banner prints first).
      display_name = name || if dict_name_params
        "#{action} : #{include_role_bad_name_repr(role_args["name"]? || role_args["role"]?)}"
      else
        "#{action} : #{role_name || include_role_bad_name_repr(bad_name_yaml)}"
      end
      task = Task.new(display_name, Task::INCLUDE_ROLE_MODULE)
      task.is_static_import = is_static
      task.has_explicit_name = !name.nil?
      task.written_action = action
      task.include_role_kw.bool_failure = bool_failure
      # Converted public:/allow_duplicates: ride the task (see the
      # property comments); a dict name's inner tags:/when: inherit
      # like a roles: entry's, and its other keys are role params the
      # executor merges UNDER the statement's own vars: (and over the
      # role's own vars - real's get_vars order).
      {"public", "allow_duplicates"}.each do |keyword|
        next unless (kw_yaml = role_args[keyword]?)
        if (kw_str = kw_yaml.as_s?) && kw_str.includes?("{{")
          if keyword == "public"
            task.include_role_kw.public_tmpl = kw_str
          else
            task.include_role_kw.allow_duplicates_tmpl = kw_str
          end
        elsif !(converted = RoleBoolKeywords.convert(kw_yaml)).nil?
          if keyword == "public"
            task.include_role_kw.public = converted
          else
            task.include_role_kw.allow_duplicates = converted
          end
        end
      end
      task.dict_role_params = dict_name_params
      task.dict_role_tags = dict_name_tags.empty? ? nil : dict_name_tags
      task.dict_role_when = dict_name_when
      task.include_role_kw.name = role_name
      task.include_role_kw.nonstring_name = bad_name_yaml ? Vault.yaml_value_to_json(bad_name_yaml) : nil
      # The raw include_role: args, kept for the registered include result's
      # `include_args` (rendered there - see Task#include_role_args).
      task.include_role_kw.args = begin
        args = Hash(String, JSON::Any).new
        role_args.each { |key, value| args[key.as_s? || key.to_s] = Vault.yaml_value_to_json(value) }
        args
      end
      task.include_role_kw.dir = file_dir
      task.include_role_kw.tasks_from = role_args["tasks_from"]?.try(&.as_s)
      task.include_role_kw.vars_from = role_args["vars_from"]?.try(&.as_s)
      task.include_role_kw.defaults_from = role_args["defaults_from"]?.try(&.as_s)
      task.include_role_kw.handlers_from = role_args["handlers_from"]?.try(&.as_s)
      task.include_role_kw.collections = role_task_collections(play)
      task.include_role_kw.default_collection = play.default_collection
      # The role-name value's own source position - the runtime
      # role-not-found failure's Origin points there (not at the task's
      # first key), live-verified vs 2.19.11. The source map only has a
      # `name` entry for the mapping form - a k=v string form
      # (`include_role: name=...`) has no `name` KEY at all, and real
      # points at the k=v string's FIRST char there (install.yml:2:17 for
      # `include_role: name=...`, still :17 for `tasks_from=x name=...`),
      # so fall back to the value's own position when the name path is
      # unmapped - same fallback the static import_role raise uses.
      if source_map
        directive_prefix = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        name_path = "#{directive_prefix}/#{role_args.has_key?("name") ? "name" : "role"}"
        if pos = source_map.at?(name_path) || source_map.at?(directive_prefix)
          task.include_role_kw.name_origin = pos
        end
      end
      task
    end

    private def self.apply_include_role_when_origins(task : Task, task_hash : Hash(YAML::Any, YAML::Any), is_static : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # A STATIC import_role:'s own `when:` clause positions, recorded the
      # same way import_tasks: records them (see try_parse_import_tasks):
      # real evaluates the import's clauses before each task the role
      # contributes, and a failing one labels the conditional-failure
      # chain's "caused by" Origin at the import line's value token in the
      # IMPORTING file - the role's own files hold no such clause to
      # locate (issue #1231). The runtime role load copies these onto
      # every included task.
      if is_static && source_file && source_map && task.when_condition
        origin_prefix = task_source_prefix(source_prefix, source_index)
        origin_path = File.expand_path(source_file)
        import_when_origins = nil
        if (when_yaml = task_hash["when"]?) && (when_items = when_yaml.as_a?)
          parsed_origins = Hash(String, {String, Int32, Int32}).new
          when_items.each_with_index do |item, item_idx|
            clause = safe_yaml_to_string(item).strip
            next if clause.empty?
            next unless (pos = source_map.at?("#{origin_prefix}/when/#{item_idx}"))
            parsed_origins[clause] = {origin_path, pos[0], pos[1]}
          end
          import_when_origins = parsed_origins unless parsed_origins.empty?
        elsif (when_pos_scalar = source_map.at?("#{origin_prefix}/when"))
          import_when_origins = {task.when_condition.as(String) => {origin_path, when_pos_scalar[0], when_pos_scalar[1]}}
        end
        task.imported_when_origins = import_when_origins if import_when_origins
      end
    end

    private def self.apply_include_role_loop_source(task : Task, task_hash : Hash(YAML::Any, YAML::Any), source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      if !find_loop_template(task_hash) && (loop_scalar = task_hash["loop"]?.try(&.as_s?))
        # A BARE (no {{ }}) scalar loop: source - real TEMPLATES it (a
        # bare word renders as itself) and then type-fails: "The `loop`
        # value must resolve to a 'list', not 'str'." (probed vs 2.19.11
        # 2026-10-10). Routing it through the runtime template resolver
        # gives exactly that shape (the resolver's non-list typing).
        task.loop_kw.template_kind = "loop"
        task.loop_kw.template = loop_scalar
      else
        parse_include_loop_source(task, task_hash)
        if source_map && (loop_yaml = task_hash["loop"]?.try(&.as_a?))
          loop_prefix = "#{task_source_prefix(source_prefix, source_index)}/loop"
          item_origins = loop_yaml.map_with_index { |_, i| source_map.at?("#{loop_prefix}/#{i}") }
          task.include_role_kw.loop_item_origins = item_origins.compact if item_origins.all?
        end
      end
    end
  end
end
