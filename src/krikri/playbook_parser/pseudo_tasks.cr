require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Real include_vars action's own argument classification
    # Observed behavior: VALID_DIR_ARGUMENTS,
    # VALID_FILE_ARGUMENTS, VALID_ALL. Anything else fails the task at
    # RUN time ("<key> is not a valid option in include_vars") - see
    # parse_include_vars_task / execute_include_vars.
    INCLUDE_VARS_DIR_ARGS  = ["dir", "depth", "files_matching", "ignore_files", "extensions", "ignore_unknown_extensions"]
    INCLUDE_VARS_FILE_ARGS = ["file", "_raw_params"]
    INCLUDE_VARS_ALL_ARGS  = ["name", "hash_behaviour"]

    # The inline `validate_argument_spec:` task (see the dispatch comment in
    # parse_special_directive_task, task_parsing.cr): the action's own args are `argument_spec` (required - a
    # literal dict here, or a Jinja string kept raw for execution-time
    # templating) and `provided_arguments` (optional). Everything else
    # (when:/ignore_errors:/tags:/vars:/register:/notify:) goes through
    # the shared parse_common_task_attributes like every other
    # controller-side pseudo-module.
    private def self.parse_validate_argument_spec_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), value : YAML::Any, play : Play? = nil, handler : Bool = false, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0) : Task
      task = Task.new(name, Task::VALIDATE_ARGUMENT_SPEC_MODULE)
      task.validate_argument_spec_kw.c_inline = true

      # mod_args refuses a non-string, non-mapping action value before any
      # task exists: "unexpected parameter type in action: <class '...'>",
      # the whole-playbook abort (rc=4, no play banner) the generic task
      # parser raises too (`validate_argument_spec: [a]`).
      if !value.as_h? && !value.as_s? && !value.raw.nil?
        type_name = unexpected_meta_param_type(value) ||
                    "#{DATATAG_PREFIX}_AnsibleTaggedDict"
        raise MetaActionTypeError.new(origin_error_render(
          unexpected_parameter_message(type_name),
          source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      if hash = value.as_h?
        spec = hash["argument_spec"]?
        if spec_hash = spec.try(&.as_h?)
          options = Hash(String, JSON::Any).new
          spec_hash.each { |key, spec_value| options[key.to_s] = Vault.yaml_value_to_json(spec_value) }
          task.validate_argument_spec_kw.c_options = options
        elsif spec_raw = spec.try(&.as_s?)
          task.validate_argument_spec_kw.c_raw_options = spec_raw
        elsif spec
          # Neither mapping nor string: real's action plugin fails the task
          # with the value's own Python class before any validation runs
          # (issue #764), and that name follows the YAML VALUE's type -
          # capture it here, where the executor can no longer tell an
          # explicit null from an absent key.
          task.validate_argument_spec_kw.c_non_dict_type = include_arg_type_name(spec)
        end
        if provided_value = hash["provided_arguments"]?
          if provided_hash = provided_value.as_h?
            provided = Hash(String, JSON::Any).new
            provided_hash.each { |key, item_value| provided[key.to_s] = Vault.yaml_value_to_json(item_value) }
            task.validate_argument_spec_kw.c_provided = provided
          elsif provided_raw = provided_value.as_s?
            task.validate_argument_spec_kw.c_raw_provided = provided_raw
          else
            # Real's action plugin checks provided_arguments' type the same
            # way as argument_spec's (a bare int/list/null fails with its own
            # Python class before any option validation), so capture the
            # class here where an explicit null is still distinguishable
            # from an absent key.
            task.validate_argument_spec_kw.c_non_dict_provided_type = include_arg_type_name(provided_value)
          end
        end
        if context_value = hash["validate_args_context"]?
          if context_hash = context_value.as_h?
            context = Hash(String, JSON::Any).new
            context_hash.each { |key, item_value| context[key.to_s] = Vault.yaml_value_to_json(item_value) }
            task.validate_argument_spec_kw.c_context = context
          end
        end
      end

      # The action plugin's required-arg check reads the FINALIZED args
      # dict. Capture the non-keyword keys (YAML order) only when
      # `argument_spec:` is absent, the one shape that reaches that check;
      # a bare `validate_argument_spec:` (null) arrives with {}.
      if hash = value.as_h?
        unless hash.has_key?("argument_spec")
          args = Hash(String, JSON::Any).new
          hash.each do |key, item|
            key_str = key.to_s
            next if SPECIAL_KEYS.includes?(key_str)
            next if key_str == "validate_argument_spec" ||
                    key_str == "ansible.builtin.validate_argument_spec" ||
                    key_str == "ansible.legacy.validate_argument_spec"
            args[key_str] = Vault.yaml_value_to_json(item)
          end
          task.validate_argument_spec_kw.c_missing_args = args
        end
      elsif value.raw.nil?
        task.validate_argument_spec_kw.c_missing_args = Hash(String, JSON::Any).new
      end

      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, source_index)
      # become: lives outside parse_common_task_attributes; every other
      # dedicated parser applies it explicitly, and this one used not to -
      # an unconvertible become: left become_invalid nil, so the executor's
      # keyword probe never fired and the task reported ok where real fails
      # it at keyword post-validation (issue #1505).
      apply_become_keywords(task, task_hash, play) if play
      # delegate_to: is parsed only by the generic #parse_task tail, so this
      # dedicated parser left an inline validate_argument_spec task with a
      # nil delegate_to and its result lines printed `ok: [host]` where real
      # stamps `host -> delegate` (CallbackBase.host_label reads the task
      # keyword even though the action itself always runs controller-side) -
      # the kpg generator's delegated validation task, issue #1530. Same gap
      # include_vars: had (issue #89).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      # register: is NOT part of parse_common_task_attributes - every
      # parser sets it in its own tail. This one used to drop it, so a
      # user-written validate_argument_spec task's register: stayed
      # undefined for a later `when: <reg> is not skipped` (issue #1080,
      # live-verified vs 2.19.11).
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)
      task
    end

    # include_vars: - a controller-side pseudo-module ("_include_vars").
    # It reads a YAML file from the *controller* and merges it into the
    # variable context, so there is no plugin binary and nothing runs on
    # the target. Accepts the bare-string form (`include_vars: x.yml`) and
    # the dict form with `file:`/`name:`.
    private def self.parse_include_vars_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), value : YAML::Any, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, play : Play? = nil, handler : Bool = false) : Task
      task = Task.new(name, Task::INCLUDE_VARS_MODULE)

      if hash = value.as_h?
        apply_include_vars_mapping_args(task, hash)
      else
        apply_include_vars_free_form(task, value, source_file, source_map, source_prefix, source_index)
      end

      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, source_index)
      # Same missing become: as the validate_argument_spec parser above: an
      # unconvertible become: (the play's or the task's own) must reach the
      # task so execute_include_vars's keyword probe fails it like real
      # does (issue #1505).
      apply_become_keywords(task, task_hash, play) if play

      # changed_when:/failed_when: live outside parse_common_task_
      # attributes (only the generic #parse_task path sets them), so this
      # dedicated include_vars: parser reads them itself - real applies
      # failed_when: to include_vars:'s own file-not-found failure like
      # any other task result (rounds 900991/900994).
      task.changed_when = task_hash["changed_when"]?.try { |v| optional_condition_to_string(v) }
      task.failed_when = task_hash["failed_when"]?.try { |v| optional_condition_to_string(v) }

      # delegate_to: never reached this dedicated parser either - the
      # generic #parse_task path parses it, so include_vars: inherits the
      # delegated host label real stamps (issue #89).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }

      # `register:` is not covered by parse_common_task_attributes, so
      # this dedicated include_vars: parser reads it itself.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)

      if tags_yaml = task_hash["tags"]?
        task.tags = load_tag_list(tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
      end
      apply_include_vars_loop_source(task, task_hash)

      # loop_control.loop_var - exposes the loop item under a custom
      # name (Ansible default "item"); parsed here like every other
      # task-parsing branch (round165).
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      task
    end

    private def self.apply_include_vars_mapping_args(task : Task, hash : Hash(YAML::Any, YAML::Any)) : Nil
      # include_vars validates its args at RUN time (unknown key first, then
      # file/dir mixing), as failed tasks - not parse-time hard-stops as before.
      invalid_arg = nil
      dirs = 0
      files = 0
      # Ansible 2.19's chain templar rebuilds the task-args mapping with a
      # SORTED keys() iteration (_internal/_templating/_chain_templar.py's
      # LayeredTemplarMapping.keys), so the action's first-invalid-key
      # report comes out in alphabetical key order, not YAML order - e.g.
      # `files_macthing:` after `free-form:` still reports files_macthing
      # because "files_macthing" < "free-form".
      hash.keys.map(&.to_s).sort!.each do |k|
        if INCLUDE_VARS_DIR_ARGS.includes?(k)
          dirs += 1
        elsif INCLUDE_VARS_FILE_ARGS.includes?(k)
          files += 1
        elsif INCLUDE_VARS_ALL_ARGS.includes?(k)
          # pass
        else
          invalid_arg = k
          break
        end
      end
      task.include_vars_kw.invalid_arg = invalid_arg
      task.include_vars_kw.mixed = invalid_arg.nil? && dirs > 0 && files > 0

      dir = hash["dir"]?
      if dir
        # A dir: value is not automatically a path in real: a FALSY one
        # (0, 0.0, false, "", [], {}, a bare `dir:`) is discarded by
        # `if not self.source_dir and not self.source_file` and leaves
        # the plain null-file failure, and a TRUTHY non-string one
        # crashes os.path.join with its Python type name (see
        # include_vars_path_kind). The dir:-only sibling options are
        # only read when a real dir: is in play, exactly like Ansible's
        # _set_dir_defaults.
        dir_str, task.include_vars_kw.dir_type_error = include_vars_path_kind(dir)
        if dir_str
          task.include_vars_kw.dir = dir_str
          task.include_vars_kw.origin_key = "dir"
          task.include_vars_kw.depth = hash["depth"]?.try { |depth_val| safe_yaml_to_string(depth_val) }
          task.include_vars_kw.files_matching = hash["files_matching"]?.try { |pattern| safe_yaml_to_string(pattern) }
          task.include_vars_kw.ignore_files = hash["ignore_files"]?.try do |list|
            if (entries = list.as_a?)
              entries.map { |entry| safe_yaml_to_string(entry) }
            else
              task.include_vars_kw.ignore_files_string_deprecated = true
              [safe_yaml_to_string(list)]
            end
          end
          task.include_vars_kw.ignore_unknown_extensions = parse_become_value(hash["ignore_unknown_extensions"]?) || false
          task.include_vars_kw.extensions = hash["extensions"]?.try do |list|
            if (entries = list.as_a?)
              entries.map { |entry| safe_yaml_to_string(entry) }
            else
              task.include_vars_kw.extensions_type_error = true
              [safe_yaml_to_string(list)]
            end
          end
        end
      elsif file = hash["file"]?
        # Same three-way split for file: (see above), with the crash
        # landing in the dataloader's source.split('/') instead of
        # os.path.join. A bare YAML `file:` with no value lands here
        # too, and is simply discarded.
        file_str, task.include_vars_kw.file_type_error = include_vars_path_kind(file)
        task.include_vars_kw.file = file_str
        task.include_vars_kw.origin_key = "file"
      end
      task.include_vars_kw.name = hash["name"]?.try do |name_val|
        # The `name:` value becomes the FACTS KEY verbatim (real
        # include_vars.py's `scope[self.return_results_as_name] =
        # results`), so a non-string YAML literal keeps its native type
        # across the string property the same way task params do
        # (NON_STRING_PARAM_PREFIX) - the executor stringifies truthy
        # scalars for the JSON dump and crashes on the unhashable
        # containers exactly like Ansible's dict-key assignment, and a
        # falsy value (0/false/""/null/[]/{}) skips the wrap entirely.
        name_val.as_s? || (Krikri::NON_STRING_PARAM_PREFIX + name_val.to_json)
      end
      task.include_vars_kw.hash_behaviour = hash["hash_behaviour"]?.try { |behaviour| safe_yaml_to_string(behaviour) }
    end

    private def self.apply_include_vars_free_form(task : Task, value : YAML::Any, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # The free-form form (`include_vars: foo.yml`) is Ansible's
      # _raw_params. A non-string, non-mapping value never becomes one:
      # mod_args refuses it before the action plugin is ever reached -
      # "unexpected parameter type in action: <class '...'>", the same
      # whole-playbook abort (rc=4, no play banner) import_tasks:/
      # include_tasks:/include_role: already raise.
      if !value.as_s? && !value.raw.nil?
        type_name = unexpected_meta_param_type(value) ||
                    "#{DATATAG_PREFIX}_AnsibleTaggedDict"
        raise_include_directive_error(
          unexpected_parameter_message(type_name),
          true, source_file, source_map, source_prefix, source_index)
      end
      task.include_vars_kw.file = value.as_s?
      task.include_vars_kw.origin_key = "include_vars"
    end

    private def self.apply_include_vars_loop_source(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      # with_first_found: is the loop form this module is almost always
      # paired with - "load whichever of these files exists".
      if with_first_found = task_hash["with_first_found"]?
        task.loop_kw.first_found = parse_first_found(with_first_found)
        task.loop_kw.first_found_skip = first_found_skip?(with_first_found)
        task.loop_kw.first_found_string_form = first_found_string_form?(with_first_found)
        task.loop_kw.first_found_paths = parse_first_found_paths(with_first_found)
      elsif with_fileglob = task_hash["with_fileglob"]?
        # `with_fileglob:` (geerlingguy.php_versions' own "Include OS-
        # specific variables." - `include_vars: "{{ item }}" with_
        # fileglob: ["{{ role_path }}/vars/{{ ansible_facts.os_family
        # }}.yml", ...]`) was never recognized here at all - unlike the
        # generic task parser (which sets task.loop_kw.fileglob for every
        # OTHER module), this dedicated include_vars: parser only ever
        # checked with_first_found:/loop:. `item` stayed completely
        # unbound, so `include_vars: "{{ item }}"` rendered to the
        # literal text "undefined" - failing with "include_vars: file
        # not found: undefined" instead of globbing the vars/ directory
        # the way Ansible does. Found benchmarking round168's
        # geerlingguy.php_versions on Ubuntu 22.04.
        task.loop_kw.fileglob = with_fileglob.as_a?.try(&.map(&.as_s)) || [with_fileglob.as_s]
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop_kw.items = loop_yaml.map { |item| JSON.parse(item.to_json) }
        # The keyword a literal item list was written under is what
        # attributes a top-level fact read inside an item: the item render
        # is part of loop-SOURCE resolution, and real pins the block at the
        # element that named the fact (issue #2075, PowerDNS.pdns' looped
        # include_vars: printed none where real prints one).
        task.loop_kw.literal_kind = "loop"
      elsif template_loop = find_loop_template(task_hash)
        # A TEMPLATED loop: (`loop: "{{ query(...) }}"`) isn't a literal
        # YAML list, so resolve it via find_loop_template like every other
        # task-parsing path (round 165).
        task.loop_kw.template_kind = template_loop[0]
        task.loop_kw.template = template_loop[1]
        task.loop_kw.template_array_wrapped = template_loop[2]
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        # A literal with_items: array must parse here too (include once per item,
        # issue #264), placed after find_loop_template so the one-element
        # whole-template array form is still recognized as a template source.
        task.loop_kw.items = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_kw.items_needs_flatten = true
        task.loop_kw.literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        # with_list: IS loop: under its legacy name - see parse_with_list_items.
        task.loop_kw.items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        # A BARE scalar with_items:/with_list: source (no {{ }}) is ONE
        # literal item - real wraps non-lists (`with_items: strongswan` ->
        # item=strongswan; probed vs 2.19.11, round 5410000).
        task.loop_kw.items = [with_items_scalar]
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        task.loop_kw.lookup_plugin = generic_lookup[0]
        task.loop_kw.lookup_terms = generic_lookup[1]
        task.loop_kw.lookup_scalar = generic_lookup[2]
      end
    end

    # meta: pseudo-module ("_meta") acting on executor state, not a plugin.
    # Supported actions: the SUPPORTED_META_ACTIONS set (see TaskExecutor#execute_meta
    # for semantics). end_batch ~ end_play (no serial batching); role_complete is
    # accepted/inert though undocumented (issue #2633).
    SUPPORTED_META_ACTIONS = Set{"clear_facts", "flush_handlers", "end_host", "end_play", "clear_host_errors", "noop", "refresh_inventory", "end_batch", "end_role", "reset_connection", "role_complete"}

    private def self.parse_meta_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), meta_yaml : YAML::Any, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", index : Int32 = 0, handler : Bool = false) : Task
      task = Task.new(name, Task::META_MODULE)

      # Ansible reads the meta action at STRATEGY time, so null/mapping/unrecognized
      # is a mid-run abort after the banners (rc=1, no recap; live-verified vs
      # 2.19.11): null/mapping/empty report as None, unknown strings verbatim.
      # Only non-string scalar/container values are refused at load.
      if class_name = unexpected_meta_param_type(meta_yaml)
        raise MetaActionTypeError.new(origin_error_render(
          unexpected_parameter_message(class_name),
          source_file, source_map, task_source_prefix(source_prefix, index)))
      end

      # This branch never goes through parse_common_task_attributes, so the
      # `with_<name>:` attribute validation has to run here too - real builds
      # a meta: task as an ordinary Task, and a with_ name that is no lookup
      # is refused at load time like any other task's (issue #2800).
      validate_loop_keywords(task_hash, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      validate_listen_attribute(task_hash, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      # A handler's meta: task still needs its listen: topics stored or a
      # notify by topic cannot find it (parse_common_task_attributes does
      # this for other handlers; this branch bypasses it).
      apply_listen(task, task_hash)

      if action = meta_yaml.as_s?
        task.meta_action = meta_raw_params(action)
      end

      # `tags:` on a meta: task. This branch never goes through
      # parse_common_task_attributes, so read tags here: real selects tags
      # on the play iterator before the strategy's meta dispatch, so a
      # tag-excluded meta prints no banner and takes no effect (issue #2633).
      if tags_yaml = task_hash["tags"]?
        task.tags = load_tag_list(tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, index)}/tags")
      end

      # `when:` on a meta: task: this early-return branch skips #parse_task's
      # generic keyword tail, so parse when: here - real honors it, e.g. for
      # conditional `meta: end_host` (verified against ansible-playbook).
      task.when_condition = task_hash["when"]?.try { |v| optional_condition_to_string(v) }
      task.when_condition_list = task_hash["when"]?.try { |v| condition_to_list(v) }
      task.non_string_when_clauses = task_hash["when"]?.try { |v| non_string_condition_clauses(v) }
      task.non_string_when_clause_set = Set(String).new(task.non_string_when_clauses || [] of String)

      # Task-level `vars:` on meta: must be captured (Ansible evaluates when:
      # against the task's own vars:); raw values render lazily at evaluation.
      # A non-mapping vars: is the Base._load_vars load refusal (issue #815).
      if (meta_vars_raw = task_hash["vars"]?) && !meta_vars_raw.raw.nil? && meta_vars_raw.as_h?.nil?
        raise_non_dict_vars(handler ? "Handler" : "Task", source_file, source_map, task_source_prefix(source_prefix, index))
      end
      if vars_yaml = task_hash["vars"]?.try(&.as_h?)
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
        task.vars = vars
      end

      task
    end

    # The meta: action real's strategy reads back (`_raw_params`), from
    # a free-form value. `meta` is not one of ansible's FREEFORM_ACTIONS,
    # so mod_args parses the value with parse_kv(check_raw=False): every
    # token carrying an unescaped '=' becomes an argument and only the
    # '='-free tokens are joined back into _raw_params (splitter.join_args,
    # a plain space join). A `meta: clear_facts foo=bar` is therefore
    # clear_facts with a stray argument real silently ignores,
    # `meta: foo=bar` leaves no raw text at all (None), and only a
    # genuinely unrecognized remainder reaches the invalid-meta abort
    # (issue #2633, live-verified against ansible-core 2.21.6 - including
    # that an unrendered `{{ var }}` remainder prints back verbatim, since
    # meta does not template its action).
    private def self.meta_raw_params(value : String) : String?
      raw = Array(String).new
      split_shell_like(strip_line_continuation_tokens(value)).each do |token, _|
        decoded = decode_kv_escapes(token)
        next if find_unescaped_kv_separator(decoded)
        raw << decoded
      end
      raw.empty? ? nil : raw.join(" ")
    end
  end
end
