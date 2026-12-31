require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # raw: is internally aliased onto shell for argspec/dispatch, but Ansible
    # reports the task's own resolved FQCN 'ansible.builtin.raw' in arg
    # finalization errors and its free-form value as `_raw_params`.
    private def raw_action_task?(task : Task) : Bool
      PlaybookParser::RAW_ACTION_MODULES.includes?(task.action_name || task.module_name)
    end

    # The short module spelling AS WRITTEN in the source, which is what a
    # free-form module key looks like (`raw:` even when module_name is the
    # internally aliased ansible.builtin.shell).
    private def free_form_source_name(task : Task) : String
      (task.action_name || task.module_name).split(".").last
    end

    # command/shell/script/raw written free-form (`command: echo {{ x }}`, also
    # folded/literal blocks) name their argument `_raw_params` in Ansible's error
    # text, krikri's parser calls it `cmd`.
    private def free_form_raw_command?(task : Task) : Bool
      key = task
      if @free_form_raw_cache.has_key?(key)
        return @free_form_raw_cache[key]
      end
      result = PlaybookParser::RAW_COMMAND_MODULES.includes?(task.module_name) &&
               (free_form_call?(task) || free_form_directive_call?(task))
      @free_form_raw_cache[key] = result
      result
    end

    # Free-form include_vars carries its path as Ansible's `_raw_params` too
    # (`include_vars: "{{ undefined }}"` -> "Error while resolving value for
    # '_raw_params': 'undefined' is undefined", originally live-captured
    # on 2.19.11), but the task's module name is the engine-internal
    # `_include_vars`, which
    # free_form_call?'s as-written short-name match never finds in the
    # playbook source.
    private def free_form_include_vars?(task : Task) : Bool
      key = task
      if @free_form_include_vars_cache.has_key?(key)
        return @free_form_include_vars_cache[key]
      end
      result = task.include_vars? && free_form_value_in_source?(task, "include_vars")
      @free_form_include_vars_cache[key] = result
      result
    end

    # True when the task's module key carries a non-mapping inline value
    # (`module: text`), i.e. the argument arrives as `_raw_params` rather
    # than a `key: value` mapping. A bare `module:` (empty rest) returns
    # false.
    private def free_form_call?(task : Task) : Bool
      free_form_value_in_source?(task, free_form_source_name(task))
    end

    # A legacy free-form `action:`/`local_action: <module> <args>` directive
    # names its module INLINE, so the bare `shell:`/`command:` key
    # free_form_call? looks for never appears in the source (deveth0.pct's
    # `local_action: shell ssh ...`, issue #814). Ansible resolves such a
    # value through _normalize_old_style_args, which stores the argument
    # string under `_raw_params` exactly like a plain free-form call, so the
    # undefined-variable wording must rename `cmd` the same way.
    private def free_form_directive_call?(task : Task) : Bool
      key = task
      if @free_form_directive_cache.has_key?(key)
        return @free_form_directive_cache[key]
      end
      result = compute_free_form_directive_call?(task)
      @free_form_directive_cache[key] = result
      result
    end

    private def compute_free_form_directive_call?(task : Task) : Bool
      short = free_form_source_name(task)
      path = task.source_file
      return false unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      matcher = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:[ \t]*(?:ansible\.(?:builtin|legacy)\.)?#{Regex.escape(short)}(?:\s|\z)/
      ((task.source_line - 1)...Math.min(lines.size, task.source_line + KEYWORD_SCAN_LINE_WINDOW)).each do |idx|
        line = lines[idx]
        break if idx > task.source_line - 1 && next_task_marker?(lines, task.source_line - 1, line)
        stripped = line.strip.lchop("- ").strip
        return true if stripped.matches?(matcher)
      end
      false
    end

    private def free_form_value_in_source?(task : Task, short_name : String) : Bool
      key = {task, short_name}
      if @free_form_value_cache.has_key?(key)
        return @free_form_value_cache[key]
      end
      result = compute_free_form_value_in_source?(task, short_name)
      @free_form_value_cache[key] = result
      result
    end

    private def compute_free_form_value_in_source?(task : Task, short_name : String) : Bool
      path = task.source_file
      return false unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      if mapped = mid_line_module_key(lines, task, short_name)
        value = mapped[0].at?(mapped[2])
        return !!value && lines[value[0] - 1][value[1] - 1] != '{'
      end
      short = Regex.escape(short_name)
      matcher = /\A(?:ansible\.(?:builtin|legacy)\.)?#{short}:/
      ((task.source_line - 1)...Math.min(lines.size, task.source_line + KEYWORD_SCAN_LINE_WINDOW)).each do |idx|
        stripped = lines[idx].strip.lchop("- ").strip
        next unless stripped.matches?(matcher)
        rest = stripped.split(":", 2)[1]?.to_s.strip
        return !rest.empty? && !rest.starts_with?('{')
      end
      false
    end

    # Prints a result's stashed finalization error block, deduped across
    # the whole run exactly like the inline emission path (Ansible's
    # Display dedups by full formatted message - the Origin's file:line
    # makes the text task-unique).
    def self.flush_deferred_finalization_error_block(result : JSON::Any) : Nil
      return unless text = result.as_h?.try(&.["_ansible_finalization_error_block"]?).try(&.as_s?)
      emit_finalization_error_chain(text)
    end

    # The one place a finalization chain's text reaches the console, for
    # the inline and the stashed (deferred-display) paths alike. Real's
    # callback shows a failed result's captured deprecations BEFORE the
    # exception detail the result carries, so a task-arg template that also
    # read a top-level fact prints its INJECT_FACTS_AS_VARS block ahead of
    # this chain - the block is still held in the task's window when the
    # display site asks for the stashed chain (issue #2376:
    # galaxyproject.pulsar's loop_control.label block came out after the
    # chain, in the looped and the solo shape both).
    def self.emit_finalization_error_chain(text : String) : Nil
      return unless @@finalization_error_chain_seen.add?(text)
      ResultDisplay.replay_open_task_deprecation_capture
      puts text
    end

    # The one debug-detection spelling for tasks: debug via its resolved
    # FQCN (redirects and raw-aliasing already applied), never a bare
    # leaf-name comparison - a collection module that merely ends in
    # `debug` is not ansible's debug action.
    private def debug_task?(task : Task) : Bool
      finalization_module_name(task) == DEBUG_MODULE_FQCN
    end

    private def finalization_module_name(task : Task) : String
      key = task
      if @finalization_module_name_cache.has_key?(key)
        return @finalization_module_name_cache[key]
      end
      result = compute_finalization_module_name(task)
      @finalization_module_name_cache[key] = result
      result
    end

    private def compute_finalization_module_name(task : Task) : String
      # A bare name served by a role's / the playbook's own `library/`
      # module resolves as a legacy FILE plugin BEFORE any collection
      # redirect is consulted, and a legacy resolution has no collection
      # to name: ansible's `resolved_fqcn` (what this message reports,
      # ansible-core 2.19+ Task#_post_validate_args) stays the name
      # exactly as written (issue #1140: superlumic.superlumic-osx-defaults
      # ships library/osx_defaults, and its arg-finalization failure says
      # 'osx_defaults', not 'community.general.osx_defaults').
      raw = task.module_name
      if !raw.includes?('.') &&
         CollectionIndex.library_module?(raw, task.role_path, File.expand_path(@playbook_dir))
        return raw
      end
      return "ansible.builtin.raw" if raw_action_task?(task)
      name = PlaybookParser.resolve_module_name(task.module_name) ||
             fallback_finalization_module_name(task.module_name)
      # Ansible names a redirected module by its redirect target in this
      # message, even when the task was spelled ansible.builtin.* (live
      # 2.19.x: both `authorized_key:` and `ansible.builtin.authorized_key:`
      # report 'ansible.posix.authorized_key', bare `mount:` reports
      # 'ansible.posix.mount'). Dispatch still uses the builtin FQCN; only
      # the reported name follows the redirect. The builtin hop is only
      # the FIRST hop: the target collection's own meta/runtime.yml may
      # rename the leaf again (hetzner.hcloud 7.x renames its legacy
      # hcloud_* FQCNs onto unprefixed module files), and the name real
      # reports is the end of that full chain - so chase it here too
      # (issue #800).
      name = CollectionIndex.module_redirect_chain(name)
      # engine-internal pseudo modules (_include_vars, ...) are real actions
      name = "ansible.builtin.#{name.lchop('_')}" if name.starts_with?('_')
      name
    end

    # When krikri has no plugin for the name, ansible's task-args
    # finalization error still names the module the way its loader would
    # resolve it: a bare name with an ansible_builtin_runtime.yml
    # redirect shows the redirected FQCN (bare `docker_swarm_service:` ->
    # 'community.docker.docker_swarm_service'), not the bare name as
    # written.
    private def fallback_finalization_module_name(as_written : String) : String
      return as_written if as_written.includes?('.')
      CollectionIndex.builtin_module_redirect(as_written) || as_written
    end

    # The `[ERROR]:` chain block ansible-core 2.19.11 printed on
    # stdout BEFORE the fatal: line for a task-arg undefined failure
    # (originally live-captured; three levels, each with its own Origin
    # at the playbook YAML and "<<< caused by >>>" between them):
    #
    #   [ERROR]: Task failed: Finalization of task args for 'M' failed: E
    #
    #   Task failed.
    #   Origin: f.yml:5:7            <- the task's `name` key
    #   ...2 context lines + caret
    #
    #   <<< caused by >>>
    #
    #   Finalization of task args for 'M' failed.
    #   Origin: f.yml:6:7            <- the module key line
    #
    #   <<< caused by >>>
    #
    #   E (the "Error while resolving value for 'key': ..." inner error)
    #   Origin: f.yml:7:23           <- the param's value token
    #
    # The parser tracks the task's start line/column and the YAML source map
    # locates the module/param nodes, but the fallback line scanners still
    # resolve prose-level shapes; when the task cannot be located no block
    # is printed.
    private def emit_finalization_error_block(task : Task, ex : UndefinedVariableError, host : Host) : Nil
      if text = finalization_error_block_text(task, ex, host)
        TaskExecutor.emit_finalization_error_chain(text)
      end
    end

    # Renders the [ERROR] chain block's text WITHOUT printing it, so the
    # batch paths can defer the print to the failed result's own display
    # (see stash_finalization_error_block). Returns nil when the task's
    # source can't be located - no block either way, same as the emit-time
    # behavior this was split from.
    # VARS_CONTEXT: the failing task's own vars (the loop item included)
    # when the caller has them in scope - a lookup('vars', EXPR) param's
    # chain stanza needs them to evaluate EXPR the way the loop would
    # (issue #505); nil keeps the text-only reachability seed.
    private def finalization_error_block_text(task : Task, ex : UndefinedVariableError, host : Host, vars_context : Hash(String, JSON::Any)? = nil) : String?
      if task.adhoc_cli?
        return adhoc_finalization_error_block_text(task, ex)
      end
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      msg = ex.message || ""
      if ex.is_a?(TaskArgsKeySortError)
        return task_args_key_sort_block(task, ex, path, lines)
      end
      free_form = free_form_raw_command?(task)
      # A directive call's chain shape does NOT depend on the module being a
      # raw-command one: any `local_action: <module> <args>` whose args fail
      # finalization gets the whole directive value templated as one string,
      # so real prints the full message on the middle stanza and ends the
      # chain there (issue #1792, mm0.clone-and-upload-git-repository's
      # `local_action: git ... dest={{ temp_directory_local.path }}/{{ repo }}`
      # with repo undefined, live-verified vs 2.21.6).
      free_form_directive = free_form_directive_call?(task)
      free_form_include_vars = free_form_include_vars?(task)
      msg = msg.sub("Error while resolving value for 'cmd':", "Error while resolving value for '_raw_params':") if free_form
      msg = msg.sub("Error while resolving value for 'file':", "Error while resolving value for '_raw_params':") if free_form_include_vars
      # ansible-core 2.19 renders an undefined variable under the
      # environment: keyword as its own three-link keyword chain (issue
      # 625, live-captured), NOT the "Finalization of task args" chain
      # below - a keyword failure is not a task-arg one, and the middle
      # link carries no Origin with the raw value's python repr instead.
      if ex.is_a?(EnvironmentKeywordError)
        return environment_keyword_block(task, ex, path, lines)
      end
      l3 = msg
      module_name = finalization_module_name(task)
      # A free-form directive's middle stanza keeps the FULL message: its
      # value is templated as one string to split the module name off, so
      # ansible's chain has no separate per-key cause level to shorten it
      # to "failed." (deveth0.pct, originally live-captured on 2.19.11, issue #814) -
      # unlike a plain free-form call, where the failing key's own
      # resolution is a distinct level.
      l2 = free_form_directive ? "Finalization of task args for '#{module_name}' failed: #{msg}" : "Finalization of task args for '#{module_name}' failed."
      l1 = "Task failed: Finalization of task args for '#{module_name}' failed: #{msg}"

      l3, plugin_cause, vault_cause, storage_cause, template_miss_cause =
        finalization_cause_shapes(task, ex, host, msg, l3)

      origin_position = finalization_module_position(lines, task, module_name, free_form_directive)
      return unless origin_position
      name_idx, name_col, _named, module_idx, module_col, two_level = origin_position

      # Free-form include_tasks: has no locatable `_raw_params:` key in the
      # source - its value sits on the module key's own line, where
      # free_form_value_position's after-the-colon scan finds it
      # (originally live-verified vs 2.19.11: `include_tasks: "{{ state }}.yml"` ->
      # innermost Origin column 38, the value token's quote).
      # Dict-form include_tasks raises the same '_raw_params' message even
      # though its value sits on the later `file:` line (issue #202,
      # philnewm.vagrant_box_prep) - locate_param_key_position finds that
      # value's first character (quote included); the free-form scan stays
      # as the fallback for shapes with no `file:` key.
      # Free-form include_vars reaches this block through its own 'file'
      # wrapping (issue #230), and its `_raw_params` value sits on the
      # module key's line exactly like the free-form include_tasks shapes
      # below - only here free_form_value_position locates it (originally
      # live-captured 2.19.11: `include_vars: "{{ include_vars }}"` -> column
      # 17, the value token's quote).
      # The whole-string 'Task args must resolve to a dict' failure is
      # raised by Ansible with obj=the string args layer itself, so its
      # innermost Origin points at the value's first character on the
      # module key's line, not the module key (originally live-captured
      # 2.19.11: `pip: name=supervisor ...` -> 10:12) - the position
      # free_form_value_position already finds.
      dict_args_failure = msg.starts_with?("Task args must resolve to a 'dict'")
      include_tasks = ["include_tasks", Task::INCLUDE_TASKS_MODULE].includes?(task.module_name)
      # A free-form command/shell task's failing key is only the module
      # key's line when it names the free string itself (Ansible's
      # `_raw_params`, stored here as `cmd`): a NAMED key's error goes
      # through locate_param_value_line, which keeps both of Ansible's
      # origin rules - a key parsed out of the INLINE free string
      # (`creates={{ x }}` on the command line) carries the string's own
      # start position, while a key coming from the `args:` dict
      # (`chdir: "{{ app_path }}"`) carries its own value line (issue
      # 409, amritsingh.eye, originally live-captured 2.19.11).
      err_key = (m = msg.match(/\AError while resolving value for '([^']+)':/m)) ? m[1] : nil
      raw_params_failure = dict_args_failure ||
                           (free_form && (err_key.nil? || err_key == "_raw_params" || err_key == "cmd")) ||
                           (free_form_include_vars && (err_key.nil? || err_key.in?("file", "_raw_params")))
      # A free-form directive's whole value is templated as one string to
      # split the module name off, so the failure's span starts at the
      # value's first character - the module token itself, the same
      # position the middle stanza already carries.
      inline_value = free_form_directive ? nil : inline_module_value_position(lines, task, module_name, err_key)
      param_idx, param_col = if inline_value
                               inline_value
                             elsif raw_params_failure
                               if free_form_directive
                                 {module_idx, module_col}
                               else
                                 free_form_value_position(lines, module_idx, task.action_name || task.module_name) ||
                                   {module_idx, module_col}
                               end
                             else
                               located = locate_param_value_line(lines, module_idx, msg)
                               if located
                                 located
                               elsif include_tasks
                                 ((err_key == "_raw_params" ? locate_param_key_position(lines, module_idx, "file") : nil) ||
                                   free_form_value_position(lines, module_idx, module_name)) ||
                                   {module_idx, module_col}
                               else
                                 {module_idx, module_col}
                               end
                             end

      # When the fourth chained stanza is emitted, the third level's text
      # shortens to the prefix alone - the inner message moves entirely
      # into the chained stanza (originally live-verified p12 vs 2.19.11). A
      # template-lookup miss already owns its fourth stanza (above), so
      # the var-definition scan must not claim it.
      l2, l3, chain_stanza = finalization_chain_stanza(task, ex, host, msg, l2, l3, module_name, free_form_directive, vars_context)

      # A block-style MAPPING or LIST param chains one level DEEPER still:
      # see finalization_mapping_split (extracted verbatim, issue #3295
      # leftover) for the full live-captured rationale.
      l3, mapping_key_pos, mapping_val_stanza = finalization_mapping_split(ex, msg, l3, lines, path, module_idx, chain_stanza, template_miss_cause, storage_cause, inline_value)

      # A JSON source gives the action no Origin at all: real shows the
      # name as written instead, and never merges it with the task's.
      action_context = nil
      if ErrorBlock.positionless_source?(path)
        two_level = false
        written = mapped_module_key(task, module_name).try(&.[2].split('/').last)
        action_context = "Origin: <unknown>\n\n#{written || task.action_name || module_name}\n"
      end

      text = String.build do |io|
        io << "[ERROR]: " << l1 << "\n"
        if two_level
          io << "\n" << "Task failed: Finalization of task args for '#{module_name}' failed.\n"
          io << origin_context_block(path, lines, module_idx + 1, module_col)
        else
          io << "\nTask failed.\n"
          io << origin_context_block(path, lines, name_idx + 1, name_col)
          io << "\n<<< caused by >>>\n\n"
          io << l2 << "\n"
          io << (action_context || origin_context_block(path, lines, module_idx + 1, module_col))
        end
        # A free-form directive's middle stanza already carries the full
        # message, so ansible's chain ends there - no third level at all
        # (deveth0.pct, originally live-captured on 2.19.11, issue #814).
        unless free_form_directive
          io << "\n<<< caused by >>>\n\n"
          io << l3 << "\n"
          stanza3_pos = mapping_key_pos || {param_idx, param_col}
          io << origin_context_block(path, lines, stanza3_pos[0] + 1, stanza3_pos[1])
        end
        finalization_tail_stanza(io, mapping_val_stanza, plugin_cause, chain_stanza, vault_cause, storage_cause, template_miss_cause)
      end
      # Same dedup rule as emit_when_error_chain's (Ansible's Display dedups
      # by full formatted message; the Origin's file:line makes the text
      # task-unique, so a looped task's failing items display the chain
      # once) - applied by the caller at print time.
      ErrorBlock.collapse_positionless(text)
    end

    # TaskArgsChainTemplar's mixed-key sort TypeError (issue #3627): the
    # wrapper ("Finalization ... failed: '<' not supported...") carries
    # the full inner message in the caused-by link, and the task/module
    # origins collapse to one segment when the module key is the task's
    # own start line (`- debug:` with no name).
    private def task_args_key_sort_block(task : Task, ex : TaskArgsKeySortError, path : String, lines : Array(String)) : String?
      module_name = finalization_module_name(task)
      return nil unless pos = finalization_module_position(lines, task, module_name, false)
      name_idx, name_col, _named, module_idx, module_col, two_level = pos
      wrapped = "Finalization of task args for '#{module_name}' failed: #{ex.detail}"
      if two_level
        return "[ERROR]: Task failed: #{wrapped}\n" + origin_context_block(path, lines, module_idx + 1, module_col) + "\n"
      end
      String.build do |io|
        io << "[ERROR]: Task failed: " << wrapped << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << wrapped << "\n"
        io << origin_context_block(path, lines, module_idx + 1, module_col)
        io << "\n"
      end
    end

    # The task-arg finalization chain for an ad-hoc CLI task (issue #3624):
    # real tags the synthesized task Origin(<adhoc '<module>' task>) with the
    # task-dict repr, the module name Origin(<CLI option '-m'>), and the
    # failing decoded arg Origin(<CLI option '-a'>).
    private def adhoc_finalization_error_block_text(task : Task, ex : UndefinedVariableError) : String?
      spelling = task.adhoc_module_spelling
      return nil unless spelling
      module_name = finalization_module_name(task)
      msg = ex.message || ""
      if msg.includes?("Error while resolving value for 'cmd':") &&
         !task.params.has_key?("_raw_params") && task.params.has_key?("cmd")
        msg = msg.sub("Error while resolving value for 'cmd':", "Error while resolving value for '_raw_params':")
      end
      l1 = "Task failed: Finalization of task args for '#{module_name}' failed: #{msg}"
      l2 = "Finalization of task args for '#{module_name}' failed."
      value_text = nil.as(String?)
      if key = msg.match(/\AError while resolving value for '([^']+)':/).try(&.[1])
        if args = task.adhoc_args
          raw_value = args[key]? || (key == "_raw_params" ? args["cmd"]? : nil) || (key == "cmd" ? args["_raw_params"]? : nil)
          value_text = ResultDisplay.adhoc_value_text(raw_value) if raw_value
        end
      end
      value_text ||= ""
      String.build do |io|
        io << "[ERROR]: " << l1 << "\n"
        io << "\nTask failed.\n"
        io << ResultDisplay.description_origin_context("<adhoc #{ResultDisplay.python_repr_string(spelling)} task>", task.adhoc_task_repr) << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << l2 << "\n"
        io << ResultDisplay.description_origin_context("<CLI option '-m'>", spelling) << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << msg << "\n"
        io << ResultDisplay.description_origin_context("<CLI option '-a'>", value_text) << "\n"
        io << "\n"
      end
    end

    # finalization_error_block_text's module-position resolution. Returns
    # {name_idx, name_col, named, module_idx, module_col, two_level}
    # or nil when no position resolves (the caller returns nil).
    private def finalization_module_position(lines : Array(String), task : Task, module_name : String, free_form_directive : Bool) : {Int32, Int32, Bool, Int32, Int32, Bool}?
      # Ansible's task Origin is the task mapping's start and its action
      # Origin the module key, two levels only when those coincide.
      if !free_form_directive && (mapped = mapped_module_key(task, module_name))
        key = mapped[3]
        return {task.source_line - 1, task.source_col, true, key[0] - 1, key[1],
                key == {task.source_line, task.source_col}}
      end
      origin_line = task_origin_line(lines, task)
      return unless origin_line
      name_idx, name_col, named = origin_line
      if named
        # Locate by the module name AS WRITTEN in the source
        # (task.action_name, the pre-resolution spelling): the resolved
        # task.module_name is the redirect target for a redirected
        # builtin (`ansible.builtin.authorized_key:` ->
        # ansible.posix.authorized_key) and ansible.builtin.<leaf> for
        # an `ansible.legacy.<leaf>:` key, and neither reported name
        # matches the playbook text, so locating by it alone drops the
        # whole block (issue #3130). The resolved and reported names
        # stay as fallbacks for tasks built outside the parser (no
        # action_name), whose short form matches a bare-name line.
        module_line = locate_module_key_line(lines, name_idx, task.action_name || task.module_name) ||
                      locate_module_key_line(lines, name_idx, task.module_name) ||
                      locate_module_key_line(lines, name_idx, module_name) ||
                      directive_mapping_module_position(lines, name_idx) ||
                      (free_form_directive ? directive_free_form_module_position(lines, name_idx, free_form_source_name(task)) : nil)
        return unless module_line
        module_idx, module_col = module_line
        two_level = false
      else
        # A task without `name:` starts at its module key: the task-level
        # and module-level origins are the same line, so Ansible prints two
        # levels - "Task failed: Finalization ... failed." then the cause.
        module_idx = name_idx
        module_col = name_col
        two_level = true
        # A nameless free-form directive still separates its task level (the
        # `- local_action:` line itself) from the module token opening the
        # value, so real prints the ordinary two-stanza chain there - "Task
        # failed." at the directive line, then the full middle message at the
        # module token - not the collapsed single-segment shape a `- git:`
        # key gets (live-verified vs 2.21.6, issue #1792).
        if free_form_directive
          short = free_form_source_name(task)
          pos = directive_module_token_position(lines[module_idx], module_idx, short) ||
                directive_free_form_module_position(lines, module_idx, short)
          if pos
            module_idx, module_col = pos
            two_level = false
          end
        end
      end
      {name_idx, name_col, named, module_idx, module_col, two_level}
    end

    # finalization_error_block_text's chain-stanza shortening. Returns the
    # possibly-shortened {l2, l3} and the chain stanza.
    private def finalization_chain_stanza(task : Task, ex : UndefinedVariableError, host : Host, msg : String, l2 : String, l3 : String, module_name : String, free_form_directive : Bool, vars_context : Hash(String, JSON::Any)?) : {String, String, String?}
      # When the fourth chained stanza is emitted, the third level's text
      # shortens to the prefix alone - the inner message moves entirely
      # into the chained stanza (originally live-verified p12 vs 2.19.11). A
      # template-lookup miss already owns its fourth stanza (above), so
      # the var-definition scan must not claim it.
      chain_stanza = (ex.template_origin || ex.recursion_origin) ? nil : chain_value_failure_stanza(task, msg, host, vars_context)
      if chain_stanza && (cm = msg.match(/\A(Error while resolving value for '[^']+'): /))
        l3 = cm[1] + "."
        # A free-form directive's middle stanza carries the whole message
        # only when the chain ENDS there; a failure that chains one level
        # deeper (into a variable's own definition) shortens it to the same
        # param-level prefix, its inner message living in the last stanza
        # like any other shape (live-verified vs 2.21.6, issue #1792).
        if free_form_directive
          l2 = "Finalization of task args for '#{module_name}' failed: #{l3}"
        end
      end
      {l2, l3, chain_stanza}
    end

    # finalization_error_block_text's block-mapping split (issue
    # 3295 leftover): extracted verbatim. Returns the possibly
    # shortened l3 plus the mapping positions/stanza.
    private def finalization_mapping_split(ex : UndefinedVariableError, msg : String, l3 : String, lines : Array(String), path : String, module_idx : Int32, chain_stanza : String?, template_miss_cause : String?, storage_cause : String?, inline_value : {Int32, Int32}?) : {String, {Int32, Int32}?, String?}
      # A block-style MAPPING or LIST param chains one level DEEPER still
      # (originally live-captured on ansible-core 2.19.11, issue #265,
      # opichon.mysql-backup's docker_container env, and issue #323,
      # s2ansible.zabbix_host's local_action zabbix_host host_groups):
      # the params stanza shortens to "Error while resolving value for
      # 'K'." with Origin at the block's FIRST entry line (a mapping key
      # or a list's dash, column = indent+1), and a fourth stanza holds
      # the inner failure message with Origin at the failing value
      # token's first character (quote included). A block param whose
      # entries never carry the failing `{{ }}` span keeps the param's
      # own origin and the three-stanza block; a flow container takes
      # the adjacent branch below. The var-definition chain above stays
      # ahead: a var whose
      # own definition bottoms out at the same message is ansible's
      # OTHER fourth-stanza shape (issue #36) - when that stanza applies,
      # this one does not.
      #
      # Any failure carrying a template origin splits the same way, not
      # just the plain-undefined message (issue #803, originally live-captured
      # 2.19.11: an attribute miss, "Syntax error in template: ..." and
      # "Error rendering template: ..." all shorten the params stanza and
      # append the inner message as a fourth link). What DOESN'T split
      # keeps the three-stanza block: a lookup or filter-plugin RUNTIME
      # failure has no template origin in ansible's chain, so
      # resolving_value_error attaches no span for it and the gate below
      # declines. For the split shapes the failing entry is located by
      # the span text the substitutor recorded (#expand_mustache_spans),
      # which the message alone cannot always name.
      mapping_key_pos : {Int32, Int32}? = nil
      mapping_val_stanza : String? = nil
      if chain_stanza.nil? && template_miss_cause.nil? && storage_cause.nil? &&
         (pm = msg.match(/\AError while resolving value for '([^']+)': (.*)\z/m))
        param_key = pm[1]
        inner_msg = pm[2]
        undefined_var = inner_msg.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/).try(&.[1])
        # When the substitutor could not record a span (a `{% %}` block
        # tag renders the whole param at once, so there is no single
        # `{{ }}` text to record), a message that NAMES the failing
        # member still locates an unambiguous entry: the name must match
        # exactly one entry's template text, else this declines rather
        # than guessing (issue #803).
        named_fallback = ex.span ? nil : failing_name_from_message(inner_msg)
        if (undefined_var || ex.span || named_fallback) &&
           (mp = mapping_value_failure_origin(lines, module_idx, param_key, undefined_var || named_fallback, ex.span, require_unique: named_fallback != nil))
          l3 = "Error while resolving value for '#{param_key}'."
          mapping_key_pos = mp[0]
          mapping_val_stanza = inner_msg + "\n" +
                               origin_context_block(path, lines, mp[1][0] + 1, mp[1][1])
        elsif ex.span &&
              (fp = flow_container_value_failure_origin(lines, module_idx, param_key, ex.span, inline_value))
          # A FLOW-style container splits the same way, but stanza 3
          # keeps the flow value's own position (already param_idx/
          # param_col) and only the fourth link is new (originally
          # live-captured 2.19.11).
          l3 = "Error while resolving value for '#{param_key}'."
          mapping_val_stanza = inner_msg + "\n" +
                               origin_context_block(path, lines, fp[0] + 1, fp[1])
        end
      end
      {l3, mapping_key_pos, mapping_val_stanza}
    end

    # finalization_error_block_text's fourth-stanza tail (issue
    # 3295 leftover): extracted verbatim from the String.build.
    private def finalization_tail_stanza(io : IO, mapping_val_stanza : String?, plugin_cause : String?, chain_stanza : String?, vault_cause : String?, storage_cause : String?, template_miss_cause : String?) : Nil
      if mapping_val_stanza
        io << "\n<<< caused by >>>\n\n"
        io << mapping_val_stanza
        io << "\n"
      elsif cause = plugin_cause
        io << "\n<<< caused by >>>\n\n"
        io << cause << "\n"
        io << "\n"
      elsif chain_stanza
        io << "\n<<< caused by >>>\n\n"
        io << chain_stanza
        io << "\n"
      elsif vault_cause
        io << "\n<<< caused by >>>\n\n"
        io << vault_cause
        io << "\n"
      elsif storage_cause
        io << "\n<<< caused by >>>\n\n"
        io << storage_cause
        # The method's repr is the record's last line and real leaves a
        # blank line before the fatal dump (issue #2806).
        io << "\n\n"
      elsif template_miss_cause
        io << "\n<<< caused by >>>\n\n"
        io << template_miss_cause
        io << "\n"
      else
        io << "\n"
      end
    end

    # finalization_error_block_text's cause-shape classification (issue
    # 3295): the near-identical match blocks that shorten l3 and split
    # off an innermost cause stanza, extracted verbatim as one helper.
    # The FIRST matching shape wins - the sequential plugin_cause.nil?
    # guards and the vault/storage/template checks below keep their
    # exact relative order (see each block's own comment for its live
    # instance). Returns {l3, plugin_cause, vault_cause, storage_cause,
    # template_miss_cause}; any cause may be nil.
    private def finalization_cause_shapes(task : Task, ex : UndefinedVariableError, host : Host, msg : String, l3 : String) : {String, String?, String?, String?, String?}
      # A test-plugin failure can carry one MORE cause level: Ansible's
      # chain ends "... : The test plugin 'FQCN' failed: <cause>" and the
      # block then shows "Error while resolving value for 'KEY': The test
      # plugin 'FQCN' failed." (Origin at the param), then the bare
      # <cause> text with NO Origin. That extra level only exists when the
      # plugin wrapped an underlying Python exception; a validation error
      # it raised directly stays inline on the params stanza
      # (live-verified vs 2.21.6, issue #1365).
      # A FILTER plugin whose own builtin exception bubbled out of the core
      # filter (hash's hashlib ValueError, strftime's rejected epoch
      # argument) chains the same way; a filter that words its own failure
      # directly (mandatory, join) keeps the full text in the middle stanza
      # with no extra level (issue #2771, live-verified vs 2.21.6).
      test_plugin_pattern = /\A(Error while resolving value for '[^']+': The test plugin '[^']+' failed): (.*)\z/m
      filter_plugin_pattern = /\A(Error while resolving value for '[^']+': The filter plugin '[^']+' failed): (.*)\z/m
      plugin_cause = nil
      if (m = msg.match(test_plugin_pattern)) && !m[2].empty? && PluginFailure.chained_cause?(m[2])
        l3 = m[1] + "."
        plugin_cause = ex.is_a?(TestPluginCauseError) ? ex.cause_record : m[2]
      end
      if plugin_cause.nil? && (m = msg.match(filter_plugin_pattern))
        if inner = PluginFailure.argument_must_be_iterable_cause(m[2])
          l3 = "#{m[1]}: argument must be iterable"
          plugin_cause = inner
        elsif inner = PluginFailure.json_query_unknown_function_cause(m[2])
          plugin_cause = inner
        elsif PluginFailure.chained_cause?(m[2])
          l3 = m[1] + "."
          plugin_cause = m[2]
        end
      end

      # A FILTER plugin that failed on an ARGUMENT whose type ansible rejects
      # splits the same way: the params stanza shortens to "Error while
      # resolving value for 'KEY': The filter plugin 'F' failed." and the
      # cause carries the Origin-less record holding the offending value
      # (michaelsjp.ansible_role_bootstrap's `default('', '0.0.3-1_all')`,
      # issue #2487, live-verified vs 2.21.6). Every other filter failure
      # ends the chain at the params stanza - see FilterPluginError's
      # cause_record.
      if plugin_cause.nil? && ex.is_a?(FilterPluginCauseError) &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The filter plugin '[^']+' failed): /m))
        l3 = m[1] + "."
        plugin_cause = ex.cause_record
      end

      # A lookup that fails while its plugin loads (a missing Python
      # library) splits like the test-plugin case above - see
      # LookupLoadFailure for when it stays whole.
      if plugin_cause.nil? && msg.starts_with?("Error while resolving value for ") &&
         (load_failure = LookupLoadFailure.split(msg))
        l3, plugin_cause = load_failure
      end

      # A lookup whose RUN failure wrapped an underlying exception splits
      # like the test-plugin case above: the params stanza keeps only
      # "Error while resolving value for 'KEY': The lookup plugin 'X'
      # failed." and the plugin's wrapped-error text becomes the
      # Origin-less innermost stanza. The amazon.aws lookups' own
      # ClientError/BotoCoreError handler raises "Failed to retrieve
      # secret: <botocore text>" from inside its except block, so ansible's
      # Display walks it as a chained cause (live-captured 2.21.6 on
      # aws_secret's SSO credential failure, issue #2460); errors a plugin
      # raises directly (file's "Unable to access the file", first_found's
      # no-file message) have no chain to walk and stay inline on the
      # params stanza.
      if plugin_cause.nil? &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin '[^']+' failed): (Failed to retrieve secret: .+)\z/m))
        l3 = m[1] + "."
        plugin_cause = m[2]
      end

      # A lookup whose wrapped exception is shown as its own innermost
      # stanza (ini's rejected `type`): the params stanza keeps the
      # generic plugin sentence and the recorded option error follows
      # (issue #2748).
      if plugin_cause.nil? && ex.is_a?(LookupPluginCauseError)
        if m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin '[^']+' failed): /)
          record = ex.cause_record
          first_line = record.split('\n').first? || record
          suffix = ": #{first_line}"
          if msg.ends_with?(suffix)
            # Real's file lookup wraps the loader's decrypt failure with its
            # own "Unable to access the file '<t>'." message, so the middle
            # stanza keeps that sentence and the decrypt error chains under
            # it (live-verified vs 2.21.6).
            prefix = msg.rchop(suffix)
            l3 = prefix.ends_with?(".") ? prefix : "#{prefix}."
          else
            l3 = m[1] + "."
          end
          plugin_cause = record
        end
      end

      # The url lookup chains one level deeper than the aws_secret shape:
      # url.py raises `AnsibleError("Failed lookup url for <url>") from
      # URLError` (and the same around an HTTPError), so the params stanza
      # keeps the plugin's own sentence, URL included, and the urllib error
      # text is the Origin-less innermost stanza (live-verified vs 2.21.6,
      # issues #976/#2764).
      if plugin_cause.nil? &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin 'url' failed: .+?): (<urlopen error .*>|HTTP Error \d+: .+|\[Errno .+\])\z/m))
        l3 = m[1]
        plugin_cause = m[2]
      end

      # The undecryptable-vault case splits the same way, and its
      # innermost stanza gets its own Origin at the vault variable's
      # DEFINITION (originally live-captured on 2.19.11; see vault_value_failure_origin
      # for the exactly-one-match rule) - when that definition can't be
      # located unambiguously the three-level block keeps the full
      # message instead, never a mislabeled Origin.
      vault_cause = nil
      if (m = msg.match(/\AError while resolving value for '([^']+)': Error rendering template: (Attempt to use undecryptable variable: .+)\z/m)) &&
         (vault_origin = vault_value_failure_origin(task, m[1], host))
        l3 = "Error while resolving value for '#{m[1]}': Error rendering template."
        vault_cause = m[2] + "\n" +
                      origin_context_block(vault_origin.path, cached_file_lines(vault_origin.path), vault_origin.line, vault_origin.column)
      end

      # A bound method or a function (a bare `undef`) reaching variable
      # storage fails the way ansible's conversion does, and real chains it
      # one level deeper than the plain "Error rendering template: ..."
      # shapes: the params stanza shortens to "Error while resolving value
      # for 'K': Error rendering template." and the cause record is the
      # storage message under a position-less `Origin: <unknown>` plus the
      # object's repr (live-verified vs 2.21.6, issues #2806 and #2815).
      # A false else-less inline conditional is the same refusal WITHOUT a
      # repr: real's record is just the storage message and `<unknown>`
      # (issue #2916).
      storage_cause = nil
      if (m = msg.match(/\AError while resolving value for '([^']+)': Error rendering template: Type '([^']+)' is unsupported for variable storage\.\z/)) &&
         (repr = ex.storage_refusal_repr)
        l3 = "Error while resolving value for '#{m[1]}': Error rendering template."
        storage_cause = "Type '#{m[2]}' is unsupported for variable storage.\nOrigin: <unknown>"
        storage_cause += "\n\n#{repr}" unless repr.empty?
      end

      # A lookup('template') file that READ an undefined variable splits
      # the same way: real renders the file through its strict engine, so
      # the params stanza shortens to "Error while resolving value for
      # 'KEY'." and a fourth stanza carries the bare miss with the
      # template FILE as its Origin (live-verified vs 2.21.6, issue
      # 1512). An unknown test inside the looked-up file splits the same
      # way, except real Origins the fourth stanza at the file's failing
      # LINE with the caret excerpt (live-verified vs 2.21.6, issue
      # 3796) - the engine error's line rides the failure. Any other
      # lookup failure stays three stanzas.
      template_miss_cause = nil
      if (recursion_origin = ex.recursion_origin) &&
         (m = msg.match(/\A(Error while resolving value for '[^']+'): (.*)\z/m))
        l3 = m[1] + "."
        template_miss_cause = m[2] + "\n" + recursion_origin + "\n"
      elsif (template_path = ex.template_origin) &&
            (m = msg.match(/\A(Error while resolving value for '[^']+'): (.*)\z/m))
        l3 = m[1] + "."
        origin_block = if (origin_line = ex.template_origin_line) && origin_line > 0
                         ErrorBlock.line_origin_context(File.expand_path(template_path), origin_line)
                       else
                         ErrorBlock.origin_context(File.expand_path(template_path), 0, nil, show_content: false)
                       end
        template_miss_cause = m[2] + "\n" + origin_block + "\n"
      end

      {l3, plugin_cause, vault_cause, storage_cause, template_miss_cause}
    end

    # The [ERROR] chain ansible-core 2.19 prints for a failure under the
    # environment: keyword (issue #625): "Task failed." at the task, "Error
    # processing keyword 'environment'." with `Origin: <unknown>` and the
    # RAW layer list in python repr, then the failure at the value that
    # raised.
    private def environment_keyword_block(task : Task, ex : EnvironmentKeywordError, path : String, lines : Array(String)) : String?
      return nil unless task_line = task_origin_line(lines, task)
      return nil unless value_context = environment_value_context(task, ex, path)

      keyword_node = ErrorBlock.keyword_chain("environment", ex.conversion,
        "Origin: <unknown>\n\n#{ResultDisplay.shorten_event_repr(environment_layer_values(task))}", value_context)
      node = ErrorBlock::Node.new("Task failed.",
        source_context: ErrorBlock.origin_context(File.expand_path(path), task_line[0] + 1, task_line[1]))
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, keyword_node)
      "[ERROR]: " + ErrorBlock.format_event(node)
    end

    # The Origin of the environment value that raised. Layers are searched
    # where they can be written: the task, then each enclosing block and the
    # play, then (for an included or role file) the playbook.
    private def environment_value_context(task : Task, ex : EnvironmentKeywordError, path : String) : String?
      suffix = ex.failed_key.try { |key| "/#{Regex.escape(key)}" } || ""
      needle = /\A(?:\/\d+)?#{suffix}\z/
      scope = cached_yaml_source_map(path).path_at?(task.source_line, task.source_col)
      while scope
        if context = environment_leaf_context(path, "#{scope}/environment", needle, ex.failed_value)
          return context
        end
        scope = scope.rpartition('/')[0].presence
      end
      {path, @playbook_file}.each do |file|
        next unless file && File.file?(file)
        if context = environment_leaf_context(file, nil, needle, ex.failed_value)
          return context
        end
      end
      nil
    end

    private def environment_leaf_context(path : String, prefix : String?, needle : Regex, value : String) : String?
      map = cached_yaml_source_map(path)
      found = map.all_nodes.find do |(node, _)|
        rest = if prefix
                 node.starts_with?(prefix) ? node[prefix.size..] : nil
               elsif at = node.rindex("/environment")
                 node[(at + "/environment".size)..]
               end
        !!rest && needle.matches?(rest) && map.text_at?(node) == value
      end
      found.try { |(_, pos)| ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1]) }
    end

    # Batch-build (execute_batch_group / execute_looped_task_batched)
    # prepares every member UP FRONT, before the earlier members' results
    # display - printing the [ERROR] chain block during that preparation
    # put it ahead of the PREVIOUS task's changed: line (issue #14,
    # pylabs.nginx: the block surfaced under the previous task's header,
    # ahead of its own result line). Instead the rendered text rides the
    # failed result on this private marker - the same pattern as
    # _ansible_loop_error_emitted - and the display path
    # (finish_single_task / finish_looped_task) prints it just before the
    # fatal/failed line, under the failing task's own banner.
    def self.stash_finalization_error_block(result : JSON::Any, text : String) : Nil
      result.as_h?.try &.[]=("_ansible_finalization_error_block", JSON::Any.new(text))
    end

    # Seed text for a chained value-failure message: the named param's raw
    # string, with the free-form command's `_raw_params` -> `cmd` fallback.
    private def param_seed_text(task : Task, key : String, raw_params_fallback : Bool = false) : String?
      raw = if raw_params_fallback && key == "_raw_params"
              task.params["cmd"]? || task.params["_raw_params"]?
            else
              task.params[key]?
            end
      raw.is_a?(String) ? raw : nil
    end

    private def origin_context_for_file(origin : FileVarOrigin) : String
      origin_context_block(origin.path, cached_file_lines(origin.path), origin.line, origin.column)
    end

    # Renders a chained failure stanza (the inner detail plus its Origin
    # block at the defining value's file position).
    private def chain_origin_stanza(origin : FileVarOrigin?, detail : String) : String?
      return nil unless origin
      "#{detail}\n" + origin_context_for_file(origin)
    end

    private def value_failure_chain_stanza(task : Task, key : String, detail : String, *, host : Host? = nil, raw_params_fallback : Bool = false, first_leaf : Bool = false) : String?
      seed = param_seed_text(task, key, raw_params_fallback)
      origin = value_failure_var_origin(task, detail, reachable_from: seed, host: host, first_leaf: first_leaf)
      chain_origin_stanza(origin, detail)
    end

    # The fourth chain stanza real 2.19.11 appended when the arg's
    # undefined failure came from a VARIABLE'S OWN template value
    # bottoming out at a missing name (`badvar: "{{ undefined_deep }}"`
    # consumed by `msg: "{{ 'a' ~ badvar ~ 'b' }}"`, live-verified p12
    # probe): the bare innermost message with its own Origin at the
    # DEFINITION whose value failed to render. The stanza is only
    # emitted when exactly one host-independent var layer holds a plain
    # `{{ }}`-text value that both references the missing name and
    # strictly fails WITH that name's message - anything ambiguous (or a
    # direct, non-chained undefined) keeps the three-stanza block, never
    # a mislabeled Origin.
    private def chain_value_failure_stanza(task : Task, msg : String, host : Host, vars_context : Hash(String, JSON::Any)? = nil) : String?
      # An unresolvable filter/test NAME in the failing value's own variable
      # definition is a compile failure of that definition, which
      # ansible-core chains exactly like an undefined name: the innermost
      # stanza keeps the message and points its Origin at the definition's
      # value token (live-verified vs 2.21.6, `v: "{{ 'x' | nosuchfilter }}"`
      # read through a debug msg:).
      if (fm = msg.match(/\AError while resolving value for '([^']+)': (Syntax error in template: (?:No filter|No test) named '[^']+'\.)\z/))
        return value_failure_chain_stanza(task, fm[1], fm[2])
      end
      m = msg.match(/\A(Error while resolving value for '([^']+)': )'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
      unless m
        # Same fourth stanza for an empty-key `groups[...]` miss inside the
        # arg's variable (originally live-verified 2.19.11, issue #319): the bare
        # lazy-dict message with Origin at the variable's definition.
        lazy = msg.match(/\AError while resolving value for '([^']+)': ('#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object' has no attribute '')\z/)
        if lazy
          return value_failure_chain_stanza(task, lazy[1], lazy[2])
        end
        # Same fourth stanza for a var whose own template value bottoms
        # out at a missing dict ATTRIBUTE (issue #587: `temp_directory:
        # "{{ ansible_env.TEMP }}"` consumed by win_get_url's dest:) -
        # ansible puts the bare dict-miss message in the stanza with
        # Origin at the variable's definition, the value token's first
        # character (quote included).
        dict_attr = msg.match(/\AError while resolving value for '([^']+)': (object of type '(.+?)' has no attribute '(.*?)')\z/)
        if dict_attr
          # Real templates the var's container leaves in document order and
          # stops at the first failure, so when several leaves miss the same
          # way (issue #415: dotnet_deps's libcurl/libssl/libicu items all
          # miss a release key) the innermost Origin names the FIRST failing
          # leaf - the ambiguity rule would hide the stanza entirely.
          return value_failure_chain_stanza(task, dict_attr[1], dict_attr[2], host: host, first_leaf: true)
        end
        # Same fourth stanza for indexing an empty play/role/set_fact
        # LIST variable (originally live-verified 2.19.11, issue #582): ansible
        # wraps those in its lazy template list, so the bare innermost
        # message carries that type name, with Origin at the defining
        # value's first character - the same mechanism the nested
        # "'x' is undefined" stanza uses.
        lazy_list = msg.match(/\AError while resolving value for '([^']+)': (#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)} object has no element 0)\z/)
        return nil unless lazy_list
        # A free-form command's text lives under "cmd" (the module's own
        # key), not the "_raw_params" the message names - without that seed
        # the reachability filter never narrows, so sibling defaults that
        # index the same empty list look ambiguous and no Origin is shown
        # (originally live-verified 2.19.11, issue #582: a role's four path defaults).
        return value_failure_chain_stanza(task, lazy_list[1], lazy_list[2], raw_params_fallback: true)
      end
      # Real 2.19.11 only followed the vars actually reachable from the
      # failing arg (issue #36: other layers failing with the same
      # message but unreachable from this param don't suppress the
      # stanza) - pass the param's raw text as the reachability seed.
      # A `lookup('vars', EXPR)` arg names its target only at RUNTIME
      # (galaxyproject.galaxy's layout task, issue #505: the unrendered
      # key `"{{ item }}"` holds `lookup('vars', '__' ~ item)`, text that
      # never mentions `__galaxy_venv_dir`), so the text scan alone
      # reached no var layer and dropped the fourth stanza real prints.
      # Real evaluates the lookup expression against the task's own
      # (loop item included) vars, so the seed grows by every rendered
      # name - and HOST joins the origin scan, because the looked-up
      # layer is the include_vars one, whose per-key origins the
      # stanza's inner Origin points at.
      # Same free-form seed rule the lazy-list branch below applies: a
      # free-form command's text lives under "cmd" (the module's own key),
      # not the "_raw_params" the message names (issue #879,
      # adriano-di-giovanni.consul-tls) - without it the reachability
      # filter never narrows and a sibling default failing with the same
      # message looks ambiguous, hiding the stanza real prints.
      seed = param_seed_text(task, m[2], true)
      seed_text = seed ? seed + lookup_vars_seed_suffix(seed, vars_context) : nil
      origin = undef_chain_var_origin(task, m[3], reachable_from: seed_text, host: host)
      chain_origin_stanza(origin, "'#{m[3]}' is undefined")
    end
  end
end
