require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # ansible-core 2.19's conditional-as-template deprecation (_engine.py
    # _normalize_and_evaluate_conditional): a conditional whose stripped
    # value starts AND ends with Jinja delimiters is first templated AS A
    # WHOLE; when that whole-template result is a non-string, Ansible emits
    # one [DEPRECATION WARNING] ... Origin block naming the conditional's
    # own YAML origin (originally live-captured on 2.19.11). A string result is instead
    # used as an expression with NO warning (the `{{ cexpr }}` indirection
    # case), and a value that merely starts/ends with delimiters while
    # carrying operator text between spans (`{{ a }} and {{ b }}`)
    # templates to a string, so it never warns either - hence the
    # single-span restriction here. Display-only: krikri's own conditional
    # evaluation is untouched, this side channel fires at the same sites
    # real evaluates a conditional. Deduped by full text (warning line +
    # Origin) exactly like Ansible's Display._deduplicate - the same
    # conditional evaluated per host / per loop item displays once, while
    # two different tasks with the same text but different origins each
    # display. The one-time "Deprecation warnings can be disabled" hint
    # Ansible prints before the first deprecation (Display._deprecated's
    # warning() call, itself deduped) is shared via Krikri::DeprecationHint
    # (all deprecation kinds print it once per run, not once per emitter).
    @@conditional_deprecation_seen = Set(String).new
    @@when_error_chain_seen = Set(String).new
    # Same Display dedup for the arg-finalization chain: a looped task's
    # failing items all raise through execute_task_once's finalization
    # rescue, and real (whose Display dedups by full formatted message)
    # shows the chain once for the whole loop (round 5460184's looped
    # ucs_timezone items).
    @@finalization_error_chain_seen = Set(String).new
    @@error_chain_seen = Set(String).new

    # Owned by ConditionalEvaluator, which also prints this block for
    # inventory plugins' constructed `groups:` clauses (issue #2812).
    DELIMITERS_DEPRECATION_HEADER = ConditionalEvaluator::DELIMITERS_DEPRECATION_HEADER
    # Real 2.19's delimiters deprecation ends with a blank line after the
    # Origin block's caret line, the same trailing-blank shape the #722
    # constant-template warning's footer carries (historically byte-compared
    # vs 2.19.11, issue #786 - antmelekhin.mysqld_exporter's 1-byte recap
    # diff).
    DELIMITERS_DEPRECATION_FOOTER = "\n"
    # Real 2.19's constant-template warning on conditionals is a plain
    # [WARNING], not a deprecation: no disable-hint line, and after the
    # Origin block it carries an inline-expression hint and a trailing
    # blank line (historically byte-compared vs 2.19.11, issue #722).
    JINJA_CONST_TEMPLATE_WARNING_HEADER = "[WARNING]: Jinja constant strings should not contain embedded templates. This feature will be disabled by default in ansible-core 2.23.\n"
    JINJA_CONST_TEMPLATE_WARNING_FOOTER = "\nUse inline expressions, for example: `when: \"{{ a_var }}\" == 42` becomes `when: a_var == 42`\n\n"

    # Emits an already-computed whole-span block through the same funnel as
    # the [WARNING] constant-template branch below (the ENV kill-switch and
    # the one-time hint are the funnel's own), and holds it wherever the
    # fact/vars-dict reads around it are held so the block keeps its place
    # right after them: an early when: evaluation - the batch build's, the
    # pre-upload probe's - holds the whole sequence instead of printing part
    # of it ahead of the task's banner.
    private def emit_conditional_delimiters_deprecation(text : String?) : Nil
      return unless text
      lines = text.chomp.split('\n')
      ResultDisplay.emit_or_hold_deprecation(@@conditional_deprecation_seen, text, lines)
    end

    # Keeps a `block:`'s pre-evaluated delimiters block until the block's
    # skip path reaches the clause that raised it (issue #2344). Real
    # evaluates the condition on the children, so the pre-evaluation is the
    # only place that can probe the clause's rendered value while having no
    # right to print the block yet.
    private def record_block_when_delimiters_deprecation(task : Task, clause : String, text : String?) : Nil
      return unless text
      (task.block_when_delimiters_deprecations ||= Hash(String, String).new)[clause] = text
    end

    # The whole-span block's text, or nil when the conditional is not one.
    # Split from the emission because real TEMPLATES the conditional first
    # (a fact read inside it deprecates at the conditional's Origin during
    # that render) and only then deprecates its delimiters, so callers
    # probe before the render and emit after it (live-verified vs 2.21.6,
    # issue #1800: the INJECT_FACTS_AS_VARS block comes out first, the
    # delimiters block second, both at the same Origin).
    # *origin_pos*, when given, is the Origin the block must name instead of
    # one found by scanning *task*'s own file: a child of a `block:` evaluates
    # the block's clause, and real pins that warning at the BLOCK's `when:`
    # value token (issue #2344).
    private def conditional_delimiters_deprecation_text(task : Task, raw : String, key : String, vars_context : Hash(String, JSON::Any), that_index : Int32? = nil, origin_pos : {String, Int32, Int32}? = nil) : String?
      conditional = raw.strip
      # Real 2.19 renders a conditional as a template before compiling it
      # as an expression, and its constant detection runs on that render:
      # a quoted string literal whose own value embeds `{{ }}` warns here
      # (`when: out.stdout.strip() == "{{ fp }}"`), a shape the whole-span
      # delimiters deprecation below never sees because the delimiters sit
      # inside a string literal, not at the conditional's edges. Real fires
      # it wherever the conditional is evaluated - when:, until:,
      # changed_when:/failed_when: and each evaluated assert `that:` item -
      # with the same Origin the delimiters deprecation uses, lookup
      # arguments included (the warning's Origin is the conditional's own
      # position, not the lookup's).
      whole_delimiters_span = conditional.size > 4 &&
                              conditional.starts_with?("{{") && conditional.ends_with?("}}") &&
                              !conditional[2...-2].includes?("{{")
      # With ALLOW_EMBEDDED_TEMPLATES off real neither re-renders the
      # constant nor warns about it (issue #2948).
      if !whole_delimiters_span && ConditionalEvaluator.render_embedded_constants?(conditional) &&
         ConditionalEvaluator.quoted_template_constant?(conditional) &&
         ConditionalEvaluator.reaches_embedded_template_constant?(conditional, vars_context)
        # Real's constant warning fires from the Jinja RENDER of the
        # conditional, so an expression Jinja rejects while COMPILING it
        # (an unresolvable filter/test name) fails the task before any
        # constant is accessed and prints no warning at all - the issue
        # 1907 clause `mysqld_exporter_check|failed ... "version {{ v }}"`
        # warned here but not in real 2.21.6.
        return if ConditionalEvaluator.uncompilable_clause?(conditional, vars_context)
        text = conditional_deprecation_text(task, key, raw, that_index,
          header: JINJA_CONST_TEMPLATE_WARNING_HEADER, footer: JINJA_CONST_TEMPLATE_WARNING_FOOTER)
        return unless text
        # Through the display's claim funnel, but NOT through
        # emit_or_defer_deprecation: that one is the deprecation funnel (its
        # one-time disable hint, its DEPRECATION_WARNINGS gate), which a
        # plain [WARNING] must not inherit (issue #1746).
        ResultDisplay.claim_dedupe(@@conditional_deprecation_seen, text) do
          # Through the stderr funnel like every other warning block: a
          # batch build evaluates its members' when: up front, and so does
          # run_task_batch's pre-upload probe (issue #1707), so a plain
          # STDERR.puts here would place the block ahead of the task's own
          # banner - and spend the dedupe key the task's real evaluation
          # needs.
          text.chomp.split('\n').each { |line| ResultDisplay.emit_warning_stderr(line) }
        end
      end
      return unless whole_delimiters_span
      inner = VarSubstitutor.whole_span_expression(conditional)
      # The value probe re-evaluates the expression a second time; skip
      # side-effectful lookups so they never run twice.
      return if inner.includes?("lookup(") || inner.includes?("query(")
      value = begin
        VariableSubstitutor::JinjaRenderer.new(vars_context, decode: true).evaluate_value!(inner)
      rescue ex
        raise ex unless structured_evaluate_failure?(ex)
        return
      end
      return unless value
      # Real's _normalize_and_evaluate_conditional runs
      # _strip_conditional_handle_empty BEFORE the conditional-as-template
      # deprecation: a None/empty whole-template result raises the broken
      # conditional wording and never warns.
      return if value.raw.nil?
      return if value.as_s?

      text = if pos = origin_pos
               lines = begin
                 cached_file_lines(pos[0])
               rescue File::Error | ArgumentError
                 return
               end
               DELIMITERS_DEPRECATION_HEADER + origin_context_block(pos[0], lines, pos[1], pos[2]) + DELIMITERS_DEPRECATION_FOOTER
             else
               conditional_deprecation_text(task, key, raw, that_index,
                 footer: DELIMITERS_DEPRECATION_FOOTER)
             end
      (text.nil? || text.empty? ? nil : text)
    end

    # Ansible warns for every `that:` item it EVALUATED - all of them on
    # a passing assert, only the prefix up to the first false/erroring
    # item on a failing one (later items are never evaluated and never
    # warned). AssertActionPlugin records that count as
    # _ansible_that_evaluated (absent when every item ran), which is
    # what bounds this scan. Only assert: itself: its `that:` reaches
    # the action call as raw JSON (the arg-finalization guard leaves it
    # unsubstituted), so the per-item raw condition is parseable here.
    private def emit_assert_that_deprecations(task : Task, substituted_params : Hash(String, String), action_result : ActionResult, vars_context : Hash(String, JSON::Any)) : Nil
      return unless task.module_name == "ansible.builtin.assert"
      # A top-level whole-template `that: "{{ list }}"` is resolved by real's
      # finalize_task_arg BEFORE conditional normalization: the original
      # delimiters never reach _normalize_and_evaluate_conditional, so no
      # templating-delimiters deprecation is emitted for that template.
      return if action_result.final_result.try(&.as_h["_ansible_that_whole_list"]?.try(&.as_bool?)) == true
      raw = substituted_params["that"]?
      return unless raw
      wire_conditions = begin
        Array(String).from_json(raw)
      rescue JSON::ParseException | TypeCastError | ArgumentError
        return
      end
      # module_params marks every member of a `that:` LIST wire with
      # NON_STRING_MEMBER_PREFIX+JSON (even strings) so the action plugin
      # can preserve list-vs-bare-string provenance; unwrap the marker back
      # to the real condition text here before scanning/evaluating it for
      # the delimiters deprecation.
      conditions = wire_conditions.map do |text|
        if scalar = Krikri.non_string_member_scalar(text)
          scalar.as_s? || ""
        else
          text
        end
      end
      evaluated = action_result.final_result.try(&.as_h["_ansible_that_evaluated"]?.try(&.as_i?)) || conditions.size
      (0...Math.min(evaluated, conditions.size)).each do |idx|
        # An !unsafe-tagged item is refused by the trust check before it
        # renders, so real prints no delimiter deprecation for it (issue
        # 2949).
        next if ConditionalEvaluator.untrusted_conditional?("that", conditions[idx], vars_context)
        # Same compile gate as a when: clause's (see
        # VarSubstitutor#without_uncompilable_clause_reads): assert: evaluates
        # each item as its own expression, so an item naming a filter nothing
        # implements fails before its names resolve and real prints no block
        # for it, while the EARLIER items it already rendered keep theirs
        # (issue #2399, live-verified vs 2.21.6: `that:` = ['ansible_os_family
        # == "Debian"', 'ansible_distribution_version | nogone(...)'] prints
        # the first item's block only).
        VarSubstitutor.without_uncompilable_clause_reads(conditions[idx], vars_context) do
          # Real templates the item first (its fact read deprecates there) and
          # deprecates the delimiters only afterwards (issue #1800).
          pending_delimiters_deprecation = conditional_delimiters_deprecation_text(task, conditions[idx], "that", vars_context, idx)
          emit_assert_that_fact_deprecation(task, conditions[idx], vars_context, idx)
          emit_conditional_delimiters_deprecation(pending_delimiters_deprecation)
        end
      end
    end

    # assert:'s `that:` items are evaluated inside the action plugin, so no
    # templated-param site is on the fiber while they resolve a name - the
    # top-level fact alias read is detected on the (still raw) item text
    # instead, and Origin'd at the item's own scalar position, which is
    # what real 2.21.6 reports for it (live-verified: `- ansible_os_family
    # == 'Debian'` under `that:` reports the item value's column).
    private def emit_assert_that_fact_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any), that_index : Int32) : Nil
      reads_fact = raw.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| VarSubstitutor.top_level_fact_name?(match[0], vars_context) }
      # The internal `vars`-dict read (issue #1028) is its own deprecate
      # tag in ansible-core, so an item reading both classes prints one
      # block per class at the same item Origin.
      reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(raw)
      return unless reads_fact || reads_vars_dict
      text = conditional_deprecation_text(task, "that", raw, that_index, header: "", footer: "")
      return unless text
      origin = text.chomp
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
      ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
    end

    # A skipped block:'s `when:` is still a real evaluation in ansible -
    # every child task evaluates the inherited condition for its own
    # "skipping" line - so a top-level fact alias it reads deprecates
    # after the first child's banner. krikri's skip path only prints the
    # skip lines, so the warning is emitted from there, Origin'd at the
    # BLOCK's own `when:` value token (the block task is the one that
    # owns the clause; the child's own mapping has none when the
    # condition was inherited). Deduplicated per Origin by the display
    # side, so calling it for every child warns once.
    # `when: ansible_os_family is defined` reads a top-level fact alias, but the
    # is-defined test is answered leniently without resolving the name, so the read
    # never reaches the substitutor and no deprecation printed at all - real 2.21.6
    # prints the INJECT_FACTS_AS_VARS block, Origin'd at the when: value token
    # (live-verified: `ansible_os_family is defined` in a playbook's only task).
    private def maybe_fact_alias_defined_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any)) : Nil
      # A block:'s when: is only PRE-evaluated here, to decide whether the
      # block runs at all; real evaluates the chain on the CHILDREN, so the
      # block of a skipped one belongs after the first child's banner (the
      # skip path emits it, see emit_skipped_block_when_deprecation).
      # Emitting from the pre-evaluation printed it ahead of that banner,
      # before the task the warning belongs to (oatakan.rhn's
      # `include rhn subscription tasks` block, issue #2236).
      return if task.block?
      return unless ConditionalEvaluator.whole_condition_is_defined_test?(raw)
      # Any injected spelling counts, not just the `ansible_`-prefixed one:
      # opendevshop.users' `when: getent_passwd is defined` reads the bare
      # getent fact, and real warns for it the same way (issue #1599,
      # live-verified against 2.21.6).
      reads_fact = VarSubstitutor.fact_alias_named_in_expression?(raw, vars_context)
      # Same lenient-is-defined gap for the internal `vars` dict read
      # (`when: vars is defined`, `when: vars.x is defined` - issue #1028,
      # live-verified against 2.21.6): real prints its own block, Origin'd
      # at the same when: value token.
      reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(raw)
      return unless reads_fact || reads_vars_dict
      origin = inherited_clause_origin(task, raw) ||
               conditional_deprecation_text(task, "when", raw, header: "", footer: "").try(&.chomp)
      return unless origin
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
      ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
    end

    # ansible tags the VALUE a deprecated fact read produced, so a `when:`
    # clause that subscripts a stored value - a `set_fact:`-compiled dict, a
    # registered result - renders the member it reads and warns for it, the
    # block Origin'd at the clause's own value token (live-verified against
    # 2.21.6, issue #2451's pure_ftpd warm phase:
    # `when: pureftpd_config_compiled[item] is not defined` warns for an item
    # that subscripts a tagged member and stays silent for one that does
    # not). An unbraced clause is evaluated as an EXPRESSION and never
    # reaches the renderer, so no per-read hook fires for it - its reads are
    # scanned here and decided by the one predicate every other read site
    # uses (see VarSubstitutor#tagged_read_at?). A `{{ }}`-wrapped clause
    # does render, and its read is emitted by the resolver at this same
    # Origin.
    private def maybe_tagged_value_read_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any)) : Nil
      return if task.block?
      return if raw.includes?("{{")
      return unless VarSubstitutor.stored_tagged_name_in_text?(raw, vars_context)
      return unless VarSubstitutor.tagged_value_read_in_expression?(raw, vars_context)
      origin = inherited_clause_origin(task, raw) ||
               conditional_deprecation_text(task, "when", raw, header: "", footer: "").try(&.chomp)
      return unless origin
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin)
    end

    # The recorded position of a `when:` clause *task* INHERITED rather than
    # wrote itself - from an import_tasks: line or an enclosing block: - or
    # nil for a clause of its own. Real labels such a read at the site that
    # WROTE the clause, while the task's own file holds no such text: the
    # locator then falls back to whichever `when:` the task happens to have
    # (oatakan.rhn's imported children warned at their own when: token
    # instead of the import line's clause, issue #2236), and a child with
    # none printed nothing at all. Same chain evaluate_when pushes as the
    # rendering site (see its exact_pos), so the two agree on one Origin.
    private def inherited_clause_origin(task : Task, clause : String) : String?
      pos = inherited_clause_position(task, clause) || task.inherited_when_origin
      return nil unless pos
      ErrorBlock.origin_context(pos[0], pos[1], pos[2])
    end

    # The condition a skipped block evaluates can be a CHAIN - a block inside
    # another block, or inside a file a block's dynamic include loads, merges
    # the enclosing clause in front of its own - and real reports each clause
    # at its own Origin: the inherited one at the block that wrote it, never
    # at this block's `when:` line (issue #990 caught the chain pinned at the
    # inner keyword). Each clause is therefore resolved on its own, an
    # inherited clause through the chain's recorded positions.
    #
    # A STATIC import splices a block: in from its own file, so the block also
    # evaluates the import line's clauses, which prefix the merged list - and
    # in real each clause is its own templating operation. A fact read in an
    # import clause therefore deprecates at the IMPORT's `when:` token in the
    # importing file, a position the block's own-file scan can never find (the
    # merged condition text exists nowhere in the block's file), which is why
    # roxxers.certbot's `import_tasks: setup-RedHat.yml` gated on
    # `ansible_os_family == 'RedHat'` printed no block at all (issue #995).
    private def emit_skipped_block_when_deprecation(block_task : Task, raw : String, host : Host) : Nil
      scope = {"ansible_facts" => JSON::Any.new(facts_dict_for(host.name))}
      inherited = block_task.block_inherited_when.try(&.origins)
      (block_task.when_condition_list || [raw]).each do |clause|
        reads_fact = clause.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| VarSubstitutor.top_level_fact_name?(match[0], scope) }
        reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(clause)
        if reads_fact || reads_vars_dict
          origin = if pos = inherited.try(&.[clause]?)
                     ErrorBlock.origin_context(pos[0], pos[1], pos[2])
                   elsif pos = import_line_clause_origin(block_task, clause)
                     ErrorBlock.origin_context(pos[0], pos[1], pos[2])
                   else
                     conditional_deprecation_text(block_task, "when", clause, header: "", footer: "").try(&.chomp)
                   end
          if origin && !origin.empty?
            VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
            ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
          end
        end
        # Real templates the clause first and deprecates its delimiters only
        # afterwards (issue #1800), so the block the pre-evaluation recorded
        # for it goes out right here, behind that clause's fact block.
        emit_conditional_delimiters_deprecation(block_task.block_when_delimiters_deprecations.try(&.[clause]?))
        # Python's `and` short-circuits, so a clause past the first False one
        # is never templated and a fact read in it warns about nothing.
        break if clause == @last_false_condition
      end
    end

    # A task inside a when:-false block never reaches its own execution, but
    # real still post-validates its play context (become: included) before
    # deciding to skip it - so a fact read the become: template trips prints
    # itself right after that child's banner, ahead of the block's own
    # conditional block (live-verified vs 2.21.6: geerlingguy.homebrew's
    # `become: "{{ (homebrew_user != ansible_user_id) | bool }}"` block
    # reports its warning at the first child's banner, issue #1845). The
    # render's own failure is dropped here the way real drops it for a
    # skipped task; only its deprecation side effect is observable.
    private def emit_skipped_task_become_deprecation(task : Task, host : Host) : Nil
      # Only a templated value can read a fact, and building the child's
      # vars context is not free - a literal `become_user: root` has no
      # block to print.
      become_user_templated = task.become_kw.user.try { |raw| template_marker?(raw) } || false
      return unless task.become_kw.expr || become_user_templated

      vars_context = begin
        build_vars_context(task, host)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
        return
      end
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      begin
        resolve_task_become_flag(task, host, vars_context, substitutor)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
      end
      # PlayContext templates become_user: as its own operation right
      # after become:, so a skipped block's child prints that keyword's
      # reads too - ansible keeps both blocks even though the block's
      # when: never let the child run (issue #2107: Comcast.sdkman's
      # when:-gated download block lost only its become_user: block).
      return unless become_user_templated
      begin
        resolve_task_become_user(task, host, vars_context, substitutor)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
      end
    end

    # The parse-time position of an import_tasks: line's own clause that a
    # static import merged onto *task* - the IMPORTING file, which is where
    # real's Origin points (live-verified vs 2.21.6: the excerpt shows the
    # `- import_tasks:` line and its `when:`). nil for a clause the task, or
    # the block it belongs to, wrote itself.
    private def import_line_clause_origin(task : Task, clause : String) : {String, Int32, Int32}?
      task.imported_when_origins.try { |origins| origins[clause]? } ||
        task.inherited_when_origin
    end

    # The YAML token position of every `key:` clause in *clauses*, keyed by
    # the clause string itself - the shape Ansible's parent chain needs for
    # a `block:`'s when: (each clause keeps the BLOCK's Origin even after
    # inheriting onto the children that evaluate it, see
    # Task#block_inherited_when). Best-effort: an unlocatable clause simply
    # gets no entry, leaving the child's Origin undecorated rather than
    # pinned at the child's own file.
    private def conditional_clause_origins(task : Task, key : String, clauses : Array(String)) : Hash(String, {String, Int32, Int32})?
      path = task.source_file
      return nil unless path && File.file?(path) && task.source_line > 0

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]

      origins = nil
      clauses.each do |clause|
        next unless pos = locate_conditional_origin(task, lines, name_idx, key, clause)
        (origins ||= Hash(String, {String, Int32, Int32}).new)[clause] = {File.expand_path(path), pos[0] + 1, pos[1]}
      end
      origins
    end

    private def conditional_deprecation_text(task : Task, key : String, raw : String, that_index : Int32? = nil, header : String = DELIMITERS_DEPRECATION_HEADER, footer : String = "") : String?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]

      # assert's `that:` items point their Origin at the item's own
      # scalar line:column, found by the item-position scan, not at the
      # `key:` line's value token the way when:/until: do. A task with
      # DUPLICATE `that:` keys collapses to a single surviving condition
      # ("Using last defined value only"), so the item index no longer
      # counts YAML occurrences and the positional scan would label the
      # FIRST key's line where real pins the Origin on the value that
      # survived - the LAST one (fogartyp.ora-host's double `that:`,
      # issue #1136). Matching the condition's own text first lands on
      # the surviving line; shapes the text can't be found in (folded
      # list form, escaped scalars) fall back to the positional scan,
      # which is exact for every single-`that:` task.
      located_key = if that_index
                      if pos = (that_inline_value_position(lines, name_idx, raw) ||
                                ResultDisplay.assert_that_position(lines, name_idx, that_index))
                        {pos[0] - 1, pos[1]}
                      end
                    else
                      locate_conditional_origin(task, lines, name_idx, key, raw)
                    end
      return nil unless located_key
      key_idx, column = located_key

      String.build do |io|
        io << header
        io << origin_context_block(path, lines, key_idx + 1, column)
        io << footer
      end
    end

    # The inline `that: <value>` line whose value IS the given condition
    # text (1-based line, 1-based value column) - the surviving value's
    # own position under duplicate `that:` keys. Only inline scalar
    # values match; a folded list form has its items on "- " lines and
    # returns nil for the positional fallback to handle.
    private def that_inline_value_position(lines : Array(String), name_idx : Int32, raw : String) : {Int32, Int32}?
      needle = raw.strip
      return nil if needle.empty?
      return nil if name_idx < 0 || name_idx >= lines.size
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      that_indent = task_key_indent + 2
      key_needle = /\A[ \t]*that[ \t]*:/
      ((name_idx)...lines.size).each do |idx|
        line = lines[idx]
        break if idx > name_idx && next_task_marker?(lines, name_idx, line)
        next unless (line.size - line.lstrip.size) == that_indent
        key_match = line.match(key_needle)
        next unless key_match
        rest = line[key_match.end(0)..]
        next if rest.strip.empty?
        value = rest.lstrip
        # A YAML scalar wrapped in ONE matching quote pair loses its
        # quotes before the comparison - the parsed condition has none
        # (same tolerance locate_conditional_origin's item branch uses).
        text = unquote_matching_quotes(value) || value
        next unless text.strip == needle
        column = value_column(line, key_match.end(0))
        return {idx + 1, column}
      end
      nil
    end

    # YAML node properties (an anchor `&first` or a tag `!!str`) stand in
    # FRONT of a scalar's value in the source while the parsed value the
    # engine matches against has none - real 2.21.6 still labels such a
    # clause's Origin at the node's own column, so the comparison has to
    # see the bare value (tecnativa.docker's swarm/present.yml anchors a
    # when: list item `- &first inventory_hostname == ...|first`).
    private def strip_yaml_node_properties(text : String) : String
      rest = text.lstrip
      loop do
        match = rest.match(/\A(?:&[^\s]+|!!?[A-Za-z_][\w.\/:-]*)/)
        break unless match
        rest = rest[match[0].size..].lstrip
      end
      rest
    end

    # The conditional's own YAML origin: the `key:` line's value token
    # (column at the value's first character, quote included), or - for
    # the folded list form - the list ITEM line whose content matches the
    # raw conditional (real points each list item's origin at its own
    # line). Best-effort: the keyword/value position is located by scanning
    # the task's own source file from its stamped start position (mid-line
    # shapes use the YAML source map); when it cannot be found no Origin
    # is printed.
    private def locate_conditional_origin(task : Task, lines : Array(String), name_idx : Int32, key : String, raw : String) : {Int32, Int32}?
      if inline = mid_line_keyword_value(task, key, raw)
        return inline
      end
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      # The task's keywords ("when:"/"when" callers pass) stand at the
      # task entry's own indent; a named task's anchor is its "- name:"
      # dash line (keys = dash indent + 2), a nameless fallback's anchor
      # already IS a key line.
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      # A NAMELESS task's mapping can open with the clause key ON its own
      # dash line (`- when: ...`, dubzland.nginx's tasks/packages.yml:8):
      # real pins the Origin at that line's value token, but the scan
      # below walks the keys after the anchor line. The anchor's own key
      # therefore reads as an ordinary key line first, with the `- `
      # counted as two indent columns - the same width as two spaces, so
      # every value column stays unchanged.
      scan_anchor = if anchor.strip.starts_with?("- ")
                      "#{anchor[0...anchor_indent]}  #{anchor[(anchor_indent + 2)..]}"
                    else
                      anchor
                    end
      ((name_idx)...lines.size).each do |idx|
        line = idx == name_idx ? scan_anchor : lines[idx]
        stripped = line.strip
        # The scan runs "to the next task", and Ansible's own display
        # locates the conditional at the task's own keyword regardless
        # of what the task map happens to hold before it: a DEEPER
        # "- " line is a nested list still belonging to this task (the
        # real-role shape of issue #247 - lotusnoir.apps_consul_exporter's
        # `vars:` first_found list before its `when:`), while the next
        # task's dash sits at the anchor's own dash indent.
        break if stripped.starts_with?("- ") && (line.size - line.lstrip.size) <= task_key_indent - 2
        # Equally, a nested entry's own deeper-indented `when:` (a
        # subtask's or a nested mapping's) is not this task's keyword -
        # accepting it would mislabel the Origin.
        # assert:'s `that:` is an action-plugin ARGUMENT, nested one level
        # under the module key (`ansible.builtin.assert:`), so its callers
        # locate it one indent deeper than a task-level keyword - a
        # `when:`/`until:` at that depth is a nested entry's own and stays
        # rejected (the mislabel guard below).
        key_indent = key == "that" ? task_key_indent + 2 : task_key_indent
        next unless stripped.starts_with?("#{key}:") && (line.size - line.lstrip.size) == key_indent
        after_key = line.index!("#{key}:") + key.size + 1
        rest = line[after_key..]
        if rest.lstrip.empty?
          # Folded list form: scan the item lines for the raw conditional.
          item_dash_indent : Int32? = nil
          ((idx + 1)...lines.size).each do |item_idx|
            item_line = lines[item_idx]
            item_stripped = item_line.strip
            item_indent = item_line.size - item_line.lstrip.size
            unless item_stripped.starts_with?("- ")
              # A wrapped YAML scalar continues the PREVIOUS item one
              # indent deeper than that item's own dash and stays part
              # of the same list. Only a line indented DEEPER than the
              # current item's dash is a continuation; anything at or
              # above the dash indent ends the list.
              break unless item_dash_indent && item_indent > item_dash_indent
              next
            end
            item_dash_indent ||= item_indent
            item = strip_yaml_node_properties(ResultDisplay.folded_list_item_text(lines, item_idx, item_indent)).strip
            # ansible pins the Origin on the clause's own text, and a
            # clause can legitimately END in a quote character (e.g.
            # `user_setup_group != "root"`): stripping quotes from both
            # ends unconditionally removes that trailing quote, the item
            # no longer matches the raw clause, and the Origin lookup
            # silently fails. Only a YAML scalar wrapped in ONE matching
            # quote pair may lose its quotes.
            # A whitespace-only clause reaches here stripped to "", while its
            # YAML item keeps those spaces inside the quotes (`- '   '`), so
            # the quote-stripped text has to be compared ignoring surrounding
            # whitespace too - an exact-only match dropped the whole Origin
            # chain for that item where real prints it (issue #2171).
            unquoted = unquote_matching_quotes(item) || item
            next unless item == raw.strip || unquoted.strip == raw.strip
            dash_idx = item_line.index!("- ")
            column = value_column(item_line, dash_idx + 2)
            return {item_idx, column}
          end
          # A `when:` value can also be a multi-line PLAIN scalar
          # ("need_update.changed\nor need_update | failed", AAbouZaid.yourls
          # issue #817): no "- " item lines exist, so the item scan above
          # returns without a match and the whole [ERROR] chain used to be
          # silently skipped. Real 2.19.11 printed the chain there,
          # pinning the caused-by Origin on the scalar's FIRST line at its
          # own indent (the folded expression's start column), so collect
          # the continuation lines (deeper than the key, still inside this
          # task), fold them the way YAML does and only label on an exact
          # match - an unmatched scan stays silent like every other
          # locator miss here.
          key_line_indent = line.size - line.lstrip.size
          cont_idx = idx + 1
          pieces = [] of String
          first_cont : {Int32, Int32}? = nil
          while cont_idx < lines.size
            cont_line = lines[cont_idx]
            cont_indent = cont_line.size - cont_line.lstrip.size
            break unless cont_indent > key_line_indent
            cont_stripped = cont_line.strip
            break if cont_stripped.starts_with?("- ") && cont_indent <= task_key_indent - 2
            unless cont_stripped.empty?
              first_cont ||= {cont_idx, cont_indent + 1}
              pieces << cont_stripped
            end
            cont_idx += 1
          end
          if first = first_cont
            # The sequence can also OPEN on a continuation line (`when:`
            # then `  ["a", false]`) - real still labels the failing item's
            # own token there (live-verified vs 2.21.6).
            first_line = lines[first[0]]
            first_offset = first[1] - 1
            if first_line[first_offset]? == '['
              if item_pos = locate_flow_sequence_item(lines, first[0], first_offset, raw)
                return item_pos
              end
            end
            folded = strip_yaml_node_properties(pieces.join(" "))
            # A quoted multi-line scalar keeps its quote characters in the
            # source lines while the parsed clause has none - the same
            # single-matching-quote-pair tolerance the item branch above
            # applies.
            return first if folded == raw.strip || unquote_matching_quotes(folded) == raw.strip
          end
          return nil
        end
        value_start = value_column(line, after_key) - 1
        # A FLOW-sequence value (`when: ["nope", false]`) is ONE node in
        # the source while real labels the failing clause's own item token
        # - the value token this scan returns is the `[`, one column left
        # of it (live-verified vs 2.21.6, issue #2901). An unreadable or
        # unmatched flow sequence keeps the value token.
        if rest.lstrip.starts_with?('[')
          if item_pos = locate_flow_sequence_item(lines, idx, value_start, raw)
            return item_pos
          end
        end
        return {idx, value_start + 1}
      end
      nil
    end

    # The item token real reports for a failing clause of a FLOW-sequence
    # conditional (`when: ["nope", false]`): the sequence's text runs from
    # the value token to its closing bracket (YAML folds item line breaks
    # to single spaces, so it can span lines) and the clause belongs to the
    # first top-level item whose text matches it the way the folded-list
    # branch matches its item lines - quote pairing and node properties
    # included. nil when the text is unreadable or no item matches, so the
    # caller keeps the value token.
    private def locate_flow_sequence_item(lines : Array(String), key_idx : Int32, value_start : Int32, raw : String) : {Int32, Int32}?
      target = raw.strip
      FlowSequenceSource.items(lines, key_idx, value_start).each do |(line_idx, column, text)|
        return {line_idx, column} if flow_conditional_clause_matches?(text, target)
      end
      nil
    end

    # Whether a flow item's source text is the failing clause: the parsed
    # clause has already lost its YAML quote pairing, node properties and
    # folded line breaks, so compare the item in that shape (only ONE
    # matching quote pair may lose its quotes - a clause can legitimately
    # END in a quote character, as the folded-list item scan notes).
    private def flow_conditional_clause_matches?(item : String, target : String) : Bool
      folded = strip_yaml_node_properties(item.strip.gsub(/\s+/, " ")).strip
      return true if folded == target
      unquote_matching_quotes(folded) == target
    end
  end
end
