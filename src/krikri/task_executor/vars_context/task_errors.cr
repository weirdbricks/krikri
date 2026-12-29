require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # Raised by `when_passes?` when evaluating a `when:` condition itself
    # raises (e.g. a filter on an empty sequence). Callers turn it into a
    # clean failed task/handler result; the no-result-pipeline fallback is
    # swallow_when_error.
    class WhenEvaluationError < Exception
      # Set when the failure came from a filter/test PLUGIN whose own error
      # summary carries a separate cause (Krikri::FilterPluginError /
      # TestPluginError's cause_text): ansible's event chain then renders
      # the plugin wrapper as the middle link and that cause as its own
      # record (live-verified vs 2.21.6).
      property cause_text : String?

      # The rendered "Origin:" stanza a failure chain's cause link points
      # at, when it is not a playbook source position: a
      # lookup('template') render that read an undefined variable reports
      # the template FILE itself (see TemplateRenderUndefinedError).
      property cause_origin : String?

      # The ordinal of the literal loop item whose own render raised (see
      # render_loop_items_strict_or_raise): ansible templates each list
      # element through its own Templar call, so its cause stanza points at
      # THAT element's value token, never at the loop keyword's first one
      # (igor_nikiforov.etcd, issue #2001).
      property failing_item_index : Int32?

      # The wording class of the failure detail, carried structurally so
      # deferred emitters (emit_deferred_loop_when_error_block) branch on
      # the kind instead of sniffing the rendered message. Other is the
      # classified catch-all (dispatch sites that know the failure is a
      # conditional failure but no special shape applies); nil only for
      # errors built for other consumers outside that dispatch.
      enum DetailKind
        NonBooleanResult
        UntrustedExpression
        UndefinedName
        Other
      end

      property detail_kind : DetailKind?

      # The undefined variable's name, when detail_kind is UndefinedName,
      # recovered at the classified raise site from the source exception
      # rather than by matching the rendered detail text.
      property undefined_name : String?

      def initialize(message : String? = nil, @cause_text : String? = nil, @detail_kind : DetailKind? = nil, @undefined_name : String? = nil)
        super(message)
      end

      # Classify a source exception into a DetailKind, mirroring
      # ConditionalEvaluator.conditional_failure_detail's wording classes:
      # ConditionalBooleanError -> NonBooleanResult, UntrustedExpressionError
      # -> UntrustedExpression, an undefined-name failure -> UndefinedName.
      # Everything else has no special block shape. Callers that classify
      # every failure still pass Other explicitly; this helper stays nil
      # for unrecognised classes so existing kind-nil callers are unchanged.
      def self.detail_kind_for(ex : Exception) : DetailKind?
        case ex
        when ConditionalEvaluator::ConditionalBooleanError
          DetailKind::NonBooleanResult
        when ConditionalEvaluator::UntrustedExpressionError
          DetailKind::UntrustedExpression
        when ConditionalEvaluator::UndefinedVariableError, Krikri::UndefinedVariableError
          DetailKind::UndefinedName
        end
      end

      # The undefined name a source exception reports, carried structurally
      # on the exception class (see blamed_name) instead of re-parsed from
      # the rendered message (#3471).
      def self.undefined_name_for(ex : Exception) : String?
        case ex
        when Krikri::UndefinedVariableError, ConditionalEvaluator::UndefinedVariableError
          ex.blamed_name
        end
      end
    end

    # A meta: task's `when:` that raised while being evaluated. Ansible's
    # STRATEGY evaluates those conditions itself (strategy/__init__.py's
    # _execute_meta -> task._resolve_conditional), outside the task
    # executor's conditional wrapper, so the exception is not a task
    # failure at all: it propagates as a plain AnsibleError and takes the
    # whole run down - the [ERROR] + Origin block on stderr and rc=1, with
    # no "Task failed." chain, no fatal: line, no PLAY RECAP, and no
    # rescue even under ignore_errors: true (live-verified vs
    # ansible-core 2.21.6, issue #1007).
    #
    # `render` is the finished `[ERROR]: ...` block, built at the raise
    # site where the task's source position lives; krikri-playbook prints
    # it and exits 1.
    class MetaWhenFatalError < Exception
      getter render : String

      def initialize(message : String?, @render : String)
        super(message)
      end
    end

    # A `loop:` source that IS defined but resolves to a non-list (a
    # null, a scalar string, a dict, ...). Unlike the UNDEFINED case
    # (whose verdict consults the task's own when:, see
    # resolve_loop_items_or_raise), real 2.19.11 fails the task at
    # task-keyword finalization - BEFORE any when: ever evaluates - so
    # no when: shields it (live-verified vs 2.19.11: `when: false` plus
    # a defined-null `loop: "{{ nullv }}"` prints the [ERROR] type-error
    # block + one failed task, where the same when: skips an undefined
    # source; round 5410000 badsectorlabs.ludus_vulhub). Carries no
    # "Task failed: " prefix of its own - real's registered fatal msg is
    # the bare wording ("The `loop` value must resolve to a 'list', not
    # 'NoneType'.") - and gets its own [ERROR] block (
    # emit_loop_source_error_block) whose Origin points at the loop
    # keyword's VALUE token plus a help-text tail line (see #help_text),
    # not at the task name like the conditional-evaluation chain.
    class LoopTypeError < WhenEvaluationError
      # The tail line real appends after the [ERROR] block's excerpt - the
      # raised AnsibleError subclass's own help_text. A subclass whose raise
      # carries different help text overrides this.
      def help_text : String
        "Provide a list of items/templates, or a template resolving to a list."
      end
    end

    # A loop source whose WHOLE template resolved to Ansible's `omit`
    # singleton - a role param or var written as `"{{ x | default(omit) }}"`
    # and then fed straight to `with_items:` (issue #2402,
    # orachide.springboot_service's dependency param `groups_to_create: "{{
    # sb_user_groups_definitions | default(omit) }}"`). Ansible strips omit
    # only during module-arg finalization, so everywhere else the value stays
    # the Omit singleton, and its task executor refuses that while resolving
    # the loop source: the same task-keyword finalization failure as
    # LoopTypeError (no when: shields it - live-verified vs 2.21.6: a
    # `when: false` beside the omit source still fails), the same Origin at
    # the loop keyword's value token, but with AnsibleValueOmittedError's own
    # help text instead of "Provide a list...".
    class LoopOmitError < LoopTypeError
      def help_text : String
        "Callers must be prepared to handle this value. This is most likely a bug in the code requesting templating."
      end
    end

    # A `delegate_to:` that renders to an empty string. Ansible raises this
    # from the task executor before any connection is attempted ("Empty
    # hostname produced from delegate_to"), so the task fails with
    # failed=1 rather than being sent to ssh as an unresolvable host.
    class EmptyDelegateError < WhenEvaluationError
    end

    # A `with_<lookup>:` source whose resolved TERM is of the wrong type
    # for the lookup (a `with_dict:` over a null/scalar). Real fails the
    # task with the lookup plugin's own type refusal ("The lookup plugin
    # 'dict' failed: ... expects a dictionary, got 'None' of type <class
    # 'NoneType'>)"), a BARE registered msg (no "Task failed:" prefix -
    # live-verified vs 2.19.11) and a bodyless [ERROR] block whose Origin
    # is `<unknown>` plus a fixed "invoke_lookup()" line - the
    # lookup-invocation site never carries source positions. See
    # emit_loop_source_error_block for the block.
    class LoopLookupError < WhenEvaluationError
      # true when the failing lookup ran INSIDE the loop source's own
      # template (`loop: "{{ query('first_found', ...) }}"`) - ansible-core
      # pins those errors' Origin at the loop keyword's VALUE token
      # (live-verified vs 2.19.11, issue #12). false keeps the with_<lookup>:
      # keyword machinery's bodyless shape - that invocation site carries
      # no source position, so real prints `Origin: <unknown>` plus the
      # bare `invoke_lookup()` frame line. See
      # emit_loop_source_error_block for both blocks.
      getter? origin_known : Bool
      # A failure ansible wraps around a non-Ansible exception prints as a
      # two-record block: the wrapper's own message as the body, then the
      # wrapped exception under `<<< caused by >>>`. sequence.py's tagged
      # -int TypeError is that shape (issue #2804); nil keeps the
      # single-record block every other lookup failure prints.
      getter body_message : String?
      getter cause_message : String?

      def initialize(message : String, @origin_known = false, @body_message : String? = nil, @cause_message : String? = nil, cause_text : String? = nil)
        super(message, cause_text)
      end
    end

    # A loop_control: keyword that raised. It fails the task where a loop
    # source failure does, before any item runs.
    class LoopControlKeywordError < LoopLookupError
      getter keyword : String

      def initialize(@keyword : String, message : String?)
        super("Error processing keyword '#{@keyword}': #{message}")
      end
    end

    # A loop_control: keyword whose templated value ansible's conversion
    # refused (pause is the only converted loop_control attribute that is
    # not a string). Its block is the two-link keyword chain.
    class LoopControlConversionError < LoopLookupError
      getter keyword : String
      getter conversion : String

      def initialize(@keyword : String, @conversion : String)
        super(KeywordMessage.bare(@keyword, @conversion))
      end
    end

    # loop_control.loop_var / index_var naming something ansible's
    # validate_variable_name refuses. Raised after post_validate, with its
    # own two-record event chain rather than the keyword conversion shape.
    class LoopControlInvalidNameError < LoopLookupError
      getter keyword : String
      getter name : String

      def initialize(@keyword : String, @name : String)
        super("Invalid '#{@keyword}': Invalid variable name '#{@name}'.")
      end
    end
  end
end
