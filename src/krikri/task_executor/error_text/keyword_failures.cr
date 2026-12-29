require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # ansible-core 2.19's task-arg undefined-variable failure
    # (live-captured from 2.19.11, replacing the 2.14-era "The task
    # includes an option with an undefined variable ..." wording): the
    # fatal msg is
    #
    #   "Task failed: Finalization of task args for '<module>' failed:
    #    Error while resolving value for '<key>': '<var>' is undefined"
    #
    # and BEFORE the fatal line Ansible prints an `[ERROR]:` chain block
    # (see emit_finalization_error_block). Non-undefined errors (lookup
    # failures etc.) and already-wrapped environment:/name: keyword
    # errors keep their own real-verified wording.
    private def finalize_args_failure_message(ex : Exception, task : Task) : String
      msg = ex.message || "Failed to resolve task arguments"
      return msg unless ex.is_a?(UndefinedVariableError)
      return msg if msg.starts_with?(KeywordMessage.middle_prefix) || msg.starts_with?("Task failed:")
      msg = msg.sub("Error while resolving value for 'cmd':", "Error while resolving value for '_raw_params':") if free_form_raw_command?(task)
      # include_vars's other args live under 'file' in krikri, but the
      # free-form path Ansible reports as '_raw_params' (issue #230).
      msg = msg.sub("Error while resolving value for 'file':", "Error while resolving value for '_raw_params':") if free_form_include_vars?(task)
      # The mixed-key sort crash's own wrapper already IS the middle
      # "Finalization ... failed: <detail>" wording (issue #3627).
      if ex.is_a?(TaskArgsKeySortError)
        return "Task failed: Finalization of task args for '#{finalization_module_name(task)}' failed: #{msg}"
      end

      "Task failed: Finalization of task args for '#{finalization_module_name(task)}' failed: #{msg}"
    end

    # The failed result for a task-arg finalization failure: `debug` (which
    # templates its own msg inside the action plugin) fails with no `changed`
    # key; every other module - action-only ones like fail/assert/set_fact
    # included - carries changed: false. Originally live-verified vs 2.19.11 for
    # set_fact/assert/add_host/group_by/include_vars/pause/stat/ping/debug.
    private def finalization_failure_json(ex : Exception, task : Task) : JSON::Any
      h = Hash(String, JSON::Any).new
      # Ansible raises the finalization error before the module ever runs,
      # outside the until:/retries: attempt loop - so the failure is never
      # retried, never evaluated against until:, and its fatal carries no
      # attempts key (issue #587 ground truth). The marker lets the retry
      # loop escape the same way _ansible_action_level does.
      h["_ansible_finalization_failure"] = JSON::Any.new(true)
      unless debug_task?(task)
        h["changed"] = JSON::Any.new(false)
      else
        # Ansible's debug fatal DUMP carries msg alone, but the REGISTERED
        # result does carry changed: false (originally live-verified vs 2.19.11:
        # `debug: msg: "{{ undefined }}" | ignore_errors | register` ->
        # {"failed": true, "exception": ..., "msg": ..., "changed":
        # false}) - so the key is dropped for the dump and backfilled at
        # register time instead.
        h["_ansible_register_changed"] = JSON::Any.new(false)
        # A looped debug item is a task-level failure: ansible prints the
        # per-item line msg-only (no loop bindings) and closes the loop with
        # the aggregate `fatal: ... "One or more items failed"`; the marker
        # routes it through the same display path as a when:-failed item.
        h["_ansible_task_error_msg_only"] = JSON::Any.new(true)
      end
      h["failed"] = JSON::Any.new(true)
      h["msg"] = JSON::Any.new(finalize_args_failure_message(ex, task))
      Krikri.mark_failed_key_order(JSON::Any.new(h), FAILED_KEY_ORDER_EXCEPTION_FIRST)
    end

    # The failed result for a KEYWORD conversion failure (a templated
    # `become:` that rendered to a non-boolean - issue #143):
    # finalization_failure_json's shape plus the marker the display path
    # needs to render Ansible's three-link [ERROR] chain ("Task failed."
    # / "Error processing keyword 'become'." / the conversion message,
    # the last two Origin'd at the become: value and (when the rendered
    # value's lineage reaches a file definition - see
    # bool_keyword_lineage_origin) the value's defining site).
    # Without the marker the generic display path misroutes the brief
    # through debug:'s action-level "Action failed." shape - a segment
    # real never prints for a keyword failure, which is not an
    # action-plugin failure.
    private def become_conversion_failure_json(ex : KeywordBooleanError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
        "keyword"           => JSON::Any.new(ex.keyword),
        "conversion"        => JSON::Any.new("The value '#{ex.rendered}' could not be converted to 'bool'."),
        "origin"            => JSON::Any.new(keyword_value_origin(task, ex.keyword)),
        "conversion_origin" => JSON::Any.new(bool_keyword_lineage_origin(task, ex.keyword, ex.rendered)),
      } of String => JSON::Any)
      result
    end

    # A connection/become plugin setting real refuses while loading the
    # plugin (issue #2877): the fatal msg is the collapsed brief, and the
    # marker carries the pieces of real's own event chain, which differ
    # between the two settings (one folds into a single segment, the other
    # keeps the choices help_text under a caused-by link).
    private def connection_plugin_option_failure_json(ex : ConnectionPluginOptionError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      result.as_h["_ansible_connection_plugin_option"] = JSON::Any.new({
        "detail" => JSON::Any.new(ex.detail),
        "help"   => JSON::Any.new(ex.help_text),
      } of String => JSON::Any)
      result
    end

    # Routes a task-keyword rescue to the right failure shape: a boolean
    # conversion failure carries the chain marker, everything else keeps
    # the plain finalization shape.
    # Callers holding only the common superclass narrow at runtime here;
    # the typed overload below carries the real dispatch. (Overloads
    # dispatch on the STATIC type, so this shim is what keeps a
    # KeywordBooleanError held as an UndefinedVariableError routing to
    # its conversion shape instead of the plain finalization shape.)
    private def keyword_failure_json(ex : UndefinedVariableError, task : Task) : JSON::Any
      if ex.is_a?(TaskKeywordError) || ex.is_a?(ConnectionPluginOptionError)
        return keyword_failure_json(ex, task)
      end
      finalization_failure_json(ex, task)
    end

    private def keyword_failure_json(ex : TaskKeywordError | ConnectionPluginOptionError, task : Task) : JSON::Any
      # no_log has its own display contract (a warning, then a masked
      # result), so its literal conversion failure is built there.
      return no_log_keyword_failure_json(task, ex) if ex.is_a?(NoLogKeywordError)
      return become_conversion_failure_json(ex, task) if ex.is_a?(KeywordBooleanError)
      return connection_plugin_option_failure_json(ex, task) if ex.is_a?(ConnectionPluginOptionError)
      return tags_keyword_failure_json(ex, task) if ex.is_a?(TagsKeywordError)
      # Every keyword-templating failure shares become:'s chain shapes
      # (issue #694): a direct undefined reference collapses to real's
      # two-link chain (conversion_origin nil, the display path folds the
      # bare message into the middle link), a keyword whose rendered value
      # int() refuses keeps the three-link conversion chain, and an
      # undefined that resolves to a variable whose OWN value fails points
      # the innermost link at that definition - all three via the same
      # become_user machinery. ONE branch for every keyword: the caller
      # raises a TaskKeywordError instead of spelling the message out, so
      # a new keyword (ignore_errors, #2471) cannot invent its own chain.
      #
      # A connection keyword is the exception that proves it: real
      # PlayContext-post-validates it and prints a two-link chain whose
      # middle link is Origin'd at the VARIABLE's defining site (issue
      # 1419), so its conversion_origin stays nil.
      if ex.is_a?(TaskKeywordError)
        result = finalization_failure_json(ex, task)
        origin = if ex.is_a?(ConnectionKeywordError)
                   ex.origin
                 else
                   ex.keyword_origin || keyword_value_origin(task, ex.keyword)
                 end
        conversion_origin = if ex.is_a?(ConnectionKeywordError)
                              nil
                            elsif ex.is_a?(KeywordChoicesError)
                              # _post_validate_debugger raises its refusal with
                              # obj=self.get_ds(), so this one innermost link points at the
                              # task's own mapping rather than the keyword value.
                              ResultDisplay.error_origin_context(task)
                            else
                              undef_chain_origin_block(task, ex.conversion, reachable_from: keyword_value_text(task, ex.keyword))
                            end
        result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
          "keyword"           => JSON::Any.new(ex.keyword),
          "conversion"        => JSON::Any.new(ex.conversion),
          "origin"            => JSON::Any.new(origin),
          "conversion_origin" => JSON::Any.new(conversion_origin),
          "plugin_failure"    => JSON::Any.new(ex.plugin_failure?),
        } of String => JSON::Any)
        return result
      end
      finalization_failure_json(ex, task)
    end

    # tags: list items real post-validates through FieldAttribute.listof:
    # the middle link is Origin-less with the effective tag list's Python
    # repr, and the innermost link sits on the offending item's YAML token
    # (issue #3625).
    private def tags_keyword_failure_json(ex : TagsKeywordError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
        "keyword"           => JSON::Any.new("tags"),
        "conversion"        => JSON::Any.new(ex.conversion),
        "origin"            => JSON::Any.new("Origin: <unknown>\n\n#{ResultDisplay.shorten_event_text(ex.tags_repr)}"),
        "conversion_origin" => JSON::Any.new(ex.item_origin),
        "plugin_failure"    => JSON::Any.new(false),
      } of String => JSON::Any)
      result
    end

    # A task keyword's VALUE's own column (the first non-space character
    # after the key's colon), scanned forward from the task's own line -
    # Ansible's keyword-failure chain points both of its lower links
    # there, not at the key (same convention timeout_keyword_value_origin
    # applies to timeout:).
    private def keyword_value_origin(task : Task, keyword : String) : String?
      # A value the task INHERITED from an import_tasks: line (become:/
      # become_user:/become_flags:) is not written in the task's own file
      # at all - real labels its chain at the importing file's value
      # token, which the parser recorded when it inlined the task (issue
      # 1213). `port:` rides the same shape for a play/block value (and
      # records its own token even when the task wrote it, so a sibling
      # `port:` line further down the file can never be mistaken for it).
      if keyword == "port" && (origin = task.port_kw.origin)
        path, line, column = origin
        return ErrorBlock.origin_context(path, line, column)
      end
      # timeout: records its token the same way, so a play- or block-level
      # value's chain is labeled at the site that wrote it even when that
      # line sits BEFORE the task (a play-level keyword) - the forward scan
      # below would never reach it (issue #2922).
      if keyword == "timeout" && (origin = task.timeout_kw.origin)
        path, line, column = origin
        return ErrorBlock.origin_context(path, line, column)
      end
      if inherited = task.inherited_invalid[keyword]?.try(&.origin) || task.inherited_keyword_origins.try(&.[keyword]?)
        path, line, column = inherited
        return ErrorBlock.origin_context(path, line, column)
      end
      return nil unless span = keyword_value_span(task, keyword)
      ErrorBlock.origin_context(span[0], span[1], span[2])
    end

    # Runs *block* with the fiber's templated-param site pinned to a task
    # keyword's value token. Ansible templates every templated keyword
    # (`no_log:`, `ignore_errors:`, `become:`, `remote_user:`, ...) as its
    # own YAML scalar operation, so a top-level fact read inside it
    # deprecates at that keyword's value token; keeping the registration in
    # this one wrapper is what stops a keyword render (no_log's, issue
    # 3090) from dropping the INJECT_FACTS_AS_VARS Origin when it was not
    # routed through the site helper.
    private def with_keyword_template_site(task : Task, keyword : String, text : String,
                                           origin_override : {String, Int32, Int32}? = nil, & : -> T) : T forall T
      origin = if override = origin_override
                 path, line, column = override
                 ErrorBlock.origin_context(path, line, column)
               else
                 keyword_value_origin(task, keyword)
               end
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, keyword, text, origin: origin)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # The stripped source text at a 1-based file line/column, or nil when
    # the file or line can't be read.
    private def source_text_at(path : String, line : Int32, column : Int32) : String?
      return nil unless File.file?(path)
      return nil unless row = cached_file_lines(path)[line - 1]?
      row[(column - 1)..].strip
    end

    # The keyword VALUE's raw source text (the template literal `become_user:
    # "{{ backup_user }}"` carries, not the variable it resolves through).
    # ansible's failure chain only gains the definition link when one of the
    # keyword's own templates reaches that definition, so the chain scan
    # needs the literal the keyword was written with: a role var like
    # gantsign.backup's `backup_group: '{{ backup_user }}'` fails with the
    # same "'backup_user' is undefined" message but is unreachable from
    # `become_user: '{{ backup_user }}'`, and real prints the two-link
    # collapsed form there (issue #2388, live-verified vs 2.21.6).
    private def keyword_value_text(task : Task, keyword : String) : String?
      origin = keyword == "port" ? task.port_kw.origin : nil
      origin ||= task.inherited_keyword_origins.try(&.[keyword]?)
      if origin
        return source_text_at(origin[0], origin[1], origin[2])
      end
      keyword_value_span(task, keyword).try(&.[3])
    end

    # The keyword VALUE's source span in the file the task was written in:
    # {path, 1-based line, 1-based column, raw value text}. See
    # keyword_value_origin for the block-form and import_tasks: rules.
    private def keyword_value_span(task : Task, keyword : String) : {String, Int32, Int32, String}?
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      if inline = mid_line_keyword(task, keyword)
        map, value_path = inline
        line, column = map.at?(value_path) || return nil
        text = map.text_at?(value_path) || lines[line - 1][(column - 1)..]
        return {path, line, column, text}
      end
      start_idx = task.source_line - 1
      key_needle = /\A[ \t]*#{Regex.escape(keyword)}[ \t]*:/
      (start_idx...lines.size).each do |idx|
        line = lines[idx]
        break if idx > start_idx && next_task_marker?(lines, start_idx, line)
        # Whitespace before the colon is YAML-legal (`become_user : x`)
        # and ansible still origins at its value token, so the key match
        # tolerates spaces/tabs before the colon (the value column then
        # lands past the colon, not past the key).
        key_match = line.match(key_needle)
        next unless key_match
        key_indent = line.size - line.lstrip.size
        col = key_match.end(0)
        while col < line.size && line[col] == ' '
          col += 1
        end
        if col >= line.size
          # Block-form keyword (`become_user:` alone on its line, the
          # quoted value on the next): Ansible's origin is the VALUE
          # node's own line/column (originally live-verified vs 2.19.11 on issue
          # 420's ansible-role.nodejs `become_user:` shape), not the
          # key line. A next line that is not indented deeper than the
          # key's own column is the following sibling key, not this
          # keyword's value - no origin to report.
          nxt = idx + 1
          while nxt < lines.size && lines[nxt].strip.empty?
            nxt += 1
          end
          next unless nxt < lines.size
          ncol = 0
          while ncol < lines[nxt].size && lines[nxt][ncol] == ' '
            ncol += 1
          end
          return {path, nxt + 1, ncol + 1, lines[nxt][ncol..].strip} if ncol > key_indent
          return nil
        end
        return {path, idx + 1, col + 1, line[col..].strip}
      end
      nil
    end

    # The conversion link's origin for a BOOL keyword whose template is a
    # bare variable reference: ansible-core 2.19 follows the rendered
    # value's data lineage, so "The value 'vagrant' could not be
    # converted to 'bool'." is Origin'd at where that variable was
    # DEFINED, not at the keyword's own value token (issue #881,
    # danbohea.platformsh-setup: `become: "{{ platformsh_user }}"` behind
    # the role default `platformsh_user: vagrant` - real 2.19.11 printed
    # defaults/main.yml:31:18, we printed the become value's own
    # tasks/main.yml:8:11). The lineage follows a stored value that is
    # itself a single-variable template to its innermost source
    # (originally live-verified vs 2.19.11: `user_ref: "{{ user_name }}"` behind
    # `become: "{{ user_ref }}"` labels user_name's own line), while a
    # value the expression DERIVED (`{{ user_name | upper }}`) has no
    # lineage and stays at the keyword token (also live-verified). The
    # host-free layer scan uses merge_author_var_layers' real tier order
    # (same precedence var_origin_for resolves for file-origin layers);
    # host-keyed
    # layers (inventory vars, vars_files, registered results, facts,
    # set_fact) have no host here and are simply absent - a name they
    # alone supply then returns nil. A name the scan can't place, or
    # whose winning raw value is not exactly the rendered string, also
    # returns nil and the keyword value's own origin stays in charge
    # rather than guessing.
    private def bool_keyword_lineage_origin(task : Task, keyword : String, rendered : String) : String?
      expr = {"become"     => task.become_kw.expr,
              "diff"       => task.diff_mode_kw.expr,
              "check_mode" => task.check_mode_kw.expr}[keyword]?
      return nil unless expr
      first = expr.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\s*\z/)
      return nil unless first

      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      # Real tiers (2.21.6): play vars outrank every role default, and
      # this role's vars outrank play-wide role vars (#3294).
      merge_author_var_layers(task, merged, origins)

      name = first[1]
      KEYWORD_LINEAGE_MAX_DEPTH.times do
        origin = origins[name]?
        return nil unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        value = merged[name]?.try(&.raw)
        return nil unless value.is_a?(String)
        if inner = value.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\s*\z/)
          name = inner[1]
          next
        end
        return value == rendered ? ErrorBlock.origin_context(origin.path, origin.line, origin.column) : nil
      end
      nil
    end
  end
end
