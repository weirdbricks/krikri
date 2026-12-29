require "../playbook_parser"

module Krikri
  class PlaybookParser
    # import_tasks: resolves at PARSE time, splicing tasks into the caller;
    # its when:/tags: apply to each inlined task; loop: is refused
    # (StaticImportLoopError). Returns nil for non-import_tasks: nodes.
    private def self.try_parse_import_tasks(yaml : YAML::Any, play : Play, ctx : ParseContext) : Array(Task)?
      file_dir = ctx.file_dir
      known_vars = ctx.known_vars
      role_path = ctx.role_path
      playbook_dir = ctx.playbook_dir
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      source_index = ctx.source_index
      handler = ctx.handler
      hash = yaml.as_h?
      return nil unless hash

      import_value = directive(hash, "import_tasks")
      return nil unless import_value

      validate_import_tasks_statement(hash, handler, source_file, source_map, source_prefix, source_index)
      resolved_path, child_known_vars, import_line_vars = resolve_import_tasks_path(
        hash, import_value, known_vars, role_path, playbook_dir, file_dir, handler,
        source_file, source_map, source_prefix, source_index)
      imported_document = read_imported_tasks_document(resolved_path)
      return [] of Task unless imported_document
      imported_task_list, imported_source_map = imported_document
      imported_tasks = [] of Task
      with_import_tasks_ambient(play, hash, source_file, source_map, source_prefix, source_index) do
        imported_tasks = parse_tasks(imported_task_list, play, "task in imported #{resolved_path}", ctx.in_file(File.dirname(resolved_path), child_known_vars, File.expand_path(resolved_path), imported_source_map))
      end
      propagate_import_tasks_keywords(imported_tasks, hash, import_line_vars, source_file, source_map, source_prefix, source_index)
      imported_tasks
    end

    private def self.validate_import_tasks_statement(hash : Hash(YAML::Any, YAML::Any), handler : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # import_tasks: loads a TaskInclude (HandlerTaskInclude in a handler),
      # so Base._validate_attributes refuses `listen:` here before the file
      # is resolved - Origin at the key, with the suppression hint
      # (live-verified vs 2.21.6).
      validate_listen_attribute(hash, handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, source_prefix, source_index)

      # `static:` was removed by modern ansible-core; a TaskInclude carrying it
      # hard-fails the whole playbook rc=4 at load. Validated here so the blast
      # radius matches; the render covers both parse-time and runtime-include aborts.
      if hash["static"]?
        raise InvalidIncludeAttributeError.new("static", "TaskInclude",
          include_attribute_render("static", "TaskInclude", source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      # The import_tasks: line's own `vars:` (inherited by every task the
      # import inlines) must be a mapping - TaskInclude's field load
      # refuses anything else at playbook-load time (HandlerTaskInclude's
      # own wording inside a handler, live-verified vs 2.19.11).
      if (import_vars_raw = hash["vars"]?) && !import_vars_raw.raw.nil? && import_vars_raw.as_h?.nil?
        raise_non_dict_vars(handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, task_source_prefix(source_prefix, source_index))
      end

      # load_list_of_tasks get_vars's the import_tasks: statement itself
      # (see warn_reserved_vars' immediate comment), so its own vars warn
      # here, before the check_options/file resolution below that real
      # reaches afterwards.
      if import_vars = hash["vars"]?.try(&.as_h?)
        import_line = 1
        if source_map && (pos = source_map.at?(task_source_prefix(source_prefix, source_index)))
          import_line = pos[0]
        end
        warn_reserved_vars(import_vars.keys.map(&.to_s), source_file, import_line, immediate: true)
      end

      # The statement's own tags: warning belongs to the import LINE, so
      # it prints before the imported file's tasks are parsed (real loads
      # the TaskInclude before expanding the import - live-verified vs
      # 2.21.6).
      if import_tags_yaml = hash["tags"]?
        warn_reserved_tagnames(import_tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
      end

      # ansible's Task.preprocess_data runs BEFORE TaskInclude.check_options:
      # a with_*: loop keyword with no value, or one that repeats a loop
      # the same statement already assigned, is a plain AnsibleError
      # (rc=1, Origin at the statement) rather than a parser error. Has to
      # be checked here, before the attribute allowlist and options, to
      # keep that ordering.
      if preprocess_error = static_import_loop_preprocess_error(hash)
        raise StaticImportLoopPreprocessError.new(
          origin_error_render_at(preprocess_error, source_file, source_map,
            source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
      end

      # An unregistered with_<name>: is no loop keyword to Ansible: attribute
      # validation refuses it rc=4 (live-verified vs 2.21.6). Every with_ key is
      # checked - resolvable ones are rewritten, the rest refused (issue #2800).
      if with_keyword = first_unregistered_loop_keyword(hash)
        kind = handler ? "HandlerTaskInclude" : "TaskInclude"
        raise InvalidIncludeAttributeError.new(with_keyword, kind,
          include_attribute_render(with_keyword, kind, source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      # Base.validate's isa='string' check on loop_with: runs inside
      # load_data, i.e. before check_options and before helpers.py's
      # import-loop refusal (live-verified vs 2.21.6).
      validate_loop_with_type(hash, handler ? "HandlerTaskInclude" : "TaskInclude",
        source_file, source_map, task_source_prefix(source_prefix, source_index))
    end

    private def self.resolve_import_tasks_path(hash : Hash(YAML::Any, YAML::Any), import_value : YAML::Any, known_vars : Hash(String, JSON::Any)?, role_path : String?, playbook_dir : String?, file_dir : String, handler : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : {String, Hash(String, JSON::Any), Hash(String, JSON::Any)}
      # Ansible's TaskInclude.check_options runs at PLAYBOOK-LOAD
      # time for import_tasks: (live-verified vs 2.19.11: a bad option, a
      # missing file, or apply: on the import aborts the whole run with
      # an "[ERROR]: ..." + Origin block and rc=4 before any play banner).
      file_rel = validate_task_include_options(
        written_directive_key(hash, "import_tasks"), import_value,
        include_merged_args(import_value, hash, source_file, source_map, source_prefix, source_index),
        source_file, source_map, source_prefix, source_index)
      unless file_rel
        # validate returned nil only for a container file: value (list or
        # mapping), which reaches real's path_dwim and crashes there
        # (issue #3279) - but the loop refusal below still wins over
        # that crash, as it does over a scalar's. Without a covered
        # section the missing-file refusal keeps the load fatal
        # instead of the old swallowed warning.
        if import_loop_value(hash)
          raise StaticImportLoopError.new(
            origin_error_render_at(
              "You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.",
              source_file, source_map,
              source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
        end
        if crash_render = static_import_non_string_file_crash(import_value, source_prefix, role_path, handler)
          raise StaticImportNonStringFileError.new(crash_render)
        end
        raise StaticImportMissingFileError.new(static_import_missing_file_render(""))
      end

      # loops are checked AFTER check_options (helpers.py) and BEFORE the
      # path is templated/resolved: a looped import_tasks: is a whole-run
      # parser refusal, and it wins over a non-string file: value's
      # path_dwim crash. A null loop:/with_*: is NOT a loop (Task._loop is
      # None) and keeps the import working.
      if import_loop_value(hash)
        raise StaticImportLoopError.new(
          origin_error_render_at(
            "You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.",
            source_file, source_map,
            source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
      end

      # Real dies at path_dwim on a non-string file: value BEFORE any file
      # existence check - the crash fires whatever the stringified value
      # would have resolved to (issue #1122).
      if crash_render = static_import_non_string_file_crash(import_value, source_prefix, role_path, handler)
        raise StaticImportNonStringFileError.new(crash_render)
      end

      # The import path templates against PARSE-time-known vars only (never facts),
      # plus this statement's vars:, extra-vars last. The same context is handed
      # to nested imports (Task.get_vars walks the parent include chain).
      sub_vars = known_vars ? known_vars.dup : Hash(String, JSON::Any).new
      if pb = playbook_dir
        sub_vars["playbook_dir"] = JSON::Any.new(File.expand_path(pb)) unless sub_vars.has_key?("playbook_dir")
      end
      if rp = role_path
        sub_vars["role_path"] = JSON::Any.new(rp) unless sub_vars.has_key?("role_path")
      end
      import_line_vars = yaml_vars_hash(hash["vars"]?)
      import_line_vars.each { |key, value| sub_vars[key] = value }
      RunOptions.extra_vars.each { |key, value| sub_vars[key] = value }
      child_known_vars = sub_vars
      if file_rel.includes?("{{")
        original_file_rel = file_rel
        begin
          file_rel = VarSubstitutor.new(vars: sub_vars).substitute(file_rel, strict: true)
        rescue ex : UndefinedVariableError
          # The render's source-map lookups must use the directive name
          # exactly as written - most roles use the FQCN spelling
          # (besmirzanaj.ansible_role_avast_antivirus's
          # `ansible.builtin.import_tasks:`), and a bare "import_tasks"
          # path lookup finds no node, dropping the whole Origin block
          # down to the terse generic parse-error print. The value's own
          # sub-path follows Ansible's TaskInclude arg shape: a mapping
          # value points at its file:/_raw_params value, a bare string at
          # itself.
          written_key = written_directive_key(hash, "import_tasks")
          value_key = nil
          if dict = import_value.as_h?
            arg_keys = dict.keys.map(&.to_s)
            value_key = arg_keys.includes?("file") ? "file" : (arg_keys.includes?("_raw_params") ? "_raw_params" : nil)
          end
          raise StaticImportUndefinedError.new(
            "Error when evaluating variable in import path '#{original_file_rel}': #{ex.message}\n" \
            "When using static imports, ensure that any variables used in their names are defined in " \
            "vars/vars_files or extra-vars passed in from the command line. Static imports cannot use " \
            "variables from facts or inventory sources like group or host vars.",
            static_import_undefined_render(original_file_rel, ex.message.to_s, source_file, source_map, source_prefix, source_index, written_key, value_key))
        end
      end

      # Ansible's observed behaviour: DataLoader.path_dwim_relative falls
      # back to the playbook directory when a role's import target is
      # missing, so the error names the playbook-dir path.
      resolved_path = resolve_include_path(file_rel, file_dir, playbook_dir ? File.expand_path(playbook_dir) : nil)
      # Typed fatal, not a bare string raise: ansible-playbook
      # hard-stops the whole run here (see
      # StaticImportMissingFileError's own comment), and a bare Exception
      # was swallowed by parse_tasks's generic per-task rescue into a
      # warning + silent drop of the import (lucascbeyeler.zimbra,
      # round 900185).
      raise StaticImportMissingFileError.new(static_import_missing_file_render(resolved_path)) unless File.exists?(resolved_path)

      # Matches Ansible's ordering: the notice prints (at -vv) before any
      # nested imports inside the file itself are loaded.
      record_static_import(resolved_path)
      {resolved_path, child_known_vars, import_line_vars}
    end

    private def self.read_imported_tasks_document(resolved_path : String) : {Array(YAML::Any), YamlSourceMap}?
      imported_content = begin
        Vault.maybe_decrypt(File.read(resolved_path))
      rescue ex : IO::Error
        raise StaticImportUnreadableFileError.new(resolved_path, ex)
      end
      # A statically imported file can carry `!unsafe` scalars like any
      # other source; unmarked, their conditionals would be evaluated.
      UnsafeValues.mark_yaml_text(imported_content, resolved_path)
      # The import target goes through Ansible's DataLoader too, so the
      # unquoted-template refusal applies to it like to any other file
      # (before the parse, matching Ansible's load-time refusal).
      check_template_quoting(resolved_path, imported_content)
      # The imported file goes through real's YAML loader too, so a syntax
      # error is the same whole-run "[ERROR]: YAML parsing failed: ..."
      # refusal (rc=4) - not the generic per-task warning krikri's outer
      # rescue produced (the message also names the wrong file shape).
      imported_yaml = begin
        Krikri::YamlUserData.parse(imported_content)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(resolved_path, imported_content, ex)
      end
      imported_source_map = YamlSourceMap.scan(imported_content)
      # The imported file goes through Ansible's own DataLoader too, so
      # duplicate keys in it warn the same way the playbook's own do.
      warn_duplicate_map_keys(resolved_path, imported_source_map)
      # A falsy tasks document (comment-only, empty, false, 0, "") is zero tasks
      # with the warn-empty-import warning, not an error (live-verified vs 2.21.6).
      # Only truthy non-lists are refused below.
      if tasks_document_falsy?(imported_yaml)
        warn_empty_import(resolved_path)
        return nil
      end
      imported_task_list = imported_yaml.as_a?
      unless imported_task_list
        raise ImportedTasksNotListError.new(
          tasks_document_not_list_render("included task files must contain a list of tasks", resolved_path, imported_yaml, imported_source_map))
      end
      # ansible-core's load_list_of_tasks asserts on any non-mapping
      # entry (nil entries are skipped by load_list_of_blocks before that
      # check), and Block._load turns the assertion into a malformed-block
      # parser error naming the whole list.
      if first_malformed_imported_list(imported_yaml)
        raise MalformedImportedTasksError.new(malformed_imported_tasks_render(resolved_path, imported_yaml, imported_source_map))
      end
      {imported_task_list, imported_source_map}
    end

    private def self.with_import_tasks_ambient(play : Play, hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32, &) : Nil
      # become:/become_user: on the import_tasks: line apply to every inlined task:
      # temporarily ambient via play save/set/restore (as parse_block_task), so a
      # child's own become: still wins and the import line only fills the gap.
      saved_become = play.become?
      saved_become_expr = play.become_expr
      saved_become_user = play.become_user
      saved_become_flags = play.become_flags
      saved_become_method = play.become_method
      saved_keyword_origins = play.inherited_keyword_origins
      saved_become_invalid = play.become_invalid
      saved_templated_keywords = play.templated_keywords
      play.templated_keywords = layer_templated_keywords(saved_templated_keywords, hash)
      saved_invalid_keywords = play.invalid_keywords
      play.invalid_keywords = layer_invalid_keywords(saved_invalid_keywords, hash) do |keyword|
        keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, keyword)
      end
      saved_no_log_scope = play.no_log_scope
      play.no_log_scope = written_no_log_scope(hash, source_file, source_map, source_prefix, source_index) || saved_no_log_scope
      play.become = resolve_become(hash, play)
      if hash["become"]?
        play.become_invalid = invalid_bool_keyword_text(hash["become"]?)
        play.become_expr = become_expr(hash)
      end
      play.become_user = hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      play.become_flags = hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      play.become_method = hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # The import line's own become-family keywords become the ambient
      # default for the tasks it inlines, so their value tokens' positions
      # must travel with them: real labels an inlined task's keyword
      # failure at the line that actually wrote the value (this very
      # import line), even though the failing task's mapping lives in the
      # imported file (issue #1213, Alex2357.enable-vino).
      play.inherited_keyword_origins = merge_keyword_origins(saved_keyword_origins, ambient_keyword_origins(hash, source_file, source_map, source_prefix, source_index))
      # ensure-restore, not fall-through-restore: if the child parse
      # raises (a parse error, or a nested import), the play's become
      # must still be restored - a clobbered play.become would silently
      # leak this import's escalation into every task parsed AFTER it
      # (same reasoning as parse_block_task's own ensure-restore).
      begin
        yield
      ensure
        play.become = saved_become
        play.become_expr = saved_become_expr
        play.become_user = saved_become_user
        play.become_flags = saved_become_flags
        play.become_method = saved_become_method
        play.become_invalid = saved_become_invalid
        play.invalid_keywords = saved_invalid_keywords
        play.templated_keywords = saved_templated_keywords
        play.inherited_keyword_origins = saved_keyword_origins
        play.no_log_scope = saved_no_log_scope
      end
    end

    private def self.propagate_import_tasks_keywords(imported_tasks : Array(Task), hash : Hash(YAML::Any, YAML::Any), import_line_vars : Hash(String, JSON::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      import_when = hash["when"]?.try { |v| optional_condition_to_string(v) }
      import_when_list = hash["when"]?.try { |v| condition_to_list(v) }
      import_non_string_clauses = hash["when"]?.try { |v| non_string_condition_clauses(v) }
      # Per-clause import when: positions (issue #328): real evaluates the
      # import's clauses FIRST against each inlined task, so its
      # conditional-failure chain's "caused by" Origin names the failing
      # clause's own token in the IMPORTING file - a list item's own line
      # for the list form, the when: value token for a scalar. The merged
      # condition can no longer be re-located by scanning the child's file
      # (no such text there), conditioned exactly as below.
      import_when_origins = nil
      if import_when && source_file && source_map
        import_origin_prefix = task_source_prefix(source_prefix, source_index)
        import_origin_path = File.expand_path(source_file)
        if (import_when_yaml = hash["when"]?) && (import_when_items = import_when_yaml.as_a?)
          parsed_origins = Hash(String, {String, Int32, Int32}).new
          import_when_items.each_with_index do |item, item_idx|
            clause = safe_yaml_to_string(item).strip
            next if clause.empty?
            next unless (pos = source_map.at?("#{import_origin_prefix}/when/#{item_idx}"))
            parsed_origins[clause] = {import_origin_path, pos[0], pos[1]}
          end
          import_when_origins = parsed_origins unless parsed_origins.empty?
        elsif (when_pos_scalar = source_map.at?("#{import_origin_prefix}/when"))
          import_when_origins = {import_when => {import_origin_path, when_pos_scalar[0], when_pos_scalar[1]}}
        end
      end
      # A scalar `tags: never` (or any single tag) on an import_tasks:/
      # import_role: statement is as valid as the list form - real tags
      # the imported task tree with it either way.
      import_tags = hash["tags"]?.try { |tags_yaml| load_tag_list(tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags") } || [] of Tag
      # The import line's ignore_errors: is inherited by every task the
      # import statically inlines, exactly like when:/tags:/notify:
      # propagation below - real's FieldAttribute inherit rule applies the
      # statement's keywords to each inlined child (the child's own explicit
      # ignore_errors: wins; issue #1121, live-verified vs 2.19.11).
      import_ignore = hash["ignore_errors"]?.try { |v| parse_ignore_errors(v) }
      import_ignore_expr = template_expression(hash["ignore_errors"]?)
      import_ignore_written = !hash["ignore_errors"]?.nil?
      # notify: on the import_tasks: line propagates to every inlined task (each
      # notifies independently; Ansible dedups the handler run).
      import_notify = hash["notify"]?.try { |v| v.as_s? ? [v.as_s] : v.as_a.map(&.as_s) } || [] of String
      # `delegate_to:` on the import_tasks: line applies to every task the
      # import statically inlines, exactly like when:/tags:/notify:/vars:/
      # become: above (Ansible applies import-line keywords to all inlined
      # tasks) - a child task's OWN delegate_to: wins, this only fills the
      # gap (robertdebock.cups, round 1500129).
      import_delegate = hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      import_vars = import_line_vars
      # The when: value token's position real decorates a failing imported
      # task's conditional with, held out for the block-descendant
      # propagation below: real labels a child reached through an imported
      # `block:` with the IMPORTING file's token exactly like its parent
      # (fatal line's ` at '<main.yml>:5:9'` and the chain's "caused by"
      # Origin, issue #333, ivansible.lin_rclone), so the same record the
      # parent stamp itself uses must travel onto the block's children.
      import_inherited_origin = nil
      if import_when && hash["when"]?.try(&.as_a?).nil? && source_file &&
         (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
        import_inherited_origin = {File.expand_path(source_file), when_pos[0], when_pos[1]}
      end

      imported_tasks.each do |task|
        if import_when
          # Parent when: is PREPENDED: Ansible short-circuits left-to-right, so a false
          # parent gate must skip the file without evaluating a child's operands
          # (which may reference vars a skipped inner task never registered).
          # Capture the child's own forms before the prepend overwrites them.
          own_when_condition = task.when_condition
          own_when_condition_list = task.when_condition_list
          # Real's two-level conditional-failure chain points the "caused
          # by" Origin of an inlined import task's undefined-when failure
          # at the IMPORTING file's `when:` value token (issue #252,
          # Jooho.okd_prerequisites), which the executor can't find in the
          # task's own file because the when: lives here, on the import
          # line. Only a child with no own when: qualifies - with one, the
          # merged condition spans both files and the child's own site is
          # still locatable in its file.
          if own_when_condition.nil? && own_when_condition_list.nil? &&
             task.inherited_when_origin.nil? &&
             hash["when"]?.try(&.as_a?).nil? && (import_source = source_file) &&
             (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
            task.inherited_when_origin = {File.expand_path(import_source), when_pos[0], when_pos[1]}
          end
          # Every inlined child gets the import's clause positions (#328), not just the
          # childless case: a merged failing import clause must Origin at the importing
          # file. Doubly-inlined: the OUTERMOST import's stamp wins.
          if import_when_origins
            child_origins = task.imported_when_origins ||= Hash(String, {String, Int32, Int32}).new
            import_when_origins.each { |text, origin| child_origins[text] = origin }
          end
          task.when_condition = task.when_condition ? "(#{import_when}) and (#{task.when_condition})" : import_when
          # List form of the prepend above. Rebuild whenever either side is/is-becomes
          # list-strict - a scalar parent gate must not vanish behind a child's list
          # (the executor prefers the list), and scalar+scalar stays ALWAYS a list:
          # real strict-checks import and child when: as separate conditionals.
          parent_items = import_when_list || [import_when]
          own_items = own_when_condition_list || (own_when_condition ? [own_when_condition.as(String)] : [] of String)
          task.when_condition_list = parent_items + own_items
          task.add_non_string_when_clauses(import_non_string_clauses)
          PlaybookParser.record_parent_chain_when([task], parent_items, import_when_origins)
          # A block: task's children never got the stamps above - their
          # when: only arrives at RUN time (execute_block's
          # inherit_when_condition), and by then a strict-conditional
          # failure inside a plain child needs real's importing-file
          # labeling the parent's stamps provided before moving on
          # (issue #333: ivansible.lin_rclone's install.yml first task is
          # a `block:` whose child fails tasks/main.yml's
          # `when: lin_rclone_mounts |d([],true)` - krikri printed the
          # fatal line without the ` at ...` clause and no chain block at
          # all, where real prints the two-level chain).
          propagate_import_when_origins(task.block_tasks || [] of Task, import_when_origins, import_inherited_origin)
          propagate_import_when_origins(task.rescue_tasks || [] of Task, import_when_origins, import_inherited_origin)
          propagate_import_when_origins(task.always_tasks || [] of Task, import_when_origins, import_inherited_origin)
        end
        task.tags = (task.tags + import_tags).uniq
        # The import's tags are a STATIC context push (Ansible gives them
        # to every imported task and, via the import's implicit block, to
        # anything those tasks include at run time) - so they go into the
        # inherited context too, not just the task's own tags. Without
        # this, an import_tasks: nested include_tasks:'d file's inner
        # tasks would lose the import's tags at the second selection pass
        # (live-verified vs 2.19.11: `import_tasks: x, tags: [it]` where
        # x include_tasks:'s an untagged inner file - `--tags it` runs the
        # inner task in real Ansible).
        task.inherited_tags = (task.inherited_tags + import_tags).uniq
        unless import_notify.empty?
          task.notify = ((task.notify || [] of String) + import_notify).uniq
        end
        # The import line's vars: are a PARENT block's vars - a child
        # task's own vars: (or the block vars: it was parsed under) win a
        # name collision. Overwriting here made the import line beat the
        # child, so `import_tasks: x vars: {v: import}` around a child
        # `vars: {v: child}` printed import where real prints child
        # (live-verified vs 2.21.6).
        import_vars.each { |key, value| task.vars[key] = value unless task.vars.has_key?(key) }
        # Only when the import line itself wrote ignore_errors: - a nil
        # value must not clobber an ignore_errors: the child inherited
        # from the play (same precedence reasoning as
        # apply_play_ignore_errors: the nearest definition wins).
        if import_ignore_written
          if task.ignore_errors_kw.explicit?
            unless task.ignore_errors_kw.inherited_set?
              task.ignore_errors_kw.inherited_value = import_ignore || false
              task.ignore_errors_kw.inherited_expr = import_ignore_expr
              task.ignore_errors_kw.inherited_set = true
            end
          else
            task.ignore_errors_kw.value = import_ignore || false
            task.ignore_errors_kw.expr = import_ignore_expr
          end
        end
        # The import line's delegate_to: fills the gap only - a child
        # task that sets its own keeps it (see import_delegate above).
        if import_delegate && task.delegate_to.nil?
          task.delegate_to = import_delegate
          # Real ansible prints `ok: [testhost -> localhost]` for every
          # task inside an imported `block:` (robertdebock.haproxy's
          # assert.yml): the import's delegate_to: reaches the block's
          # children, not just the block task itself.
          propagate_delegate_to_descendants(task.block_tasks || [] of Task, import_delegate)
          propagate_delegate_to_descendants(task.rescue_tasks || [] of Task, import_delegate)
          propagate_delegate_to_descendants(task.always_tasks || [] of Task, import_delegate)
        end
      end
    end

    # try_parse_import_tasks's helper (#333): stamps import clause positions onto
    # block descendants too (the child's when: only appears at run time). The
    # outermost import's record wins per clause text.
    private def self.propagate_import_when_origins(tasks : Array(Task), when_map : Hash(String, {String, Int32, Int32})?, inherited_origin : {String, Int32, Int32}?) : Nil
      tasks.each do |child|
        if when_map
          origins = child.imported_when_origins ||= Hash(String, {String, Int32, Int32}).new
          when_map.each { |text, origin| origins[text] = origin }
        end
        # Same qualification as the parent's own inherited_when_origin
        # stamp above: only a child with no own when: - with one, the
        # merged condition spans both files and the child's own site is
        # still locatable in its file.
        child.inherited_when_origin = inherited_origin if inherited_origin &&
                                                          child.inherited_when_origin.nil? &&
                                                          child.when_condition.nil? && child.when_condition_list.nil?
        propagate_import_when_origins(child.block_tasks || [] of Task, when_map, inherited_origin)
        propagate_import_when_origins(child.rescue_tasks || [] of Task, when_map, inherited_origin)
        propagate_import_when_origins(child.always_tasks || [] of Task, when_map, inherited_origin)
      end
    end

    # Records static-import/roles: when: clauses onto spliced tasks as the PARENT
    # CHAIN they carry in Ansible (see BlockInheritedWhen), alongside the merged
    # when_condition and per-clause origins.
    def self.record_parent_chain_when(tasks : Array(Task), clauses : Array(String), origins : Hash(String, {String, Int32, Int32})? = nil) : Nil
      return if clauses.empty?
      tasks.each do |task|
        outer = task.block_inherited_when
        # Outermost first: a later (outer) import prepends its clauses in
        # front of the chain already recorded, the same order
        # inherit_when_condition merges them into when_condition_list.
        chain = clauses + (outer.try(&.conditions) || [] of String)
        merged_origins = outer.try(&.origins)
        if origins
          merged = merged_origins ? merged_origins.dup : Hash(String, {String, Int32, Int32}).new
          origins.each { |clause, origin| merged[clause] = origin }
          merged_origins = merged
        end
        condition = chain.size == 1 ? chain.first : chain.map { |clause| "(#{clause})" }.join(" and ")
        task.block_inherited_when = BlockInheritedWhen.new(condition, chain, merged_origins)
      end
    end
  end
end
