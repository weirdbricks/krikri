require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Pre-2.0 legacy task attributes ansible-core's ModuleArgsParser
    # refuses beside a real action ("conflicting action statements:
    # <module>, <legacy_key>", rc=4) - built once as a frozen Set (issue
    # #3287), not an array literal rebuilt per parse_task.
    LEGACY_CONFLICTING_KEYS = Set{"sudo", "sudo_user", "sudo_pass", "su", "su_user", "su_pass", "always_run"}

    # Non-module task keywords parse_task skips (bare + FQCN + legacy structural
    # spellings), built once as a Set. become_pass: deliberately absent - not a
    # task field, so real refuses it as conflicting (live-verified, issue #2694).
    SPECIAL_KEYS = begin
      keys = Set{
        "name", "when", "register", "ignore_errors", "check_mode",
        "diff", "become", "become_user", "become_method", "become_flags",
        "become_exe", "tags", "args", "listen", "with_items", "loop",
        # `timeout:` is a real task keyword in ansible-core (per-task
        # time limit; ansibleguy.addons_nftables/sw_mailcow round
        # 2300479/2300709) - accepted but NOT enforced: the executor has no
        # per-task wall-clock watchdog, so like other unenforced keywords
        # it parses and is otherwise ignored.
        "timeout",
        "with_dict", "with_fileglob", "with_file", "with_first_found", "with_nested", "with_together", "with_sequence",
        "with_flattened", "with_community.general.flattened", "with_subelements", "with_indexed_items", "until", "retries", "delay",
        "with_community.general.filetree",
        # Bare `with_filetree:` - Ansible resolves the bare legacy spelling
        # to community.general's filetree lookup (ipr-cnrs.xymon_server,
        # "Ensure /etc directory structure exists" tasks).
        "with_filetree",
        "loop_control", "notify", "changed_when", "failed_when", "delegate_to", "delegate_facts", "run_once", "any_errors_fatal", "connection",
        # `collections:` - a real task keyword (the collections a task's
        # bare module names resolve through, play/block/task scope),
        # not a module; leaving it out made any task carrying one die
        # as "conflicting action statements: <module>, collections".
        "collections",
        "async", "poll", "vars", "environment", "no_log", "module_defaults", "ignore_unreachable", "throttle", "remote_user", "debugger",
        # `port:` - a real Base FieldAttribute (connection port) at play,
        # block and task scope, not a module. Listing it keeps it from
        # being read as a second action key beside the real module.
        "port",
        "block", "rescue", "always", "import_tasks", "include_tasks", "include_role",
        "import_role", "meta", "include_vars",
      }
      keys.to_a.each { |k| keys.add("ansible.builtin.#{k}") }
      keys.add("ansible.legacy.import_tasks")
      keys.add("ansible.legacy.include_tasks")
      keys.add("ansible.legacy.include_role")
      keys.add("ansible.legacy.include_vars")
      keys.add("ansible.legacy.meta")
      keys
    end

    # Keys ansible's ModuleArgsParser treats as task attributes even though
    # SPECIAL_KEYS does not list them: mod_args adds `static:` (the pre-2.0
    # include hint) and both directive keys to Task/Handler's own field
    # attributes, and `loop_with:` is a Task field attribute too.
    NON_ACTION_TASK_KEYS = Set{"static", "loop_with", "action", "local_action"}

    # The include/import family's own directive keys, in every spelling
    # #directive accepts. Unlike every other SPECIAL_KEYS entry these ARE the
    # task's action for ansible's ModuleArgsParser, so a stray sibling key
    # beside one of them is that parser's "conflicting action statements"
    # rather than the include class's own attribute refusal (issue #2931).
    INCLUDE_DIRECTIVE_KEYS = begin
      keys = Set{"include_tasks", "include_role", "import_tasks", "import_role"}
      keys.to_a.each do |k|
        keys.add("ansible.builtin.#{k}")
        keys.add("ansible.legacy.#{k}")
      end
      keys
    end

    # Parse task-shaped YAML nodes, skipping (with a warning) any entry
    # that fails, rather than failing the whole list. Shared by play tasks/
    # handlers, blocks, and (via RoleLoader) role task files. file_dir roots
    # import/include resolution; role_path/playbook_dir are library/ roots.
    def self.parse_tasks(tasks_yaml : Array(YAML::Any), play : Play, context : String, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", handler : Bool = false) : Array(Task)
      parse_tasks(tasks_yaml, play, context, ParseContext.new(play: play, file_dir: file_dir, known_vars: known_vars, role_path: role_path, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: source_prefix, handler: handler))
    end

    def self.parse_tasks(tasks_yaml : Array(YAML::Any), play : Play, context : String, ctx : ParseContext) : Array(Task)
      collecting_reserved_warnings do
        parse_tasks_uncollected(tasks_yaml, play, context, ctx)
      end
    end

    private def self.parse_tasks_uncollected(tasks_yaml : Array(YAML::Any), play : Play, context : String, ctx : ParseContext) : Array(Task)
      play = ctx.play || play
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      # ansible-core's load_list_of_tasks asserts on any non-mapping entry
      # (null entries are dropped by load_list_of_blocks before reaching
      # it), and Block._load wraps that assertion into the malformed-block
      # parser error that refuses the whole run (rc=4). Every task-list
      # entry point - play sections, block children, role files and
      # runtime includes - comes through here, so check the whole list
      # once before per-task parsing turns it into a warning.
      if first_malformed_imported_list(YAML::Any.new(tasks_yaml))
        raise MalformedImportedTasksError.new(
          malformed_imported_tasks_render(source_file, YAML::Any.new(tasks_yaml), source_map, source_prefix))
      end

      tasks = [] of Task

      tasks_yaml.each_with_index do |task_yaml, index|
        # ansible-core's load_list_of_blocks silently DROPS a null list entry
        # (`- ` with nothing after it) - it never reaches load_list_of_tasks,
        # which would refuse a non-dict. dzangolab.gitlab_runner ends its
        # tasks/global-setup.yml with exactly that stray entry and real
        # ansible-playbook 2.21.6 runs the file's two tasks with no output
        # about it, while this engine degraded it to a raw "Warning:
        # Skipping task in imported <file> 3: Task must be a YAML mapping
        # (hash)" on stdout (issue #1417, live-verified). Anything else
        # non-mapping stays a parse failure exactly as before.
        next if task_yaml.raw.nil?
        begin
          raise_include_conflicting_action(task_yaml, source_file, source_map, source_prefix, index)
          if imported = try_parse_import_tasks(task_yaml, play, ctx.with(source_index: index))
            tasks.concat(imported)
          else
            task = parse_task(task_yaml, index, play, ctx.with(source_index: index))
            stamp_task_source(task, source_file, source_map, source_prefix, index)
            tasks << task
          end
        rescue ex : TypedRefusal
          raise ex
        rescue ex : TypeCastError
          raise ex
        rescue ex
          puts "Warning: Skipping #{context} #{index + 1}: #{ex.message}".colorize(:yellow)
        end
      end

      tasks
    end

    # Resolves an include/import task file path: file_dir first, then a
    # leading tasks/ stripped (no tasks/tasks doubling), then the role's
    # task tree and root.
    def self.resolve_include_path(file_rel : String, file_dir : String, missing_dir : String? = nil) : String
      direct = File.expand_path(file_rel, file_dir)
      if File.exists?(direct)
        # path_dwim_relative's first candidate is a RAW os.path.join, unnormalised
        # (a literal ./ survives into the included: line; display-only). Absolute
        # sources keep expand_path. The raw join anchors at the role tasks/ top;
        # later candidates are normalised (#2335).
        unless file_rel.starts_with?("/")
          raw = File.join(role_task_tree_root(file_dir), file_rel)
          return raw if File.exists?(raw)
        end
        return direct
      end

      if file_rel.starts_with?("tasks/")
        stripped = File.expand_path(file_rel[6..], file_dir)
        return stripped if File.exists?(stripped)
      end

      # Role task files also search the ROLE ROOT (one above tasks/) - Ansible's
      # relative-include search does not stop at the including file's directory
      # (ansible-network.cisco_ios, round821: includes/ beside tasks/).
      if role_root = role_root_from_tasks_dir(file_dir)
        # Try the role's tasks/ (or handlers/) TREE ROOT, not just file_dir - Ansible
        # always searches it, however deeply nested the including file is. Raw join
        # first (preserves // in included: lines), normalised fallbacks after
        # (#3035, #3069).
        tree_root = role_task_tree_root(file_dir)
        if !file_rel.starts_with?("/")
          raw = File.join(tree_root, file_rel)
          return raw if File.exists?(raw)
        end

        tasks_root = File.join(role_root, "tasks")
        {tasks_root, role_root}.each do |root|
          expanded = File.expand_path(file_rel, root)
          return expanded if File.exists?(expanded)
        end
      end

      # Ansible's last candidate for a relative include is the PLAYBOOK
      # directory (loader.get_basedir() + source), in both role and
      # non-role contexts - not just for role files. So a playbook
      # subdirectory's include_tasks (`sub/a.yml` doing
      # `include_tasks: sub/b.yml`) resolves against the playbook dir
      # when the target isn't a sibling of the including file, and a
      # not-found include reports this same playbook-dir-joined path
      # (live-verified against ansible-core 2.20: the missing-file error
      # shows <playbook_dir>/sub/b.yml, not the doubled sub/sub/b.yml).
      return File.expand_path(file_rel, missing_dir) if missing_dir

      direct
    end

    # <role>/tasks(/…nested) -> <role>, or nil if file_dir isn't under a
    # "tasks" directory at all. "handlers" counts too - a handler's own
    # include_tasks: (`handlers/main.yml`'s `include_tasks: tasks/
    # restart_unbound.yml`, aruhier.ansible_role_unbound) resolves
    # against the ROLE's tasks/ tree in Ansible: its include search
    # from a role handler considers the role root and the role's tasks/
    # dir, and the role-relative "tasks/..." prefix then lands exactly
    # on <role>/tasks/restart_unbound.yml.
    private def self.role_root_from_tasks_dir(file_dir : String) : String?
      split = role_tree_parts(file_dir) || return nil
      parts, tasks_index = split
      parts[0...tasks_index].join(File::SEPARATOR)
    end

    # <role>/tasks(/…nested) -> <role>/tasks (the same for handlers), or
    # file_dir itself when it isn't inside a role's tasks/ tree at all.
    # Ansible's raw include candidate is os.path.join(role_path, dirname,
    # source), so the raw form of a nested file's include is anchored at
    # that top, not at the including file's own subdirectory.
    private def self.role_task_tree_root(file_dir : String) : String
      split = role_tree_parts(file_dir) || return file_dir
      parts, tasks_index = split
      parts[0..tasks_index].join(File::SEPARATOR)
    end

    private def self.role_tree_parts(file_dir : String) : {Array(String), Int32}?
      parts = file_dir.split(File::SEPARATOR)
      tasks_index = parts.rindex { |part| part == "tasks" || part == "handlers" }
      return nil unless tasks_index
      {parts, tasks_index}
    end

    # Parse an `environment:` keyword value in either accepted form -
    # the literal dict (values stringified, `{{ }}` templates left raw
    # for execution-time substitution) or a single templated string
    # that must evaluate to the dict at run time. Returns nil for an
    # absent or null value: ansible-playbook treats a null environment
    # as "no environment" and runs the task normally, so a bare
    # `environment:` key must not be stringified into an empty raw
    # string (the executor's env finalization JSON.parses that raw
    # value, which would crash on "" before the task ever ran -
    # lifeofguenter.nginx round 5250092).
    private def self.parse_environment_value(value : YAML::Any?) : Hash(String, String) | String | Nil
      return nil if value.nil? || value.raw.nil?
      if env_yaml = value.as_h?
        env_hash = Hash(String, String).new
        env_yaml.each { |key, entry| env_hash[key.to_s] = stringify_value(entry) }
        return env_hash
      end
      safe_yaml_to_string(value)
    end

    # The layers one `environment:` statement adds. Ansible's keyword is
    # itself a list, so each element of the list form is a layer of its own.
    private def self.parse_environment_layers(value : YAML::Any?) : Array(Hash(String, String) | String)
      layers = [] of Hash(String, String) | String
      (value.try(&.as_a?) || [value]).each do |element|
        parse_environment_value(element).try { |layer| layers << layer }
      end
      layers
    end

    # C.MODULE_REQUIRE_ARGS - the free-form actions mod_args skips in its
    # `_ansible_` prefix check.
    RESERVED_PARAM_FREEFORM_ACTIONS = Set{
      "command", "shell", "raw", "script", "win_command", "win_shell",
      "ansible.builtin.command", "ansible.builtin.shell", "ansible.builtin.raw",
      "ansible.builtin.script", "ansible.builtin.win_command", "ansible.builtin.win_shell",
      "ansible.legacy.command", "ansible.legacy.shell", "ansible.legacy.raw",
      "ansible.legacy.script", "ansible.legacy.win_command", "ansible.legacy.win_shell",
      "ansible.windows.win_command", "ansible.windows.win_shell",
    }

    private def self.reserved_param_freeform?(written : String, resolved : String) : Bool
      RESERVED_PARAM_FREEFORM_ACTIONS.includes?(written) || RESERVED_PARAM_FREEFORM_ACTIONS.includes?(resolved)
    end

    # The module name ansible's record_deprecation echoes for a builtin
    # apt_key/apt_repository deprecation, plus its position-less Origin
    # excerpt when the resolution path rebuilt the name from an untagged
    # candidate (nil keeps the positioned Origin at the module key).
    private def self.builtin_deprecation_details(module_name : String, task_collections : Array(String)) : {String, String?}
      bare_name = module_name.rpartition('.')[2]
      if module_name.includes?(".")
        if module_name.starts_with?("ansible.legacy.")
          # The ansible.legacy. spelling resolves through the
          # builtin-runtime's bare key after stripping the prefix, and that
          # untagged path loses the task position and the qualification
          # (live-verified vs ansible-core 2.21.6).
          {bare_name, bare_name}
        else
          {module_name, nil}
        end
      elsif task_collections.empty?
        {bare_name, nil}
      else
        # A collections scope makes the loader try joined candidates such
        # as ansible.windows.apt_key; the ansible.legacy fallback (or an
        # ansible.builtin candidate when the scope names it first) is an
        # untagged string rebuilt from parts (live-verified vs 2.21.6).
        first_builtin = task_collections.find do |scope_collection|
          builtin_or_legacy_collection?(scope_collection)
        end
        spelling = first_builtin == "ansible.builtin" ? "ansible.builtin.#{bare_name}" : bare_name
        {spelling, spelling}
      end
    end

    private def self.parse_task(yaml : YAML::Any, index : Int32, play : Play, ctx : ParseContext) : Task
      ctx = ctx.with(source_index: index)
      role_path = ctx.role_path
      playbook_dir = ctx.playbook_dir
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      handler = ctx.handler
      unless yaml.as_h?
        raise "Task must be a YAML mapping (hash)"
      end

      task_hash = yaml.as_h

      # Missing `name:` falls back to TASK [<resolved action>]; a null name:
      # behaves as missing, never raises (issue #11; live-verified vs 2.19.11).
      name = task_hash["name"]?.try(&.as_s?)

      # Real's load-time keyword VALUE type checks, in Base.load's own
      # order: collections is validated in preprocess_data first, _load_tags
      # runs during the attribute walk, Base.validate's isa='string' check
      # afterwards - so tags: wins over a bad name: on the same task
      # (live-verified vs 2.21.6, issue #2922).
      keyword_prefix = task_source_prefix(source_prefix, index)
      raise_role_include_handler(task_hash, source_file, source_map, keyword_prefix) if handler && !task_hash.has_key?("block")
      validate_collections_keyword(task_hash, source_file, source_map, keyword_prefix)
      validate_tags_keyword(task_hash, source_file, source_map, keyword_prefix)
      validate_name_keyword(task_hash, source_file, source_map, keyword_prefix)

      if block_yaml = task_hash["block"]?.try(&.as_a?)
        return parse_block_task(name || "block", task_hash, block_yaml, play, ctx)
      end

      # Task.preprocess_data's loop rewrite runs before every other
      # validation on non-block tasks (live-verified vs 2.21.6).
      raise_loop_preprocess_error(task_hash, source_file, source_map, keyword_prefix)

      if special_task = parse_special_directive_task(name, task_hash, play, ctx)
        return special_task
      end

      selected = select_task_module(name, task_hash, source_file, source_map, keyword_prefix, index)
      module_name = selected.module_name
      module_params = selected.module_params
      is_local_action = selected.is_local_action
      action_directive_form = selected.action_directive_form
      mapping_module_origin = selected.mapping_module_origin
      templated_action_string = selected.templated_action_string
      templated_action_site = selected.templated_action_site

      unless module_name
        # A task carrying only keywords (name:, environment:, ...) is a
        # whole-playbook load refusal in ansible-core 2.19.11 (rc=4,
        # "no module/action detected in task." + Origin), not a task to
        # skip - the rest of the play never runs.
        raise ConflictingActionStatementsError.new(
          "no module/action detected in task.",
          origin_error_render(
            "no module/action detected in task.",
            source_file, source_map, keyword_prefix))
      end

      # ModuleArgsParser validates the sibling `args:` keyword on every task
      # shape (mapping merged later, whole template kept for finalization,
      # null ignored with a deprecation, anything else a parse refusal).
      validate_task_args_keyword(task_hash, source_file, source_map, keyword_prefix)

      # `include:` (bare, ansible.builtin.include, or ansible.legacy.
      # include - NOT include_tasks:/include_role:/include_vars:, which
      # are unrelated, still-valid directives already excluded via
      # SPECIAL_KEYS above) was removed from ansible-core entirely after
      # 2023-05-16 - ansible-playbook refuses to even START the run
      # when a playbook uses it, rather than skipping just that one task.
      # See RemovedActionError's own comment for why this needs to
      # bypass the normal graceful-degradation rescues.
      if module_name == "include" || module_name == "ansible.builtin.include" || module_name == "ansible.legacy.include"
        # ansible-core 2.19.4 exact removed-`include:` text (rc=1), printed on STDERR
        # with an Origin at the include: KEY (live-verified vs 2.19.11, issue #12).
        removed_message =
          "The 'ansible.builtin.include' action plugin has been removed. " \
          "Use include_tasks or import_tasks instead. This feature was " \
          "removed from ansible-core in a release after 2023-05-16."
        raise RemovedActionError.new(
          removed_message,
          origin_error_render(
            removed_message, source_file, source_map,
            keyword_prefix))
      end

      library_shadow = LibraryShadow.new(module_name, role_path, playbook_dir)
      deprecation_info = task_deprecation_info(module_name, task_hash, play, role_path, playbook_dir, action_directive_form, templated_action_string, mapping_module_origin, library_shadow, source_file, source_map, keyword_prefix)
      task_collections = deprecation_info.task_collections
      directive_deprecation_spelling = deprecation_info.directive_deprecation_spelling
      directive_deprecation_origin = deprecation_info.directive_deprecation_origin
      module_deprecation_spelling = deprecation_info.module_deprecation_spelling

      # A `static:` beside a NON-include action is ansible-core's own
      # attribute-validation refusal (rc=4; live-verified vs 2.19.11:
      # `- debug:` + `static: no` → "'static' is not a valid attribute
      # for a Task" + the invalid_task_attribute_failed suppression
      # line, Origin at the static: key). The include-family forms are
      # NOT handled here: bare `include:` already died as removed above
      # (that error wins in Ansible too), and include_tasks:/import_-
      # tasks:/include_role: reach their own TaskInclude/IncludeRole
      # attribute validation in their own parse paths.
      if task_hash["static"]? && module_name
        static_message = invalid_attribute_message("static", "Task")
        # The source map records the static: entry's VALUE position;
        # Ansible's Origin points at the KEY itself (live-verified:
        # `      static: no` → column 7, the 's'), so walk back to the
        # key's own column on the same line.
        static_pos = key_origin_pos(source_file, source_map.try(&.at?("#{keyword_prefix}/static")), "static")
        static_render = origin_error_render_at(
          static_message, source_file, source_map, static_pos)
        raise InvalidTaskAttributeError.new(static_message, static_render)
      end

      resolved = resolve_task_module(module_name, play, task_collections, role_path, playbook_dir, action_directive_form, templated_action_string, library_shadow, source_file, source_map, keyword_prefix)
      as_written_module_name = resolved.as_written_module_name
      resolved_module_name = resolved.resolved_module_name
      unavailable_module_name = resolved.unavailable_module_name
      directive_module_unresolvable = resolved.directive_module_unresolvable
      module_name = resolved_module_name || module_name

      task = build_parsed_task(name, as_written_module_name, module_name, module_params, task_hash, task_collections, directive_deprecation_spelling, directive_deprecation_origin, module_deprecation_spelling, unavailable_module_name, directive_module_unresolvable, templated_action_string, templated_action_site, mapping_module_origin, action_directive_form, source_file, source_map, keyword_prefix)
      apply_task_keywords(task, task_hash, play, handler, is_local_action, source_file, source_map, source_prefix, index)

      task
    end

    private def self.build_parsed_task(name : String?, as_written_module_name : String, module_name : String, module_params : YAML::Any?, task_hash : Hash(YAML::Any, YAML::Any), task_collections : Array(String), directive_deprecation_spelling : String?, directive_deprecation_origin : String?, module_deprecation_spelling : String?, unavailable_module_name : String?, directive_module_unresolvable : Bool, templated_action_string : String?, templated_action_site : {String, Int32, Int32}?, mapping_module_origin : {Int32, Int32}?, action_directive_form : Bool, source_file : String?, source_map : YamlSourceMap?, keyword_prefix : String) : Task
      task = Task.new(name || as_written_module_name, module_name)
      task.action_name = as_written_module_name
      task.directive_deprecation_spelling = directive_deprecation_spelling
      task.directive_deprecation_origin = directive_deprecation_origin
      task.module_deprecation_spelling = module_deprecation_spelling
      task.collection_scope = task_collections
      task.has_explicit_name = !name.nil?
      if templated_action_string
        task.templated_action = templated_action_string
        task.templated_action_site = templated_action_site
        # A dict-form directive's args: payload is static (only the module
        # name is templated), so it can still be shaped at parse time; the
        # string form's params only exist once the module name resolves.
        task.params = (mp3 = module_params) && mp3.as_h? ? parse_module_params(mp3, module_name) : Hash(String, String).new
        task.literal_params = (mp3 && mp3.as_h?) ? literal_param_values(mp3, task.params) : nil
        task.module_args_string_form = true if module_params.try(&.as_s?)
      else
        task.unavailable_module = unavailable_module_name
        # The definitively-unresolvable directive name rides the lazy
        # unavailable_module flow (so a when:-false task still skips
        # through the executor's existing paths) with the reached-task
        # failure stamped on - see Task#unresolvable_directive_module.
        if directive_module_unresolvable
          task.unresolvable_directive_module = true
          task.unresolvable_directive_name = as_written_module_name
          if source_file && (line_col = mapping_module_origin)
            task.unresolvable_directive_origin = {source_file, line_col[0], line_col[1]}
          end
        end
        # Params are parsed even for an unavailable module now: a
        # role-private `library/<name>.py` module runs through the
        # py_module runner (see PythonModuleRunner), and its argument
        # dict IS these params - previously they were dropped here, so
        # the module always ran with empty args.
        params_yaml = module_params || raise "BUG: module_params missing"
        task.params = parse_module_params(params_yaml, module_name)
        task.literal_params = literal_param_values(params_yaml, task.params)
        task.module_args_string_form = true if module_params.try(&.as_s?)
      end

      unless reserved_param_freeform?(as_written_module_name, module_name)
        task.params.each_key do |param_key|
          next unless param_key.starts_with?("_ansible_")
          message = "Invalid parameter specified beginning with keyword '_ansible_' for action '#{as_written_module_name}': '#{param_key}'. The prefix '_ansible_' is reserved for internal use only."
          raise InvalidReservedParamError.new("[ERROR]: #{message}\n")
        end
      end

      # args: - a sibling keyword (not nested inside the module's own
      # key) for extra params on a free-form module, Ansible's own
      # idiom for command/shell's own stdin:/chdir:/creates:/etc when
      # the module's own value is a bare command string rather than a
      # dict (`command: "wg pubkey"` / `args: {stdin: "{{ key }}"}`).
      # Previously not in SPECIAL_KEYS at all (risking being misread as
      # the module name itself if it happened to sort first) and never
      # merged into task.params regardless - githubixx.ansible_role_
      # wireguard's own public-key derivation feeds the private key via
      # exactly this pattern; without the merge, `wg pubkey` always ran
      # with empty stdin, always "Key is not the correct length or
      # format" - a confusing failure with no evident tie back to args:
      # never being read.
      if args_yaml = task_hash["args"]?.try(&.as_h?)
        args_params = parse_module_params(YAML::Any.new(args_yaml), module_name)
        typed_args = literal_param_values(YAML::Any.new(args_yaml), args_params)
        merged_args = Hash(String, LiteralParam).new
        args_params.each do |key, value|
          next if task.params.has_key?(key)
          task.params[key] = value
          task.args_supplied_keys << key
          if typed = typed_args.try { |hash| hash[key]? }
            merged_args[key] = typed
          end
        end
        unless merged_args.empty?
          (task.literal_params ||= Hash(String, LiteralParam).new).merge!(merged_args)
        end
      end

      # raw: is an ACTION plugin (ansible/plugins/action/raw.py) that reads
      # only `_raw_params` and `executable` out of the task's args and
      # silently ignores every other key - which is why the legacy
      # `args: {warn: no}` idiom (from before command/shell/raw lost their
      # `warn` parameter in 2.11) still appears on raw: tasks in published
      # roles and costs real ansible nothing. This engine dispatches raw:
      # through the shell plugin, whose argspec REFUSES `warn`, so
      # amtega.python's own gather raw task failed with "Unsupported
      # parameters for (ansible.legacy.command) module: warn" and no
      # stdout - and the set_fact reading `python_os_result.stdout` then
      # died on the missing key where real failed much later at the
      # version test (issue #2416, live-verified vs 2.21.6: raw with
      # `args: {warn: no}` runs and registers stdout normally).
      if raw_action_name?(as_written_module_name)
        # `cmd` is this engine's own wire name for a BARE-STRING raw's
        # command text (parse_module_params' RAW_COMMAND_MODULES branch),
        # which real parses into `_raw_params` and runs - so it survives.
        # The MAPPING form's `cmd:` is a param real ignores like every
        # other non-`_raw_params` key (see
        # raw_missing_raw_params_failure), so it falls out here with them.
        kept_params = task.module_args_string_form? ? {"_raw_params", "cmd", "executable"} : {"_raw_params", "executable"}
        task.params.select! { |key, _| kept_params.includes?(key) }
        task.literal_params.try(&.select! { |key, _| kept_params.includes?(key) })
      end

      # The legacy k=v merge deprecation (issue #792): keyed off the
      # AS-WRITTEN module key (both the source-map path and real's
      # check_raw set membership use the spelling as written) and the
      # bare presence of an `args:` keyword - real warns for an `args:`
      # of any shape, null included.
      unless action_directive_form
        warn_legacy_kv_args_deprecation(source_file, source_map,
          "#{keyword_prefix}/#{as_written_module_name}",
          as_written_module_name, module_params, task_hash.has_key?("args"))
      end
      task
    end

    private def self.resolve_task_module(module_name : String, play : Play, task_collections : Array(String), role_path : String?, playbook_dir : String?, action_directive_form : Bool, templated_action_string : String?, library_shadow : LibraryShadow?, source_file : String?, source_map : YamlSourceMap?, keyword_prefix : String) : ResolvedTaskModule
      # Check if plugin is available - resolving a bare (non-FQCN) name
      # like `getent:` against ansible.builtin/etc first, same as
      # Ansible's own module search path. The fallback task name (for a
      # missing `name:`) uses the AS-WRITTEN action name, not the
      # FQCN-resolved one - Ansible's `TASK [debug]` banner echoes
      # the source spelling, not `ansible.builtin.debug`.
      as_written_module_name = module_name
      directive_module_unresolvable = false
      if templated_action_string
        # Never unavailable/skipped - resolved (or failed) at run time.
        resolved_module_name = nil
        unavailable_module_name = nil
      else
        # ModuleArgsParser calls the plugin loader for every bare module key
        # while parsing the task, so an invalid `collections:` entry ahead
        # of the one that resolves the action produces real's "Error loading
        # plugin" warning at load time, tags- or when-filtered or not
        # (live-verified vs 2.21.6, issue #2922).
        warn_invalid_collection_references(module_name, task_collections, play, role_path, playbook_dir) unless action_directive_form
        resolved_module_name = resolve_module_name(module_name, task_collections, play.collection_root_dir)
        # A bare name served by role/playbook library/<name> shadows the collection
        # module it redirects to (issue #1140). External plugins are exempt (#1755).
        if resolved_module_name && AVAILABLE_PLUGINS.includes?(resolved_module_name) &&
           library_shadow.try(&.shadowed?) == true
          resolved_module_name = nil
        end
        unavailable_module_name = resolved_module_name ? nil : module_name
        # Tombstoned names refuse the whole run at load (rc=1, even behind when:
        # false; live-verified vs 2.19.11) - checked via the RESOLVED FQCN ahead of
        # native handling. Bare names with a library/ source escape (#724).
        unless action_directive_form || library_shadow.try(&.shadowed?) == true
          raise_unresolvable_module_error(module_name, resolved_module_name,
            source_file, source_map, keyword_prefix)
        end

        # ansible.builtin.py_module is only the internal library/ dispatch name: a
        # task written with it takes real's load refusal (live-verified vs 2.21.6);
        # the library/ escape for a bare py_module: file still applies.
        if resolved_module_name == "ansible.builtin.py_module" &&
           !action_directive_form &&
           library_shadow.try(&.shadowed?) != true
          raise_unresolved_module_refusal(module_name, source_file, source_map,
            keyword_prefix)
        end

        # Unresolvable names do NOT refuse the playbook: they take the executor's
        # unavailable-module flow (skips behind when:, exit(4) if reached). The
        # verdict only flavours legacy action: directives (#666/#2836). Adjacent
        # collections/ roots at the ENTRY playbook dir (#2816).
        adjacent_root = play.collection_root_dir || playbook_dir
        resolution = CollectionIndex.reference_resolves?(module_name, task_collections, role_path, playbook_dir)
        directive_module_unresolvable =
          action_directive_form &&
            library_shadow.try(&.shadowed?) != true &&
            definitively_unresolvable_name?(module_name, resolved_module_name, resolution, adjacent_root)

        unless resolved_module_name
          # Names krikri has not ported flow through with unavailable_module set (no
          # parse-time raise): Ansible resolves lazily after when:, and reached ones
          # are recorded in reachable_unavailable_modules for the final exit(4).
          # library/ sources shadow the tombstone table (#724).
          unless action_directive_form || library_shadow.try(&.shadowed?) == true
            raise_unresolvable_module_error(module_name)
          end
          # Definitive-miss refusals at load (rc=4, even behind when: false): a bare
          # name redirected to a collection shipping no such module (#1986), and an
          # FQCN whose collection the capture never saw (#1909; #1155 undecidable).
          # Escapes: adjacent collections/ tree, collections: naming it, ansible.*.
          # action: directives exempt (#666/#2836).
          if module_name.includes?('.') && resolution[:resolves].nil? && !action_directive_form
            fqcn_parts = module_name.split('.')
            if fqcn_parts.size >= 3
              fqcn_ns = fqcn_parts[0]
              fqcn_coll = fqcn_parts[1]
              # Only the adjacent tree escapes: a `collections:` keyword
              # narrows bare-name search to installed collections, it never
              # conjures a collection real's loader cannot import.
              if fqcn_ns != "ansible" &&
                 !CollectionIndex.known_collection?(fqcn_ns, fqcn_coll) &&
                 !CollectionIndex.playbook_collection?(fqcn_ns, fqcn_coll, adjacent_root)
                raise_unresolved_module_refusal(module_name, source_file, source_map,
                  keyword_prefix)
              end
            end
          end
          # FQCNs with plugin-type SUBDIR segments (ns.coll.subdir.resource): a captured
          # release with no such package path is a definitive load refusal rc=4
          # (live-verified vs 2.21.6, issues #1253/#2246).
          if resolution[:resolves] == false && !action_directive_form
            fqcr_parts = module_name.split('.')
            if fqcr_parts.size >= 4 &&
               !CollectionIndex.playbook_collection?(fqcr_parts[0], fqcr_parts[1], adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                keyword_prefix)
            end
          end
          # A name the pinned release ships neither half of is a load refusal rc=4
          # (live-verified vs 2.21.6 with ansible.netcommon 8.1.0, issue #2497);
          # the playbook-adjacent collections/ tree is the escape.
          if !action_directive_form && CollectionIndex.pinned_release_ships_nothing?(module_name)
            absent_parts = module_name.split('.')
            if absent_parts.size >= 3 &&
               !CollectionIndex.playbook_collection?(absent_parts[0], absent_parts[1], adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                keyword_prefix)
            end
          end
          if !action_directive_form && !module_name.includes?('.') &&
             resolution[:resolves] == false &&
             (redirect_target = CollectionIndex.builtin_module_redirect(module_name))
            target_parts = redirect_target.split('.')
            scoped = target_parts.size >= 3 &&
                     (task_collections || [] of String).includes?("#{target_parts[0]}.#{target_parts[1]}")
            unless scoped || CollectionIndex.playbook_collection_provides?(redirect_target, adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                keyword_prefix)
            end
          end
          # Names baked tables prove unresolvable refuse at LOAD, rc=4 (live-verified
          # vs 2.21.6) - real resolves actions while loading. Escapes: library/,
          # external plugins (#1755), adjacent collections/. action: stays lazy.
          if !action_directive_form && resolution[:resolves] == false &&
             !unresolved_name_escape?(module_name, library_shadow.try(&.shadowed?) == true, role_path, playbook_dir, adjacent_root)
            raise_unresolved_module_refusal(module_name, source_file, source_map,
              keyword_prefix)
          end
        end
      end
      ResolvedTaskModule.new(as_written_module_name, resolved_module_name, unavailable_module_name, directive_module_unresolvable)
    end

    private def self.task_deprecation_info(module_name : String?, task_hash : Hash(YAML::Any, YAML::Any), play : Play, role_path : String?, playbook_dir : String?, action_directive_form : Bool, templated_action_string : String?, mapping_module_origin : {Int32, Int32}?, library_shadow : LibraryShadow?, source_file : String?, source_map : YamlSourceMap?, keyword_prefix : String) : TaskDeprecationInfo
      # ansible-core resolves each task's module at task-load time
      # (ModuleArgsParser.parse -> _get_action_context -> the plugin
      # loader's record_deprecation), which is where a collection
      # redirect's own deprecation warning prints: per parsed task, once
      # per distinct message per run (the Display dedups), handlers and
      # role tasks included, when:-gated or not, and under --list-tasks
      # too (live-verified vs 2.19.11). Hooked INSIDE parse_task - the
      # one entry every task parse flows through (plays, pre/post_tasks,
      # handlers, blocks, imports, roles, and the run-time include_tasks
      # parses) - rather than after a whole task list parses, because a
      # LATER task's load-time refusal (a removed `include:`) aborts the
      # whole list's parse: hakamine.c6-zabbix uses community.mysql.mysql_db
      # a few tasks ahead of a bare `include:`, and real prints the
      # mysql_db [DEPRECATION WARNING] before that task's [ERROR] while a
      # list-end hook lost every warning that preceded the aborting task
      # (issue #863).
      # A role's collection scope is its own meta/main.yml declaration
      # alone (roles never inherit the play's), a play task uses the play's
      # list, and a task's own `collections:` keyword replaces either with
      # the play's default collection prepended on a non-role task. The
      # scope is recorded on the Task (the executor's action-plugin scope
      # uses it), feeds bare-name resolution for an external module plugin
      # (issue #1757), feeds the mapping-form check, and lets a templated
      # `action:` name resolve through the play's default collection
      # (issue #2826). Computed before resolution and the deprecation
      # emission because both consume it.
      task_collections = task_hash["collections"]?.try do |collections_yaml|
        if list = collections_yaml.as_a?
          list.compact_map(&.as_s?)
        else
          (s = collections_yaml.as_s?) ? [s] : nil
        end
      end
      if task_collections && role_path.nil?
        if (collection = play.default_collection) && !task_collections.includes?(collection)
          task_collections.unshift(collection)
        end
      end
      task_collections = if task_collections
                           task_collections
                         elsif role_path
                           CollectionIndex.role_meta_collections(role_path)
                         else
                           play.collections
                         end

      directive_deprecation_spelling : String? = nil
      directive_deprecation_origin : String? = nil
      module_deprecation_spelling : String? = nil
      if module_name
        # Every load-time deprecation carries an Origin block: real renders
        # it from the YAML tag on the module-name string, so a spelling
        # whose resolution rebuilds that name from parts loses the tag and
        # prints the position-less `Origin: <unknown>` form with an excerpt
        # instead of the positioned one (issues #917/#918 for the
        # builtin-core entries, issue #973 for the collection redirects).
        # The source map records the downstream map value's position
        # instead, so scan upward from the task start for the key.
        positionless_excerpt : String? = nil
        deprecated = false
        if origin_carrying_builtin_deprecation?(module_name)
          deprecated = true
          spelling, excerpt = builtin_deprecation_details(module_name, task_collections)
          module_deprecation_spelling = spelling
          positionless_excerpt = excerpt
        elsif deprecation_fqcn = redirect_deprecation_fqcn(module_name, task_collections)
          deprecated = true
          module_deprecation_spelling = deprecation_fqcn
          if deprecation_fqcn != module_name
            # A collection redirect resolved from a bare or ansible.legacy
            # spelling joins the collection onto the name, losing the tag -
            # real prints `Origin: <unknown>` with that FQCN as the whole
            # excerpt right after the warning line (live-verified vs
            # ansible-core 2.21.6 on `mysql_db:`, which is how the
            # net2grid.mysql-deploy role spells it). The as-written FQCN
            # keeps its tag and prints the positioned block below.
            positionless_excerpt = deprecation_fqcn
          end
        end
        module_deprecation_spelling = nil unless deprecated
        # A bare name a role's or the playbook's own `library/` serves
        # resolves to that file before any collection lookup (see
        # bare_name_with_library_source?), so the redirect the table above
        # just matched is never consulted and real prints no warning at
        # all (issue #2329 - webplates.xtrabackup's library/mysql_user.py
        # leaves its `mysql_user:` task silent, while the identical task
        # without the file warns). Checked only for a name the table
        # flagged: every other task would pay the filesystem lookups for
        # nothing.
        if deprecated && library_shadow.try(&.shadowed?) == true
          deprecated = false
        end
        deprecation_origin =
          if !deprecated
            nil
          elsif excerpt = positionless_excerpt
            "Origin: <unknown>\n\n#{excerpt}"
          else
            deprecation_pos =
              if action_directive_form
                mapping_module_origin
              else
                source_map.try(&.at?("#{keyword_prefix}/#{module_name}"))
              end
            if deprecation_pos
              line = deprecation_pos[0]
              if !action_directive_form && line > 0 && source_file && File.file?(source_file)
                # The source map records the map value's (nested) position,
                # but the Origin points at the module KEY's own line. Scan
                # upward from the value for the key when they differ.
                lines = source_lines_or_raise(source_file)
                key_line = line
                # The key is the LAST matching line above the value, so a
                # backwards scan stopping at the first hit finds the same
                # line as the forward scan over every line.
                key_needle = "#{module_name}:"
                (line - 1).downto(0) do |i|
                  if lines[i]?.try(&.includes?(key_needle))
                    key_line = i + 1
                    break
                  end
                end
                src_line = lines[key_line - 1]?
                if src_line && (key_idx = src_line.index("#{module_name}:"))
                  deprecation_pos = {key_line, key_idx + 1}
                end
              end
              deprecation_origin_block(source_file, source_map, deprecation_pos)
            end
          end
        if deprecated && action_directive_form && !templated_action_string
          # Real resolves a legacy action:/local_action: module lazily per
          # host at execution (Task._post_validate_args), so an unreached or
          # when:-skipped task prints nothing and a reached one prints the
          # warning under its own TASK banner with an Origin at the
          # directive's module-name token (issue #3195).
          directive_deprecation_spelling = module_deprecation_spelling
          directive_deprecation_origin = deprecation_origin
        elsif deprecated
          ResultDisplay.emit_module_redirect_deprecation(module_deprecation_spelling, deprecation_origin, task_collections)
        end
      end
      TaskDeprecationInfo.new(task_collections, directive_deprecation_spelling, directive_deprecation_origin, module_deprecation_spelling)
    end

    private def self.select_task_module(name : String?, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, keyword_prefix : String, index : Int32) : SelectedModule
      # Find the module (first key that's not a special keyword). Built
      # once as a frozen Set constant (SPECIAL_KEYS above) - this used to
      # allocate a ~110-element array plus two map copies per parsed task,
      # then linear-scan them per key.
      #
      # Pre-2.0 Ansible top-level task attributes, removed for a long time
      # now but still found verbatim in old roles sitting alongside a real
      # module key (nickjj.mariadb/.postgres/.phpfpm's own tasks/main.yml,
      # all three independently) - ansible-core's ModuleArgsParser
      # recognizes this specific set and refuses to even START the run
      # ("[ERROR]: conflicting action statements: <module>, <legacy_key>"),
      # a whole-playbook-abort like RemovedActionError above but at the
      # PARSER's own rc=4, not RemovedActionError's rc=1 - see
      # ConflictingActionStatementsError's own comment. Not a per-task
      # failure. Excluded from the module-name search below
      # (rather than added to SPECIAL_KEYS) so one of these appearing
      # BEFORE the Ansible module key in the YAML can't get mistaken for the
      # module itself either.
      module_name = nil
      module_params = nil
      legacy_conflict_key = nil
      # ansible's load-time task parse runs mod_args with
      # skip_action_validation=True, which makes the FIRST unrecognized
      # key the action and any second one the conflict - so the message
      # names them in task-key order: `sudo_user:` above `file:` reports
      # "sudo_user, file", not "file, sudo_user"
      # (alekseenkoss77.influxdb-backup). An action:/local_action:
      # directive is resolved before that walk, so its module always
      # leads the message regardless of where the legacy key sits
      # (mrlesmithjr.lsi-megaraid).
      legacy_key_first = false
      module_from_directive = false
      # An action:/local_action: directive ANYWHERE in the task is resolved
      # before ModuleArgsParser's key walk, so it is always the
      # already-chosen action - no other key can become the type-checked
      # action itself. ansibl3.ubuntu_sunjava writes `sudo: yes` ABOVE
      # `action: apt_repository ...`; real 2.21.6 reports the conflict
      # ("conflicting action statements: apt_repository, sudo"), not the
      # `sudo: yes` bool type error a directive-less task would get.
      action_directive_present = !directive(task_hash, "action").nil? ||
                                 !directive(task_hash, "local_action").nil?

      task_hash.each do |key, value|
        key_str = key.to_s
        if LEGACY_CONFLICTING_KEYS.includes?(key_str)
          # ansible-core's ModuleArgsParser has no notion of these as
          # attributes, so one written BEFORE the real module key is taken
          # as the action itself and type-checked first: `sudo: yes` above
          # `apt:` dies "unexpected parameter type in action: <class
          # 'bool'>", not the conflict (sprylab.tomcat-ubuntu) - unless a
          # directive already chose the action (see
          # action_directive_present above).
          if !action_directive_present && module_name.nil? && legacy_conflict_key.nil? &&
             (class_name = unexpected_meta_param_type(value))
            raise MetaActionTypeError.new(origin_error_render(
              unexpected_parameter_message(class_name),
              source_file, source_map, keyword_prefix))
          end
          legacy_key_first = module_name.nil?
          legacy_conflict_key = key_str
        elsif key_str == "static"
          # `static:` is a pre-2.x include-timeout hint that ansible-core
          # still parses as a TASK ATTRIBUTE (it belongs to TaskInclude/
          # IncludeRole), never a conflicting action - so it must not
          # trigger the conflict above nor be taken as the module itself
          # (AerisCloud.repos's `- include: amazon.yml` + `static: no`
          # wrongly died as "conflicting action statements: include,
          # static" instead of the include-removed error). Validated
          # against the resolved action after the loop below.
          next
        elsif !SPECIAL_KEYS.includes?(key_str) && !key_str.starts_with?("with_")
          # with_-prefixed keys are legacy LOOP keywords in Ansible
          # (any `with_<lookup>:`), never a module name - excluding them
          # here keeps a `with_url:` written before the module key from
          # being mistaken for the action itself.
          #
          # A SECOND non-keyword key beside the already-chosen action is
          # Ansible's own ModuleArgsParser conflict (live-verified
          # vs 2.19.11: an unknown `any_bogus_keyword:` beside debug:
          # refuses the whole playbook with "conflicting action
          # statements: <first>, <second>", named in task-key order, rc=4)
          # - not a silently-ignored extra key.
          if module_name
            raise ConflictingActionStatementsError.new(
              "conflicting action statements: #{module_name}, #{key_str}",
              origin_error_render(
                "conflicting action statements: #{module_name}, #{key_str}",
                source_file, source_map, keyword_prefix))
          end
          module_name = key_str
          module_params = value
          # Ansible type-checks the chosen action's value right
          # here - a non-string, non-mapping scalar (bool/int/list
          # free-form value) is mod_args' "unexpected parameter type in
          # action: <class '...'>" whole-playbook abort (rc=4,
          # live-verified vs 2.19.11 with `any_bogus_keyword: yes`),
          # BEFORE any later key's conflict can fire.
          if class_name = unexpected_meta_param_type(value)
            raise MetaActionTypeError.new(origin_error_render(
              unexpected_parameter_message(class_name),
              source_file, source_map, keyword_prefix))
          end
        end
      end

      # Legacy `action:`/`local_action:` directives (round 192 -
      # stefangweichinger.ansible_rclone's handler `action: ansible.builtin.
      # setup` crashed the whole run). Ansible treats these as "run
      # this module", NOT as module names: the value is `<module> [k=v
      # args]` free-form (or a bare module name), or `{module: ...,
      # args: {...}}`; `local_action:` is the same idea plus
      # delegate-to-the-controller (applied after task.delegate_to's own
      # parse below). Resolving BEFORE the legacy-conflicting-keys check
      # is deliberate: Ansible's ModuleArgsParser resolves the
      # directive first, so `local_action: wait_for port=22` next to a
      # legacy `sudo:` reports "conflicting action statements: wait_for,
      # sudo" (mrlesmithjr.lsi-megaraid), not the literal directive key.
      is_local_action = false
      # Any form of an old-style `action:`/`local_action:` directive
      # (string, mapping or templated). Real parses these through
      # mod_args' _normalize_old_style_args, which never emits the legacy
      # k=v merge deprecation - only the plain module-key string form
      # (_normalize_new_style_args) does - so the flag excludes them from
      # the warning below. It also keeps a directive's module name OFF the
      # playbook-load refusal paths: real resolves such a name lazily, per
      # host, in Task._post_validate_args, for either directive - a
      # when:-gated task with an unresolvable name must therefore not
      # abort the load (issue #666's old `unless is_local_action`
      # exclusion kept a mapping local_action: on the bare-key refusal
      # path instead), while a reached one fails the task (rc=2,
      # "Cannot resolve '...' to an action or module.", issues #666 and
      # #2836).
      action_directive_form = false
      # The directive's module-name source token (1-based line, column) -
      # the mapping form's own `module:` VALUE, the free-form string's value
      # token - which the runtime failure chain's "caused by" Origin points
      # at (see Task#unresolvable_directive_origin).
      mapping_module_origin = nil.as({Int32, Int32}?)
      templated_action_string = nil.as(String?)
      templated_action_site = nil.as({String, Int32, Int32}?)
      if (directive_key = module_name) && ACTION_DIRECTIVE_KEYS.includes?(directive_key)
        action_directive_form = true
        module_from_directive = true
        is_local_action = module_name.includes?("local_action")
        if (mp = module_params) && (s = mp.as_s?)
          tokens = s.strip.split(/\s+/, 2)
          if tokens[0].includes?("{{")
            # The module NAME is a template (jdauphant.intellij's `action:
            # "{{ ansible_pkg_mgr }} state=present name={{ item }}"`) -
            # only resolvable at run time, so keep the whole free-form
            # string for the executor (Task#templated_action) instead of
            # pretending the raw text is an unimplemented plugin. The
            # WHOLE leading template expression becomes module_name (the
            # fallback task name and any pre-execution inspection see the
            # as-written spelling, like the dict form below) - real
            # renders `TASK [{{ pm }}]`, while the whitespace-split first
            # token truncates the name to `TASK [{{]`.
            templated_action_string = s.strip
            if value_pos = source_map.try(&.at?("#{keyword_prefix}/#{directive_key}"))
              templated_action_site = {directive_key, value_pos[0], value_pos[1]}
            end
            module_name = s.strip[/\A(?:[^\s{]|\{\{.*?\}\})+/] || tokens[0]
          else
            module_name = tokens[0]
            rest = tokens[1]?
            module_params = rest && !rest.strip.empty? ? YAML::Any.new(rest) : YAML::Any.new(Hash(YAML::Any, YAML::Any).new)
            # The free-form string's value token (the whole `echo hi`
            # scalar, or its opening quote) is what real tags obj=
            # <module name> with, so the runtime unresolvable-module
            # chain's "caused by" Origin lands there - 4:15 in issue
            # #2836's repro, column 7 being the `action` key itself.
            mapping_module_origin = source_map.try(&.at?(
              "#{keyword_prefix}/#{directive_key}"))
          end
        elsif (mp2 = module_params) && (h = mp2.as_h?)
          # Real 2.19.11 prints the same mapping-form deprecation for a
          # mapping `local_action:` as for a mapping `action:` (live
          # verified), with the Origin at the mapping's first key - and it
          # prints it at load, before either directive's lazy module
          # resolution ever runs.
          warn_action_mapping_deprecation(source_file, source_map,
            keyword_prefix, directive_key)
          mod = ""
          # Ansible's dict-form action:/local_action: directive
          # (`action: {module: X, name: Y, state: Z}`, no args: wrapper
          # needed - the exact syntax real docs describe, equivalent to
          # the free-form `action: "X name=Y state=Z"` string form
          # above) treats every sibling key OTHER than `module` as a
          # param directly. This previously only recognized an explicit
          # nested `args:` dict and silently DROPPED every other sibling
          # key - cchurch.admin-users' own `action: {module: "{{
          # ansible_pkg_mgr }}", name: ..., state: present}` (round
          # 811129/812021) lost `name:`/`state:` entirely, failing with
          # "Missing required parameter: name" even though Ansible
          # forwards them fine. args: (if also present) is merged in on
          # top of the direct siblings - not Ansible's own
          # documented dict-form syntax, but this engine already
          # supported it as a nesting convenience before this fix, and
          # existing callers rely on it.
          collected = Hash(YAML::Any, YAML::Any).new
          h.each do |k, v|
            ks = k.to_s
            if ks == "module"
              mod = v.to_s
            elsif ks == "args"
              if (nested = v.as_h?)
                nested.each { |nested_key, nested_value| collected[nested_key] = nested_value }
              end
            else
              collected[k] = v
            end
          end
          raise "action: is missing 'module' in task '#{name || "at index #{index + 1}"}'" if mod.empty?
          if mod.includes?("{{")
            templated_action_string = mod
            if value_pos = source_map.try(&.at?("#{keyword_prefix}/#{directive_key}/module"))
              templated_action_site = {"module", value_pos[0], value_pos[1]}
            end
          end
          module_name = mod
          module_params = YAML::Any.new(collected)
          # The `module:` VALUE token's own source-map position - real
          # 2.19.11 pins the runtime unresolvable-module chain's "caused
          # by" Origin at it (the issue #666 repro's 6:17), distinct from
          # the task-level Origin at the task's name line. Captured for
          # every mapping-form directive; only a reached unresolvable one
          # ever renders it.
          mapping_module_origin = source_map.try(&.at?(
            "#{keyword_prefix}/#{directive_key}/module"))
        end
      end

      if module_name && legacy_conflict_key
        first_name = module_from_directive || !legacy_key_first ? module_name : legacy_conflict_key
        second_name = first_name == module_name ? legacy_conflict_key : module_name
        raise ConflictingActionStatementsError.new(
          "conflicting action statements: #{first_name}, #{second_name}",
          origin_error_render(
            "conflicting action statements: #{first_name}, #{second_name}",
            source_file, source_map, keyword_prefix))
      end
      SelectedModule.new(module_name, module_params, is_local_action, action_directive_form,
        mapping_module_origin, templated_action_string, templated_action_site)
    end

    private def self.parse_special_directive_task(name : String?, task_hash : Hash(YAML::Any, YAML::Any), play : Play, ctx : ParseContext) : Task?
      file_dir = ctx.file_dir
      playbook_dir = ctx.playbook_dir
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      index = ctx.source_index
      handler = ctx.handler
      keyword_prefix = task_source_prefix(source_prefix, index)
      # extract of parse_task's special-directive dispatch (issue #3282)
      # include_tasks: - Ansible's TaskInclude.check_options runs at
      # playbook-load time for include_tasks: too (a bad option, a missing
      # file path or a bad apply: aborts the whole run with rc=4 before
      # any play banner, live-verified vs 2.19.11), even though the file
      # itself is only read at run time.
      if include_tasks_value = directive(task_hash, "include_tasks")
        include_tasks_written = written_directive_key(task_hash, "include_tasks")
        include_tasks_args = include_merged_args(
          include_tasks_value, task_hash, source_file, source_map, source_prefix, index)
        include_tasks_file = validate_task_include_options(
          include_tasks_written, include_tasks_value, include_tasks_args,
          source_file, source_map, source_prefix, index)
        unless include_tasks_file
          # As above: a container file: value crashes real's path_dwim at
          # run time (issue #3279), so record it natively and let the
          # executor counterfeit it.
          if (native = include_file_native_value(include_tasks_args)) && !handler
            task = parse_include_tasks(name || include_tasks_written, task_hash, "", play, file_dir,
              native, ctx, include_tasks_args)
            task.has_explicit_name = !name.nil?
            task.written_action = include_tasks_written
            return task
          end
          # Real resolves a handler's include only when it is notified, so an
          # unnotified one must not refuse the run; degrade it instead.
          raise "include_tasks: missing a file path" if handler
          raise StaticImportMissingFileError.new(static_import_missing_file_render(""))
        end
        include_tasks_task = parse_include_tasks(name || include_tasks_written, task_hash, include_tasks_file, play, file_dir,
          include_file_native_value(include_tasks_args), ctx, include_tasks_args)
        include_tasks_task.has_explicit_name = !name.nil?
        include_tasks_task.written_action = include_tasks_written
        if source_map
          # The value the deprecation's Origin points at: the free-form
          # scalar's own token, or the mapping form's file: (an explicit
          # _raw_params wins over file:, matching check_options).
          directive_prefix = "#{keyword_prefix}/#{include_tasks_written}"
          dict = include_tasks_value.as_h?
          value_path = if dict && dict.has_key?("_raw_params")
                         "#{directive_prefix}/_raw_params"
                       elsif dict && dict.has_key?("file")
                         "#{directive_prefix}/file"
                       else
                         directive_prefix
                       end
          include_tasks_task.include_file_origin = source_map.at?(value_path) || source_map.at?(directive_prefix)
        end
        return include_tasks_task
      end

      if include_role_value = directive(task_hash, "include_role")
        include_role_args = include_role_merged_args(
          normalize_include_role_args(include_role_value, source_file, source_map, source_prefix, index),
          task_hash, source_file, source_map, source_prefix, index)
        include_role_task = parse_include_role(name, task_hash, written_directive_key(task_hash, "include_role"), include_role_args, play, file_dir, ctx: ctx)
        return include_role_task
      end

      # import_role: - Ansible resolves this statically at parse
      # time (so its tasks/handlers become part of the play up front,
      # unlike include_role's runtime dynamic inclusion). This codebase
      # doesn't do a true static splice for it; reusing include_role's
      # runtime machinery is a pragmatic approximation - the common case
      # (unconditional, non-looped import with vars:, e.g.
      # robertdebock.node_red's `import_role: name: robertdebock.
      # service`) behaves identically either way. Previously entirely
      # unhandled - "import_role" fell through to the module-name
      # dispatch below, failed plugin resolution, and the whole task was
      # silently dropped with only a yellow parse-warning (no TASK
      # header, no error surfaced in the run) - a role using it appeared
      # to just skip a step instead of failing loudly.
      # `static:` on import_role: is rejected the same way - Ansible
      # parses import_role: as an IncludeRole, which inherits TaskInclude's
      # attribute validation, and neither class has a `static` field, so the
      # error there names IncludeRole instead of TaskInclude (same shape and
      # rc=4 whole-playbook abort). See try_parse_import_tasks's matching
      # check for the ovirt.image-template provenance.
      if directive(task_hash, "import_role") && task_hash["static"]?
        raise InvalidIncludeAttributeError.new("static", "IncludeRole",
          include_attribute_render("static", "IncludeRole", source_file, source_map, keyword_prefix))
      end

      if import_role_value = directive(task_hash, "import_role")
        # IncludeRole's attribute validation runs before its argument load
        # and the static role-name resolution below, so `listen:` wins over
        # a missing role (live-verified vs 2.21.6).
        validate_listen_attribute(task_hash, "IncludeRole", source_file, source_map, source_prefix, index)
        import_role_args = include_role_merged_args(
          normalize_include_role_args(import_role_value, source_file, source_map, source_prefix, index),
          task_hash, source_file, source_map, source_prefix, index)
        # Ansible's IncludeRole.load argument validation runs at playbook
        # load, BEFORE the static role-name resolution below (a bad
        # option or a missing name aborts the run with rc=4 even when
        # the role exists, live-verified vs 2.19.11).
        validate_include_role_args(written_directive_key(task_hash, "import_role"), import_role_args, source_file, source_map, source_prefix, index)
        # The loop refusal sits between IncludeRole.load's argument
        # checks (above) and the bool conversion below - see
        # parse_include_role's own copy of this check.
        if task_hash_has_loop?(task_hash)
          raise_static_import_loop_error("import_role", source_file, source_map, keyword_prefix)
        end
        # A dict-form name resolves its inner role for the existence
        # and static-template checks below (the effective name).
        effective_static_name = begin
          raw_nm = import_role_args["name"]? || import_role_args["role"]?
          if raw_nm && (inner_h = raw_nm.as_h?)
            (inner_h["role"]? || inner_h["name"]?).try(&.as_s?)
          else
            raw_nm.try(&.as_s?)
          end
        end
        # Real converts an import_role:'s own boolean keywords (public,
        # allow_duplicates, rolespec_validate, rescuable) as part of loading it -
        # BEFORE it resolves the role name, so an unconvertible value
        # aborts the whole run (rc=4, no play banner) even when the role
        # itself does not exist (live-verified vs 2.19.11). The dynamic
        # include_role: form fails the same value at run time instead -
        # see parse_include_role.
        if (bool_failure = RoleBoolKeywords.failure(import_role_args))
          if source_map && (pos = source_map.at?("#{keyword_prefix}/#{written_directive_key(task_hash, "import_role")}/#{bool_failure.keyword}"))
            bool_failure.origin = pos
          end
          raise IncludeDirectiveError.new(role_bool_keyword_render(bool_failure, source_file))
        end
        # Like import_tasks:'s path, import_role:'s NAME is static -
        # Ansible resolves it before the run and refuses the whole
        # playbook if it can only be known from a fact. This engine
        # reused include_role's runtime path for import_role (see the
        # comment above), so the failure landed on that one task
        # mid-play, after earlier tasks had already run, instead of
        # stopping everything. Detecting it here restores Ansible's
        # blast radius: nothing runs at all.
        if role_name_raw = effective_static_name
          if role_name_raw.includes?("{{")
            # Resolved against the play's OWN vars, which Ansible
            # allows for a static import - only facts are off limits.
            # Substituting against an empty context would wrongly reject
            # `name: "{{ some_play_var }}"`.
            rendered = begin
              VarSubstitutor.new(vars: play.vars).substitute(role_name_raw, strict: true)
            rescue ex : UndefinedVariableError
              msg = ex.message || "role name is undefined"
              directive_prefix_un = "#{keyword_prefix}/#{written_directive_key(task_hash, "import_role")}"
              name_key_un = import_role_args.has_key?("name") ? "name" : "role"
              pos_un = source_map.try(&.at?("#{directive_prefix_un}/#{name_key_un}")) || source_map.try(&.at?(directive_prefix_un))
              render_un = origin_error_render_at(msg, source_file, source_map, pos_un)
              raise StaticImportRoleUndefinedError.new(msg, render_un)
            end

            # A bare reference raises above; a FILTER CHAIN
            # (`{{ ansible_os_family | lower }}`) stays lenient by design
            # and comes back either still-templated or as the engine's
            # "undefined" sentinel. Either way the name could not be
            # known before the run, which is what Ansible refuses.
            # An EMPTY result counts too: `{{ x | lower }}` with x
            # undefined renders to "" here, not to the sentinel and not
            # still-templated. A role name can never legitimately be
            # empty, so this is safe as well as necessary.
            if rendered.includes?("{{") || rendered.strip == "undefined" || rendered.strip.empty?
              first_var = role_name_raw.match(/\{\{\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || role_name_raw
              msg_un = "'#{first_var}' is undefined"
              directive_prefix_un = "#{keyword_prefix}/#{written_directive_key(task_hash, "import_role")}"
              name_key_un = import_role_args.has_key?("name") ? "name" : "role"
              pos_un = source_map.try(&.at?("#{directive_prefix_un}/#{name_key_un}")) || source_map.try(&.at?(directive_prefix_un))
              raise StaticImportRoleUndefinedError.new(msg_un, origin_error_render_at(msg_un, source_file, source_map, pos_un))
            end
          else
            # A literal (non-templated) name - Ansible resolves it
            # up front and refuses the WHOLE playbook if the role isn't
            # installed anywhere ("The role '<name>' was not found in:",
            # rc=1, zero tasks run), not a mid-play failure once this
            # one task is finally reached. Checked here (not deferred to
            # #parse_include_role, which has no existence check at all -
            # that's what let a role-private, never-installed cross-role
            # reference like this run 5 of the IMPORTING role's own
            # tasks before failing) so it's caught at the same static
            # parse time Ansible catches it at.
            # A static import_role: inside a ROLE's own tasks file names
            # roles relative to the PLAYBOOK (issue #742: sgaunet.devbox's
            # `import_role: {name: sgaunet.gh_role_installer, vars_from:
            # devbox}` sits in the devbox role's tasks) - resolving only
            # from the parsed file's dir declared the role "not found",
            # aborted this task's parse, and the enclosing preload's
            # blanket rescue then swallowed the error, silently disabling
            # the whole parse-time static chain for role-file imports.
            role_found = RoleLoader.role_exists?(role_name_raw, file_dir, play.collections, play.default_collection)
            role_found ||= playbook_dir ? RoleLoader.role_exists?(role_name_raw, playbook_dir, play.collections, play.default_collection) : false
            unless role_found
              # The search-path DISPLAY follows the playbook dir, not the
              # including file's own directory - Ansible's loader reports
              # the standard playbook-basedir list no matter how deep in
              # a role's tasks the import sits (2.19.11: import_role: in
              # roles/r3/tasks/sub/x.yml still reports
              # <playbook>/roles:...:<playbook>, not .../tasks/sub/roles).
              # Resolution itself (role_exists?) keeps its wider
              # role-relative search, which is a superset.
              message = RoleLoader.role_not_found_message(role_name_raw, playbook_dir || file_dir, role_task_collections(play), default_collection: play.default_collection)
              # Ansible's Origin for this raise points at the `name:` VALUE
              # (not the task's first key), live-verified vs 2.19.11. The
              # source map only has a `name` entry for the mapping form -
              # a k=v string form (`import_role: name=...`) has no `name`
              # KEY at all, and real points at the import_role VALUE's
              # first char there instead (site.yml:5:20), so fall back to
              # the value's own position when the name path is unmapped.
              directive_prefix = "#{keyword_prefix}/#{written_directive_key(task_hash, "import_role")}"
              name_prefix = "#{directive_prefix}/name"
              render_prefix = (source_map && source_map.at?(name_prefix)) ? name_prefix : directive_prefix
              render = origin_error_render(
                message, source_file, source_map, render_prefix)
              raise RoleNotFoundError.new(message, render)
            end
          end
        end

        return parse_include_role(name, task_hash, written_directive_key(task_hash, "import_role"), import_role_args, play, file_dir, is_static: true, ctx: ctx)
      end

      if meta_yaml = directive(task_hash, "meta")
        # An unnamed meta: task's banner is the action AS WRITTEN (FQCN or
        # short) - real (2.20.1) prints `TASK [ansible.builtin.meta]` for
        # an unnamed `ansible.builtin.meta:` task, same echo-the-source-
        # spelling rule as every other unnamed task (issue #685).
        meta_task = parse_meta_task(name || written_directive_key(task_hash, "meta"), task_hash, meta_yaml, source_file, source_map, source_prefix, index, handler)
        meta_task.has_explicit_name = !name.nil?
        return meta_task
      end

      if include_vars_yaml = directive(task_hash, "include_vars")
        written = ["include_vars", "ansible.builtin.include_vars", "ansible.legacy.include_vars"].find { |key| task_hash.has_key?(key) } || "include_vars"
        include_vars_task = parse_include_vars_task(name || written, task_hash, include_vars_yaml, source_file, source_map, source_prefix, index, play, handler)
        include_vars_task.has_explicit_name = !name.nil?
        return include_vars_task
      end

      # An inline (user-written) `validate_argument_spec:` task - real
      # ansible runs this controller-side action plugin anywhere, not just
      # as the role-synthesized validation task; krikri used to treat it
      # as an unimplemented module and merely skip it. Same pseudo-module
      # dispatch as include_vars above: the executor's
      # execute_validate_argument_spec handles it, so when:/ignore_errors:/
      # tags: keep behaving like any other controller-side task.
      if va_spec_yaml = directive(task_hash, "validate_argument_spec")
        written = ["validate_argument_spec", "ansible.builtin.validate_argument_spec", "ansible.legacy.validate_argument_spec"].find { |key| task_hash.has_key?(key) } || "validate_argument_spec"
        va_spec_task = parse_validate_argument_spec_task(name || written, task_hash, va_spec_yaml, play, handler, source_file, source_map, source_prefix, index)
        va_spec_task.has_explicit_name = !name.nil?
        return va_spec_task
      end
    end
  end
end
