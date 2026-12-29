require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # Split ansible-core 2.21's clause label ("A 'when' expression failed: ")
    # off a conditional failure's detail text. The wording-class matchers
    # below key on the bare detail and re-attach the label when printing, so
    # they all strip it through this one helper: the label set (when:/until:)
    # and its wording live in ConditionalEvaluator.conditional_clause_label.
    private def split_conditional_clause_label(text : String) : {String, String}
      [WHEN_EXPRESSION_FAILED_PREFIX, UNTIL_EXPRESSION_FAILED_PREFIX].each do |prefix|
        return {prefix, text[prefix.size..]} if text.starts_with?(prefix)
      end
      {"", text}
    end

    # Whether a WhenEvaluationError message is a conditional-EVALUATION
    # failure (the shape ansible-core decorates with the two-level [ERROR]
    # chain block and the "Task failed: "-prefixed {"msg": ...} fatal JSON).
    # Var-render failures ("Failed to render task vars") keep their
    # pre-existing display shape.
    private def conditional_evaluation_failure?(msg : String) : Bool
      conditional_evaluation_failure_inner?(conditional_failure_inner(msg))
    end

    # The bare detail of a conditional-failure message: the "Task failed: "
    # wrapper and the clause label are stripped here once for callers that
    # only have the raw message; callers that already split the label use
    # the inner-test helpers directly below.
    private def conditional_failure_inner(msg : String) : String
      inner = strip_task_failed_prefix(msg)
      split_conditional_clause_label(inner)[1]
    end

    private def conditional_evaluation_failure_inner?(inner : String) : Bool
      CONDITIONAL_EVALUATION_FAILURE_PREFIXES.any? { |prefix| inner.starts_with?(prefix) } ||
        TemplateSyntaxErrorText.prefixed?(inner)
    end

    # Real prints the ALLOW_BROKEN_CONDITIONALS hint after a conditional
    # failure's block for every wording class EXCEPT the compile/runtime
    # ones that end the block at the Origin (live-verified vs 2.19.11).
    # The suppressed set is DERIVED from the evaluation-failure prefixes
    # (CONDITIONAL_HINT_SUPPRESSED_PREFIXES), so a new wording
    # class joins both lists by construction. *inner* is the bare detail
    # the callers already stripped the wrapper/label from.
    private def conditional_hint_suppressed?(inner : String) : Bool
      CONDITIONAL_HINT_SUPPRESSED_PREFIXES.any? { |prefix| inner.starts_with?(prefix) } ||
        TemplateSyntaxErrorText.prefixed?(inner)
    end

    # A source position in a playbook file: the path, its lines (already
    # read, for the block renderers), the 0-based line index and the
    # 1-based column.
    alias SourcePosition = NamedTuple(path: String, lines: Array(String), idx: Int32, col: Int32)

    # A failing conditional clause: the clause's own TEXT plus where its
    # value token sits (see conditional_cause_position).
    alias ConditionalCausePosition = NamedTuple(raw: String, path: String, lines: Array(String), idx: Int32, col: Int32)

    # The position real labels a task's own failures with: its `- name:`
    # key (Ansible's Origin points at the key, e.g. column 7 for
    # `    - name:`), or - for a nameless task - the module key line, the
    # same fallback emit_finalization_error_block uses. nil when the task
    # has no usable source file.
    private def task_origin_position(task : Task) : SourcePosition?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      {path: path, lines: lines, idx: origin_line[0], col: origin_line[1]}
    end

    # The clause real pins a failing conditional's Origin at: the clause
    # TEXT to match (a when: LIST fails strict per CLAUSE, and real labels
    # that failing clause's ITEM line - the " and "-joined when_condition
    # string matches no item in the folded-list scan, so the whole block
    # used to be dropped; issue #330, constrict0r.desktop) plus the file
    # line its VALUE token sits on. nil when there is no source position
    # for it (a role/include-sourced task whose clause lives elsewhere).
    private def conditional_cause_position(task : Task, clause_key : String, clause_raw : String?, task_pos : SourcePosition) : ConditionalCausePosition?
      # Same failing-clause labeling decorate_conditional_value_origin
      # already uses (#325); the until: caller's clause_raw and every other
      # shape stay as they were.
      raw = if clause_raw
              clause_raw
            elsif clause_key == "when" && task.when_condition_list &&
                  (failing = @last_failed_when_clause)
              failing
            else
              task.when_condition.to_s
            end
      # A merged import_tasks: when:'s failing clause can be one of the
      # IMPORT line's own items - ansible evaluates the import's clauses
      # first (they prefix the merged list), so its Origin belongs at that
      # clause's recorded position in the IMPORTING file (issue #328,
      # daixijun.mysql). The own-file locate below MUST be skipped then:
      # the inlined child commonly carries an identically-worded own when:,
      # whose line the scan would find and pin the Origin at the child's
      # file instead - a different file from real's output. The remembered
      # failing clause is the strict list item evaluate_when_items raised
      # on (import-inlined tasks always evaluate per-clause); a lookup miss
      # means the failing clause is the child's own, and the branches below
      # behave as before.
      imported_clause_origin = nil
      if clause_key == "when" && (clause = @last_failed_when_clause) &&
         (imported_map = task.imported_when_origins)
        imported_clause_origin = imported_map[clause]?
      end
      if imported_clause_origin && File.file?(imported_clause_origin[0])
        # The stored position is already 1-based (like
        # inherited_when_origin's); renderers re-add the 1 by using
        # idx + 1.
        {raw: raw, path: imported_clause_origin[0], lines: cached_file_lines(imported_clause_origin[0]),
         idx: imported_clause_origin[1] - 1, col: imported_clause_origin[2]}
      elsif (inherited_clause = block_inherited_clause_origin(task, clause_key, raw)) &&
            File.file?(inherited_clause[0])
        # An enclosing block:'s clause must win over the own-file scan: the
        # child's own when: line is the only one that scan can reach, and
        # real pins the failure at the block's token (see
        # block_inherited_clause_origin).
        {raw: raw, path: inherited_clause[0], lines: cached_file_lines(inherited_clause[0]),
         idx: inherited_clause[1] - 1, col: inherited_clause[2]}
      elsif (role_clause = role_when_origin_for(task, raw)) && File.file?(role_clause[0])
        # A roles:/meta/main.yml entry's `when:` (a dependency's own, or a
        # play's roles: entry) is merged onto every task the role expands to,
        # so the clause that failed is written THERE and the task's own file
        # holds no such text: real labels the failure at the declaring entry,
        # while the own-file scan below pins the task's unrelated own when:
        # instead (issue #2399: azavea.scala's dependency clause
        # `| version_compare(...)` reported at azavea.java's openjdk.yml
        # when: token). Same recorded position evaluate_when pushes as the
        # rendering site, so the chain agrees with the reads.
        {raw: raw, path: role_clause[0], lines: cached_file_lines(role_clause[0]),
         idx: role_clause[1] - 1, col: role_clause[2]}
      else
        key_line = locate_conditional_origin(task, task_pos[:lines], task_pos[:idx], clause_key, raw)
        # A statically-imported task's failing `when:` lives on the
        # IMPORTING file's import_tasks: line, not in the task's own file
        # (the parser ANDed it in), so the own-file scan finds nothing -
        # real still prints the block, with the Origin pinned at the import
        # line's when: VALUE token in the importing file (issue #252,
        # Jooho.okd_prerequisites: okd-host.yml's first task reports
        # tasks/main.yml's `when: node_type == 'okd-host'`).
        if key_line
          idx, col = key_line
          {raw: raw, path: task_pos[:path], lines: task_pos[:lines], idx: idx, col: col}
        elsif (inherited = task.inherited_when_origin) &&
              (cause_path = inherited[0]) && File.file?(cause_path)
          # The stored source-map position is already 1-based (unlike
          # locate_conditional_origin's 0-based line index).
          {raw: raw, path: cause_path, lines: cached_file_lines(cause_path), idx: inherited[1] - 1, col: inherited[2]}
        end
      end
    end

    # {path, lines, line index, column} of the `name: !unsafe` scalar a
    # whole-template clause reads by name, through filters, an inline if or
    # a variable that only forwards it. An operator builds a new string, which
    # keeps no origin.
    private def unsafe_declaration(path : String?, clause : String) : Tuple(String, Array(String), Int32, Int32)?
      return unless path && File.file?(path)
      lines = cached_file_lines(path)
      declarations = {} of String => {Int32, Int32, String}
      declaration_pattern = /\A(\s*([A-Za-z_]\w*):\s*)(\S.*?)\s*\z/
      lines.each_with_index do |line, idx|
        next unless match = line.match(declaration_pattern)
        name = match[2]
        next if declarations.has_key?(name)
        declarations[name] = {idx, match[1].size + 1, match[3]}
      end
      text = clause.strip
      clause_pattern = /\A\{\{\s*([A-Za-z_]\w*)\s*(?:(?:\||if\s)[^+~]*)?\}\}\z/
      UNSAFE_DECLARATION_MAX_DEPTH.times do
        match = text.match(clause_pattern)
        return unless match
        name = match[1]
        declaration = declarations[name]?
        return unless declaration
        index, column, value = declaration
        return {path, lines, index, column} if value.starts_with?("!unsafe")
        # Only a scalar wrapped in ONE matching quote pair loses its quotes;
        # stripping unconditionally eats the trailing quote of an expression
        # like `x == "y"` (the same one-pair invariant the conditional-origin
        # helpers keep).
        text = if value.size >= 2 && (value[0] == '"' || value[0] == '\'') && value[-1] == value[0]
                 value[1..-2]
               else
                 value
               end
      end
    end

    # The two-level [ERROR] chain Ansible prints on stdout BEFORE the fatal
    # line for a failing `when:` (live-verified vs 2.21.6):
    #
    #   [ERROR]: Task failed: A 'when' expression failed: <inner error>
    #
    #   Task failed.
    #   Origin: f.yml:4:7            <- the task's `name` key
    #
    #   <<< caused by >>>
    #
    #   A 'when' expression failed: <inner error>
    #   Origin: f.yml:7:13           <- the `when:` value token
    #
    # The "A 'when' expression failed: " clause label prefixes both the
    # [ERROR] line and the caused-by stanza from 2.21 on; 2.19.11 printed
    # the bare inner error in both places (see split_conditional_clause_label).

    # A non-boolean conditional result adds one help-text line after the
    # block (Ansible's ALLOW_BROKEN_CONDITIONALS hint). Best-effort origin:
    # the parser records only the task's stamped start line/column, not
    # every keyword token, so the `- name:` line and caused-by clause are
    # located by scanning the task's own source file (falling back to the
    # stamped position); when either origin can't be located
    # (role/include-sourced task, folded when: list), no block is printed.
    # clause_key/clause_raw name the conditional clause the chain's
    # caused-by Origin pins: the when: shape by default, and the until:
    # unknown-filter failure (issue #318) passes its own key/raw so the
    # Origin lands on the until: value token, the position real reports
    # for it there too.
    private def emit_when_error_chain(task : Task, msg : String, host : Host? = nil, clause_key : String = "when", clause_raw : String? = nil, loop_item : JSON::Any? = nil, loop_index : Int32? = nil, cause_text : String? = nil) : Nil
      msg = decorate_conditional_value_origin(task, msg, host, clause_key: clause_key, clause_raw: clause_raw, loop_item: loop_item, loop_index: loop_index)
      inner = strip_task_failed_prefix(msg)
      # 2.21's clause label ("A 'when' expression failed: " / "An 'until'
      # expression failed: ") prefixes every stanza of the block, but the
      # wording-class pattern matches below key on the bare detail - so
      # split the label off here and re-attach it when printing.
      clause_label, inner = split_conditional_clause_label(inner)
      return unless conditional_evaluation_failure_inner?(inner)
      return unless (task_pos = task_origin_position(task))
      path = task_pos[:path]
      lines = task_pos[:lines]
      name_idx = task_pos[:idx]
      name_col = task_pos[:col]

      return unless (cause = conditional_cause_position(task, clause_key, clause_raw, task_pos))
      raw = cause[:raw]
      cause_path = cause[:path]
      cause_lines = cause[:lines]
      key_idx = cause[:idx]
      key_col = cause[:col]

      # A failed variable RENDER pins this record at the failing value's own
      # declaration instead of the when: token: real reports the template
      # that died (`yapkg_names:` in vars/main.yml, issue #1822,
      # live-verified vs 2.21.6). The scan's exactly-one-match rule keeps the
      # clause token in charge whenever no single value explains the message.
      if inner.starts_with?("Error rendering template: ") &&
         (origin = value_failure_var_origin(task, inner["Error rendering template: ".size..],
           reachable_from: raw, host: host)).is_a?(FileVarOrigin) &&
         File.file?(origin.path)
        cause_path = origin.path
        cause_lines = cached_file_lines(origin.path)
        key_idx = origin.line - 1
        key_col = origin.column
      end

      # A refused string that came out of a `!unsafe` variable still carries
      # that value's own tag, so both records point at its declaration.
      if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE &&
         (declared = unsafe_declaration(task.source_file, raw))
        cause_path = declared[0]
        cause_lines = declared[1]
        key_idx = declared[2]
        key_col = declared[3]
      end

      # The THIRD chain record real 2.19.11 added when the conditional's
      # missing reference was reached through a failing VAR VALUE (a
      # lazily-stored list's item, issue #218: `docker_users: ["{{
      # sudoer }}"]` under `when: docker_users`): the middle link shortens
      # to the bare "Error while evaluating conditional." and the bare
      # missing-name cause follows with its own Origin at the failing
      # value's defining site. A direct undefined reference in the when:
      # text itself has no failing value to point at - the two-record
      # block stays as it is.
      mid, cause_stanza = when_error_cause_stanza(task, host, inner, clause_label, cause_path, cause_lines, key_idx, key_col, raw, cause_text)

      text = String.build do |io|
        io << "[ERROR]: Task failed: " << clause_label << inner << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << (mid || (clause_label + inner)) << "\n"
        io << origin_context_block(cause_path, cause_lines, key_idx + 1, key_col)
        if cause_stanza
          io << "\n<<< caused by >>>\n\n"
          io << cause_stanza
          io << "\n"
        else
          io << "\n"
        end
        # Real prints the ALLOW_BROKEN_CONDITIONALS hint after the chain
        # for every conditional failure EXCEPT the compile/runtime
        # wording classes that don't get it (live-verified vs 2.19.11, with
        # undefined-reference and non-bool "Conditional result" re-confirmed
        # on 2.21.6: an undefined reference, a "Syntax error in expression:"
        # filter/test-name failure, and a filter/test plugin's runtime
        # failure (issue #247) all end the block at the Origin; the
        # non-bool "Conditional result" failure carries the hint).
        if inner.starts_with?(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
          io << ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP << "\n"
          io << "\n"
        elsif !conditional_hint_suppressed?(inner)
          io << "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.\n"
          io << "\n"
        end
      end
      # Ansible's Display dedups by full formatted message; the Origin's
      # file:line makes the text task-unique, so a looped task's failing
      # items display the chain once.
      text = ErrorBlock.collapse_positionless(text)
      return unless @@when_error_chain_seen.add?(text)
      puts text
    end

    # emit_when_error_chain's cause-stanza branch: branch order is behavior
    # (plugin cause_text, lookup-load failure, non-boolean/empty/type/trust
    # shortening, undefined-through-var-value record, then the two
    # dict-subscript miss shapes). Returns {mid, cause_stanza}.
    private def when_error_cause_stanza(task : Task, host : Host?, inner : String, clause_label : String, cause_path : String, cause_lines : Array(String), key_idx : Int32, key_col : Int32, raw : String, cause_text : String?) : {String?, String?}
      mid : String? = nil
      cause_stanza : String? = nil
      if cause_text
        # A filter/test PLUGIN's failure whose own error summary carries a
        # cause: 2.21 renders the plugin wrapper as the middle link and the
        # cause as its own record (live-verified vs 2.21.6 - the version
        # test's "Version comparison failed: ..."). Reverse keeps the
        # shortened detail on that middle link; the chained alphabet
        # shortens to bare "failed." (split_chain owns both shapes).
        wrapper, split_cause = PluginFailure.split_chain(inner)
        wrapper = inner.sub(/ failed: .*\z/m, " failed.") if split_cause.nil?
        mid = "#{clause_label}#{wrapper}"
        # The cause record carries no Origin of its own (live-verified vs
        # 2.21.6: the block ends at the cause text, then a blank line).
        cause_stanza = cause_text + "\n"
      elsif load_failure = LookupLoadFailure.split(clause_label + inner)
        mid = load_failure[0]
        cause_stanza = load_failure[1] + "\n"
      elsif !clause_label.empty? &&
            (inner.starts_with?("Conditional result (") ||
            inner.starts_with?(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE) ||
            inner.starts_with?(ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE) ||
            inner.starts_with?(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE))
        # ansible-core 2.21 shortens the middle link of a NON-BOOLEAN
        # conditional failure to its bare clause label and adds the detail
        # as a third record pinned at the same clause token (live-verified
        # vs 2.21.6 for when:, until: and changed_when:/failed_when: alike;
        # 2.19 printed the detail in the middle link and no third record).
        # The empty-clause wording (`when: ''`) gets the same shape, with
        # the empty message as the third record (issue #2171), and so does
        # the by-TYPE refusal (`when: 0`, issue #2900):
        #
        #   <<< caused by >>>
        #   A 'when' expression failed.
        #   Origin: <clause value>
        #   <<< caused by >>>
        #   Conditional result (...) ... Conditionals must have a boolean result.
        #   Origin: <clause value>
        mid = "#{clause_label.rstrip(": ")}."
        cause_stanza = inner + "\n" + origin_context_block(cause_path, cause_lines, key_idx + 1, key_col)
      elsif (missing = ConditionalUndefinedCause.missing_name(inner, raw)) &&
            # Real 2.19 only adds the third record when the missing name was
            # reached THROUGH a var value; when the name appears as a whole
            # identifier directly in the when: text (nodejs_version_short's
            # `when: - nodejs_version == _nodejs_version_short`), ansible
            # fails on that direct reference and keeps the two-record block
            # (missing_name's own gate).
            (origin = conditional_undefined_cause_origin(task, missing, raw))
        # 2.21's clause label rides EVERY stanza of the block, the shortened
        # middle link included (ansible-core 2.21.6 prints "A 'when'
        # expression failed: Error while evaluating conditional." before the
        # bare cause; live-verified, issue #2350).
        mid = "#{clause_label}#{ConditionalUndefinedCause::BARE_MIDDLE}"
        cause_stanza = ConditionalUndefinedCause.record(missing) + "\n" +
                       origin_context_for_file(origin)
      elsif (m = inner.match(/\AError while evaluating conditional: ('#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object' has no attribute '')\z/)) &&
            (origin = value_failure_var_origin(task, m[1], reachable_from: raw, host: host))
        # Empty-key `groups[...]` miss inside a var the when: reads: the
        # same shortened middle link and var-definition cause (originally
        # live-verified 2.19.11, issue #319) - clause-labelled as above.
        mid = "#{clause_label}Error while evaluating conditional."
        cause_stanza = "#{m[1]}\n" +
                       origin_context_for_file(origin)
      elsif (m = inner.match(/\AError while evaluating conditional: (object of type '[^']+' has no attribute '[^']+')\z/)) &&
            (origin = value_failure_var_origin(task, m[1], reachable_from: raw, host: host))
        # A non-empty dict-subscript miss inside a var the when: reads gets
        # the SAME third record real 2.19.11 added for the empty-key miss
        # above - originally live-verified 2.19.11 on a role default
        # `galera_mysql_first_node: "{{ groups[galera_cluster_nodes_group][0] }}"`
        # under `when: inventory_hostname == galera_mysql_first_node` with
        # no such group: the templar's dict-typed rewording ("object of
        # type 'dict' has no attribute '...'") still chains through the
        # defining var's value. Clause-labelled as above. The host's facts
        # are needed for the re-render when the defining value reads a fact
        # (issue #3023: a literal dict subscripted by
        # `ansible_facts.os_family` must still reproduce the miss).
        mid = "#{clause_label}Error while evaluating conditional."
        cause_stanza = "#{m[1]}\n" +
                       origin_context_for_file(origin)
      end
      {mid, cause_stanza}
    end

    # The whole-run abort a raising `when:` on a meta: task produces.
    # Ansible's strategy evaluates those conditions itself
    # (strategy/__init__.py's _execute_meta -> task._resolve_conditional),
    # outside the task executor's clause-labelled wrapper, so the
    # exception is not a task failure at all: it reaches the CLI as a
    # plain AnsibleError and takes the run down with one `[ERROR]:` line,
    # the failing clause's Origin block, and rc=1 - no "Task failed."
    # chain, no fatal: line, no PLAY RECAP, and no rescue under
    # ignore_errors: true (live-verified vs ansible-core 2.21.6 for a
    # task-level `when:`, a block-inherited one, a non-boolean `when:`
    # and `ignore_errors: true`, issue #1007). Returns the exception for
    # the caller to raise; the block is rendered here, where the task's
    # source position lives.
    private def meta_when_fatal(task : Task, host : Host, ex : WhenEvaluationError) : MetaWhenFatalError
      msg = decorate_conditional_value_origin(task, ex.message || "Error while evaluating conditional", host)
      # No clause label: real's label comes from the task executor's
      # wrapper, which a meta: task's condition never passes through - and
      # "Task failed: " is that wrapper's own result prefix.
      inner = strip_task_failed_prefix(msg)
      inner = split_conditional_clause_label(inner)[1]

      source_context = nil
      if (task_pos = task_origin_position(task)) &&
         (cause = conditional_cause_position(task, "when", nil, task_pos))
        source_context = ErrorBlock.origin_context(cause[:path], cause[:idx] + 1, cause[:col])
      end
      help_text = if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
                    ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP
                  elsif conditional_hint_suppressed?(inner)
                    nil
                  else
                    "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."
                  end
      render = "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(inner, source_context: source_context, help_text: help_text))
      MetaWhenFatalError.new(inner, render)
    end

    # The clause-labelled text ansible-core 2.21 puts in a failing
    # changed_when:/failed_when: result's own msg (live-captured vs
    # 2.21.6):
    #
    #   Task failed: Action failed: A 'changed_when' expression failed: <detail>
    #
    # and "<...> Module failed: <...>" when the module itself had already
    # failed (that case's registered msg keeps the MODULE's own text - only
    # this display text carries the clause).
    private def conditional_clause_failure_text(clause_key : String, segment : String, detail : String) : String
      "Task failed: #{segment} failed: #{ConditionalEvaluator.conditional_clause_label(clause_key)}: #{detail}"
    end

    # The matching [ERROR] block: "Task failed:" + the Action/Module
    # segment on one line, then the clause-labelled detail as the
    # caused-by stanza with the clause value's own Origin. The non-boolean
    # class ("Conditional result (...) ...") shortens the caused-by line to
    # its clause label and adds the detail as a third record - exactly the
    # shortening the when: chain applies (both live-verified vs 2.21.6).
    private def emit_conditional_clause_error_block(task : Task, clause_key : String, raw : String?, segment : String, detail : String, cause_text : String? = nil) : Nil
      return unless text = conditional_clause_error_block_text(task, clause_key, raw, segment, detail, cause_text)
      ErrorBlock.emit_rendered(text)
    end

    # Renders the clause block above WITHOUT printing it, so a batch member
    # whose changed_when:/failed_when: raises while the group is being
    # BUILT can defer the print to that member's own display (see
    # record_conditional_clause_failure's defer_block): every member is
    # prepared before any of the group's results display, and a member an
    # earlier member's failure halts the play before is never reached at
    # all - printing here put the chain ahead of the earlier member's own
    # result and invented one real never shows (jgkim.dotfiles, issue
    # 1764). Returns nil when the task's source can't be located - no
    # block either way, same as the inline path.
    private def conditional_clause_error_block_text(task : Task, clause_key : String, raw : String?, segment : String, detail : String, cause_text : String? = nil) : String?
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return unless origin_line
      name_idx, name_col = origin_line[0], origin_line[1]
      task_origin = ErrorBlock.origin_context(path, name_idx + 1, name_col)

      clause_origin = nil
      if (tok = when_token_position(task, clause_key, raw)) && File.file?(tok[0])
        clause_origin = ErrorBlock.origin_context(tok[0], tok[1], tok[2])
      end

      label = ConditionalEvaluator.conditional_clause_label(clause_key)
      if cause_text
        # A plugin cause chain is built the same way emit_when_error_chain
        # builds it: the header keeps the full wrapper detail, the middle
        # caused-by stanza is the wrapper without its detail, and the third
        # record is the chained cause. ErrorBlock's tree header would fold
        # the cause leaf into the header too, so render this shape directly.
        wrapper = PluginFailure.wrapper_without_detail(detail, cause_text)
        return String.build do |io|
          io << "[ERROR]: Task failed: #{segment} failed: #{label}: #{detail}\n"
          io << "\nTask failed: #{segment} failed.\n"
          io << origin_context_block(path, lines, name_idx + 1, name_col)
          io << "\n<<< caused by >>>\n\n"
          io << "#{label}: #{wrapper}\n"
          if origin = clause_origin
            io << origin << "\n\n"
          else
            io << "\n"
          end
          io << "<<< caused by >>>\n\n"
          io << cause_text << "\n\n"
        end
      end
      trust_refusal = detail == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
      short = detail.starts_with?("Conditional result (") || trust_refusal ||
              detail == ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE ||
              detail == ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE
      cause = ErrorBlock::Node.new(short ? "#{label}." : "#{label}: #{detail}", source_context: clause_origin)
      if trust_refusal
        # The trust refusal prints its own help paragraph instead of the
        # ALLOW_BROKEN_CONDITIONALS hint (live-verified vs 2.21.6,
        # issue #2949).
        cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(detail, source_context: clause_origin,
          help_text: ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP))
      elsif short
        # Real ends the non-boolean class with its ALLOW_BROKEN_CONDITIONALS
        # hint (live-verified vs 2.21.6, healthy and already-failed module
        # alike).
        cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(detail, source_context: clause_origin,
          help_text: "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."))
      end
      mid = ErrorBlock::Node.new("#{segment} failed.")
      mid.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause)
      "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new("Task failed.", source_context: task_origin)
        .with_chain(ErrorBlock::DIRECT_CAUSE, true, mid))
    end

    # The task's source file, lines and Origin position, shared by the
    # loop/delegate error-chain emitters.
    private def task_chain_source(task : Task) : {String, Array(String), Int32, Int32}?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      {path, lines, origin_line[0], origin_line[1]}
    end

    private def strip_task_failed_prefix(msg : String) : String
      msg.starts_with?("Task failed: ") ? msg["Task failed: ".size..] : msg
    end
  end
end
