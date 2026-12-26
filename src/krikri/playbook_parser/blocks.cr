require "../playbook_parser"

module Krikri
  class PlaybookParser
    # parse_block_task's helper - prepends the enclosing block's name to
    # each descendant's block_name_chain, recursing through nested
    # block:/rescue:/always: wrappers so a doubly-nested task's chain
    # reads outermost-first (see Task.block_name_chain). ORIGIN travels
    # with it (nil when the block's name value had no locatable position)
    # so a strict-undefined failure can point the keyword chain's middle
    # link at the block's own `name:` value.
    private def self.prepend_block_name_to_descendants(tasks : Array(Task), name : String, origin : String?) : Nil
      tasks.each do |child|
        child.block_name_chain = [name] + (child.block_name_chain || [] of String)
        child.block_name_chain_origins = [origin] + (child.block_name_chain_origins || [] of String?)
        each_task_child_list(child) { |list| prepend_block_name_to_descendants(list, name, origin) }
      end
    end

    # parse_block_task's helper: fill-the-gap delegate_to: propagation (a child's
    # own wins; nested wrappers inherit the outermost - issue #89). Public: the
    # executor routes dynamically loaded tasks through it (#2327).
    def self.propagate_delegate_to_descendants(tasks : Array(Task), delegate_to : String) : Nil
      tasks.each do |child|
        child.delegate_to = delegate_to if child.delegate_to.nil?
        # A child block's own (possibly just-filled) value is what its
        # own children inherit - an inner block that set its own
        # delegate_to: must override the outer one for its subtree.
        effective = child.delegate_to || delegate_to
        each_task_child_list(child) { |list| propagate_delegate_to_descendants(list, effective) }
      end
    end

    # block:/rescue:/always: wrapper keys must be Block fields; anything else is
    # refused rc=4, Origin at the key, no suppression line (live-verified vs
    # 2.21.6, issue #2693; become_pass: deliberately excluded). First bad key named.
    private def self.validate_block_attributes(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      allowed = %w[
        name block rescue always when tags vars become become_user
        become_method become_flags become_exe check_mode
        diff ignore_errors ignore_unreachable no_log notify run_once
        any_errors_fatal delegate_to delegate_facts remote_user
        connection environment timeout throttle collections debugger
        module_defaults port
      ]
      task_hash.each_key do |key|
        key_str = key.to_s
        next if allowed.includes?(key_str)
        # A handler block may carry listen: on its DESCENDANTS, never
        # on the wrapper - same refusal, same shape.
        render = nil
        if source_map && (pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{key_str}"))
          pos = key_origin_pos(source_file, pos, key_str)
          render = origin_error_render_at(
            "'#{key_str}' is not a valid attribute for a Block",
            source_file, source_map, pos)
        end
        raise InvalidIncludeAttributeError.new(key_str, "Block", render)
      end
    end

    private def self.parse_block_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), block_yaml : Array(YAML::Any), play : Play, ctx : ParseContext) : Task
      known_vars = ctx.known_vars
      source_file = ctx.source_file
      source_map = ctx.source_map
      source_prefix = ctx.source_prefix
      source_index = ctx.source_index
      # Block has no `listen` field (only Handler): `listen:` on the block wrapper
      # is a fatal rc=4 refusal, Origin at the key (live-verified vs 2.19.11,
      # issue #807). A plain handler entry's listen: stays valid below.
      validate_block_attributes(task_hash, source_file, source_map, source_prefix, source_index)

      task = Task.new(name, Task::BLOCK_MODULE)

      # Real's Block.load warns for the block's own tags BEFORE it loads
      # the block:/rescue:/always: children, so this cannot ride along
      # with the other keywords at the end of this method.
      if block_tags_yaml = task_hash["tags"]?
        warn_reserved_tagnames(block_tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
      end
      with_block_ambient(play, task_hash, source_file, source_map, source_prefix, source_index) do
        block_prefix = "#{task_source_prefix(source_prefix, source_index)}/block"
        # known_vars thread into blocks (a static import inside a block templates
        # its path with them - andock-ci.build), plus the block's own vars: over the
        # ambient context, under the statement's vars:/extra-vars.
        block_known_vars = known_vars ? known_vars.dup : Hash(String, JSON::Any).new
        yaml_vars_hash(task_hash["vars"]?).each { |key, value| block_known_vars[key] = value }
        task.block_tasks = parse_tasks(block_yaml, play, "task in block '#{name}'", ctx.with(known_vars: block_known_vars, source_prefix: block_prefix))

        if rescue_yaml = task_hash["rescue"]?.try(&.as_a?)
          task.rescue_tasks = parse_tasks(rescue_yaml, play, "task in rescue of block '#{name}'", ctx.with(known_vars: block_known_vars, source_prefix: "#{task_source_prefix(source_prefix, source_index)}/rescue"))
        end

        if always_yaml = task_hash["always"]?.try(&.as_a?)
          task.always_tasks = parse_tasks(always_yaml, play, "task in always of block '#{name}'", ctx.with(known_vars: block_known_vars, source_prefix: "#{task_source_prefix(source_prefix, source_index)}/always"))
        end
      end

      propagate_block_when_origins(task, task_hash, source_file, source_map, source_prefix, source_index)
      stamp_block_name(task, name, task_hash, source_file, source_map, source_prefix, source_index)
      propagate_block_delegate_to(task, task_hash)

      # Block-level settings gate/apply to the block as a whole; each
      # nested task still evaluates its own when:/tags:/etc in addition.
      parse_common_task_attributes(task, task_hash, play, "Block", source_file, source_map, source_prefix, source_index)
      # A block's own `module_defaults:` - ansible-core's Block inherits
      # Base's module_defaults FieldAttribute, so block scope sits between
      # play and task (live-verified vs 2.21.6: play defaults, the block's
      # entry overriding for every child, then the child's own). Left on
      # the block Task so the apply_module_defaults post-pass folds it
      # into each descendant's effective set exactly like a task-scope one.
      task.module_defaults = parse_module_defaults(task_hash["module_defaults"]?)
      # A block's ignore_errors: is inherited by every task inside block:,
      # rescue: and always: (real resolves it through the parent chain), so a
      # failing rescue task under `ignore_errors: true` is ignored too.
      inherit_ignore_errors(task)
      apply_become_keywords(task, task_hash, play)

      # A block's own `vars:` is inherited by every task nested inside it
      # (Ansible scoping) - was never parsed at all here, so it
      # silently vanished even though TaskExecutor#propagate_role_context
      # already merges enclosing.vars into each nested task, because
      # enclosing.vars was always empty for a block. Found via
      # linux-system-roles/logging's `Check logging inputs` block, which
      # computes `__logging_input_names` at block level for a nested
      # looped task's `when:` to reference.
      # (A block's own `vars:` - inherited by every task nested inside
      # it, Ansible scoping; was never parsed at all here before,
      # found via linux-system-roles/logging's `Check logging inputs`
      # block - is parsed by parse_common_task_attributes (task_keywords.cr),
      # shared with every other branch.)

      # A block's own `notify:` fires once if any task nested inside it
      # (block/rescue/always) changes, even when none of those nested
      # tasks have a notify: of their own - Ansible's own
      # block-level notify semantics. Never parsed here at all before,
      # so TaskExecutor#execute_block/#execute_block_multi's own
      # block-notify handling had nothing to read regardless. Found via
      # robertdebock.swap's own "Manage swap files." block.
      if notify_yaml = task_hash["notify"]?
        task.notify = notify_yaml.as_s? ? [notify_yaml.as_s] : notify_yaml.as_a.map(&.as_s)
      end

      task
    end

    # Makes the block's become-family/remote_user/port/no_log/check_mode/diff/
    # ignore_unreachable/timeout/throttle/environment keywords the ambient
    # defaults for its children, restoring the play state around the yielded
    # child parse (issue #3282).
    private def self.with_block_ambient(play : Play, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32, &) : Nil
      # Make the block's become:/become_user: the ambient default for children
      # (precedence task > block > role > play), save/restored around the child
      # parses so nested blocks inherit their immediate parent's become.
      saved_become = play.become?
      saved_become_expr = play.become_expr
      saved_become_user = play.become_user
      saved_become_flags = play.become_flags
      saved_become_method = play.become_method
      saved_keyword_origins = play.inherited_keyword_origins
      saved_become_invalid = play.become_invalid
      saved_templated_keywords = play.templated_keywords
      play.templated_keywords = layer_templated_keywords(saved_templated_keywords, task_hash)
      saved_invalid_keywords = play.invalid_keywords
      play.invalid_keywords = layer_invalid_keywords(saved_invalid_keywords, task_hash) do |keyword|
        keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, keyword)
      end
      play.become = resolve_become(task_hash, play)
      if task_hash["become"]?
        play.become_invalid = invalid_bool_keyword_text(task_hash["become"]?)
        play.become_expr = become_expr(task_hash)
      end
      play.become_user = task_hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      play.become_flags = task_hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      play.become_method = task_hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # remote_user: is an inherited FieldAttribute too, so a block-level one
      # reaches every child task that writes none of its own, and real
      # renders it per child as PlayContext's own templating operation
      # (issue #2376: galaxyproject.pulsar's block-level `remote_user: "{{ ...
      # }}"`, whose children a krikri that ignored the block value both
      # connected as the play's user and lost the block a fact read through
      # it prints).
      saved_remote_user = play.remote_user
      play.remote_user = task_hash["remote_user"]?.try { |v| safe_yaml_to_string(v).strip } || play.remote_user
      # connection: too, but kept apart from the play's own value, which
      # reaches the tasks through the host's connection variables.
      saved_block_connection = play.block_connection
      if (block_connection = task_hash["connection"]?) && !block_connection.raw.nil?
        play.block_connection = safe_yaml_to_string(block_connection)
      end
      # port: rides the same ambient-default chain as remote_user: (task >
      # block > play). A block that writes its own value shadows the
      # enclosing scope for its children; an explicit null does not (real's
      # FieldAttribute treats None as unset, so the play value inherits).
      saved_port = play.port
      saved_port_expr = play.port_expr
      saved_port_invalid = play.port_invalid
      saved_port_origin = play.port_origin
      parsed_block_port = PortKeyword.parse(task_hash["port"]?)
      if parsed_block_port.written?
        play.port = parsed_block_port.number
        play.port_expr = parsed_block_port.expr
        play.port_invalid = parsed_block_port.invalid
        play.port_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "port")
      end
      # A block that writes its OWN become-family keyword shadows the
      # ambient value an enclosing import_tasks: line contributed - its
      # children take the block's value, whose token lives in the same
      # file they do, so the shadowed entry must not label their chains.
      play.inherited_keyword_origins = drop_written_keyword_origins(saved_keyword_origins, task_hash)
      # An unconvertible or templated block-level become: is resolved per
      # child as it runs, labeled at the BLOCK's own value token (issue
      # #1497, #1845) - the child's file holds no such line to scan.
      # become_user:/become_flags: need the same record even for a plain
      # template: a dynamic include's children are parsed from ANOTHER
      # file, so their own keyword scan can never find the block's line,
      # and real prints the read at the block's value token when their
      # play context re-templates the inherited keyword (issue #2107).
      if written = ambient_keyword_origins(task_hash, source_file, source_map, source_prefix, source_index)
        recorded = written.reject { |keyword, _| keyword == "become" && !(play.become_invalid || play.become_expr) }
        unless recorded.empty?
          recorded.each { |keyword, origin| play.record_keyword_origin(keyword, origin) }
        end
      end

      # Same ambient-inheritance pattern as become: above, for the
      # block's own check_mode: (Ansible's precedence task > block
      # > play; a block-level `check_mode: true` simulates every task
      # inside - including command:/shell:, which do not support check
      # mode - and `check_mode: false` forces real execution under
      # --check). Previously never read at all: a block-level
      # `check_mode: false` was skipped under --check and a block-level
      # `check_mode: true` executed for real on an ordinary run, both
      # divergences live-verified against ansible-core 2.19.11. A
      # templated block-level value inherits as the raw expression so
      # resolve_task_check_mode renders it against live vars per task.
      saved_no_log_scope = play.no_log_scope
      play.no_log_scope = written_no_log_scope(task_hash, source_file, source_map, source_prefix, source_index) || saved_no_log_scope

      saved_check_mode = play.check_mode?
      saved_check_mode_expr = play.check_mode_expr
      play.check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)
      play.check_mode_expr = template_expression(task_hash["check_mode"]?)

      # Same ambient-inheritance pattern for the block's own `diff:`
      # (task > block > play, ansible's inherited FieldAttribute chain).
      # A block that does not write diff: leaves the play's ambient value
      # underneath so its children still inherit it.
      saved_diff_mode = play.diff_mode?
      saved_diff_mode_expr = play.diff_mode_expr
      if task_hash.has_key?("diff")
        block_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)
        block_diff_mode_expr = template_expression(task_hash["diff"]?)
        unless block_diff_mode.nil? && block_diff_mode_expr.nil?
          play.diff_mode = block_diff_mode
          play.diff_mode_expr = block_diff_mode_expr
        end
      end

      # Same ambient-inheritance pattern for the block's own
      # `ignore_unreachable:` (task > block > play, ansible's inherited
      # FieldAttribute chain). A block that does not write one leaves the
      # play's value as the ambient default underneath; a block that does
      # hands it to every child that lacks its own.
      saved_ignore_unreachable = play.ignore_unreachable?
      if block_ignore_unreachable = task_hash["ignore_unreachable"]?
        play.ignore_unreachable = parse_become_value(block_ignore_unreachable) || false
      end

      # Same ambient-inheritance pattern for the block's own `timeout:`
      # (ansible-core's per-task wall-clock limit; precedence task >
      # block > play, live-verified vs 2.19.11 - a block-level
      # `timeout: 2` fails each child task that runs past it, with the
      # child task's own Origin). nil means "block did not set one",
      # so the play's value stays the ambient default underneath.
      saved_task_timeout = play.task_timeout
      saved_task_timeout_expr = play.task_timeout_expr
      saved_task_timeout_invalid = play.task_timeout_invalid
      saved_task_timeout_origin = play.task_timeout_origin
      block_timeout, block_timeout_expr = parse_timeout_value(task_hash["timeout"]?)
      block_timeout_invalid = invalid_int_keyword_repr(task_hash["timeout"]?)
      play.task_timeout = block_timeout if block_timeout
      play.task_timeout_expr = block_timeout_expr if block_timeout_expr
      if block_timeout || block_timeout_expr || block_timeout_invalid
        play.task_timeout_invalid = block_timeout_invalid
        if block_timeout_invalid
          play.task_timeout_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "timeout")
        end
      end

      # And for the block's own `throttle:` (same task > block > play
      # precedence): a block that writes one hands it to every child, and
      # the play's value stays the ambient default for a block that does
      # not.
      saved_throttle = play.throttle_value
      block_throttle = sourced_throttle_value(task_hash["throttle"]?, source_file, source_map, source_prefix, source_index)
      play.throttle_value = block_throttle if block_throttle.written?

      # Same ambient-inheritance pattern for the block's own
      # `environment:` (Ansible's precedence task > block > play, per
      # variable). The block's layer is STACKED onto the ambient list
      # rather than replacing it, so a block env merges with the play's
      # instead of clobbering it; a templated string layer stays raw
      # and resolves at execution.
      saved_environment_layers = play.environment_layers
      saved_environment_origins = play.environment_layer_origins
      block_env = parse_environment_layers(task_hash["environment"]?)
      unless block_env.empty?
        play.environment_layers = saved_environment_layers + block_env
        play.environment_layer_origins = saved_environment_origins +
                                         environment_layer_origins(task_hash["environment"]?, source_file, source_map, task_source_prefix(source_prefix, source_index))
      end
      # ensure-restore, not fall-through-restore: if a child parse raises
      # (a typed bypass like RemovedActionError rethrown through
      # parse_tasks, or any parse error), the play's become must still be
      # restored - a clobbered play.become would silently leak the
      # block's escalation into every play section parsed AFTER it.
      begin
        yield
      ensure
        play.become = saved_become
        play.become_expr = saved_become_expr
        play.become_user = saved_become_user
        play.become_flags = saved_become_flags
        play.become_method = saved_become_method
        play.remote_user = saved_remote_user
        play.block_connection = saved_block_connection
        play.port = saved_port
        play.port_expr = saved_port_expr
        play.port_invalid = saved_port_invalid
        play.port_origin = saved_port_origin
        play.become_invalid = saved_become_invalid
        play.invalid_keywords = saved_invalid_keywords
        play.templated_keywords = saved_templated_keywords
        play.inherited_keyword_origins = saved_keyword_origins
        play.check_mode = saved_check_mode
        play.check_mode_expr = saved_check_mode_expr
        play.diff_mode = saved_diff_mode
        play.diff_mode_expr = saved_diff_mode_expr
        play.ignore_unreachable = saved_ignore_unreachable
        play.task_timeout = saved_task_timeout
        play.task_timeout_expr = saved_task_timeout_expr
        play.task_timeout_invalid = saved_task_timeout_invalid
        play.task_timeout_origin = saved_task_timeout_origin
        play.no_log_scope = saved_no_log_scope
        play.throttle_value = saved_throttle
        play.environment_layers = saved_environment_layers
        play.environment_layer_origins = saved_environment_origins
      end
    end

    private def self.propagate_block_when_origins(task : Task, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # Real inherits a block's own scalar `when:` into every task under
      # block:/rescue:/always: - the executor's inherit_when_condition
      # performs that run-time merge - and a child failing its inherited
      # conditional still gets real's two-level [ERROR] chain, with the
      # "caused by" Origin pinned at the BLOCK's when: VALUE token (issue
      # #570). The child's own file holds no `when:` for the executor's
      # locate_conditional_origin to scan (the inherited clause lives one
      # indent level up, on the block itself), so - like the import path's
      # stamp above - the same record the import stamp uses must travel
      # onto the children here, at parse time.
      if (block_when = task_hash["when"]?) && block_when.as_a?.nil? && source_file &&
         (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
        block_when_origin = {File.expand_path(source_file), when_pos[0], when_pos[1]}
        propagate_import_when_origins(task.block_tasks || [] of Task, nil, block_when_origin)
        propagate_import_when_origins(task.rescue_tasks || [] of Task, nil, block_when_origin)
        propagate_import_when_origins(task.always_tasks || [] of Task, nil, block_when_origin)
      end
      # The LIST form carries one position PER clause: real pins the
      # chain's "caused by" Origin on the failing clause's own item line,
      # not on the block's `when:` key the single record above can only
      # name (serlophug.ceph-config's `when: - not containerized_
      # deployment|bool` block, issue #996). The clause->position map is
      # the same one the static-import path builds, and the executor
      # already prefers it over the single inherited record.
      if (block_when_items = task_hash["when"]?.try(&.as_a?)) && source_file
        block_when_prefix = task_source_prefix(source_prefix, source_index)
        block_when_path = File.expand_path(source_file)
        clause_origins = Hash(String, {String, Int32, Int32}).new
        block_when_items.each_with_index do |item, item_idx|
          clause = safe_yaml_to_string(item).strip
          next if clause.empty?
          next unless (pos = source_map.try(&.at?("#{block_when_prefix}/when/#{item_idx}")))
          clause_origins[clause] = {block_when_path, pos[0], pos[1]}
        end
        unless clause_origins.empty?
          propagate_import_when_origins(task.block_tasks || [] of Task, clause_origins, nil)
          propagate_import_when_origins(task.rescue_tasks || [] of Task, clause_origins, nil)
          propagate_import_when_origins(task.always_tasks || [] of Task, clause_origins, nil)
        end
      end
    end

    private def self.stamp_block_name(task : Task, name : String, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      # Stamp this block's own name onto every descendant's
      # block_name_chain - AFTER the children parse, so a nested block's
      # own stamping (its children carry its name innermost) is already
      # in place and this outer pass prepends on top of it, outermost
      # first. See Task.block_name_chain for why the chain exists. The
      # name VALUE's own position rides along (nil when the source map
      # has no node for it) - the failure chain's middle link points
      # there, not at the child task.
      block_name_origin = nil
      if sf = source_file
        if (nm_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/name"))) && File.file?(sf)
          block_name_origin = ErrorBlock.origin_context(File.expand_path(sf), nm_pos[0], nm_pos[1])
        end
      end
      prepend_block_name_to_descendants(task.block_tasks || [] of Task, name, block_name_origin)
      prepend_block_name_to_descendants(task.rescue_tasks || [] of Task, name, block_name_origin)
      prepend_block_name_to_descendants(task.always_tasks || [] of Task, name, block_name_origin)
    end

    private def self.propagate_block_delegate_to(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      # A block's delegate_to: is inherited by every task nested inside it
      # (block:/rescue:/always:), the child's own delegate_to: winning -
      # Ansible runs and displays them against the delegated host
      # (`ok: [host -> localhost]`). The block Task object itself never
      # executes a module (execute_block only runs its children and
      # flatten_tasks drops the container), so stamping the value on the
      # block too is display-neutral; it exists so a NESTED block's
      # children inherit this block's value through the recursion above.
      if block_delegate = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
        task.delegate_to = block_delegate
        propagate_delegate_to_descendants(task.block_tasks || [] of Task, block_delegate)
        propagate_delegate_to_descendants(task.rescue_tasks || [] of Task, block_delegate)
        propagate_delegate_to_descendants(task.always_tasks || [] of Task, block_delegate)
      end
    end
  end
end
