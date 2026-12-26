require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # Runtime resolution of a templated `ignore_errors:`
    # (Task#ignore_errors_kw.expr, parsed alongside the eager fallback guess in
    # PlaybookParser.parse_ignore_errors). Mirrors resolve_task_check_mode
    # above: the parse-time guess defaults templated values to TRUE,
    # which is exactly backwards for the idiom's dominant real-world form
    # `ignore_errors: "{{ ansible_check_mode }}"` (= ignore only in check
    # mode) - on a normal run every failure on such a task was silently
    # ignored, the host never halted, and the play kept running where
    # Ansible had already stopped it (dj-wasabi.telegraf, round
    # 76017: the correctly-failed telegraf=1.18.2-1 apt install got
    # "...ignoring"-ed and the divergence only surfaced two tasks later).
    #
    # *vars_context* is the same live context every execution path
    # already carries (ansible_check_mode is bound in it - see
    # build_vars_context); callers without one in scope (controller-side
    # failure helpers, batch-step construction, display-only paths) pass
    # nil and get a minimal context carrying just ansible_check_mode,
    # which is all the dominant idiom needs - an arbitrary-var template
    # that can't resolve falls back to the parse-time guess, no worse
    # than before this existed.
    private def resolve_task_ignore_errors(task : Task, vars_context : Hash(String, JSON::Any)? = nil, host : Host? = nil) : Bool
      expr = task.ignore_errors_kw.expr
      return task.ignore_errors_kw.value? unless expr

      # A caller with no vars_context in hand but a host (halt_if_failed,
      # swallow_when_error, the include/validate failure bookers) must
      # still evaluate against the TASK'S REAL scope: the old
      # ansible_check_mode-only fallback rendered any expression touching
      # a real variable to the "undefined" sentinel and fell back to
      # parse_ignore_errors' default-to-true guess - so
      # `ignore_errors: "{{ ignore_erros|default(False) }}"` (a
      # parse-time-true guess, real value False) silently IGNORED the
      # block's failure and kept executing tasks on a host Ansible had
      # already halted (exphost.create_user's block, round 5250000).
      vars = vars_context || (host ? build_vars_context(task, host) : {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any)
      rendered = render_keyword_template(task, "ignore_errors", expr, vars, site: true).lenient_value
      # A reference the given *vars* can't resolve (an expression
      # touching more than the minimal ansible_check_mode-only fallback
      # some call sites pass) renders as the lenient-substitution
      # sentinel "undefined" - a bare identifier ConditionalEvaluator
      # itself does NOT raise on, it evaluates falsy, so the `rescue`
      # below is NOT the safety net a first read suggests: it only
      # catches a genuine parse error, never this shape. Caught
      # explicitly instead, falling back to the parse-time guess rather
      # than trusting an evaluation that was never really about the
      # task's own expression at all.
      return resolve_inherited_ignore_errors(task, vars) if rendered == Krikri::OMIT_SENTINEL
      return task.ignore_errors_kw.value? if rendered == LENIENT_UNDEFINED_SENTINEL
      begin
        ConditionalEvaluator.evaluate(rendered, vars)
      rescue ex
        raise ex unless conditional_failure?(ex)
        task.ignore_errors_kw.value?
      end
    end

    # A templated ignore_errors: resolving to omit resets to the inherited
    # block/play value (or false) rather than the parse-time template guess.
    private def resolve_inherited_ignore_errors(task : Task, vars : Hash(String, JSON::Any)) : Bool
      if expr = task.ignore_errors_kw.inherited_expr
        rendered = begin
          render_keyword_template(task, "ignore_errors", expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
        if rendered && rendered != Krikri::OMIT_SENTINEL && rendered != LENIENT_UNDEFINED_SENTINEL
          begin
            return ConditionalEvaluator.evaluate(rendered, vars)
          rescue ex
            raise ex unless conditional_failure?(ex)
            return task.ignore_errors_kw.inherited_value?
          end
        end
      end
      task.ignore_errors_kw.inherited_value?
    end

    # Runtime resolution of a templated `no_log:` (Task#no_log_expr).
    # Same shape as resolve_task_ignore_errors above: the parse-time
    # guess (parse_become_value) defaults ANY templated value to true -
    # the safe direction for this SECURITY control (never under-hides a
    # real secret if resolution fails), but it means a task like
    # newrelic.newrelic-infra's own `no_log: "{{
    # nrinfragent_hide_config_values }}"` (defaulting false) has its
    # failure message suppressed on EVERY run regardless of the actual
    # value - masking Ansible errors from anyone debugging a failure.
    #
    # SECURITY-CRITICAL: an unresolvable reference must fall back to the
    # safe (hide-it) guess, not to whatever a stray evaluation of the
    # literal sentinel "undefined" happens to produce - verified live
    # that ConditionalEvaluator.evaluate("undefined", ...) returns
    # `false` (would SHOW a secret) without raising at all, so the
    # `rescue` alone does not protect this the way it looks like it
    # does; the sentinel is checked for explicitly before ever reaching
    # the evaluator.
    private def resolve_task_no_log(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      expr = task.no_log_expr
      return task.no_log? unless expr

      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      rendered = render_keyword_template(task, "no_log", expr, vars, site: true).lenient_value
      return resolve_inherited_no_log(task, vars) if rendered == Krikri::OMIT_SENTINEL
      return task.no_log? if rendered == LENIENT_UNDEFINED_SENTINEL
      begin
        ConditionalEvaluator.evaluate(rendered, vars)
      rescue ex
        raise ex unless conditional_failure?(ex)
        task.no_log?
      end
    end

    # no_log: templating to omit resets to what the parent chain wrote (or
    # the false default) - keeping a play/block no_log: true masked.
    private def resolve_inherited_no_log(task : Task, vars : Hash(String, JSON::Any)) : Bool
      if scope = task.no_log_parent_scope
        if expr = scope.expr
          rendered = begin
            render_keyword_template(task, "no_log", expr, vars,
              site: true, origin_override: scope.origin).lenient_value
          rescue ex
            raise ex unless render_failure?(ex)
            nil
          end
          if rendered && rendered != Krikri::OMIT_SENTINEL && rendered != LENIENT_UNDEFINED_SENTINEL
            begin
              return ConditionalEvaluator.evaluate(rendered, vars)
            rescue ex
              raise ex unless conditional_failure?(ex)
              return scope.value?
            end
          end
        end
        return scope.value?
      end
      false
    end

    # ansible post-validates no_log while a skipped result is recorded too,
    # so an unusable value still warns there (issue #2970).
    private def warn_skipped_no_log(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      if error = no_log_keyword_error(task, vars_context)
        Krikri::ResultDisplay.emit_no_log_keyword_warning(error, keyword_value_origin(task, "no_log"))
      end
    end

    # A when:-skipped result is recorded before ansible post-validates
    # no_log:, so its callback-visible payload is censored on the RAW
    # value: a quoted "false" or any templated string still hides the dump
    # even when it resolves false (live-verified vs 2.21.6, issue #1088's
    # raw-truthy rule).
    private def skipped_no_log?(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      # Resolve first, unconditionally: rendering the template is what emits
      # the `| bool` deprecation, which must fire even for a raw-truthy string.
      resolved = resolve_task_no_log(task, vars_context)
      warn_skipped_no_log(task, vars_context) if vars_context
      task.no_log_raw_truthy? || resolved
    end

    # The `(item=...)` label real's default callback prints for a skipped
    # loop item, when that label is NOT the item's own rendering - nil when
    # the caller must render it normally. A when:-false skip is recorded
    # BEFORE the task's no_log is post-validated, and ansible-core censors
    # that item result on the RAW no_log value - so `no_log: "{{ a_flag }}"`
    # with a_flag false censors too, stripping both `item` and
    # `_ansible_item_label` from the result; the callback's label lookup
    # then finds nothing and prints `(item=None)`. A no_log that really
    # resolves true keeps its `_ansible_no_log` marker and shows
    # `(censored due to no_log)` instead. Neither case renders a
    # loop_control.label at all, so callers must skip that work too
    # (live-verified vs 2.21.6, issue #1088: geerlingguy.mysql's
    # `no_log: "{{ mysql_hide_passwords }}"`, false by default, printed
    # `(item=None)` where krikri printed the item).
    private def skipped_loop_item_censored_label(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : String?
      return "(censored due to no_log)" if resolve_task_no_log(task, vars_context)
      return "None" if task.no_log_raw_truthy?
      nil
    end

    # Whether real's callback dies exporting this task's skipped result, so
    # that its result line (and the deprecations riding it) never reach the
    # console. This is the one spelling of the rule (issue #3296 retired
    # the unmemoized ResultDisplay copy), adding the check-mode fallback
    # for the callers that reach a skip without a live vars context. The
    # RAW `no_log:` expression is re-rendered against live vars through
    # #render_keyword_template's per-task memo, so
    # `{{ item.no_log | default(omit) }}` reaches `omit` through the undefined
    # item it is given on a when:-false skip.
    private def no_log_renders_omit?(task : Task?, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      expr = task.try(&.no_log_expr)
      return false unless expr && task
      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      render_keyword_template(task, "no_log", expr, vars, site: true).lenient_value == Krikri::OMIT_SENTINEL
    end

    private def skipped_result_displayed?(task : Task?, item_level : Bool, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      return true unless no_log_renders_omit?(task, vars_context)
      Krikri::ResultDisplay.emit_callback_dispatch_failure(item_level ? "v2_runner_item_on_skipped" : "v2_runner_on_skipped")
      false
    end

    private def skipped_result_callback_dropped?(task : Task, item_level : Bool, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      !skipped_result_displayed?(task, item_level, vars)
    end

    # ── issue #317: a templated no_log: whose variable is UNDEFINED ──
    #
    # ansible-core 2.19 strictly templates every task keyword before the
    # task itself runs; a `no_log: "{{ debug_hide }}"` whose variable is
    # undefined FAILS the task at that point ("Task failed: Error
    # processing keyword 'no_log': 'debug_hide' is undefined", rc 2)
    # after printing the "Invalid no_log value for task, output will be
    # masked" warning, with the result still shown censored. This probe
    # runs ONLY at the pre-execution keyword sites (execute_task_once,
    # prepare_batch_step, the handler funnel) where the task's real vars
    # context exists; resolve_task_no_log above deliberately keeps the
    # lenient safe-hide fallback everywhere else - its callers run after
    # a result already exists (too late to mirror Ansible's pre-module
    # failure), its minimal-fallback contexts cannot distinguish a
    # genuinely undefined name from a mere unresolved one, and every
    # other unresolvable shape must keep silently hiding rather than
    # inventing task failures.
    #
    # A LITERAL no_log: value boolean() refuses is the same post-validation
    # failure with the same warning/masking, so it rides this probe too
    # (issue #2922).
    private def no_log_keyword_error(task : Task, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      # A LITERAL value boolean() refuses fails the same post-validation
      # (issue #2922); real's update_result_no_log masks the result and
      # warns about it first.
      if raw = task.no_log_invalid || task.inherited_invalid["no_log"]?.try(&.value)
        return NoLogKeywordError.new(raw)
      end
      expr = task.no_log_expr
      return nil unless expr
      keyword_template_undefined_error(task, "no_log", expr, vars_context)
    end

    # ── issue #2471: a templated ignore_errors: whose variable is
    # UNDEFINED ──
    #
    # The same post-validation no_log above goes through: real fails the
    # task with "Task failed: Error processing keyword 'ignore_errors':
    # 'kubernetes_apt_ignore_key_error' is undefined" (tcharl.kubernetes'
    # setup-Debian.yml, live-verified vs 2.21.6) BEFORE the module runs,
    # so the task's own apt failure never happens and the host is
    # counted failed, never ignored. This probe runs at the same
    # pre-execution sites no_log's does; resolve_task_ignore_errors above
    # keeps its lenient parse-time fallback for the display-only callers
    # that run after a result already exists.
    private def ignore_errors_keyword_undefined_error(task : Task, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      expr = task.ignore_errors_kw.expr
      return nil unless expr
      keyword_template_undefined_error(task, "ignore_errors", expr, vars_context)
    end

    # An include/import statement is a real task to ansible: every keyword
    # is post-validated after its when: and before the file or role loads,
    # so it needs the same three probes a module task runs, not only the
    # literal-value one (issue #2962). Returns the statement's failed result.
    private def include_keyword_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      if error = pre_environment_keyword_invalid_error(task, host, vars_context)
        return keyword_failure_json(error, task)
      end
      if error = no_log_keyword_error(task, vars_context)
        return no_log_keyword_failure_json(task, error)
      end
      if error = post_environment_keyword_invalid_error(task, host, vars_context)
        return keyword_failure_json(error, task)
      end
      if error = ignore_errors_keyword_undefined_error(task, vars_context)
        return keyword_failure_json(error, task)
      end
      include_statement_arg_failure(task, host, vars_context)
    end

    # apply: and include_vars:' name: are the statement's own args, so what
    # raises inside them fails its arg finalization.
    private def include_statement_arg_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      args = [] of {String, String}
      task.include_apply_templated_keywords.try &.each_value { |expr| args << {"apply", expr} }
      if (name = task.include_vars_kw.name) && template_marker?(name)
        args << {"name", name}
      end
      args.each do |arg, expr|
        result = render_keyword_template(task, arg, expr, vars_context, site: false, host: host)
        next unless (ex = result.error) && keyword_render_failure?(ex)
        error = UndefinedVariableError.new("Error while resolving value for '#{arg}': #{ex.message}")
        failed = finalization_failure_json(error, task)
        if text = finalization_error_block_text(task, error, host, vars_context)
          TaskExecutor.stash_finalization_error_block(failed, text)
        end
        return failed
      end
      nil
    end

    # Ansible's keyword post-validation, shared by every templated task
    # keyword whose undefined name must FAIL the task (no_log, issue
    # 317; ignore_errors, issue #2471; become/become_user/become_flags
    # render through their own substitutor for the fact-deprecation
    # tracking but word the failure through TaskKeywordError the same
    # way). *strict* is the become: keyword probe's own strictness
    # boundary - only a whole-value bare/chain reference raises, so a
    # `| default()` guard (and every operator/filter spelling) stays
    # lenient. nil means "no undefined keyword"; every OTHER failure
    # shape (a mandatory filter's FilterPluginError, an expression-runtime
    # RenderExpressionError, a block-tag TemplateSyntaxError) keeps the
    # pre-existing lenient continuation - real's wording for those was
    # never replicated here.
    private def keyword_template_undefined_error(task : Task, keyword : String, expr : String, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      result = render_keyword_template(task, keyword, expr, vars_context, site: true)
      if ex = result.error
        return task_keyword_error(keyword, ex) if keyword_render_failure?(ex)
        raise ex unless render_failure?(ex)
      end
      nil
    end

    # The failed result for a no_log: keyword real's post-validation
    # refuses: the same collapsed brief as become's undefined keyword
    # (issue #159), plus the marker its display side needs for the
    # warning/keyword-error blocks and the changed-LESS censored fatal -
    # the keyword failure stops the task before any module ran, so unlike
    # a masked module failure there is no "changed" key to keep (seen
    # live, issue #317).
    #
    # A templated value whose variable is undefined (issue #317) collapses
    # to real's two-link warning chain. A LITERAL value boolean() refuses
    # (issue #2922) keeps the three-link one and rides the generic keyword
    # chain marker too, so the display path can reuse
    # emit_task_error_block's keyword branch for its [ERROR] block.
    private def no_log_keyword_failure_json(task : Task, error : TaskKeywordError) : JSON::Any
      result = JSON::Any.new({
        "changed" => JSON::Any.new(false),
        "failed"  => JSON::Any.new(true),
        "msg"     => JSON::Any.new(error.message),
      } of String => JSON::Any)
      origin = keyword_value_origin(task, "no_log")
      if error.is_a?(NoLogKeywordError)
        result.as_h["_ansible_no_log_keyword_failure"] = JSON::Any.new({
          "conversion" => JSON::Any.new(error.conversion),
          "origin"     => JSON::Any.new(origin),
        } of String => JSON::Any)
        result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
          "keyword"           => JSON::Any.new("no_log"),
          "conversion"        => JSON::Any.new(error.conversion),
          "origin"            => JSON::Any.new(origin),
          "conversion_origin" => JSON::Any.new(nil),
        } of String => JSON::Any)
      else
        result.as_h["_ansible_no_log_keyword_failure"] = JSON::Any.new({
          "undefined" => JSON::Any.new(error.conversion),
          "origin"    => JSON::Any.new(origin),
        } of String => JSON::Any)
      end
      result
    end
  end
end
