require "json"
require "./lookups/lookup_failure_origin"
require "./lookup_replay"
require "./keyword_message"
require "./expression_failure"
require "./plugin_failure"
require "./attribute_miss_wording"
require "./variable_substitutor/templated_origin_span"
require "./undefined_variable_error"
require "./variable_substitutor/quote_scan_state"
require "./unsafe_values"
require "./param_sentinels"
require "./template_do_scanner"
require "./template_syntax_error_text"
require "./template_lookup_recursion"
require "./variable_substitutor/expression_read_paths"
require "./variable_substitutor/expression_evaluator"
require "./variable_substitutor/comparison_evaluator"
require "./variable_substitutor/filter_engine"
require "./variable_substitutor/array_slicer"
require "./variable_substitutor/variable_lookup"
require "./variable_substitutor/jinja_renderer"
require "./variable_substitutor/hostvars_context"
require "./timing_profile"

module Krikri
  # OMIT_SENTINEL (the marker a rendered param value is compared against to
  # detect Ansible's `omit` magic variable) moved to param_sentinels.cr, the
  # leaf file the controller-side python filter runner can require - it has to
  # hand `omit` to a custom python filter as ansible's `_OmitType` object
  # (issue #2282).

  # Sentinel a strict `+`/`-` operand resolves to when Ansible 2.19
  # would have produced an UndefinedMarker rather than a value: a
  # method call on a None-valued variable (`nil_var.rstrip(';')` - the
  # NoneType itself coming from a `{% for %}` over an empty list,
  # inofix.yapkg issue #531) never runs, it short-circuits to
  # undefined, so the enclosing operator fails with
  # `can only concatenate list (not "UndefinedMarker") to list` instead
  # of naming NoneType. Same role as OMIT_SENTINEL: a unique marker the
  # combine step must fail on rather than silently string-concatenate.
  UNDEFINED_MARKER_SENTINEL = "\u{E000}undefmarker:"

  # Marker a chain-undefined templated leaf rides inside the template
  # action plugin's variable scope ("'bind_addr' is undefined" wrapped in
  # private-use control characters, see JinjaRenderer#rerender_string_value).
  # Both characters use the same marker namespace as the param-wire
  # sentinels (param_sentinels.cr); authored text containing them is escaped
  # at ingress (issue #3622), so the scope conversion in
  # TemplateActionPlugin decodes the marker without mistaking user text for
  # one.
  UNDEFINED_LEAF_MARKER_OPEN  = "\u{E000}undefleaf:"
  UNDEFINED_LEAF_MARKER_CLOSE = "\u{E001}"

  # Unwraps a marked leaf (its real-Ansible message), nil for any text not
  # marked. Shared with TemplateActionPlugin's engine-scope conversion.
  def self.undefined_leaf_message?(text : String) : String?
    if text.starts_with?(UNDEFINED_LEAF_MARKER_OPEN) && text.ends_with?(UNDEFINED_LEAF_MARKER_CLOSE)
      body = text[UNDEFINED_LEAF_MARKER_OPEN.size..]
      body[0..-UNDEFINED_LEAF_MARKER_CLOSE.size - 1]
    end
  end

  # Raised only from #substitute's `strict:` path (module-arg/param
  # finalization - see #substitute_task_params) when a `{{ }}` span whose
  # ENTIRE content is a plain variable reference (`foo`, `foo.bar`,
  # `foo['bar'][0]` - no filters/operators/function calls) resolves to
  # nothing. Ansible's Jinja2 templating is strict-undefined by
  # default for module-arg rendering and raises in exactly this shape of
  # case ("'foo' is undefined"); this engine otherwise renders a missing
  # lookup as the literal string "undefined" and continues (a deliberate,
  # pervasive leniency used throughout the rest of the templating/
  # conditional-evaluation code, see ConditionalEvaluator's own comments -
  # NOT changed here). Deliberately narrow: only a *bare* reference is
  # checked here, not any expression using a filter/function/operator -
  # those still go through the lenient evaluator regardless of `strict:`,
  # since this hand-rolled evaluator's own known syntax-coverage gaps
  # (documented throughout expression_evaluator.cr) already fall back to
  # the same "undefined" sentinel for reasons that have nothing to do
  # with the variable genuinely being undefined, and conflating the two
  # would turn an evaluator limitation into a spurious task failure.
  # A `lookup('template', ...)` file that READS a variable nothing
  # defines. ansible-core's template lookup renders through its strict
  # `_engine.template`, so the miss fails the calling task and the
  # resulting "caused by" stanza's Origin is the template FILE itself
  # (path alone, no line/column - live-verified vs 2.21.6), not the
  # calling task param. Carries that path so the failure-chain display
  # can point there.
  # A lookup()/query() with an undefined term yields ansible's undefined
  # marker (issue #3576); a consumer that encounters it fails the task. Its
  # own subclass lets the conditional evaluator turn it into its conditional
  # error class without reclassifying unrelated undefined-variable errors.
  class LookupUndefinedMarkerError < UndefinedVariableError
  end

  class TemplateRenderUndefinedError < UndefinedVariableError
    getter template_path : String

    def initialize(message : String, @template_path : String, blamed_name : String? = nil)
      super(message, blamed_name)
    end
  end

  # A lookup('template') render failure that real Ansible surfaces as a
  # task failure rather than degrading to None: a macro called without a
  # required parameter, or another unhandled engine TemplateError when
  # rendering the looked-up file. Shares TemplateRenderUndefinedError's
  # template-path Origin chain so the innermost "caused by" stanza points
  # at the template FILE (compare WS-032 vs 2.21.6).
  class TemplateLookupRenderError < TemplateRenderUndefinedError
  end

  # A FILTER plugin's failure whose own Python exception carried the
  # offending value as its `obj` (ansible's validate_arg_type does), so
  # real's chain ends with an Origin-less record holding that value instead
  # of stopping at the plugin wrapper. Carries the rendered record - the
  # cause line plus its `Origin: <unknown>` block - so the chain display
  # does not need the value back (issue #2487).
  class FilterPluginCauseError < UndefinedVariableError
    getter cause_record : String

    def initialize(message : String, @cause_record : String)
      super(message)
    end
  end

  # A TEST plugin failure whose exception carried an offending value as its
  # `obj` (regex's rejected match_type): the chain ends with that Origin
  # record, same as FilterPluginCauseError.
  class TestPluginCauseError < UndefinedVariableError
    getter cause_record : String

    def initialize(message : String, @cause_record : String)
      super(message)
    end
  end

  # A LOOKUP plugin failure whose wrapped exception ansible's chain shows
  # as its own innermost stanza: ini's rejected `type` value raises the
  # option error from set_option, so real's msg keeps only the first
  # sentence while the last stanza adds its "Valid values are" tail
  # (issue #2748).
  class LookupPluginCauseError < UndefinedVariableError
    getter cause_record : String

    def initialize(message : String, @cause_record : String)
      super(message)
    end
  end

  # A task KEYWORD whose post-validation fails: ansible-core templates
  # every keyword of a task before its module runs and words the failure
  # "Task failed: Error processing keyword '<kw>': <conversion>". This is
  # the ONE builder of that wording, so the keyword call sites
  # (become/become_user/become_flags, environment, ignore_errors, no_log,
  # retries/delay, a block name, a connection variable) cannot drift
  # apart from each other or from ansible - #2471's
  # `ignore_errors: "{{ kubernetes_apt_ignore_key_error }}"` was the
  # seventh site to spell it out inline. Carries the pieces so the
  # failure result can build Ansible's own [ERROR] chain (each link
  # Origin'd separately) instead of re-parsing them out of the collapsed
  # brief, where a value containing a quote would make the parse
  # unreliable.
  class TaskKeywordError < UndefinedVariableError
    getter keyword : String
    getter conversion : String
    # The [ERROR] chain's middle link Origin for a keyword whose VALUE
    # does not live in the task's own source - only a block's `name:`
    # needs it today (see BlockNameKeywordError).
    getter keyword_origin : String?
    # A plugin that raised inside the keyword has no conversion to show, so
    # its chain collapses like a direct undefined name's does.
    property? plugin_failure : Bool = false

    def initialize(@keyword : String, conversion : String? = "", @keyword_origin : String? = nil, blamed_name : String? = nil)
      @conversion = conversion || ""
      super(TaskKeywordError.message_for(@keyword, @conversion), blamed_name)
    end

    def self.message_for(keyword : String, conversion : String?) : String
      KeywordMessage.brief(keyword, conversion)
    end
  end

  # A failure inside `environment:`. *failed_value* is the unrendered text of
  # the entry (or string layer) that raised, so the chain can point at it.
  class EnvironmentKeywordError < TaskKeywordError
    getter failed_key : String?
    getter failed_value : String

    def initialize(conversion : String?, @failed_key : String?, @failed_value : String, blamed_name : String? = nil)
      super("environment", conversion, blamed_name: blamed_name)
    end
  end

  # A task KEYWORD's rendered value that ansible's boolean() refuses
  # (`become: "{{ ansible_user_id }}"` resolving to a username - issue
  # #143). Same shape and purpose as TaskKeywordError: carries the
  # keyword and the rendered value so the failure result can build
  # Ansible's own three-link [ERROR] chain.
  class KeywordBooleanError < TaskKeywordError
    getter rendered : String

    def initialize(@keyword : String, @rendered : String)
      super(@keyword, KeywordMessage.conversion("'#{@rendered}'", "bool"))
    end
  end

  # A task KEYWORD's rendered value that ansible's int() conversion refuses
  # (`retries: "{{ 'abc' }}"` - issue #694). Same shape and purpose as
  # KeywordBooleanError.
  class KeywordIntError < TaskKeywordError
    def initialize(@keyword : String, rendered : String)
      super(@keyword, KeywordMessage.conversion("'#{rendered}'", "int"))
    end
  end

  # Same conversion failure, but the caller already holds the value's
  # Python repr (`port:` goes through Base._get_validated_value, whose
  # message is `The value {value!r} could not be converted to 'int'.`):
  # a refused string keeps its quotes, a float or list does not.
  class KeywordIntReprError < TaskKeywordError
    def initialize(keyword : String, value_repr : String)
      super(keyword, KeywordMessage.conversion(value_repr, "int"))
    end
  end

  # A tag item real's Task.post_validate refuses because Taggable.tags is
  # listof=(str, int) (`tags: [1.5]`, `tags: [2026-01-02]` - issue #3625):
  # the middle chain link carries Origin: <unknown> plus the effective tag
  # list's Python repr, and the innermost link points at the offending item.
  class TagsKeywordError < TaskKeywordError
    getter tags_repr : String
    getter item_origin : String?

    def initialize(tag_type : String, @tags_repr : String, @item_origin : String?)
      super("tags", "Keyword 'tags' items must be of type 'str' or 'int', not '#{tag_type}'.")
    end
  end

  # A LITERAL bool keyword value ansible's boolean(strict=True) refuses
  # (`ignore_errors: maybe`, `no_log: 2`). Unlike KeywordBooleanError's
  # rendered values, the caller holds the value's Python repr, because
  # real's message goes through Base._get_validated_value's `{value!r}`:
  # `ignore_errors: 2` prints a bare 2 and `ignore_errors: maybe` keeps
  # its quotes.
  class KeywordBoolReprError < TaskKeywordError
    def initialize(keyword : String, value_repr : String)
      super(keyword, KeywordMessage.conversion(value_repr, "bool"))
    end
  end

  # `no_log:` given a literal value ansible's boolean() refuses. It is the
  # same conversion failure as KeywordBoolReprError, but real's
  # update_result_no_log post-validates no_log SEPARATELY while a result
  # is being recorded: the conversion failure prints as the "Invalid
  # no_log value for task, output will be masked" WARNING and the result
  # itself is masked, and only then does the task's own post_validate
  # fail it. Its own class lets the failure builder keep both shapes.
  class NoLogKeywordError < KeywordBoolReprError
    def initialize(value_repr : String)
      super("no_log", value_repr)
    end
  end

  # `debugger:` given a literal value outside real's fixed choice list.
  # _post_validate_debugger raises an AnsibleParserError with
  # obj=self.get_ds(), so the chain's innermost link points at the TASK's
  # own mapping rather than at the keyword's value (the middle link).
  # The enumeration is a Python frozenset, whose iteration order is
  # randomized per real process - no two real runs agree on it - so this
  # renders one fixed order.
  class KeywordChoicesError < TaskKeywordError
    def initialize(@keyword : String, rendered : String, choosing : String)
      super(@keyword, "'#{rendered}' is not a valid value for #{@keyword}. Must be one of #{choosing}")
    end
  end

  # A BLOCK's `name:` keyword failing its strict template with an
  # undefined variable at child-execution time. Carries the ENCLOSING
  # block's `name:` VALUE origin (the child's own file has no `name:` for
  # that block) so the failure result can build Ansible's three-link
  # keyword chain with the middle link Origin'd at the block's own line -
  # ansible-core 2.19 fails the child at the keyword level, not as a
  # "Finalization of task args" failure.
  class BlockNameKeywordError < TaskKeywordError
    def initialize(conversion : String, keyword_origin : String?, blamed_name : String? = nil)
      super("name", conversion, keyword_origin, blamed_name)
    end
  end

  # A task whose become is enabled and whose `ansible_become_method` var
  # renders to None/empty: real's become_loader refuses an empty plugin
  # name (ValueError in PluginLoader.get_with_context), which the task
  # books as the fatal "Task failed: A non-empty plugin name is
  # required." - raised before any module runs (issue #395:
  # adarnimrod.openbsd-bootstrap exports that var from vars/main.yml, so
  # even the play's implicit Gathering Facts task dies on it). Subclasses
  # UndefinedVariableError so every existing resolve_task_become rescue
  # site books it as the task failure it is, unchanged.
  class BecomeMethodError < UndefinedVariableError
  end

  # A task's connection VARIABLE (`ansible_password` and its aliases)
  # failing the strict template ansible applies to every PlayContext
  # keyword before a task runs: real raises "Error processing keyword
  # 'password': '<var>' is undefined" and points the chain's inner link at
  # the variable's own definition (issue #1419,
  # jedimt.authorized_keys' `ansible_password: "{{ vault_ansible_password }}"`
  # in vars/main.yml). Carries the pieces so the failure result can build
  # that two-link chain instead of re-parsing the collapsed brief.
  class ConnectionKeywordError < TaskKeywordError
    getter origin : String?

    def initialize(keyword : String, conversion : String, @origin : String?, blamed_name : String? = nil)
      super(keyword, conversion, nil, blamed_name)
    end
  end

  # A connection-plugin SETTING that real refuses when it loads the plugin -
  # not a keyword conversion. Two shapes exist (live-verified vs 2.21.6,
  # issue #2877):
  #
  #   * `ansible_ssh_transfer_method: weird` on an ssh connection: the
  #     option's `choices` check raises with a help_text, so real prints
  #     "Task failed: Invalid value ... plugin." plus a caused-by segment
  #     carrying "Valid values are: sftp, scp, piped, smart".
  #   * `ansible_become_method: nosuch` with become enabled: loading the
  #     become plugin fails, and the block is the single collapsed
  #     "Task failed: Invalid become method ..." segment.
  #
  # The message is the fatal msg's own collapsed brief; the block pieces
  # ride along so the display can build real's chain.
  class ConnectionPluginOptionError < UndefinedVariableError
    getter detail : String
    getter help_text : String?

    def initialize(@detail : String, @help_text : String? = nil)
      super("Task failed: #{detail}")
    end
  end

  # A Python list-method call's runtime failure ("'z' is not in list",
  # "pop from empty list", ...) surfacing through a STRICT render: real
  # 2.21.6 words the when:-side failure "Task failed: A 'when' expression
  # failed: Error rendering expression: <msg>" (2.19.11 printed it bare;
  # live-verified vs 2.21.6 on `when: lst.index('z') == 1`) and the
  # task-NAME marker shows the bare message. Separate from
  # UndefinedVariableError so the boundaries can prefix it differently.
  class RenderExpressionError < Exception
    # The token whose failure the expression rendered (see
    # UndefinedVariableError#blamed_name); nil when the engine does not
    # expose one (#3476).
    property blamed_name : String?

    def initialize(message : String, @blamed_name : String? = nil)
      super(message)
    end
  end

  # The strict +/- operand failure: raised by ExpressionEvaluator's `+`/
  # `-` combining (combine_plus/combine_minus) and their operand resolver
  # (resolve_plus_operand, strict mode) when an operand is genuinely
  # undefined, a defined-null (None), the `omit` sentinel, or a container
  # on the wrong side of a concatenation - every class Ansible's
  # own templating hard-fails the task on (live-verified against 2.21.6;
  # originally captured on 2.19.11:
  # `unsupported operand type(s) for +: 'NoneType' and 'str'`,
  # `can only concatenate list (not "int") to list`, `'missing_var' is
  # undefined`, `_OmitType` operand). Subclasses UndefinedVariableError so
  # every existing rescue site that treats a strict-undefined as a task
  # failure handles it unchanged - it IS a strict-templating failure, just
  # the operand-type branch of it, and it lets the +/- strictness check
  # re-raise its OWN verdict through the conservative validation gate
  # (which swallows every OTHER internal raise as "cannot validate").
  class PlusMinusOperandError < UndefinedVariableError
    # Real ansible-core 2.21.6 wraps an operator TypeError ("unsupported
    # operand type(s) for +: 'NoneType' and 'str'", "can only concatenate
    # str (not \"NoneType\") to str", "bad operand type for unary -") as
    # "Error rendering template: <msg>" (or, on a when: side, "A 'when'
    # expression failed: Error rendering expression: <msg>") everywhere it
    # surfaces, but leaves a genuinely undefined NAME bare ("'x' is
    # undefined"). The same class carries both shapes, so the display
    # sites ask this instead of guessing from the call path.
    def operand_type_failure? : Bool
      self.class.operand_type_message?(message.to_s)
    end

    # The message-shape twin of #operand_type_failure? for call sites that
    # hold only the TEXT of a failure: a conditional's strict probe converts
    # the engine's error into its message, so a template render that died on
    # an operand TypeError arrives as a plain string (issue #1822,
    # inofix.yapkg's `yapkg_names` value under `when: yapkg_names is
    # iterable`).
    def self.operand_type_message?(message : String) : Bool
      # `cannot fit ...` is CPython's repeat-overflow OverflowError; in a template it rides the same
      # "Error rendering template:" wrapper as the operator TypeErrors (issue #3529, live-verified vs 2.21.6).
      message.starts_with?("cannot fit '") ||
        message.starts_with?("can't multiply sequence") ||
        message.starts_with?("%d format:") ||
        message.matches?(/\A(unsupported operand type\(s\) for |can only concatenate |bad operand type for unary |argument of type )/) ||
        message.includes?("not enough arguments for format string") ||
        message.includes?("not all arguments converted during string formatting") ||
        zero_division_message?(message)
    end

    # CPython's ZeroDivisionError messages for `/`, `//` and `%` by zero.
    # They ride the same "Error rendering template: <msg>" wrapper the
    # operator TypeError family uses (live-verified vs 2.21.6, OT-012).
    def self.zero_division_message?(message : String) : Bool
      message.in?("division by zero", "float division by zero",
        "integer division or modulo by zero", "float floor division by zero",
        "integer modulo by zero", "float modulo by zero")
    end

    def template_text : String
      operand_type_failure? ? "#{TEMPLATE_RENDER_FAILURE_PREFIX}#{message}" : message.to_s
    end

    # A `+`/`-` between mismatched operand types can also surface from
    # krikri-jinja's own evaluator (its "unsupported operands for +: Nil
    # and Int64" TemplateError) when the expression falls through to the
    # engine - e.g. the `+` sits inside a dict literal handed to a filter
    # (sansible.aws_volume's `tags: "{{ ... | combine({...}) }}"`). Real
    # ansible-core 2.21.6 words that failure in Python's TypeError shape
    # (live-verified; originally captured on 2.19.11), so translate the
    # engine's raw message onto a PlusMinusOperandError
    # when the shape is recognized; nil leaves the engine's own wording
    # alone rather than guessing (string/list concatenation uses a
    # different Python message that is not verified here).
    #
    # *tagged_scalars* mirrors where the operands came from: a play/role var's
    # int reads back as Python's `_AnsibleTaggedInt` here, while a literal one
    # (a `{% set %}` target included) is a plain `int` - real ansible reports
    # `{% set x = 1 %}{{ x + 'a' }}` as "'int' and 'str'" and only the
    # variable-held operand tagged (live-verified vs 2.21.6, issue #2808). The
    # block-tag render path cannot see that provenance, so it asks for the
    # untagged spelling its sibling hand-rolled evaluator already produces.
    def self.from_engine_message(raw : String, tagged_scalars : Bool = true) : PlusMinusOperandError?
      if match = raw.match(/\Aunsupported operands for ([+\-*]): (.+?) and (.+)\z/)
        op, left, right = match[1], match[2], match[3]
        return nil unless op == "+" || op == "-"
        return nil if left == "String" || left.starts_with?("Array(")
        left_type = python_operand_type(left, tagged_scalars)
        right_type = python_operand_type(right, tagged_scalars)
        return nil unless left_type && right_type
        return PlusMinusOperandError.new("unsupported operand type(s) for #{op}: '#{left_type}' and '#{right_type}'")
      end
      if match = raw.match(/\Aunsupported operand type\(s\) for ([+\-*]): '([^']+)' and '([^']+)'\z/)
        op, left, right = match[1], match[2], match[3]
        return nil unless op == "+" || op == "-"
        left_type = python_operand_type(left, tagged_scalars)
        right_type = python_operand_type(right, tagged_scalars)
        return nil unless left_type && right_type
        return PlusMinusOperandError.new("unsupported operand type(s) for #{op}: '#{left_type}' and '#{right_type}'")
      end
      if match = raw.match(/\Acan only concatenate (str|list) \(not "([^"]+)"\) to \1\z/)
        left_type = match[1]
        right_type = python_operand_type(match[2], tagged_scalars)
        return nil unless right_type
        return PlusMinusOperandError.new(%(can only concatenate #{left_type} (not "#{right_type}") to #{left_type}))
      end
      nil
    end

    # Module-arg ints arrive natively tagged in ansible-core 2.19
    # (_AnsibleTaggedInt), hence the int mapping (param_sentinels.cr).
    private def self.python_operand_type(klass : String, tagged_scalars : Bool = true)
      case klass.split('(').first
      when "Nil", "NoneType" then "NoneType"
      when "Bool", "bool"    then "bool"
      when "Int64", "Int32", "int"
        tagged_scalars ? "_AnsibleTaggedInt" : "int"
      when "Float64", "float"
        tagged_scalars ? "_AnsibleTaggedFloat" : "float"
      when "String", "str", "Markup" then "str"
      when "Array", "list"           then "list"
      when "Hash", "dict"            then "dict"
      when "tuple"                   then "tuple"
      when "_OmitType"               then "_OmitType"
      end
    end
  end

  # Raised by the first_found lookup (ExpressionEvaluator's
  # #evaluate_first_found) when no candidate file exists and the lookup's
  # own `skip:` param is not true - Ansible's own failure for that
  # shape ("The lookup plugin 'first_found' failed: No file was found when
  # using first_found.", verified live against 2.19.4), NOT the "undefined"
  # sentinel string the code path used to return (which became "include_
  # vars: file not found: undefined" at the include_vars: consumer).
  class FirstFoundLookupError < ExpressionFailure
    include LookupFailureOrigin
  end

  # Raised by the pipe lookup (ExpressionEvaluator's #lookup_pipe) when
  # the command exits non-zero - Ansible's own failure for that
  # shape ("The lookup plugin 'pipe' failed: lookup_plugin.pipe(<cmd>)
  # returned <rc>.", verified live against 2.19.4), NOT the "undefined"
  # sentinel string the code path used to return (which ajeleznov.
  # manage-known-hosts's `lookup('pipe', 'ssh-keyscan ...')` then fed to
  # the known_hosts module as a literal "undefined" key, letting the
  # play run seven tasks past Ansible's hard stop). Ansible
  # raises regardless of how much stdout the command already produced.
  class PipeLookupError < ExpressionFailure
    include LookupFailureOrigin
  end

  # Raised by a lookup plugin that RAN and failed for a reason real
  # ansible never tolerates: `file`/`url` on a path or URL that cannot be
  # read, `url` on an HTTP error response, `random_string` on positional
  # terms. Real fails the enclosing task with the plugin's own message -
  # it never demotes such a value to the undefined sentinel the way a
  # missing VARIABLE reference is demoted - but these sites used to raise
  # a bare `Exception`, which every lenient boundary (JinjaRenderer#render's
  # give-back-the-text fallback, Rerender's rescue arms) treated like any
  # other soft failure: the value became "undefined" text and the task
  # failed on something else entirely, or the exception escaped a
  # conditional's strict probe and killed the whole run with a Crystal
  # stack dump. Found via aalaesar.deploy_ssl_certificate (issue #2240),
  # whose assert: reads a vars/main.yml chain starting at
  # `lookup('file', deployssl_pem_cert_src)` - real reports "Task failed:
  # The lookup plugin 'file' failed: ..." while this engine either
  # reported "'cert_pubkey_fingerprint' is undefined" or crashed.
  class LookupPluginError < ExpressionFailure
    include LookupFailureOrigin

    # The plugin's underlying error when ansible's chain shows it as its own
    # innermost stanza - an ansible-core config-manager rejection such as
    # merge_variables' invalid `override` choice (issue #2799), the same shape
    # ini's rejected `type` reports (issue #2748).
    property cause_record : String?

    # The engine re-wraps a lookup failure as a runtime TemplateError
    # ("line 0: The lookup plugin 'file' failed: ..."), so the lenient
    # boundaries that must NOT swallow one recognize it by wording. A
    # MISSING lookup PLUGIN ("The lookup plugin 'x' was not found.") has
    # its own earlier failure path (PythonLookupRunner::LookupError, with
    # the template action plugin's "Failed to render template:" wrapper
    # pinned by test/integration/template_test.cr), so it is excluded here.
    def self.executed_detail(message : String?) : String?
      text = message.try(&.sub(/\Aline \d+: /, ""))
      return nil unless text
      return nil unless text.starts_with?("The lookup plugin '") && !text.includes?("' was not found.")
      text
    end

    # Rebuild the LookupPluginError for a failure the Jinja engine wrapped
    # in a TemplateError, restoring the cause_record the engine dropped
    # (recorded per fiber by KrikriJinjaLookups) before falling back to the
    # config-manager rejection shape (issue #3630).
    def self.from_engine_error(detail : String) : LookupPluginError
      error = new(detail)
      error.cause_record = PythonLookupRunner::LookupError.take_engine_cause ||
                           MergeVariablesLookup.config_cause_record(detail)
      error
    end
  end

  # Conservative "pure variable reference" shape - letters/digits/
  # underscore, `.field` and `[0]`/`['key']` access only. No spaces,
  # pipes, parens, quotes outside of a bracket index, or keywords - those
  # all indicate a real expression, not a plain lookup, and stay on the
  # lenient path.
  REGEX_BARE_VAR_REF = /\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:-?\d+|'[^']*'|"[^"]*")\])*\z/

  # The only filters Ansible lets a genuinely UNDEFINED value reach
  # without failing the task. Everything else in Jinja2/Ansible raises on
  # `AnsibleUndefined` - differentialed against the local ansible-core
  # 2.19.4 with `msg: "{{ nope | <filter> }}"` over 24 filters
  # (dict2items, items2dict, list, first, join, length, string, bool,
  # int, ternary, flatten, map, select, unique, sort, lower, trim,
  # to_json, combine, count, min, mandatory all FAIL; only these three
  # succeed), so a tolerant ALLOWLIST is the accurate model here, not a
  # denylist of the handful of filters a benchmark round happened to hit.
  # attr belongs here too: it trips the marker through getattr_static but
  # reports it only when the result is consumed, so `nope | attr('x') |
  # default('y')` answers 'y' and `... is defined` answers False while a
  # bare `{{ nope | attr('x') }}` fails "'nope' is undefined"
  # (live-verified vs 2.21.6, issue #2768).
  UNDEFINED_TOLERANT_FILTERS = Set{"default", "d", "type_debug", "attr"}

  # Same identifier-class regex as REGEX_BARE_VAR_REF but anchored for
  # substring matches inside `{% %}` block-tag conditions. The full
  # anchor isn't right for the block-tag use - we need to find every
  # bare reference in the condition, not just ones that span the
  # whole string.
  SCAN_STRICT_BLOCK_TAG_REF = /\b([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:-?\d+|'[^']*'|"[^"]*")\])*)\b/

  # Jinja keywords and tests - identifiers the `{% %}` block-tag
  # strict scan must NEVER flag, even when they appear in a
  # `{% if %}` condition. Includes the basic block keywords
  # (`if`/`else`/`endif`/etc.), the boolean operators (`and`/`or`/
  # `not`/`in`/`is`), the constant literals (`true`/`false`/`none`),
  # the Jinja2 test names that follow `is` (`is defined`, `is
  # mapping`, `is failed`, `is iterable`, etc.), and Ansible's
  # task-result tests (`is changed`/`is failed`/`is success`/etc.).
  # Tuned against the round-194 andrewrothstein.openjdk
  # openjdk_app==`<literal>` shape; `is defined`/`is failed` are
  # the common two that need not flag. `omit` is Ansible's own magic
  # bareword sentinel ("drop this parameter entirely"), never a
  # variable anyone sets - a strict scan flagging it (Stouts.openvpn's
  # own `{{ ansible_lsb.codename | default(omit) }}` candidate, where
  # the scan of the task's raw `vars:` params recursed into
  # `default(omit)`'s ARGUMENT and raised "'omit' is undefined" there)
  # fails a task Ansible runs.
  SCAN_STRICT_BLOCK_TAG_KEYWORDS = Set{
    "if", "elif", "else", "endif", "for", "endfor",
    "set", "endset", "include", "extends", "block",
    "endblock", "macro", "endmacro", "filter", "endfilter",
    "call", "endcall", "in", "is", "not", "and", "or",
    "true", "false", "none",
    # Jinja2/Ansible accept the capitalized literal forms too; missing
    # them made the strict scan treat bare `False`/`True`/`None` inside a
    # block tag as a variable lookup and fail it (issue #130:
    # `default(False)` raising "'False' is undefined").
    "True", "False", "None",
    "recursive", "loop", "self",
    "super", "caller", "args", "kwargs", "varargs",
    "import", "from", "as", "with", "without",
    "scoped", "endscoped", "autoescape", "endautoescape",
    "raw", "endraw", "do", "enddo",
    "case", "when", "endcase", "default",
    "applymacro", "endapplymacro",
    "defined", "undefined", "divisibleby",
    "even", "odd", "mapping", "sequence", "number",
    "string", "boolean", "integer", "float",
    "iterable", "callable", "sameas", "lower", "upper",
    "eq", "ne", "lt", "le", "gt", "ge",
    "failed", "changed", "succeeded", "success", "skipped", "reachable",
    "omit",
    # `undef` is a Jinja GLOBAL (registered on the shared engine, see
    # krikri_jinja_filters.cr), never a variable: `{% set x = undef %}`
    # binds the function object itself, which real keeps until the render
    # finalizes it (issue #2815). Scanning it as a missing name failed
    # such a tag with "'undef' is undefined" before the render even ran.
    "undef",
  }

  # Jinja2/Ansible built-in filter names - a filter invocation never
  # means "look up this identifier as a var". The same allowlist
  # shape as UNDEFINED_TOLERANT_FILTERS but more complete (the
  # tolerant set is only the subset of filters that pass undefined
  # through; this one is the set of filter NAMES the strict
  # block-tag scan must not treat as a var). Includes the
  # `ansible.builtin.X` collection-prefixed forms used in real
  # playbooks (`ansible.builtin.default`, etc.) - stripped of
  # the prefix by the bare-ref regex's own `\.` step, but only if
  # the form is a filter invocation; bare `ansible.builtin.foo` is
  # still a var lookup, so the whole allowlist is needed either
  # way.
  SCAN_STRICT_BLOCK_TAG_BUILTIN_FILTERS = Set{
    "abs", "attr", "batch", "capitalize", "center", "count", "d",
    "default", "dictsort", "e", "escape", "escapejs", "filesizeformat",
    "first", "float", "forceescape", "format", "groupby", "indent",
    "int", "items", "join", "last", "length", "list", "lower",
    "map", "max", "min", "pprint", "random", "reject", "rejectattr",
    "replace", "reverse", "round", "safe", "select", "selectattr",
    "slice", "sort", "string", "striptags", "sum", "title", "tojson",
    "trim", "truncate", "unique", "upper", "urlencode", "urlize",
    "wordcount", "wordwrap", "xmlattr", "as_json", "as_yaml",
    "b64decode", "b64encode", "sha1", "sha256", "md5", "flatten",
    "combine", "items2dict", "dict2items", "to_datetime", "from_json",
    "from_yaml", "to_yaml", "to_nice_yaml", "to_nice_json", "from_csv",
    "regex_search", "regex_findall", "regex_replace", "product",
    "log", "permutations", "combinations", "extract", "type_debug",
    "shuffle", "comment", "password_hash", "b32decode",
    "b32encode", "human_readable", "human_to_bytes", "to_bytes",
    "subelements", "start_with", "end_with", "match", "search",
    # ipwrap, and the whole bare ipaddr family (ipaddr/ipv4/ipv6/
    # ipsubnet/ipmath/next_nth_usable/...), deliberately absent: the
    # ansible.netcommon release krikri pins (8.1.0) ships no ipaddr plugin
    # and no redirect to ansible.utils, so the strict scan reports
    # "No filter named" like ansible-core does (issues #134, #335 and
    # #2064 - bertvv.bind's template only rendered bare ipaddr because a
    # NEWER netcommon redirects it). The ansible.netcommon FQCN spellings
    # of the three redirecting names are just as absent (issue #2499).
    "bool", "checksum", "shorthash", "hash",
    "mandatory", "match_regex", "search_regex", "ternary",
  }

  def self.templated_text?(raw : String) : Bool
    raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
  end

  # The name of one `| filter(...)` chain step, with the `ansible.builtin.`
  # prefix stripped and call arguments dropped.
  private def self.filter_step_name(step : String) : String
    text = step.strip.lchop("ansible.builtin.")
    paren = text.index('(')
    (paren ? text[0, paren] : text).strip
  end

  # Whether *expr* (a filter chain) pipes its source through the named
  # filter FIRST - shared shape logic with
  # #undefined_tolerant_first_filter?.
  def self.chain_first_filter?(expr : String, name : String) : Bool
    return false unless expr.includes?('|')
    parts = VariableSubstitutor::FilterEngine.split_chain(expr)
    return false unless parts.size >= 2
    filter_step_name(parts[1]) == name
  end

  # Whether *operand* is a quoted STRING LITERAL written directly in the
  # expression (`'10'`, `"10"`) rather than a variable reference. Jinja
  # builds a plain Python str for a literal, so ansible's TypeError names
  # it 'str'; only a value READ from a yaml document carries the loader's
  # tag and reports '_AnsibleTaggedStr' (live-verified vs 2.21.6:
  # `when: "'10' >= 1"` says 'str' while `v: "10"` from vars says
  # '_AnsibleTaggedStr'). The scan is escape-aware, so an escaped quote
  # inside a literal (`'a\'b'`) neither ends it early nor hides that the
  # final quote is the real closing quote.
  def self.python_string_literal_operand?(operand : String) : Bool
    text = operand.strip
    return false if text.size < 2
    quote = text[0]
    return false unless quote == '\'' || quote == '"'
    return false unless text[-1] == quote
    state = VariableSubstitutor::QuoteScanState.new
    state.enter(quote)
    index = 1
    while index < text.size - 1
      return false unless state.feed(text[index])
      index += 1
    end
    !state.escaped?
  end

  # The head of ansible-core's mandatory filter-plugin failure text, as the
  # finalization chain words it (see #mandatory_message for the full text).
  MANDATORY_FAILED_PREFIX = PluginFailure.message("filter", "ansible.builtin.mandatory", "")

  # mandatory's failure text: Ansible's filter plugin raises to_text(msg)
  # for ANY non-None msg argument - `false` is a MESSAGE ("False"), not an
  # absent one (issue #3845's engine-side twin in krikri_jinja_filters.cr) -
  # and the msg argument is EVALUATED as a Jinja expression first, like real
  # Jinja evaluates filter arguments (issue #3852): `mandatory(false)` fails
  # with "False", `mandatory(msg_var)` with the variable's value and
  # `mandatory('')` with AnsibleError.__init__'s empty-message fallback. A
  # msg the filter was not given - or one that cannot be evaluated - keeps
  # the default "Mandatory variable 'X' not defined." wording spelling the
  # UNDEFINED variable's name with Python's !r (a name holding a single
  # quote gets double quotes, issue #3849, live-verified vs 2.21.6). The
  # keyword spelling `mandatory(msg='custom')` is the same argument to
  # Python, so the `msg=` prefix is not part of the message (issue #2771,
  # live-verified vs 2.21.6).
  private def self.mandatory_message(chain : String, undefined_name : String, vars : Hash(String, JSON::Any)) : String
    if (m = chain.match(/mandatory\((.*)\)\s*\z/m)) && !m[1].strip.empty?
      arg = m[1].strip
      if (keyword = arg.match(/\Amsg\s*=\s*(.*)\z/m))
        arg = keyword[1].strip
      end
      if (msg = evaluate_mandatory_msg_arg(arg, vars)) && !msg.raw.nil?
        text = case raw = msg.raw
               when String then raw
               else             PythonRepr.str(msg)
               end
        return text.empty? ? "Unexpected AnsibleTemplatePluginError error." : text
      end
    end
    "Mandatory variable #{PythonRepr.string(undefined_name)} not defined."
  end

  # The msg argument evaluated the way Jinja evaluates a filter argument
  # (issue #3852): the engine parses and evaluates the argument text against
  # the same vars, so `mandatory(false)` reaches the message as Python's
  # False and `mandatory(msg_var)` as the variable's value. An argument that
  # cannot be evaluated - an undefined name, a raising expression - yields
  # nil, which keeps the default wording above.
  private def self.evaluate_mandatory_msg_arg(arg : String, vars : Hash(String, JSON::Any)) : JSON::Any?
    VariableSubstitutor::JinjaRenderer.new(vars).evaluate_value!(arg)
  rescue KrikriJinja::TemplateError
    nil
  end

  # The ONE constructor for a `| mandatory` filter-plugin failure, for every
  # caller that has to word it without running the filter itself (the
  # engine's own registration raises it directly when the strict undefined
  # actually reaches the filter). Both halves of the text come from here so
  # the wrapper and the quoted name can never drift apart. The quoted name
  # is the failing chain STEP, not the whole source (issue #2411).
  def self.mandatory_filter_error(chain : String, vars : Hash(String, JSON::Any)) : Krikri::FilterPluginError
    detail = mandatory_message(chain, mandatory_undefined_name(chain, vars), vars)
    Krikri::FilterPluginError.new(MANDATORY_FAILED_PREFIX + detail, detail)
  end

  # The name ansible's mandatory plugin quotes, which is jinja2's: the
  # UNDEFINED value it was handed carries the name of the chain STEP that
  # missed, so `src.owner` and `src['owner']` both report "owner", `lst[3]`
  # reports "3", and a chain whose ROOT is set nowhere keeps that root's
  # name (`nothere.owner` reports "nothere") - live-verified vs 2.21.6 for
  # every one of those shapes.
  private def self.mandatory_undefined_name(chain : String, vars : Hash(String, JSON::Any)) : String
    source = VariableSubstitutor::FilterEngine.split_chain(chain)[0]?.try(&.strip)
    source ||= chain.strip
    failing_chain_step_name(source, vars) || source
  end

  CHAIN_STEP_RE = /\.([A-Za-z_][A-Za-z0-9_]*)|\[\s*(?:'([^']*)'|"([^"]*)"|(-?\d+))\s*\]/

  # The name of the first chain step whose lookup misses, walked prefix by
  # prefix so a DEFINED container's missing attribute/key is reported by its
  # own name and an absent root by the root's. nil when the whole reference
  # resolves.
  def self.failing_chain_step_name(source : String, vars : Hash(String, JSON::Any)) : String?
    root = source[/\A[A-Za-z_][A-Za-z0-9_]*/]? || return nil
    lookup = VariableSubstitutor::VariableLookup.new(vars)
    return root unless lookup.resolve(root)
    source.scan(CHAIN_STEP_RE) do |step|
      step_name = step[1]? || step[2]? || step[3]? || step[4]?
      next unless step_name
      return step_name unless lookup.resolve(source[0, step.end(0)])
    end
    nil
  end

  # The same failure recovered from an engine TemplateError's message: a
  # strict evaluation of a VARIABLE's own value re-raises the resolver's
  # FilterPluginError through the engine, which wraps every non-TemplateError
  # raise as a RUNTIME one ("<original text>"). The wrapper's own wording is
  # the only marker left, and it must not be mistaken for a lenient
  # "undefined" verdict (see Krikri.strict_undefined_probe_message).
  def self.mandatory_filter_error_from_wrapped(message : String?) : Krikri::FilterPluginError?
    return nil unless (msg = message)
    return nil unless (start = msg.index(MANDATORY_FAILED_PREFIX))
    text = msg[start..]
    Krikri::FilterPluginError.new(text, text[MANDATORY_FAILED_PREFIX.size..])
  end

  # The ansible-core wording for a FILTER plugin's own runtime TypeError,
  # nil for every other engine message. Two shapes are live-verified:
  # upstream Jinja's do_indent runs `s += newline` before its splitlines
  # pass, so a non-string input (a null role default included) raises
  # Python's "unsupported operand type(s) for +=: 'NoneType' and 'str'",
  # and a keyword do_indent does not take ("indent(width=2,
  # indentfirst=False)" - Jinja 3 dropped the old `indentfirst` name) is
  # rejected by CPython before the body runs. Ansible wraps both as a
  # filter-plugin failure. The engine raises the bare TypeError text and a
  # lookup that already wrapped it passes the full wording back up, so the
  # wrapper is only added once.
  INDENT_FILTER_FAILURE_PREFIX = PluginFailure.message("filter", "ansible.builtin.indent", "")

  def self.filter_plugin_type_error_message(raw : String) : String?
    return raw if raw.starts_with?(INDENT_FILTER_FAILURE_PREFIX)
    # A plugin failure the engine/filter already wrapped keeps its own
    # plugin-failure chain handling (TemplateActionPlugin/when: split the
    # wrapper from a chained cause) - never re-wrap it.
    return nil if raw.starts_with?("The filter plugin '") ||
                  raw.starts_with?("The test plugin '")
    indent_type_error = raw.includes?("unsupported operand type(s) for +=:") ||
                        raw.includes?("do_indent() got an unexpected keyword argument")
    return nil unless indent_type_error
    "#{INDENT_FILTER_FAILURE_PREFIX}#{raw}"
  end

  # ansible-core's wrapper for a failed template RENDER, as opposed to a
  # failed expression evaluation, which it words "Error rendering
  # expression: ". The type-error wordings below build their text from it,
  # so the two families stay distinguishable at a glance.
  TEMPLATE_RENDER_FAILURE_PREFIX = "Error rendering template: "

  # The ONE answer to "given a krikri-jinja render failure's raw message,
  # does ansible-core word it as Python's own TypeError, and with what
  # text?". Python's type rules fire inside the engine in four
  # live-verified shapes, and real reports every one of them as the
  # render's failure - the "Error rendering template: " wrapper (the
  # indent filter's plugin failure carries a different one) around
  # Python's own message - whether the failing render is a `.j2` FILE or a
  # value a template read (live-verified vs 2.21.6, issues #435, #274,
  # #1603 and #2427):
  #
  #   - `{{ null | indent(2) }}` - do_indent's "unsupported operand
  #     type(s) for +=: 'NoneType' and 'str'", which real wraps as "The
  #     filter plugin 'ansible.builtin.indent' failed: ..." (issue #1603);
  #   - a str divided by an int - "unsupported operand type(s) for /:
  #     'str' and 'int'" (issue #435);
  #   - `{% for x in null %}` - "'NoneType' object is not iterable"
  #     (issue #274);
  #   - `{% if 'k' in null %}` - "argument of type 'NoneType' is not
  #     iterable" (issue #2427).
  #
  # nil means this surface cannot state the shape - a Python type name no
  # parity run has pinned for this path - so the caller keeps its generic
  # "Failed to render template" wording rather than claiming behaviour
  # real does not have.
  def self.template_type_error_wording(raw : String) : String?
    if wording = bare_attribute_error_wording(raw)
      return wording
    end
    if msg = filter_plugin_type_error_message(raw)
      return msg
    end
    if PlusMinusOperandError.zero_division_message?(raw)
      return "#{TEMPLATE_RENDER_FAILURE_PREFIX}#{raw}"
    end
    if raw == "unsupported operand for /"
      return "#{TEMPLATE_RENDER_FAILURE_PREFIX}unsupported operand type(s) for /: 'str' and 'int'"
    end
    if raw.matches?(/\A'in <string>' requires string as left operand, not (?:Undefined|StrictUndefined|UndefinedMarker)\z/)
      return "#{TEMPLATE_RENDER_FAILURE_PREFIX}'in <string>' requires string as left operand, not UndefinedMarker"
    end
    if msg = iteration_type_error_wording(raw)
      return msg
    end
    if raw.matches?(/\A(?:unsupported operand type\(s\) for |can only concatenate |bad operand type for unary |cannot fit ')/) &&
       !raw.starts_with?(INDENT_FILTER_FAILURE_PREFIX)
      return "#{TEMPLATE_RENDER_FAILURE_PREFIX}#{raw}"
    end
    nil
  end

  # Structured overload: route by the engine's error kind and operand types
  # instead of re-parsing the message text. Shapes the fields cannot name
  # yet keep the raw-message handling below unchanged.
  def self.template_type_error_wording(error : KrikriJinja::TemplateError) : String?
    if error.kind == KrikriJinja::ErrorKind::Type
      if (types = error.operand_types) && types.size == 1
        label = types[0]
        raw = error.raw_message
        if raw.ends_with?("is not subscriptable")
          shown = label.in?("str", "int", "float", "list", "dict", "tuple") ? AttributeMissWording.short_type_name(label) : label
          return "#{TEMPLATE_RENDER_FAILURE_PREFIX}'#{shown}' object is not subscriptable"
        end
        if raw.starts_with?("argument of type ") && raw.ends_with?("is not iterable")
          shown = iteration_python_name_for_label(label)
          return "#{TEMPLATE_RENDER_FAILURE_PREFIX}argument of type '#{shown}' is not iterable" if shown
        end
      end
    end
    template_type_error_wording(error.raw_message)
  end

  # Python 3.12+ slices are hashable, so a dict lookup with a slice key raises
  # KeyError(slice(...)), which Jinja/ansible surface as a render failure.
  def self.slice_template_error?(error : KrikriJinja::TemplateError) : Bool
    raw = error.raw_message
    error.kind == KrikriJinja::ErrorKind::Runtime &&
      raw.starts_with?("slice(") && raw.ends_with?(')')
  end

  def self.slice_render_error(error : KrikriJinja::TemplateError) : RenderExpressionError
    RenderExpressionError.new(error.raw_message)
  end

  private def self.iteration_python_name_for_label(label : String) : String?
    {
      "NoneType" => "NoneType",
      "bool"     => "bool",
      "int"      => "_AnsibleTaggedInt",
      "float"    => "_AnsibleTaggedFloat",
      "str"      => "str",
    }[label]?
  end

  # do_sort's make_attrgetter AttributeError surfaces bare in real (no plugin wrapper, issue #3529,
  # live-verified vs 2.21.6); the registered sort filter marks that one raise so it stays bare here.
  # Only the marked shape is answered - every other engine message keeps its caller's own handling,
  # including ones carrying bytes no regex here may scan.
  def self.bare_attribute_error_wording(raw : String) : String?
    return nil unless raw.starts_with?("\u0000bare:")
    kind, word = raw[6..].split('|', 2)
    return "object of type '#{kind}' has no attribute #{word}" if kind && word
    nil
  end

  # Both of Python's iteration TypeErrors in ansible-core's wording and
  # with the same "Error rendering template: " wrapper: the `for` shape
  # ("'NoneType' object is not iterable") and the membership shape
  # ("argument of type 'NoneType' is not iterable"). The engine words them
  # with Crystal's class names, so the message is matched on the fully
  # qualified name and mapped by the LAST part.
  private def self.iteration_type_error_wording(raw : String) : String?
    if raw.matches?(/\A'[^']+' object is not iterable\z/) ||
       raw.matches?(/\Aargument of type '[^']+' is not iterable\z/)
      return "#{TEMPLATE_RENDER_FAILURE_PREFIX}#{raw}"
    end
    if match = raw.match(/\A(?:\w+::)*(?<cls>\w+) is not iterable\z/)
      if py_type = iteration_type_error_python_name(match["cls"])
        return "#{TEMPLATE_RENDER_FAILURE_PREFIX}'#{py_type}' object is not iterable"
      end
    end
    if match = raw.match(/\Aargument of type (?:\w+::)*(?<cls>\w+) is not iterable\z/)
      if py_type = iteration_type_error_python_name(match["cls"])
        return "#{TEMPLATE_RENDER_FAILURE_PREFIX}argument of type '#{py_type}' is not iterable"
      end
    end
    nil
  end

  # The Python name of the Crystal class an iteration TypeError names.
  # Only names whose Python correspondence is live-verified for this path
  # get a mapping: None cannot carry a datatag (a role var `x:` reports
  # plain 'NoneType'), bools report plain 'bool', int/float VARS keep their
  # YAML datatags ('_AnsibleTaggedInt' / '_AnsibleTaggedFloat' - the engine
  # carries no tag state today, so a template-local untainted `1.5`
  # iterating is reported as a tagged one too), computed oversized ints
  # arrive here only through the template's own arithmetic (untagged in
  # real: 'int'), and the datetime host objects map to their
  # module-qualified Python names. Everything else (engine-internal
  # Markup/Callable/Loop* - a Python Markup is a str and would NOT fail
  # iteration) declines, keeping the caller's generic render
  # failure wording rather than claiming behavior real does not have.
  private def self.iteration_type_error_python_name(cls : String) : String?
    case cls
    when "Nil"         then "NoneType"
    when "Bool"        then "bool"
    when "Int64"       then "_AnsibleTaggedInt"
    when "Float64"     then "_AnsibleTaggedFloat"
    when "BigIntValue" then "int"
    when "Date"        then "datetime.date"
    when "DateTime"    then "datetime.datetime"
    when "TimeDelta"   then "datetime.timedelta"
    end
  end

  # Returns the offending variable name when *expr* is a filter chain
  # whose SOURCE is a genuinely undefined bare variable reference and
  # whose FIRST filter is not one of UNDEFINED_TOLERANT_FILTERS - the
  # shape Ansible hard-fails - and nil otherwise.
  #
  # Only the FIRST filter is consulted, like Ansible: `x | default([]) |
  # dict2items` is fine (default consumes the undefined), while
  # `x | dict2items | default([])` still fails. Deliberately narrow: the
  # source must be a plain variable reference genuinely absent from
  # *vars* (a straight lookup, no evaluation), so expression-syntax gaps
  # cannot become spurious task failures.
  def self.undefined_filter_chain_source(expr : String, vars : Hash(String, JSON::Any)) : String?
    return nil unless expr.includes?('|')

    parts = VariableSubstitutor::FilterEngine.split_chain(expr)
    return nil unless parts.size >= 2

    source = parts[0].strip
    # Same carve-out as raise_if_strict_undefined: `omit` is a magic
    # bareword, not a variable anyone ever set.
    return nil if source == "omit"
    # Same for the Jinja2 boolean/null literals - `true | bool` is a
    # no-op passthrough of the literal in Ansible, never a variable
    # lookup (round 952063, see JINJA_LITERAL_BAREWORDS).
    return nil if JINJA_LITERAL_BAREWORDS.includes?(source)
    return nil unless source.matches?(REGEX_BARE_VAR_REF)
    return nil if python_method_read?(source, vars)

    filter_name = filter_step_name(parts[1])
    return nil if UNDEFINED_TOLERANT_FILTERS.includes?(filter_name)
    # A marker-propagating filter before a later tolerant one (`x | list |
    # default('zz')`) leaves the fallback reachable, so it is not fatal;
    # mandatory itself raises its plugin error before any later default.
    if filter_name != "mandatory" &&
       parts[2..].any? { |step| UNDEFINED_TOLERANT_FILTERS.includes?(filter_step_name(step)) }
      return nil
    end

    return nil if VariableSubstitutor::VariableLookup.new(vars).resolve(source)
    # Real Ansible imports every `filter_plugins/*.py` file when it COMPILES
    # a filter-bearing template, which happens before evaluation reaches
    # this undefined source - so a role plugin's import-time deprecations
    # print even though the chain aborts before any filter runs. Every
    # raise site below reports the chain's failure instead of rendering it,
    # so none of them would otherwise reach a scan (znerol.wkd's
    # wkd_hash/wkd_dir plugin, issue #1772).
    Krikri::PythonFilterRunner.scan_for_filter_expression(
      expr, vars["playbook_dir"]?.try(&.as_s?)
    )
    source
  end

  # Whether *expr* (a full `{{ }}` span's content, possibly a filter
  # chain) pipes its source through an undefined-TOLERANT filter first
  # (`x | default(y)`, `x | d(y)`, `x | type_debug`) - the shape
  # Ansible's own strict templating never fails, because the tolerant
  # filter consumes the undefined before anything can choke on it.
  # Shared by the strict-undefined checks that probe a chain's ROOT
  # rather than the whole chain (raise_if_strict_undefined's
  # undefined-access branch), so both agree on the tolerant-first-filter
  # rule undefined_filter_chain_source already implements.
  def self.undefined_tolerant_first_filter?(expr : String) : Bool
    return false unless expr.includes?('|')

    parts = VariableSubstitutor::FilterEngine.split_chain(expr)
    return false unless parts.size >= 2

    UNDEFINED_TOLERANT_FILTERS.includes?(filter_step_name(parts[1]))
  end

  # Whether *expr* (a full `{{ }}` span) contains a filter that CONSUMES
  # nothing of an undefined value - Jinja's `default`, or a `select`/
  # `reject` test that only asks whether the value exists - so the span
  # answers where a consuming filter would fail. This is the tolerance
  # Ansible's extract relies on: real only answers a getitem miss with
  # the undefined marker (see FilterEngine::ExtractMissError), so the
  # span's own consumer decides whether the task runs; #2340's
  # certmonitor span tolerates the miss through `select('defined')`
  # while #1966's `| join(',')` consumes it (ansible-core 2.21.6,
  # live-verified both ways). Position in the chain is not checked: a
  # tolerant step ahead of the miss cannot rescue it, and the referee
  # puts the original raise back whenever the strict engine still fails.
  def self.undefined_tolerant_chain?(expr : String) : Bool
    return false unless expr.includes?('|')

    parts = VariableSubstitutor::FilterEngine.split_chain(expr)
    return false unless parts.size >= 2

    parts[1..].any? { |step| undefined_tolerant_step?(step) }
  end

  private def self.undefined_tolerant_step?(step : String) : Bool
    name_and_args = step.strip.lchop("ansible.builtin.")
    paren = name_and_args.index('(')
    name = filter_step_name(step)
    return true if UNDEFINED_TOLERANT_FILTERS.includes?(name)
    # `select()`/`reject()` with no test name is a bare truthiness check,
    # which an undefined value fails like anything else consumes it.
    return false unless name.in?("select", "reject") && paren
    test = name_and_args[paren + 1..]
    test = test.split(/[\s,)]/, 2)[0]?.to_s.strip
    test.in?("'defined'", "\"defined\"", "'undefined'", "\"undefined\"")
  end

  # First filters whose `when:` result over a stored Undefined is
  # byte-identical to ansible-core 2.21.6's. Extend only with a live
  # comparison: `mandatory`, `basename`, `split` or `combine` fail there.
  UNDEFINED_CONSUMING_FILTERS = Set{
    "bool", "capitalize", "count", "flatten", "hash", "join", "length",
    "list", "map", "password_hash", "replace", "reverse", "select", "sort",
    "string", "sum", "ternary", "trim", "union", "unique", "upper",
    "urlencode",
  }

  # The nested-undefined companion to undefined_filter_chain_source:
  # *expr* is a filter chain whose head IS a defined bare variable, but
  # whose stored VALUE is itself unrendered Jinja that bottoms out at a
  # name set nowhere (`php_fpm_site_errorlog: "/home/{{ system_user }}/
  # logs/x.log"` with `system_user` never defined - inmotionhosting.php_fpm,
  # round 82024). Ansible's recursive re-templating renders the head's
  # own value strictly BEFORE the first filter ever applies, so a `when:`
  # using the chain fails with the innermost missing name; this engine's
  # lenient re-render baked the "undefined" sentinel into the string and the
  # conditional silently answered falsy instead. The same tolerant-first-
  # filter rule as undefined_filter_chain_source applies, and it applies to
  # the nested case too - live-verified against ansible-core 2.19.4:
  # `site_errorlog | default('x') | length > 0` runs, `site_errorlog |
  # length > 0` fails. Raises (rather than returning a name to raise on)
  # because the correct message names the innermost undefined reference,
  # which only the strict render itself knows.
  def self.raise_if_chain_source_value_undefined(expr : String, vars : Hash(String, JSON::Any)) : Nil
    return unless expr.includes?('|')

    parts = VariableSubstitutor::FilterEngine.split_chain(expr)
    return unless parts.size >= 2

    source = parts[0].strip
    return unless source.matches?(REGEX_BARE_VAR_REF)

    filter_name = filter_step_name(parts[1])
    return if UNDEFINED_TOLERANT_FILTERS.includes?(filter_name)

    resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(source)
    return unless resolved
    raw = resolved.raw
    return unless raw.is_a?(String) &&
                  templated_text?(raw)

    # Unsafe gate (VarSubstitutor.unsafe_root?): the strict probe here
    # RENDERS the chain source's raw value - on an execution-resolved
    # root (registered result / set_fact / fact) that render is exactly
    # the hostile-text execution ansible-core prevents by marking
    # such values AnsibleUnsafe. Skipped for unsafe roots: the value is
    # verbatim content, definitionally "defined".
    return if VarSubstitutor.unsafe_root?(vars, source)
    return if VarSubstitutor.verbatim_value?(vars, source, raw)
    # A stored false else-less inline conditional is Jinja's Undefined. For
    # the filters below real hands it straight to the filter, so this
    # missing-name probe must not refuse it as a storage write (issue
    # #2939). Every other first filter keeps the refusal: the evaluation
    # after the probe would feed it "" and let a task run that real fails.
    probe = -> { Krikri::VarSubstitutor.new(vars: vars).strict_render(raw) }
    if UNDEFINED_CONSUMING_FILTERS.includes?(filter_name)
      VarSubstitutor.with_stored_value_render { probe.call }
    else
      probe.call
    end
  end

  # Bare Jinja2/Python boolean/null literal spellings, in both
  # capitalizations Jinja2 accepts (the Jinja engine lexer's own
  # SPECIAL_CONSTANTS maps the camelcase forms too). The strict-undefined
  # probes below match these against REGEX_BARE_VAR_REF as if they were
  # variable NAMES - `{{ true }}` and, one shape over, `{{ true | bool }}`
  # both failed the task with "'true' is undefined" where
  # ansible-playbook renders the literal (christiangda.amazon_
  # cloudwatch_agent's `cwa_need_credentials: "{{ true | bool if
  # cwa_agent_mode == 'onPremise' else cwa_use_credentials }}"` behind a
  # bare `when:`, round 952063). A filter chain or a `when:` can't be
  # strict about a name that is a literal, never a lookup. `omit` keeps
  # its own separate carve-outs (its "drop this parameter" semantics
  # differ from a plain value literal).
  JINJA_LITERAL_BAREWORDS = Set{
    "true", "True", "false", "False", "none", "None",
  }

  # Jinja2/Ansible GLOBAL names (functions/constants, not variables) - a
  # root identifier from this set never means "look up this var", the
  # same carve-out shape as SCAN_STRICT_BLOCK_TAG_BUILTIN_FILTERS.
  # Everything here is callable or a constant in plain Jinja2/Ansible, so
  # an expression rooted at one of these names (e.g. `lookup('env', ...)`)
  # must not be reported as "'<root>' is undefined" even when no variable
  # of that name exists. Ansible's own magic namespaces (hostvars/groups/
  # vars) are deliberately NOT listed - those ARE real lookups in every
  # vars context a strict finalization runs against, so a genuinely
  # missing one SHOULD raise, like any other undefined root.
  NON_VAR_ROOT_NAMES = Set{
    "true", "false", "none", "omit",
    "lookup", "query", "q", "url", "range", "dict", "list", "tuple",
    "namespace", "now", "cycler", "joiner", "lipsum",
    # `undef` is a Jinja GLOBAL FUNCTION (registered on the shared engine
    # in krikri_jinja_filters.cr), not a variable - a roleside
    # deliberately-failing default (`cert_checker_email: "{{ undef(hint=
    # '...') }}"`, deekayen.cert_checker, round 5460361) matched this
    # probe's root-then-call regex as a variable named "undef" being
    # "accessed", raising "'undef' is undefined" where real reports the
    # role's own hint text.
    "undef",
    # Jinja operator keywords: `not(...)` (no space before the paren -
    # rubyisbeautiful.proxy-common's `{{ not((x is undefined) or ...) }}`,
    # round 5210000) matched undefined_access_chain_source's root-then-
    # call regex as a variable named "not" being "called", and the strict
    # probe then raised "'not' is undefined" where Ansible evaluates the
    # negation fine. The same applies to every operator keyword - none
    # can ever begin a real variable reference.
    "not", "and", "or", "in", "is", "if",
  }

  # The ATTRIBUTE/SUBSCRIPT/CALL companion to
  # undefined_filter_chain_source: returns the ROOT variable name when
  # *expr* starts with a plain identifier that is genuinely absent from
  # *vars* and immediately accesses something off it - `root.split(':')`,
  # `root.attr`, `root['key']`, `root(...)`, optionally piped onward
  # (`root.split(':') | map(...) | list`). Ansible's strict
  # finalization raises the moment the undefined root is ACCESSED
  # (Jinja2's StrictUndefined raises on attribute/subscript/call), BEFORE
  # any later tolerant filter in the chain could see it - so unlike the
  # bare-ref chain case, no first-filter tolerance carve-out applies
  # here: `x.split(':') | default([])` fails in Ansible too.
  #
  # Why this exists (round 0.9.879, wcm_io_devops.conga_host_facts' very
  # first task): `_host_pattern_variants: "{{ conga_host_facts_pattern
  # .split(':') | map('regex_replace', ...) | list }}"` with the variable
  # never defined. undefined_filter_chain_source rejected the source
  # (`conga_host_facts_pattern.split(':')`) because it contains parens,
  # and the chained-subscript branch rejects `(` and `|`, so the
  # expression silently rendered to `[]` and the task succeeded where
  # Ansible fatally fails ("'conga_host_facts_pattern' is
  # undefined").
  #
  # Deliberately narrow, same spirit as the other strict probes: the root
  # must be a plain identifier directly followed by `.`/`[`/`(` (so
  # binary-operator and `is defined`/`if` shapes never match), it must be
  # absent from *vars* by a straight lookup (no evaluation), and known
  # Jinja globals are excluded - none of this evaluator's documented
  # expression-syntax gaps can turn into a spurious task failure here.
  def self.undefined_access_chain_source(expr : String, vars : Hash(String, JSON::Any)) : String?
    m = expr.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s*(?:\.|\[|\()/)
    return nil unless m

    root = m[1]
    return nil if NON_VAR_ROOT_NAMES.includes?(root)
    return nil if VariableSubstitutor::VariableLookup.new(vars).resolve(root)
    root
  end

  private def self.try_parse_json(text : String) : JSON::Any?
    JSON.parse(text)
  rescue JSON::ParseException
    nil
  end

  # Parses *rendered* (a rendered literal/native value being recovered to
  # its real type - see every `rerender_if_templated`-shaped helper across
  # this codebase) back into a real JSON::Any, tolerating Python's OWN
  # literal spellings that plain `JSON.parse` rejects outright
  # (`True`/`False`/`None` - capitalized, not JSON's lowercase `true`/
  # `false`/`null`; a Python dict/list repr with single-quoted strings,
  # `{'a': 1}` not `{"a": 1}`, including nested keywords and strings that
  # contain quotes/apostrophes). The Python container rewrite is
  # quote-aware and only attempted for text that actually looks like a
  # container (starts with `{`/`[`), instead of blindly swapping every
  # apostrophe for a double quote. Callers must not hand it arbitrary
  # multi-span/mixed template output: that is always a plain str in
  # ansible unless the whole template was one `{{ }}` span (see
  # Rerender.if_templated).
  def self.parse_json_or_python_literal(rendered : String) : JSON::Any
    if parsed = try_parse_json(rendered)
      return parsed
    end

    case rendered
    when "True"  then JSON::Any.new(true)
    when "False" then JSON::Any.new(false)
    when "None"  then JSON::Any.new(nil)
    else
      if parsed = try_parse_python_container_literal(rendered)
        parsed
      else
        JSON::Any.new(rendered)
      end
    end
  end

  # Rewrites a Python repr container (`{'a': 1}`, `['a', 'b']`, nested
  # dicts/lists, `True`/`False`/`None`) into JSON text and parses it.
  # Strings are scanned quote-aware so embedded quotes, apostrophes and
  # backslash escapes survive, unlike the old global `'` -> `"` swap.
  # Returns nil unless *text* starts like a container and the rewritten
  # text is valid JSON.
  private def self.try_parse_python_container_literal(text : String) : JSON::Any?
    return nil unless text.starts_with?('{') || text.starts_with?('[')
    json = String.build do |builder|
      index = 0
      while index < text.size
        char = text[index]
        if char == '\'' || char == '"'
          index = append_json_string_from_python(builder, text, index, char)
        elsif (keyword = python_literal_keyword_at(text, index))
          word, json_word = keyword
          builder << json_word
          index += word.size
        else
          builder << char
          index += 1
        end
      end
    end
    try_parse_json(json)
  end

  # Copies the Python string literal starting at *start* (whose opening
  # quote is *quote*) into *builder* as a JSON string, returning the index
  # just past its closing quote.
  private def self.append_json_string_from_python(builder : String::Builder, text : String, start : Int32, quote : Char) : Int32
    builder << '"'
    index = start + 1
    while index < text.size
      char = text[index]
      if char == '\\'
        if index + 1 >= text.size
          builder << "\\\\"
          index += 1
          next
        end
        escaped = text[index + 1]
        case escaped
        when '\''
          builder << '\''
        when '"'
          builder << "\\\""
        when '\\'
          builder << "\\\\"
        when '/'
          builder << '/'
        when 'b', 'f', 'n', 'r', 't', 'u'
          builder << '\\'
          builder << escaped
        else
          # Preserve an unknown escape as a literal backslash + char so
          # the JSON parse can still round-trip it or reject the literal.
          builder << "\\\\"
          builder << escaped
        end
        index += 2
      elsif char == quote
        builder << '"'
        return index + 1
      elsif char == '"'
        builder << "\\\""
        index += 1
      else
        builder << char
        index += 1
      end
    end
    builder << '"'
    index
  end

  # The Python keyword at *index* outside a string literal (bounded so a
  # name containing `True` is not rewritten), as `{word, json_word}`.
  private def self.python_literal_keyword_at(text : String, index : Int32) : Tuple(String, String)?
    if index > 0 && python_literal_word_char?(text[index - 1])
      return nil
    end
    {"True", "true", "False", "false", "None", "null"}.each_slice(2) do |pair|
      word = pair[0]
      next unless text[index, word.size]? == word
      following = text[index + word.size]?
      next if following && python_literal_word_char?(following)
      return {word, pair[1]}
    end
    nil
  end

  private def self.python_literal_word_char?(char : Char) : Bool
    char.ascii_alphanumeric? || char == '_'
  end

  # A chained-subscript/dot expression that ultimately resolves to
  # nothing (the inner-most lookup misses, the entire expression
  # renders to the literal text "undefined") - `pkg_upgrade_update_
  # cmds[ansible_distribution_major_version]["update"]` on Rocky 9.6,
  # where ansible_distribution_major_version is "9" but the role's
  # vars/RedHat.yml only has keys "7" and "8", is the canonical case
  # found in round-194's andrewrothstein.pkg-upgrade. Used by
  # raise_if_strict_undefined's chained-subscript branch (which has
  # to decide whether the inner expression ultimately renders to
  # "undefined" without itself recursing into substitute_impl). The
  # detection is ExpressionEvaluator's undefined-typed
  # #evaluate_or_undefined, not a string comparison against its own
  # rendered output: the older rendered == "undefined" check could not
  # tell a genuine miss from a REAL value that happens to be the text
  # "undefined" (`printf 'undefined'` + `register: s2`, then
  # `{{ s2.stdout_lines.0 }}` - juju4.pocketid round 60151 - failed the
  # task where Ansible renders the string; the bracket form,
  # decided structurally, was never affected). Doesn't apply to the
  # bare-ref or filter-chain shapes the OTHER raise_if_strict_undefined
  # branches already cover.
  def self.expression_resolves_to_undefined?(expr : String, vars : Hash(String, JSON::Any)) : Bool
    VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_or_undefined(expr).is_a?(VariableSubstitutor::Undefined)
  end

  # Type name of the object the last dict_chain_step miss hit
  # ("dict" for a missing key, "int"/"str"/... for `.attr` on a scalar).
  @@miss_type = "dict"

  def self.miss_type : String
    @@miss_type
  end

  # Python's type(value).__name__ for a JSON value, shared by the strict
  # failure and deprecation wording that quotes it. A marked bigint rides
  # as a sentinel string but is a Python int.
  def self.python_type_name(value : JSON::Any) : String
    case raw = value.raw
    when Nil    then "NoneType"
    when Bool   then "bool"
    when Int    then "int"
    when Float  then "float"
    when String then bigint_digits(raw) ? "int" : "str"
    when Array  then "list"
    when Hash   then "dict"
    else             "object"
    end
  end

  # ansible-core 2.19 words a dict-subscript miss differently by key:
  # any key with text in it gets the templar's dict-typed rewording
  # ("object of type 'dict' has no attribute 'nope'"), but an
  # EMPTY-string key never reaches that rewording - it falls through
  # to Python's getattr on the lazy templated-dict wrapper, which
  # reports the wrapper's full dotted class path instead
  # ("'ansible._internal._templating._lazy_containers.
  # _AnsibleLazyTemplateDict object' has no attribute ''"; both
  # live-verified vs 2.19.11 on `{{ groups[k] }}` with `k: ''` vs
  # `k: 'nope'`).
  LAZY_TEMPLATE_DICT_TYPE = AttributeMissWording.qualified_type_name("dict")

  # Play/role/set_fact list variables are wrapped in ansible's lazy
  # template list, and 2.19.11 reports an out-of-range INDEX on such a
  # bare-identifier var with Jinja's own "no element" wording (its
  # "object of type ... has no attribute" hint is only built for
  # truthy names, so index 0 - the one shape live-verified on the
  # issue #582 repro - falls through to it). Literal lists and other
  # indexes keep the plain list wording. The same wrapper is what a
  # templated with_dict: LIST term is tagged with when the dict lookup
  # refuses it (issue #2345).
  LAZY_TEMPLATE_LIST_TYPE = AttributeMissWording.qualified_type_name("list")

  # ansible-core 2.19 tags every scalar flowing through templating with a
  # datatag wrapper class, and a FAILED bracket subscript on one names that
  # wrapper's full dotted class path in its falsy-key/empty-key wordings -
  # not the plain type name the truthy-key attribute wording uses
  # (live-verified vs 2.19.11 on `"C"[none]`, `"C"['']`, `5[0]`, `1.5[0]`).
  # bool and None are never tagged, so they keep their plain Python names.
  TAGGED_STR_TYPE   = AttributeMissWording.qualified_type_name("str")
  TAGGED_INT_TYPE   = AttributeMissWording.qualified_type_name("int")
  TAGGED_FLOAT_TYPE = AttributeMissWording.qualified_type_name("float")

  # The class-path label a FALSY-key (or empty-string-key) miss names for
  # the type the miss hit: the lazy template containers for dict/list, the
  # datatag wrappers for tagged scalars, the plain Python name for the
  # untagged ones. The dict default also keeps the historical labeling for
  # miss types this table predates (HostVarsVars).
  private def self.miss_lazy_label(miss_type : String) : String
    case miss_type
    when "str", "int", "float", "list" then AttributeMissWording.qualified_type_name(miss_type)
    when "bool"                        then "bool"
    when "NoneType"                    then "None"
    else                                    LAZY_TEMPLATE_DICT_TYPE
    end
  end

  # The structured value a dict/list-subscript miss was keyed with, when
  # the key was NOT a string (T2L.php's `php_configuration[{}]` - the loop
  # item itself, an empty dict). Ansible words a non-string key miss by
  # the key's PYTHON truthiness, not by quoting its rendering (live-
  # verified vs 2.19.11): a truthy key gets the templar's attribute
  # rewording with the bare Python repr ("object of type 'dict' has no
  # attribute {'x': 1}" / "... 5" / "... [1, 2]" / "... True"), a falsy
  # one falls through to Jinja's element wording carrying the lazy
  # container's full dotted class path ("ansible._internal._templating.
  # _lazy_containers._AnsibleLazyTemplateDict object has no element {}" /
  # "... _AnsibleLazyTemplateList object has no element {}" / "... element
  # None"). nil = a string key, which keeps the quoted wording above.
  @@miss_key_json : JSON::Any? = nil

  # The host name a `hostvars[<host>]` root subscript missed with, when
  # that miss is the one being reported. ansible's hostvars is not a plain
  # dict: `HostVars.raw_get` hands back `_jinja_bits._undef("hostvars[%r]")`
  # for a host the inventory does not carry, and that undefined's own text
  # - `hostvars['slurm-master.cluster.com']` - is what the failure reports
  # (live-verified vs 2.21.6, round 29936766's scicore.slurm). nil keeps
  # the ordinary dict-attribute wording.
  @@miss_hostvars_host : String? = nil

  # Python truthiness of a JSON value (None/False/0/0.0/""/[]/{} are
  # falsy) - ansible's display callbacks gate the ` => (item=...)` suffix
  # and non-string miss wording on the label/key OBJECT, not its text.
  def self.python_falsy?(value : JSON::Any) : Bool
    case raw = value.raw
    when Nil  then true
    when Bool then !raw
    when Int64, Int32
      raw == 0
    when Float64 then raw == 0.0
    when String  then raw.empty?
    when Array   then raw.empty?
    when Hash    then raw.empty?
    else              false
    end
  end

  def self.dict_attribute_miss_message(missing_key : String, miss_type : String) : String
    key = @@miss_key_json
    @@miss_key_json = nil
    if (host = @@miss_hostvars_host)
      @@miss_hostvars_host = nil
      return "hostvars[#{Krikri::ResultDisplay.python_repr_string(host)}]"
    end
    if key && !key.as_s?
      shown = Krikri::ResultDisplay.python_repr(key)
      if python_falsy?(key)
        return "#{miss_lazy_label(miss_type)} object has no element #{shown}"
      end
      return AttributeMissWording.attribute_miss_repr_wording(miss_type, shown)
    end
    if missing_key.empty?
      "'#{miss_lazy_label(miss_type)} object' has no attribute ''"
    elsif key.nil? && (missing_key.to_i64? || missing_key.to_f64? ||
          missing_key.in?("True", "False", "None"))
      # A numeric/bool/None subscript key the plain-chain walk could not
      # parse as a JSON value is still a non-string key: ansible's hint
      # carries the bare repr, never quotes.
      AttributeMissWording.attribute_miss_repr_wording(miss_type, missing_key)
    else
      # A string key or a `.name` step both end at jinja's getattr - a
      # missing key falls back to it - so a name the owner's type carries
      # but the sandbox refuses is the refusal, not a miss.
      AttributeMissWording.attribute_miss_wording(miss_type, missing_key)
    end
  end

  # The engine's own attribute-miss wording ("'dict object' has no
  # attribute 'k'", "list object has no element 2") rewritten into
  # ansible-core's, including the empty-string-key exception
  # dict_attribute_miss_message covers and the sandbox refusal a denied
  # dunder read raises instead. Plain list/tuple out-of-range subscripts
  # carry ansible-core's has-no-attribute wording, while its lazy
  # containers keep their own "has no element" text (issue #3038).
  def self.jinja_attribute_miss_wording(engine_message : String) : String
    if m = engine_message.match(/'([A-Za-z_]\w*) object' has no attribute '([^']*)'/)
      if unsafe = AttributeMissWording.unsafe_wording(m[1], m[2])
        return engine_message.sub(m[0], unsafe)
      end
      # A non-plain attribute (an escaped-quote key, issue #3530) words
      # as a Python repr in ansible's hint, so rebuild it from the repr;
      # a plain name falls through to the phrase rewrite below, which
      # leaves the hint's quoted text untouched (the hostvars computed-
      # key probes depend on that byte shape).
      if !m[2].empty? && !m[2].matches?(/\A[A-Za-z_][A-Za-z0-9_.]*\z/)
        return engine_message.sub(m[0],
          "object of type '#{m[1]}' has no attribute #{PythonRepr.string(m[2])}")
      end
    end
    if m = engine_message.match(/\A'None' has no attribute '([^']*)'\z/)
      return "object of type 'NoneType' has no attribute '#{m[1]}'"
    end
    engine_message
      .gsub(/'([A-Za-z_]\w*) object' has no attribute ''\z/, "'#{LAZY_TEMPLATE_DICT_TYPE} object' has no attribute ''")
      .gsub(/'([A-Za-z_]\w*) object' has no attribute/, "object of type '\\1' has no attribute")
      .gsub(/\b(list|tuple) object has no element (-?\d+)\b/) { "object of type '#{$1}' has no attribute #{$2}" }
  end

  # Structured overloads: the engine's Undefined / TemplateError carries
  # the miss's object type and attribute/key, so the wording is built from
  # those fields instead of re-parsing the engine's message. The String
  # overload above stays for callers that only have raw text (and for
  # engine messages produced before the fields existed).
  def self.jinja_attribute_miss_wording(undefined : KrikriJinja::Undefined) : String
    if wording = AttributeMissWording.structured_miss_wording(undefined.object_type, undefined.attribute, undefined.key)
      return wording
    end
    jinja_attribute_miss_wording(KrikriJinja.undefined_message(undefined))
  end

  def self.jinja_attribute_miss_wording(error : KrikriJinja::TemplateError) : String
    if wording = AttributeMissWording.structured_miss_wording(error.object_type, error.attribute, error.key)
      return wording
    end
    jinja_attribute_miss_wording(error.raw_message)
  end

  # The blamed name an engine Undefined marker names: its tagged name
  # (which also covers missing attribute/key markers - the engine tags
  # those with the attribute/key name), else the name a classic
  # "'<name>' is undefined" hint carries. *fallback_name* is the name the
  # caller's own fallback message blames when the marker is unnamed.
  def self.undefined_blamed_name(undef : KrikriJinja::Undefined, fallback_name : String? = nil) : String?
    if (name = undef.name) && !name.empty?
      return name
    end
    if hint = undef.hint
      return undefined_message_blamed_name(hint)
    end
    fallback_name
  end

  # The name in an ansible undefined wording ("'x' is undefined") when no
  # Undefined marker is available - an engine TemplateError carries only
  # its raw message. Raise sites use this to fill blamed_name structurally;
  # consumers such as WhenEvaluationError.undefined_name_for never
  # re-parse message text.
  def self.undefined_message_blamed_name(message : String?) : String?
    return nil unless message
    message.match(/'([A-Za-z_][A-Za-z0-9_]*)' is undefined/).try(&.[1])
  end

  # The one grammar dict_attribute_miss_name can walk: a root identifier
  # followed by `.attr` / bracket-free `[...]` steps - the same permit the
  # probe hands to its operand pieces (see strict_undefined_message).
  # Bracket keys may carry an escaped quote (`\\\"`, `\\'`, `\\\\`): the
  # `]+` would otherwise stop at the `]` inside the key and the whole
  # chain would fall out of the shape (issue #3530). Alternation order
  # matters only in that an escape pair is consumed whole before the
  # bare-quote/key alternatives see its second char.
  PLAIN_CHAIN_SHAPE = /\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:[^\[\]]|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')+\])*\z/

  # PLAIN_CHAIN_SHAPE plus method calls anywhere in the chain
  # (`r.files[0].path.split('/')[-1]`): ansible evaluates the chain left to
  # right, so an out-of-range index 0 raised before a following call still
  # owns the failure wording even though the tail is no longer a plain
  # attribute walk (live-verified vs 2.21.6: jedimt.vcenter_ovf's own
  # filename expression fails with the lazy list's "no element 0", not a
  # silently-undefined value).
  PLAIN_CHAIN_WITH_CALLS_SHAPE = /\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:[^\[\]]|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')+\]|\([^()]*\))*\z/

  # One `.attr` or `[...]` step of a plain chain, escape-aware in bracket
  # keys (issue #3530): a `]` inside a quoted key - or after an escaped
  # quote (`["a\\"]b"]`) - is key text, never the step's close, so the
  # `[^\[\]]+` scan split the token at the inner `]` and the miss walk
  # named a truncated key. Nested dynamic keys (`d[e['k']]`) stay out:
  # the walker deliberately does not parse them (see
  # dict_attribute_miss_name's own comment).
  CHAIN_STEP_TOKEN_RE = /\[(?:[^\[\]"']|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')+\]|\.[A-Za-z_][A-Za-z0-9_]*|\[[^\[\]]+\]/

  # A plain-chain OPERAND inside a larger expression, with quoted bracket
  # keys kept verbatim (`hostvars['localhost'].x`) rather than blanked out -
  # see plain_chain_operands.
  QUOTED_KEY_CHAIN_SHAPE = /[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:'[^']*'|"[^"]*"|[^\[\]])*\])+/

  # For a chained lookup expression (`d['missing']`, `d.missing`,
  # `groups[rke2_servers_group_name]`, `pkg[ver]["update"]`) that rendered to
  # the "undefined" sentinel: if some step of the chain subscripts a
  # RESOLVABLE dict with a key it doesn't have, Ansible's error names
  # the dict and the key - "object of type 'dict' has no attribute 'missing'"
  # - not "'<whole expr>' is undefined" (both live-verified against
  # ansible-core 2.19.4, for bracket access, dot access, and a dynamic-key
  # bracket like rke2's `groups[rke2_servers_group_name]` where the key
  # itself is a defined variable resolving to "masters"). Returns the
  # missing attribute name when that's the shape, nil for every other
  # undefined shape (root variable missing, array index out of range -
  # message not live-verified, keep the generic text - key expression itself
  # undefined, non-dict intermediate, nested brackets this simple walker
  # doesn't parse).
  def self.dict_attribute_miss_name(expr : String, vars : Hash(String, JSON::Any)) : String?
    @@miss_type = "dict"
    @@miss_key_json = nil
    @@miss_hostvars_host = nil
    return nil unless expr.matches?(PLAIN_CHAIN_SHAPE)

    base_end = expr.index(/\.|\[/) || expr.size
    current = VariableSubstitutor::VariableLookup.new(vars).resolve(expr[0...base_end])
    return nil unless current

    # A var whose raw value is itself a template string (`q: "{{ d.x |
    # default([]) }}"`) is typed by what it renders to, not by the source
    # text: ansible reports "object of type 'list' has no attribute 'src'"
    # where the raw string would give 'str' (live-verified vs 2.19).
    if (raw_str = current.raw.as?(String)) && raw_str.includes?("{{")
      begin
        if (structured = VariableSubstitutor::JinjaRenderer.new(vars).evaluate_value!(expr[0...base_end]))
          current = structured
        end
      rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
        VariableSubstitutor::Rerender.re_raise_recursion(e)
      end
    end

    # Ansible wraps every hostvars entry in its own HostVarsVars type, so a
    # miss on the entry itself names that wrapper rather than 'dict'
    # (live-verified vs 2.19.11). Identity with the hostvars root marks the
    # step that yields the per-host entry, and only one level deep - a
    # nested dict under the entry is an ordinary dict again, and the root
    # itself keeps its plain-dict label.
    hostvars_raw = vars["hostvars"]?.try(&.raw)
    hostvars_root = hostvars_raw.is_a?(Hash) ? hostvars_raw : nil
    in_hostvars_entry = false
    expr[base_end..].scan(CHAIN_STEP_TOKEN_RE).each do |match|
      # A host the inventory does not carry is ansible's hostvars undefined
      # (`hostvars['<name>']`), not a dict-attribute miss on the magic
      # variable - whatever the chain reads past that subscript. A key that
      # is not statically a string keeps the dict wording below.
      if !hostvars_root.nil? && (current_raw = current.raw).is_a?(Hash) &&
         current_raw.same?(hostvars_root) && (host = dict_chain_key_json(match[0], vars).try(&.as_s?)) &&
         !hostvars_root.has_key?(host)
        @@miss_hostvars_host = host
        return host
      end
      miss, next_value = dict_chain_step(current, match[0], vars, in_hostvars_entry)
      return miss if miss
      return nil unless next_value
      in_hostvars_entry = !hostvars_root.nil? &&
                          (current_raw = current.raw).is_a?(Hash) && current_raw.same?(hostvars_root) &&
                          next_value.raw.is_a?(Hash)
      current = next_value
    end
    nil
  end

  # One chain step for dict_attribute_miss_name: returns {missing_key, nil}
  # when this step subscripts a resolvable dict with a key it doesn't have,
  # {nil, next_value} when it resolves, {nil, nil} when this walker can't
  # name the miss (generic message territory).
  private def self.dict_chain_step(current : JSON::Any, token : String, vars : Hash(String, JSON::Any), hostvars_entry : Bool) : {String?, JSON::Any?}
    case raw = current.raw
    when Hash
      key = dict_chain_key(token, vars)
      return {nil, nil} unless key
      unless raw.has_key?(key)
        # A miss here lands on the container Ansible typed the value with:
        # for a hostvars per-host entry that's the HostVarsVars wrapper.
        @@miss_type = hostvars_entry ? "HostVarsVars" : "dict"
        @@miss_key_json = dict_chain_key_json(token, vars)
        return {key, nil}
      end
      {nil, raw[key]}
    when Array
      # An out-of-range list index raises with different wording in
      # Ansible ("list index out of range") - not live-verified, so stay
      # on the generic message rather than guess.
      if token.starts_with?('.')
        @@miss_type = "list"
        return {token[1..], nil}
      end
      return {nil, nil} unless token.starts_with?('[')
      if (idx = token[1..-2].strip.to_i32?)
        return {nil, nil} if idx.negative? || idx >= raw.size
        return {nil, raw[idx]}
      end
      # A dynamic (or string) key on a list is always a miss, and ansible
      # words it by the key's truthiness through the lazy template list
      # (live-verified vs 2.19.11 on `{{ k_list[{}] }}` ->
      # "_AnsibleLazyTemplateList object has no element {}", and a STRING
      # key through the getattr fallback -> "object of type 'list' has no
      # attribute 'pass'") - a truthy non-string key gets the attribute
      # rewording with the bare Python repr, a falsy one the element
      # wording.
      kv = dict_chain_key_json(token, vars)
      return {nil, nil} unless kv
      if (i = kv.as_i64?) && i >= 0 && i < raw.size
        return {nil, raw[i]}
      end
      @@miss_type = "list"
      @@miss_key_json = kv
      return {kv.as_s? || kv.to_s, nil}
    else
      # `.attr` on a scalar: Python's "object of type 'int' has no attribute 'b'"
      if token.starts_with?('.')
        @@miss_type = python_type_name(current)
        return {token[1..], nil}
      end
      # A bracket subscript on a scalar: Python's `obj[key]` raises
      # TypeError (except a str's integer index, which Jinja resolves to
      # the character), Jinja falls back to getattr, and ansible-core
      # 2.19 reports the scalar's own type - "object of type 'str' has no
      # attribute 'pass'" (nkakouros.elasticsearch's
      # `_elastic_elastic_user['pass']` after a set_fact left it an empty
      # string, issue #874). The key's truthiness picks the wording, same
      # as the dict/list branches (live-verified vs 2.19.11: an
      # out-of-range int gives the unquoted "... has no attribute 9", a
      # falsy key the tagged class path's element wording).
      key = dict_chain_key_json(token, vars)
      return {nil, nil} unless key
      @@miss_type = python_type_name(current)
      if (text = current.as_s?) && (idx = key.as_i64?)
        pos = idx.negative? ? text.size + idx : idx
        return {nil, JSON::Any.new(text[pos].to_s)} if pos >= 0 && pos < text.size
      end
      @@miss_key_json = key
      {key.as_s? || key.to_s, nil}
    end
  end

  # The literal key a `"..."` / '...' chain token spells. Real
  # ansible-core 2.21.6 keeps the backslash in the key value: with
  # `d: {a: 1}`, `{{ d["a\\"]b"] }}` misses on the key `a\\"]b` and
  # words it `'a\\\\"]b'` (issue #3530, live-verified: a dict holding
  # that exact key answers 2 to the same subscript). So the key is the
  # raw inner text - only the closing quote's escape-awareness matters
  # (a trailing quote after an odd backslash run is content, not the
  # literal's close).
  private def self.chain_quoted_key(inner : String) : String?
    return nil unless inner.size >= 2
    quote = inner[0]
    return nil unless (quote == '"' || quote == '\'') && inner[-1] == quote
    backslashes = 0
    i = inner.size - 2
    while i >= 1 && inner[i] == '\\'
      backslashes += 1
      i -= 1
    end
    return nil if backslashes.odd?
    inner[1..-2]
  end

  # The lookup key one chain step addresses: a `.attr`/`['key']`/`["key"]`
  # literal, or a dynamic bracket key (`groups[rke2_servers_group_name]`)
  # resolved against the vars - nil when the key expression is itself
  # undefined (not a dict-attribute miss this helper can name).
  private def self.dict_chain_key(token : String, vars : Hash(String, JSON::Any)) : String?
    if token.starts_with?('.')
      return token[1..]
    end

    inner = token[1..-2].strip
    if literal = chain_quoted_key(inner)
      return literal
    end

    rendered = VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_or_undefined(inner)
    rendered.is_a?(VariableSubstitutor::Undefined) ? nil : rendered
  end

  # A filter chain wrapped in its own parentheses - `(r.content |
  # from_json)` - whose head subscripts a resolvable dict it has no key
  # for. Ansible evaluates the head before the first filter runs, so the
  # miss fails arg finalization with the dict-attribute wording
  # (`object of type 'dict' has no attribute 'content'`); without this
  # probe the undefined only reached the filter, which failed on the
  # empty text it had been rendered to (`from_json`: "Expecting value:
  # line 1 column 1 (char 0)"). A tolerant first filter (`| default(...)`,
  # the same set undefined_tolerant_first_filter? honors for the
  # unparenthesized chain probe) consumes the undefined before anything
  # chokes on it and stays lenient. dict_attribute_miss_name keeps every
  # shape it cannot name out, so no evaluator gap turns into a failure.
  def self.parenthesized_filter_chain_miss(expr : String, vars : Hash(String, JSON::Any)) : String?
    parenthesized_groups(expr).each do |group|
      parts = VariableSubstitutor::FilterEngine.split_chain(group)
      next if parts.size < 2
      next if UNDEFINED_TOLERANT_FILTERS.includes?(filter_step_name(parts[1]))
      source = parts[0].strip
      next unless source.matches?(PLAIN_CHAIN_SHAPE)
      if missing_key = dict_attribute_miss_name(source, vars)
        return missing_key
      end
    end
    nil
  end

  # Contents of every `(...)` group in *expr*, innermost first, quote-aware
  # so a parenthesis inside a string literal is never a group delimiter.
  # Every group counts, including a filter call's own argument parens.
  # Malformed (unbalanced) text contributes nothing.
  private def self.parenthesized_groups(expr : String) : Array(String)
    groups = [] of String
    opens = [] of Int32
    quote : Char? = nil
    i = 0
    while i < expr.size
      char = expr[i]
      if q = quote
        if char == '\\' && i + 1 < expr.size
          i += 2
          next
        end
        quote = nil if char == q
      else
        case char
        when '\'', '"'
          quote = char
        when '('
          opens << i
        when ')'
          if (open = opens.pop?)
            groups << expr[(open + 1)...i]
          end
        end
      end
      i += 1
    end
    groups
  end

  # The KEY as ansible would subscript with it: a quoted literal or
  # `.attr` is a string, and a dynamic bracket key resolves to its
  # STRUCTURED value (a bare/chain reference through the VariableLookup -
  # an empty dict key must stay a dict, not its rendering "{}", for
  # dict_attribute_miss_message's truthiness wording). nil when the key
  # expression resolves to nothing nameable.
  private def self.dict_chain_key_json(token : String, vars : Hash(String, JSON::Any)) : JSON::Any?
    return JSON::Any.new(token[1..]) if token.starts_with?('.')

    inner = token[1..-2].strip
    if literal = chain_quoted_key(inner)
      return JSON::Any.new(literal)
    end

    resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(inner)
    return resolved if resolved
    return JSON::Any.new(nil) if inner == "none" || inner == "None"
    nil
  end

  # One structured strict-undefined verdict: ansible's wording plus the
  # blame/attribute-miss facts callers classify on, carried on the
  # exception so callers never have to re-parse message text (#3449, #3476).
  struct StrictUndefinedFailure
    getter message : String
    getter blamed_name : String?
    getter? attribute_miss : Bool

    def initialize(@message : String, @blamed_name : String? = nil, @attribute_miss : Bool = false)
    end
  end

  # The innermost missing-name failure of a plain chain whose terminal
  # member the lazy container walk deferred (see JinjaRenderer
  # #mark_deferred_undefined_leaf), or nil when the chain does not land
  # on one.
  private def self.deferred_leaf_chain_failure(expr : String, vars : Hash(String, JSON::Any)) : StrictUndefinedFailure?
    return nil unless VarSubstitutor.deferred_leaf_scope_active?
    text = expr.strip
    return nil unless text.matches?(/\A[A-Za-z_][A-Za-z0-9_.\[\]"']*\z/)
    value = VariableSubstitutor::VariableLookup.new(vars).resolve(text)
    raw = value.try(&.as_s?)
    info = raw ? VarSubstitutor.deferred_leaf_info(raw) : nil
    return nil unless info
    StrictUndefinedFailure.new(info[0], info[1] || undefined_message_blamed_name(info[0]), info[0].includes?("has no attribute"))
  rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
    VariableSubstitutor::Rerender.re_raise_recursion(e)
    nil
  end

  # Whether a plain dotted chain ends in (or passes through) a Python
  # method read on a resolved container (`d.items`, `l.append`, `s.upper`).
  # Such a read is a real bound method, not a missing dict key: the engine
  # produces it and finalization refuses to store it.
  def self.python_method_read?(expr : String, vars : Hash(String, JSON::Any)) : Bool
    return false unless expr.matches?(PLAIN_CHAIN_SHAPE)
    base_end = expr.index(/\.|\[/) || expr.size
    tokens = expr[base_end..].scan(CHAIN_STEP_TOKEN_RE)
    # Only a chain with a Python method name in it can be a method read; the
    # cheap text pre-check keeps this probe side-effect-free for ordinary
    # attribute chains (resolving a container re-renders its templated
    # leaves, which would emit their fact-read deprecations).
    return false unless tokens.any? do |match|
                          token = match[0]
                          token.starts_with?('.') && python_method_name?(token[1..])
                        end
    base = expr[0...base_end]
    current = if base.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
                vars[base]?
              else
                VariableSubstitutor::VariableLookup.new(vars).resolve(base)
              end
    return false unless current
    tokens.each do |match|
      token = match[0]
      if token.starts_with?('.')
        name = token[1..]
        return true if python_container_method?(current, name)
        break unless (raw = current.raw).is_a?(Hash) && raw.has_key?(name)
        current = raw[name]
      else
        key = dict_chain_key(token, vars)
        break unless key
        raw = current.raw
        break unless raw.is_a?(Hash) && raw.has_key?(key)
        current = raw[key]
      end
    end
    false
  end

  private def self.python_method_name?(name : String) : Bool
    KrikriJinja::PyMethods::DICT_METHODS.includes?(name) ||
      KrikriJinja::PyMethods::LIST_METHODS.includes?(name) ||
      KrikriJinja::PyMethods::STR_METHODS.includes?(name) ||
      KrikriJinja::PyMethods::TUPLE_METHODS.includes?(name) ||
      KrikriJinja::PyMethods::INT_METHODS.includes?(name) ||
      KrikriJinja::PyMethods::FLOAT_METHODS.includes?(name)
  end

  private def self.python_container_method?(value : JSON::Any, name : String) : Bool
    case value.raw
    when Hash    then KrikriJinja::PyMethods::DICT_METHODS.includes?(name)
    when Array   then KrikriJinja::PyMethods::LIST_METHODS.includes?(name)
    when String  then KrikriJinja::PyMethods::STR_METHODS.includes?(name)
    when Int64   then KrikriJinja::PyMethods::INT_METHODS.includes?(name)
    when Float64 then KrikriJinja::PyMethods::FLOAT_METHODS.includes?(name)
    else              false
    end
  end

  # The full strict-undefined failure for a failed lookup: a dict-subscript
  # miss on a resolvable chain gets Ansible's attribute-error wording,
  # everything else the classic "'x' is undefined". The blamed name rides
  # along so the task-name marker can attribute it without string sniffing.
  def self.strict_undefined_message(expr : String, vars : Hash(String, JSON::Any)) : String
    strict_undefined_failure(expr, vars).message
  end

  def self.strict_undefined_error(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : UndefinedVariableError
    failure = strict_undefined_failure(expr, vars, decode)
    UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
  end

  def self.strict_undefined_failure(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : StrictUndefinedFailure
    # A chain that lands on a DEFERRED container member reports the leaf's
    # own missing-name message (its template bottoms out there), not the
    # root variable the chain merely resolved through (issue #3075).
    if failure = deferred_leaf_chain_failure(expr, vars)
      return failure
    end
    # A subscript whose KEY names an unset variable fails while that key
    # sub-expression renders, before the subscript itself happens, so real
    # names the KEY's variable rather than the chain's root (which resolved
    # fine) - issue #2410, live-verified vs ansible-core 2.21.6. Probed
    # before the plain-chain walk below because that walk resolves keys
    # leniently: `d[undef_idx ~ 'x']` renders the key to "x" and reports a
    # dict miss on 'x' that never happened.
    if key_root = undefined_subscript_key_name(expr, vars)
      return StrictUndefinedFailure.new("'#{key_root}' is undefined", key_root)
    end
    if missing_key = dict_attribute_miss_name(expr, vars)
      return StrictUndefinedFailure.new(dict_attribute_miss_message(missing_key, @@miss_type), missing_key, true)
    end
    # Ansible evaluates each bracket subscript's KEY as its own
    # sub-expression first - the chain inside the key renders before the
    # subscript completes - so for pinkeen.intnet's
    # `hostvars[inventory_hostname]['ansible_' ~
    # hostvars[inventory_hostname].intnet_iface]` (issue 353,
    # live-verified vs 2.19.11) the miss on the key's own inner
    # `hostvars[...].intnet_iface` is what surfaces: the HostVarsVars
    # wrapper's attribute message, not "'hostvars' is undefined".
    # dict_attribute_miss_name can't see those keys at all - its shape
    # grammar stops at any bracket whose contents are themselves
    # bracketed - and reaching this scan means the probe above found no
    # plain miss of its own (the outer base chain resolves first), so the
    # keys are the only suspects left. Probe each top-level key as
    # operator-split operand pieces: only a whole identifier chain can
    # name a miss, and dict_attribute_miss_name evaluates nothing beyond
    # a plain chain, so the probe stays inert on string/int operands.
    # Anything still unnameable keeps the generic wording.
    top_level_bracket_contents(expr).each do |content|
      top_level_operand_pieces(content).each do |piece|
        piece = piece.strip
        next unless piece.matches?(PLAIN_CHAIN_SHAPE)
        if missing_key = dict_attribute_miss_name(piece, vars)
          return StrictUndefinedFailure.new(dict_attribute_miss_message(missing_key, @@miss_type), missing_key, true)
        end
      end
    end
    # Issue #515: the mid-chain empty-list index-0 shape reaches this
    # message builder through the plain-chain probes above rather than
    # the bracket-index call sites (whose own probe sees a chain with no
    # TRAILING index), so give the walk the same lazy-list wording real
    # 2.19.11 fails such an arg with before settling for the generic
    # root name.
    # The engine's own structured miss (object_type + attribute/key) is
    # the wording for the subscript shapes the hand-rolled walks above do
    # not cover (None/range/tuple/scalar bases and numeric keys). Hostvars
    # entries, escaped-quote keys and dynamic-key misses keep their walks.
    if !dotted_numeric_index_chain?(expr) && (failure = engine_structured_undefined_failure(expr, vars, decode))
      return failure
    end
    if msg = bracket_index_failure_message(expr, vars, decode)
      return StrictUndefinedFailure.new(msg, undefined_message_blamed_name(msg), msg.includes?("has no attribute"))
    end
    # Real names the chain's ROOT variable, never the whole expression
    # ("'missing' is undefined", not "'missing['key']' is undefined" -
    # live-verified vs 2.19.11 for both dotted and bracket chains).
    root = expr.split(/[\.\[]/, 2)[0]
    StrictUndefinedFailure.new("'#{root}' is undefined", root)
  end

  # The unset variable a subscript KEY names, when that is what fails the
  # expression; nil when no key names one, or when something ansible
  # evaluates EARLIER owns the failure. Ansible renders a bracket's key as
  # its own strict sub-expression before the subscript happens, so
  # `groups[pacemaker_cluster_group]` fails with "'pacemaker_cluster_group'
  # is undefined" - not with 'groups', which resolved, and not with the dict
  # miss the lenient key rendering invents (issue #2410, live-verified vs
  # ansible-core 2.21.6 across `d[k]`, `d[k.attr]`, `d[k ~ 'x']`,
  # `d['a'][k]` and `d[k][0]`).
  #
  # The chain the key subscripts renders first, and every key before it, so
  # those keep their own wording: an undefined base root, or a miss on an
  # earlier key, returns nil here for the callers' own scans to name
  # (`nosuch_base[undef_idx]` is "'nosuch_base' is undefined",
  # `d.nosuch[k]` is the dict miss on 'nosuch').
  private def self.undefined_subscript_key_name(expr : String, vars : Hash(String, JSON::Any)) : String?
    top_level_bracket_spans(expr).each do |(open, close)|
      key_root = undefined_name_in_key(expr[(open + 1)...close], vars)
      next unless key_root
      prefix = expr[0...open].strip
      next unless prefix.matches?(/\A[A-Za-z_]/)
      return nil unless vars.has_key?(prefix.split(/[\.\[]/, 2)[0])
      return nil if dict_attribute_miss_name(prefix, vars)
      return key_root
    end
    nil
  end

  # The first unset variable named by one bracket key's own operand pieces,
  # left to right as ansible renders them (`d[undef_a ~ undef_b]` names
  # `undef_a`); nil when every piece is a literal or a defined name, or is
  # shaped beyond what this can walk. Jinja's own literals and globals are
  # never a lookup (`d[none]` is Python's None-key miss, not an unset
  # variable named "none").
  private def self.undefined_name_in_key(content : String, vars : Hash(String, JSON::Any)) : String?
    top_level_operand_pieces(content).each do |piece|
      piece = piece.strip
      next unless piece.matches?(PLAIN_CHAIN_SHAPE)
      root = piece.split(/[\.\[]/, 2)[0]
      next if JINJA_LITERAL_BAREWORDS.includes?(root) || NON_VAR_ROOT_NAMES.includes?(root)
      return root unless vars.has_key?(root)
    end
    nil
  end

  # The error real ansible raises when the undefined reference inside
  # *expr* was CONSUMED as a subscript key/index before an `is defined`-
  # family test could see it; nil when every undefined in *expr* merely
  # PROPAGATES to the tested value, which those tests do tolerate.
  # `d['missing']` and `hostvars['h']['missing']` stay undefined (the test
  # answers, the task skips), but `hostvars[groups['nope'][0]]` and
  # `d[d['missing']]` fail: ansible evaluates the key sub-expression
  # strictly and reports the missing KEY's own dict miss (live-verified
  # vs 2.19.11, round 29905151 / issue #1103 - a role gating
  # `hostvars[groups['k8s_master'][0]]['loadbalancer'] is not defined`
  # hard-fails where treating it as undefined silently skipped the task.
  # A literal key never consumes anything, so a miss behind one still
  # propagates.
  def self.consumed_undefined_failure(expr : String, vars : Hash(String, JSON::Any)) : StrictUndefinedFailure?
    top_level_bracket_contents(expr.strip).each do |content|
      top_level_operand_pieces(content).each do |piece|
        piece = piece.strip
        next unless piece.matches?(PLAIN_CHAIN_SHAPE)
        if missing_key = dict_attribute_miss_name(piece, vars)
          return StrictUndefinedFailure.new(dict_attribute_miss_message(missing_key, @@miss_type), missing_key, true)
        end
        # A key that is itself an UNSET name (`hostvars[item[0]]`,
        # `hostvars[undef_key]`) trips the same way, naming the missing
        # ROOT rather than a dict attribute: 2.21's engine consumes a
        # subscript's key strictly, and its undefined marker raises the
        # plain root wording when read as a key, even inside an
        # `is not defined` test whose tolerant attribute access would
        # answer for a bare `item.attr` (live-verified vs 2.21.6:
        # `when: hostvars[item[0]][item[1]] is not defined` fails with
        # "'item' is undefined", pierky.arouteserver, issue #1989).
        root = piece.split(/[\.\[]/, 2)[0]
        return StrictUndefinedFailure.new("'#{root}' is undefined", root) unless vars.has_key?(root)
      end
    end
    nil
  end

  # Bracket contents of every top-level `[...]` in *expr*, depth-tracked
  # over both bracket flavors so subscripts nested inside another
  # subscript or a call don't split the outer one in half, and
  # quote-aware so brackets sitting inside a string literal are never
  # counted. Malformed (unbalanced) text just contributes nothing.
  private def self.top_level_bracket_contents(expr : String) : Array(String)
    top_level_bracket_spans(expr).map { |(open, close)| expr[(open + 1)...close] }
  end

  # Operand pieces of one bracket key, split at top-level
  # concatenation/arithmetic operators (`~ + - * / %`); the same
  # depth/quote tracking keeps pieces inside nested brackets, parens or
  # string literals whole.
  private def self.top_level_operand_pieces(content : String) : Array(String)
    pieces = [] of String
    depth = 0
    start = 0
    quote = nil
    i = 0
    while i < content.size
      char = content[i]
      if quote
        if char == '\\' && i + 1 < content.size
          i += 2
          next
        end
        quote = nil if char == quote
      else
        case char
        when '\'', '"'
          quote = char
        when '(', '['
          depth += 1
        when ')', ']'
          depth -= 1 if depth > 0
        when '~', '+', '-', '*', '/', '%'
          if depth == 0
            pieces << content[start...i]
            start = i + 1
          end
        end
      end
      i += 1
    end
    pieces << content[start..]
    pieces
  end

  # Round 812045 (pluggero.bibata_cursor): a bracket index applied to a
  # FILTER-CHAIN or parenthesized base (`(x.stdout | regex_search('...',
  # '\\1', multiline=True))[0]`) is invisible to dict_attribute_miss_name
  # above (its shape regex only accepts plain bare-var chains), so a base
  # that resolves to Python None (regex_search with no match at all) or an
  # index past the end of a real-but-too-short list silently rendered the
  # "undefined" sentinel and the play ran green where Ansible
  # hard-fails the task. Live-verified against ansible-core 2.19.11 - both
  # at task-arg finalization and in `when:` evaluation, which are DISTINCT
  # Python error shapes, deliberately not collapsed into one message:
  #   None/JSON-null base  -> "None has no element 0"
  #   list index past end  -> "object of type 'list' has no attribute 5"
  # Walks the TRAILING top-level integer-index brackets off *expr*
  # (so a `| default(...)` guard after the index, which Ansible
  # answers leniently, never reaches the check), structurally evaluates
  # the remaining base via the Jinja engine, and returns Ansible's own message
  # for the first failing index. nil for every shape this can't pin down
  # (undefined base - the generic "'x' is undefined" probe already owns
  # that; non-integer index; dict-key miss, lenient by long-standing
  # convention here; or a base containing a side-effecting lookup(...)/
  # query(...) call that must not run a second time).
  def self.bracket_index_failure_message(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : String?
    # Issue #2320 (githubixx.harden_linux, live-verified vs ansible-core
    # 2.21.6): a top-level filter chain AFTER the subscript does not save
    # it. An out-of-range list index is Jinja's Undefined carrying ansible's
    # own hint ("object of type 'list' has no attribute N"), and ansible
    # passes that undefined through every filter that does not accept it,
    # so `| trim`/`| string` still fail arg finalization exactly as the bare
    # index does; only a tolerant filter anywhere in the chain answers the
    # miss. The walks below only ever see a bracket that ENDS the
    # expression, so the role's `r.stdout.split()[1] | trim` (a
    # check-mode-skipped `shell` leaves stdout "") slipped through them and
    # the task ran green.
    if value_part = trailing_filter_chain_value_part(expr)
      return bracket_index_failure_message(value_part, vars, decode)
    end
    if VariableSubstitutor::JinjaRenderer.access_chain_with_subscript?(expr, decode) &&
       (failure = engine_structured_undefined_failure(expr, vars, decode))
      return failure.message
    end

    stripped = expr.strip
    # Issue #515 (live-verified vs ansible-core 2.19.11): an index-0 miss
    # on an EMPTY list reached mid-chain (`r.files[0].path`,
    # `r.files[0]['path']`, bare-root `empty[0].path`) fails with the
    # lazy template list's "no element 0" wording - the same wrapper owns
    # that list as owns the bare-identifier one the trailing walk below
    # answers, so the walk CONTINUING past the index changes nothing
    # about who reports the miss. Only index 0 is live-verified (other
    # out-of-range indexes keep the generic wording), and a missing dict
    # key on the same shape stays lenient here - the dict-attribute
    # walker owns that wording.
    if stripped.matches?(PLAIN_CHAIN_WITH_CALLS_SHAPE) &&
       (msg = plain_chain_empty_list_index0_message(stripped, vars))
      return msg
    end
    # Issue #2221 (live-verified vs ansible-core 2.21.6): ansible's lazy
    # list wrapper is transparent to NESTING - `danielrolls.nix`'s
    # `(nix_version_output.stdout_lines[0] | split(' '))[2]` fails on the
    # inner index 0 of a `--check`-skipped shell result with the same
    # wrapper wording a bare chain gets, not Jinja2's plain "list object
    # has no element 0" (which the engine also prefixes "line N: ",
    # something ansible never prints).
    if msg = parenthesized_chain_index0_message(stripped, vars)
      return msg
    end
    if msg = mid_chain_index_failure_message(stripped, vars)
      return msg
    end
    indices = [] of JSON::Any
    rest = expr.strip
    while (open = trailing_top_level_bracket_index(rest))
      key = subscript_index_key(rest[(open + 1)...(rest.size - 1)].strip, vars)
      break unless key
      indices.unshift(key)
      rest = rest[0...open].strip
    end
    return nil if indices.empty? || rest.empty?
    return nil if probe_has_side_effecting_call?(rest, vars)

    current = begin
      VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(rest)
    rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
      VariableSubstitutor::Rerender.re_raise_recursion(e)
      return nil
    end
    # evaluate_structured's nil means the BASE is genuinely undefined
    # (SathiyarajPeriyannan.vsphere, round 5300004: `iriaddresses`-shaped
    # `{{ hw_eth0.ipaddresses[0] }}` with `hw_eth0` set nowhere reported
    # "None has no element 0" - the probe read the nil return as a real
    # JSON-null base and indexed into it). Real ansible-core fails such an
    # arg with the generic "'hw_eth0' is undefined", so hand the miss back
    # to that wording; only an actual None VALUE (JSON-null cell or
    # `none` result) keeps this probe's "None has no element N" - a nil
    # return carries a real null only as JSON::Any(nil), never as nil.
    return nil if current.nil?

    indices.each do |sub_key|
      index = sub_key.raw.as?(Int64)
      case base = current.try(&.raw)
      when Nil
        return "None has no element #{index}" if index
        return subscript_miss_message("NoneType", sub_key)
      when Array
        if index
          in_range = index.negative? ? index >= -base.size : index < base.size
          if !in_range && index == 0 && rest.matches?(PLAIN_CHAIN_SHAPE)
            # ansible's lazy list wrapper owns play/role/set_fact list
            # VARIABLES however they are reached, so an index-0 miss on a
            # chain like `r.files` carries the lazy type name just like the
            # bare-identifier form did - the observable wording on 2.19.11
            # (issues #582 and #515).
            return "#{LAZY_TEMPLATE_LIST_TYPE} object has no element 0"
          end
          if in_range
            current = base[index]
            next
          end
          # An INT key's miss keeps the wording this walk always carried:
          # the lazy index-0 exception above, the plain attribute wording
          # for every other index (both live-verified shapes - a computed
          # key's wording is the literal one's, issue #3108). Only a
          # non-int key (a float index) falls through to the shared
          # falsy/truthy split below.
          return AttributeMissWording.attribute_miss_repr_wording("list", index.to_s)
        end
        return subscript_miss_message("list", sub_key)
      when String
        if index && (index.negative? ? index >= -base.size : index < base.size)
          current = JSON::Any.new(base[index].to_s)
          next
        end
        return subscript_miss_message("str", sub_key)
      when Hash
        # Host JSON objects carry string keys only, so an integer subscript
        # matches the plain string form (the JSON-round-trip fallback), while
        # a dict LITERAL keeps `{'1': ...}[1]` a miss. A YAML integer key is
        # stored with the engine's type-preserving marker, matched by
        # decoding each key.
        if index && !rest.strip.starts_with?('{')
          if base.has_key?(index.to_s)
            current = base[index.to_s]
            next
          end
          if encoded = base.keys.find { |k| (d = KrikriJinja.decode_key(k).raw).is_a?(Int64) && d == index }
            current = base[encoded]
            next
          end
        end
        if !index && (text = sub_key.raw.as?(String)) && base.has_key?(text)
          current = base[text]
          next
        end
        return AttributeMissWording.attribute_miss_repr_wording("dict", index.to_s) if index
        return subscript_miss_message("dict", sub_key)
      when Bool, Int64, Int32, Float64
        # A scalar base never indexes (issue #3108: `d['a']['b'][1][0]`
        # blames the tagged int it reached, `s[10]` the string), and a
        # falsy key names the datatag wrapper's class path while a truthy
        # one keeps the plain type name - the same split
        # dict_attribute_miss_message documents for containers.
        return subscript_miss_message(python_type_name(JSON::Any.new(base)), sub_key)
      else
        return nil
      end
    end
    nil
  end

  # A bracket key the miss walk can hold: an int/float literal, or a
  # plain-chain expression that evaluates to one (`lst[d.a.b[1]]`'s
  # computed index - issue #3108, live-verified vs 2.21.6 where the miss
  # words exactly like the literal shape does). Any other key type is
  # declined (nil) so the walk keeps its old shape and the structured key
  # walker's own wording answers those.
  private def self.subscript_index_key(inner : String, vars : Hash(String, JSON::Any)) : JSON::Any?
    if inner.matches?(/\A-?\d+\z/)
      JSON::Any.new(inner.to_i64)
    elsif inner.matches?(/\A-?\d+\.\d+\z/)
      JSON::Any.new(inner.to_f64)
    elsif PLAIN_CHAIN_SHAPE.matches?(inner)
      value = begin
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(inner)
      rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
        VariableSubstitutor::Rerender.re_raise_recursion(e)
        nil
      end
      raw = value.try(&.raw)
      case raw
      when Int64   then JSON::Any.new(raw)
      when Float64 then JSON::Any.new(raw)
      end
    end
  end

  # One subscript miss, worded the way ansible's templating words it: a
  # falsy key falls through to Jinja's element wording carrying the lazy
  # container's (or the datatag wrapper's) full dotted class path, a
  # truthy one gets the templar's attribute rewording with the bare Python
  # repr and the PLAIN type name (issue #3108: `lst[10]`/`lst[1.0]`/
  # `s[10]` are "object of type 'list'/'str' has no attribute K" while
  # `d['a']['b'][1][0]` is "_AnsibleTaggedInt object has no element 0").
  private def self.subscript_miss_message(plain_type : String, key : JSON::Any) : String
    shown = ResultDisplay.python_repr(key)
    if python_falsy?(key)
      "#{miss_lazy_label(plain_type)} object has no element #{shown}"
    else
      AttributeMissWording.attribute_miss_repr_wording(plain_type, shown)
    end
  end

  # The value part of *expr* - everything before its first TOP-LEVEL `|`
  # - when the filter chain that follows cannot answer an undefined with
  # its own value; nil when *expr* has no top-level chain or when one of
  # its filters does (issue #2320). ansible-core 2.21 passes an undefined
  # MARKER through every filter whose plugin does not accept markers
  # (live-verified: `{{ nope | trim | default('x') }}` renders 'x', and
  # `{{ [][1] | trim | type_debug }}` renders 'UndefinedMarker'), so one
  # UNDEFINED_TOLERANT_FILTERS step ANYWHERE in the chain answers the
  # miss no matter what precedes it.
  private def self.trailing_filter_chain_value_part(expr : String) : String?
    return nil unless expr.includes?('|')

    chain = VariableSubstitutor::FilterEngine.split_chain(expr)
    return nil if chain.size < 2
    return nil if chain[1..].any? { |segment| undefined_tolerant_filter?(segment) }

    value_part = chain[0].strip
    value_part.empty? ? nil : value_part
  end

  # Whether *segment* (one `| filter(...)` step of a chain) is a filter
  # that turns an undefined into a value of its own instead of passing it
  # along - the allowlist Ansible's own tolerant set is built from
  # (Krikri::UNDEFINED_TOLERANT_FILTERS).
  private def self.undefined_tolerant_filter?(segment : String) : Bool
    name = segment.strip.lchop("ansible.builtin.").lchop("ansible.legacy.")
    paren = name.index('(')
    name = (paren ? name[0, paren] : name).strip
    UNDEFINED_TOLERANT_FILTERS.includes?(name)
  end

  # Issue #2152 (wcm_io_devops.aem_dispatcher, live-verified vs
  # ansible-core 2.21.6): an out-of-range list index is fatal for real
  # Ansible even when more chain steps follow it.
  # `_apache_version.stdout.split()[2].split('/')[1]` (a check-mode run
  # skips the `apachectl -v` shell task, so the registered stdout is "")
  # fails arg finalization with "object of type 'list' has no attribute
  # 2", where the trailing walk below - which only sees an index that is
  # the expression's LAST step - found nothing and the value degraded to
  # this codebase's lenient "undefined" sentinel, running the task green.
  #
  # Walks the TOP-LEVEL integer subscripts left to right, resolving each
  # one's prefix structurally, and reports the first that lands past the
  # end of a real list or string (Ansible words both "object of type
  # '<native type>' has no attribute <N>"). Deliberately narrow, so the
  # shapes real Ansible answers leniently keep today's behaviour:
  # - an index at the very end is the trailing walk's, whose wording is
  #   live-verified byte for byte (including the lazy-list "no element 0"
  #   form), so it is skipped here;
  # - index 0 keeps the lazy-list machinery's wording for the same
  #   reason (only the non-zero wording is pinned down here);
  # - a top-level `|` has already been handed to the value part by
  #   trailing_filter_chain_value_part (a `default(...)`-style guard
  #   anywhere in that chain means the miss is answered, so no chain ever
  #   reaches this walk), and `if`/`else`/`is`/`and`/`or`/`not` may make
  #   Ansible never evaluate the subscript at all (a ternary's other arm,
  #   an `is defined` test, a short-circuited boolean);
  # - a side-effecting lookup(...)/query(...) is never evaluated twice,
  #   and a prefix that does not resolve on its own (dict-key miss,
  #   unknown method) keeps the lenient fallback.
  private def self.mid_chain_index_failure_message(expr : String, vars : Hash(String, JSON::Any)) : String?
    return nil if VariableSubstitutor::FilterEngine.split_chain(expr).size > 1
    return nil if expr.matches?(/\b(?:if|else|is|and|or|not)\b/)
    top_level_bracket_spans(expr).each do |(open, close)|
      next if close == expr.size - 1
      index = expr[(open + 1)...close].strip.to_i32?
      next unless index
      prefix = expr[0...open].strip
      next if prefix.empty?
      return nil if probe_has_side_effecting_call?(prefix, vars)
      base = begin
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(prefix)
      rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
        VariableSubstitutor::Rerender.re_raise_recursion(e)
        return nil
      end
      next unless base
      list = base.raw
      next unless list.is_a?(Array) || list.is_a?(String)
      in_range = index.negative? ? index >= -list.size : index < list.size
      next if in_range || index == 0
      return AttributeMissWording.attribute_miss_repr_wording(list.is_a?(Array) ? "list" : "str", index.to_s)
    end
    nil
  end

  # Open/close positions of every TOP-level `[...]` group in *expr* -
  # top_level_bracket_contents' depth/quote tracking, keeping the
  # position so a subscript's PREFIX can be evaluated on its own.
  private def self.top_level_bracket_spans(expr : String) : Array({Int32, Int32})
    spans = [] of {Int32, Int32}
    depth = 0
    open = -1
    quote : Char? = nil
    i = 0
    while i < expr.size
      char = expr[i]
      if quote
        if char == '\\' && i + 1 < expr.size
          i += 2
          next
        end
        quote = nil if char == quote
      else
        case char
        when '\'', '"'
          quote = char
        when '(', '['
          depth += 1
          open = i if depth == 1 && char == '['
        when ')', ']'
          if char == ']' && open >= 0 && depth == 1
            spans << {open, i}
            open = -1
          end
          depth -= 1 if depth > 0
        end
      end
      i += 1
    end
    spans
  end

  # The chain walk behind bracket_index_failure_message's mid-chain
  # empty-list index-0 check (issue #515): resolves the root with
  # VariableLookup - the same Krikri-side resolution
  # dict_attribute_miss_name walks with, deliberately not a second
  # evaluation of the whole expression - then steps `.attr` / literal
  # integer `[N]` / `['key']` one at a time. Returns the lazy-list
  # message when a literal 0 lands out of range on an Array with steps
  # still to come; nil for everything else this conservative walk can't
  # pin down (undefined root, a step it doesn't parse, a missing dict
  # key - lenient by the same convention the dict walker keeps - and a
  # chain that ENDS at the out-of-range index, which the trailing walk
  # owns - unless the caller passes *terminal_miss*, which the
  # parenthesized-group probe below does because nothing else answers
  # the chain INSIDE a `(...)` group).
  private def self.plain_chain_empty_list_index0_message(expr : String, vars : Hash(String, JSON::Any),
                                                         terminal_miss : Bool = false) : String?
    base_end = expr.index(/\.|\[/) || expr.size
    current = VariableSubstitutor::VariableLookup.new(vars).resolve(expr[0...base_end])
    return nil unless current

    steps = expr[base_end..].scan(CHAIN_STEP_TOKEN_RE)
    last = steps.size - 1
    steps.each_with_index do |match, i|
      token = match[0]
      if token.starts_with?('[')
        idx = token[1..-2].strip.to_i32?
        return nil unless idx
        raw = current.raw
        return nil unless raw.is_a?(Array)
        in_range = idx.negative? ? idx >= -raw.size : idx < raw.size
        if !in_range && idx == 0 && (terminal_miss || i < last)
          return "#{LAZY_TEMPLATE_LIST_TYPE} object has no element 0"
        end
        return nil unless in_range
        current = raw[idx]
      else
        raw = current.raw
        return nil unless raw.is_a?(Hash) && raw.has_key?(token[1..])
        current = raw[token[1..]]
      end
    end
    nil
  end

  # The group-content half of the empty-list index-0 machinery (issue
  # #2221): a chain that sits INSIDE a `(...)` group escapes the plain
  # shape gate in bracket_index_failure_message (the expression starts
  # with `(`), and its terminal index escapes every later walk (they only
  # see TOP-LEVEL brackets). ansible's lazy list wrapper does not care
  # about either - the miss is the wrapper's own element error however
  # deeply the chain is nested - so each group's filter-chain HEAD is
  # walked with terminal_miss on.
  private def self.parenthesized_chain_index0_message(expr : String, vars : Hash(String, JSON::Any)) : String?
    parenthesized_groups(expr).each do |content|
      head = VariableSubstitutor::FilterEngine.split_chain(content).first?.try(&.strip)
      next unless head && head.matches?(PLAIN_CHAIN_WITH_CALLS_SHAPE)
      if msg = plain_chain_empty_list_index0_message(head, vars, terminal_miss: true)
        return msg
      end
    end
    nil
  end

  # The `[` that opens the bracket group closing at *expr*'s very last
  # character (top-level: outside quotes and any `(`/`[`/`{` nesting) -
  # nil when the expr doesn't end with a top-level index at all.
  private def self.trailing_top_level_bracket_index(expr : String) : Int32?
    return nil unless expr.ends_with?(']')

    open : Int32? = nil
    depth = 0
    quote_state = VariableSubstitutor::QuoteScanState.new
    expr.each_char_with_index do |char, i|
      if quote_state.quoted?
        quote_state.feed(char)
      elsif quote_state.enter(char)
      elsif char == '['
        open = i if depth == 0
        depth += 1
      elsif char == ']'
        depth -= 1
      end
    end
    return nil unless open

    depth = 0
    quote_state = VariableSubstitutor::QuoteScanState.new
    # Scan from `open` (exclusive of the final `]` itself): the group only
    # counts as the trailing index when its own matching close is the
    # expression's last character - any close that brings the depth back
    # to zero earlier means the last top-level `[` closed mid-expression
    # (`x[0] + y`, not an index shape at all).
    (open...(expr.size - 1)).each do |i|
      char = expr[i]
      if quote_state.quoted?
        quote_state.feed(char)
      elsif quote_state.enter(char)
      elsif char == '['
        depth += 1
      elsif char == ']'
        depth -= 1
        return nil if depth == 0
      end
    end
    open
  end

  # The plain-chain operands of a `when:`-style expression, for the probe's
  # operand walk. A quoted literal INSIDE a bracket key is part of the chain
  # (`hostvars['localhost']['skip_vm_check']`), so blanking every quoted
  # span leaves `hostvars[ ][ ]` - a shape the walker cannot type - and a
  # miss on the hostvars entry then falls back to 'dict' where real Ansible
  # names its HostVarsVars wrapper (issue #1595, live-verified vs 2.21.6).
  # Quoted spans are still skipped so a chain that only appears inside a
  # string literal is never mistaken for an operand.
  # A chain directly followed by `(` is a METHOD call, not a dict-key read
  # (`getent_on_group.values()`): the regex above stops before the parens,
  # and feeding that truncated head to dict_attribute_miss_name reported a
  # dict miss on the method name, overriding the engine's real failure on a
  # later operand (`object of type 'bool' has no attribute 'values'`, issue
  # #3162). Leave called chains to the engine's own wording.
  private def self.plain_chain_operands(expr : String) : Array(String)
    spans = quoted_literal_spans(expr)
    operands = [] of String
    expr.scan(QUOTED_KEY_CHAIN_SHAPE).each do |match|
      start = match.begin(0)
      next if spans.any? { |(from, upto)| start >= from && start < upto }
      next if expr[(start + match[0].size)..].lstrip.starts_with?('(')
      operands << match[0]
    end
    operands
  end

  private def self.quoted_literal_spans(expr : String) : Array({Int32, Int32})
    spans = [] of {Int32, Int32}
    quote_state = VariableSubstitutor::QuoteScanState.new
    from = 0
    expr.each_char.with_index do |char, i|
      if quote_state.quoted?
        # An escaped quote stays inside the literal (issue #3530): only
        # the unescaped closing quote ends the span, recorded just past it.
        quote_state.feed(char)
        spans << {from, i + 1} unless quote_state.quoted?
      elsif quote_state.enter(char)
        from = i
      end
    end
    spans
  end

  # A quoted-key chain that sits INSIDE a larger expression (`{item['k']: 1}`,
  # `combine({item['k']: 1})`, `item['k'] == 'x'`) and misses on a SCALAR
  # base. Jinja's getitem falls back to getattr there, so the read is
  # undefined exactly like a dict miss - but the engine's scalar branches
  # hand back the shared, hintless undefined, which never raises even under
  # the strict probe, and dict_attribute_miss_name only walks a whole plain
  # chain. Result: the miss stayed silent and the undefined silently became
  # a dict literal's key (rendered as the "\0u" key marker) instead of
  # failing arg finalization. b1-systems.suseconnect (issue #2330,
  # live-verified vs ansible-core 2.21.6) hits it through a check-mode
  # skip: `with_items: "{{ _status['stdout'] | default([]) }}"` over an
  # empty registered stdout loops once with item "", so
  # `suseconnect_status | combine({item['identifier']: {...}})` must fail
  # with "object of type 'str' has no attribute 'identifier'".
  #
  # Deliberately narrow, the way mid_chain_index_failure_message is:
  # - the WHOLE expression (and a direct `(`-argument) is left to the
  #   existing chain probes, which already word those misses;
  # - an operand answered by an undefined-tolerant first filter
  #   (`| default(...)`) is skipped, and so is any expression carrying the
  #   operators that may skip or tolerate the read (see the keyword
  #   carve-out below);
  # - a match inside a quoted literal is never an operand, and the miss has
  #   to be the FINAL step of a chain whose prefix is a bare identifier path
  #   resolving to a scalar - anything richer (a dynamic `hostvars[x]` key,
  #   nested brackets, calls) is declined rather than evaluated
  #   speculatively, so today's lenient behavior is kept.
  def self.nested_quoted_key_miss_message(expr : String, vars : Hash(String, JSON::Any)) : String?
    return nil unless expr.includes?("['") || expr.includes?("[\"")
    stripped = expr.strip
    # The same keyword carve-out mid_chain_index_failure_message uses:
    # `is`-tests and the ternary/boolean operators may make Ansible never
    # evaluate the read at all (`false and item['x']` renders False),
    # so those shapes keep the lenient behavior that matches them today.
    return nil if stripped.matches?(/\b(?:if|else|is|and|or|not)\b/)
    quoted = quoted_literal_spans(stripped)
    stripped.scan(QUOTED_KEY_CHAIN_SHAPE).each do |match|
      cand = match[0]
      start = match.begin(0)
      next if quoted.any? { |(from, upto)| start >= from && start < upto }
      next if start.zero? && cand.size == stripped.size
      next if start.positive? && stripped[start - 1] == '('
      step = cand.rindex('[')
      next unless step
      prefix = cand[0...step]
      next unless prefix.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*\z/)
      base = VariableSubstitutor::VariableLookup.new(vars).resolve(prefix)
      next unless base
      next if base.raw.as?(Hash) || base.raw.as?(Array)
      after = stripped[(start + cand.size)..].lstrip
      # split_chain drops the empty head a leading `|` produces, so the
      # first filter is part 0 here.
      if after.starts_with?('|')
        first_filter = VariableSubstitutor::FilterEngine.split_chain(after)[0]?
        next if first_filter && undefined_tolerant_filter?(first_filter)
      end
      next unless missing_key = dict_attribute_miss_name(cand, vars)
      return dict_attribute_miss_message(missing_key, miss_type)
    end
    nil
  end

  # The strict-undefined PROBE for missing-attribute access on NATIVE
  # dict/list/scalar values (ansible-core 2.19 StrictUndefined semantics,
  # live-verified against 2.19.11): re-evaluates *expr* ONCE on the
  # krikri-jinja engine with the strict-undefined environment and returns
  # Ansible's error message when a defined-but-missing attribute/key read
  # was actually CONSUMED (comparison operand, interpolation, filter
  # input/argument, arithmetic operand, boolean coercion, ternary
  # condition, any `is <test>` other than defined/undefined) - nil when
  # the expression only tolerated the miss the way real Ansible does
  # (`is defined`/`is undefined`, `| default(...)`, `.get(...)`, a
  # short-circuited and/or arm, `default(omit)` flowing into a task arg).
  #
  # The caller gates this on a cheap miss SIGNAL (KrikriJinja.miss_count
  # delta across the lenient evaluation - a signal means some lookup
  # produced an undefined value somewhere in the span), so spans that
  # resolve cleanly never pay the second evaluation, and the lenient
  # pipeline's output is untouched whenever the probe declines to raise.
  # A signal is only a hint: the probe's own strict evaluation is the sole
  # authority, with real Jinja's short-circuit and tolerate shapes, so a
  # false-positive signal costs one wasted evaluation and nothing else.
  #
  # Deliberately declines to raise for shapes whose strict handling is
  # owned elsewhere with (possibly different) real-Ansible wording: an
  # out-of-range list index ("has no element N" / "... no attribute 5" -
  # bracket_index_failure_message's machinery) - those keep the existing
  # behavior rather than risk a wording regression. Also returns nil for
  # every non-undefined engine failure (unknown construct, syntax gap):
  # the probe must never turn an evaluator capability gap into a task
  # failure - the lenient pipeline stays the fallback for those.
  # The source spelling of an engine-blamed attribute name carrying an
  # escaped quote/backslash: the engine unescapes the key it subscripts
  # with (`a"]b`), while real ansible-core 2.21.6 words the miss with
  # the backslash still showing (`a\\"]b`, issue #3530) - that is the
  # spelling dict_attribute_miss_name walks with, so the probe's
  # blamed-name match must compare the other way round.
  private def self.blamed_key_source_spelling(blamed : String) : String?
    return nil unless blamed.includes?('"') || blamed.includes?("\\")
    String.build do |io|
      i = 0
      while i < blamed.size
        char = blamed[i]
        if char == '"' || char == '\\'
          io << '\\' << char
        else
          io << char
        end
        i += 1
      end
    end
  end

  def self.strict_undefined_probe_failure(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : StrictUndefinedFailure?
    # A compile-time-invalid filter/test name declines the probe: ansible-core
    # COMPILES the whole template before evaluating any operand, so real fails
    # such an expression with the Syntax error wording no matter which clause
    # would have been evaluated first - the probe must not preempt that
    # wording with an undefined-value message raised off an earlier operand
    # (`when: ansible_os_family == 'Debian' and release | version_compare(...)`
    # with gather_facts: false raised "'ansible_os_family' is undefined" where
    # real raises "No filter named 'version_compare'.").
    return nil if ConditionalEvaluator.compile_time_name_error?(expr, vars)
    # The probe's reads are speculative (real templates the expression
    # once), so they narrow to the members *expr* actually reaches -
    # otherwise a loop item's tagged member would warn again here for a
    # clause that reads only its siblings (issue #2183).
    undefined = VariableSubstitutor::ExpressionReadPaths.with_scope(expr, vars) do
      VariableSubstitutor::JinjaRenderer.evaluate_structured_undefined(expr, vars, decode)
    end
    if undefined
      # A filter that consumes its undefined operand propagates the marker as
      # the call's result (ansible's _invoke_plugin catches MarkerError and
      # returns the marker), so the expression evaluates to an undefined
      # value instead of raising. Outside a tolerant consumer, that undefined
      # result is the same failure the template engine would raise when the
      # span finalizes. A false else-less inline conditional is excluded: it
      # has its own storage-refusal wording (issue #2916).
      return nil if undefined.is_a?(KrikriJinja::CondExprUndefined)
      if failure = strict_undefined_failure_for_message(KrikriJinja.undefined_message(undefined), expr, vars)
        return failure
      end
      if wording = structured_or_dict_undef_wording(undefined, expr, vars)
        blamed = undefined.attribute || undefined.key || undefined.name
        return StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
      end
      return nil
    end
    nil
  rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
    raise e
  rescue e : KrikriJinja::TemplateError
    # A filter PLUGIN that ran and failed is ansible's own task failure, not
    # a "did this expression consume a missing value" verdict - and the
    # engine re-wraps the resolver's raise (a variable's own value whose
    # `| mandatory` misses) as a RUNTIME TemplateError carrying the same
    # wrapper text. Treating that as "not the undefined class" answered nil
    # and the caller kept the lenient pipeline's output, which for a
    # `default(<templated var> + ...)` fallback was the value's RAW template
    # text passed on to the module (issue #2411: uri got
    # "unknown url type: '{{ gh_assets_github_api }}/repos/{{ ... }}'" where
    # ansible fails the arg finalization on the mandatory miss).
    if (failure = Krikri.mandatory_filter_error_from_wrapped(e.raw_message))
      raise failure
    end
    return nil unless e.kind == KrikriJinja::ErrorKind::Undefined
    if failure = strict_undefined_failure_for_message(e.raw_message, expr, vars)
      return failure
    end
    if wording = structured_or_dict_error_wording(e, expr, vars)
      blamed = e.attribute || e.key || e.undefined_name
      return StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
    end
    nil
  rescue e : UndefinedVariableError | Krikri::LookupPluginError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | RenderExpressionError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
    VariableSubstitutor::Rerender.re_raise_recursion(e)
    nil
  end

  # Hand-rolled dict/hostvars walks take precedence over the engine's
  # plain object_type when the expression is a shape they know (hostvars
  # entries are HostVarsVars, a missing host is hostvars['name'], an
  # escaped-quote key keeps its source spelling).
  private def self.accept_dict_chain_miss(missing_key : String) : String?
    type = @@miss_type
    host = @@miss_hostvars_host
    message = dict_attribute_miss_message(missing_key, type)
    return message if host || type.in?("dict", "HostVarsVars")
    nil
  end

  def self.dict_chain_or_key_piece_word(expr : String, vars : Hash(String, JSON::Any)) : String?
    if missing_key = dict_attribute_miss_name(expr, vars)
      if message = accept_dict_chain_miss(missing_key)
        return message
      end
    end
    top_level_bracket_contents(expr).each do |content|
      top_level_operand_pieces(content).each do |piece|
        piece = piece.strip
        next unless piece.matches?(PLAIN_CHAIN_SHAPE)
        if missing_key = dict_attribute_miss_name(piece, vars)
          if message = accept_dict_chain_miss(missing_key)
            return message
          end
        end
      end
    end
    nil
  end

  def self.structured_or_dict_error_wording(error : KrikriJinja::TemplateError, expr : String,
                                            vars : Hash(String, JSON::Any)) : String?
    return nil if dotted_numeric_index_chain?(expr)
    structured = AttributeMissWording.structured_miss_wording(error.object_type, error.attribute, error.key)
    return nil unless structured
    if wording = dict_chain_or_key_piece_word(expr, vars)
      return wording
    end
    structured
  end

  def self.structured_or_dict_undef_wording(undefined : KrikriJinja::Undefined, expr : String,
                                            vars : Hash(String, JSON::Any)) : String?
    return nil if dotted_numeric_index_chain?(expr)
    structured = AttributeMissWording.structured_miss_wording(undefined.object_type, undefined.attribute, undefined.key)
    return nil unless structured
    if wording = dict_chain_or_key_piece_word(expr, vars)
      return wording
    end
    structured
  end

  # Structured miss wordings from the engine's own metadata. Nil when the
  # Undefined/TemplateError carries no object_type + attribute/key (a plain
  # missing name, an undefined source template, a chainable marker).
  def self.strict_undefined_failure_from_undef(undefined : KrikriJinja::Undefined) : StrictUndefinedFailure?
    wording = AttributeMissWording.structured_miss_wording(undefined.object_type, undefined.attribute, undefined.key)
    return nil unless wording
    blamed = undefined.attribute || undefined.key || undefined.name
    StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
  end

  def self.strict_undefined_failure_from_template_error(error : KrikriJinja::TemplateError) : StrictUndefinedFailure?
    wording = AttributeMissWording.structured_miss_wording(error.object_type, error.attribute, error.key)
    return nil unless wording
    blamed = error.attribute || error.key || error.undefined_name
    StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
  end

  # A dotted chain ending in a numeric segment (`s.stdout_lines.1`) is the
  # hand-rolled walk's shape: ansible's strict re-check falls back to the
  # root variable name there rather than a list-attribute wording.
  private def self.dotted_numeric_index_chain?(expr : String) : Bool
    dot = expr.rindex('.')
    return false unless dot
    tail = expr[(dot + 1)..]
    return false if tail.empty?
    tail.each_char.all?(&.ascii_number?)
  end

  def self.engine_structured_undefined_failure(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : StrictUndefinedFailure?
    return nil if probe_has_side_effecting_call?(expr, vars)
    undefined = VariableSubstitutor::JinjaRenderer.evaluate_structured_undefined(expr, vars, decode)
    if undefined
      if wording = structured_or_dict_undef_wording(undefined, expr, vars)
        blamed = undefined.attribute || undefined.key || undefined.name
        return StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
      end
      return nil
    end
    nil
  rescue e : KrikriJinja::TemplateError
    if e.kind == KrikriJinja::ErrorKind::Undefined
      if wording = structured_or_dict_error_wording(e, expr, vars)
        blamed = e.attribute || e.key || e.undefined_name
        return StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute"))
      end
    end
    nil
  rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
    raise e
  rescue e
    VariableSubstitutor::Rerender.re_raise_recursion(e)
    nil
  end

  # Maps one undefined-failure message to the shared StrictUndefinedFailure
  # wording, applying the mandatory-plugin, dict-miss and chain rewrites.
  private def self.strict_undefined_failure_for_message(msg : String, expr : String, vars : Hash(String, JSON::Any)) : StrictUndefinedFailure?
    # `missing | mandatory` reaches the mandatory FILTER PLUGIN in ansible,
    # which fails the task with its own wrapper (not the plain undefined
    # wording) - live-verified vs 2.21.6 for when:, failed_when:, until:
    # and assert: alike. The strict engine raises on the bare operand
    # before any filter runs, so raise the plugin failure from here (the
    # same wording raise_if_strict_undefined produces for a `{{ }}` span).
    if Krikri.undefined_filter_chain_source(expr.strip, vars) &&
       Krikri.chain_first_filter?(expr.strip, "mandatory")
      raise Krikri.mandatory_filter_error(expr.strip, vars)
    end
    # The engine words a dict-subscript miss from the key's STRINGIFIED
    # form, which loses a non-string key's type and truthiness - exactly
    # the information ansible's wording turns on ({} key -> the lazy-dict
    # "no element {}" shape, int/bool/dict key -> the unquoted repr
    # "attribute {'x': 1}"). The structured chain walker sees the real
    # JSON key values, so when it can name the miss on this very
    # expression its wording wins; anything it declines (undefined key
    # expression, non-plain-chain shape) keeps the engine's rewording.
    if msg.includes?("has no attribute") && (missing_key = Krikri.dict_attribute_miss_name(expr, vars))
      return StrictUndefinedFailure.new(Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type), missing_key, true)
    end
    # The engine words a dict/list SUBSCRIPT miss with its plain container
    # type ("list object has no element 9"), which ansible rewrites from the
    # key's real truthiness (dict_attribute_miss_message), so that shape is
    # declined here. A message that already names ansible's lazy container
    # comes from a filter's own consumed marker (groupby's integer
    # attribute on a dict, issue #2805) - that is real's wording verbatim.
    if msg.includes?("has no element") && !msg.includes?(LAZY_TEMPLATE_DICT_TYPE) && !msg.includes?(LAZY_TEMPLATE_LIST_TYPE)
      return nil
    end
    return nil if msg.matches?(/has no attribute '\d+'\z/)
    # A `when:` probe hands the WHOLE condition here (`hostvars[master_item].
    # redis_role == "master"`), which is no plain chain, so the walker above
    # declines it even though the miss sits on one plain-chain OPERAND whose
    # container Ansible still types - the redis_cluster round 29884671
    # reported "object of type 'dict' has no attribute 'redis_role'" where
    # real Ansible blames the hostvars entry's HostVarsVars wrapper
    # (live-verified vs 2.19.11). Walk the expr's plain-chain operands and
    # let the one carrying the blamed attribute name the miss; a blamed
    # attribute no candidate explains keeps the engine's own wording.
    if msg.includes?("has no attribute") && (blamed = msg.match(/has no attribute '([^']+)'\z/))
      plain_chain_operands(expr).each do |cand|
        if (missing_key = Krikri.dict_attribute_miss_name(cand, vars)) && missing_key == blamed[1]
          return StrictUndefinedFailure.new(Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type), missing_key, true)
        end
      end
      # A key spelled with an escaped quote (`["a\\"]b"]`) reaches the
      # engine unescaped, so its blamed name has no backslash while the
      # dict walk above (and real ansible-core 2.21.6's wording) keep
      # the source spelling `a\\"]b` (issue #3530). Accept the
      # unescaped spelling too and let the walker's wording win.
      if (blamed_key = blamed_key_source_spelling(blamed[1])) &&
         (missing_key = Krikri.dict_attribute_miss_name(expr, vars)) &&
         missing_key == blamed_key
        return StrictUndefinedFailure.new(Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type), missing_key, true)
      end
    end
    # The engine reports a missing attribute in Jinja2's own wording
    # ("'dict object' has no attribute 'x'"); ansible-core 2.19's
    # templar words the same failure "object of type 'dict' has no
    # attribute 'x'" (live-verified matrix, all of arg/when/loop/
    # template contexts) - with the empty-string-key lazy-dict shape
    # the shared rewording folds in.
    msg = jinja_attribute_miss_wording(msg)
    # A consumed undefined the engine blames on a name that IS defined
    # means the name's own stored value is a template that fails to
    # render (`badvar: "{{ undefined_deep }}"` consumed by
    # `"{{ 'a' ~ badvar ~ 'b' }}"`): the engine saw the demoted
    # Undefined prepare_var hands it for the failing value, but real
    # reports the INNERMOST failure ("'undefined_deep' is undefined",
    # live-verified vs 2.19.11, arg-finalization p12 probe and the
    # handler-name warning), so follow the chain into the value before
    # settling for the outer name.
    if chain = chain_failure_failure(msg, vars)
      return chain
    end
    blamed = undefined_fallback_blamed_name(expr, vars) || undefined_message_blamed_name(msg)
    StrictUndefinedFailure.new(msg, blamed, msg.includes?("has no attribute"))
  end

  def self.strict_undefined_probe_message(expr : String, vars : Hash(String, JSON::Any), decode : Bool = true) : String?
    strict_undefined_probe_failure(expr, vars, decode).try(&.message)
  end

  # The ONE answer to "did this expression's lenient evaluation consume a
  # missing attribute/key, and therefore fail with that miss?": the strict
  # probe's message, or nil when the miss was tolerated (or no miss
  # happened at all). Every strict-undefined EMITTER asks here - the
  # task-arg/set_fact span, the structured-arg seam, a nested templated
  # value, a loop source - so a new call site inherits the wording instead
  # of re-deriving it (this message has had to be re-fixed at call site
  # after call site; see the emitters below).
  #
  # *signal_before* is KrikriJinja.miss_count sampled before the lenient
  # evaluation: a delta means some lookup produced an undefined value
  # somewhere in the span, and only then is the (expensive) probe worth a
  # second evaluation. A value that is itself template text can fail
  # without moving that counter, so strict_probe_candidate? is ORed in. The
  # probe stays the sole authority - a miss signal is only a hint - and a
  # side-effecting lookup(...)/query(...) is never evaluated twice.
  def self.consumed_miss_failure(expr : String, vars : Hash(String, JSON::Any), signal_before : Int32, share_lookups : Bool = false, decode : Bool = true) : StrictUndefinedFailure?
    return nil unless KrikriJinja.miss_count > signal_before || strict_probe_candidate?(expr, vars)
    return nil if probe_has_plugin_filter_call?(expr, vars)
    return nil if probe_has_side_effecting_call?(expr, vars) && (!share_lookups || expr.matches?(/\bundef\s*\(/))

    # The probe resolves every name *expr* reads, and a variable whose own
    # stored value is still template text gets re-rendered while it does.
    # real ansible-core renders that value at this use site, inheriting the
    # strictness of the templating operation reading it - so the span must
    # be active here even for callers that never entered one. Without it the
    # nested render stayed lenient: a chain whose inner miss a tolerant
    # filter answered (`v | regex_replace(...)` over a missing attribute)
    # fabricated an empty string, the probe saw a clean evaluation, and the
    # task skipped where real fails (issue #2432: amtega.gitlab_mr_fact's
    # `loop: "{{ range(total_pages | int) | list }}"`, total_pages being
    # `{{ last_link | regex_replace(...) }}` over a skipped uri result whose
    # dict has no `link`). Emitters that already entered the span just nest
    # the depth, so owning it here is safe.
    VarSubstitutor.enter_strict_span
    begin
      strict_undefined_probe_failure(expr, vars, decode)
    ensure
      VarSubstitutor.exit_strict_span
    end
  end

  def self.consumed_miss_message(expr : String, vars : Hash(String, JSON::Any), signal_before : Int32) : String?
    consumed_miss_failure(expr, vars, signal_before).try(&.message)
  end

  # The structural blamed name behind a strict-undefined failure when the
  # engine only handed back a message (probe paths): the first missing
  # plain-chain operand or bare identifier, skipping keywords, filter/test
  # names, and quoted literals.
  def self.undefined_fallback_blamed_name(expr : String, vars : Hash(String, JSON::Any)) : String?
    text = expr.strip
    return nil if text.empty?
    candidates = [] of String
    plain_chain_operands(text).each do |cand|
      if missing_key = dict_attribute_miss_name(cand, vars)
        candidates << missing_key
        next
      end
      root = cand.split(/[\.\[]/, 2)[0]
      unless vars.has_key?(root) || NON_VAR_ROOT_NAMES.includes?(root) || JINJA_LITERAL_BAREWORDS.includes?(root)
        candidates << root
      end
    end
    stripped = text.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
    skipped = Set{"if", "else", "elif", "for", "in", "is", "defined", "undefined", "recursive", "loop"}
    stripped.scan(/[A-Za-z_][A-Za-z0-9_]*/) do |match|
      token = match[0]
      at = match.begin(0)
      next if at > 0 && stripped[at - 1] == '.'
      after = at + token.size
      next if after < stripped.size && stripped[after] == '('
      before = stripped[0...at].rstrip
      next if before.ends_with?('|') || before.ends_with?(" is") || before.ends_with?(" is not")
      next if skipped.includes?(token) || JINJA_LITERAL_BAREWORDS.includes?(token) || NON_VAR_ROOT_NAMES.includes?(token)
      candidates << token unless vars.has_key?(token)
    end
    unique = candidates.uniq
    unique.size == 1 ? unique[0] : nil
  rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | RenderExpressionError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
    VariableSubstitutor::Rerender.re_raise_recursion(e)
    nil
  end

  # The innermost strict-failure of the templated value owned by the name
  # a strict probe blamed, or nil when the name's value renders fine (the
  # outer message was a genuine miss) or the name is not a plain `{{ }}`
  # template at all.
  def self.chain_failure_failure(msg : String, vars : Hash(String, JSON::Any)) : StrictUndefinedFailure?
    m = msg.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
    return nil unless m
    raw = vars[m[1]]?.try(&.as_s?)
    return nil unless raw && raw.includes?("{{") && !raw.includes?("{%") && !raw.includes?("{#")
    return nil if VarSubstitutor.verbatim_var?(vars, m[1], raw)
    begin
      VarSubstitutor.new(vars: vars).substitute(raw, strict: true)
      nil
    rescue e : UndefinedVariableError
      StrictUndefinedFailure.new(e.message.to_s, e.blamed_name || undefined_message_blamed_name(e.message), e.attribute_miss?)
    end
  end

  # Whether *expr* references any variable whose stored value is itself
  # template text - a cheap syntactic pre-filter for the strict probe's
  # second trigger. The engine's miss signal does not fire when a
  # demoted Undefined flows through `~`/arithmetic (the resolver hands
  # the engine its own Undefined without the context's miss counter), so
  # a chained failing value (`badvar: "{{ undefined_deep }}"` consumed by
  # `"{{ 'a' ~ badvar ~ 'b' }}"`) must be probed even on a clean signal:
  # the probe's own strict evaluation is what raises, and a tolerated
  # shape (`badvar | default('x')`, live-verified vs 2.19.11) probes
  # clean and costs one extra evaluation.
  def self.strict_probe_candidate?(expr : String, vars : Hash(String, JSON::Any)) : Bool
    # An `undef(...)` call is itself the failure the probe exists to
    # surface (the hint rides on the strict undefined it returns): the
    # engine evaluates it through the registered global and never
    # produces a miss-signal or a templated-var reference, so without
    # this the lenient "undefined" sentinel rendered untouched (same
    # round 5460361 role shape).
    return true if expr.matches?(/\bundef\s*\(/)
    scan = expr.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
    scan.scan(/[A-Za-z_][A-Za-z0-9_]*/).each do |ref|
      raw = vars[ref[0]]?.try(&.as_s?)
      return true if raw && raw.includes?("{{")
    end
    false
  end

  # Whether *expr* must NOT be probed because a second evaluation would
  # run side-effecting lookups or custom filter plugins twice (the same
  # convention bracket_index_failure_message applies to its own probe).
  # Lookups match call syntax (whitespace allowed before the paren, only
  # outside quoted text) so `lookup ('url', ...)` and `q(...)` count while
  # a literal `'lookup('` or `mylookup(...)` does not.
  def self.probe_has_side_effecting_call?(expr : String, vars : Hash(String, JSON::Any)? = nil) : Bool
    return true if side_effecting_call_syntax?(expr)
    vars ? probe_has_plugin_filter_call?(expr, vars) : false
  end

  LOOKUP_CALL_SITE = /\b(?:lookup|query|q)\s*\(/
  READ_LOOKUP_CALL = /\b(?:lookup|query|q)\s*\(\s*['"](?:ansible\.(?:builtin|legacy)\.)?(?:env|vars|varnames|file|fileglob|first_found|items|list|dict|flattened|together|nested|subelements|sequence|indexed_items|ini|csvfile|config)['"]/

  # Whether every lookup call in *expr* is a built-in that only reads (no
  # errors=, whose warning would print once per evaluation) and the span
  # has no custom filter_plugins call. Such a span can be re-evaluated by a
  # fallback without running any side effect; a span with no lookup returns
  # false so a custom-filter-only expression is not mistaken for one.
  def self.lookup_calls_read_only?(expr : String, vars : Hash(String, JSON::Any)) : Bool
    sites = expr.scan(LOOKUP_CALL_SITE).size
    sites > 0 && !expr.includes?("errors=") &&
      sites == expr.scan(READ_LOOKUP_CALL).size &&
      !probe_has_plugin_filter_call?(expr, vars)
  end

  private def self.side_effecting_call_syntax?(expr : String) : Bool
    scan = expr.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
    scan.matches?(/\b(?:lookup|query|q)\s*\(/)
  end

  # A `map('bump', ...)` / `select` / `reject` / `selectattr` call names its
  # filter or test as a quoted string argument, not after a `|`, so the pipe
  # scan cannot see it even though Jinja still dispatches a role-local filter
  # plugin from there.
  FILTER_CALL_ARG_SITE = /\b(?:map|select|reject|selectattr)\s*\(\s*(?:'([A-Za-z_][A-Za-z0-9_.]*)'|"([A-Za-z_][A-Za-z0-9_.]*)")/

  # A role-local/playbook-adjacent `filter_plugins/*.py` filter runs in a
  # child python process, so a probe re-evaluating a span that calls one
  # would run its side effects a second time. The filter-name inventory
  # comes from the same sources the renderer resolves custom filters from.
  def self.probe_has_plugin_filter_call?(expr : String, vars : Hash(String, JSON::Any)) : Bool
    return false unless expr.includes?('|') || expr.includes?('(')
    scan = expr.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
    filters = [] of String
    scan.scan(/\|\s*([A-Za-z_][A-Za-z0-9_.]*)/) do |match|
      name = match[1]
      filters << name unless builtin_filter_name?(name)
    end
    expr.scan(FILTER_CALL_ARG_SITE) do |match|
      next if quoted_literal_at?(expr, match.begin(0))
      name = match[1]? || match[2]? || next
      filters << name unless builtin_filter_name?(name)
    end
    return false if filters.empty?
    sources = PythonFilterRunner.find_sources(
      vars["role_path"]?.try(&.as_s?), vars["playbook_dir"]?.try(&.as_s?)
    )
    return false if sources.empty?
    names = PythonFilterRunner.filter_names(sources)
    return false if names.empty?
    filters.any? { |name| names.includes?(name) }
  end

  private def self.quoted_literal_at?(expr : String, index : Int32) : Bool
    quote = nil
    escaped = false
    expr.each_char_with_index do |character, position|
      break if position >= index
      if quote
        if escaped
          escaped = false
        elsif character == '\\'
          escaped = true
        elsif character == quote
          quote = nil
        end
      elsif character == '\'' || character == '"'
        quote = character
      end
    end
    !quote.nil?
  end

  private def self.builtin_filter_name?(name : String) : Bool
    bare = name
    {"ansible.builtin.", "ansible.legacy.", "community.general."}.each do |prefix|
      bare = bare.lchop(prefix) if bare.starts_with?(prefix)
    end
    FilterNames::DISPATCH_SET.includes?(bare) || FilterNames::ENGINE_ONLY_SET.includes?(bare) ||
      FilterNames::DISPATCH_SET.includes?(name) || FilterNames::ENGINE_ONLY_SET.includes?(name)
  end

  module VariableSubstitutor
    # Raised when re-templating a value's own `{{ }}` text exceeds
    # MAX_RETEMPLATING_DEPTH - the shape of a mutually-templated variable
    # pair (`a: "{{ b }}"` / `b: "{{ a }}"`), where resolving a re-renders
    # b, whose value re-resolves a, forever. ansible-core fails the
    # task with "Recursive loop detected in template"; this engine
    # previously blew the C stack and crashed the whole process.
    class TemplateRecursionError < Exception
      # Defining Origin block and variable name of the lazy value whose
      # re-render tripped the recursion guard (see
      # VarSubstitutor.current_preparing_var_origin) - the innermost cause
      # stanza real prints at the variable's value token.
      property origin : String?
      property variable_name : String?
    end

    # Raised when a `{{` span in a plain task param/var value has no
    # closing `}}` at all (`{{ var`) or has a stray single `}` before it
    # (`{{ var }`) - the kostiantyn-nemchenko.patroni round-72000 open
    # gap. ansible-core's Jinja2 hard-errors on both shapes
    # (live-verified 2.19.4: "Syntax error in template: unexpected '}'"
    # and "Syntax error in template: unexpected end of template, expected
    # 'end of print statement'."), where this engine's scanner used to
    # copy the malformed text through verbatim and keep playing on.
    class TemplateSyntaxError < Exception
      include TemplatedOriginSpan
    end

    # A template whose RENDER failed, with real ansible's own wording already
    # in the message: "Error rendering template: No filter named 'failed'
    # found." is what real reports for a filter name in an if condition or a
    # conditional expression, which Jinja only resolves when that frame runs
    # (issue #2293). A TemplateSyntaxError subclass, so every existing rescue
    # that carries a template's own failure text through unchanged takes it.
    class TemplateRenderError < TemplateSyntaxError
    end

    # The ONE shared dotted-path walker for plain hash navigation
    # (`result.rc`, `ansible_facts.os_family`) - resolves *parts* (the
    # split of a dotted expression) against *base* by successive Hash
    # lookups, nil on the first miss or on a non-Hash hop. VariableLookup
    # keeps its own richer walker ON PURPOSE (it also handles list
    # indexing, numeric dot-indexing and method calls).
    def self.walk_dotted_path(base : JSON::Any, parts : Indexable(String)) : JSON::Any?
      current = base
      parts.each do |part|
        hash = current.as_h?
        return nil unless hash
        current = hash[part]?.try { |member| UnsafeValues.with_native_type(member) }
        return nil unless current
      end
      current
    end

    # One memoized whole-span evaluation: the JSON form every caller stores,
    # plus the engine's own value when the JSON form cannot carry its Python
    # type (see Rerender.whole_span_typed).
    record SpanEvaluation, json : JSON::Any, boxed : KrikriJinja::AnyValue?, undefined : Bool = false

    # One memoized prepared-variable value for a pure whole-span alias
    # (`v2: "{{ v1 }}"` chains): per templating operation, so every level of
    # a lazy alias chain is resolved once instead of re-probed per parent.
    record PrepareVarMemoEntry, json : JSON::Any?, boxed : KrikriJinja::AnyValue?

    # Shared recursive re-templating helpers: re-render a value whose raw
    # form is still a String containing Jinja markers. Algorithm:
    # - nil/untouched values pass through unchanged (also when *vars* is
    #   nil - FilterEngine's optional-context case).
    # - `{%`/`{#` block tags or comments go through the FULL Jinja engine
    #   renderer (ExpressionEvaluator has no concept of block tags).
    # - exactly one `{{ }}` span spanning the WHOLE string goes through
    #   ExpressionEvaluator directly - the only path that preserves a
    #   non-string result type.
    # - anything else (multiple spans, literal text around a span) goes
    #   through VarSubstitutor#substitute.
    # VariableLookup keeps its own copy ON PURPOSE: it routes the mixed/
    # multi-span case through JinjaRenderer instead of VarSubstitutor, a
    # deliberate behavioral difference fixed after real-host bugs.
    module Rerender
      # Process-wide, not per-instance: every recursion level constructs
      # fresh evaluator/substitutor objects, exactly like the block-tag
      # escalation guard below (same reasoning, same limit). Cooperative
      # scheduling makes the check-and-increment race-free.
      @@retemplating_depth = 0
      MAX_RETEMPLATING_DEPTH = 50

      # The message ansible-core's Templar raises for the same shape
      # (TemplateRecursionError, "recursive loop detected in template
      # string"). Shared with the re-raise helpers below so a krikri-jinja
      # TemplateError wrapping this error (the engine wraps every resolver
      # exception) is recognized by its message and unwrapped back to the
      # real class at the engine boundary.
      RECURSION_ERROR_MESSAGE = "Recursive loop detected in template: maximum recursion depth exceeded"
      RECURSION_ERROR_MARK    = "Recursive loop detected in template"

      # The fallback-rescue convention across both evaluators and the
      # lenient render path (evaluate_expr_dotted's `rescue` -> plain
      # lookup, whole_span_structured's `rescue` -> nil, JinjaRenderer#
      # render's `rescue` -> original text) exists for UNKNOWN constructs,
      # and a TemplateRecursionError is not one: swallowing it made every
      # fallback re-attempt the same cycle (the round-5460170 hang - the
      # guard tripped at the cap over a thousand times in five seconds
      # without the error ever surfacing), and the lenient render's
      # give-back-the-original-text behavior fed the still-templated text
      # back to the outer re-pass loop, which re-rendered it forever.
      # Call this first in any rescue that sits on a re-render path: it
      # re-raises the error (unwrapping the engine's "line N: " prefix
      # when krikri-jinja wrapped it) so the cycle fails the task the way
      # ansible-core does.
      def self.re_raise_recursion(error : Exception) : Nil
        # A template-lookup recursion guard error arrives wrapped by the
        # engine as a TemplateError whose raw message is the final
        # ansible wording. Convert it to the template-lookup failure class
        # (carrying the current template file as its Origin) instead of
        # the mutual-variable TemplateRecursionError wording.
        if template_lookup_recursion?(error)
          path = VarSubstitutor.current_template_file || ""
          raise TemplateRenderUndefinedError.new(Krikri::TemplateLookupRecursion::MESSAGE, path)
        end
        return unless recursion_error?(error)
        if error.is_a?(TemplateRecursionError)
          if error.origin.nil? && (info = VarSubstitutor.current_preparing_var_origin)
            error.origin = info[0]
            error.variable_name = info[1]
          end
          raise error
        end
        # Preserve the engine TemplateRecursionError's raw message (it is
        # the final ansible wording) instead of replacing it with a
        # krikri-specific one; the engine's "line N: " prefix lives only in
        # #message, never in #raw_message. When the recursion happened
        # while rendering a template FILE (a lookup('template') or the
        # template action), the chain's innermost stanza Origins at that
        # file (RC-001..RC-004), exactly like the template-lookup guard
        # branch above.
        if error.is_a?(KrikriJinja::TemplateError) && (path = VarSubstitutor.current_template_file)
          raise TemplateRenderUndefinedError.new(error.raw_message, File.expand_path(path))
        end
        message = error.is_a?(KrikriJinja::TemplateError) ? error.raw_message : RECURSION_ERROR_MESSAGE
        raise VarSubstitutor.recursion_error_with_origin(message)
      end

      def self.recursion_error?(error : Exception) : Bool
        return true if error.is_a?(TemplateRecursionError) || error.is_a?(KrikriJinja::TemplateRecursionError)
        error.is_a?(KrikriJinja::TemplateError) && error.raw_message.includes?(RECURSION_ERROR_MARK)
      end

      # Whether *error* is the template-lookup depth guard's failure
      # (raised raw or wrapped into the engine's TemplateError).
      def self.template_lookup_recursion?(error : Exception) : Bool
        return true if error.is_a?(Krikri::TemplateLookupRecursion::Error)
        error.is_a?(KrikriJinja::TemplateError) &&
          error.raw_message == Krikri::TemplateLookupRecursion::MARKER
      end

      # Runs *block* under the re-templating depth guard. Every entry
      # point that re-renders a variable's own unrendered `{{ }}` value
      # must go through this - a cycle can re-enter through any of them
      # (Rerender.if_templated, VariableLookup#rerender_if_templated,
      # VarSubstitutor#substitute), so the counter has to be shared.
      def self.with_depth_guard(& : -> T) : T forall T
        begin
          enter_retemplating
          yield
        ensure
          exit_retemplating
        end
      end

      # Manual enter/exit pair for call sites whose body can't be a block
      # (VarSubstitutor#substitute_impl wraps a long multi-return body in
      # a method-level ensure instead). Increment before the cap check so
      # enter/exit stay strictly paired and the depth accumulates through
      # nested re-passes; exceeding MAX_RETEMPLATING_DEPTH raises once, at
      # the top (round-5460170).
      def self.enter_retemplating : Nil
        @@retemplating_depth += 1
        if @@retemplating_depth > MAX_RETEMPLATING_DEPTH
          raise VarSubstitutor.recursion_error_with_origin(RECURSION_ERROR_MESSAGE)
        end
      end

      def self.exit_retemplating : Nil
        @@retemplating_depth -= 1
      end

      # Whether *raw* is templated as exactly one `{{ expr }}` span with
      # nothing else in the string - not even whitespace, which Ansible's
      # Environment.concat counts as a TemplateData node of its own: only a
      # template whose whole AST is one output node hands back the
      # expression's own value (everything else goes through the join path
      # and comes out a str). `"{{ v }} "` therefore renders "1.156.0 ", not
      # 1.156.0 - buluma.victoriametrics' `victoriametrics_version2:
      # "{{ ... | regex_search(...) }} "` printed "1.156.0" where ansible
      # printed "1.156.0 " in round29938279 (issue #2272).
      #
      # The verdict is taken on #template_source, the same trailing-newline
      # adjustment every other whole-span check makes: Jinja's lexer drops
      # one trailing newline before parsing, so a `|` block scalar holding a
      # single `{{ }}` is still one output node (#2317). Reading the raw text
      # instead made the native typing below miss that shape entirely -
      # gwerlas.system's `system_manage_storages: |` reached its bare
      # `when:` as the STRING "False\n" where ansible keeps the bool, failing
      # the task on the strict conditional check (issue #2324).
      def self.whole_span_exact?(raw : String) : Bool
        source = template_source(raw)
        source == source.strip && (source.split("{{").size - 1) == 1 && (source.split("}}").size - 1) == 1 &&
          source.starts_with?("{{") && source.ends_with?("}}")
      end

      # The template text Jinja actually tokenizes: its lexer drops exactly
      # ONE trailing newline sequence before parsing
      # (keep_trailing_newline defaults to false and ansible-core never
      # turns it on), so a `|` block scalar - how a role writes a
      # multi-line `{{ ... }}` - is still ONE output node to Ansible, while
      # a LEADING newline or a trailing space after the `}}` is literal
      # text joining a second node (live-verified matrix vs ansible-playbook
      # 2.21.6). Every "is this value one whole span?" verdict reads its
      # source through here: otherwise a multi-line template silently stops
      # being native-typed - gwerlas.system's `system_packages: |` fact
      # (issue #2317) stayed the STRING `"['acl', 'apparmor', ...]"` and its
      # `apt: name: "{{ system_packages }}"` failed the whole run with "No
      # package(s) matching '['acl'' available" where real installed every
      # package in the list.
      def self.template_source(raw : String) : String
        if raw.ends_with?("\r\n")
          raw[0...-2]
        elsif raw.ends_with?('\n') || raw.ends_with?('\r')
          raw[0...-1]
        else
          raw
        end
      end

      # Real ansible renders a template whose AST produces ZERO output
      # nodes (only block tags/comments, no literal text and no `{{ }}`
      # spans) to None, not "". An emptiness coming from spans themselves
      # (`{{ '' }}{{ '' }}`) keeps the string "" those spans own. Every
      # re-render and conditional-result site decides this through here so
      # the gate cannot drift between them (GitHub issue #388, #2991).
      def self.zero_output_blank?(raw : String, rendered : String) : Bool
        (raw.includes?("{%") || raw.includes?("{#")) && rendered.empty?
      end

      # The JSON value a template's rendered text stands for: None when the
      # template produced zero output nodes, the rendered string otherwise.
      def self.rendered_value(raw : String, rendered : String) : JSON::Any
        return JSON::Any.new(nil) if zero_output_blank?(raw, rendered)
        JSON::Any.new(rendered)
      end

      # Whether *raw* is exactly one `{{ }}` span owning the whole value -
      # the native-typing verdict (set_fact and any action plugin whose
      # result keeps the arg's own type, a debug/assert msg element, a
      # re-read variable value) once Jinja's trailing newline is gone
      # (#template_source), quote-aware so a nested `'{{ var }}'` string
      # literal inside the expression stays part of that one span
      # (VarSubstitutor.single_top_level_span?). #whole_span_exact? stays
      # the narrower non-quote-aware form the render-to-text paths use.
      def self.whole_span_top_level?(raw : String) : Bool
        source = template_source(raw)
        source == source.strip && VarSubstitutor.single_top_level_span?(source)
      end

      # ansible-core 2.19 native typing for a WHOLE-single-span
      # `{{ expr }}` value (the template's whole AST is one output node
      # wrapping one expression): the expression's own result TYPE is the
      # value's type, so `{{ 42 }}` is the int 42, `{{ '42' }}` the str
      # "42", `{{ none }}` None - not something re-inferred from the
      # rendered TEXT. The string detour every re-render path used
      # (render to text, then re-type by shape) cannot tell a string
      # expression's output from a number's ("42" either way), so vars
      # like `b: "{{ 42 }}"` stayed strings here while Ansible keeps
      # them ints (live-verified vs ansible-playbook 2.19.11, with the
      # same matrix for list/dict/bool/None). Evaluating the span
      # STRUCTURALLY once (the engine's real typed evaluation) recovers
      # the type at the one point it is still known.
      #
      # Returns nil whenever this path does NOT apply or does not
      # succeed - not a whole single span (multi-span/mixed text, or
      # block tags, which Ansible renders to plain text), the
      # expression genuinely resolves to nothing (Undefined), or the
      # engine cannot evaluate it. A None result comes back as a JSON
      # null JSON::Any, not Crystal nil. Every caller falls back to its
      # pre-existing render-then-retype path on nil, which keeps those
      # shapes' behavior byte-identical: the engine evaluation only ran
      # for a value that then resolves to nothing (no side effects to
      # double), and a strict-undefined failure still fires from the
      # fallback's own strict substitute.
      def self.whole_span_structured(vars : Hash(String, JSON::Any), raw : String) : JSON::Any?
        evaluation = whole_span_evaluation(vars, raw) || return nil
        return nil if evaluation.undefined
        return nil if evaluation.boxed.try(&.raw).is_a?(KrikriJinja::CondExprUndefined)
        evaluation.json
      end

      # The whole-span verdict probe's view (see unresolvable_template_verdict?):
      # the same memoized evaluation, with the undefined marker intact.
      def self.whole_span_result(vars : Hash(String, JSON::Any), raw : String) : SpanEvaluation?
        whole_span_evaluation(vars, raw)
      end

      # #whole_span_structured plus the engine's own value when the JSON
      # form cannot carry its Python type: ansible hands a variable's
      # consumer the object the template produced, so a `dictsort | first`
      # pair stays a tuple and `safe`'s string a Markup for whatever reads
      # the name afterwards (live-verified vs 2.21.6, issue #2890). A
      # stored variable whose own template is a false else-less inline
      # conditional likewise stays Jinja's Undefined rather than becoming
      # the empty string its text render produces (issue #2889).
      def self.whole_span_typed(vars : Hash(String, JSON::Any), raw : String) : Tuple(JSON::Any, KrikriJinja::AnyValue?)?
        whole_span_evaluation(vars, raw, preserve_cond_undefined: true).try { |evaluation| {evaluation.json, evaluation.boxed} }
      end

      private def self.whole_span_evaluation(vars : Hash(String, JSON::Any), raw : String, preserve_cond_undefined : Bool = false) : SpanEvaluation?
        # Untrusted text is data: evaluating its one span is executing it.
        return nil if !whole_span_top_level?(raw) || UnsafeValues.verbatim?(raw)
        inner = raw.strip
        memo = VarSubstitutor.span_memo
        # The `{{ d.update(e) }}{{ d }}` mutate-then-reread idiom (see
        # JinjaRenderer#update_then_reread_merge) persists its merge back
        # onto the variable mid-operation, so its result must never be
        # memoized - a later reference in the same operation has to see the
        # merged value.
        memoizable = !raw.includes?(".update(")
        memo_key = VarSubstitutor.span_memo_key(vars, raw)
        if memo && memoizable && (cached = memo[memo_key]?)
          return cached
        end
        value = with_depth_guard do
          signal_before = KrikriJinja.miss_count
          inner_expr = VarSubstitutor.whole_span_expression(inner)
          typed = if preserve_cond_undefined
                    ExpressionEvaluator.new(vars).evaluate_structured_typed_preserving_cond_undefined(inner_expr)
                  else
                    ExpressionEvaluator.new(vars).evaluate_structured_with_undefined(inner_expr)
                  end
          # Strict-span propagation (see VarSubstitutor.strict_span_active?):
          # a templated variable VALUE re-rendered inside a strict
          # templating operation is rendered strictly in real ansible-core
          # - a `vars:`/defaults value of `{{ d.missing == 'x' }}` used in
          # a module arg fails the task there, not silently (live-verified
          # matrix vs 2.19.11). The probe runs BEFORE the memo write so a
          # raising evaluation is never cached as a value.
          if VarSubstitutor.strict_span_active? &&
             (failure = Krikri.consumed_miss_failure(inner_expr, vars, signal_before, decode: false))
            # ansible-core 2.19 words a nested value whose own template is
            # an undefined-source chain piped FIRST through mandatory with
            # the mandatory filter-plugin wrapper, not the plain undefined
            # error (issue #632, sscheib.openwrt_extroot:
            # `_usb: '{{ usb | mandatory }}'` read through the assert
            # success_msg's `lookup('ansible.builtin.vars', ...)` - the
            # task fails "The filter plugin 'ansible.builtin.mandatory'
            # failed: Mandatory variable 'usb' not defined.", live-verified).
            # The direct `{{ usb | mandatory }}` span already gets that
            # wording from #raise_if_strict_undefined; this probe (which
            # runs for the nested value only) settled for the plain
            # "'usb' is undefined" the strict engine evaluation produced,
            # because the lenient structured evaluation demoted the
            # undefined source to JSON null before the filter could be
            # blamed. Same chain shape, same wording, checked before the
            # probe's own message is used.
            if Krikri.undefined_filter_chain_source(inner_expr, vars) &&
               Krikri.chain_first_filter?(inner_expr, "mandatory")
              raise Krikri.mandatory_filter_error(inner_expr, vars)
            end
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          if typed
            any = typed[0]
            if !preserve_cond_undefined && any.raw.is_a?(KrikriJinja::Undefined)
              if any.raw.is_a?(KrikriJinja::CondExprUndefined)
                SpanEvaluation.new(JSON::Any.new(nil), boxed_span_value(any))
              else
                SpanEvaluation.new(JSON::Any.new(nil), nil, undefined: true)
              end
            else
              SpanEvaluation.new(typed[1], boxed_span_value(any))
            end
          end
        end
        # The cond-expr undefined is only meaningful to the boxed reader
        # that asked for it, so letting it into the shared memo would make
        # whole_span_structured see a JSON null where it previously got nil.
        if value && !value.undefined && !value.boxed.try(&.raw).is_a?(KrikriJinja::CondExprUndefined)
          memo[memo_key] = value if memo && memoizable
        end
        value
      rescue e : UndefinedVariableError
        raise e
      rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
        raise e
      rescue e : Krikri::LookupPluginError
        raise e unless VariableSubstitutor::JinjaVarResolver.materializing_vars?
        # A lookup plugin that RAN and failed while this whole-span value
        # rendered is real ansible's own task failure, never the "does not
        # apply" nil below: real templates the value lazily AT ITS USE SITE,
        # so a `when:`/`assert:`/module-arg read of it fails with the
        # plugin's message. Both callers of this method are exactly that
        # read - prepare_var's unresolvable probe and render_leaf_value -
        # and demoting the failure to nil turned it into a downstream
        # "'<var>' is undefined" (issue #2240's role compares two such role
        # vars in an assert). Only the whole `vars` dict materialization,
        # which resolves names nothing reads, keeps the old leniency.
        nil
      rescue e : KrikriJinja::TemplateError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | RenderExpressionError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
        # A TemplateRecursionError (or the engine's wrapped form of one)
        # must surface, not degrade to the nil "path does not apply"
        # return - that nil sent every caller down its re-render fallback,
        # re-attempting the same cycle forever (the round-5460170 hang).
        Rerender.re_raise_recursion(e)
        # The engine re-wraps the lookup failure as a runtime TemplateError
        # ("line 0: The lookup plugin 'file' failed: ..."), so it needs the
        # same wording match as the arm above.
        if !VariableSubstitutor::JinjaVarResolver.materializing_vars? &&
           (detail = Krikri::LookupPluginError.executed_detail(e.message))
          raise Krikri::LookupPluginError.from_engine_error(detail)
        end
        # A mandatory failure is a task failure in ansible-core, not a
        # "path does not apply" verdict. The engine re-wraps a resolver's
        # filter-plugin failure as a runtime TemplateError carrying the same
        # text after a `line N:` prefix, so match the wording (as the
        # lookup-plugin arm does) and
        # keep the failure: `_ext_usb_device_part: "{{ ... _ext_usb_device
        # ~ 1 }}"` otherwise passed as '' where ansible fails the item
        # with the mandatory message (issue #632).
        if (failure = Krikri.mandatory_filter_error_from_wrapped(e.message))
          raise failure
        end
        nil
      end

      # The value classes a JSON form cannot express: real's filters report
      # these by name (`type_debug` says tuple/Markup) and their reprs differ
      # from a list's/plain str's. A container keeps its JSON round trip,
      # since its own consumers read the structure, not the Python class.
      # A false else-less inline conditional (issue #2889) is the same kind
      # of carrier: its consumer must see Undefined, not JSON null.
      private def self.boxed_span_value(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue?
        case value.raw
        when KrikriJinja::Markup, KrikriJinja::TupleValue, KrikriJinja::RangeValue, KrikriJinja::CondExprUndefined,
             JinjaDateTime::Date, JinjaDateTime::DateTime then value
        end
      end

      # The pure, single-level bare indirection (`x: "{{ y }}"` - no
      # filters, no dotted/bracket access, no surrounding text) whose
      # referenced variable's type is still recoverable without a
      # render-then-reparse round trip. The capture group holds the
      # referenced name.
      BARE_INDIRECTION_RE        = /\A\{\{\s*([A-Za-z_]\w*)\s*\}\}\z/
      MAX_BARE_INDIRECTION_DEPTH = 8

      # Resolves a whole-value bare indirection straight to the referenced
      # variable's own value, preserving its TYPE the way ansible-core
      # 2.19's native typing does: an indirected string stays a string
      # (buluma.bind's `bind_python_version: "{{ bind_default_python_
      # version }}"` against `bind_default_python_version: "3"` must
      # compare equal to the STRING '3'), and an indirected number stays
      # that number (robertdebock.java's `java_version == 8`). The
      # render-then-reparse detour both callers used cannot tell the two
      # apart - the rendered text "3" always re-typed as Int64, so the
      # strict == this branch introduced turned the bind case False.
      # Returns nil whenever the fast path does not apply - not a pure
      # indirection, referenced variable missing, a non-scalar target, or
      # a target that is itself a template this helper cannot resolve
      # structurally - and every caller then falls back to its existing
      # render path, so behavior elsewhere is unchanged.
      def self.bare_indirection_value(vars : Hash(String, JSON::Any), raw : String, depth : Int32 = 0) : JSON::Any?
        return nil if depth > MAX_BARE_INDIRECTION_DEPTH || UnsafeValues.verbatim?(raw)
        match = raw.strip.match(BARE_INDIRECTION_RE)
        return nil unless match
        name = match[1]
        return nil if VarSubstitutor.unsafe_root?(vars, name) || HostvarsContext.origin_unsafe?(vars, name)
        target = vars[name]?
        return nil unless target
        case t = target.raw
        when String
          return nil if VarSubstitutor.verbatim_var?(vars, name, t)
          # The target's value is itself unrendered Jinja: only a further
          # pure indirection can keep the chain's type recoverable here;
          # anything else (filters, surrounding text, block tags) goes
          # back to the caller's render path.
          return bare_indirection_value(vars, t, depth + 1) if Krikri.templated_text?(t)
          target
        when Int64, Float64, Bool, Nil
          target
        end
      end

      # The value a template render must NOT re-render: an unsafe root, a
      # hostvars-derived unsafe origin, or a verbatim value.
      private def self.render_blocked?(vars : Hash(String, JSON::Any), source_expr : String?, raw : String) : Bool
        VarSubstitutor.unsafe_root?(vars, source_expr) ||
          HostvarsContext.origin_unsafe?(vars, source_expr) ||
          VarSubstitutor.verbatim_value?(vars, source_expr, raw)
      end

      # The scope to render with: the other host's merged vars when the
      # expression read hostvars[host], otherwise the reading host's own.
      # (nil merged_vars can only mean the entry vanished between detection
      # and here - fall back.)
      private def self.scoped_render_vars(vars : Hash(String, JSON::Any), source_expr : String?) : Hash(String, JSON::Any)
        if host = HostvarsContext.origin_host(vars, source_expr)
          HostvarsContext.merged_vars(host, vars) || vars
        else
          vars
        end
      end

      # *source_expr*: the expression the value was resolved FROM (its
      # leading identifier decides the unsafe gate) - nil keeps the old
      # always-render behavior for call sites with no expression in hand
      # (legacy/edge callers), but every evaluation-path caller threads it.
      def self.if_templated(vars : Hash(String, JSON::Any)?, value : JSON::Any?, source_expr : String? = nil) : JSON::Any?
        return value unless value
        return value unless vars
        return value unless (raw = value.raw).is_a?(String) && Krikri.templated_text?(raw)
        return value if render_blocked?(vars, source_expr, raw)
        render_vars = scoped_render_vars(vars, source_expr)

        with_depth_guard do
          VarSubstitutor.with_stored_value_render do
            if raw.includes?("{%") || raw.includes?("{#")
              # A template containing ANY block tag ({% if %}/{% for %}/{#
              # comment #}) is never natively typed, even when its rendered
              # OUTPUT happens to look like a Python container literal:
              # native typing requires the template's whole parsed AST to be
              # exactly one output node wrapping one expression - a single
              # bare `{{ }}` - and the moment a `{%`/`{#` token exists,
              # Template.render() returns a plain str. Found live vs
              # ansible-playbook via HanXHX.debian_bootstrap's
              # `dbs_repo_old: "{% if false %}{{ x }}{% else %}['dummy']{%
              # endif %}`: the output text `['dummy']` stayed the literal
              # STRING Ansible produces (`is string` -> True), and a
              # later `loop: "{{ dbs_repo_old }}"` then correctly hard-
              # failed with "The `loop` value must resolve to a 'list',
              # not 'str'." instead of silently iterating the bogus list.
              block_rendered = JinjaRenderer.new(render_vars).render(raw)
              next Rerender.rendered_value(raw, block_rendered)
            end

            if structured = whole_span_structured(render_vars, raw)
              next structured
            end
            rendered = render_raw_vars(render_vars, raw)
            # Only a whole single `{{ }}` span can be natively typed; a
            # multi-span/mixed template (or text around a span) is always
            # a plain str in ansible even when its output text happens to
            # look like `{'a': 1}` or JSON (`{{ v }}{{ '' }}`). Parsing
            # that output into a container turned plain strings into
            # dicts/lists for `is mapping`/`is sequence` (issue #3604).
            if whole_span_top_level?(raw)
              Krikri.parse_json_or_python_literal(rendered)
            else
              JSON::Any.new(rendered)
            end
          end
        end
      end

      # Renders *raw* (known to contain `{{`) back to its real value:
      # one whole-string span -> ExpressionEvaluator (preserves result
      # types); anything else -> full substitution. *source_expr* gates
      # unsafe roots the same way #if_templated does, and selects the
      # other host's scope for a hostvars-rooted expression (see
      # #if_templated).
      def self.render_raw(vars : Hash(String, JSON::Any), raw : String, source_expr : String? = nil) : String
        return raw if render_blocked?(vars, source_expr, raw)
        render_raw_vars(scoped_render_vars(vars, source_expr), raw)
      end

      # The scope-agnostic half of #render_raw: *render_vars* is already
      # the scope to render with (the reading host's, or the other host's
      # merged scope when #if_templated/#render_raw detected a hostvars
      # origin - detection must not re-run here, the merged scope would
      # rebuild itself needlessly).
      def self.render_raw_vars(render_vars : Hash(String, JSON::Any), raw : String) : String
        VarSubstitutor.with_stored_value_render do
          inner = raw.strip
          # Strict-span propagation (see VariableLookup#rerender_if_templated_
          # inner): a value re-rendered inside a strict templating operation
          # is rendered strictly in real ansible-core too.
          if VarSubstitutor.strict_span_active?
            return Krikri::VarSubstitutor.new(vars: render_vars).substitute(raw, strict: true, output: !VarSubstitutor.single_top_level_span?(raw))
          end
          if Rerender.whole_span_exact?(raw)
            ExpressionEvaluator.new(render_vars).evaluate(VarSubstitutor.whole_span_expression(inner))
          else
            # Mixed text (literal characters outside the `{{ }}` spans) is a
            # plain str in real Jinja - whose interpolation of a container
            # inside that text is Python's repr, so the spans must render in
            # the repr form here as well, not the internal JSON-compact one
            # (the same output:!single-span convention the module-arg path
            # records - GitHub issue #282: `{{ all }}` whose value is
            # `"{{ dirs }} + {{ extra }}"` must fashion the same
            # `['a', 'b'] + ['c']` text whether the whole value renders
            # through this shared re-render or as a task param).
            Krikri::VarSubstitutor.new(render_vars).substitute(raw, output: true)
          end
        end
      end
    end
  end

  # VariableSubstitutor - Main class for variable substitution
  # Uses modular components from variable_substitutor/ directory
  class VarSubstitutor
    MAX_FACT_TAG_DEPTH = 8

    # Per-fiber memo of whole-span structured evaluations, scoped to one
    # top-level substitute() operation - see #substitute's comment for why.
    # Keyed by the variable's raw template text; entries are only written
    # for evaluations that produced a real value (nil results are not
    # cached, so a strict-undefined fallback still runs its own probe).
    @@span_memo = {} of Fiber => Hash(String, VariableSubstitutor::SpanEvaluation)
    @@span_memo_depth = {} of Fiber => Int32

    # Per-fiber per-operation memos for lazy variable preparation (pure
    # alias chains) and unresolvable-template verdicts, sharing the same
    # operation boundary as the span memo.
    @@prepare_var_memo = {} of Fiber => Hash(String, VariableSubstitutor::PrepareVarMemoEntry)
    @@unresolvable_memo = {} of Fiber => Hash(String, Bool)
    @@prepare_var_memo_depth = {} of Fiber => Int32

    def self.enter_span_memo_scope : Nil
      fiber = Fiber.current
      @@span_memo[fiber] = Hash(String, VariableSubstitutor::SpanEvaluation).new if depth_value(@@span_memo_depth) == 0
      bump_depth(@@span_memo_depth)
    end

    def self.exit_span_memo_scope : Nil
      drop_depth(@@span_memo_depth)
      @@span_memo.delete(Fiber.current) if depth_value(@@span_memo_depth) == 0
    end

    def self.enter_prepare_var_memo_scope : Nil
      fiber = Fiber.current
      if depth_value(@@prepare_var_memo_depth) == 0
        @@prepare_var_memo[fiber] = Hash(String, VariableSubstitutor::PrepareVarMemoEntry).new
        @@unresolvable_memo[fiber] = Hash(String, Bool).new
      end
      bump_depth(@@prepare_var_memo_depth)
    end

    def self.exit_prepare_var_memo_scope : Nil
      drop_depth(@@prepare_var_memo_depth)
      if depth_value(@@prepare_var_memo_depth) == 0
        @@prepare_var_memo.delete(Fiber.current)
        @@unresolvable_memo.delete(Fiber.current)
      end
    end

    def self.with_prepare_var_memo(& : -> T) : T forall T
      enter_prepare_var_memo_scope
      begin
        yield
      ensure
        exit_prepare_var_memo_scope
      end
    end

    def self.prepare_var_memo : Hash(String, VariableSubstitutor::PrepareVarMemoEntry)?
      @@prepare_var_memo[Fiber.current]?
    end

    def self.unresolvable_memo : Hash(String, Bool)?
      @@unresolvable_memo[Fiber.current]?
    end

    # Memo entries are keyed by the variable SCOPE as well as the template
    # text: one templating operation can render the same text in two
    # scopes (`{{ who }} {{ hostvars['h2'].who }}` renders `{{ myname }}`
    # for the current host AND for h2), and a text-only key returned the
    # first scope's value for the second.
    def self.span_memo_key(vars : Hash(String, JSON::Any), raw : String) : String
      "#{vars.object_id}\u0000#{raw}"
    end

    def self.span_memo : Hash(String, VariableSubstitutor::SpanEvaluation)?
      @@span_memo[Fiber.current]?
    end

    # Depth of strict (strict: true) `{{ }}`-span evaluation on the current
    # fiber - the flag nested re-renders consult to know that the OUTER
    # templating operation they are serving is a strict one (a `vars:`/
    # role-default value whose own text is `{{ d.missing }}`, re-rendered
    # while finalizing a module arg). Monotonic-free stack discipline like
    # #enter_span_memo_scope: entered around exactly one strict span's
    # lenient evaluation, exited in an ensure.
    private def self.bump_depth(depths : Hash(Fiber, Int32)) : Nil
      fiber = Fiber.current
      depths[fiber] = (depths[fiber]? || 0) + 1
    end

    private def self.drop_depth(depths : Hash(Fiber, Int32)) : Nil
      fiber = Fiber.current
      depth = (depths[fiber]? || 1) - 1
      if depth > 0
        depths[fiber] = depth
      else
        depths.delete(fiber)
      end
    end

    private def self.depth_active?(depths : Hash(Fiber, Int32)) : Bool
      (depths[Fiber.current]? || 0) > 0
    end

    private def self.depth_value(depths : Hash(Fiber, Int32)) : Int32
      depths[Fiber.current]? || 0
    end

    # Fiber-scoped stack push/pop shared by every @@stack below: push
    # lazily creates the current fiber's array; pop drops it (and the
    # hash entry) when the last frame leaves, so an idle fiber holds
    # nothing. pop_* with no matching push is a no-op.
    private def self.push_fiber_stack(stacks : Hash(Fiber, Array(T)), value : T) : Nil forall T
      (stacks[Fiber.current] ||= Array(T).new) << value
    end

    private def self.pop_fiber_stack(stacks : Hash(Fiber, Array(T))) : Nil forall T
      fiber = Fiber.current
      return unless stack = stacks[fiber]?
      stack.pop?
      stacks.delete(fiber) if stack.empty?
    end

    private def self.fiber_stack_top(stacks : Hash(Fiber, Array(T))) : T? forall T
      stacks[Fiber.current]?.try(&.last?)
    end

    @@strict_span_depth = {} of Fiber => Int32

    def self.enter_strict_span : Nil
      bump_depth(@@strict_span_depth)
    end

    def self.exit_strict_span : Nil
      drop_depth(@@strict_span_depth)
    end

    def self.strict_span_active? : Bool
      depth_active?(@@strict_span_depth)
    end

    # Runs *block* with a strict span entered - the ensure-bracketed
    # twin of #enter_strict_span/#exit_strict_span, so a call site
    # cannot leak the depth on an early return or a raise.
    def self.with_strict_span(& : -> T) : T forall T
      bump_depth(@@strict_span_depth)
      begin
        yield
      ensure
        drop_depth(@@strict_span_depth)
      end
    end

    # Whether the template being rendered right now is a stored VALUE's own
    # text (it is being materialized for a variable read), rather than the
    # template a consumer is evaluating - see #raise_no_else_storage_refusal.
    # Unlike the preparing-var stack, this does not include the consumer
    # span that merely names the variable (with_re_rendered_value): a
    # whole-template `{{ v }}` read still has to refuse the undefined.
    @@stored_value_render_depth = {} of Fiber => Int32

    def self.stored_value_render? : Bool
      depth_active?(@@stored_value_render_depth)
    end

    def self.with_stored_value_render(& : -> T) : T forall T
      bump_depth(@@stored_value_render_depth)
      begin
        yield
      ensure
        drop_depth(@@stored_value_render_depth)
      end
    end

    # The conditional-evaluation twin of #enter_strict_span: set by
    # ConditionalEvaluator.evaluate around ONE condition's probe +
    # evaluation. JinjaRenderer#prepare_rerender_walk defers container
    # variables' nested undefined-bottoming leaves inside it (issue #422:
    # ansible-core's per-access laziness applies to `when:` exactly as it
    # does to arg finalization - `when: BOOTSTRAP.install_tools` must not
    # fail on an UNTOUCHED sibling leaf), while the access points keep
    # rendering the leaf strictly. Every OTHER lenient caller keeps the
    # pre-existing eager conversion the hand-rolled chain-head fallback
    # relies on.
    @@conditional_eval_depth = {} of Fiber => Int32

    def self.conditional_eval_depth : Int32
      depth_value(@@conditional_eval_depth)
    end

    def self.conditional_eval_active? : Bool
      depth_active?(@@conditional_eval_depth)
    end

    def self.with_conditional_eval(& : -> T) : T forall T
      bump_depth(@@conditional_eval_depth)
      begin
        yield
      ensure
        drop_depth(@@conditional_eval_depth)
      end
    end

    # The verdict-probe twin of the conditional-eval gate: set by
    # #unresolvable_template? around its trial render, which only ASKS
    # whether a variable's own template bottoms out at a name set
    # nowhere. ansible-core resolves such a variable LAZILY per access,
    # so a nested container leaf it never reaches must not make the
    # verdict "unresolvable" (issue #422, live-verified vs 2.19.11:
    # `defaults_bo` carrying an untouched `ssh.port: "{{ ansible_port }}"`
    # still answers `{% if BOOTSTRAP.hostname is defined %}` False inside
    # a strict block-tag arg finalization, while krikri's eager walk
    # raised on the sibling, demoted the whole BOOTSTRAP to undefined, and
    # failed the "Set localhost name resolution" task). JinjaRenderer
    # #prepare_rerender_walk defers bottomed-out container leaves inside
    # this window too; the access points keep rendering them strictly.
    @@deferred_walk_depth = {} of Fiber => Int32

    def self.deferred_walk_active? : Bool
      depth_active?(@@deferred_walk_depth)
    end

    def self.with_deferred_walk(& : -> T) : T forall T
      bump_depth(@@deferred_walk_depth)
      begin
        yield
      ensure
        drop_depth(@@deferred_walk_depth)
      end
    end

    # Debug `var:`'s replacing-marker evaluation: containers' nested
    # undefined leaves stay lazy (lists included) so a filter that never
    # touches them succeeds while a consuming filter trips the strict
    # undefined and becomes the whole-expression marker.
    @@marker_eval_depth = {} of Fiber => Int32

    def self.marker_eval_active? : Bool
      depth_active?(@@marker_eval_depth)
    end

    def self.with_marker_eval(& : -> T) : T forall T
      bump_depth(@@marker_eval_depth)
      begin
        yield
      ensure
        drop_depth(@@marker_eval_depth)
      end
    end

    # Fiber-scoped stack of the leaves a strict span's variable-scope
    # preparation DEFERRED (a nested container value whose template
    # bottoms out at a name set nowhere, left in its raw form so an
    # untouched sibling never fails an access that does not read it -
    # issue #422). Recording the raw text and its message lets
    # #evaluate_stripped_span notice when the deferred text actually
    # LEAKED into the span's rendered output: that means the span did
    # read the leaf, and ansible-core renders it strictly at that read
    # (`{{ n.a ~ 'x' }}` and `{{ n.a | default('x') }}` both fail on
    # `n: {a: "{{ nosuch }}"}`), while a span that never reads it
    # (`{{ n.ok }}` next to the undefined `a`) stays raw-text-free and
    # succeeds. One scope layer per strict span / structured evaluation.
    record DeferredLeafEntry, message : String, blamed : String?, origin : String?

    @@deferred_leaf_scopes = {} of Fiber => Array(Hash(String, DeferredLeafEntry))
    @@deferred_leaf_expressions = {} of Fiber => Array(String?)

    # *expression* is the template text the operation evaluates, when the
    # caller has it: see #deferred_leaf_leak_info.
    def self.enter_deferred_leaf_scope(expression : String? = nil) : Nil
      push_fiber_stack(@@deferred_leaf_scopes, Hash(String, DeferredLeafEntry).new)
      push_fiber_stack(@@deferred_leaf_expressions, expression)
    end

    def self.exit_deferred_leaf_scope : Nil
      pop_fiber_stack(@@deferred_leaf_scopes)
      pop_fiber_stack(@@deferred_leaf_expressions)
    end

    def self.record_deferred_leaf(raw : String, message : String, blamed_name : String? = nil, origin : String? = nil) : Nil
      return unless stack = @@deferred_leaf_scopes[Fiber.current]?
      stack.last[raw] = DeferredLeafEntry.new(message, blamed_name, origin)
    end

    # The recorded message and blamed name of the leaf the current
    # templating operation left unrendered as *raw*, or nil when *raw* is
    # ordinary text. Innermost scope wins so a nested operation's own
    # deferral shadows an outer one's.
    def self.deferred_leaf_entry(raw : String) : DeferredLeafEntry?
      return nil unless stack = @@deferred_leaf_scopes[Fiber.current]?
      stack.reverse_each do |scope|
        next unless info = scope[raw]?
        # A `'{{ nope }}'` literal the expression writes reads the same as the
        # deferred leaf; only the leaf's own String object is then the leaf
        # (#2965).
        return nil if literal_in_scope?(raw) && !scope.each_key.any?(&.same?(raw))
        return info
      end
      nil
    end

    def self.deferred_leaf_info(raw : String) : {String, String?}?
      if entry = deferred_leaf_entry(raw)
        return {entry.message, entry.blamed}
      end
      nil
    end

    def self.deferred_leaf_origin(raw : String) : String?
      deferred_leaf_entry(raw).try(&.origin)
    end

    private def self.literal_in_scope?(raw : String) : Bool
      return false unless expressions = @@deferred_leaf_expressions[Fiber.current]?
      expressions.any? { |expression| expression && quoted_literal_of?(expression, raw) }
    end

    private def self.quoted_literal_of?(expression : String, raw : String) : Bool
      expression.includes?("'#{raw}'") || expression.includes?("\"#{raw}\"")
    end

    # Brackets *block* with a deferred-leaf scope when one is not already
    # active. A standalone evaluation (a unit caller, or the hand-rolled
    # chain fallback outside a task-arg strict span) still needs the
    # leaves its container walk deferred recorded for a whole-structure
    # consumer later in the chain. Reusing an active scope keeps that
    # scope's own deferred_leaf_leak_info check complete.
    def self.with_deferred_leaf_scope(expression : String? = nil, & : -> T) : T forall T
      return yield if @@deferred_leaf_scopes[Fiber.current]?
      enter_deferred_leaf_scope(expression)
      begin
        yield
      ensure
        exit_deferred_leaf_scope
      end
    end

    # How many leaves the innermost deferred-leaf scope on this fiber holds.
    # A walk over a container compares it before and after an item to learn
    # whether that item is one real ansible's render never gets past (see
    # JinjaRenderer.rerender_array_items).
    def self.deferred_leaf_count : Int32
      @@deferred_leaf_scopes[Fiber.current]?.try(&.last.size) || 0
    end

    def self.deferred_leaf_scope_active? : Bool
      !@@deferred_leaf_scopes[Fiber.current]?.nil?
    end

    # The message and blamed name of the first deferred leaf whose raw
    # template text is still present in *rendered*, or nil when the span
    # never consumed one. See #enter_deferred_leaf_scope. A serialized
    # container member counts as consumed once the container is the span's
    # result: ansible finalizes every member of a container it renders into
    # a task arg or stores in a fact (a quoted `"{{ x }}"` inside the JSON
    # form is that member, not untouched text), so a whole-dict read or a
    # `| list` over a deferred member fails with the missing name. A stored
    # VALUE's own render stays lazy (a `when: BOOT.install` only reads that
    # key; issue #422/#2966), and a leaf whose text *expression* writes as a
    # quoted literal of its own is left to the read that consumes it.
    def self.deferred_leaf_leak_info(rendered : String, expression : String) : {String, String?}?
      return nil unless stack = @@deferred_leaf_scopes[Fiber.current]?
      return nil unless Krikri.templated_text?(rendered)
      stack.last.each do |raw, info|
        next if quoted_literal_of?(expression, raw)
        search_from = 0
        while idx = rendered.index(raw, search_from)
          before = idx > 0 ? rendered[idx - 1] : nil
          after = rendered[idx + raw.size]?
          quoted = (before == '"' || before == '\'') && (after == '"' || after == '\'')
          return {info.message, info.blamed || Krikri.undefined_message_blamed_name(info.message)} unless quoted && stored_value_render?
          search_from = idx + raw.size
        end
      end
      nil
    end

    # Fiber-scoped stack of "the task param value this fiber is templating
    # right now" - pushed by TaskExecutor exactly around the substitution
    # of ONE param during module-arg finalization and popped in an ensure.
    # The expression evaluator has no task context of its own, so when it
    # renders an embedded `{{ }}` span inside a quoted lookup argument
    # (rerender_double_templated_literal, lookup_dispatch.cr) it reads
    # this to locate the warning's Origin the way ansible-core 2.19
    # inherits the templated value's origin onto its embedded constants.
    # A stack, not a single value, for the same nesting reason as
    # #enter_span_memo_scope: a param's own rendering can descend into
    # further synthesized renders (a whole-args dict's per-leaf
    # substitution) that would otherwise overwrite the outer param.
    # Stores just the param's source position (not the Task object):
    # the plugin binaries compile this templating engine without the
    # playbook parser, so Task is not a type the whole program shares.
    record TemplatedParamSite, source_file : String?, source_line : Int32, key : String, text : String? = nil, origin : String? = nil, free_form : Bool = false
    @@templated_task_param = {} of Fiber => Array(TemplatedParamSite)

    # *origin* is the formatted Origin block when the caller already knows
    # the exact token the read belongs to (a task's templated action name,
    # whose directive can sit on the task's own `- action: ...` line, where
    # the key-based text scan below finds nothing) - it wins over the scan.
    def self.set_current_task_param(source_file : String?, source_line : Int32, key : String, text : String? = nil, origin : String? = nil, free_form : Bool = false) : Nil
      push_fiber_stack(@@templated_task_param, TemplatedParamSite.new(source_file, source_line, key, text, origin, free_form))
    end

    def self.pop_current_task_param : Nil
      pop_fiber_stack(@@templated_task_param)
    end

    def self.current_task_param : TemplatedParamSite?
      fiber_stack_top(@@templated_task_param)
    end

    # Fiber-scoped stack of the `when:` clause this fiber is evaluating
    # right now, pushed by TaskExecutor#evaluate_when around each clause's
    # substitution and conditional evaluation and popped in an ensure.
    # ansible-core 2.19 attributes a magic-variable read deprecation raised
    # while evaluating a conditional to the when: clause's own source
    # position (bloxberg.corosync_pacemaker's `when: >- inventory_hostname
    # == play_hosts[0] ...` printed the warning with the Origin at
    # tasks/auth/main.yml:7:9 - the import line's folded scalar token -
    # issue #835), so the origin resolution needs the evaluating task's
    # position even though the conditional is NOT a templated task param.
    # exact_col is the when: VALUE token's own 1-based column when the
    # parser recorded one (import-merged clauses: imported_when_origins /
    # inherited_when_origin); 0 falls back to scanning the task's own file
    # for the "when:" key, the same locate param_value_origin performs.
    # uncompilable marks a clause jinja2 rejects while COMPILING it (an
    # unresolvable filter or test name), which real never renders - see
    # #current_when_clause_uncompilable?.
    record WhenOriginSite, source_file : String?, source_line : Int32, exact_col : Int32, text : String? = nil,
      uncompilable : Bool = false
    @@current_when_site = {} of Fiber => Array(WhenOriginSite)

    def self.set_current_when_site(source_file : String?, source_line : Int32, exact_col : Int32, text : String? = nil, uncompilable : Bool = false) : Nil
      push_fiber_stack(@@current_when_site, WhenOriginSite.new(source_file, source_line, exact_col, text, uncompilable))
    end

    def self.pop_current_when_site : Nil
      pop_fiber_stack(@@current_when_site)
    end

    def self.current_when_site : WhenOriginSite?
      fiber_stack_top(@@current_when_site)
    end

    # True while the conditional clause this fiber is evaluating names a
    # filter or test nothing implements, so jinja2 rejects it while
    # COMPILING and real never resolves a single name in it. Real therefore
    # prints nothing for any fact or `vars`-dict read the clause's render,
    # its short-circuit pre-pass or a lookup inside it would have made (see
    # #without_uncompilable_clause_reads, the one gate that decides).
    def self.current_when_clause_uncompilable? : Bool
      current_when_site.try(&.uncompilable) || false
    end

    # Fiber-scoped stack of the template FILE a render is currently
    # reading variables out of (a `template:` task's src, a
    # `lookup('template', ...)` term) - ansible-core 2.19.11 attributes a
    # magic-variable read deprecation raised while rendering a template
    # file to the FILE as Origin (path alone, no line/column), overriding
    # the templated task param's own position. A stack, like
    # current_task_param, for the same nesting reason: the render's own
    # value preparation descends into further renders.
    @@current_template_file = {} of Fiber => Array(String)
    @@template_file_contents = {} of Fiber => Hash(String, String?)

    def self.push_current_template_file(path : String) : Nil
      push_fiber_stack(@@current_template_file, path)
    end

    def self.pop_current_template_file : Nil
      pop_fiber_stack(@@current_template_file)
      @@template_file_contents.delete(Fiber.current) unless @@current_template_file.has_key?(Fiber.current)
    end

    def self.current_template_file : String?
      fiber_stack_top(@@current_template_file)
    end

    # The current template file's content, read once per render instead of
    # once per fact/dict alias whose Origin scans it (#3449 hot path).
    private def self.template_file_content(path : String) : String?
      cache = (@@template_file_contents[Fiber.current] ||= {} of String => String?)
      return cache[path] if cache.has_key?(path)
      cache[path] = begin
        File.read(path)
      rescue IO::Error
        nil
      end
    end

    # The formatted Origin block for a deprecation raised while a template
    # RESOLVES a variable (the play_hosts read alias, the top-level fact
    # alias): a template-file render in progress wins (the read belongs to
    # the file), then the conditional clause being evaluated, then the
    # loop source being rendered, then the templated task param being
    # finalized; nil when none applies - reads whose Origin krikri does
    # not reproduce (a vars file) stay silent rather than mis-attribute
    # the warning.
    def self.current_deprecation_origin(name : String? = nil) : String?
      if path = current_template_file
        return ErrorBlock.origin_context(File.expand_path(path), 0, nil, show_content: false)
      end
      if site = current_when_site
        if site.exact_col > 0 && (path = site.source_file)
          # Import-merged clauses carry the import line's when: VALUE token
          # position outright (the parse-time source map) - the child's own
          # file has no "when:" text to scan for.
          return ErrorBlock.origin_context(path, site.source_line, site.exact_col)
        end
        # A when:'s block-sequence item is its own YAML scalar (and its own
        # templating operation) in real, so the fact read is pinned at the
        # ITEM that named it - the evaluated clause text picks it when more
        # than one item names the same fact - see
        # ResultDisplay.conditional_value_origin.
        return ResultDisplay.conditional_value_origin(site.source_file, site.source_line, "when", name, site.text)
      end
      # A read while a loop SOURCE renders belongs to the source ELEMENT
      # that named the variable, not to the loop keyword's own value token
      # - real renders the items through the templar and tags the element
      # (`with_items: - "{{ play_hosts }}"` reports the list item's scalar,
      # the same attribution #fact_read_origin gives a loop-source fact).
      if loop_site = current_loop_source_site
        return ResultDisplay.loop_source_origin(loop_site.source_file, loop_site.source_line, loop_site.key, name)
      end
      return unless site = current_task_param
      return site.origin if site.origin
      # A container param value's own nested leaves are separate YAML
      # scalars, each tagged with its defining position, and real templates
      # a container argument leaf by leaf - so a fact read inside one is
      # pinned at THAT leaf's value token, not at the argument key or the
      # list item it sits under (issue #2034: criecm.nginx's `set_fact:`
      # list literal reported the `- proto: http` item line where real
      # named the `name: '{{ ansible_fqdn }}'` leaf).
      if name && (leaf_origin = ResultDisplay.param_container_leaf_origin(site.source_file, site.source_line, site.key, name))
        return leaf_origin
      end
      # A block-sequence param value is its own set of YAML scalars, and
      # real tags each of them, so a fact read inside one is pinned at the
      # ITEM that named it - `debug: msg: [...]` containing the fact
      # reported the list item's token, not the `msg:` key's value
      # position (fabiohbarbosa.synapse's role banner, issue #1089). The
      # rendered text also picks which `name:` line is the site: a task's
      # own `name:` opens its mapping (`- name:`) while a module's `name:`
      # param may hold this same block sequence (alexpdp7.ansible_puppet's
      # `yum: name:` list, issue #1267).
      ResultDisplay.conditional_value_origin(site.source_file, site.source_line, site.key, name, site.text, text: site.text)
    end

    def self.play_hosts_read_origin : String?
      current_deprecation_origin("play_hosts")
    end

    # The Origin block for one top-level fact READ: the value krikri is
    # re-rendering at that moment when its stored text names the fact,
    # otherwise the site whose own template text names it; nil when
    # neither places the read, so it stays silent rather than
    # mis-attribute the warning.
    #
    # ansible-core tags every stored YAML value with its DEFINING position
    # and lazily templating that value is what reads the fact, so a read
    # reached through another variable's value (`docker_yum_repo_url:
    # https://...{{ ansible_distribution }}...` read as `{{ docker_yum_
    # repo_url }}`, or a `when:` on such a variable) reports that value's
    # own declaration - the role's defaults/main.yml line and value column
    # - not the template that merely used the variable (issue #961,
    # adzumatokaku.docker_role; live-verified against 2.21.6, including a
    # two-level chain where the INNERMOST value's line wins).
    def self.fact_read_origin(name : String) : String?
      if stack = @@preparing_vars[Fiber.current]?
        stack.reverse_each do |preparing|
          text = preparing.text
          if text.nil?
            # A container whose leaves are being rendered in declaration
            # order (a loop source written as one bare variable reference,
            # see #with_preparing_loop_source_container): the read belongs
            # to the FIRST leaf naming the fact, exactly the access real
            # records first (mullholland.gitlab_runner's two identical
            # `name:` templates both report defaults/main.yml:55:11,
            # issue #1092; live-verified against 2.21.6).
            if preparing.ordered && (container = preparing.container) && !preparing.name.empty?
              scoped = access_subtree(container, preparing.access)
              if components = named_leaf_components(scoped, name)
                return published_var_origin(preparing.host_name, preparing.name, preparing.access + components)
              end
            end
            next
          end
          next unless text.includes?(name)
          if preparing.leaf
            # A nested leaf of a container value: real tags EVERY stored
            # value with its own defining position, nested leaves
            # included, so the warning points at the leaf's own
            # declaration - the opening quote of the `serial: "{{ ... }}"`
            # scalar, not the `bind__zones_entry_default:` key line
            # (issue #1030, Turgon37.bind; live-verified against 2.21.6).
            # An ambiguous or otherwise unplaceable leaf stays silent the
            # way an unplaceable whole value does - never mislabel - unless
            # the whole container runs (see
            # #whole_container_first_leaf_components).
            scoped = access_subtree(preparing.container, preparing.access)
            components = leaf_components(scoped, text) ||
                         whole_container_first_leaf_components(preparing, scoped, name)
            return nil unless components
            return published_var_origin(preparing.host_name, preparing.name, preparing.access + components)
          end
          # A value whose own defining site krikri cannot place stays
          # silent: real points at the value, so the site that merely used
          # the variable would be a mis-attribution.
          return published_var_origin(preparing.host_name, preparing.name)
        end
      end
      # A read while a loop SOURCE renders belongs to the source ELEMENT
      # that named the fact, not to the loop keyword's own value token -
      # real renders the items through the templar and tags the element
      # (mullholland.ntp's with_first_found candidates, issue #956).
      # The clause being EVALUATED wins over that site: ansible resolves a
      # loop source's undefined-variable failure by evaluating the task's
      # conditional BEFORE it re-raises, and that evaluation is its own
      # templating operation (brentwg.docker's import-line `when:` reading
      # a fact while its with_items source is undefined, issue #1089).
      if current_when_site
        return current_deprecation_origin(name) if deprecation_site_names?(name)
        return nil
      end
      if loop_site = current_loop_source_site
        return ResultDisplay.loop_source_origin(loop_site.source_file, loop_site.source_line, loop_site.key, name)
      end
      deprecation_site_names?(name) ? current_deprecation_origin(name) : nil
    end

    # The Origin block for one internal-`vars`-dict READ (see
    # #emit_vars_dict_deprecation): mirrors #fact_read_origin's
    # attribution, but the read is its own proof the site names the dict,
    # so there is no text-scan gate on the final fallback - a direct
    # `{{ vars }}` reports the render site itself, a read reached through
    # another variable's value reports that value's declaration
    # (live-verified against 2.21.6: `d1: "{{ vars.playbook_dir }}"` read
    # as `{{ d1 }}` Origin's d1's own line, issue #1028).
    def self.vars_dict_read_origin : String?
      if stack = @@preparing_vars[Fiber.current]?
        stack.reverse_each do |preparing|
          text = preparing.text
          if text.nil?
            if container = preparing.container
              scoped = access_subtree(container, preparing.access)
              if components = vars_leaf_components(scoped) || named_leaf_components(scoped, "vars")
                return published_var_origin(preparing.host_name, preparing.name, preparing.access + components)
              end
            end
            next
          end
          next unless vars_dict_named_in_text?(text)
          if preparing.leaf
            scoped = access_subtree(preparing.container, preparing.access)
            components = leaf_components(scoped, text) ||
                         (whole_container_first_leaf_components(preparing, scoped, "vars") if preparing.access.empty?) ||
                         vars_leaf_components(scoped)
            return nil unless components
            return published_var_origin(preparing.host_name, preparing.name, preparing.access + components)
          end
          return published_var_origin(preparing.host_name, preparing.name)
        end
      end
      if loop_site = current_loop_source_site
        return ResultDisplay.loop_source_origin(loop_site.source_file, loop_site.source_line, loop_site.key, "vars")
      end
      current_deprecation_origin("vars")
    end

    # Fiber-scoped stack of the variable values this fiber is re-rendering
    # right now - pushed by every entry point that renders ONE NAMED
    # variable's own stored template text (a task param's strict probe, a
    # span's leading variable, the engine's per-name preparation) and
    # popped in an ensure. The innermost entry is the value real is
    # templating at the moment a fact inside it is read, which is the
    # Origin its deprecation carries. A CONTAINER entry (text nil) carries
    # the whole value in *container* so the nested-leaf renders inside it
    # can register themselves (see #with_preparing_leaf); a *leaf* entry is
    # one of those renders, its *container* still the base variable's whole
    # value, its *text* the leaf's own stored template. *access* is the
    # key path a dotted loop source subscripts the base variable with
    # (`{{ docker.users }}`), so both scans stay inside the subtree real
    # handed the loop and the leaf positions they report stay anchored to
    # the base variable's own node (issue #2419).
    record PreparingVar, host_name : String?, name : String, text : String?, container : JSON::Any? = nil, leaf : Bool = false, ordered : Bool = false, unreached : Bool = false, access : Array(String) = [] of String
    @@preparing_vars = {} of Fiber => Array(PreparingVar)

    # {defining Origin, variable name} of the outermost preparing variable
    # that can be placed in its defining file - the value real's recursion
    # cause stanza points at (the task-referenced variable that starts the
    # alias cycle).
    def self.current_preparing_var_origin : {String, String}?
      return nil unless stack = @@preparing_vars[Fiber.current]?
      stack.each do |preparing|
        if origin = published_var_origin(preparing.host_name, preparing.name)
          return {origin, preparing.name}
        end
      end
      nil
    end

    def self.recursion_error_with_origin(message : String) : VariableSubstitutor::TemplateRecursionError
      error = VariableSubstitutor::TemplateRecursionError.new(message)
      if info = current_preparing_var_origin
        error.origin = info[0]
        error.variable_name = info[1]
      end
      error
    end

    def self.push_preparing_var(host_name : String?, name : String, text : String?, container : JSON::Any? = nil) : Nil
      push_fiber_stack(@@preparing_vars, PreparingVar.new(host_name, name, text, container))
    end

    # Whether *name*'s own value is being prepared on this fiber right now
    # (its probe or render in flight, see #push_preparing_var). Real's
    # `vars` dict resolves a member lazily and so never re-enters a value's
    # own templating; this is what tells the whole-scope materialization to
    # leave such a key alone (see JinjaVarResolver#build_vars_dict).
    def self.preparing_var_in_flight?(name : String) : Bool
      @@preparing_vars[Fiber.current]?.try(&.any? { |preparing| preparing.name == name }) || false
    end

    def self.pop_preparing_var : Nil
      pop_fiber_stack(@@preparing_vars)
    end

    # Whether the value being rendered right now is a container member no
    # expression reaches (see ExpressionReadPaths and #with_preparing_leaf).
    # Only a LEAF entry can carry that, so the container whose own
    # preparation is in progress never blocks its members' reads.
    #
    # The whole stack is scanned, not just the top: an unreached member's own
    # template can resolve FURTHER variables (`other: "{{ inner }}"`, whose
    # value is `"{{ ansible_memtotal_mb }}"`), and those render only in
    # service of a member real never runs - so the read they make is equally
    # one real never makes, whichever frame happens to be innermost
    # (live-verified against 2.21.6, issue #2339: reading a dict's `keep`
    # sibling prints nothing while reading the fact-bearing member itself
    # prints its block).
    private def self.current_leaf_unreached? : Bool
      @@preparing_vars[Fiber.current]?.try(&.any? { |preparing| preparing.leaf && preparing.unreached }) || false
    end

    # Runs *block* with *text* registered as the nested leaf being
    # re-rendered inside the container at the top of the preparing stack,
    # so a top-level fact read inside it is attributed to the LEAF's own
    # declaration (see #fact_read_origin). No-op outside a container's
    # preparation (a top-level value's own text entry already carries the
    # attribution), and gated on the `ansible_` prefix or a `vars`-dict
    # read - only the top-level fact and `vars`-dict read deprecations
    # consume these entries, so the hot nested-leaf walk stays free of
    # stack traffic for the 99% of leaves that can never read one.
    #
    # A leaf the current expression does NOT reach is registered either way:
    # krikri still renders it (it has no lazy container - see
    # ExpressionReadPaths), but real ansible never runs that member's own
    # template, so the deprecations it would trip stay silent (issue #2144).
    def self.with_preparing_leaf(text : String, & : -> T) : T forall T
      top = @@preparing_vars[Fiber.current]?.try(&.last?)
      return yield unless top && top.text.nil? && top.container && !top.name.empty?
      unreached = unreached_container_leaf?(top, text)
      return yield unless unreached || text.includes?("ansible_") || vars_dict_named_in_text?(text)
      push_fiber_stack(@@preparing_vars,
        PreparingVar.new(top.host_name, top.name, text, top.container, true, false, unreached, top.access))
      begin
        yield
      ensure
        pop_preparing_var
      end
    end

    # Whether the container member being re-rendered is one real ansible
    # never runs. Two placements qualify:
    #
    #  - the expression being evaluated reads the member's OWN container
    #    through an access (`pdir.usr` never runs the `home` sibling) or hands
    #    it to a filter/test/call, which walks only its DIRECT members, so
    #    everything deeper waits for an access (see
    #    ExpressionReadPaths#reached?);
    #  - the container is INLINED into another variable's own template -
    #    `MARIADB_CONFIG: "{{ default_mariadb | combine(mariadb,
    #    recursive=true) }}"` - whose operation never names it at all. ansible
    #    renders nothing of that operand, so only the members the reading
    #    operation's access reaches are ever templated (issue #2339,
    #    live-verified against 2.21.6: `{{ merged.backup.enabled }}` prints
    #    nothing while `{{ merged.backup.compression_cores }}` prints the
    #    leaf's block). See #enclosing_var_reaches?.
    private def self.unreached_container_leaf?(top : PreparingVar, text : String) : Bool
      reaches = enclosing_var_reaches?(top, text)
      return !reaches unless reaches.nil?
      !VariableSubstitutor::ExpressionReadPaths.reached?(top.name, top.container, text)
    end

    # Whether the ACCESS the reading operation makes of the variable whose own
    # value INLINES the container reaches the member at *text*. nil - no
    # verdict, the container's own read path decides - when no variable's own
    # template encloses this render, when that operation records no access to
    # it (a whole-value read finalizes every member, and a probe outside any
    # expression cannot place one), or when the member cannot be placed
    # uniquely.
    private def self.enclosing_var_reaches?(top : PreparingVar, text : String) : Bool?
      stack = @@preparing_vars[Fiber.current]?
      return nil unless stack && stack.size > 1
      enclosing = nil
      stack[0...-1].reverse_each do |preparing|
        next unless preparing.text
        enclosing = preparing
        break
      end
      return nil unless enclosing
      access = VariableSubstitutor::ExpressionReadPaths.narrowed_read_paths(enclosing.name)
      return nil unless access
      path = leaf_components(top.container, text) || return nil
      access.any? { |candidate| VariableSubstitutor::ExpressionReadPaths.access_covers?(candidate, path) }
    end

    # The key/index path of the unique leaf inside *container* whose
    # stored text is exactly *text* - which nested value the fiber is
    # re-rendering right now. nil when no leaf (or more than one) holds
    # that exact text: real's Origin is the REACHED leaf's own declaration,
    # and a duplicate text is ambiguous between two declarations, so the
    # read stays silent rather than mislabel one of them.
    def self.leaf_components(container : JSON::Any?, text : String) : Array(String)?
      found = [] of Array(String)
      collect_leaf_components(container, text, [] of String, found)
      found.size == 1 ? found[0] : nil
    end

    # The path of the FIRST leaf, in declaration order, whose own template
    # text names *name* - for a container render that starts at its first
    # leaf, so the earliest declaration is the one real reached first and
    # keeps the deprecation for (see #fact_read_origin). The name must
    # stand alone: `ansible_distribution` does not match inside
    # `ansible_distribution_major_version`.
    def self.named_leaf_components(container : JSON::Any?, name : String) : Array(String)?
      pattern = /(?<![A-Za-z0-9_.])#{Regex.escape(name)}(?![A-Za-z0-9_])/
      found = [] of Array(String)
      collect_named_leaf_components(container, pattern, [] of String, found)
      found.first?
    end

    # The same leaf for the one placement where a text shared by SEVERAL
    # leaves is not ambiguous: the operation reads the WHOLE container (no
    # narrowed access and no filter/test/call operand, whose members real
    # walks only one level deep - issue #2339's `default_mariadb | combine`),
    # and krikri renders its members in declaration order - the earliest leaf
    # naming the fact is therefore the access real records first, and the
    # operation's single block carries it (live-verified against 2.21.6:
    # adfinis.pkg_mirror's vars/Debian.yml repeats one `url:` template on
    # three items' lines and real reports the first item's, issue #2523).
    # Under a narrowed access (#leaf_components's own case) only the reached
    # member runs, so a text it shares with an unreached sibling still picks
    # nothing and the read stays silent rather than mislabel.
    private def self.whole_container_first_leaf_components(preparing : PreparingVar, container : JSON::Any?, name : String) : Array(String)?
      read_paths = VariableSubstitutor::ExpressionReadPaths
      return nil unless read_paths.narrowed_read_paths(preparing.name).nil?
      return nil if read_paths.operand?(preparing.name)
      named_leaf_components(container, name)
    end

    # The subtree *access* - the key/index path the template itself
    # subscripts a variable with (see
    # TemplateActionPlugin#record_read_path) - reaches inside *container*,
    # or nil when the path does not resolve there. A read through such a
    # path reaches only that subtree, so a fact-naming sibling never gets
    # its deprecation (issue #1354), and an undefined subscript reads
    # nothing real would warn about.
    def self.access_subtree(container : JSON::Any?, access : Array(String)?) : JSON::Any?
      base = container
      return base unless access
      access.each do |component|
        case raw = base.try(&.raw)
        when Array
          index = component.to_i?
          return nil unless index && index >= 0 && index < raw.size
          base = raw[index]
        when Hash
          entry = raw[component]?
          return nil unless entry
          base = entry
        else
          return nil
        end
      end
      base
    end

    # The same path for the unique leaf whose stored template text READS
    # the internal `vars` dict (see #vars_dict_named_in_text?) - the
    # static template-file scan's shape
    # (TemplateActionPlugin#re_rendered_var_vars_origin). nil when no leaf
    # (or more than one) reads it: several declarations are ambiguous, so
    # the read stays silent rather than mislabel one.
    def self.vars_leaf_components(container : JSON::Any?) : Array(String)?
      found = [] of Array(String)
      collect_vars_leaf_components(container, [] of String, found)
      found.first?
    end

    # Whether *text* READS the internal `vars` dict - the bare `vars` token
    # outside any quoted span. Quoted occurrences are the `vars`/`varnames`
    # LOOKUP's own name (`lookup('vars', ...)` reads a top-level variable,
    # never the tagged dict) or plain prose, and ansible-core's warning
    # fires only on the dict read itself (vars/manager.py's _DEPRECATE_VARS
    # tag, consumed by an actual name resolution).
    def self.vars_dict_named_in_text?(text : String) : Bool
      no_strings = text.gsub(/'[^']*'|"[^"]*"/, " ")
      no_strings.matches?(/(?<![A-Za-z0-9_.])vars(?![A-Za-z0-9_])/)
    end

    # Re-emits the INJECT_FACTS_AS_VARS block for the fact-naming leaves of a
    # container the expression in progress subscripts, now that the prepared
    # value is served from a resolver's cache. Real templates a container
    # member LAZILY, at the access that reaches it, so every templating
    # operation reading such a leaf warns for its own leaf - two params of
    # one task reading two leaves of the same defaults dict print a block
    # each, the later one reading a value the first already prepared
    # (issue #2283, live-verified against 2.21.6). krikri renders a
    # container whole the first time its name resolves, so without this the
    # cached read warns for nothing at all.
    #
    # Only a NARROWED access is replayed: a whole-value read (or an
    # expression this cannot place) renders every leaf in the operation that
    # prepared or re-rendered the container, which already emits them, and
    # replaying them again here would warn for members real never reached.
    def self.emit_cached_leaf_fact_deprecations(host_name : String?, name : String, raw : JSON::Any,
                                                vars : Hash(String, JSON::Any)) : Nil
      accesses = VariableSubstitutor::ExpressionReadPaths.read_paths(name) || return
      return if accesses.empty?
      found = [] of Array(String)
      collect_reached_fact_leaf_paths(raw, [] of String, accesses, vars, found)
      found.each do |path|
        if origin = published_var_origin(host_name, name, path)
          emit_fact_deprecation(origin)
        end
      end
    end

    # `{{` or `{%` present (a `{#` comment alone is neither an output span
    # nor a block tag) - the gate the leaf/fact scans apply.
    def self.output_or_block_tag_text?(raw : String) : Bool
      raw.includes?("{{") || raw.includes?("{%")
    end

    # One declaration-order walk of a container's string leaves, calling
    # *block* with each leaf's text and key/index path. Every leaf-path
    # collector below is this walk plus a leaf predicate, so the
    # Array/Hash descent (index-to-string keys, declaration order) lives
    # in exactly one place.
    private def self.each_string_leaf(value : JSON::Any?, path : Array(String), &block : String, Array(String) -> Nil) : Nil
      case raw = value.try(&.raw)
      when Array
        raw.each_with_index do |item, index|
          each_string_leaf(item, path + [index.to_s], &block)
        end
      when Hash
        raw.each do |key, item|
          each_string_leaf(item, path + [key], &block)
        end
      when String
        block.call(raw, path)
      end
    end

    private def self.collect_reached_fact_leaf_paths(value : JSON::Any?, path : Array(String),
                                                     accesses : Array(Array(String)),
                                                     vars : Hash(String, JSON::Any),
                                                     found : Array(Array(String))) : Nil
      each_string_leaf(value, path) do |raw, leaf_path|
        next unless accesses.any? { |access| leaf_path.size >= access.size && leaf_path[0, access.size] == access }
        found << leaf_path if text_reads_top_level_fact?(raw, vars)
      end
    end

    # Whether a stored leaf's own template text READS one of the gathered
    # facts' deprecated spellings. Quoted spans are prose or a filter's
    # literal argument, never a read (the same rule #vars_dict_named_in_text?
    # applies).
    private def self.text_reads_top_level_fact?(text : String, vars : Hash(String, JSON::Any)) : Bool
      return false unless output_or_block_tag_text?(text)
      text.gsub(/'[^']*'|"[^"]*"/, " ").scan(/[A-Za-z_][A-Za-z0-9_]*/).any? do |match|
        top_level_fact_name?(match[0], vars)
      end
    end

    private def self.collect_leaf_components(value : JSON::Any?, text : String, path : Array(String), found : Array(Array(String))) : Nil
      each_string_leaf(value, path) { |raw, leaf_path| found << leaf_path if raw == text }
    end

    private def self.collect_named_leaf_components(value : JSON::Any?, pattern : Regex, path : Array(String), found : Array(Array(String))) : Nil
      each_string_leaf(value, path) do |raw, leaf_path|
        next unless output_or_block_tag_text?(raw)
        # Only a bare identifier is a fact READ: a quoted occurrence is
        # prose (`vars_dict_named_in_text?`'s own rule).
        found << leaf_path if raw.gsub(/'[^']*'|"[^"]*"/, " ").matches?(pattern)
      end
    end

    private def self.collect_vars_leaf_components(value : JSON::Any?, path : Array(String), found : Array(Array(String))) : Nil
      each_string_leaf(value, path) do |raw, leaf_path|
        next unless output_or_block_tag_text?(raw)
        found << leaf_path if vars_dict_named_in_text?(raw)
      end
    end

    # Per-host resolver from a variable name to its defining Origin block,
    # published by TaskExecutor#build_vars_context (see
    # #register_var_origin_lookup): the task executor owns the layer
    # precedence, this module only needs the answer for the value being
    # re-rendered. The second argument is the key/index path of a NESTED
    # leaf inside that variable (empty for the whole value), whose own
    # declaration is what ansible-core tags - see #leaf_components.
    @@var_origin_lookups = {} of String => (String, Array(String) -> String?)

    def self.register_var_origin_lookup(host_name : String, &block : String, Array(String) -> String?) : Nil
      @@var_origin_lookups[host_name] = block
    end

    # The defining Origin block of *name*'s own stored value - or of the
    # nested leaf at *leaf* below it - for *host* (see
    # #register_var_origin_lookup), or nil when the executor cannot place it.
    def self.published_var_origin(host_name : String?, name : String, leaf : Array(String) = [] of String) : String?
      return nil unless host_name
      @@var_origin_lookups[host_name]?.try(&.call(name, leaf))
    end

    # Per-host resolver from a variable name to its YAML declaration site
    # key (see UnsafeValues.site_key), published by TaskExecutor's
    # vars-context build. Lets a taint decision key on the binding's own
    # declaration instead of a same-text/same-name twin in another scope.
    @@var_site_lookups = {} of String => (String -> String?)

    def self.register_var_site_lookup(host_name : String, &block : String -> String?) : Nil
      @@var_site_lookups[host_name] = block
    end

    def self.published_var_site(host_name : String?, name : String) : String?
      return nil unless host_name
      @@var_site_lookups[host_name]?.try(&.call(name))
    end

    # One value this fiber resolved out of a named variable, kept with that
    # variable's own raw text so a filter that deprecates its INPUT can
    # find the tag ansible-core 2.21 would print.
    record PreparedValue, host_name : String?, name : String, raw : JSON::Any, value : JSON::Any

    # Per-fiber provenance for the templating operation in progress:
    # ansible-core tags every YAML-sourced value with its defining position
    # and those tags survive container access and pass-through filters, so
    # `display.deprecated(..., obj=data)` - the shape from_yaml/
    # from_yaml_all use - prints the tag of the VALUE the filter received.
    # krikri's JSON values carry no tags, so the names this operation
    # resolved stand in for them: a value the filter got is matched back to
    # the variable (or the nested leaf of one) it came from. One array per
    # fiber, shared by nested scopes - a template file's whole-scope
    # preparation resolves names before the engine renders the file, and
    # both halves are one operation to real - dropped by the outermost
    # scope so nothing outlives the render it belongs to.
    @@prepared_values = {} of Fiber => Array(PreparedValue)
    @@prepared_value_depth = {} of Fiber => Int32

    def self.enter_prepared_value_scope : Nil
      fiber = Fiber.current
      @@prepared_values[fiber] = Array(PreparedValue).new if depth_value(@@prepared_value_depth) == 0
      bump_depth(@@prepared_value_depth)
    end

    def self.exit_prepared_value_scope : Nil
      drop_depth(@@prepared_value_depth)
      if depth_value(@@prepared_value_depth) == 0
        @@prepared_values.delete(Fiber.current)
      end
    end

    def self.with_prepared_value_scope(& : -> T) : T forall T
      enter_prepared_value_scope
      begin
        yield
      ensure
        exit_prepared_value_scope
      end
    end

    # A value a filter can deprecate: everything except plain string input
    # (a marked bigint is an int carried in string form, so it deprecates).
    private def self.deprecatable_prepared_value?(value : JSON::Any) : Bool
      raw = value.raw
      !raw.is_a?(String) || !Krikri.bigint_digits(raw.as(String)).nil?
    end

    # Records one resolved variable value for the operation in progress.
    # Only values a filter can deprecate are kept: a string input is parsed
    # by from_yaml/from_yaml_all and never warns, so keeping strings would
    # make every template scope walk thousands of irrelevant entries. A
    # marked bigint keeps its provenance too - it IS an int, so
    # from_yaml/from_yaml_all deprecate it with its YAML node's Origin.
    def self.note_prepared_value(host_name : String?, name : String, raw : JSON::Any, value : JSON::Any) : Nil
      return unless deprecatable_prepared_value?(value)
      @@prepared_values[Fiber.current]?.try(&.<<(PreparedValue.new(host_name, name, raw, value)))
    end

    # The `Origin: ...` block real prints for the VALUE a non-string-input
    # filter deprecated, or nil when this operation never resolved the
    # value - the caller then reports `<unknown>` like real does for an
    # untagged object (a template literal, or a value a filter/operator
    # derived).
    #
    # A direct hit is a value read straight out of a variable that stores
    # it as real loads it (a container, a number: its own YAML node is the
    # tag). A template that names the value only transitively - the role
    # case: `valid: "{{ files['x'] if ... else defaults['x'] }}"` read as
    # `valid | from_yaml` - still carries the INNER value's tag, which is
    # the unique nested leaf of another resolved value, so the same
    # key/index descent the source map already performs locates it. Two
    # different tags for one value cannot be told apart, so krikri stays
    # silent rather than pick one.
    def self.opaque_value_origin(value : JSON::Any) : String?
      entries = @@prepared_values[Fiber.current]?
      return nil unless entries

      # A direct hit is the answer real would give: the tag belongs to the
      # value the variable stores. The nested walk below is the fallback for
      # a value only a template reached transitively, and it is the
      # expensive one, so it never runs once a direct hit is found.
      direct : String? = nil
      entries.reverse_each do |entry|
        next unless entry.value == value && deprecatable_prepared_value?(entry.raw)
        candidate = published_var_origin(entry.host_name, entry.name) || next
        return nil if direct && direct != candidate
        direct = candidate
      end
      return direct if direct

      nested : String? = nil
      entries.reverse_each do |entry|
        path = unique_nested_value_path(entry.value, value) || next
        candidate = published_var_origin(entry.host_name, entry.name, path) || next
        return nil if nested && nested != candidate
        nested = candidate
      end
      nested
    end

    # The key/index path of the ONE node below *container* whose value is
    # *target* - the descent real's per-value tags imply. The root itself is
    # not a candidate (the tag belongs to the node, not to the value again),
    # and a duplicate makes the answer ambiguous (see #opaque_value_origin).
    # The loop executor also uses it to carry a stored value's tag over to
    # the ITEM that holds that value.
    def self.unique_nested_value_path(container : JSON::Any, target : JSON::Any) : Array(String)?
      found = [] of Array(String)
      collect_value_paths(container, target, [] of String, found)
      found.size == 1 ? found[0] : nil
    end

    private def self.collect_value_paths(value : JSON::Any, target : JSON::Any, prefix : Array(String), found : Array(Array(String))) : Nil
      case raw = value.raw
      when Hash(String, JSON::Any)
        raw.each do |key, item|
          path = prefix + [key]
          found << path if item == target
          return if found.size > 1
          collect_value_paths(item, target, path, found)
          return if found.size > 1
        end
      when Array(JSON::Any)
        raw.each_with_index do |item, index|
          path = prefix + [index.to_s]
          found << path if item == target
          return if found.size > 1
          collect_value_paths(item, target, path, found)
          return if found.size > 1
        end
      end
    end

    # ansible-core 2.21's from_yaml/from_yaml_all deprecation for a
    # non-string input ("The from_yaml filter ignored non-string input of
    # type 'list'. This feature will be removed from ansible-core version
    # 2.23."): the filter returns the value untouched and warns once per
    # Origin, the Origin being the value's own tag (see
    # #opaque_value_origin) or `<unknown>` plus the value's Python repr.
    # A None input returns before the warning in real, so callers never
    # reach here for one.
    def self.emit_non_string_filter_deprecation(filter : String, value : JSON::Any) : Nil
      text = "The #{filter} filter ignored non-string input of type '#{Krikri.python_type_name(value)}'. " \
             "This feature will be removed from ansible-core version 2.23."
      # textwrap.shorten(str(value), width=120) via ResultDisplay.shorten_event_repr.
      block = opaque_value_origin(value) || "Origin: <unknown>\n\n#{Krikri::ResultDisplay.shorten_event_repr(value)}"
      Krikri::ResultDisplay.emit_deprecation_with_source_block(text, block)
    end

    # Per-host resolver answering whether *name* is a spelling real
    # actually injects at the top level for that host, published by
    # TaskExecutor#build_vars_context from the fact store's own keys (see
    # #register_injected_fact_spelling_lookup). nil when no probe is
    # registered for the host, so the caller keeps its scope-shape guess
    # instead of going silent.
    @@injected_fact_spelling_lookups = {} of String => (String -> Bool)

    def self.register_injected_fact_spelling_lookup(host_name : String, &block : String -> Bool) : Nil
      @@injected_fact_spelling_lookups[host_name] = block
    end

    def self.injected_fact_spelling?(host_name : String?, name : String) : Bool?
      return nil unless host_name
      block = @@injected_fact_spelling_lookups[host_name]?
      block.try(&.call(name))
    end

    # Whether the template being rendered by the CURRENT fiber site names
    # *name* - the guard that ties a fact read to the template text that
    # named it, for the reads no variable value accounts for (a `when:`
    # clause, a task param, a template file). A read reached only through
    # another variable's value is attributed to that value's declaration
    # instead (see #fact_read_origin).
    def self.deprecation_site_names?(name : String) : Bool
      if path = current_template_file
        content = template_file_content(path)
        return content.try(&.includes?(name)) || false
      end
      if site = current_when_site
        return site.text.try(&.includes?(name)) || false
      end
      if site = current_task_param
        return site.text.try(&.includes?(name)) || false
      end
      false
    end

    # Whether *name* is one of the gathered facts' TOP-LEVEL injected
    # spellings - the names ansible-core 2.21 deprecates (the
    # INJECT_FACTS_AS_VARS default): reading one from a template prints
    # the [DEPRECATION WARNING] naming the reading template's Origin,
    # once per Origin, whichever template kind read it.
    #
    # real tags every clean_facts(facts) VALUE whatever the fact key's
    # shape, so the deprecated name IS that key: setup's `ansible_*` keys
    # inject as `ansible_os_family`, while service_facts/package_facts
    # inject their bare key (`services`), and reads of either spelling
    # warn (dtoch56.prepare_host's `'"systemd-timesyncd.service" in
    # services'`, issue #1021, live-verified vs 2.21.6). The
    # `ansible_facts` dict spelling is namespace_facts' own untagged
    # copy and never warns.
    #
    # clean_facts drops ansible_local plus every `ansible_*_interpreter`
    # key before injecting, so those spellings never deprecate even
    # though krikri's own fact store holds them (ansible_python_interpreter
    # for a local connection) - live-verified against 2.21.6:
    # `ansible_hostname` warns, `ansible_python_interpreter` and
    # `ansible_host` do not.
    #
    # The tag rides the injected VALUE, so a same-named play/role var -
    # which outranks the injected-facts tier - reads untagged and prints
    # no block (live-verified vs 2.21.6: a `services:` play var shadowing
    # service_facts' own stays silent). A scope carrying no copy of the
    # name at all (the text-scan fallbacks) cannot tell the two apart and
    # takes the name-level answer.
    #
    # A set_fact: write keeps whatever OBJECT its value template produced,
    # so it warns only when that object is still the tagged fact itself -
    # a bare `{{ ansible_<fact> }}` copy, which every later read of the
    # name re-trips, while a literal or a value built from the fact is a
    # fresh untagged one (see #set_fact_fact_tagged_value?).
    #
    # Because the injected name IS the fact store's own key spelling, a
    # fact whose cache key carries the `ansible_` prefix is never readable
    # as its bare `ansible_facts` spelling (live-verified vs 2.21.6: with
    # no author var, `{{ distribution }}` is undefined while
    # `{{ ansible_distribution }}` warns). The `ansible_facts` dict names
    # cannot answer that - namespace_facts strips the prefix for every
    # key - so the executor publishes the store's own spellings for the
    # host (see #register_injected_fact_spelling_lookup). Without them an
    # author var holding the fact's own text under the stripped name was
    # misread as the tagged fact: lerwys.logrotate's
    # `distribution: '{{ ansible_distribution }}'` read from its
    # with_first_found candidates printed the deprecation at the candidate
    # line instead of the task var's declaration (issue #1766).
    def self.top_level_fact_name?(name : String, vars : Hash(String, JSON::Any)) : Bool
      top_level_fact_name?(name, vars, 0)
    end

    # *depth* bounds the set_fact-copy chain below: a value written from
    # another set_fact-written name asks this same question one link up,
    # and *history* says which write of that name to answer from when the
    # read is a write's own self-reference (see #set_fact_history_step).
    def self.top_level_fact_name?(name : String, vars : Hash(String, JSON::Any), depth : Int32, history : Hash(String, Int32)? = nil) : Bool
      return false if name == "ansible_local"
      return false if name.ends_with?("_interpreter")
      host_name = host_from_vars(vars)
      if set_fact_var_name?(host_name, name)
        return set_fact_fact_tagged_value?(host_name, name, vars, depth, history)
      end
      facts = vars["ansible_facts"]?.try(&.as_h?)
      return false unless facts
      injected = facts[name]? || (name.starts_with?("ansible_") ? facts[name["ansible_".size..]]? : nil)
      return false unless injected
      # ansible tags the injected VALUE, and its datatag module keeps
      # booleans and nulls untaggable (`_untaggable_types = {type(None),
      # bool}`), so a fact holding one carries no tag and reading it never
      # deprecates - vihuhool.postgresql's `ansible_fips | ternary(...)`
      # default printed a block real ansible never had (issue #2178,
      # live-verified against 2.21.6: `{{ ansible_fips }}` and
      # `when: ansible_fips` print nothing while the same shapes over
      # `ansible_os_family` print their block).
      return false if injected.raw.is_a?(Bool) || injected.raw.nil?
      if injected_fact_spelling?(host_name, name) == false
        return false
      end
      if (ctx = vars[name]?) && ctx != injected
        return false
      end
      true
    end

    # Whether the set_fact: write for *name* stored a deprecated fact's own
    # VALUE rather than a value built from one. ansible tags the value the
    # fact cache injects, and set_fact stores the object its value template
    # produced: a bare `{{ ansible_<fact> }}` copy (and a copy of such a
    # copy) keeps the tag, so every later read of the name trips the
    # deprecation again - a literal, a concatenation and an
    # `ansible_facts[...]` read all build a fresh untagged value and stay
    # silent (issue #1871, live-verified against 2.21.6). The as-written
    # value text comes from the write, see #set_fact_value_text.
    #
    # The tag rides LEAF values, so a CONTAINER keeps it wherever one of
    # its leaves copied such a value through: a list literal whose leaf is
    # `name: '{{ ansible_fqdn }}'`, or the new list a `union(tmpmon)` build
    # from it, still accesses a tagged leaf on every later read and warns
    # again (issue #2034, criecm.nginx, live-verified against 2.21.6).
    # Only a read that rebuilds a scalar - a concatenation, a length, a
    # join - drops it.
    #
    # The tag rides the OBJECT, so a write that names itself reads the
    # generation the previous write stored (a list `+` hands the earlier
    # leaves through) - see #set_fact_history_step.
    private def self.set_fact_fact_tagged_value?(host_name : String?, name : String, vars : Hash(String, JSON::Any), depth : Int32, history : Hash(String, Int32)? = nil) : Bool
      return false if depth > MAX_FACT_TAG_DEPTH
      return true if set_fact_default_fact_tagged?(host_name, name)
      text = set_fact_value_text(host_name, name, history.try(&.[name]?) || 0) || return false
      stripped = text.strip
      if container = json_container_text(stripped)
        return container_carries_tagged_leaf?(container, vars, depth, name, history)
      end
      if single_top_level_span?(stripped) && (stored = vars[name]?) && (stored.as_h? || stored.as_a?)
        return true if container_value_keeps_tagged_leaf?(whole_span_expression(stripped), vars, depth, name, history)
      end
      tagged_fact_copy_text?(stripped, vars, depth, name, history)
    end

    # Whether a single-span set_fact value that renders a CONTAINER still
    # holds ansible's tagged object anywhere. The tag rides the injected
    # fact VALUE, so a filter that builds its result from that value's own
    # tagless elements drops it: bodsch.snapd's
    # `snap_mounts: "{{ ansible_mounts | snap_mounts }}"` stores a fresh
    # list of mount paths, so every later read of `snap_mounts` is silent
    # (issue #2117, live-verified against 2.21.6 - the fact's inner dicts
    # are untagged, only the list the cache injected is). A name whose
    # STORED container already holds a tagged leaf keeps it through the
    # filters that rebuild containers (criecm.nginx's `union(tmpmon)`,
    # issue #2034), and a container LITERAL in the expression puts a
    # fact's own tagged value inside the result as a leaf - but only where
    # that fact's value is what the literal HOLDS, see
    # #container_literal_keeps_tagged_leaf?.
    private def self.container_value_keeps_tagged_leaf?(expr : String, vars : Hash(String, JSON::Any), depth : Int32, owner : String?, history : Hash(String, Int32)?) : Bool
      names = ConditionalEvaluator.referenced_names(expr)
      return false if names.empty?
      return true if container_literal_leaves(expr).any? { |leaf| tagged_fact_expression_text?(leaf, vars, depth, owner, history) }
      host_name = host_from_vars(vars)
      names.any? do |referenced|
        stepped = set_fact_history_step(history, referenced, owner)
        next false unless top_level_fact_name?(referenced, vars, depth + 1, stepped)
        set_fact_container_holds_tagged_leaf?(host_name, referenced, vars, depth + 1, stepped)
      end
    end

    # (see container_value_keeps_tagged_leaf? above: a container literal
    # carries the tag only where the fact's value itself lands in it.)
    # The VALUE leaves of every container literal that is an OPERAND of
    # *expr*: a `[...]`/`{...}` written outside any call, plus the leaves
    # of the literals nested inside one (see
    # #container_literal_keeps_tagged_leaf?). A call's argument list never
    # reaches the value the expression builds, so its contents are no
    # operand of it - while a grouping parenthesis is the expression
    # itself and is read through.
    private def self.container_literal_leaves(expr : String) : Array(String)
      leaves = [] of String
      index = 0
      while index < expr.size
        char = expr[index]
        if char == '\'' || char == '"'
          index = quoted_run_end(expr, index)
          next
        end
        close = char.in?('(', '[', '{') ? matching_bracket_index(expr, index) : nil
        if close.nil?
          index += 1
          next
        end
        if char == '('
          leaves.concat(container_literal_leaves(expr[(index + 1)...close])) unless operand_precedes?(expr, index)
        elsif !operand_precedes?(expr, index)
          collect_container_literal_leaves(expr, index, close, leaves)
        end
        index = close + 1
      end
      leaves
    end

    # Appends the leaves of the literal opened at *open* and closed at
    # *close*, descending into the literals nested inside its elements.
    private def self.collect_container_literal_leaves(expr : String, open : Int32, close : Int32, leaves : Array(String)) : Nil
      container_element_texts(expr[(open + 1)...close], expr[open] == '{').each do |element|
        stripped = element.strip
        next if stripped.empty?
        if stripped.starts_with?('[') || stripped.starts_with?('{')
          leaves.concat(container_literal_leaves(stripped))
        else
          leaves << stripped
        end
      end
    end

    # The index just past the quoted run opening at *index*.
    private def self.quoted_run_end(expr : String, index : Int32) : Int32
      quote = expr[index]
      cursor = index + 1
      while cursor < expr.size
        char = expr[cursor]
        if char == '\\'
          cursor += 2
          next
        end
        return cursor + 1 if char == quote
        cursor += 1
      end
      expr.size
    end

    # Whether an operand ends just before *index*. A bracket after one
    # SUBSCRIPTS (its content is a key, not a value the built container
    # holds) and a parenthesis after one opens a CALL rather than a
    # grouping.
    private def self.operand_precedes?(expr : String, index : Int32) : Bool
      previous = index
      while previous > 0 && expr[previous - 1].whitespace?
        previous -= 1
      end
      return false if previous.zero?
      before = expr[previous - 1]
      before.ascii_alphanumeric? || before == '_' || before == ')' || before == ']' || before == '}' || before == '\'' || before == '"'
    end

    # The index of the bracket closing the literal opened at *index*,
    # quote-aware and nesting any bracket kind, or nil when unbalanced.
    private def self.matching_bracket_index(expr : String, index : Int32) : Int32?
      depth = 0
      cursor = index
      while cursor < expr.size
        char = expr[cursor]
        if char == '\'' || char == '"'
          cursor = quoted_run_end(expr, cursor)
          next
        end
        if char == '[' || char == '{' || char == '('
          depth += 1
        elsif char == ']' || char == '}' || char == ')'
          depth -= 1
          return cursor if depth.zero?
        end
        cursor += 1
      end
      nil
    end

    # Splits one literal's inner text into its elements at top level, and
    # for a mapping hands back each entry's VALUE half.
    private def self.container_element_texts(inner : String, mapping : Bool) : Array(String)
      elements = [] of String
      current = String::Builder.new
      depth = 0
      cursor = 0
      while cursor < inner.size
        char = inner[cursor]
        if char == '\'' || char == '"'
          stop = quoted_run_end(inner, cursor)
          current << inner[cursor...stop]
          cursor = stop
          next
        end
        if char == '(' || char == '[' || char == '{'
          depth += 1
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1 if depth > 0
        elsif char == ',' && depth.zero?
          elements << current.to_s
          current = String::Builder.new
          cursor += 1
          next
        end
        current << char
        cursor += 1
      end
      elements << current.to_s
      mapping ? elements.map { |element| mapping_value_text(element) } : elements
    end

    # The value half of one `key: value` mapping entry, or the entry whole
    # when it carries no top-level colon.
    private def self.mapping_value_text(entry : String) : String
      depth = 0
      cursor = 0
      while cursor < entry.size
        char = entry[cursor]
        if char == '\'' || char == '"'
          cursor = quoted_run_end(entry, cursor)
          next
        end
        if char == '(' || char == '[' || char == '{'
          depth += 1
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1 if depth > 0
        elsif char == ':' && depth.zero?
          return entry[(cursor + 1)..]
        end
        cursor += 1
      end
      entry
    end

    # Whether *name*'s stored set_fact value is a container holding a
    # tagged object inside it, as opposed to a name whose own value object
    # carries the tag - only the former survives a filter that rebuilds the
    # container from the input's elements (see
    # #container_value_keeps_tagged_leaf?).
    private def self.set_fact_container_holds_tagged_leaf?(host_name : String?, name : String, vars : Hash(String, JSON::Any), depth : Int32, history : Hash(String, Int32)? = nil) : Bool
      return false if depth > MAX_FACT_TAG_DEPTH
      text = set_fact_value_text(host_name, name, history.try(&.[name]?) || 0) || return false
      stripped = text.strip
      if container = json_container_text(stripped)
        return container_carries_tagged_leaf?(container, vars, depth, name, history)
      end
      return false unless single_top_level_span?(stripped)
      container_value_keeps_tagged_leaf?(whole_span_expression(stripped), vars, depth, name, history)
    end

    # The container a set_fact param's as-written wire text carries. A
    # literal mapping/sequence value reaches the write as JSON (see
    # parse_module_params' set_fact branch); a `{{ }}` template does not,
    # so a value that merely STARTS with a brace cannot pass for one.
    private def self.json_container_text(text : String) : JSON::Any?
      return nil unless text.starts_with?('{') || text.starts_with?('[')
      return nil if text.starts_with?("{{")
      parsed = JSON.parse(text)
      parsed.raw.is_a?(Hash) || parsed.raw.is_a?(Array) ? parsed : nil
    rescue JSON::ParseException
      nil
    end

    private def self.container_carries_tagged_leaf?(node : JSON::Any, vars : Hash(String, JSON::Any), depth : Int32, owner : String?, history : Hash(String, Int32)?) : Bool
      case raw = node.raw
      when Hash
        raw.each_value.any? { |value| container_carries_tagged_leaf?(value, vars, depth, owner, history) }
      when Array
        raw.any? { |item| container_carries_tagged_leaf?(item, vars, depth, owner, history) }
      when String
        tagged_fact_copy_text?(raw.strip, vars, depth, owner, history)
      else
        false
      end
    end

    # Whether one value text is a bare copy of an already-tagged spelling -
    # the whole value is one `{{ }}` span a filter chain may pass through
    # unchanged (see #identity_preserving_filter?), rooted at a name that
    # still reads a tagged value.
    private def self.tagged_fact_copy_text?(stripped : String, vars : Hash(String, JSON::Any), depth : Int32, owner : String? = nil, history : Hash(String, Int32)? = nil) : Bool
      return false unless single_top_level_span?(stripped)
      tagged_fact_expression_text?(whole_span_expression(stripped), vars, depth, owner, history)
    end

    # Whether one `{{ }}` expression hands a tagged object back as its
    # result: a bare (or identity-filtered) name read, or the arm a
    # top-level jinja conditional actually RAN - its operator binds
    # loosest and returns one arm's object as-is, so a list leaf
    # `"{{ ansible_architecture if cond else ansible_architecture | ... }}"`
    # stores the tagged fact itself, and every later read of the list
    # warns again (issue #2149, live-verified against 2.21.6).
    private def self.tagged_fact_expression_text?(expr : String, vars : Hash(String, JSON::Any), depth : Int32, owner : String?, history : Hash(String, Int32)?) : Bool
      if (arm = selected_conditional_arm(expr, vars))
        return false if arm.empty?
        return tagged_fact_expression_text?(arm, vars, depth, owner, history)
      end
      chain = VariableSubstitutor::FilterEngine.split_chain(expr)
      return false if chain.empty?
      base = chain[0]
      # A dotted/subscripted access, a call or an operator builds a new
      # object just like a filter chain does.
      return false unless base.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      return false unless chain[1..].all? { |segment| identity_preserving_filter?(segment) }
      top_level_fact_name?(base, vars, depth + 1, set_fact_history_step(history, base, owner))
    end

    # The arm a top-level `A if C else B` hands back, or nil when the
    # expression carries no top-level `if` (or its test cannot be answered
    # here). "" is a conditional without an `else` whose test is false:
    # its result is undefined and carries nothing.
    private def self.selected_conditional_arm(expr : String, vars : Hash(String, JSON::Any)) : String?
      if_index = top_level_keyword_index(expr, "if")
      return nil unless if_index
      truthy = expr[0, if_index].strip
      rest = expr[(if_index + 2)..].strip
      else_index = top_level_keyword_index(rest, "else")
      test = (else_index ? rest[0, else_index] : rest).strip
      falsy = else_index ? rest[(else_index + 4)..].strip : ""
      return nil if truthy.empty? || test.empty?
      taken = conditional_arm_truthy?(test, vars)
      return nil if taken.nil?
      taken ? truthy : falsy
    end

    # Jinja's conditional binds loosest, so its keyword sits at bracket
    # depth 0 and outside every quoted string - an `if` inside a filter
    # argument or a string literal is not one. A backslash-escaped quote
    # stays inside the literal (same quoted_run_end walk as the other scans).
    private def self.top_level_keyword_index(expr : String, keyword : String) : Int32?
      depth = 0
      index = 0
      while index < expr.size
        char = expr[index]
        if char == '\'' || char == '"'
          index = quoted_run_end(expr, index)
          next
        elsif char == '(' || char == '[' || char == '{'
          depth += 1
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1
        elsif depth == 0 && keyword_at?(expr, index, keyword)
          return index
        end
        index += 1
      end
      nil
    end

    private def self.keyword_at?(expr : String, index : Int32, keyword : String) : Bool
      return false if index + keyword.size > expr.size
      offset = 0
      while offset < keyword.size
        return false unless expr[index + offset] == keyword[offset]
        offset += 1
      end
      before = index.zero? ? nil : expr[index - 1]
      after = expr[index + keyword.size]?
      !word_char?(before) && !word_char?(after)
    end

    private def self.word_char?(char : Char?) : Bool
      return false unless char
      char.ascii_alphanumeric? || char == '_'
    end

    # The truthiness of a conditional's test, or nil when it cannot be
    # answered. Only TEXT survives of the write by the time a later read
    # asks, so the test is evaluated the way a `when:` clause is - with
    # the reads it makes silenced, since the write's own render already
    # made and attributed them. Re-entering this analysis from inside an
    # evaluation answers nil instead of looping.
    @@conditional_arm_evaluations = {} of Fiber => Bool

    private def self.conditional_arm_truthy?(test : String, vars : Hash(String, JSON::Any)) : Bool?
      fiber = Fiber.current
      return nil if @@conditional_arm_evaluations[fiber]?
      @@conditional_arm_evaluations[fiber] = true
      begin
        suppress_eager_scope_deprecations do
          ConditionalEvaluator.evaluate(test, vars)
        end
      rescue e : ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::OrderingTypeError | ConditionalEvaluator::TemplateDelimiterError | ConditionalEvaluator::UntrustedExpressionError | Krikri::FilterPluginError | Krikri::TestPluginError | RenderExpressionError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError | KrikriJinja::TemplateError
        VariableSubstitutor::Rerender.re_raise_recursion(e)
        nil
      ensure
        @@conditional_arm_evaluations.delete(fiber)
      end
    end

    # Whether an unevaluated EXPRESSION names a top-level fact alias. The
    # lenient is-defined handler (ConditionalEvaluator) answers such a
    # clause without resolving the name, so no read ever reaches this
    # class and the expression text is the only place the read is visible.
    # The names come from the engine's own parse, so a bare fact spelling
    # (`getent_passwd is defined`, issue #1599 - real 2.21.6 warns for it
    # exactly as for the prefixed one) is found without a text scan; the
    # `ansible_` scan stays as the fallback for text the parser rejects.
    def self.fact_alias_named_in_expression?(text : String, vars : Hash(String, JSON::Any)) : Bool
      return true if ConditionalEvaluator.referenced_names(text).any? { |name| top_level_fact_name?(name, vars) }
      text.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| top_level_fact_name?(match[0], vars) }
    end

    # ansible-core records at most ONE INJECT_FACTS_AS_VARS deprecation per
    # top-level templating operation: the deprecate tag instance is shared by
    # every injected fact, so its audit context keeps the first access only.
    # Live-verified against 2.21.6: one `msg: "{{ d1 }}/{{ d2 }}"` whose two
    # role defaults each read a different fact prints ONE block, at the first
    # value's defining site, while a LATER task reading d2 gets d2's - a task
    # param, a when: clause and a template file each start a fresh operation,
    # so the fiber's rendering site IS the operation identity (issue #964).
    @@tripped_fact_deprecation_ops = Set(String).new

    # The operation identity of an in-process EXPRESSION evaluation that no
    # render site names. Real evaluates an expression inside one templating
    # operation, and using a variable as a WHOLE VALUE there finalizes the
    # container it holds, rendering every leaf in that same audit context -
    # which keeps only the first fact access. A role default's dict whose
    # leaves each read a fact therefore prints one block, at the earliest
    # fact-naming leaf (live-verified against 2.21.6: suzuki-shunsuke
    # .consul_config's `consul_default_config` read through assert's
    # `consul_merged_config is defined`, issue #1827). A SUBSCRIPTED use
    # (`.attr`/`[key]`) resolves only that leaf, its own operation, so it
    # mints nothing and keeps the per-Origin emission - one `that:` item per
    # leaf prints one block each, as real does.
    #
    # Only the OUTERMOST evaluation mints: the leaves an expression
    # resolves render inside it, and real's nested renders share the
    # enclosing audit context (see JinjaRenderer#evaluate_value_once!).
    @@expression_op_scopes = {} of Fiber => Array(String)
    @@expression_op_seq = 0_i64
    @@expression_eval_depth = {} of Fiber => Int32

    def self.enter_expression_eval : Nil
      bump_depth(@@expression_eval_depth)
    end

    def self.exit_expression_eval : Nil
      drop_depth(@@expression_eval_depth)
    end

    def self.expression_eval_depth : Int32
      depth_value(@@expression_eval_depth)
    end

    def self.push_expression_op_scope : Nil
      @@expression_op_seq += 1
      push_fiber_stack(@@expression_op_scopes, "expr:#{@@expression_op_seq}")
    end

    def self.pop_expression_op_scope : Nil
      pop_fiber_stack(@@expression_op_scopes)
    end

    def self.current_expression_op_scope : String?
      fiber_stack_top(@@expression_op_scopes)
    end

    # A task-argument DICT real templates in ONE `templar.template(args)`
    # call - validate_argument_spec's action collects every spec option it
    # found in task_vars and hands the whole dict to the templar. The values
    # render under one audit context, which keeps only the FIRST fact access
    # of the entire dict (live-verified vs 2.21.6: two spec options each
    # reading a fact print a single block, at the earlier declaration), so
    # this identity has to outrank the per-value expression scope a whole-
    # value reference below it mints.
    @@arguments_dict_templating_ops = {} of Fiber => Array(String)

    def self.with_arguments_dict_templating(& : -> T) : T forall T
      @@expression_op_seq += 1
      push_fiber_stack(@@arguments_dict_templating_ops, "argsdict:#{@@expression_op_seq}")
      begin
        yield
      ensure
        pop_fiber_stack(@@arguments_dict_templating_ops)
      end
    end

    def self.current_arguments_dict_templating_op : String?
      fiber_stack_top(@@arguments_dict_templating_ops)
    end

    # Runs *block* with *value* - a variable's OWN stored value the caller
    # templated itself rather than through the engine's variable
    # resolution - registered as the value being re-rendered, so a
    # top-level fact read inside it deprecates at that value's declaration
    # (see #fact_read_origin). An unplaceable declaration stays unregistered:
    # real points at the value, so the alternative would be a read this
    # engine cannot attribute at all.
    #
    # A CONTAINER value registers as a container frame instead of a text
    # one: real tags every stored leaf with its own defining position, so a
    # caller that renders the leaves itself reaches a read at the LEAF's
    # declaration (validate_argument_spec collects each spec option out of
    # task_vars, and such an option may well be a list or dict - issue
    # #2481, where a list option's read belongs to the validation task and
    # to that element's own line).
    def self.with_value_declaration_origin(host_name : String?, name : String, value : JSON::Any, & : -> T) : T forall T
      text = value.raw.as?(String)
      container = text.nil? && (value.as_a? || value.as_h?)
      return yield unless (text || container) && published_var_origin(host_name, name)
      push_preparing_var(host_name, name, text, value)
      begin
        yield
      ensure
        pop_preparing_var
      end
    end

    # Real runs each LOOP ITEM in its own templating context, so the same
    # args text templated for item N+1 raises a FRESH deprecation the item's
    # own result carries (build_loop_result extends the aggregate from every
    # item's list), while Display still prints one block per Origin - the
    # registered-stat case: items each hold the entry (issue #1668). The
    # loop's item index therefore joins the operation
    # identity; outside a loop pass the identity is unchanged.
    def self.current_fact_deprecation_op : String?
      base = fact_deprecation_op_base
      return nil unless base
      if (state = @@loop_item_fact_states[Fiber.current]?.try(&.last?)) && state.index >= 0
        return "#{base}:item#{state.index}"
      end
      base
    end

    private def self.fact_deprecation_op_base : String?
      if path = current_template_file
        return "file:#{File.expand_path(path)}"
      end
      if site = current_when_site
        # The clause TEXT is part of the identity: real evaluates each item
        # of a when: list as its own templating operation, so a list whose
        # two items each read a fact prints one block per item, each pinned
        # at its own item token (live-verified vs 2.21.6, issue #990).
        return "when:#{site.source_file}:#{site.source_line}:#{site.exact_col}:#{site.text}"
      end
      # A loop source's candidates are one operation too: real renders
      # them through a single templar call, so only the first element's
      # fact access gets the block (mullholland.ntp's with_first_found,
      # issue #956 - live-verified vs 2.21.6: one block, at the first
      # candidate that named a fact).
      if site = current_loop_source_site
        return "loop:#{site.source_file}:#{site.source_line}:#{site.key}"
      end
      if site = current_task_param
        # A free-form `k=v k2=v2` directive is ONE templating operation in
        # ansible: the whole args scalar renders as a single template, so
        # only the FIRST param's fact read gets the block (live-verified
        # against 2.21.6: one line naming two different facts in two k=v
        # params prints one block, at the first param's token, issue #1223).
        return "param:freeform:#{site.source_file}:#{site.source_line}" if site.free_form
        # The rendered TEXT is part of the identity the same way the when:
        # clause's is: a task's own name: template and a module's own
        # `name:` param are two separate operations in ansible-core (each
        # prints one block) - but both are recorded under the same
        # (task line, "name") site
        # here, so without the text the second read was deduped away.
        return "param:#{site.source_file}:#{site.source_line}:#{site.key}:#{site.text}"
      end
      # A loop's ITEM RENDER pass with no site of its own (with_flattened:
      # cannot be located - its two spellings share one task field, see
      # TaskExecutor#loop_source_keyword): real still renders the whole
      # list through one templar call, whose shared deprecate tag keeps
      # only the first fact access, so the pass keeps that identity (see
      # #with_loop_item_render_op).
      if op = current_loop_item_render_op
        return op
      end
      # A task-argument dict templated as ONE operation outranks the scope
      # one of its values mints: real keeps only the dict's first fact
      # access (see #with_arguments_dict_templating).
      if op = current_arguments_dict_templating_op
        return op
      end
      # The enclosing in-process expression evaluation is the operation
      # when no render site names one (see @@expression_op_scopes).
      current_expression_op_scope
    end

    # Templating-operation identity for a loop's ITEM RENDER pass, used when
    # the loop form has no site of its own to name one (with_flattened:).
    # ansible renders the loop's item list through a single templar call,
    # and the deprecate tag every injected fact shares keeps only that
    # operation's FIRST access - so a list whose several leaves read the
    # same fact warns once, at the earliest such leaf (live-verified vs
    # 2.21.6: five with_flattened items reading it print one block).
    @@loop_item_render_ops = {} of Fiber => Array(String)

    def self.with_loop_item_render_op(op : String?, & : -> T) : T forall T
      return yield unless op
      push_fiber_stack(@@loop_item_render_ops, op)
      begin
        yield
      ensure
        pop_fiber_stack(@@loop_item_render_ops)
      end
    end

    def self.current_loop_item_render_op : String?
      fiber_stack_top(@@loop_item_render_ops)
    end

    # Fiber-scoped probes behind #with_fact_read_probe: the loop executor
    # needs to know which of an ITEM's own values ended up being a
    # deprecated fact's VALUE (ansible tags the value, not the name),
    # because a later read of such a value trips the deprecation again in
    # that read's own templating operation (see
    # #emit_loop_item_fact_deprecation). The paths are kept per member:
    # real keeps a container's members unrendered until an access reaches
    # them, so only a read of the tagged member itself warns.
    class FactReadProbe
      getter tagged_paths = [] of Array(String)

      def record(path : Array(String)) : Nil
        tagged_paths << path unless tagged_paths.includes?(path)
      end
    end

    @@fact_read_probes = {} of Fiber => Array(FactReadProbe)

    # Runs *block* with a fact-read probe open, returning its value and the
    # paths of the values it resolved from a bare reference to a top-level
    # fact (empty for a value ansible never tags).
    def self.with_fact_read_probe(& : -> T) : {T, Array(Array(String))} forall T
      probe = FactReadProbe.new
      push_fiber_stack(@@fact_read_probes, probe)
      begin
        result = yield
        {result, probe.tagged_paths}
      ensure
        pop_fiber_stack(@@fact_read_probes)
      end
    end

    # Marks the value being resolved by the open probe as a deprecated
    # fact's own value. *expression* is the WHOLE template text if the
    # render covered one bare `{{ name }}` span, nil for anything else
    # (mixed literal text, a filter chain, a dotted access) - those build a
    # fresh value ansible never tags. *path* is where that value sits inside
    # the probed item (the item itself for no key/index path).
    def self.note_bare_fact_reference(expression : String?, vars : Hash(String, JSON::Any), path : Array(String) = [] of String) : Nil
      return unless expression
      return unless expression.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      return unless top_level_fact_name?(expression, vars)
      @@fact_read_probes[Fiber.current]?.try(&.last?).try(&.record(path))
    end

    # #note_bare_fact_reference for a whole template STRING: only a single
    # `{{ <bare name> }}` span hands back the fact's own value, while mixed
    # text or a filter chain builds a fresh untagged one.
    def self.note_bare_fact_template(template : String, vars : Hash(String, JSON::Any), path : Array(String) = [] of String) : Nil
      @@fact_read_probes[Fiber.current]?.try(&.last?).try(&.record(path)) if bare_fact_template?(template, vars)
    end

    def self.bare_fact_template?(template : String, vars : Hash(String, JSON::Any)) : Bool
      stripped = template.strip
      return false unless stripped.starts_with?("{{") && stripped.ends_with?("}}") && stripped.scan("{{").size == 1
      expression = whole_span_expression(stripped)
      expression.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) && top_level_fact_name?(expression, vars)
    end

    # A loop SOURCE filtered through a pipeline (`users | flatten(1)`) is
    # evaluated before the loop's item render, so the raw item text no longer
    # carries the `{{ }}` leaves the fact-read probe normally finds. Collect
    # the values those bare fact leaves resolved to while the source renders,
    # then match them back onto the resolved items' members so a later read
    # (`u.user` in a task param) warns at its own site the way ansible's lazy
    # value tags do (live-verified against 2.21.6, issue #3018).
    class FactValueProbe
      getter tagged_values = [] of JSON::Any

      def record(value : JSON::Any) : Nil
        tagged_values << value unless tagged_values.any? { |existing| existing == value }
      end
    end

    @@fact_value_probes = {} of Fiber => Array(FactValueProbe)

    def self.with_fact_value_probe(& : -> T) : {T, Array(JSON::Any)} forall T
      probe = FactValueProbe.new
      push_fiber_stack(@@fact_value_probes, probe)
      begin
        result = yield
        {result, probe.tagged_values}
      ensure
        pop_fiber_stack(@@fact_value_probes)
      end
    end

    def self.note_bare_fact_value(template : String, vars : Hash(String, JSON::Any), value : JSON::Any) : Nil
      return if current_leaf_unreached?
      return unless bare_fact_template?(template, vars)
      @@fact_value_probes[Fiber.current]?.try(&.last?).try(&.record(value))
    end

    @@pending_loop_source_tagged_values = {} of Fiber => Array(JSON::Any)

    def self.pending_loop_source_tagged_values=(values : Array(JSON::Any)) : Nil
      @@pending_loop_source_tagged_values[Fiber.current] = values unless values.empty?
    end

    def self.take_pending_loop_source_tagged_values : Array(JSON::Any)
      @@pending_loop_source_tagged_values.delete(Fiber.current) || [] of JSON::Any
    end

    def self.clear_pending_loop_source_tagged_values : Nil
      @@pending_loop_source_tagged_values.delete(Fiber.current)
    end

    # Set when a loop source was an explicit one-element array around a bare
    # top-level fact reference (`loop: ["{{ ansible_user_id }}"]`): its
    # single item IS the deprecated fact value, so later reads of it trip
    # the deprecation again (see #emit_loop_item_fact_deprecation). The
    # DIRECT scalar form (`loop: "{{ ansible_interfaces }}"`) iterates the
    # fact's own elements instead, which carry no tag.
    @@loop_source_fact_tether = {} of Fiber => Bool

    def self.mark_loop_source_fact_tether(template : String, vars : Hash(String, JSON::Any)) : Nil
      @@loop_source_fact_tether[Fiber.current] = bare_fact_template?(template, vars)
    end

    def self.take_loop_source_fact_tether : Bool
      @@loop_source_fact_tether.delete(Fiber.current) || false
    end

    # Cleared at every loop-source resolution so a source that RESOLVES
    # without being executed (a when:-false block's skip printer) cannot
    # leave the mark behind for the next task's loop.
    def self.clear_loop_source_fact_tether : Nil
      @@loop_source_fact_tether.delete(Fiber.current)
    end

    # One loop iteration's own state for the deferred fact reads below:
    # *loop_var* is the name the item is bound under, *tagged_paths* where
    # inside the item a deprecated fact's own value sits (see
    # #emit_loop_item_fact_deprecation).
    class LoopItemFactState
      getter loop_var : String
      property tagged_paths : Array(Array(String))
      # The iteration this state belongs to (-1 until the loop executor
      # binds one), used to keep each item's deprecation entries its own.
      property index : Int32

      def initialize(@loop_var : String, @tagged_paths : Array(Array(String)) = [] of Array(String), @index : Int32 = -1)
      end
    end

    @@loop_item_fact_states = {} of Fiber => Array(LoopItemFactState)

    def self.push_loop_item_fact_state(loop_var : String) : LoopItemFactState
      state = LoopItemFactState.new(loop_var)
      push_fiber_stack(@@loop_item_fact_states, state)
      state
    end

    def self.pop_loop_item_fact_state : Nil
      pop_fiber_stack(@@loop_item_fact_states)
    end

    def self.loop_item_fact_tagged_paths=(tagged_paths : Array(Array(String))) : Nil
      @@loop_item_fact_states[Fiber.current]?.try(&.last?).try(&.tagged_paths = tagged_paths)
    end

    def self.loop_item_fact_index=(index : Int32) : Nil
      @@loop_item_fact_states[Fiber.current]?.try(&.last?).try(&.index = index)
    end

    # Loop item fact states stack: a looped include_tasks: hands the included
    # task its outer item under a loop variable of its own (issue #3019), and
    # when that included task itself loops, its iteration state sits above the
    # inherited one. A read of either loop variable must find its own state,
    # the innermost winning a shared name (issue #3017).
    private def self.loop_item_fact_state_for(name : String) : LoopItemFactState?
      return nil unless stack = @@loop_item_fact_states[Fiber.current]?
      stack.reverse_each do |state|
        return state if state.loop_var == name
      end
      nil
    end

    # Emits the INJECT_FACTS_AS_VARS deprecation for a READ of the loop
    # variable itself when the item bound to it holds a deprecated fact's
    # own value: ansible tags the VALUE (not just the name), so a read that
    # reaches such a value trips the deprecation again, inside THAT
    # templating operation - the block carries the operation's own Origin (a
    # task param's value token, a when: clause's), not the loop source's
    # (live-verified against 2.21.6 on an item of `"{{ ansible_user_id }}"`
    # read from debug's msg:, a when: and a loop_control.label). A read that
    # only touches the container renders no member, so it prints nothing
    # (live-verified against 2.21.6: `when: item.token is defined` on an
    # item whose `name` leaf is a fact's value, issue #2183). Returns true
    # when it emitted.
    def self.emit_loop_item_fact_deprecation(name : String) : Bool
      state = loop_item_fact_state_for(name)
      return false unless state
      # The empty guard is load-bearing: reads_tagged_item_paths? on []
      # falls through to ExpressionReadPaths.reads_any?, true with no scope.
      return false if state.tagged_paths.empty?
      return false unless reads_tagged_item_paths?(name, state.tagged_paths)
      origin = current_deprecation_origin(name) || loop_item_read_value_origin
      return false unless origin
      emit_fact_deprecation(origin)
      true
    end

    # Whether an operation reading *name* reaches any of *tagged* - the
    # key/index paths inside a loop item whose value IS a deprecated fact's
    # value. An EMPTY path means the item itself is that value, so every read
    # of it trips the tag; otherwise real keeps the item's members unrendered
    # until an access reaches one, and only that read warns (see
    # ExpressionReadPaths.reads_any?). Shared by the per-item arg reads and
    # the loop_control.label probe.
    def self.reads_tagged_item_paths?(name : String, tagged : Array(Array(String))) : Bool
      return true if tagged.any?(&.empty?)
      VariableSubstitutor::ExpressionReadPaths.reads_any?(name, tagged)
    end

    # Where inside a STORED variable's value a deprecated fact's own resolved
    # value sits. ansible tags the VALUE a fact read produced, and both
    # writes that store such an object keep that tag - `register:` (which
    # echoes each loop item into every per-item result under the loop
    # variable's name) and `set_fact:` (which stores whatever object its
    # value template produced) - so every later templating operation that
    # reaches the tagged member warns again, Origin'd at the reading
    # operation rather than at the value's declaration (live-verified against
    # 2.21.6, issue #2296: diodonfrost.p10k's
    # `loop: "{{ p10k_users_register.results }}"`, whose results carry the
    # `ansible_user_id`-tagged item from a `- "{{ ansible_user_id }}"`
    # default; issue #2451: apham0001.pure_ftpd's
    # `set_fact: pureftpd_config_compiled: "{{ pureftpd_config }}"`, whose
    # `MaxClientsPerIP` member is `{{ ansible_processor_cores }}`).
    #
    # Paths are relative to the stored value, and an EMPTY path means the
    # stored value IS the tagged object, so any read of it trips the block
    # (a bare `{{ ansible_fqdn }}` copy, a loop item that is one tagged
    # scalar) while a member path only warns for a read that reaches that
    # member. Keyed per host and replaced by every write of the name, so a
    # name reused for an untagged value cannot keep warning.
    @@stored_tagged_value_paths = {} of String => Hash(String, Array(Array(String)))

    def self.add_stored_tagged_value_paths(host_name : String, name : String, paths : Array(Array(String))) : Nil
      (@@stored_tagged_value_paths[host_name] ||= Hash(String, Array(Array(String))).new)[name] = paths
    end

    def self.clear_stored_tagged_value_paths(host_name : String?, name : String) : Nil
      return unless host_name
      @@stored_tagged_value_paths[host_name]?.try(&.delete(name))
    end

    def self.stored_tagged_value_paths(host_name : String?, name : String) : Array(Array(String))
      return [] of Array(String) unless host_name
      @@stored_tagged_value_paths[host_name]?.try(&.[name]?) || [] of Array(String)
    end

    # The `register:` write's records: ansible echoes each loop item back
    # into its per-item result, so an item's tagged paths sit under
    # `results.<index>.<loop var>`.
    def self.record_loop_result_tagged_paths(host_name : String, register_name : String,
                                             item_key : String,
                                             tagged_item_paths : Array(Array(Array(String)))) : Nil
      paths = [] of Array(String)
      tagged_item_paths.each_with_index do |item_tagged, index|
        prefix = ["results", index.to_s, item_key]
        item_tagged.each { |item_path| paths << (prefix + item_path) }
      end
      return if paths.empty?
      record_tagged_value_write(host_name, register_name, next_tagged_value_write)
      add_stored_tagged_value_paths(host_name, register_name, paths)
    end

    # The `set_fact:` write's records, computed from the value's AS-WRITTEN
    # text because a later read sees the name already defined by the write
    # (see #set_fact_tagged_paths). Every write replaces the name's paths,
    # which also drops a registered result's tags when a set_fact takes the
    # name over - the two share one precedence tier and the last write wins.
    def self.record_set_fact_tagged_paths(host_name : String?, name : String, paths : Array(Array(String))) : Nil
      return unless host_name
      clear_stored_tagged_value_paths(host_name, name)
      return if paths.empty?
      add_stored_tagged_value_paths(host_name, name, paths)
    end

    # The same registry seen from the ITEMS a later loop iterates over a
    # registered aggregate: one entry per `results[<index>]`, holding the
    # paths the tag sits at INSIDE that item (its `results.<index>.` prefix
    # stripped). A loop over the aggregate hands those items on still
    # tagged, so a per-item read that reaches one of these paths warns at
    # its own site - a loop_control.label naming the echoed member included
    # (issue #2376: galaxyproject.pulsar's `label: "{{ item.item }}"` over a
    # loop whose items came from `"{{ ansible_user_id }}"`, live-verified vs
    # 2.21.6).
    def self.registered_result_item_tagged_paths(host_name : String?, register_name : String) : Array(Array(Array(String)))
      per_index = {} of Int32 => Array(Array(String))
      stored_tagged_value_paths(host_name, register_name).each do |path|
        next unless path.size > 2 && path[0] == "results"
        index = path[1].to_i?
        next unless index
        (per_index[index] ||= [] of Array(String)) << path[2..]
      end
      return [] of Array(Array(String)) if per_index.empty?
      Array(Array(Array(String))).new(per_index.keys.max + 1) do |index|
        per_index[index]? || [] of Array(String)
      end
    end

    # Emits the INJECT_FACTS_AS_VARS block for a read that reaches a stored
    # variable's tagged value - the ONE emitter of every such read, whatever
    # wrote the value. *access* is the key/index path the reader knows it
    # subscripts (the bare-variable loop-source fast path); nil means the
    # expression being evaluated decides (see
    # ExpressionReadPaths.finalizes_any? and #reads_member_any?). A
    # `with_<lookup>:` loop source passes *lookup_invocation*: real renders
    # that value inside the lookup machinery, which carries no source
    # position, so the block loses the keyword's Origin and prints its
    # `While processing 'invoke_lookup()'` headline over a constant
    # `Origin: <unknown>` instead. That constant is what real's own
    # de-duplication keys on, so the run prints it once no matter how many
    # `with_items:` sources reach a tagged value (live-verified vs 2.21.6,
    # issue #2376; issue #2451's pure_ftpd `with_dict:` source).
    def self.emit_stored_tagged_value_read_deprecation(name : String, vars : Hash(String, JSON::Any),
                                                       access : Array(String)? = nil,
                                                       lookup_invocation : Bool = false) : Nil
      tagged = stored_tagged_value_paths(host_from_vars(vars), name)
      return if tagged.empty?
      reached = if access
                  tagged.any? { |path| VariableSubstitutor::ExpressionReadPaths.access_covers?(access, path) }
                else
                  reaches_stored_tagged_value?(name, tagged)
                end
      return unless reached
      if lookup_invocation
        ResultDisplay.emit_unplaced_top_level_fact_deprecation(LOOKUP_INVOCATION_TEMPLATE)
      else
        emit_fact_deprecation(current_deprecation_origin(name), tagged_value_write(vars, name))
      end
    end

    # Whether the operation being evaluated reads through to one of *tagged*.
    # #finalizes_any? covers the plain chain a template ends on, and
    # #reads_member_any? the access a test or operator makes
    # (`when: cfg[item] is not defined` renders the member and warns,
    # live-verified against 2.21.6), while neither warns for a filter or
    # call that only CONSUMES the container - `{{ cfg | length }}` builds a
    # fresh value (issue #2296).
    private def self.reaches_stored_tagged_value?(name : String, tagged : Array(Array(String))) : Bool
      return true if tagged.any?(&.empty?)
      VariableSubstitutor::ExpressionReadPaths.finalizes_any?(name, tagged) ||
        VariableSubstitutor::ExpressionReadPaths.reads_member_any?(name, tagged)
    end

    # Whether a read of a value whose tag sits at *tagged* warns. An EMPTY
    # path means the value ITSELF is the tagged object, so any read of it
    # trips the block. *access* is the key/index path the reader subscripts
    # the value with: nil is a whole-value read (a container's members stay
    # unrendered, so only a tag on the value itself counts) and an empty
    # list an object-only test, which reaches no member at all. The one
    # reach rule every static read walk shares with the live emitters.
    def self.tagged_value_reached_by_access?(tagged : Array(Array(String)), access : Array(String)?) : Bool
      return false if tagged.empty?
      return true if tagged.any?(&.empty?)
      return false unless access
      return false if access.empty?
      tagged.any? { |path| VariableSubstitutor::ExpressionReadPaths.access_covers?(access, path) }
    end

    # The template-file walk's read probe (see
    # TemplateActionPlugin#emit_template_deprecation_probes): whether a read
    # of *name* through *access* reaches a value ansible tagged - a loop
    # item bound to it (see #emit_loop_item_fact_deprecation) or a stored
    # variable's tagged member (see
    # #emit_stored_tagged_value_read_deprecation). A file render hands the
    # engine its whole scope up front with no per-read resolver hook, so the
    # walk asks the same question statically and both stay in step.
    def self.tagged_read_at?(name : String, access : Array(String)?, vars : Hash(String, JSON::Any)) : Bool
      if state = loop_item_fact_state_for(name)
        if tagged_value_reached_by_access?(state.tagged_paths, access)
          return true
        end
      end
      tagged_value_reached_by_access?(stored_tagged_value_paths(host_from_vars(vars), name), access)
    end

    # Whether *expr* reads through to a tagged value anywhere - the same
    # question #tagged_read_at? answers for one name, asked of a whole
    # expression that never reaches the renderer (an unbraced `when:` clause
    # is evaluated as an expression, so no per-read hook fires for it).
    def self.tagged_value_read_in_expression?(expr : String, vars : Hash(String, JSON::Any)) : Bool
      VariableSubstitutor::ExpressionReadPaths.new(expr, vars).read_accesses.any? do |name, accesses|
        accesses.nil? ? tagged_read_at?(name, nil, vars) : accesses.any? { |access| tagged_read_at?(name, access, vars) }
      end
    end

    # Whether *text* names any variable whose stored value carries a tag - the
    # cheap pre-check a caller makes before parsing the expression, since
    # almost every `when:` clause names nothing this registry knows.
    def self.stored_tagged_name_in_text?(text : String, vars : Hash(String, JSON::Any)) : Bool
      return false unless host_name = host_from_vars(vars)
      stored = @@stored_tagged_value_paths[host_name]?
      return false unless stored
      stored.any? { |name, tagged| !tagged.empty? && text.includes?(name) }
    end

    # The paths inside the value a `set_fact:` write stores where a
    # deprecated fact's own resolved value sits, from the write's as-written
    # text and the PRE-write scope. A container literal keeps the tag on
    # whichever leaf's own template hands a tagged object back, while a
    # single bare `{{ name }}` span stores *name*'s own object - the tag then
    # rides the stored value itself (an empty path) or the member of it
    # whose template read the fact (issue #2451's
    # `pureftpd_config_compiled: "{{ pureftpd_config }}"`, whose
    # `MaxClientsPerIP` default is `{{ ansible_processor_cores }}`).
    def self.set_fact_tagged_paths(text : String, vars : Hash(String, JSON::Any)) : Array(Array(String))
      stripped = text.strip
      found = [] of Array(String)
      if container = json_container_text(stripped)
        collect_stored_tagged_value_paths(container, [] of String, vars, 0, found)
        return found
      end
      return found unless single_top_level_span?(stripped)
      referenced = whole_span_expression(stripped)
      return found unless referenced.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      return [[] of String] if top_level_fact_name?(referenced, vars)
      # A bare copy of an untagged name: the tag rides whatever that name's
      # own container holds, rendered for the first time by this very write.
      stored = vars[referenced]?
      return found unless stored && (stored.as_h? || stored.as_a?)
      collect_stored_tagged_value_paths(stored, [] of String, vars, 1, found)
      found
    end

    private def self.collect_stored_tagged_value_paths(node : JSON::Any, path : Array(String),
                                                       vars : Hash(String, JSON::Any), depth : Int32,
                                                       found : Array(Array(String))) : Nil
      return if depth > MAX_FACT_TAG_DEPTH
      case raw = node.raw
      when Hash(String, JSON::Any)
        raw.each { |key, value| collect_stored_tagged_value_paths(value, path + [key], vars, depth, found) }
      when Array(JSON::Any)
        raw.each_with_index do |value, index|
          collect_stored_tagged_value_paths(value, path + [index.to_s], vars, depth, found)
        end
      when String
        stripped = raw.strip
        return unless output_or_block_tag_text?(stripped)
        found << path if tagged_fact_copy_text?(stripped, vars, depth)
      end
    end

    # The name a loop source's bare `{{ name }}` spelling reads, or nil - the
    # loop executor resolves such a source through the variable context
    # rather than the engine, so the name is what ties its items back to a
    # stored tagged value (see #stored_tagged_value_paths and the executor's
    # own item-level seeding).
    def self.bare_reference_name(text : String) : String?
      stripped = text.strip
      return nil unless single_top_level_span?(stripped)
      referenced = whole_span_expression(stripped)
      referenced.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) ? referenced : nil
    end

    # The template description real's lookup invocation carries into the
    # deprecation it trips (ansible-core's `_invoke_lookup` frame).
    LOOKUP_INVOCATION_TEMPLATE = "invoke_lookup()"

    # The declaration of the VALUE whose own template is being re-rendered
    # right now, for a loop-item read that rides no render site (a task
    # `vars:` value renders eagerly at the context build, its own
    # declaration being the Origin ansible shows for a read inside it).
    private def self.loop_item_read_value_origin : String?
      return nil unless stack = @@preparing_vars[Fiber.current]?
      stack.reverse_each do |preparing|
        next if preparing.text.nil?
        return published_var_origin(preparing.host_name, preparing.name)
      end
      nil
    end

    # Runs *block* with the top-level fact and internal-`vars`-dict reads it
    # makes SILENCED when *condition* cannot compile at all. jinja2 resolves
    # filter and test NAMES while it compiles a template, so a clause naming
    # one nothing implements fails before a single variable is resolved:
    # real prints no INJECT_FACTS_AS_VARS block for any fact the clause, or a
    # value its render would have reached, would have read (issue #1967's
    # dotstrap.sensible `when: ansible_user_shell | match(...)`; issue
    # #2399's azavea.scala dependency clause `| version_compare(...)`, whose
    # block krikri printed at the entry while real printed none).
    #
    # ConditionalEvaluator.uncompilable_clause? is the one place that
    # decision is made. A `when:` clause records it on the when site pushed
    # for its evaluation, so every read its render, short-circuit pre-pass or
    # a lookup inside it makes is silenced at the emission chokepoints (see
    # #current_when_clause_uncompilable?); a caller with no such site -
    # assert:'s `that:` items - wraps its own emissions in this block, which
    # routes them through the same "real never makes this read" counter the
    # eager-scope guard uses.
    def self.without_uncompilable_clause_reads(condition : String, vars : Hash(String, JSON::Any), & : -> T) : T forall T
      return yield unless ConditionalEvaluator.uncompilable_clause?(condition, vars)
      suppress_eager_scope_deprecations { yield }
    end

    # Which write stored the tagged object each name holds. ansible records
    # the first access per deprecation TAG in one templating operation: every
    # injected fact shares one tag, while the values one set_fact/register
    # result copied from facts come back carrying a tag of that result's own.
    # So `[copy, other_var_reading_a_fact]` prints two blocks, and two copies
    # from the same task print one (issue #2938, jetune.docker's recap debug,
    # live-verified vs 2.21.6).
    @@tagged_value_writes = Hash({String, String}, Int32).new
    @@tagged_value_write_count = 0

    def self.next_tagged_value_write : Int32
      @@tagged_value_write_count += 1
    end

    def self.record_tagged_value_write(host_name : String, name : String, write : Int32) : Nil
      @@tagged_value_writes[{host_name, name}] = write
    end

    def self.tagged_value_write(vars : Hash(String, JSON::Any), name : String) : Int32?
      host_name = host_from_vars(vars)
      host_name ? @@tagged_value_writes[{host_name, name}]? : nil
    end

    # Emits the INJECT_FACTS_AS_VARS deprecation for a placeable Origin while
    # keeping ansible's one-block-per-templating-operation record. A read
    # whose Origin krikri cannot place (nil) stays silent and does not spend
    # the operation's block, so a later placeable read in the same operation
    # still gets it - real keeps the first ACCESS, whichever fact it named.
    def self.emit_fact_deprecation(origin : String?, write : Int32? = nil) : Nil
      return unless origin
      # A read inside a container member the current expression never
      # reaches is one real ansible never makes (issue #2144).
      return if current_leaf_unreached?
      return if suppress_eager_scope_deprecations?
      # A read inside a conditional clause jinja2 cannot compile is one real
      # never makes either (issue #2399) - the gate every emitter inherits,
      # see #current_when_clause_uncompilable?.
      return if current_when_clause_uncompilable?
      # A capture is open (a task `vars:` value rendering eagerly at
      # vars-context build): the reading belongs to whichever render
      # CONSUMES the value, so it is recorded against the value's name
      # instead of displayed - see #capture_var_deprecations.
      if ResultDisplay.capture_eager_var_deprecation(-> { emit_fact_deprecation(origin, write) })
        return
      end
      # A deferred scope displays nothing unless its dynamic include ends up
      # skipped, so the operation record must not be spent on it: the tasks
      # that include loads re-evaluate the very same clause as an operation
      # of their own, and a record real never made silenced them (issue
      # #990 - jetune.docker's block-level `when: ansible_os_family == ...`
      # printed nothing while its include ran). The record is therefore
      # claimed by the REPLAY itself: a dropped scope never spends it, while
      # one operation's several reads still collapse to the single block
      # real prints whichever way it displays (issue #2274:
      # sbaerlocher.qemu-guest-agent's deferred per-item `when:` probe
      # re-read every leaf of the loop source's container, and each leaf
      # replayed its own block where real replayed only the operation's
      # first).
      op = current_fact_deprecation_op
      op = "#{op}|write#{write}" if op && write
      if ResultDisplay.deferring_fact_deprecations?
        return if op && hold_deferred_fact_deprecation(origin, op)
        ResultDisplay.emit_top_level_fact_deprecation(origin)
        return
      end
      if op
        return unless ResultDisplay.claim_dedupe(@@tripped_fact_deprecation_ops, op)
      end
      ResultDisplay.emit_top_level_fact_deprecation(origin)
    end

    # The replay half of the deferral branch above: the block prints at the
    # scope's verdict, but only the operation's FIRST read gets it.
    private def self.hold_deferred_fact_deprecation(origin : String, op : String) : Bool
      hold_deferred_deprecation(@@tripped_fact_deprecation_ops, op) { ResultDisplay.emit_top_level_fact_deprecation(origin) }
    end

    private def self.hold_deferred_deprecation(tripped : Set(String), op : String, &emit : -> Nil) : Bool
      replay = -> {
        if ResultDisplay.claim_dedupe(tripped, op)
          emit.call
        end
        nil
      }
      ResultDisplay.hold_deferred_fact_deprecation(replay)
    end

    # The top-level fact reads a conditional expression makes eagerly:
    # ansible compiles the clause as a Jinja expression and jinja2's
    # expression frame resolves every name it loads up front, so a fact
    # named in an arm `and`/`or` short-circuits is read anyway (issue
    # #1225, andyceo.users' `when: users.ssh.fetch_key and ... and
    # ansible_hostname != item` warns on real hosts with both ssh vars
    # false). This engine's hand-rolled operator split never reaches the
    # short-circuited operand, so the reads real trips are emitted here
    # before evaluation; the per-operation record keeps a later real read
    # of the same clause from printing a second block.
    def self.emit_condition_fact_deprecations(condition : String, vars : Hash(String, JSON::Any), resolver : VariableSubstitutor::JinjaVarResolver? = nil) : Nil
      ConditionalEvaluator.referenced_names(condition).each do |name|
        emit_frame_open_read(name, vars, resolver)
      end
      ConditionalEvaluator.hostvars_fact_reads(condition, vars).each do |name|
        emit_fact_deprecation(fact_read_origin(name))
      end
    end

    # Emits the INJECT_FACTS_AS_VARS deprecation for every top-level fact an
    # expression MENTIONS, before the engine evaluates it. jinja2 compiles
    # every name a template loads into a `resolve()` call at the frame's
    # start, so a fact in an arm `and`/`or` short-circuits, or one the
    # expression's result never depends on, is still READ - and real prints
    # its block (issue #1225, the when:-clause half; cchurch.uwsgi's
    # `set_fact` values `uwsgi_install != 'pkg' and (... ansible_os_family
    # ...)` print theirs even though `uwsgi_install` is 'pkg', issue #1516).
    # krikri-jinja resolves names lazily, so those reads are made here
    # instead, in appearance order; the per-operation record collapses them
    # to the single block real prints for the same value, and a read whose
    # Origin cannot be placed stays silent without spending it.
    def self.emit_expression_fact_deprecations(expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any), resolver : VariableSubstitutor::JinjaVarResolver? = nil) : Nil
      return if VariableSubstitutor::JinjaVarResolver.materializing_vars?
      ConditionalEvaluator.referenced_names_in(expr).each do |name|
        emit_frame_open_read(name, vars, resolver)
      end
      ConditionalEvaluator.hostvars_fact_reads_in(expr, vars).each do |name|
        emit_fact_deprecation(fact_read_origin(name))
      end
    end

    # The top-level fact reads a TEMPLATE makes through a `hostvars[...]`
    # entry, emitted before it renders: real prints the block with the
    # template FILE as Origin, and a render that later FAILS still
    # printed it first (live-verified vs 2.21.6 on a lookup('template')
    # whose later `groups[...]` access raised - the jedimt.haproxy
    # divergence). The `template:` action hands its own engine an
    # untagged hostvars and prints nothing for the same file, so this is
    # called from the lookup/param render path only.
    def self.emit_template_hostvars_fact_deprecations(template : KrikriJinja::Nodes::TemplateNode, vars : Hash(String, JSON::Any)) : Nil
      return unless vars.has_key?("hostvars")
      exprs = [] of KrikriJinja::Nodes::ExprNode
      collect_template_exprs(template.body, exprs)
      exprs.each do |expr|
        ConditionalEvaluator.hostvars_fact_reads_in(expr, vars).each do |name|
          emit_fact_deprecation(fact_read_origin(name))
        end
      end
    end

    # A source the parser rejects has no reads to replay.
    private def self.parse_template_for_reads(source : String) : KrikriJinja::Nodes::TemplateNode?
      KrikriJinja::Parser.parse(source, KrikriJinja::LexerOptions.new(trim_blocks: true))
    rescue KrikriJinja::TemplateError
      nil
    end

    # #emit_template_hostvars_fact_deprecations for template SOURCE text,
    # for the lookup paths that must emit BEFORE their strict-undefined
    # probe: a template whose later access fails (the jedimt.haproxy
    # repro's undefined `groups[...]`) still printed the block first in
    # real, while the probe raises before any render runs.
    def self.emit_template_source_hostvars_fact_deprecations(source : String, vars : Hash(String, JSON::Any)) : Nil
      return unless source.includes?("hostvars")
      template = parse_template_for_reads(source) || return
      emit_template_hostvars_fact_deprecations(template, vars)
    end

    # The reads jinja2 makes as a TEMPLATE's root frame opens: its compiler
    # hoists one `resolve()` per name the frame loads to the frame's start
    # (jinja2's CodeGenerator#enter_frame), so a `{{ ansible_fqdn }}` inside
    # a `{% if %}` branch the render never enters is still READ, and its
    # block prints at the reference's own Origin even though the branch's
    # output is discarded. Turgon37.apt's `50unattended-upgrades` content
    # keeps `{{ apt__unattended_upgrades_mail_sender }}` in an
    # `apt__unattended_upgrades_mail is defined` branch that is false on
    # every host, and real still reads the mail_sender default's own
    # `ansible_fqdn` - printing the block at defaults/main.yml's
    # `apt__unattended_upgrades_mail_sender` line (issue #1725,
    # live-verified against 2.21.6).
    #
    # Only the ROOT frame hoists this way: `{% for %}`, `{% macro %}`,
    # `{% block %}`, `{% call %}`/`{% filter %}`/`{% with %}` bodies and an
    # inline `{% set x %}...{% endset %}` body each open a frame of their
    # own, resolved when entered - a fact named only in an unentered loop
    # body stays silent in real (live-verified, same session), so the walk
    # below stops at those bodies while still taking the expressions they
    # evaluate in the enclosing frame (a for's iterable and filter, a
    # with's bindings).
    def self.emit_template_frame_open_reads(template : KrikriJinja::Nodes::TemplateNode, vars : Hash(String, JSON::Any), resolver : VariableSubstitutor::JinjaVarResolver? = nil) : Nil
      return if VariableSubstitutor::JinjaVarResolver.materializing_vars?
      exprs = [] of KrikriJinja::Nodes::ExprNode
      collect_root_frame_exprs(template.body, exprs)
      names = [] of String
      exprs.each { |expr| names.concat(ConditionalEvaluator.referenced_names_in(expr)) }
      # A name loads once per frame however many expressions mention it.
      names.uniq!.each { |name| emit_frame_open_read(name, vars, resolver) }
    end

    # The same root-frame reads for a template SOURCE whose render ABORTED
    # on an undefined name. jinja2 hoists the frame's `resolve()` calls
    # above every output node, so the names it resolved before the raise
    # were read for real - a value whose later span reads a top-level fact
    # still printed that fact's INJECT_FACTS_AS_VARS block even though an
    # earlier span is undefined (issue #2452: buluma.passenger's
    # environment: PATH entry ends in `{{ ansible_env.PATH }}` past an
    # undefined `{{ rbenv_plugins }}`, and real warned for ansible_env
    # ahead of the task's failure). This engine substitutes span by span
    # and raises at the first undefined one, so the reads the whole
    # template would have made are replayed from its own root frame.
    def self.emit_aborted_template_fact_reads(source : String, vars : Hash(String, JSON::Any)) : Nil
      return unless output_or_block_tag_text?(source)
      template = parse_template_for_reads(source) || return
      emit_template_frame_open_reads(template, vars)
    end

    private def self.collect_root_frame_exprs(nodes : Array(KrikriJinja::Nodes::Node), exprs : Array(KrikriJinja::Nodes::ExprNode)) : Nil
      nodes.each do |node|
        case node
        when KrikriJinja::Nodes::TemplateNode, KrikriJinja::Nodes::AutoescapeNode
          collect_root_frame_exprs(node.body, exprs)
        when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
          exprs << node.expr
        when KrikriJinja::Nodes::IfNode
          node.branches.each do |(test, body)|
            exprs << test
            collect_root_frame_exprs(body, exprs)
          end
          node.orelse.try { |orelse| collect_root_frame_exprs(orelse, exprs) }
        when KrikriJinja::Nodes::ForNode
          exprs << node.iter
          node.test.try { |test| exprs << test }
        when KrikriJinja::Nodes::SetNode
          exprs << node.expr
          node.attr_target.try { |target| exprs << target }
          node.filter_args.each { |arg| exprs << arg }
          node.filter_kwargs.each { |kwarg| exprs << kwarg[1] }
        when KrikriJinja::Nodes::WithNode
          node.bindings.each { |binding| exprs << binding[1] }
        when KrikriJinja::Nodes::CallNode
          exprs << node.macro_expr
          node.args.each { |arg| exprs << arg }
          node.kwargs.each { |kwarg| exprs << kwarg[1] }
        when KrikriJinja::Nodes::FilterBlockNode
          exprs << node.filter
        when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
          exprs << node.template
        end
      end
    end

    private def self.collect_template_exprs(nodes : Array(KrikriJinja::Nodes::Node), exprs : Array(KrikriJinja::Nodes::ExprNode)) : Nil
      nodes.each do |node|
        case node
        when KrikriJinja::Nodes::TemplateNode
          collect_template_exprs(node.body, exprs)
        when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
          exprs << node.expr
        when KrikriJinja::Nodes::IfNode
          node.branches.each do |(test, body)|
            exprs << test
            collect_template_exprs(body, exprs)
          end
          node.orelse.try { |orelse| collect_template_exprs(orelse, exprs) }
        when KrikriJinja::Nodes::ForNode
          exprs << node.iter
          node.test.try { |test| exprs << test }
          collect_template_exprs(node.body, exprs)
          node.orelse.try { |orelse| collect_template_exprs(orelse, exprs) }
        when KrikriJinja::Nodes::SetNode
          exprs << node.expr
          node.attr_target.try { |target| exprs << target }
          node.filter_args.each { |arg| exprs << arg }
          node.filter_kwargs.each { |kwarg| exprs << kwarg[1] }
          node.body.try { |body| collect_template_exprs(body, exprs) }
        when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::AutoescapeNode
          collect_template_exprs(node.body, exprs)
        when KrikriJinja::Nodes::MacroNode
          node.params.each { |param| param[1].try { |default| exprs << default } }
          collect_template_exprs(node.body, exprs)
        when KrikriJinja::Nodes::CallNode
          exprs << node.macro_expr
          node.args.each { |arg| exprs << arg }
          node.kwargs.each { |kwarg| exprs << kwarg[1] }
          node.body.try { |body| collect_template_exprs(body, exprs) }
        when KrikriJinja::Nodes::FilterBlockNode
          exprs << node.filter
          collect_template_exprs(node.body, exprs)
        when KrikriJinja::Nodes::WithNode
          node.bindings.each { |binding| exprs << binding[1] }
          collect_template_exprs(node.body, exprs)
        when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
          exprs << node.template
        end
      end
    end

    # One name jinja2's expression frame resolves before any operator runs.
    # A top-level fact's read is the deprecation itself; any OTHER name is
    # a variable whose value real renders as the frame resolves it, and a
    # fact READ INSIDE that value prints its block at that point - even
    # when the arm naming the variable is the one `and`/`or` short-circuits
    # (cchurch.uwsgi's `when: uwsgi_install != 'pkg' and
    # uwsgi_user_group.group | default('')` on 'pkg' reported
    # defaults/main.yml's `uwsgi_user_group` line, issue #1524,
    # live-verified against 2.21.6, where the same clause in an untaken
    # ternary arm does too).
    #
    # Only a STRING value renders here: 2.21 keeps container values lazy,
    # so a dict/list merely mentioned in a short-circuited arm renders no
    # leaf and warns nothing (live-verified, same session). A value's own
    # render FAILURE never fails the task either - real resolves the
    # unused arm's value and discards the error (`when: false and bad ==
    # 'x'` over `bad: "{{ 1 / 0 }}"` skips, same session).
    private def self.emit_frame_open_read(name : String, vars : Hash(String, JSON::Any), resolver : VariableSubstitutor::JinjaVarResolver?) : Nil
      if top_level_fact_name?(name, vars)
        emit_fact_deprecation(fact_read_origin(name), tagged_value_write(vars, name))
        return
      end
      # The magic name whose resolution materializes the whole scope: its
      # read is the `vars`-dict deprecation, not a fact read, and it holds
      # even when the arm naming it is the one an `and`/`or` short-circuits
      # - jinja2's frame opens with one `resolve('vars')` and ansible tags
      # the dict itself, so the tagged read happens before any operator runs
      # (live-verified against 2.21.6: codethinklabs.buildbox_casd's
      # `when: not casd_proxy_certdir and vars[item]` warns although the
      # first operand is always false, issue #2213).
      if name == "vars"
        emit_vars_dict_deprecation(vars_dict_read_origin)
        return
      end
      return unless resolver
      # The scope dictionaries a name read never templates.
      return if name == "hostvars" || name == "play_hosts" || name == "omit"
      raw = vars[name]?
      return unless raw && raw.raw.is_a?(String)
      depth = (@@frame_open_read_depth[Fiber.current]? || 0) + 1
      @@frame_open_read_depth[Fiber.current] = depth
      begin
        resolver.resolve(name)
      ensure
        if depth == 1
          @@frame_open_read_depth.delete(Fiber.current)
        else
          @@frame_open_read_depth[Fiber.current] = depth - 1
        end
      end
    rescue ex : KrikriJinja::TemplateError | VariableSubstitutor::TemplateRecursionError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | Krikri::PythonLookupRunner::LookupError | RenderExpressionError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
      # A recursion error reached while speculatively resolving an UNUSED
      # variable name (an untaken ternary arm or a short-circuited `and`/
      # `or` operand) is discarded at the OUTERMOST such read: real
      # resolves the name to a lazy value and never forces the cycle
      # unless the value is consumed, so `a: "{{ b }}"`/`b: "{{ a }}"` with
      # `{{ a if false else 'safe' }}` renders 'safe'. A LIVE read still
      # resolves the name through the engine and fails the task. Inner
      # speculative reads keep propagating so the re-templating depth
      # guard's abort unwinds once instead of restarting the cycle. The
      # template-lookup depth guard's error is EXCLUDED: its wrapped form
      # carries the same "Recursive loop detected in template" mark, but
      # #re_raise_recursion must convert it to the template-lookup
      # failure class (Origin at the template file, RC-001..RC-005) -
      # swallowing it here would drop that conversion.
      if VariableSubstitutor::Rerender.recursion_error?(ex) &&
         !VariableSubstitutor::Rerender.template_lookup_recursion?(ex)
        return if (@@frame_open_read_depth[Fiber.current]? || 0) == 0
        VariableSubstitutor::Rerender.re_raise_recursion(ex)
        return
      end
      VariableSubstitutor::Rerender.re_raise_recursion(ex)
    end

    @@frame_open_read_depth = {} of Fiber => Int32

    # INJECT_FACTS_AS_VARS readings captured while a task's `vars:` values
    # render eagerly at vars-context build (TaskExecutor#render_task_vars):
    # ansible-core templates those values LAZILY, at whichever render
    # CONSUMES the value, so the deprecation belongs to that consuming
    # operation - `msg: "{{ d1 }}/{{ d2 }}"` prints ONE block at d1's own
    # declaration even when both values read facts, while two params
    # consuming one value each print one per param (live-verified vs
    # 2.21.6; dubzland.nginx's `params` value printed at the first
    # fact-reading leaf only, issue #1022). The eager render therefore
    # only RECORDS each reading against the value's name here, and
    # #flush_pending_var_deprecations replays the readings when the name
    # next resolves - under the consuming operation's identity. Each
    # reading is stored as its own replay closure so the fact and
    # `vars`-dict reads one value makes each re-emit as their own block
    # kind (issue #1028). The buffer itself lives in ResultDisplay
    # (#begin_eager_var_deprecation_capture) so the deprecation funnel can
    # record the blocks that ride no read site - a filter_plugins import's
    # block in particular - in the same raise order.
    def self.capture_var_deprecations(name : String, owner : String? = nil, & : -> T) : T forall T
      # The same laziness covers the import-time blocks a
      # `filter_plugins/*.py` scan raises: real imports those files at the
      # first filter-bearing template COMPILE, so an eager render that is
      # the run's first one must not print them ahead of an earlier
      # render's blocks (issue #2262).
      Krikri::PythonFilterRunner.within_eager_var_render do
        ResultDisplay.begin_eager_var_deprecation_capture(name, owner) { yield }
      end
    end

    # Replays the readings captured while *name*'s value rendered eagerly
    # (see #capture_var_deprecations), now that a render is consuming the
    # value - ResultDisplay#flush_pending_eager_var_deprecations owns the
    # buffer and the nested-capture rule.
    def self.flush_pending_var_deprecations(name : String) : Nil
      ResultDisplay.flush_pending_eager_var_deprecations(name)
    end

    # Emits the internal-`vars`-dict deprecation for a placeable Origin
    # while keeping ansible's one-block-per-templating-operation record.
    # The record is its OWN, not shared with the fact read above: one
    # param reading both a top-level fact and `vars` prints BOTH blocks,
    # one per tag class, in access order (live-verified against 2.21.6,
    # issue #1028), while two `vars` accesses in one operation print the
    # first one's block only. Same capture, deferral and nil-Origin rules
    # as the fact read.
    @@tripped_vars_dict_deprecation_ops = Set(String).new

    def self.emit_vars_dict_deprecation(origin : String?) : Nil
      return unless origin
      return if suppress_eager_scope_deprecations?
      # A `vars`-dict read inside a conditional clause jinja2 cannot compile
      # is one real never makes (issue #2399), the same gate as the fact
      # read above.
      return if current_when_clause_uncompilable?
      # A capture is open (a task `vars:` value rendering eagerly at
      # vars-context build): the reading belongs to whichever render
      # CONSUMES the value - the block Origin's the value's own
      # declaration, printed at the consuming render (live-verified vs
      # 2.21.6) - so it is recorded instead of displayed, like the fact
      # read above (issue #1022's replay machinery).
      if ResultDisplay.capture_eager_var_deprecation(-> { emit_vars_dict_deprecation(origin) })
        return
      end
      if ResultDisplay.deferring_fact_deprecations?
        if op = current_fact_deprecation_op
          return if hold_deferred_vars_dict_deprecation(origin, op)
        end
        ResultDisplay.emit_vars_dict_deprecation(origin)
        return
      end
      if op = current_fact_deprecation_op
        return unless ResultDisplay.claim_dedupe(@@tripped_vars_dict_deprecation_ops, op)
      end
      ResultDisplay.emit_vars_dict_deprecation(origin)
    end

    # The replay half of the deferral branch above, on this deprecation's
    # own operation record (see hold_deferred_fact_deprecation).
    private def self.hold_deferred_vars_dict_deprecation(origin : String, op : String) : Bool
      hold_deferred_deprecation(@@tripped_vars_dict_deprecation_ops, op) { ResultDisplay.emit_vars_dict_deprecation(origin) }
    end

    # Runs *block* with the deprecations a variable VALUE's own render
    # draws silenced on this fiber - the top-level fact alias read and the
    # `vars`-dict read alike. ansible-core templates a variable's value
    # lazily at its USE, so a read inside a value the running template
    # never touches prints nothing - while the template action's scope
    # pre-render re-renders every value up front and would warn for all of
    # them (issue #1091, msterhuj.victoriametrics_single's `go_arch`:
    # `{{ go_arch_map[ansible_architecture] | default(...) }}` is only
    # reached through a default the warm run's skipped install never
    # uses). The reads the template DOES make are re-detected on the
    # parsed template instead (TemplateActionPlugin#re_rendered_var_fact_origin
    # and #re_rendered_var_vars_origin).
    @@suppressed_eager_scope_deprecations = {} of Fiber => Int32

    def self.suppress_eager_scope_deprecations(& : -> T) : T forall T
      bump_depth(@@suppressed_eager_scope_deprecations)
      begin
        yield
      ensure
        drop_depth(@@suppressed_eager_scope_deprecations)
      end
    end

    def self.suppress_eager_scope_deprecations? : Bool
      depth_active?(@@suppressed_eager_scope_deprecations)
    end

    # Per-host registry of UNSAFE variable names - names whose current
    # value was produced by EXECUTION (a `register:`ed module result, a
    # `set_fact:` write, or a gathered fact) rather than read out of a
    # YAML defaults/vars file. ansible-core marks every module
    # result / fact / registered var AnsibleUnsafe and NEVER re-renders
    # their text on any evaluation path; krikri must match, or a hostile
    # target gets controller code execution by returning stdout that
    # looks like a template (`{{ lookup('pipe', ...) }}`).
    # The recursive re-templating decision (#re_template_resolved_value)
    # is content-based - "raw value contains `{{`" - and that alone cannot
    # distinguish a YAML-defined template (Ansible DOES render it
    # recursively) from a resolved result that merely LOOKS like one:
    # ansible-core 2.19 tags facts/module results resolved
    # and never re-scans their text (live-verified 2.19.11 with
    # `set_fact: x: "{{ '{{ inner_undefined_name }}' }}"` then
    # `msg: value=[{{ x }}]` - literal brace text out, rc=0). The content
    # check alone turned such a resolved value into a second template
    # level, looked up the inner never-defined name, and crashed the whole
    # controller with an unhandled "'inner_undefined_name' is undefined"
    # (found via the perf benchmark's Jinja edge-case section).
    # TaskExecutor#build_vars_context publishes
    # the union of @registered_vars/@set_facts/@facts key names (plus the
    # `ansible_facts` dict name and any loop-item aliases derived from an
    # unsafe source) for the host here once per task; every re-render
    # decision consults it - see #unsafe_root? for the single shared
    # predicate. Process-wide and keyed per host because substitution
    # objects are constructed everywhere without ownership of the
    # executor's stores (same cooperative-scheduling reasoning as the
    # Rerender depth guard: nothing between the per-task recompute and the
    # same-task read ever yields the fiber).
    @@resolved_var_names = Hash(String, Set(String)).new

    def self.set_resolved_var_names(host_name : String, names : Enumerable(String)) : Nil
      @@resolved_var_names[host_name] = names.to_set
    end

    # Write-time complement of #set_resolved_var_names: a register:/set_fact:
    # write adds its name to the host's registry IMMEDIATELY, instead of
    # waiting for that host's next vars-context build. Matters for
    # cross-host reads: hostvars[x] hands another host's registered
    # results/set_facts to a host that may be the only one executing from
    # here on, and a value written by a host that never executes again
    # would otherwise reach the re-render funnels unregistered (the hostile
    # `{{ lookup('pipe', ...) }}` stdout executed on the controller instead
    # of passing through verbatim). The next context build still recomputes
    # the full set and makes this redundant from then on.
    def self.add_resolved_var_name(host_name : String, name : String) : Nil
      set = @@resolved_var_names[host_name] ||= Set(String).new
      set.add(name)
    end

    def self.resolved_var_name?(host_name : String?, name : String) : Bool
      return false unless host_name
      @@resolved_var_names[host_name]?.try(&.includes?(name)) || false
    end

    # Whether *expression* reads untrusted data: an execution-resolved
    # (register:/set_fact/fact) name, a variable holding `!unsafe` or
    # module-output text, or a lookup. Every identifier counts, quoted ones
    # included (`vars['x']`, `lookup('vars', 'x')`); filter and function
    # names don't, so common words that are both (`default`, `map`) cannot
    # match a same-named variable.
    def self.reads_untrusted?(vars : Hash(String, JSON::Any), host_name : String?, expression : String) : Bool
      each_variable_name(expression) do |name, called|
        return true if called && {"lookup", "query", "q"}.includes?(name)
        next if called || name == "vars" || name == "hostvars"
        return true if resolved_var_name?(host_name, name)
        return true if vars[name]?.try { |value| any_string_leaf?(value) { |leaf| UnsafeValues.unsafe_text?(leaf) } }
      end
      false
    end

    # ansible-core never re-templates what a template produced, but krikri
    # stores results (a task var, an include's vars:, a chained play var)
    # and renders them again later. So a result computed from untrusted data
    # is recorded as untrusted itself, whatever the expression did to the
    # text (`split`, a slice, `b64decode`, ...). A leaf that is verbatim a
    # trusted variable's own template passed through unrendered, and stays
    # one (#2965).
    @@suppress_result_taint_depth = {} of Fiber => Int32

    def self.with_suppressed_result_taint(& : -> T) : T forall T
      bump_depth(@@suppress_result_taint_depth)
      begin
        yield
      ensure
        drop_depth(@@suppress_result_taint_depth)
      end
    end

    private def self.result_taint_suppressed? : Bool
      depth_active?(@@suppress_result_taint_depth)
    end

    def self.taint_result(vars : Hash(String, JSON::Any), expression : String, result : JSON::Any) : Nil
      return if result_taint_suppressed?
      return unless any_string_leaf?(result) { |leaf| Krikri.templated_text?(leaf) }
      trusted = Set(String).new
      each_variable_name(expression) do |name, called|
        next if called || name == "vars" || name == "hostvars"
        vars[name]?.try { |value| any_string_leaf?(value) { |leaf| trusted << leaf unless UnsafeValues.unsafe_text?(leaf); false } }
      end
      untrusted = reads_untrusted?(vars, host_from_vars(vars), expression)
      raw_container = unrendered_container_variable?(vars, expression)
      any_string_leaf?(result) do |leaf|
        if untrusted && !trusted.includes?(leaf)
          UnsafeValues.mark_unsafe_output(leaf, expression)
        elsif !trusted.includes?(leaf) && !UnsafeValues.unsafe_text?(leaf) &&
              !expression.includes?(leaf) && !raw_container && deferred_leaf_info(leaf).nil?
          # Output that is not the pass-through of an author template or a
          # literal embedded-template term in the expression itself is
          # final data: ansible never re-templates a template's own
          # output, so a brace-bearing result must not be re-scanned.
          # A leaf the container walk deferred is no output at all: it is
          # the author's template, left raw because its name is undefined
          # so far. Recording it made every later read take the raw text
          # for a defined value.
          UnsafeValues.mark_rendered_output(leaf)
        end
        false
      end
    end

    # A bare variable reference whose stored value is a container still
    # holding unrendered template leaves: its stringified result is an
    # intermediate representation the outer re-render pass still has to
    # descend into, not final rendered output (issue #415's nested-leaf
    # finalization chain).
    private def self.unrendered_container_variable?(vars : Hash(String, JSON::Any), expression : String) : Bool
      name = expression.strip
      return false unless name.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      return false unless value = vars[name]?
      return false unless value.as_a? || value.as_h?
      any_string_leaf?(value) { |leaf| Krikri.templated_text?(leaf) }
    end

    private def self.each_variable_name(expression : String, & : String, Bool ->) : Nil
      expression.scan(/[A-Za-z_][A-Za-z0-9_]*/) do |match|
        before = match.begin - 1
        while before >= 0 && expression[before].ascii_whitespace?
          before -= 1
        end
        next if before >= 0 && expression[before] == '|'
        after = match.end
        while after < expression.size && expression[after].ascii_whitespace?
          after += 1
        end
        yield match[0], after < expression.size && expression[after] == '('
      end
    end

    private def self.any_string_leaf?(value : JSON::Any, &block : String -> Bool) : Bool
      case raw = value.raw
      when String then block.call(raw)
      when Array  then raw.any? { |element| any_string_leaf?(element, &block) }
      when Hash   then raw.each_value.any? { |element| any_string_leaf?(element, &block) }
      else             false
      end
    end

    # Names written by set_fact: for the host - real keeps those in its
    # own SET_FACT variable layer, above the injected-facts copy, so the
    # fact cache's own spelling never decides whether reading one warns.
    # What does is the VALUE the write stored (see
    # #set_fact_fact_tagged_value?): a name written from a literal, a
    # concatenation or an `ansible_facts[...]` read stays silent however
    # it is read (live-verified vs 2.21.6: `myfact: hello`,
    # cross_play_hostvars_test's `myfact`, issue #1021's investigation),
    # while one holding a bare fact copy warns again. The gathered-only
    # facts still warn.
    @@set_fact_var_names = Hash(String, Set(String)).new

    def self.add_set_fact_var_name(host_name : String, name : String) : Nil
      set = @@set_fact_var_names[host_name] ||= Set(String).new
      set.add(name)
    end

    def self.set_fact_var_name?(host_name : String?, name : String) : Bool
      return false unless host_name
      @@set_fact_var_names[host_name]?.try(&.includes?(name)) || false
    end

    # The AS-WRITTEN value text of every set_fact: key, per host - kept so
    # a later read can answer whether the write stored a deprecated fact's
    # own tagged value (#set_fact_fact_tagged_value?). The text is the
    # provenance, not the rendered value: copying the value would make
    # every name look like an untagged fresh object.
    #
    # A name keeps its texts as a HISTORY because a write may read the name
    # it writes: `tokens: "{{ tokens + [token] }}"` templates against the
    # value the PREVIOUS write stored, so answering that self-reference has
    # to step one generation back instead of re-reading the text being
    # resolved (issue #2149, wcm_io_devops.aem_dispatcher: once the write
    # became a `{{ }}` span, the earlier list literal that carried the
    # tagged leaf was no longer visible and every later read went silent).
    @@set_fact_value_texts = Hash(String, Hash(String, Array(String))).new

    def self.set_set_fact_value_text(host_name : String, name : String, text : String) : Nil
      texts = (@@set_fact_value_texts[host_name] ||= {} of String => Array(String))
      (texts[name] ||= Array(String).new) << text
    end

    def self.clear_set_fact_value_text(host_name : String, name : String) : Nil
      @@set_fact_value_texts[host_name]?.try(&.delete(name))
    end

    # *generation* counts writes back from the newest: 0 is the text the
    # last write templated.
    def self.set_fact_value_text(host_name : String?, name : String, generation : Int32 = 0) : String?
      return nil unless host_name
      texts = @@set_fact_value_texts[host_name]?.try(&.[name]?)
      return nil unless texts
      index = texts.size - 1 - generation
      index < 0 ? nil : texts[index]
    end

    # The write-history offset every reference inside *owner*'s value text
    # resolves at. Absent means the newest write; a name its own write
    # names reads the generation BEFORE that write, and the step has to
    # ride the lookups below (see @@set_fact_value_texts).
    private def self.set_fact_history_step(history : Hash(String, Int32)?, name : String, owner : String?) : Hash(String, Int32)?
      generation = (history.try(&.[name]?) || 0) + (owner == name ? 1 : 0)
      return history if generation == 0
      stepped = (history || {} of String => Int32).dup
      stepped[name] = generation
      stepped
    end

    # Names whose set_fact value was a `default()`/`d()` FALLBACK to a
    # deprecated top-level fact - `{{ base | default(ansible_<fact>) }}`
    # hands back the tagged fact itself when *base* is undefined, so every
    # later read of the name trips the deprecation again (issue #2107:
    # Comcast.sdkman's `sdkman_user: '{{ sdkman_user | default(ansible_user_id) }}'`
    # warns at each later `become_user:`/`owner:`/`group:` render,
    # live-verified against 2.21.6). Recorded at the WRITE because only
    # the pre-write scope can say whether the fallback was taken - a read
    # sees the name already defined by the set_fact itself.
    @@set_fact_default_fact_tagged_names = Hash(String, Set(String)).new

    def self.set_set_fact_default_fact_tagged(host_name : String?, name : String, tagged : Bool) : Nil
      return unless host_name
      set = @@set_fact_default_fact_tagged_names[host_name] ||= Set(String).new
      tagged ? set.add(name) : set.delete(name)
    end

    def self.set_fact_default_fact_tagged?(host_name : String?, name : String) : Bool
      return false unless host_name
      @@set_fact_default_fact_tagged_names[host_name]?.try(&.includes?(name)) || false
    end

    # Whether a set_fact value's whole-span expression is a jinja
    # `default`/`d` filter whose fallback is a top-level fact's tagged
    # value and whose input name is UNDEFINED in the writing scope, so the
    # fallback is what the write stores. Later identity-preserving filters
    # pass the same object through; a filter or operator that rebuilds the
    # value drops the tag like any other fresh object.
    def self.set_fact_default_fact_tagged_value?(text : String, vars : Hash(String, JSON::Any)) : Bool
      stripped = text.strip
      return false unless single_top_level_span?(stripped)
      chain = VariableSubstitutor::FilterEngine.split_chain(whole_span_expression(stripped))
      return false if chain.size < 2
      base = chain[0]
      return false unless base.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      return false if vars.has_key?(base)
      return false unless chain[1..].all? { |segment| identity_preserving_filter?(segment) }
      fallback = chain[1].match(/\A(?:default|d)\s*\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:,.*)?\)\z/m)
      (name = fallback.try(&.[1]?)) ? top_level_fact_name?(name, vars) : false
    end

    # Names whose STORED VALUE still carries ansible-core's
    # _DEPRECATE_VARS tag, per host. The tag lives on the object a
    # `vars` dict read hands back, so a set_fact that stores that object
    # straight through keeps it: every later template READ of the name
    # trips the same deprecation, Origin'd at the reading template
    # (live-verified against 2.21.6 - a filter/operator result is a NEW
    # object and drops the tag, so `{{ x }} + []` stores an untagged
    # list while a plain `{{ x }}` copy keeps it). Issue #1825:
    # kaos2oak.oracle_java's `default_java_*` copy feeds its own later
    # `{{ java_local_installer_path_env_vars }}` render.
    @@vars_dict_tagged_names = Hash(String, Set(String)).new

    def self.set_vars_dict_tagged_name(host_name : String, name : String, tagged : Bool) : Nil
      set = @@vars_dict_tagged_names[host_name] ||= Set(String).new
      tagged ? set.add(name) : set.delete(name)
    end

    def self.vars_dict_tagged_name?(host_name : String?, name : String) : Bool
      return false unless host_name
      @@vars_dict_tagged_names[host_name]?.try(&.includes?(name)) || false
    end

    # Whether a set_fact value's whole-span expression hands back a
    # _DEPRECATE_VARS-tagged object unchanged: a direct dict read, or a
    # bare read of an already-tagged name, with only the filters that
    # return their input as-is after it.
    def self.vars_dict_tagged_value?(text : String, substitutor : VarSubstitutor) : Bool
      stripped = text.strip
      return false unless single_top_level_span?(stripped)
      chain = VariableSubstitutor::FilterEngine.split_chain(whole_span_expression(stripped))
      return false if chain.empty?
      base = chain[0]
      return false unless chain[1..].all? { |segment| identity_preserving_filter?(segment) }
      return true if base.matches?(/\Avars(?:\.[A-Za-z_][A-Za-z0-9_]*|\[.+\])?\z/m)
      base.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) && vars_dict_tagged_name?(substitutor.host_name, base)
    end

    # Jinja's `default`/`d`/`mandatory` return the value they were given
    # when it is defined, so a tagged object survives them; every other
    # filter builds a fresh value and loses the tag.
    private def self.identity_preserving_filter?(segment : String) : Bool
      segment == "mandatory" || segment.matches?(/\A(?:default|d)\s*\(.*\)\z/m)
    end

    # The read-time half: a template READ of a still-tagged name trips
    # the deprecation again, at the read's own Origin.
    def self.emit_vars_dict_tagged_value_deprecation(name : String, vars : Hash(String, JSON::Any)) : Nil
      return unless vars_dict_tagged_name?(host_from_vars(vars), name)
      emit_vars_dict_deprecation(vars_dict_read_origin)
    end

    # The loop SOURCE this fiber is resolving right now: a top-level fact
    # read while its items render deprecates at the source ELEMENT that
    # named the fact, not at the loop keyword's own value token.
    # Separate from the templated-param stack because the loop-source
    # resolution may nest operations that pop that stack by their own
    # pairing, while this entry must survive the whole resolution.
    record LoopSourceSite, source_file : String?, source_line : Int32, key : String
    @@loop_source_sites = {} of Fiber => Array(LoopSourceSite)

    def self.push_loop_source_site(source_file : String?, source_line : Int32, key : String) : Nil
      push_fiber_stack(@@loop_source_sites, LoopSourceSite.new(source_file, source_line, key))
    end

    def self.pop_loop_source_site : Nil
      pop_fiber_stack(@@loop_source_sites)
    end

    def self.current_loop_source_site : LoopSourceSite?
      fiber_stack_top(@@loop_source_sites)
    end

    # Registers the CONTAINER a loop source written as one bare `{{ name }}`
    # reference hands to the loop, for the duration of its items' render.
    # Real gives the loop those leaves still tagged with their DEFINING
    # positions, so rendering an item reads the fact inside the leaf whose
    # own declaration the warning reports (defaults/main.yml:55:11 for
    # mullholland.gitlab_runner's `gitlab_runner_configs` list, issue
    # #1092) - not the loop keyword's value token, which names only the
    # variable. A DOTTED reference (`{{ docker.users }}`) hands over the
    # subtree it subscripts, whose leaves keep their own tags too, so it is
    # registered with its access path (godleon.docker's `users:` default
    # under `loop: '{{ docker.users }}'`, issue #2419). A FILTER CHAIN over
    # such a reference (`{{ certificate_directive | dict2items }}`) renders
    # the same leaves to build the chain's input, so its base reference is
    # registered the same way (entercloudsuite.ansible_cfssl, issue #2430).
    # Any other source text (a literal list, a lookup, a dynamic subscript)
    # reaches leaves this cannot place, so it keeps the loop-site
    # attribution.
    def self.with_preparing_loop_source_container(
      template : String?, vars : Hash(String, JSON::Any), host_name : String?, & : -> T
    ) : T forall T
      # ordered: the caller renders the container's items leaf by leaf from
      # its first element, so a read belongs to the earliest leaf naming it.
      return with_preparing_container(host_name, loop_source_container_chain(template), vars, ordered: true) { yield } if template
      yield
    end

    # The same registration for the INDEPENDENT sources of a
    # with_nested:/with_together: task: each one is its own templated term
    # list, and a term that is exactly one container reference (bare or
    # dotted) hands its leaves to the cartesian product/zip still tagged,
    # exactly like the single loop_kw.template handled by
    # #with_preparing_loop_source_container above. Real then
    # reports the read at the leaf's declaration where the loop source
    # does not name the fact itself (issue #1223's with_nested over a
    # role default holding `- "{{ ansible_user_id }}"`, live-verified
    # against 2.21.6).
    def self.with_preparing_loop_source_containers(
      templates : Array(String), vars : Hash(String, JSON::Any), host_name : String?, & : -> T
    ) : T forall T
      refs = templates.compact_map do |template|
        loop_source_container_chain(template).try { |chain| container_ref(chain, vars, host_name) }
      end
      return yield if refs.empty?
      refs.each { |ref| push_container(host_name, ref, vars, ordered: true) }
      begin
        yield
      ensure
        refs.size.times { pop_preparing_var }
      end
    end

    # The base-chain part of a loop SOURCE written as one `{{ }}` span, with
    # any filter applications after it dropped - a bare `{{ name }}`, a
    # dotted `{{ name.sub }}`, or either of those filtered
    # (`{{ name | dict2items }}`) - or nil when the source is not such a
    # span (see #with_preparing_loop_source_container).
    def self.loop_source_container_chain(template : String?) : String?
      return nil unless template
      text = template.strip
      return nil unless text.starts_with?("{{") && text.ends_with?("}}")
      unfiltered_loop_source_chain(whole_span_expression(text))
    end

    # The base variable a bare or dotted plain chain (`name`, `name.sub`)
    # names, plus the access path below it, when that resolves to a
    # container - nil when the chain is not a plain reference, names
    # nothing, or names an execution-resolved value real never re-renders.
    def self.container_ref(chain : String, vars : Hash(String, JSON::Any), host_name : String?) : {String, Array(String)}?
      components = chain.split('.')
      return nil unless components.all? { |component| component.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) }
      name = components[0]
      base = vars[name]?
      return nil unless base
      access = components.size > 1 ? components[1..] : [] of String
      container = access.empty? ? base : access_subtree(base, access)
      return nil unless container && (container.as_a? || container.as_h?)
      return nil if resolved_var_name?(host_name, name)
      {name, access}
    end

    # Registers a CONTAINER as the value this fiber is templating, for the
    # duration of its leaves' render, so a top-level fact read inside one of
    # them is attributed to that leaf's own declaration (see
    # #fact_read_origin) - real templates the container itself, and every
    # leaf keeps the position it was declared at. One helper for every site
    # that renders a resolved container OUTSIDE its own variable's
    # preparation: a loop source's container
    # (#with_preparing_loop_source_container) and a filter chain's head
    # (`{{ certificate_directive | dict2items }}`, issue #2430). A value
    # whose expression krikri cannot place is not registered at all, so the
    # read keeps the site attribution rather than mislabel one.
    def self.with_preparing_container(host_name : String?, expression : String?, vars : Hash(String, JSON::Any), ordered : Bool = false, & : -> T) : T forall T
      ref = expression.try { |text| container_ref(text.strip, vars, host_name) }
      return yield unless ref
      push_container(host_name, ref, vars, ordered: ordered)
      begin
        yield
      ensure
        pop_preparing_var
      end
    end

    # Runs *block* with a member-copying loop source's container leaves left
    # for the loop's ITEM render - see #member_copying_loop_source?.
    @@deferred_container_leaves = {} of Fiber => Int32

    def self.with_deferred_container_leaves(template : String?, & : -> T) : T forall T
      return yield unless template && member_copying_loop_source?(template)
      bump_depth(@@deferred_container_leaves)
      begin
        yield
      ensure
        drop_depth(@@deferred_container_leaves)
      end
    end

    # Whether container members may be left unrendered right now (see
    # #with_deferred_container_leaves).
    def self.deferring_container_leaves? : Bool
      depth_active?(@@deferred_container_leaves)
    end

    # Whether a loop source's expression is one `{{ }}` span applying exactly
    # `dict2items` to a container reference - the one filter that COPIES its
    # operand's members into its result untouched. Real's dict2items hands
    # them back still unrendered (the templar finalizes the items it built),
    # so each leaf's fact read happens while the ITEM renders - which is also
    # where that read is recorded as the fact's own value riding the item (see
    # #with_fact_read_probe). Spending those reads on the source render
    # instead dropped every block the loop's item reads then owed
    # (entercloudsuite.ansible_cfssl's `with_items: "{{ command_run |
    # dict2items }}"`, issue #2438). Every other filter CONSUMES what it is
    # given (sorting it, joining it, counting it), so its operand still
    # renders at the source.
    private def self.member_copying_loop_source?(template : String) : Bool
      text = template.strip
      return false unless text.starts_with?("{{") && text.ends_with?("}}")
      expression = whole_span_expression(text)
      chain = unfiltered_loop_source_chain(expression) || return false
      return false if chain.size >= expression.size
      expression[chain.size..].strip.matches?(/\A\|\s*dict2items\z/)
    end

    # Pushes *ref*'s container as the value being templated on this fiber.
    # *ordered* marks a loop source, whose items the caller renders leaf by
    # leaf from the first element, so a read belongs to the earliest leaf
    # naming it (see #fact_read_origin).
    def self.push_container(host_name : String?, ref : {String, Array(String)}, vars : Hash(String, JSON::Any), ordered : Bool) : Nil
      name, access = ref
      push_fiber_stack(@@preparing_vars,
        PreparingVar.new(host_name, name, nil, vars[name], false, ordered, false, access))
    end

    # The `<base chain>` part of a loop source expression, with any filter
    # applications after it dropped, or the expression unchanged when it
    # applies no filter. A filter receives the container's own leaves and
    # renders them (real templates the variable to build the chain's input,
    # `dict2items`' loop over a role default being the common case:
    # entercloudsuite.ansible_cfssl's
    # `with_items: "{{ certificate_directive | dict2items }}"`, issue
    # #2430), so the leaves keep the defining positions their deprecation
    # blocks report. Only a `|` outside quotes and brackets separates the
    # chain from the filters - a literal or a nested expression does not.
    private def self.unfiltered_loop_source_chain(expression : String) : String?
      depth = 0
      quote_state = VariableSubstitutor::QuoteScanState.new
      expression.each_char_with_index do |char, index|
        if quote_state.quoted?
          quote_state.feed(char)
          next
        end
        case char
        when '\'', '"'
          quote_state.enter(char)
        when '(', '[', '{'
          depth += 1
        when ')', ']', '}'
          depth -= 1
        when '|'
          return expression[0, index].strip if depth == 0
        end
      end
      expression
    end

    # `lookup('first_found', <var>)` renders the candidate and `paths:`
    # leaves of that variable ITSELF: a task argument is a strict span, so
    # the container reaches the lookup with every nested `{{ }}` still in
    # place (see JinjaRenderer.prepare_rerender_walk's dict deferral) and
    # the plugin templates each entry as it tries it. Real tags those
    # leaves with the container's own declarations, so a top-level fact
    # named in one warns THERE, never at the task argument that merely
    # holds the lookup - l3d.ntp's
    # `file: "{{ lookup('first_found', ntp__vars) }}"` over
    # `files: ["{{ ansible_os_family }}.yml", 'fallback.yml']` reports the
    # list item's own column (live-verified vs 2.21.6, issue #2162), while
    # krikri printed no block at all because the read rode no placeable
    # site. Same registration the loop-source container gets (see
    # #with_preparing_loop_source_container): the entries render in
    # declaration order, so the FIRST leaf naming the fact owns the
    # operation's block.
    def self.with_lookup_params_container(term : String?, vars : Hash(String, JSON::Any), & : -> T) : T forall T
      name = lookup_params_container_var(term, vars)
      return yield unless name
      push_container(host_from_vars(vars), {name, [] of String}, vars, ordered: true)
      begin
        yield
      ensure
        pop_preparing_var
      end
    end

    # The container variable a first_found params TERM names - a bare
    # `ntp__vars` or one whole `{{ ntp__vars }}` span (see
    # #with_lookup_params_container).
    private def self.lookup_params_container_var(term : String?, vars : Hash(String, JSON::Any)) : String?
      return nil unless term
      text = term.strip
      if text.starts_with?("{{") && text.ends_with?("}}")
        text = whole_span_expression(text)
      end
      return nil unless text.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      value = vars[text]?
      return nil unless value && (value.as_a? || value.as_h?)
      return nil if resolved_var_name?(host_from_vars(vars), text)
      text
    end

    # Snapshot of every host's unsafe-name registry - the serialized form
    # travels inside a `debug:`/`assert:` plugin config (see
    # build_plugin_config) so the DETACHED plugin process an `async:` task
    # spawns (`__async_run`, or the module binary uploaded to a remote
    # target) can rebuild the same registry via
    # #hydrate_unsafe_registry_from_config: the registry is process memory,
    # and a fresh child process starts with it empty, which would leave
    # that process's own re-render gates blind.
    def self.resolved_names_snapshot : Hash(String, Array(String))
      @@resolved_var_names.transform_values(&.to_a)
    end

    # The child-process counterpart of #resolved_names_snapshot: rebuilds
    # the per-host unsafe-name registry from a plugin config's
    # `unsafe_registry` field and records the exact text of every
    # brace-bearing string under those names (the value-level registry,
    # UnsafeValues) - the current host's values from the config's own
    # `vars`, every other host's from its `hostvars` entry. No-op when the
    # field is absent (configs built before this field existed, or plugin
    # invocations that never carried a vars context).
    def self.hydrate_unsafe_registry_from_config(config : JSON::Any) : Nil
      registry = config["unsafe_registry"]?.try(&.as_h?) || return
      hosts = registry["hosts"]?.try(&.as_h?) || return
      vars = config["vars"]?.try(&.as_h?)
      hostvars = vars.try(&.[]?("hostvars")).try(&.as_h?)
      current_host = registry["host"]?.try(&.as_s?)
      hosts.each do |host_name, names_json|
        raw_names = names_json.as_a?
        next unless raw_names
        names = raw_names.compact_map(&.as_s?)
        set_resolved_var_names(host_name, names)
        source = host_name == current_host ? vars : hostvars.try(&.[]?(host_name)).try(&.as_h?)
        next unless source
        names.each do |name|
          if value = source[name]?
            UnsafeValues.mark_value(value)
          end
        end
      end
    end

    # The leading identifier of an expression - `r` for `r.stdout`,
    # `r.stdout | length > 0`, `r['stdout_lines']`, `ansible_local.evil.v`;
    # nil when the expression does not start with a plain identifier
    # (a quoted literal, a `(`-headed parenthesized expression, a
    # dict/list literal, `&...`). The registry is keyed on these roots:
    # an unsafe root makes EVERY value reachable through it unsafe, at
    # any nesting depth, exactly like Ansible's own taint model
    # (AnsibleUnsafe wraps whole structures).
    def self.expression_root(expr : String) : String?
      expr.strip.match(/\A\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1])
    end

    # The host a vars hash belongs to - every executor-built context
    # carries `inventory_hostname`, and the evaluator components
    # (VariableLookup/FilterEngine/ComparisonEvaluator/ConditionalEvaluator,
    # the shared Rerender helpers) are constructed with the vars hash
    # alone, so this is how they reach the per-host registry without
    # threading a host parameter through every constructor.
    def self.host_from_vars(vars : Hash(String, JSON::Any)?) : String?
      vars.try(&.[]?("inventory_hostname")).try(&.as_s?)
    end

    # THE single shared re-render gate: whether the value an expression
    # resolved to must NOT be re-rendered because the expression's root
    # variable is execution-resolved (unsafe). Every evaluation path that
    # re-renders a resolved value's own template text (Rerender.if_
    # templated / Rerender.render_raw, VariableLookup's per-site guards,
    # FilterEngine, ComparisonEvaluator, ConditionalEvaluator,
    # ExpressionEvaluator#retemplated_lookup_value, the debug action
    # plugin's var= renderer) funnels through this predicate - fail-safe
    # by construction: a call site that forgets to pass its expression
    # simply loses the gate, so new sites should always thread it.
    def self.unsafe_root?(vars : Hash(String, JSON::Any)?, source_expr : String?) : Bool
      return false unless vars && source_expr
      root = expression_root(source_expr)
      return false unless root
      resolved_var_name?(host_from_vars(vars), root)
    end

    # Value-context companion to #unsafe_root?: whether a stored value with
    # text *raw* resolved through *source_expr* must be passed through
    # verbatim (an author !unsafe tag, execution data, or final rendered
    # output) - keyed on the binding's own declaration site when known.
    def self.verbatim_value?(vars : Hash(String, JSON::Any)?, source_expr : String?, raw : String) : Bool
      root = source_expr ? expression_root(source_expr) : nil
      return UnsafeValues.verbatim?(raw) unless root && vars
      verbatim_var?(vars, root, raw)
    end

    def self.verbatim_var?(vars : Hash(String, JSON::Any)?, name : String, raw : String) : Bool
      base = name.split(/[\.\[]/, 2)[0]
      site = published_var_site(host_from_vars(vars), base)
      UnsafeValues.unsafe_for?(base, raw, site)
    end

    @vars : Hash(String, JSON::Any)
    @host_name : String
    getter vars, host_name
    # @vars is copied lazily: `@vars_owned`/`@magic_vars_added` track
    # whether it has been duped and had magic vars inserted yet, and
    # `#ensure_owned!` / `#ensure_magic_vars!` trigger only on first
    # mutation/read-of-magic-vars. A `substitute(text)` that returns on the
    # no-placeholder early exit never dup's @vars at all.
    @facts : Hash(String, JSON::Any)
    @vars_owned : Bool
    @magic_vars_added : Bool
    # Both are built on first use rather than in the constructor. A
    # VarSubstitutor is constructed 2-4x per task per host (when:,
    # execute_task_once, apply_changed_failed_when, delegate_to:), but
    # the overwhelmingly common case is a task whose params contain no
    # placeholders at all - `substitute` returns on the `{{`/`{%`/`{#`
    # early exit and reaches neither component. Eagerly constructing them
    # meant ~98% of the cost of that case was the constructor, not the
    # substitution: ExpressionEvaluator alone builds four more objects
    # (ComparisonEvaluator, FilterEngine, ArraySlicer, VariableLookup).
    #
    # Behavior-preserving: both hold a reference to the same @vars hash
    # (they never copy it), so building one later observes exactly the
    # same variables it would have seen at construction time.
    @evaluator : VariableSubstitutor::ExpressionEvaluator?
    @renderer : VariableSubstitutor::JinjaRenderer?

    # Guards the `{%`/`{#` escalation in #substitute against genuine
    # infinite recursion: JinjaRenderer#prepare_var pre-renders
    # any `{{`-containing variable value via a *fresh* VarSubstitutor
    # (see that method's own comment - "no risk of this recursing back
    # into this same render", which held only for a value containing
    # `{{` alone). A value containing BOTH `{{` AND a block tag (`{%`/
    # `{#`) escalates straight to `renderer.render` here, which calls
    # prepare_var again on the *same* @vars, which builds
    # *another* fresh VarSubstitutor for the same still-unrendered
    # value, forever - real bug found benchmarking cloudalchemy.
    # grafana's own `grafana_package: "grafana{% if ... %}-rpi{% endif
    # %}{{ (grafana_version != 'latest') | ternary(...) }}"` (vars/
    # debian.yml - unconditional role vars, not a default), which
    # crashed the whole engine with a stack overflow instead of failing
    # one task. `@vars` is fixed for a renderer's lifetime and rendering
    # never yields the fiber (JinjaRenderer's own shared_env comment),
    # so a single process-wide counter - not a per-instance one, since
    # each recursion level constructs a brand new VarSubstitutor/
    # JinjaRenderer pair - is the correct guard here.
    @@block_tag_escalation_depth = 0
    MAX_BLOCK_TAG_ESCALATION_DEPTH = 50

    # Fast-path constructor for callers that already hold a `Hash(String,
    # JSON::Any)` vars context. It aliases *vars* (`@vars_owned = false`)
    # and copies lazily in `#ensure_owned!` before any mutation such as
    # `#set_variable` or `#ensure_magic_vars!`, so the caller's hash is
    # never modified. The general `initialize` below handles mixed
    # `String | JSON::Any` input.
    def initialize(vars : Hash(String, JSON::Any),
                   host_name : String? = nil,
                   facts : Hash(String, JSON::Any) = {} of String => JSON::Any) : Nil
      @vars = vars
      @host_name = host_name || @vars["inventory_hostname"]?.try(&.as_s?) || "localhost"
      @facts = facts
      @vars_owned = false
      @magic_vars_added = false
    end

    # Lazy: dup @vars before mutating it so a caller's hash is never
    # modified. Subsequent calls are a no-op.
    private def ensure_owned! : Nil
      return if @vars_owned
      @vars = @vars.dup
      @vars_owned = true
    end

    # Structured (typed) evaluation of a whole-single-span expression with
    # the strict-undefined probe applied - the native-typed task-arg /
    # set_fact path's strictness seam. evaluate_structured is LENIENT
    # about undefined values (a consumed missing attribute silently
    # becomes nil/"undefined"), which let `{{ d.missing == 'x' }}`,
    # `{{ 'a' if d.missing else 'b' }}`, `{{ not d.missing }}`,
    # `{{ d.missing is none }}` etc. finalize natively to a bool where
    # ansible-core 2.19 fails the task with the attribute-shaped error
    # (live-verified matrix vs 2.19.11). Same signal-gated probe as
    # #evaluate_stripped_span: the lenient evaluation runs first,
    # unchanged; the strict probe re-evaluates only when a miss signal
    # appeared, and only its verdict can raise.
    def evaluate_structured_strict(expr : String) : JSON::Any?
      evaluate_structured_strict_typed(expr)[1]
    end

    def evaluate_structured_strict_typed(expr : String) : Tuple(KrikriJinja::AnyValue?, JSON::Any?)
      with_re_rendered_value(expr) do
        evaluate_structured_strict_typed_body(expr)
      end
    end

    private def evaluate_structured_strict_typed_body(expr : String) : Tuple(KrikriJinja::AnyValue?, JSON::Any?)
      mark = LookupReplay.mark
      signal_before = KrikriJinja.miss_count
      self.class.enter_deferred_leaf_scope(expr)
      typed = nil.as(KrikriJinja::AnyValue?)
      value = nil.as(JSON::Any?)
      self.class.with_strict_span do
        begin
          if pair = VariableSubstitutor::ExpressionEvaluator.new(@vars).evaluate_structured_typed(expr)
            typed = pair[0]
            value = pair[1]
          end
        rescue e : VariableSubstitutor::FilterEngine::ExtractMissError
          value = extract_miss_tolerant_value(expr) || raise e
        rescue e : KrikriJinja::TemplateError
          failure = if mark && (replay = LookupReplay.current)
                      f = nil.as(Krikri::StrictUndefinedFailure?)
                      replay.replay_from(mark) do
                        f = Krikri.consumed_miss_failure(expr, @vars, signal_before, share_lookups: true, decode: false)
                      end
                      f
                    else
                      Krikri.consumed_miss_failure(expr, @vars, signal_before, decode: false)
                    end
          if failure && !failure.attribute_miss?
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          raise e
        end
      end
      touched = LookupReplay.advanced_since?(mark)
      # A whole-expression result that IS a false else-less inline
      # conditional is not storable in ansible, unlike the marker an
      # unresolved name yields - only the engine's own value can tell the
      # two apart (issue #2916, live-verified vs ansible-core 2.21.6).
      if (value.nil? || value.raw.nil?) && !Krikri.probe_has_side_effecting_call?(expr, @vars)
        no_else = if touched
                    v = false
                    LookupReplay.replaying_from(mark) do
                      v = NoElseUndefined.marker?(VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_undefined!(expr))
                    end
                    v
                  else
                    NoElseUndefined.marker?(VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_undefined!(expr))
                  end
        raise undefined_storage_refusal if no_else
      end
      failure = if mark && (replay = LookupReplay.current)
                  f = nil.as(Krikri::StrictUndefinedFailure?)
                  replay.replay_from(mark) do
                    f = Krikri.consumed_miss_failure(expr, @vars, signal_before, share_lookups: true, decode: false)
                  end
                  f
                else
                  Krikri.consumed_miss_failure(expr, @vars, signal_before, decode: false)
                end
      if failure
        raise UndefinedVariableError.new(failure.message, failure.blamed_name)
      end
      # A strict whole-expression evaluation that read a DEFERRED container
      # leaf carries the leaf's raw template text into its result, which is
      # ansible-core's render-on-access (issue #422: `{{ n.a ~ 'x' }}` on
      # `n: {a: "{{ nosuch }}"}` fails with 'nosuch' is undefined, while
      # `{{ n.ok }}` next to it succeeds).
      if (leak = self.class.deferred_leaf_leak_info(value.try(&.to_s) || "", expr))
        raise UndefinedVariableError.new(leak[0], leak[1])
      end
      {typed, value}
    ensure
      self.class.exit_deferred_leaf_scope
    end

    private def evaluator : VariableSubstitutor::ExpressionEvaluator
      @evaluator ||= begin
        ensure_magic_vars!
        VariableSubstitutor::ExpressionEvaluator.new(@vars)
      end
    end

    private def renderer : VariableSubstitutor::JinjaRenderer
      @renderer ||= begin
        ensure_magic_vars!
        VariableSubstitutor::JinjaRenderer.new(@vars)
      end
    end

    # Magic variables, using the same precedence TaskExecutor#
    # build_vars_context applies, so a bare `when:` and a `{{ }}`
    # expression can never disagree about what they mean.
    #
    # Only `inventory_hostname` is unconditional - it *is* the inventory
    # name and nothing else defines it. The other one is a fallback:
    #
    # - `ansible_host` is the connection address. An inventory line like
    #   `web1 ansible_host=192.0.2.55` must win; overwriting it with the
    #   inventory name was wrong (verified against ansible-core 2.19.4:
    #   it reports 192.0.2.55) and, in vars_context, would also redirect
    #   PluginManager#get_connection_host to the wrong machine.
    # - `ansible_hostname` is NOT set here at all - it is a fact,
    #   undefined until real fact-gathering populates it (below), exactly
    #   like Ansible; fabricating it from the inventory name made
    #   `ansible_hostname | default(...)` guards silently wrong.
    #
    # Lazy: only fires when first needed (evaluator/renderer build).
    # #ensure_owned! runs first, so this can safely mutate @vars
    # without aliasing back to the caller.
    private def ensure_magic_vars! : Nil
      return if @magic_vars_added
      # Copy-on-write fast path: every write below would be a verified
      # no-op (inventory_hostname already reads exactly @host_name,
      # ansible_host already present, every fact key already present with
      # the identical value), so the lazy `ensure_owned!` dup never has
      # to fire at all. This is the shape every task-executor call site
      # produces - `build_vars_context` puts these same three magic keys
      # into vars_context itself, with the same values - and it is the
      # hot path the controller-profile microbench measured: the
      # full-`@vars.dup` this skips costs ~3.0us on a ~350-key vars hash,
      # and the old always-dup-then-write behavior paid it for every
      # substitutor instance that ever reached an evaluator/renderer.
      # @vars stays ALIASED to the caller's hash here (never written by
      # this class - any later real write still goes through the
      # `ensure_owned!` call sites below, which dup first), so values
      # the caller mutates after construction (set_fact, register, loop
      # item binding) are seen live by this instance's reads, exactly
      # like the fresh-construction-after-mutation discipline every
      # caller already follows. A vars hash that does NOT already carry
      # the magic entries (parse-time play vars, raw lookups) fails the
      # checks and takes the original dup-and-write path unchanged.
      if @vars.has_key?("inventory_hostname") &&
         @vars.has_key?("ansible_host") &&
         (@facts.empty? || @facts.all? { |key, value| @vars["ansible_#{key}"]? == value })
        @magic_vars_added = true
        return
      end
      ensure_owned!
      @vars["inventory_hostname"] ||= JSON::Any.new(@host_name)
      # ansible_host is inventory-derived (defaults to the inventory name);
      # ansible_hostname is a fact, undefined until real fact-gathering
      # populates it (the @facts loop below adds ansible_* keys) - a
      # fabricated fallback made `ansible_hostname | default(...)` guards
      # silently wrong before facts were gathered.
      @vars["ansible_host"] ||= JSON::Any.new(@host_name)

      @facts.each do |key, value|
        @vars["ansible_#{key}"] = value
      end
      @magic_vars_added = true
    end

    # Raised when a template renders a vault blob none of the supplied
    # secrets could open. Vault.maybe_decrypt_json leaves such a value
    # encrypted rather than failing the parse, so the failure lands here,
    # at the point of USE - matching Ansible, which runs a playbook
    # carrying a prod-only vault var quite happily on a dev box until
    # something actually references it.
    class UndecryptableVaultError < Exception
    end

    # The failure for a value that still carries a vault token after
    # rendering. Shared so the executor's per-leaf container assembly
    # (uri's json body) reports the exact same wording as the ordinary
    # render check below.
    def self.raise_undecryptable_vault! : NoReturn
      detail = if Vault.vault_ids.empty? && Vault.password.nil?
                 "Attempting to decrypt but no vault secrets found."
               else
                 "Decryption failed (no vault secrets were found that could decrypt)."
               end
      raise UndecryptableVaultError.new("Attempt to use undecryptable variable: #{detail}")
    end

    # Whether *text* is exactly ONE `{{ }}` span spanning its whole
    # length, ignoring `{{`/`}}` sequences that sit INSIDE a quoted
    # string literal within the expression. The naive whole-text
    # `scan("{{").size == 1` count treats the double-templated idiom
    # (`{{ query('flattened', '{{ pkg_list }}') }}` - rhaamo.snmpd,
    # round 5460199) as mixed multi-span text, which costs the param
    # its native typing (the output:true repr form instead of the JSON
    # container the plugin wire expects) even though the whole value is
    # one interpolation whose nested braces are merely string-literal
    # TEXT, exactly what ansible-core's own parser sees.
    def self.single_top_level_span?(text : String) : Bool
      return false unless text.starts_with?("{{") && text.ends_with?("}}")
      openers = 0
      quote = nil
      i = 0
      while i < text.size
        char = text[i]
        if quote
          if char == '\\' && i + 1 < text.size
            i += 2
            next
          end
          quote = nil if char == quote
          i += 1
          next
        end
        if char == '\'' || char == '"'
          quote = char
        elsif char == '{' && i + 1 < text.size && text[i + 1] == '{'
          openers += 1
          i += 2
          next
        end
        i += 1
      end
      openers == 1
    end

    # Fiber-scoped failing-span record: the inner text of the `{{ }}` span
    # whose expansion raised, kept for the display layer that builds
    # ansible's four-stanza finalization chain for a container param
    # (issue #803). Recorded in #expand_mustache_spans's rescue so the
    # OUTERMOST substitution wins as the exception unwinds (a nested
    # variable re-render's span belongs to the var's defining file, not
    # the task), and cleared on every substitute() entry so a later
    # unrelated failure never inherits a stale span. The exception
    # classes that carry ansible's template origin also get the span
    # directly (TemplatedOriginSpan); this record is the fallback for
    # engine exceptions (KrikriJinja::TemplateError) this repo does not
    # own.
    @@failing_span = {} of Fiber => String

    def self.reset_failing_span : Nil
      @@failing_span.delete(Fiber.current)
    end

    def self.record_failing_span(span : String) : Nil
      @@failing_span[Fiber.current] = span
    end

    def self.failing_span : String?
      @@failing_span[Fiber.current]?
    end

    # `output:` marks the FINAL, user-facing rendering of a value - a
    # module argument, a debug message, anything whose text a human or a
    # target host actually sees. Only there is a container rendered in
    # Python's `repr` form (`['a', 'b']`, matching Ansible);
    # every INTERNAL caller leaves it false and keeps the JSON-compact
    # form, because this engine renders sub-expressions to text and
    # `JSON.parse`es them back all over the place (loop sources,
    # with_fileglob, nested-template re-rendering, the `omit` sentinel
    # sweep) and Python-repr text is not valid JSON. See
    # JinjaRenderer#evaluate_value!'s comment for the same trap found
    # from the other side.
    def substitute(text : String, strict : Bool = false, output : Bool = false, native : Bool = false) : String
      LookupReplay.scope do |_|
        substitute_unscoped(text, strict, output, native)
      end
    end

    private def substitute_unscoped(text : String, strict : Bool = false, output : Bool = false, native : Bool = false) : String
      self.class.reset_failing_span
      # Whole-span structured evaluations are memoized for the duration of
      # ONE top-level substitute() operation (per fiber - substitution never
      # yields, see the re-templating guard's own reasoning).
      # ansible-core templates a variable lazily ONCE per templating
      # operation and reuses the result for every reference within it
      # (live-verified vs 2.19.11: `x: "{{ lookup('pipe', ...) }}"` referenced
      # twice in one msg ran the pipe lookup once); without the memo, the
      # same var value was re-rendered by the strict-definedness probe, the
      # span evaluation and the re-template gate - three runs of a
      # side-effecting lookup where Ansible ran one, with the LAST
      # run's output stored. Nested substitute calls (a re-rendered value
      # re-entering substitute) share the outer operation's memo instead of
      # starting a new one.
      self.class.enter_span_memo_scope
      self.class.enter_prepare_var_memo_scope
      # The operation's own value provenance, for a filter that deprecates
      # its INPUT (see #emit_non_string_filter_deprecation); nested
      # substitute calls share the outer operation's entries.
      self.class.enter_prepared_value_scope
      begin
        TimingProfile.measure("controller.templating", "controller") do
          substitute_measured(text, strict, output, native)
        end
      ensure
        self.class.exit_prepare_var_memo_scope
        self.class.exit_span_memo_scope
        self.class.exit_prepared_value_scope
      end
    end

    private def substitute_measured(text : String, strict : Bool = false, output : Bool = false, native : Bool = false) : String
      rendered = substitute_impl(text, strict, output, native)
      if rendered.includes?("$ANSIBLE_VAULT")
        # Ansible distinguishes the two cases in its message:
        # nothing supplied at all, versus supplied secrets none of which
        # fit. Verified against ansible-core 2.19.4.
        self.class.raise_undecryptable_vault!
      end
      # A templated param whose render serialized a container carrying
      # the deprecated `skipped_reason` leaf (the repr of `{{ r }}` in
      # mixed text, `{{ r | to_json }}`) is a read that reveals the tag in
      # real - see ResultDisplay.emit_skipped_reason_deprecation.
      if Krikri::ResultDisplay.deprecated_skipped_reason_rendered?(rendered)
        Krikri::ResultDisplay.emit_skipped_reason_deprecation(self.class.current_deprecation_origin("skipped_reason"))
      end
      rendered
    end

    # native (set_fact native_containers) helper: a BARE variable/dotted
    # reference whose value is a JSON scalar (int/float/bool) keeps its
    # native JSON text instead of the evaluator's stringification -
    # Ansible's `{{ int_var }}` inside a native container preserves
    # the int, and buluma.ara_api's own reconciled configuration then
    # wrote `DATABASE_CONN_MAX_AGE: 0` / `DEBUG: false` where this engine
    # wrote strings `"0"` / `"False"` (Django then crashed on
    # `float + str`, round 190). Anything else (filters, literals,
    # strings, containers - containers already arrive as JSON text)
    # falls back to the ordinary evaluator.
    private def native_scalar(expr : String) : String?
      return nil unless expr.matches?(VariableSubstitutor::ExpressionEvaluator::REGEX_PLAIN_REFERENCE)
      value = begin
        VariableSubstitutor::VariableLookup.new(@vars).resolve(expr)
      rescue e : KrikriJinja::TemplateError | UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
        VariableSubstitutor::Rerender.re_raise_recursion(e)
        nil
      end
      return nil unless value
      case value.raw
      when Int64, Float64, Bool
        value.to_s
      end
    end

    # The leading variable of *span* whose own stored value is unrendered
    # template text - so resolving the span re-renders THAT value, the one
    # real ansible-core is templating at that moment - or nil for anything
    # else: not a leading name, a plain value, a resolved/unsafe value real
    # never re-renders (see #re_template_resolved_value), or a magic name.
    # A container counts too: the span's walk re-renders its nested template
    # leaves on the way to the access (issue #1030's `zed['SOA']['data']
    # ['serial']`), and the leaf that actually renders registers itself (see
    # VarSubstitutor.with_preparing_leaf).
    private def re_rendered_span_root(span : String) : String?
      root = span.lstrip[/\A[A-Za-z_][A-Za-z0-9_]*/]?
      return nil unless root
      return nil if NON_VAR_ROOT_NAMES.includes?(root)
      raw = @vars[root]?.try(&.raw)
      return nil unless raw.is_a?(String) || raw.is_a?(Array(JSON::Any)) || raw.is_a?(Hash(String, JSON::Any))
      if raw.is_a?(String)
        return nil unless Krikri.templated_text?(raw)
        return nil if VarSubstitutor.verbatim_var?(@vars, root, raw)
      end
      return nil if VarSubstitutor.resolved_var_name?(@host_name, root)
      root
    end

    # Runs *block* with the value *span* re-renders registered as the one
    # being templated on this fiber, so a top-level fact read inside it is
    # attributed to that value's own Origin (see #fact_read_origin).
    private def with_re_rendered_value(span : String, & : -> T) : T forall T
      root = re_rendered_span_root(span)
      return yield unless root
      self.class.push_preparing_var(@host_name, root, @vars[root].raw.as?(String), @vars[root])
      begin
        yield
      ensure
        self.class.pop_preparing_var
      end
    end

    private def evaluate_stripped_span(stripped : String, strict : Bool, output : Bool, native : Bool, evaluator,
                                       whole_template : Bool = false) : String
      # Which part of a container this span reaches, so a member it never
      # reads prints no deprecation of its own (issue #2144).
      VariableSubstitutor::ExpressionReadPaths.with_scope(stripped, @vars) do
        with_re_rendered_value(stripped) do
          evaluate_stripped_span_body(stripped, strict, output, native, evaluator, whole_template)
        end
      end
    end

    private def evaluate_stripped_span_body(stripped : String, strict : Bool, output : Bool, native : Bool, evaluator,
                                            whole_template : Bool = false) : String
      mark = LookupReplay.mark
      stripped = self.class.compile_span(" #{stripped} ", reject: strict).strip
      raise_if_strict_undefined(stripped) if strict
      if native && (nv = native_scalar(stripped))
        nv
      elsif strict
        self.class.enter_deferred_leaf_scope(stripped)
        begin
          # Strict span (module-arg finalization, `when:`, set_fact, loop
          # sources, ...): the lenient evaluation below is UNCHANGED - its
          # output, its fallbacks, all of it. What is new is the strict-
          # undefined PROBE afterwards, run only when the evaluation
          # actually produced an undefined value somewhere (the miss-signal
          # delta), so clean spans pay nothing. See
          # Krikri.strict_undefined_probe_message for why the probe itself -
          # not the lenient pipeline - decides whether a missing-attribute
          # read was consumed (and therefore raises, like ansible-core
          # 2.19) or tolerated.
          signal_before = KrikriJinja.miss_count
          rendered = ""
          begin
            if LookupReplay.advanced_since?(mark) && (replay = LookupReplay.current) && mark
              replay.replay_from(mark) do
                rendered = evaluate_stripped_span_eval(stripped, output, evaluator, signal_before)
              end
            else
              rendered = evaluate_stripped_span_eval(stripped, output, evaluator, signal_before)
            end
          rescue ex : KrikriJinja::TemplateError
            failure = if (replay = LookupReplay.current) && mark
                        f = nil.as(Krikri::StrictUndefinedFailure?)
                        replay.replay_from(mark) do
                          f = Krikri.consumed_miss_failure(stripped, @vars, signal_before, share_lookups: true, decode: false)
                        end
                        f
                      else
                        Krikri.consumed_miss_failure(stripped, @vars, signal_before, decode: false)
                      end
            if failure && !failure.attribute_miss?
              raise UndefinedVariableError.new(failure.message, failure.blamed_name)
            end
            raise ex
          end
          failure = if (replay = LookupReplay.current) && mark
                      f = nil.as(Krikri::StrictUndefinedFailure?)
                      replay.replay_from(mark) do
                        f = Krikri.consumed_miss_failure(stripped, @vars, signal_before, share_lookups: true, decode: false)
                      end
                      f
                    else
                      Krikri.consumed_miss_failure(stripped, @vars, signal_before, decode: false)
                    end
          if failure
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          # A strict whole-template span that resolves to a false else-less
          # inline conditional is the one shape ansible refuses to store
          # even though it renders as "": its raw base Undefined is not a
          # storable variable type, unlike the marker an unresolved name
          # yields (issue #2916, live-verified vs ansible-core 2.21.6).
          if whole_template && !Krikri.probe_has_side_effecting_call?(stripped, @vars)
            raise_no_else_storage_refusal(stripped, rendered)
          end
          if rendered == "undefined" &&
             stripped.gsub(/'[^']*'|"[^"]*"/, " ").matches?(/\.(index|count|extend|insert|pop|remove|reverse|sort)\s*\(/)
            # A Python list-method call the lenient evaluator swallowed into
            # the undefined sentinel (the method's own TemplateError - "'z'
            # is not in list", "pop from empty list" - never moves the
            # undefined miss-signal, so the probe above passes it by). Real
            # 2.19.11 fails these: the when:-side registers "Task failed:
            # Error rendering expression: 'z' is not in list", the task-NAME
            # marker shows the bare message (both probed 2026-10-10,
            # bilalcaliksan.zookeeper's follow-up). Re-evaluate through the
            # raising path and surface its message.
            begin
              VariableSubstitutor::JinjaRenderer.evaluate_structured(stripped, @vars, strict: true)
            rescue e : KrikriJinja::TemplateError
              # raw_message: e.message carries the engine's "line N: " prefix,
              # which real's marker/wording does not carry for this class.
              raise RenderExpressionError.new(e.raw_message)
            rescue e : UndefinedVariableError | Krikri::FilterPluginError | Krikri::TestPluginError
              raise e
            rescue e : Krikri::LookupPluginError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::TemplateSyntaxError | VariableSubstitutor::JinjaDelegationDepthError
              raise RenderExpressionError.new(e.message || "expression failed")
            end
          end
          if (leak = self.class.deferred_leaf_leak_info(rendered, stripped))
            # The span read a deferred container leaf: its raw template text
            # came through into the output, so ansible-core renders it
            # strictly at that read and fails with the innermost missing
            # name (`{{ n.a ~ 'x' }}`, `{{ n.a | default('x') }}` on
            # `n: {a: "{{ nosuch }}"}` - live-verified vs 2.19.11, issue
            # #422). A span that never reads the leaf produces no raw text
            # and keeps succeeding.
            raise UndefinedVariableError.new(leak[0], leak[1])
          end
          rendered
        ensure
          self.class.exit_deferred_leaf_scope
        end
      else
        output ? evaluator.evaluate_output(stripped) : evaluator.evaluate(stripped)
      end
    end

    private def evaluate_stripped_span_eval(stripped : String, output : Bool, evaluator, signal_before : Int32) : String
      self.class.with_strict_span do
        begin
          output ? evaluator.evaluate_output(stripped) : evaluator.evaluate(stripped)
        rescue e : UndefinedVariableError
          # A chain source whose own stored value is itself unrendered
          # Jinja is rendered (strictly, under this active span) BEFORE
          # the chain's first filter ever sees it - so the inner render's
          # failure arrives here even for a span real ansible-core 2.19
          # never fails: the templar renders a variable's value lazily AT
          # ITS USE SITE (issue #495, live-verified vs 2.19: play var
          # `user: "{{ app.value.django.user }}"` with `app` set nowhere
          # renders `{{ user.gid|default('dflt') }}` to "dflt" and drops
          # a `{{ user.gid|default(omit) }}` arg, while
          # `{{ user.group.split(',')[0] }}` still fails with the
          # innermost "'app' is undefined"). The failing root is defined
          # - only its value bottoms out at a missing name - so the
          # span-level probes above pass it by. When the span's own
          # consumer is undefined-tolerant the same way those probes
          # already honor (`default(...)` first, an `is defined` test),
          # the engine's strict evaluation referees: the failing root
          # reaches it as a chainable StrictUndefined, so the tolerant
          # consumer answers and anything that CONSUMES the value still
          # raises - with the innermost missing name, matching the
          # non-tolerant raise this rescue re-throws.
          if (fallback = tolerant_failing_base_render(stripped, e))
            fallback
          else
            raise e
          end
        rescue e : VariableSubstitutor::FilterEngine::ExtractMissError
          # Same referee for the extract getitem miss (issue #2340):
          # ansible carries the marker through the chain, so a span
          # whose consumer tolerates undefined answers instead of
          # failing.
          extract_miss_tolerant_render(stripped, e)
        rescue e : VariableSubstitutor::FilterEngine::FilterFailureError
          # A filter whose own body raised over a value the LENIENT
          # pipeline had already fabricated from a missing attribute
          # ("No first item, sequence was empty." over the empty list
          # `select` built out of one) reports a failure real ansible
          # never reaches: its undefined MARKER stops the chain at the
          # miss, so the MISS owns the message (issue #2354,
          # azavea.terraform's `checksums.content.split('\n') |
          # select('search', ...) | list | first`). Same verdict the probe
          # reaches below for a chain that does NOT raise - the signal
          # gate keeps a genuine empty-sequence failure (no miss anywhere
          # in the span) worded exactly as before.
          if (failure = Krikri.consumed_miss_failure(stripped, @vars, signal_before, decode: false))
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          raise e
        end
      end
    end

    # A whole-template strict span rendering the empty text (or the
    # hand-rolled "undefined" sentinel) is usually a legitimate empty
    # result, so the expression is re-checked only for the one value that
    # renders that way and still cannot be stored: a false else-less
    # inline conditional. Ask the engine for the result's own undefined
    # value, which is what tells it apart from an unresolved name - real
    # refuses only the former (issue #2916).
    private def raise_no_else_storage_refusal(expr : String, rendered : String) : Nil
      # A stored value's own re-render is not a storage read: real templates
      # it to the raw Undefined and only the CONSUMER's template decides
      # whether that value is stringified (`pre{{ v }}post` renders
      # "prepost") or refused (a whole `{{ v }}` span). A valueless
      # nested render is the caller's business (issue #2916).
      return if self.class.stored_value_render?
      return unless rendered.empty? || rendered == "undefined"
      undefined = VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_undefined!(expr)
      return unless NoElseUndefined.marker?(undefined)
      raise undefined_storage_refusal
    end

    # The storage refusal ansible raises for a raw base Undefined, carrying
    # the empty repr the chain display keys on to print real's innermost
    # `Type 'Undefined' ...` record with `Origin: <unknown>` and no object
    # line (see Executor#finalization_error_block_text, issue #2916).
    private def undefined_storage_refusal : UndefinedVariableError
      error = UndefinedVariableError.new("Error rendering template: Type 'Undefined' is unsupported for variable storage.")
      error.storage_refusal_repr = ""
      error
    end

    # The tolerant referee for the failing-chain-source rescue in
    # #evaluate_stripped_span (issue #495). Answers nil whenever the
    # caught raise is NOT the failing-root shape or the span is not
    # undefined-tolerant - the caller re-throws the original error and
    # nothing changes - and otherwise the span's engine-strict rendering.
    private def tolerant_failing_base_render(stripped : String, error : UndefinedVariableError) : String?
      return nil unless failing_tolerant_root?(stripped, error)
      value = VariableSubstitutor::JinjaRenderer.evaluate_structured(stripped, @vars, strict: true)
      return nil unless value
      VariableSubstitutor::VariableLookup.new(@vars).format_value(value)
    rescue e : KrikriJinja::TemplateError
      # The engine evaluation consumed the undefined somewhere the
      # tolerance does not cover (e.g. a `~` concat on the failed chain
      # past the tolerant filter) - the same consumption real fails with.
      # Recover ansible's innermost-missing-name wording the way
      # Krikri.strict_undefined_probe_message does for the engine's own
      # wording, then fail the span with it.
      raise error unless e.kind == KrikriJinja::ErrorKind::Undefined
      if failure = Krikri.chain_failure_failure(e.raw_message, @vars)
        raise UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
      end
      raise UndefinedVariableError.new(e.raw_message, Krikri.undefined_message_blamed_name(e.raw_message))
    end

    # The undefined-tolerant referee for an extract getitem miss (issue
    # #2340). Ansible's extract is a bare `container[item]`, so Jinja's
    # Environment.getitem swallows the LookupError and answers the
    # undefined MARKER, carrying the getitem wording as its hint: a span
    # whose consumer tolerates undefined runs (certmonitor's
    # `map('extract', hostvars, 'expiring_certs') | select('defined') |
    # flatten | list` is `[]`), and one that consumes it fails with that
    # same wording (#1966's `| join(',')`). FilterEngine raises at the
    # miss because its JSON pipeline cannot carry the marker, so the
    # strict engine - which models undefined natively - answers for the
    # tolerant spans, and a strict failure puts the original raise back
    # with its exact wording.
    private def extract_miss_tolerant_value(stripped : String) : JSON::Any?
      return nil unless Krikri.undefined_tolerant_chain?(stripped)
      # A second evaluation must not run a side-effecting lookup twice.
      return nil if Krikri.probe_has_side_effecting_call?(stripped, @vars)
      VariableSubstitutor::JinjaRenderer.evaluate_structured(stripped, @vars, strict: true)
    rescue KrikriJinja::TemplateError
      nil
    end

    private def extract_miss_tolerant_render(stripped : String, error : Exception) : String
      value = extract_miss_tolerant_value(stripped)
      raise error unless value
      VariableSubstitutor::VariableLookup.new(@vars).format_value(value)
    end

    # Whether *stripped*'s raise of *message* is the issue-#495 shape:
    # the span only TOLERATES an undefined value (a `default(...)`-first
    # filter or an `is defined` test) and its chain source is a defined
    # variable whose own stored value is unrendered Jinja bottoming out
    # at a name set nowhere - so real ansible-core 2.19's lazy render
    # lets the span's consumer decide instead of failing at the base.
    private def failing_tolerant_root?(stripped : String, error : UndefinedVariableError) : Bool
      name = error.blamed_name ||
             error.message.to_s.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/).try(&.[1]?)
      return false unless name
      # The innermost missing name a strict render reports is always one
      # set nowhere in this scope; a message naming a present variable is
      # a different failure class this guard must not swallow.
      return false if @vars.has_key?(name)
      return false unless undefined_tolerant_consumer?(stripped)
      source = VariableSubstitutor::FilterEngine.split_chain(stripped)[0].strip
      root = source[/\A[A-Za-z_][A-Za-z0-9_]*/]?
      return false unless root && !NON_VAR_ROOT_NAMES.includes?(root)
      raw = @vars[root]?
      return false unless raw && (text = raw.raw).is_a?(String) &&
                          (Krikri.templated_text?(text))
      # An !unsafe-tagged value is verbatim content, definitionally
      # defined; so is an execution-resolved one (registered result /
      # set_fact / fact) - neither can be the failing template this
      # guard exists for.
      return false if VarSubstitutor.verbatim_var?(@vars, root, text)
      !VarSubstitutor.resolved_var_name?(@host_name, root)
    end

    # Whether *stripped* only TOLERATES an undefined value the way
    # ansible-core 2.19's own strict templating does: a tolerant first
    # filter (`| default(...)`/`| d(...)`/`| type_debug`, the same set
    # undefined_tolerant_first_filter? honors at the span probes) or a
    # trailing `is defined`/`is undefined` test on the chain - the test
    # answers a boolean instead of consuming the value.
    private def undefined_tolerant_consumer?(stripped : String) : Bool
      return true if Krikri.undefined_tolerant_first_filter?(stripped)
      stripped.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.(?:[A-Za-z_][A-Za-z0-9_]*|\d+)|\[(?:-?\d+|'[^']*'|"[^"]*")\])*\s+is\s+(?:not\s+)?(?:defined|undefined)\z/)
    end

    private def render_block_tag_text(text : String, strict : Bool, renderer, capture_chunks : Bool = false) : String
      return text if @@block_tag_escalation_depth >= MAX_BLOCK_TAG_ESCALATION_DEPTH
      # strict: pre-render scan for undefined bare references inside
      # `{% %}` block conditions. The engine's lenient default
      # `Undefined` makes `undefined == "jre"` quietly return
      # false in `{% if openjdk_app == "jre" %}`, so the block
      # renders to the false branch instead of raising - which is
      # the round-194 andrewrothstein.openjdk divergence (the
      # stat task's `path: "{{ openjdk_install_subdir }}"` arg
      # finalization succeeds on crystal where Ansible
      # raises "Finalization of task args for 'ansible.builtin.
      # stat' failed: 'openjdk_app' is undefined"). The scan
      # itself is narrow (bare-identifier-class references only,
      # with Jinja keywords/filter names/loop-vars/string-literal
      # contents all carved out) and runs BEFORE the Jinja engine is
      # invoked, so the renderer never sees the bad input. See
      # scan_strict_block_tags_for_undefined's own comment for
      # why this isn't solved by passing a strict undefined class
      # to the Jinja engine instead.
      # A compile-time template syntax error (an unclosed `{% if %}`) wins
      # over any undefined name inside it - real Jinja compiles before it
      # evaluates, so `{% if x %}` with no endif reports the missing endif,
      # not "'x' is undefined" (issue #3578).
      if strict
        if detail = renderer.template_parse_error_detail(text)
          raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(detail))
        end
      end
      if strict && (stray = Krikri::TemplateDoTagScanner.do_tag_error(text))
        raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(stray))
      end
      # The bare-identifier scan above deliberately skips missing-attribute/
      # missing-key references (`groups['mdm']`, `groups.mdm`), so a block-tag
      # arg like `{% if inventory_hostname in groups['mdm'][::2] %}` still
      # rendered leniently to the false branch where ansible-core 2.19 fails
      # the arg finalization ("Error while resolving value for 'im': object
      # of type 'dict' has no attribute 'mdm'", live-verified). The strict
      # template probe re-renders the whole text once with Ansible's
      # strict-undefined environment and reports exactly that message; it
      # never fires for lenient guards (`is defined`, `| default`) because
      # those consume no undefined value, and is skipped entirely when the
      # text calls a lookup, probe and render share the call results, so the
      # lookup still runs once (issue #3577). Probe-only run cost: this
      # method is only ever reached for `{%`/`{#`-bearing text.
      memo = self.class.span_memo
      memo_key = if memo && !capture_chunks && !text.includes?(".update(") && text.matches?(LOOKUP_CALL)
                   "block:#{strict}:#{self.class.span_memo_key(@vars, text)}"
                 end
      if memo_key && (cached = memo.try(&.[memo_key]?))
        if cached_text = cached.json.as_s?
          return cached_text
        end
      end
      result = LookupReplay.scope do |replay|
        mark = replay.mark
        if strict
          shared = text.matches?(LOOKUP_CALL) ? renderer : nil
          failure, clean = VariableSubstitutor::JinjaRenderer.strict_render_undefined_probe(text, @vars, shared)
          if failure
            raise UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
          end
          # The strict probe is exact runtime semantics; the static scan only
          # adds its error wording for shapes the probe declined (an unknown
          # filter name, an engine gap). When the probe rendered cleanly, a
          # name in an operand Jinja short-circuited (a chained comparison, a
          # ternary) must not be flagged.
          # The probe cleanly rendering only excuses a static name in an
          # operand Jinja short-circuited (chained comparison, inline
          # conditional); other clean renders keep the scan's checks for
          # engine-global shadows (`{% if q is defined %}` where q resolves
          # to a global rather than a variable).
          probe_excuses_scan = clean && block_tag_conditions(text).any? do |cond|
            cond.includes?(" if ") || cond.includes?(" else ") ||
              cond.matches?(/(?:<=|>=|==|!=|<|>).*?(?:<=|>=|==|!=|<|>)/)
          end
          scan_strict_block_tags_for_undefined(text) unless probe_excuses_scan
          if replay.advanced_since?(mark)
            output = ""
            replay.replay_from(mark) do
              output = render_probed_block_tag_text(text, strict, renderer, capture_chunks)
            end
            output
          else
            render_probed_block_tag_text(text, strict, renderer, capture_chunks)
          end
        else
          render_probed_block_tag_text(text, strict, renderer, capture_chunks)
        end
      end
      if memo && memo_key
        memo[memo_key] = VariableSubstitutor::SpanEvaluation.new(JSON::Any.new(result), nil)
      end
      result
    end

    # The condition text of each `{% if %}`/`{% elif %}` tag, for deciding
    # whether the strict probe's clean render came from a short-circuited
    # operand (an inline conditional or a chained comparison).
    private def block_tag_conditions(text : String) : Array(String)
      conditions = [] of String
      text.scan(/\{%-?\s*(?:if|elif)\s+(.*?)-?%\}/m) { |match| conditions << match[1] }
      conditions
    end

    LOOKUP_CALL = /\b(?:lookup|query|q)\s*\(/

    private def render_probed_block_tag_text(text : String, strict : Bool, renderer, capture_chunks : Bool) : String
      @@block_tag_escalation_depth += 1
      rendered = begin
        if capture_chunks && strict
          # A FINAL value that also needs its output nodes' native type (a
          # task argument's block tag, issue #2815): keep #render_strict!'s
          # real-ansible failure wording while recording the chunks.
          renderer.render_strict_capturing_chunks!(text)
        elsif capture_chunks
          renderer.render_capturing_chunks!(text)
        elsif strict
          # Strict templating renders a FINAL value (a task argument), so a
          # block-tag render failure fails it like real instead of handing the
          # still-templated text on - see JinjaRenderer#render_strict!.
          renderer.render_strict!(text)
        else
          renderer.render(text)
        end
      rescue e : KrikriJinja::TemplateError
        # A template COMPILE failure inside a block-tag value is Jinja's
        # TemplateSyntaxError (ansible-core words it "Syntax error in
        # template: ...", OT-002); translate the engine parser's wording
        # for the strict task-argument path so the arg-finalization chain
        # carries it instead of a raw "Action failed: line 1: ...".
        if strict && e.kind.syntax?
          raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(e.raw_message))
        end
        raise e
      ensure
        @@block_tag_escalation_depth -= 1
      end
      UnsafeValues.mark_rendered_output(rendered) if rendered != text
      rendered
    end

    # The native-typed wire value for a block-tag template's rendered output,
    # or nil to keep the plain rendered text. ansible-core 2.19+ types a
    # block-tag value by its RUNTIME output chunks, not by the rendered
    # text's shape (issue #1686, live-verified vs 2.21.5): exactly one
    # non-stringified `{{ }}` output chunk, with no literal text node sharing
    # the render, keeps that chunk's NATIVE type - a `{% set l = ['a','b']
    # %}{{ l }}` set_fact IS the list, `{% if true %}{{ 5 }}{% endif %}` the
    # int 5, `{# c #}{{ 5 }}` the int 5 (a comment is no chunk), a
    # single-iteration `{% for %}` the item's own type - while every
    # multi-chunk render ("56" from two spans) and every render with a
    # literal text or string chunk stays a plain str, however numeric- or
    # list-looking the text reads ("5" from `{% if true %}5{% endif %}` is
    # the str "5" on real; so is `{{ [] }} + {% if x %}[]{% endif %}`, one
    # literal-text node joining the output nodes into the str "[] +  [] " -
    # issue #2300's sorrowless.tls task). The wire form is the same
    # NATIVE_TYPED_PREFIX + JSON the whole-span path rides (the set_fact
    # plugin's prefix decode keeps the type instead of re-coercing by shape).
    # An empty render (zero chunks - issue #1006's None flow, handled by the
    # caller's NONE_SENTINEL rule) and the lenient give-back-the-original-text
    # fallback (no chunk verdict exists for a render that never ran) stay
    # unmarked.
    private def native_typed_block_tag_value(text : String, rendered_block : String, renderer) : String?
      return nil if rendered_block == text
      chunks = renderer.captured_chunks
      if chunks.size == 1 && renderer.sole_output_chunk? && (typed = native_block_chunk_value(chunks.first))
        return Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(typed)
      end
      return nil if chunks.empty? && rendered_block.empty? && (!renderer.output_node_rendered? || renderer.nil_output_node_rendered?)
      Krikri::NATIVE_TYPED_PREFIX + rendered_block.to_json
    end

    # The JSON value a single output chunk contributes natively, or nil when
    # the chunk is stringified (a str/Markup - including a lenient
    # Undefined's text - finalizes a plain str on real, never its rendered
    # text re-typed). Tuples count: ansible's finalize turns them into
    # lists, and to_json_any maps them to JSON arrays.
    private def native_block_chunk_value(value : KrikriJinja::AnyValue) : JSON::Any?
      case value.raw
      when Int64, Float64, Bool, Nil, Array, Hash, KrikriJinja::TupleValue
        KrikriJinja.to_json_any(value)
      end
    end

    private def strip_span_if_needed(inner : String) : String
      inner.empty? || (!inner[0].whitespace? && !inner[-1].whitespace?) ? inner : inner.strip
    end

    private def substitute_impl(text : String, strict : Bool = false, output : Bool = false, native : Bool = false) : String
      # A task param whose ENTIRE value is block-tag Jinja with no `{{
      # }}` interpolation anywhere at all (`{% if x %}a{% else %}b{%
      # endif %}`, no braces-braces span) - real, valid Ansible/Jinja2
      # syntax (prometheus.prometheus._common's own `_common_dependencies`
      # default, a role var computed entirely from `{% if %}`/`{% else
      # %}`/`{% endif %}` block tags) - previously short-circuited here
      # before ever reaching the "{%"/"{#" branch below, since this guard
      # only ever checked for "{{". The whole param stayed completely
      # unrendered, its literal block-tag text passed straight to a
      # shell command as a package name.
      return text unless Krikri.templated_text?(text)

      # ansible-core tags an `!unsafe` scalar AnsibleUnsafeText when it
      # constructs the YAML, and templating returns such a value verbatim:
      # the tag is the author's "never template this" promise, wherever
      # the scalar is written - a vars file or directly on a task
      # argument. The registry already holds every `!unsafe` scalar of a
      # parsed source (UnsafeValues.mark_yaml_text pre-scans the raw
      # YAML), but no substitution seam consulted it for the text being
      # substituted itself, only for variable values, so
      # `msg: !unsafe "{{ x }}"` was rendered like ordinary template text
      # (issue #2908).
      return text if UnsafeValues.verbatim?(text)

      # Re-templating a variable's own unrendered value re-enters
      # substitute for that value's text - a mutually-templated var pair
      # (`a: "{{ b }}"` / `b: "{{ a }}"`) recursed through here forever
      # and blew the C stack, crashing the whole process. The shared
      # depth guard (same counter Rerender.if_templated and
      # VariableLookup#rerender_if_templated use) turns that into a
      # clean task failure, matching ansible-core's own "Recursive
      # loop detected in template". The enter sits INSIDE the guarded
      # region so its matching exit always runs - the early return above
      # and a cap raise from enter itself both leave the counter
      # untouched, while a real raise pairs with this ensure (enter
      # increments before its cap check).
      begin
        VariableSubstitutor::Rerender.enter_retemplating
        if strict
          # The strict flag must cover the WHOLE substitution, not just each
          # span's own evaluation: the span-level recursive re-render of a
          # resolved variable value (re_template_resolved_value ->
          # Rerender.if_templated -> render_raw_vars) runs AFTER
          # evaluate_stripped_span returns, and a `vars:`/defaults value of
          # `{{ d.missing == 'x' }}` re-rendered there under a strict
          # module-arg finalization must fail the task like ansible-core
          # 2.19's lazy render at the same site (live-verified matrix).
          self.class.with_strict_span { render_replaying_frame_reads(text, strict, output, native) }
        else
          render_replaying_frame_reads(text, strict, output, native)
        end
      ensure
        VariableSubstitutor::Rerender.exit_retemplating
      end
    end

    # ansible-core 2.19's marker defers each output node's error to the
    # template's finalization, so EVERY `{{ }}` expression of a template is
    # evaluated - a template whose later span reads a top-level fact still
    # printed that fact's INJECT_FACTS_AS_VARS block even though an earlier
    # span failed the task (live-verified against 2.21.6, issue #2526: a
    # role vars value's `{{ ansible_date_time... }}` printed its block while
    # the preceding `{{ nc_status.versionstring }}` raised). This engine
    # substitutes span by span and stops at the first failure, so the reads
    # the whole template would have made are replayed from its own root
    # frame - here, in the ONE render entry point every caller funnels
    # through, which is what keeps the block from vanishing on whichever
    # path happens to raise (a task param's own substitute, the
    # strict-undefined probe re-rendering a variable's stored value, the
    # brace re-pass).
    private def render_replaying_frame_reads(text : String, strict : Bool, output : Bool, native : Bool) : String
      substitute_impl_guarded(text, strict, output, native)
    rescue e
      # Deliberate catch-all re-raise: every failure still replays the
      # reads the aborted template would have made, then surfaces unchanged.
      self.class.emit_aborted_template_fact_reads(text, @vars)
      raise e
    end

    private def substitute_impl_guarded(text : String, strict : Bool = false, output : Bool = false, native : Bool = false) : String
      if text.includes?("{%") || text.includes?("{#")
        self.class.enter_deferred_leaf_scope(text) if strict
        rendered_block = begin
          rendered = render_block_tag_text(text, strict, renderer, capture_chunks: native)
          if strict && (leak = self.class.deferred_leaf_leak_info(rendered, text))
            raise UndefinedVariableError.new(leak[0], leak[1])
          end
          rendered
        ensure
          self.class.exit_deferred_leaf_scope if strict
        end
        UnsafeValues.mark_unsafe(rendered_block) if self.class.reads_untrusted?(@vars, @host_name, text)
        UnsafeValues.mark_derived(rendered_block)
        # ansible-core 2.19+ types a block-tag value by its RUNTIME output
        # chunks (issue #1686) - see #native_typed_block_tag_value. The
        # native_containers callers (set_fact) and a task argument carrying
        # block tags pass native: true (issue #2815); the finalization that
        # asks for it decides how the marker reaches the plugin.
        return native ? (native_typed_block_tag_value(text, rendered_block, renderer) || rendered_block) : rendered_block
      end

      # The hand-rolled ExpressionEvaluator#evaluate strips what it needs
      # internally (split_ternary, split_ternary_no_else and
      # looks_like_condition? all call `.strip` before use), so passing the
      # un-stripped inner is safe: Ansible evaluates `{{ var }}` and
      # `{{var}}` identically. The `-` trim-marker handling in
      # `#expand_mustache_spans` already removed leading/trailing markers.
      #
      # Ansible re-templates a rendered result that still contains "{{" -
      # this happens whenever a variable's own value is itself a template
      # string, e.g. dev-sec os_hardening's include_tasks loop items whose
      # fields are defaults like `mode: "{{ os_mnt_dev_dir_mode }}"`:
      # `{{ mount.mode }}` renders to that literal string on the first
      # pass, and needs a second pass to become the real "0755".
      #
      # That second pass is PER-SPAN, decided at each span's own expansion,
      # never a second whole-text scan of the finished output. Ansible
      # re-scans only when a variable lookup resolves to a string that is
      # itself a template; re-expanding only that span keeps recursion
      # bounded by the shared Rerender depth guard and lets a `{%`/`{#`
      # value reach the full Jinja engine renderer, while resolved/unsafe values
      # and literal-origin brace text stay verbatim.
      sole_span = self.class.single_top_level_span?(text)
      result = expand_mustache_spans(text) do |inner|
        stripped = strip_span_if_needed(inner)
        rendered = evaluate_stripped_span(stripped, strict, output, native, evaluator, sole_span)
        # Four reasons to stop at ONE rendering level and never re-scan
        # the span's output as another template level:
        # - re_template_resolved_value is nil: the span did not resolve
        #   to a value that is itself template text (literal-origin
        #   leftovers stay verbatim, exactly like Jinja2).
        # - the OUTPUT's exact text is registered unsafe (!unsafe-tagged
        #   or execution-result text) - hostile content relayed through
        #   any number of author templates must never be executed.
        # - the span's RESOLVED VALUE references an execution-resolved
        #   root anywhere in its own template text (`v: "{{ r.stdout }}"
        #   `, `v: "{{ r.stdout }}-suffix"`, a list of such entries):
        #   rendering that value pulls hostile data in, so whatever
        #   braces survive in the output are hostile, not author,
        #   template text. Ansible's taint follows the data; this
        #   scan is its static approximation at the one site where the
        #   second-level render would otherwise execute it.
        # - the span reads a hostvars entry key that is execution-resolved
        #   for the OWNING host (its registry, not this host's, decides -
        #   HostvarsContext.origin_unsafe?): registered results/set_facts
        #   are execution data and pass through verbatim.
        origin = VariableSubstitutor::HostvarsContext.origin_host_and_key(@vars, stripped)
        begin
          re_value = re_template_resolved_value(stripped)
        rescue e : UndefinedVariableError
          # The re-pass resolves the span's SOURCE chain strictly (the
          # whole strict substitution holds its span active here), and a
          # source whose own stored value bottoms out at a missing name
          # raises there even though the span itself is undefined-tolerant
          # (issue #495: `user.gid | default('dflt')` off
          # `user: "{{ app.value.django.user }}"`). Real never fails that
          # resolution - the re-pass only exists for spans that passed raw
          # template text THROUGH, which a tolerant span's rendered
          # default never is - so a failing-root raise off a tolerant span
          # means the re-pass simply does not apply; anything else keeps
          # the raise.
          raise e unless failing_tolerant_root?(stripped, e)
          nil
        end
        re_templates = !re_value.nil?
        unsafe_derived =
          if re_templates
            UnsafeValues.contains_unsafe?(rendered) ||
              resolved_span_references_unsafe?(stripped) ||
              !!(origin && VarSubstitutor.resolved_var_name?(origin[0], origin[1]))
          else
            # non-re-rendering spans still PULL host data in (`{{ r.stdout
            # | trim }}`, a nested call or ternary over a resolved root);
            # their output is a derived string ansible-core would tag
            # AnsibleUnsafe.
            (Krikri.templated_text?(rendered)) &&
              (self.class.reads_untrusted?(@vars, @host_name, stripped) || UnsafeValues.contains_unsafe?(rendered))
          end
        if unsafe_derived
          UnsafeValues.mark_unsafe_output(rendered, stripped)
        end
        if re_templates && !unsafe_derived
          # A span rooted at `hostvars[<other host>]` re-renders its own
          # output with THAT host's scope - Ansible's HostVarsVars
          # templar, not the reading host's. The per-host substitutor's
          # own re-passes re-enter here for nested hostvars references
          # inside the other host's values, each level rendering in its
          # own host's scope (bounded by the shared Rerender depth guard).
          if host = origin.try(&.[0])
            VariableSubstitutor::HostvarsContext.substitutor_for(host, @vars).substitute(rendered, strict, output, native)
          elsif re_value && rendered == VariableSubstitutor::VariableLookup.new(@vars).format_value(re_value)
            # The span's evaluation PASSED THE RAW VALUE THROUGH (rendered
            # output still equals the variable's own stored template text,
            # formatted) - a path with no recursive re-templating of its
            # own, so this re-pass IS the recursion (the Oefenweb.apt list
            # case). When the span's evaluation already rendered - its
            # output differs from the raw value - that path (the
            # engine-first bare-reference conversion, prepare_var's
            # rerender_nested_templates) recursed to full depth by
            # construction, and a second pass would re-scan FINISHED
            # output: Ansible renders `{{ esc }}` where esc's own
            # value is `{{ '{{' }} x {{ '}}' }}` to the literal text
            # "{{ x }}" and never re-scans it, while a blind re-pass
            # templated the brace text a second time ("{{ literal }}" ->
            # "literal") or died on it.
            if strict && (re_value.raw.is_a?(Hash) || re_value.raw.is_a?(Array)) &&
               (VarSubstitutor.conditional_eval_active? || VarSubstitutor.deferred_walk_active?)
              # Inside a task condition - or the #unresolvable_template?
              # verdict probe, which asks the same per-access question -
              # the brace text left inside a CONTAINER is a leaf the scope
              # preparation deliberately DEFERRED, not a new template
              # level: ansible-core renders a
              # lazy container's values per-access, so a `when:` that reads
              # one key never forces its sibling's undefined reference
              # (live-verified vs 2.19.11, issue #422 -
              # `when: BOOTSTRAP.install_tools` evaluates true next to an
              # untouched `ssh.port: "{{ ansible_port }}"`, while
              # `when: BOOTSTRAP.ssh.port|int > 0` and
              # `when: BOOTSTRAP | to_json | length > 0` both fail with
              # 'ansible_port' is undefined). Re-scanning the formatted dict
              # here is what raised on that untouched leaf; the two shapes
              # that DO consume the leaf keep failing at their own access
              # points (this method's per-leaf strict render of the String
              # the access returned, and JinjaRenderer's
              # #force_whole_structure_leaves! for a whole-structure
              # serializer), so leaving the deferred text untouched costs
              # nothing.
              rendered
            else
              substitute_impl(rendered, strict, output, native)
            end
          elsif strict && re_value && (re_value.raw.is_a?(Hash) || re_value.raw.is_a?(Array)) &&
                (Krikri.templated_text?(rendered)) &&
                !re_value.to_s.includes?("lookup(") && !re_value.to_s.includes?("query(")
            # A full-structure consumer (to_json/to_nice_yaml/..., and any
            # other filter whose serialized output still carries brace
            # text) can only have gotten that leftover `{{`/`{%` out of a
            # nested leaf the strict-span scope preparation DEFERRED
            # (issue #422: ansible-core renders such leaves per-access, so
            # a chain that never reads one succeeds - but serializing the
            # container reads every one, and Ansible's materialization
            # renders each strictly, failing with the innermost missing
            # name: live-verified vs 2.19.11, `{{ BOOTSTRAP.ssh }}` fails
            # where the key access passes). Force the head's whole
            # structure strictly now - leaves that render simply
            # reproduce what the chain already rendered (the result is
            # discarded, only a failure matters), and a leaf that bottoms
            # out at an unset name fails the task exactly like the
            # pre-deferral eager scope conversion did. Lenient (strict:
            # false) spans keep the raw-text behavior -
            # their accepted limitation is pre-existing and untouched
            # here - and side-effecting lookups stay unforced (the probe
            # convention this file follows throughout).
            VariableSubstitutor::JinjaRenderer.rerender_nested_templates(re_value, self)
            rendered
          else
            rendered
          end
        else
          rendered
        end
      end
      UnsafeValues.mark_derived(result)
      result
    end

    # Parses the condition expression out of a `{% %}` block-tag body.
    # if/elif is a condition, for has a loop var before `in`, set has a
    # set-target before `=`. else/endif/etc. have nothing to scan - nil.
    private def parse_block_tag_condition(stripped : String) : {String?, String}?
      if stripped.starts_with?("for ")
        tail = stripped.sub(/^for\s+/, "")
        in_idx = tail.index(" in ")
        if in_idx
          {tail[0...in_idx].strip, tail[(in_idx + 4)..].strip}
        else
          {nil, tail}
        end
      elsif stripped.starts_with?("set ")
        eq_idx = stripped.index('=')
        if eq_idx
          {stripped[4...eq_idx].strip, stripped[(eq_idx + 1)..].strip}
        else
          {nil, stripped}
        end
      elsif stripped.starts_with?("if ") || stripped.starts_with?("elif ")
        {nil, stripped.sub(/^(if|elif)\s+/, "")}
      end
    end

    private def scan_block_tag_refs(cond_no_strings : String, loop_var : String?, active_guarantee : Set(String) = Set(String).new, active_loop_vars : Set(String) = Set(String).new, branch_skipped : Bool = false, set_targets : Set(String) = Set(String).new, cond_original : String? = nil) : Nil
      # Jinja never renders a branch an enclosing loop's statically decided
      # iterable rules out (an empty iterable's body, or a non-empty one's
      # `{% else %}`), so a reference that only that branch would evaluate
      # is never undefined in real ansible-playbook - do not raise for it
      # (issue #1205).
      return if branch_skipped
      short_circuited = short_circuited_ref_spans(cond_no_strings, cond_original)
      cond_no_strings.scan(SCAN_STRICT_BLOCK_TAG_REF) do |mat|
        ident = mat[0]
        root = block_tag_ref_root(ident)
        next if short_circuited.any? { |(from, stop)| mat.begin(0) >= from && mat.begin(0) < stop }
        next if @vars.has_key?(root)
        next if loop_var == ident || loop_var == root
        # Lexically nested inside a still-open `{% if X is defined %}`
        # (or `elif`) whose OWN condition already proved `root` defined
        # - see block_tag_defined_guards and scan_strict_block_tags_
        # for_undefined's own BlockTagFrame nesting stack. Found live
        # via buluma.postfix's `_postfix_relay_domains: "{% if
        # postfix_relay_domains is defined %} {% if
        # postfix_relay_domains is string %} ...` - the SECOND `{% if
        # %}`'s own condition references postfix_relay_domains again,
        # in a wholly separate `{% %}` tag from the first, and a flat
        # per-tag scan (the previous shape of this method) had no way
        # to know that tag's condition is only ever reached once the
        # outer is-defined guard already passed - it raised "is
        # undefined" where Ansible short-circuits the entire
        # true-branch away and never evaluates it at all.
        next if active_guarantee.includes?(root)
        # Bound by an ENCLOSING `{% for %}` still on the stack: Jinja
        # scopes the loop variable to that loop's whole body, so a
        # nested `{% set y = ext.name %}` / `{% if 'priority' in ext %}`
        # legitimately sees it even though it only ever exists as a
        # Jinja engine for-loop binding, never as a real substitutor variable
        # (round 813222, pluggero.burpsuite).
        next if active_loop_vars.includes?(root)
        # Bound by a {% set %} earlier in the SAME template text: Jinja
        # keeps the assignment visible to every later tag (issue #1685).
        next if set_targets.includes?(root)
        # The shared tolerance chain from the `{{ }}`-span scanner
        # (keywords, builtin filters, filter/function calls, kwarg
        # names, `| default(...)`, and - the ruzickap.proxy_settings
        # fix - `is defined`-family tests, which must never raise for
        # a genuinely undefined plain variable: its blockinfile
        # `block: "{% if proxy_settings_http_proxy is defined %}..."`
        # with the var commented out of the role's own defaults
        # failed here with "'proxy_settings_http_proxy' is undefined"
        # where Ansible takes the false branch and skips).
        next if scan_inner_ref_skippable?(cond_no_strings, ident, mat.begin(0), mat.end)
        raise UndefinedVariableError.new("'#{root}' is undefined", root)
      end
    end

    SHORT_CIRCUIT_UNREADABLE = /\s(?:if|else)\s|[)\]}](?:and|or)\b|\b(?:and|or|not)[(\[{]/

    # Char spans of *cond* (string literals already stripped) that Jinja's
    # `and`/`or` short-circuiting never evaluates: once an operand's static
    # outcome decides the whole conjunction/disjunction, every later
    # operand at that level is unreachable, so an undefined name there
    # cannot fail the tag (live-verified vs 2.21.6: `{% if falsy and
    # missing %}`, `{% if defined_var or missing %}` and `{% if missing is
    # defined and alsomissing %}` all render).
    #
    # Only outcomes this scan can prove without evaluating are used: a
    # defined-test guard on an absent/present root, a bare defined
    # variable's own truthiness, and `not` around either. Anything else
    # leaves its level fully scannable, exactly as before. So does a shape
    # the operand split below cannot read: an inline `x if y else z`, which
    # binds looser than `or`, and an operator with no space beside it.
    private def short_circuited_ref_spans(cond : String, original : String? = nil) : Array({Int32, Int32})
      spans = [] of {Int32, Int32}
      return spans if cond.matches?(SHORT_CIRCUIT_UNREADABLE)
      # One space per whitespace character keeps every offset valid.
      # *original* is the same condition with string literals intact, at
      # the same offsets (#strip_string_literals blanks in place), so a
      # literal decider reads its truthiness there.
      orig = original && original.size == cond.size ? original.gsub(/\s/, ' ') : cond.gsub(/\s/, ' ')
      short_circuit_level(cond.gsub(/\s/, ' '), 0, cond.size, spans, orig)
      spans
    end

    private def short_circuit_level(text : String, from : Int32, stop : Int32, spans : Array({Int32, Int32}), original : String? = nil) : Nil
      original ||= text
      # Trim bounds come from the ORIGINAL: a leading string literal
      # blanks to spaces in *text*, and trimming those would eat the
      # separator after it (`'' and missing` read as just `and missing`).
      orig_seg = original[from...stop]
      trimmed_from = from + (orig_seg.size - orig_seg.lstrip.size)
      trimmed_stop = stop - (orig_seg.size - orig_seg.rstrip.size)
      return if trimmed_from >= trimmed_stop && !orig_seg.strip.empty?
      if fully_parenthesized_span?(text, trimmed_from, trimmed_stop)
        short_circuit_level(text, trimmed_from + 1, trimmed_stop - 1, spans, original)
        return
      end
      or_parts = split_top_level(text, trimmed_from, trimmed_stop, " or ")
      if or_parts.size > 1
        or_parts.each { |(seg_from, seg_stop)| short_circuit_level(text, seg_from, seg_stop, spans, original) }
        decided = false
        or_parts.each do |(seg_from, seg_stop)|
          if decided
            spans << {seg_from, seg_stop}
            next
          end
          decided = true if static_logical_outcome(text, seg_from, seg_stop, original) == true
        end
        return
      end
      and_parts = split_top_level(text, trimmed_from, trimmed_stop, " and ")
      if and_parts.size > 1
        and_parts.each { |(seg_from, seg_stop)| short_circuit_level(text, seg_from, seg_stop, spans, original) }
        decided = false
        and_parts.each do |(seg_from, seg_stop)|
          if decided
            spans << {seg_from, seg_stop}
            next
          end
          decided = true if static_logical_outcome(text, seg_from, seg_stop, original) == false
        end
        return
      end
      recurse_parenthesized_groups(text, trimmed_from, trimmed_stop, spans, original)
    end

    # True when text[from...stop].strip is ONE parenthesized group: it
    # starts with '(' and that group's matching ')' is the last char.
    # `(a) == (b)` starts and ends with parens but is not one group.
    private def fully_parenthesized_span?(text : String, from : Int32, stop : Int32) : Bool
      fully_parenthesized?(text[from...stop].strip)
    end

    private def fully_parenthesized?(segment : String) : Bool
      return false if segment.size < 2 || segment[0] != '(' || segment[-1] != ')'
      depth = 0
      segment.each_char_with_index do |char, idx|
        depth += 1 if char == '('
        depth -= 1 if char == ')'
        return false if depth == 0 && idx < segment.size - 1
        return false if depth < 0
      end
      depth == 0
    end

    private def recurse_parenthesized_groups(text : String, from : Int32, stop : Int32, spans : Array({Int32, Int32}), original : String? = nil) : Nil
      i = from
      while i < stop
        if text[i] == '('
          depth = 0
          j = i
          while j < stop
            depth += 1 if text[j] == '('
            depth -= 1 if text[j] == ')'
            break if depth == 0
            j += 1
          end
          short_circuit_level(text, i + 1, j, spans, original) if j < stop && depth == 0
          i = j
        end
        i += 1
      end
    end

    # Splits text[from...stop] on top-level occurrences of *wanted*
    # (paren/bracket depth 0, string literals already stripped), returning
    # the operand spans in order. Jinja `and` binds tighter than `or`, so
    # callers split on ` or ` first, then on ` and ` inside each part.
    private def split_top_level(text : String, from : Int32, stop : Int32, wanted : String) : Array({Int32, Int32})
      segments = [] of {Int32, Int32}
      depth = 0
      start = from
      i = from
      while i < stop
        case text[i]
        when '(', '[', '{'
          depth += 1
        when ')', ']', '}'
          depth -= 1 if depth > 0
        else
          if depth == 0 && text[i, wanted.size]? == wanted
            segments << {start, i}
            i += wanted.size
            start = i
            next
          end
        end
        i += 1
      end
      segments << {start, stop}
      segments
    end

    # The static truthiness of one operand, or nil when this scan cannot
    # prove it: a literal (true/false/none, a number, a quoted string, a
    # list/dict literal with no reference inside it), a defined/undefined
    # guard test, a bare defined variable (its stored truthiness), a `not`
    # around either, or a parenthesized operand whose own level decides. A
    # bare UNDEFINED name proves nothing - evaluating it is exactly the
    # failure being scanned for. *original* is the same operand with its
    # string literals intact (the scan text has them stripped, offsets
    # aside), for the literal arm only.
    private def static_logical_outcome(text : String, from : Int32, stop : Int32, original : String) : Bool?
      segment = text[from...stop].strip
      orig_segment = original[from...stop].strip
      # A quoted-string operand blanks to nothing in the scan text; only
      # an operand empty in the original too proves nothing.
      return nil if orig_segment.empty?
      return static_literal_truthy?(orig_segment) if segment.empty?
      negated = false
      loop do
        while segment.starts_with?("not ")
          negated = !negated
          segment = segment[4..].strip
          orig_segment = orig_segment[4..].strip if orig_segment.starts_with?("not ")
        end
        break unless fully_parenthesized?(segment)
        segment = segment[1...-1].strip
        orig_segment = orig_segment[1...-1].strip if fully_parenthesized?(orig_segment)
        return nil if segment.empty?
      end
      if split_top_level(segment, 0, segment.size, " or ").size > 1 ||
         split_top_level(segment, 0, segment.size, " and ").size > 1
        outcome = static_logical_level_outcome(segment, 0, segment.size, orig_segment)
      elsif (m = segment.match(TERNARY_DEFINED_GUARD))
        outcome = @vars.has_key?(block_tag_ref_root(m[1])) && Krikri.dict_attribute_miss_name(m[1], @vars).nil?
      elsif (m = segment.match(TERNARY_UNDEFINED_GUARD))
        outcome = !@vars.has_key?(block_tag_ref_root(m[1])) || !Krikri.dict_attribute_miss_name(m[1], @vars).nil?
      elsif segment.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) && (value = @vars[segment]?)
        outcome = static_var_truthy?(value)
      else
        outcome = static_literal_truthy?(orig_segment)
      end
      outcome.nil? ? nil : (negated ? !outcome : outcome)
    end

    # The truthiness of a literal operand, or nil when it is not a plain
    # literal or its truthiness would need evaluating a reference inside
    # a container literal (a `[missing]` operand still decides the level
    # it sits in, but never proves anything itself - evaluating its
    # elements is the question being asked). A quoted string literal
    # reaches here only via its unstripped original: the scan text blanks
    # it, and a bare `''` operand must not read as one.
    private def static_literal_truthy?(segment : String) : Bool?
      case segment
      when "true", "True"                   then true
      when "false", "False", "none", "None" then false
      else
        if segment.matches?(/\A-?(?:\d[\d_]*\.?\d*|\.\d+)(?:[eE][+-]?\d+)?\z/)
          return segment.gsub("_", "").to_f? != 0.0
        end
        if segment.size >= 2 && ((segment[0] == '\'' && segment[-1] == '\'') || (segment[0] == '"' && segment[-1] == '"'))
          body = segment[1...-1]
          i = 0
          while i < body.size
            if body[i] == '\\'
              i += 2
              next
            end
            return nil if body[i] == segment[0]
            i += 1
          end
          return !segment[1...-1].empty?
        end
        if segment.size >= 2 && segment[0] == '[' && segment[-1] == ']'
          return nil unless quoted_string_only?(segment[1...-1])
          return !segment[1...-1].strip.empty?
        end
        if segment.size >= 2 && segment[0] == '{' && segment[-1] == '}'
          return nil unless quoted_string_only?(segment[1...-1])
          return !segment[1...-1].strip.empty?
        end
        nil
      end
    end

    # Whether every alphabetic character in *segment* sits inside a
    # quoted literal (so a dict/list literal's bare identifiers are
    # real references, not string contents).
    private def quoted_string_only?(segment : String) : Bool
      stripped = strip_string_literals(segment)
      !stripped.matches?(/[A-Za-z_]/)
    end

    # The stored truthiness of a defined variable, for
    # #static_logical_outcome: a template-bearing string proves nothing
    # (its render decides), every other plain stored value decides.
    private def static_var_truthy?(value : JSON::Any) : Bool?
      case raw = value.raw
      when Bool    then raw
      when Nil     then false
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      when String
        return nil if self.class.output_or_block_tag_text?(raw)
        !raw.empty?
      when Array then !raw.empty?
      when Hash  then !raw.empty?
      end
    end

    # The decided outcome of a logical level, `or` parts first (each an
    # `and` chain): an `or` part proven true decides true without
    # evaluating later parts, an `and` operand proven false decides its
    # chain false without evaluating later operands. An operand whose
    # outcome is unprovable (nil) proves nothing past itself, unless an
    # earlier operand already decided its level.
    private def static_logical_level_outcome(text : String, from : Int32, stop : Int32, original : String? = nil) : Bool?
      original ||= text
      or_parts = split_top_level(text, from, stop, " or ")
      if or_parts.size > 1
        saw_unknown = false
        or_parts.each do |(seg_from, seg_stop)|
          outcome = static_logical_outcome(text, seg_from, seg_stop, original)
          return true if outcome == true
          saw_unknown = true if outcome.nil?
        end
        return saw_unknown ? nil : false
      end
      and_parts = split_top_level(text, from, stop, " and ")
      if and_parts.size > 1
        saw_unknown = false
        and_parts.each do |(seg_from, seg_stop)|
          outcome = static_logical_outcome(text, seg_from, seg_stop, original)
          return false if outcome == false
          saw_unknown = true if outcome.nil?
        end
        return saw_unknown ? nil : true
      end
      nil
    end

    # A dotted/bracketed chain (`traefik_ver.major`, `pkg_list[0].name`) is
    # rooted at a real variable: Ansible resolves the attribute access
    # against that variable's VALUE, so the chain is only undefined when its
    # ROOT is. Checking the whole chain as a flat @vars key
    # (`@vars.has_key?("traefik_ver.major")`) never matches anything, so every
    # `{% if %}` condition using ordinary attribute access on a defined
    # dict/list was reported undefined under strict - which
    # `JinjaRenderer.convert_var`'s `unresolvable_template?` probe then
    # turned into a real `KrikriJinja::Undefined` for the WHOLE variable, so a
    # bare `{{ var_with_block_tag_value }}` rendered the literal sentinel
    # text instead of its value (round 200, andrewrothstein.traefik:
    # `traefik_install_ver: '{% if traefik_ver.major | int >= 2 %}2{% else
    # %}{{ traefik_ver.major }}{% endif %}'` used as `include_tasks:
    # 'v{{ traefik_install_ver }}.yml'` produced the literal path
    # "vundefined.yml"). Verified against ansible-core 2.19.4:
    # `{% if d.attr == 'x' %}` with `d` defined does NOT raise there (a
    # MISSING attribute is a different error class - "has no attribute" - and
    # the engine's own lenient Undefined already covers the non-strict shape, so
    # this scan deliberately does not try to resolve intermediate segments).
    private def block_tag_ref_root(ident : String) : String
      if cut = ident.index('.') || ident.index('[')
        ident[0...cut]
      else
        ident
      end
    end

    # A bare identifier preceded (across whitespace) by a lone `|` is a filter
    # invocation - the filter's own strictness handling decides whether
    # undefined-source is fatal. Ansible tolerates spaces around the pipe
    # (`{{ x | basename }}` is ordinary Jinja, live-verified - issue #707's
    # `include_vars: "{{ ansible_user_shell | basename }}.yml"`), so the scan
    # must walk back over that whitespace instead of requiring the pipe to
    # touch the name; it also checks the occurrence AT the match, not the
    # first textual occurrence of the name, and refuses `||` (an or-chain's
    # right operand is a variable, not a filter).
    private def block_tag_ref_is_filter_call(cond_no_strings : String, match_start : Int32) : Bool
      cursor = match_start
      while cursor > 0 && cond_no_strings[cursor - 1].whitespace?
        cursor -= 1
      end
      cursor > 0 && cond_no_strings[cursor - 1] == '|' &&
        !(cursor > 1 && cond_no_strings[cursor - 2] == '|')
    end

    # An identifier immediately followed by `| default(...)` or `| d(...)`
    # is never fatal regardless of its own definedness - Jinja2's `default`
    # filter exists to suppress Undefined (`x | default(y)` never raises
    # even under a strict environment). This is the operand-piped shape;
    # an identifier BEING the filter name is block_tag_ref_is_filter_call.
    private def block_tag_ref_is_defaulted(cond_no_strings : String, match_end : Int32) : Bool
      rest = cond_no_strings[match_end..].lstrip
      return false unless rest.starts_with?('|')
      /\A(?:default|d)\s*\(/.matches?(rest[1..].lstrip)
    end

    # An identifier that is an ARGUMENT of `x | default(...)`/`x | d(...)`
    # is only evaluated when that filter's own SOURCE `x` is undefined -
    # Jinja2 (and so ansible-core) passes the argument lazily, it never
    # touches it for a source that resolves. Live-verified against
    # ansible-core 2.21.6:
    #   {{ defined | default(missing) }}          -> renders, arg untouched
    #   {{ missing | default(missing2) }}         -> "'missing2' is undefined"
    # buluma.sudo's own vars/main.yml hit the first shape inside a
    # `{% set %}` tag (`{% set _dist = ansible_facts['distribution'] |
    # default(sudo_distribution) %}`, where sudo_distribution only exists
    # once the role's facts fallback ran) and this scan raised
    # "'sudo_distribution' is undefined" for a var play ansible ran green,
    # failing the role's whole package task (issue #2191).
    private def block_tag_ref_is_unused_default_argument(cond_no_strings : String, match_start : Int32) : Bool
      source = default_argument_source(cond_no_strings, match_start)
      return false unless source
      return false unless source.matches?(STRIPPED_CHAIN_SHAPE)
      return false unless @vars.has_key?(block_tag_ref_root(source))
      # The argument IS evaluated for a source that misses its own
      # subscript (`{{ d['nokey'] | default(other) }}` reports the
      # argument's failure), so only a fully resolving source makes the
      # argument unobservable. A source key this stripped text no longer
      # spells out (`d['key']` arrives as `d[]`) can't be checked here
      # and keeps today's lenient answer.
      Krikri.dict_attribute_miss_name(source, @vars).nil?
    end

    # PLAIN_CHAIN_SHAPE for text that had its string literals stripped:
    # a bracket key arrives as `[]` (`ansible_facts['distribution']` ->
    # `ansible_facts[]`), so the empty step has to be part of the shape.
    STRIPPED_CHAIN_SHAPE = /\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[[^\[\]]*\])*\z/

    # The SOURCE operand of the `default()`/`d()` filter call *match_start*
    # sits in as an argument, or nil when it is not one (a top-level
    # expression, another function's argument, a filter's own name, ...).
    private def default_argument_source(expr : String, match_start : Int32) : String?
      open = enclosing_open_paren(expr, match_start)
      return nil unless open
      name_start = filter_name_start_before(expr, open)
      return nil unless name_start
      return nil unless UNDEFINED_TOLERANT_DEFAULT_NAMES.includes?(expr[name_start...open].strip)
      pipe = filter_pipe_before(expr, name_start)
      return nil unless pipe
      chain_operand_before(expr, pipe)
    end

    # The filter names whose argument is evaluated lazily: ANSIBLE's own
    # `default` (and its `d` alias) - the tolerant set also holds
    # `type_debug`, which takes no argument at all.
    UNDEFINED_TOLERANT_DEFAULT_NAMES = Set{"default", "d", "ansible.builtin.default", "ansible.builtin.d"}

    # Index of the `(` that encloses *pos*, walking left over balanced
    # call/subscript groups; nil when *pos* sits at the expression's own
    # top level.
    private def enclosing_open_paren(expr : String, pos : Int32) : Int32?
      depth = 0
      i = pos - 1
      while i >= 0
        case expr[i]
        when ')'
          depth += 1
        when '('
          return i if depth == 0
          depth -= 1
        end
        i -= 1
      end
      nil
    end

    # Start index of the (possibly dotted) callable name that ends just
    # before *open*; nil when there is none.
    private def filter_name_start_before(expr : String, open : Int32) : Int32?
      i = open - 1
      while i >= 0 && expr[i].whitespace?
        i -= 1
      end
      stop = i + 1
      while i >= 0 && (expr[i].alphanumeric? || expr[i] == '_' || expr[i] == '.')
        i -= 1
      end
      return nil if i + 1 >= stop
      i + 1
    end

    # Index of the lone `|` (never `||`) that pipes INTO the filter name
    # starting at *name_start*; nil when the call is not a filter.
    private def filter_pipe_before(expr : String, name_start : Int32) : Int32?
      i = name_start - 1
      while i >= 0 && expr[i].whitespace?
        i -= 1
      end
      return nil unless i >= 0 && expr[i] == '|'
      return nil if i > 0 && expr[i - 1] == '|'
      i
    end

    # The operand text feeding the pipe at *pipe*, taken back to the
    # nearest top-level `|`, `,` or `(`; nil for an operand that is itself
    # a filter chain (its definedness is only knowable by evaluating it,
    # and this scan stays a pure lexical probe).
    private def chain_operand_before(expr : String, pipe : Int32) : String?
      depth = 0
      start = 0
      i = pipe - 1
      while i >= 0
        case expr[i]
        when ')', ']'
          depth += 1
        when '(', '['
          break if depth == 0
          depth -= 1
        when '|', ','
          if depth == 0
            start = i + 1
            break
          end
        end
        i -= 1
      end
      operand = expr[start...pipe].strip
      return nil if operand.empty? || operand.includes?('|')
      operand
    end

    # An identifier immediately followed by `(` is being CALLED, not
    # referenced as a variable - a Jinja2 global function (`namespace()`,
    # `dict()`, `range()`, a user-defined `{% macro %}`, ...), never a
    # bare var lookup. Real bug found benchmarking bimdata.ferm's own
    # get_vars.j2 (`{% set ns = namespace(items=[]) %}`): this scan
    # (written before any real role used a `{% set %}` RHS other than a
    # plain variable/expression) treated the whole RHS the same way an
    # `{% if %}` condition is scanned, matched "namespace" as a bare
    # identifier not in `@vars`, and raised "'namespace' is undefined" -
    # even though the Jinja engine itself resolves `namespace()` (and every other
    # builtin global function) just fine once actually rendered; this
    # strict pre-check never gave it the chance.
    private def block_tag_ref_is_function_call(cond_no_strings : String, match_end : Int32) : Bool
      cond_no_strings[match_end]? == '('
    end

    # `namespace(items=[])`/`dict(a=1, b=2)` - a bare identifier
    # immediately followed by `=` (never `==`, a comparison) is a
    # KEYWORD ARGUMENT NAME inside a function call, not a variable
    # reference - real bug found alongside the function-call fix above
    # (the exact same `{% set ns = namespace(items=[]) %}` shape: "items"
    # only happened to already be in SCAN_STRICT_BLOCK_TAG_BUILTIN_
    # FILTERS, masking this for that one specific kwarg name).
    private def block_tag_ref_is_kwarg_name(cond_no_strings : String, match_end : Int32) : Bool
      cond_no_strings[match_end]? == '=' && cond_no_strings[match_end + 1]? != '='
    end

    # `x is defined` / `x is not undefined` - the tolerance idiom. A chain
    # feeding an `is defined`-family test never raises regardless of its
    # own resolution (live-verified against 2.19.4: `when: d['missing']
    # is defined` skips, never errors).
    private def block_tag_ref_is_defined_test(cond : String, match_end : Int32) : Bool
      rest = cond[match_end..].lstrip
      rest.matches?(/\Ais\s+(?:not\s+)?(?:defined|undefined)(?![A-Za-z0-9_])/)
    end

    # A name after `is`/`is not` is a Jinja TEST name, resolved against the
    # test library (and reported as "No test named 'x'."), never a variable.
    private def block_tag_ref_is_test_name?(expr : String, match_start : Int32) : Bool
      before = expr[0, match_start]
      before.matches?(/\bis\s+(?:not\s+)?\z/)
    end

    # Spans of *text* inside single/double-quoted string literals, with a
    # backslash escaping the next character. Jinja string contents never
    # contain real variable references, so only their EXTENT matters to
    # the scan below.
    private def quoted_string_regions(text : String) : Array({Int32, Int32})
      regions = [] of {Int32, Int32}
      quote = nil
      start = 0
      i = 0
      while i < text.size
        ch = text[i]
        if quote
          if ch == '\\'
            i += 2
            next
          end
          if ch == quote
            regions << {start, i + 1}
            quote = nil
          end
        elsif ch == '\'' || ch == '"'
          quote = ch
          start = i
        end
        i += 1
      end
      regions
    end

    private def in_quoted_region?(regions : Array({Int32, Int32}), pos : Int32) : Bool
      regions.any? { |region| pos >= region[0] && pos < region[1] }
    end

    # Strict scan of a bare Jinja expression (a `{{ }}` span's inner text,
    # no surrounding braces) for variable references that Ansible
    # fails on when templating it strictly: a chain-shaped reference
    # (`d['k']`, `d.attr`, `groups[name].x`) whose ROOT is undefined, or
    # whose resolution bottoms out in a dict-subscript miss on a
    # resolvable dict ("object of type 'dict' has no attribute 'k'").
    # Written for meta/argument_specs.yml `default:` templating -
    # Ansible templates the entire spec strictly, and its expressions are
    # arbitrary compound shapes (rke2's `'server' if inventory_hostname in
    # groups[rke2_servers_group_name] else ...` ternary) that the bare/
    # chained checks in raise_if_strict_undefined don't reach. Tolerance
    # idioms are honored exactly like the block-tag scan: `| default(...)`,
    # `is defined`/`is undefined`, filter calls, function calls, kwarg
    # names. Quoted string literals are skipped as reference sources but
    # keep their contents (a bracket key is a string literal).
    def scan_strict_expression_refs(text : String) : Nil
      # Scan each `{{ }}` span's inner expression - the literal text
      # between spans (and the braces themselves) is not Jinja and must
      # never contribute reference tokens (`"{{ group_name }}-suffix"`'s
      # trailing "-suffix" is a literal, not a variable).
      expand_mustache_spans(text) do |inner|
        scan_inner_expression_refs(inner)
        inner
      end
    end

    private def scan_inner_expression_refs(expr : String) : Nil
      # Jinja evaluates an inline ternary's arms LAZILY - only the arm the
      # condition selects ever renders. Same rule issue #210 already
      # encoded for the strict path's dotted-chain probes
      # (`user_group.base if user_group is defined else user_name` names
      # 'user_name', never the guard-routed access arm): a
      # linux-system-roles.mssql arg-spec default
      # `{{ ad_integration_user if ad_integration_user is defined else
      # mssql_ad_sql_user }}` with ad_integration_user unset renders the
      # ELSE arm on real ansible and must not be failed on the then-arm's
      # undefined root here. When the condition provably selects one arm,
      # scan only the condition and that arm; otherwise scan the whole
      # expression exactly as before.
      if (ternary = split_top_level_ternary(expr)) &&
         (arm = ternary_scan_arm(ternary[1]))
        scan_ident_refs_strict(ternary[1])
        scan_ident_refs_strict(ternary[arm])
        return
      end
      scan_ident_refs_strict(expr)
    end

    private def scan_ident_refs_strict(expr : String) : Nil
      regions = quoted_string_regions(expr)
      expr.scan(STRICT_REF_IDENT_REGEX) do |mat|
        next if in_quoted_region?(regions, mat.begin(0))
        next if scan_inner_ref_skippable?(expr, mat[0], mat.begin(0), mat.end)
        scan_inner_ref_failure(mat[0])
      end
    end

    # Splits *expr* on a top-level (outside quotes/brackets) ` if ` ...
    # ` else ` into {truthy, condition, falsy}, or nil when the expression
    # is not a ternary. Same delimiters ExpressionEvaluator#split_ternary
    # uses: the first top-level ` if ` and the first ` else ` after it.
    private def split_top_level_ternary(expr : String) : {String, String, String}?
      if_idx = top_level_keyword_pos(expr, " if ") || return nil
      else_idx = top_level_keyword_pos(expr, " else ", if_idx + 4) || return nil
      truthy = expr[0...if_idx].strip
      cond = expr[(if_idx + 4)...else_idx].strip
      falsy = expr[(else_idx + 6)..].strip
      (truthy.empty? || cond.empty? || falsy.empty?) ? nil : {truthy, cond, falsy}
    end

    # Index of *keyword* outside quotes and brackets/parens, scanning from
    # *from*. Quote-aware (unlike split_top_level) because an ` if ` inside
    # a string literal is text, not a delimiter.
    private def top_level_keyword_pos(expr : String, keyword : String, from : Int32 = 0) : Int32?
      regions = quoted_string_regions(expr)
      depth = 0
      i = from
      while i < expr.size
        if (region = regions.find { |(start, stop)| i >= start && i < stop })
          i = region[1]
          next
        end
        case expr[i]
        when '(', '[', '{'
          depth += 1
        when ')', ']', '}'
          depth -= 1
        else
          return i if depth == 0 && expr[i, keyword.size]? == keyword
        end
        i += 1
      end
      nil
    end

    private def strip_outer_parens(text : String) : String
      trimmed = text.strip
      while trimmed.starts_with?('(') && trimmed.ends_with?(')')
        trimmed = trimmed[1..-2].strip
      end
      trimmed
    end

    # Which arm of a top-level inline ternary the condition provably
    # selects, read statically off the same `X is defined`-family guards
    # block_tag_defined_guards parses out of block tags: a pure and-
    # conjunction (no top-level ` or ` - any or-branch could be the true
    # one) whose every clause is one of the four defined/undefined test
    # spellings has a statically known outcome. Returns 0 for the truthy
    # arm, 2 for the falsy arm, nil when the outcome is undecidable (the
    # caller then scans the whole expression as before).
    private def ternary_scan_arm(cond : String) : Int32?
      cond_no_strings = strip_string_literals(cond)
      return nil unless split_top_level(cond_no_strings, " or ").size == 1
      split_top_level(cond_no_strings, " and ").each do |clause|
        trimmed = strip_outer_parens(clause)
        if m = trimmed.match(TERNARY_DEFINED_GUARD)
          # `X is defined` with X absent: the conjunct is false, Jinja's
          # and short-circuits, the condition is false - the truthy arm
          # never renders.
          return 2 unless @vars.has_key?(block_tag_ref_root(m[1]))
        elsif m = trimmed.match(TERNARY_UNDEFINED_GUARD)
          return 2 if @vars.has_key?(block_tag_ref_root(m[1]))
        else
          return nil
        end
      end
      0
    end

    TERNARY_DEFINED_GUARD   = /\A([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:-?\d+|'[^']*'|"[^"]*")\])*)\s+is\s+(?:not\s+undefined|defined)\z/
    TERNARY_UNDEFINED_GUARD = /\A([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[(?:-?\d+|'[^']*'|"[^"]*")\])*)\s+is\s+(?:not\s+defined|undefined)\z/

    STRICT_REF_IDENT_REGEX = /\b[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[[^\[\]]+\])*/

    # Strict finalization of an include_vars path expression: everything
    # scan_strict_expression_refs checks, PLUS recursion into the RAW
    # (unrendered) task-vars values the expression references. The recursion
    # is needed because a task's own `vars:` dict is deep-rendered LENIENTLY
    # when the execution context is built (render_task_vars), so by the time
    # the path expression itself is substituted strictly, a candidate like
    # `'{{ ansible_facts.os_family }}.yml'` has already collapsed to the
    # literal "undefined.yml" and the strict check has nothing left to catch.
    # Ansible templates the lookup's dict args strictly as part of
    # finalizing include_vars's own `_raw_params` (verified live against
    # 2.19.4: gantsign.oh-my-zsh's `include_vars: "{{ lookup('first_found',
    # params) }}"` with `files: ['{{ ansible_facts.os_family }}.yml',
    # 'default.yml']` and no gathered facts FAILS the include_vars task with
    # "object of type 'dict' has no attribute 'os_family'" - it does not
    # silently fall through to default.yml and load nothing).
    def scan_strict_include_vars_path(text : String, raw_task_vars : Hash(String, JSON::Any)) : Nil
      scan_strict_value_templates(text, raw_task_vars, Set(String).new)
    end

    private def scan_strict_value_templates(text : String, raw_task_vars : Hash(String, JSON::Any), seen : Set(String)) : Nil
      expand_mustache_spans(text) do |inner|
        scan_inner_expression_refs(inner)
        regions = quoted_string_regions(inner)
        inner.scan(STRICT_REF_IDENT_REGEX) do |mat|
          next if in_quoted_region?(regions, mat.begin(0))
          next if scan_inner_ref_skippable?(inner, mat[0], mat.begin(0), mat.end)
          root = block_tag_ref_root(mat[0])
          next if seen.includes?(root) || !raw_task_vars.has_key?(root)
          seen << root
          probe_raw_value_templates(raw_task_vars[root], raw_task_vars, seen)
        end
        inner
      end
    end

    private def probe_raw_value_templates(value : JSON::Any, raw_task_vars : Hash(String, JSON::Any), seen : Set(String)) : Nil
      case value.raw
      when String
        scan_strict_value_templates(value.as_s, raw_task_vars, seen) if value.as_s.includes?("{{")
      when Array
        value.as_a.each { |element| probe_raw_value_templates(element, raw_task_vars, seen) }
      when Hash
        value.as_h.each_value { |element| probe_raw_value_templates(element, raw_task_vars, seen) }
      end
    end

    # The full tolerance-guard chain for one scanned reference: true when
    # the token is a keyword, a filter/function/kwarg name, or guarded by
    # `| default(...)` / `is defined`-family tests.
    # A reference that is a whole lookup()/query()/q() term returns the
    # undefined marker, which default()/is defined rescue and a consumer
    # fails on (issue #3576); the same name inside a larger term expression
    # or container is consumed there and still fails.
    private def inside_lookup_call?(expr : String, pos : Int32) : Bool
      opens = [] of Tuple(Int32, Bool)
      i = 0
      while i < pos
        case expr.byte_at(i).unsafe_chr
        when '('
          j = i - 1
          while j >= 0 && expr.byte_at(j).unsafe_chr.whitespace?
            j -= 1
          end
          finish = j
          while j >= 0 && (expr.byte_at(j).unsafe_chr.alphanumeric? || expr.byte_at(j).unsafe_chr == '_')
            j -= 1
          end
          name = finish >= j + 1 ? expr.byte_slice(j + 1, finish - j) : ""
          opens << {i, name.in?("lookup", "query", "q")}
        when ')'
          opens.pop unless opens.empty?
        end
        i += 1
      end
      open_idx = opens.reverse_each.find { |entry| entry[1] }.try(&.[0])
      return false unless open_idx
      span = lookup_argument_span(expr, open_idx, pos)
      return false unless span
      segment = expr.byte_slice(span[0], span[1] - span[0]).strip
      segment.matches?(/\A[A-Za-z_]\w*(?:\.[A-Za-z_]\w*|\[[^\]]*\])*\z/)
    end

    # The comma-delimited argument of a lookup call that contains *pos*,
    # or nil when *pos* sits inside a nested bracket/call/dict.
    private def lookup_argument_span(expr : String, open_idx : Int32, pos : Int32) : Tuple(Int32, Int32)?
      depth = 0
      quote : Char? = nil
      escaped = false
      start = open_idx + 1
      i = start
      while i < expr.size
        char = expr.byte_at(i).unsafe_chr
        if q = quote
          if escaped
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == q
            quote = nil
          end
          i += 1
          next
        end
        case char
        when '\'', '"'
          quote = char
        when '(', '[', '{'
          depth += 1
        when ')', ']', '}'
          if char == ')' && depth == 0
            return {start, i} if pos >= start && pos < i
            return nil
          end
          depth -= 1
        when ','
          if depth == 0
            return {start, i} if pos >= start && pos < i
            start = i + 1
          end
        end
        i += 1
      end
      nil
    end

    private def scan_inner_ref_skippable?(expr : String, ident : String, match_start : Int32, match_end : Int32) : Bool
      root = block_tag_ref_root(ident)
      return true if inside_lookup_call?(expr, match_start)
      return true if SCAN_STRICT_BLOCK_TAG_KEYWORDS.includes?(ident) || SCAN_STRICT_BLOCK_TAG_KEYWORDS.includes?(root)
      return true if SCAN_STRICT_BLOCK_TAG_BUILTIN_FILTERS.includes?(ident)
      return true if block_tag_ref_is_function_call(expr, match_end)
      return true if block_tag_ref_is_kwarg_name(expr, match_end)
      return true if block_tag_ref_is_defaulted(expr, match_end)
      return true if block_tag_ref_is_defined_test(expr, match_end)
      return true if block_tag_ref_is_test_name?(expr, match_start)
      return true if block_tag_ref_is_filter_call(expr, match_start)
      return true if block_tag_ref_is_unused_default_argument(expr, match_start)
      return true if block_tag_ref_covered_by_tolerant_filter?(expr, match_start)
      false
    end

    # A reference inside a plain filter chain that has a tolerant step
    # (`[missing, 'b'] | upper | default('D')`): the propagated undefined
    # reaches that filter, which answers instead of failing the tag.
    private def block_tag_ref_covered_by_tolerant_filter?(expr : String, match_start : Int32) : Bool
      return false if expr.includes?(" and ") || expr.includes?(" or ")
      return false unless expr.index('|', match_start)
      Krikri.undefined_tolerant_chain?(expr)
    end

    # One scanned reference that survived every tolerance guard: raise the
    # strict-undefined error Ansible would - the root-missing shape
    # ("'x' is undefined"), or the dict-subscript-miss shape ("object of
    # type 'dict' has no attribute 'k'") when the root resolves and a
    # bracket/dot step misses. A fully-resolving chain raises nothing.
    private def scan_inner_ref_failure(ident : String) : Nil
      root = block_tag_ref_root(ident)
      raise UndefinedVariableError.new("'#{root}' is undefined", root) unless @vars.has_key?(root)
      if missing_key = Krikri.dict_attribute_miss_name(ident, @vars)
        raise UndefinedVariableError.new(Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type), missing_key, true)
      end
    end

    # One open `{% if %}`/`{% for %}` block on the nesting stack below.
    # `:if` frames carry the set of variable ROOTS the currently-ACTIVE
    # clause (the most recent `if`/`elif` seen at this depth) proved
    # defined via its own `is defined`/`is not undefined` test(s) - real
    # Jinja only evaluates the text between that clause and the next
    # same-depth `elif`/`else`/`endif` when the clause's condition was
    # true, so a bare reference anywhere in that span (including nested
    # deeper `{% if %}`/`{% for %}` tags) is provably safe regardless of
    # whether the variable is ACTUALLY in @vars. `:for` frames carry no
    # guarantee of their own - they exist purely so `{% endfor %}`/
    # `{% endif %}` pop the right kind of frame when the two are
    # interleaved (Jinja always nests them correctly, so this scan
    # trusts that rather than re-verifying it).
    private class BlockTagFrame
      property kind : Symbol
      property guaranteed_defined : Set(String)
      # The loop variable name(s) this `:for` frame binds - e.g. `ext`
      # from `{% for ext in some_list %}` (split on "," so a
      # tuple-unpacking `{% for key, value in dict.items() %}` records
      # both). Jinja scopes a for-loop variable to that loop's BODY:
      # every tag nested inside the loop can reference `ext` without it
      # ever existing as a real substitutor variable, so the enclosing
      # frame has to carry it forward the same way `guaranteed_defined`
      # does for is-defined guards - otherwise the scanner raises
      # "'ext' is undefined" on a nested `{% set y = ext.name %}` where
      # Ansible/Jinja2 renders it fine (round 813222,
      # pluggero.burpsuite).
      property loop_vars : Set(String)
      # Whether this frame's CURRENT branch is one Jinja can never render: a
      # `{% for %}` over a statically empty iterable has no body to run, and
      # one over a statically non-empty iterable has no `{% else %}` to run.
      # A skipped branch is never evaluated, so this scan must not raise for
      # an undefined reference that only lives there (issue #1205:
      # dtoch56.test's `{% for flag in cpu_flags_to_check %}` over the role's
      # own empty default, whose body reads the never-registered
      # `cpu_flags`; ansible-playbook rendered that msg element as null).
      property? branch_skipped : Bool
      # :empty / :nonempty / :unknown - static_iterable_state's answer for
      # this `:for` frame's iterable (only meaningful on a `:for` frame).
      property iterable_state : Symbol

      def initialize(@kind : Symbol, @guaranteed_defined : Set(String) = Set(String).new,
                     @loop_vars : Set(String) = Set(String).new,
                     @iterable_state : Symbol = :unknown, @branch_skipped : Bool = false)
      end
    end

    # :empty when *expr* is statically an iterable that yields nothing,
    # :nonempty when it statically yields at least one item, :unknown
    # otherwise. Only decidable shapes are answered - an empty literal, or a
    # bare variable whose current value is an empty container or empty
    # string - so the loop-body scan is skipped only where Jinja itself
    # would never render that body. A non-empty string stays :unknown: it
    # may be an unrendered template whose own render decides the real body.
    private def static_iterable_state(expr : String) : Symbol
      text = expr.strip
      return :empty if text == "[]" || text == "{}" || text == "\"\"" || text == "''"
      return :unknown unless text.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      value = @vars[text]?
      return :unknown unless value
      case raw = value.raw
      when Array, Hash
        raw.empty? ? :empty : :nonempty
      when String
        raw.empty? ? :empty : :unknown
      else
        :unknown
      end
    end

    # Strict scan for undefined variable references in `{% %}` block-tag
    # conditions, loop iterables and `{% set %}` expressions. The `{{ }}`
    # path is owned by raise_if_strict_undefined; this bridge keeps the
    # same identifier shape as REGEX_BARE_VAR_REF, strips string literals
    # first so a `== "jre"` RHS is not flagged, and skips a `for X in Y`
    # loop variable via the `loop_var` carve-out. Runs before the Jinja engine so the
    # lenient renderer never silently treats an undefined as false.
    private def scan_strict_block_tags_for_undefined(text : String) : Nil
      stack = [] of BlockTagFrame
      # Names bound by a {% set %} seen SO FAR in this text. ansible-core
      # renders `{% set n = [...] %}{% for p in n %}` as ONE template and
      # Jinja keeps the assignment visible to every later tag - for
      # iterables, `{% if %}` conditions and filter chains alike (issue
      # #1685) - so a later tag referencing the target must not raise.
      set_roots = Set(String).new
      i = 0
      while i < text.size
        # Scan forward from i to the next `{%` block-tag opener (NOT
        # `{{`, which is an expression span handled elsewhere).
        open_at = text.index("{%", i)
        break unless open_at
        close = text.index("%}", open_at + 2)
        break unless close
        i = open_at + 2
        inner = text[i...close]
        stripped = inner.strip

        # `{% else %}`/`{% endif %}`/`{% endfor %}` carry no condition
        # for parse_block_tag_condition to extract - handled here,
        # purely for their effect on the nesting stack, before falling
        # through to the condition-bearing tags below.
        case stripped
        when "else"
          # The `if`/`elif` clause that was active just proved FALSE
          # (that's why we're in its `else` now) - none of its own
          # is-defined guarantees carry over into this branch. An
          # outer frame's guarantee (already a separate stack entry)
          # is untouched.
          if (top = stack.last?)
            if top.kind == :if
              top.guaranteed_defined = Set(String).new
            elsif top.kind == :for
              # A for-loop's `{% else %}` is the exact mirror of its body:
              # it renders only when the iterable yielded nothing.
              top.branch_skipped = top.iterable_state == :nonempty
            end
          end
          i = close + 2
          next
        when "endif"
          stack.pop if stack.last?.try(&.kind) == :if
          i = close + 2
          next
        when "endfor"
          stack.pop if stack.last?.try(&.kind) == :for
          i = close + 2
          next
        end

        # Everything else falls through to the general condition parse below.
        # A block assign form ({% set x %}...{% endset %}) has no '=' and
        # no RHS to scan - only its target binding, like any other set.
        if stripped.starts_with?("set ") && !stripped.index('=')
          add_set_target_roots(stripped[4..], set_roots)
          i = close + 2
          next
        end

        parsed = parse_block_tag_condition(stripped)
        if parsed
          loop_var, cond = parsed
        else
          i = close + 2
          next
        end

        cond_no_strings = strip_string_literals(cond)
        active_guarantee = stack.reduce(Set(String).new) { |acc, frame| acc | frame.guaranteed_defined }
        # Same stack-union as active_guarantee, but for for-loop
        # variables: any still-open `{% for %}` frame binds its loop
        # var(s) over its whole body, so a nested tag referencing them
        # is in scope no matter what @vars holds - without this the
        # scanner flagged `ext` in `{% for ext in X %}{% set y =
        # ext.name %}` because each nested tag only exempted its OWN
        # set-target/loop-var, never the enclosing loop's (round 813222,
        # pluggero.burpsuite, "'ext' is undefined").
        active_loop_vars = stack.reduce(Set(String).new) { |acc, frame| acc | frame.loop_vars }
        # A condition's OWN leading `X is defined` and-clause guards its own
        # later and-clauses: Jinja/Python `and` evaluates left-to-right
        # with short-circuit, so by the time any later and-clause runs, the
        # earlier `X is defined` clause has already proven truthy and X is
        # guaranteed. Without unioning this condition's own guard set in,
        # `github_token is defined and github_token | length` (round 900944,
        # noobient.github_release's headers:) raised "'github_token' is
        # undefined" where ansible-playbook renders the else branch -
        # the engine's own `and` operator already short-circuits correctly, so
        # only this pre-scan's inherited-from-outer-frames-only guarantee
        # was missing the same-clause case.
        own_guards = block_tag_defined_guards(cond_no_strings)
        scan_block_tag_refs(cond_no_strings, loop_var, active_guarantee | own_guards, active_loop_vars,
          stack.any?(&.branch_skipped?), set_roots, cond)
        # After scanning a set tag's RHS, its target(s) bind for the rest
        # of the text (issue #1685) - including this set tag's own later
        # siblings and anything nested inside them.
        if stripped.starts_with?("set ") && (set_target_text = loop_var)
          add_set_target_roots(set_target_text, set_roots)
        end

        if stripped.starts_with?("if ")
          stack.push(BlockTagFrame.new(:if, own_guards))
        elsif stripped.starts_with?("elif ")
          if (top = stack.last?) && top.kind == :if
            top.guaranteed_defined = block_tag_defined_guards(cond_no_strings)
          end
        elsif stripped.starts_with?("for ")
          # Record this loop's variable(s) onto the frame so nested tags
          # inside the body can reference them - the loop_var carve-out
          # passed to scan_block_tag_refs only covers the for tag's OWN
          # condition (`for ext in unsorted` itself), not the body.
          frame_loop_vars = loop_var ? Set(String).new(loop_var.split(',').map(&.strip)) : Set(String).new
          iterable_state = static_iterable_state(cond)
          stack.push(BlockTagFrame.new(:for, loop_vars: frame_loop_vars, iterable_state: iterable_state,
            branch_skipped: iterable_state == :empty))
        end
        i = close + 2
      end
    end

    # Records the ROOT name(s) a {% set %} binds into *set_roots*: `x` in
    # `set x = ...`, both names in the tuple form `set a, b = ...`, the
    # object in the attribute form `set ns.attr = ...`, and the same for a
    # block assign form's `set x` (with or without a trailing `| filter`).
    private def add_set_target_roots(target_text : String, set_roots : Set(String)) : Nil
      target_text.split(',').each do |part|
        if (root = part.strip[/\A[A-Za-z_][A-Za-z0-9_]*/])
          set_roots << root
        end
      end
    end

    # The set of variable ROOTS *cond* (already string-literal-stripped)
    # PROVES defined via a bare `<ident> is defined`/`<ident> is not
    # undefined` test - the guarantee `scan_strict_block_tags_for_
    # undefined`'s nesting stack carries forward into that clause's own
    # body. Deliberately conservative: only a condition with NO top-
    # level ` or ` (any `or` branch could be the one that's true,
    # without the other side's variable being defined at all) is
    # considered, split on top-level ` and ` (each conjunct
    # independently guarantees whatever it tests - `A is defined and B
    # is defined` gives both). A conjunct that ISN'T exactly `<ident> is
    # defined`/`<ident> is not undefined` (parens stripped) contributes
    # no guarantee of its own - it doesn't need to, since it's free to
    # reference a variable an ENCLOSING frame already guarantees
    # (`elif X is iterable and (X is not string and X is not mapping)`
    # inside an outer `if X is defined` relies on exactly this: this
    # elif's own condition proves nothing new about X, but X is already
    # guaranteed by the still-open outer frame by the time this method's
    # caller unions the whole stack).
    private def block_tag_defined_guards(cond : String) : Set(String)
      guards = Set(String).new
      return guards if split_top_level(cond, " or ").size > 1

      split_top_level(cond, " and ").each do |clause|
        trimmed = strip_outer_parens(clause)
        m = trimmed.match(TERNARY_DEFINED_GUARD)
        next unless m
        guards << block_tag_ref_root(m[1])
      end
      guards
    end

    # Splits *text* on every top-level occurrence of *separator*
    # (depth-0 with respect to parens - a separator inside `(...)` is
    # part of that sub-expression, not a real split point). Good enough
    # for the and/or splitting above without a Jinja parser: this
    # scan only ever needs to tell "is the whole condition ONE thing, or
    # several ` and `/` or `-joined things" apart, never to evaluate the
    # sub-expressions themselves.
    private def split_top_level(text : String, separator : String) : Array(String)
      parts = [] of String
      depth = 0
      start = 0
      i = 0
      while i < text.size
        case text[i]
        when '('
          depth += 1
        when ')'
          depth -= 1
        else
          if depth == 0 && text[i..].starts_with?(separator)
            parts << text[start...i]
            i += separator.size
            start = i
            next
          end
        end
        i += 1
      end
      parts << text[start..]
      parts
    end

    # Removes every single- and double-quoted string literal from
    # *text* so the bare-ref scan above doesn't treat their contents
    # as variable references. Scanned by hand rather than with a regex:
    # the pattern needs both a backreference and a negative lookahead,
    # which the Crimson Knight fork's Mica regex engine rejects.
    # Sufficient for the real-ansible-playbook shapes the openjdk
    # regression covered, and the alternative (writing a Jinja2 lexer)
    # is far heavier than this fix needs.
    private def strip_string_literals(text : String) : String
      # Blanks (one space per character) rather than deletes literal text,
      # so every offset in the result still names the same character in
      # the original condition - the short-circuit operand scan reads its
      # literal operands out of the original at those offsets (#3449).
      String.build(text.size) do |io|
        i = 0
        while i < text.size
          char = text[i]
          unless char == '\'' || char == '"'
            io << char
            i += 1
            next
          end
          quote = char
          j = i + 1
          closed = false
          while j < text.size
            if text[j] == '\\' && j + 1 < text.size
              j += 2
              next
            end
            if text[j] == quote
              closed = true
              break
            end
            j += 1
          end
          if closed
            (j - i + 1).times { io << ' ' }
            i = j + 1
          else
            io << char
            i += 1
          end
        end
      end
    end

    # Public entry to the strict-undefined check substitute(strict: true)
    # runs before evaluating a whole `{{ }}` span - for callers that
    # evaluate a span STRUCTURALLY instead of through #substitute (the
    # set_fact native-typing path), so the evaluation happens once and the
    # strict-undefined failure still fires exactly as it would have.
    def check_strict_undefined(inner : String) : Nil
      with_re_rendered_value(inner) do
        raise_if_strict_undefined(inner)
      end
    end

    # Whether *inner* carries a Jinja inline conditional expression
    # (`a if c else b`, `a if c`) anywhere, quotes excluded. Jinja's
    # compiler pushes a SOFT frame for a CondExpr's condition and both
    # arms (jinja2/compiler.py's visit_CondExpr), which defers every
    # filter/test name resolution inside it to runtime - so an
    # unresolvable name there only fails the task when the selected arm
    # actually renders. Everywhere else in a `{{ }}` span the compiler
    # resolves names up front and fails the task immediately
    # (live-verified vs 2.21.6).
    private def inline_conditional_expression?(inner : String) : Bool
      regions = quoted_string_regions(inner)
      i = 0
      while i < inner.size
        if (region = regions.find { |(start, stop)| i >= start && i < stop })
          i = region[1]
          next
        end
        if inner[i] == 'i' && inner[i, 2]? == "if"
          before = i > 0 ? inner[i - 1] : ' '
          after = i + 2 < inner.size ? inner[i + 2] : ' '
          return true unless identifier_char?(before) || identifier_char?(after)
        end
        i += 1
      end
      false
    end

    private def identifier_char?(char : Char) : Bool
      char.letter? || char.number? || char == '_'
    end

    # Span bodies already known to compile, mapped to the form to evaluate.
    @@compiled_spans = {} of String => String

    # Jinja compiles a `{{ }}` span before evaluating any of it, so a
    # malformed one fails however lenient the evaluation would be. Returns the
    # expression to evaluate: a print statement also takes a bare tuple
    # (`{{ a, b }}`), which the expression evaluators do not. It goes to them
    # as a list, which is what real's finalization makes of it.
    def self.compile_span(inner : String, reject : Bool = true) : String
      if cached = @@compiled_spans[inner]?
        return cached
      end
      evaluated = inner
      begin
        options = KrikriJinja::LexerOptions.new(verbatim_expression_strings: true)
        node = KrikriJinja::Parser.parse("{{#{inner}}}", options).body.first?
        if inner.includes?(',') && node.is_a?(KrikriJinja::Nodes::OutputNode) && node.expr.is_a?(KrikriJinja::Nodes::TupleExprNode)
          begin
            KrikriJinja.parse_expression(inner.strip, options)
          rescue KrikriJinja::TemplateError
            evaluated = "[#{inner.strip}]"
          end
        end
      rescue e : KrikriJinja::TemplateError
        if e.kind.syntax?
          raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(e.raw_message)) if reject
          return inner
        end
      end
      @@compiled_spans[inner] = evaluated
    end

    # strict: helper - raises UndefinedVariableError when *inner* (a single
    # `{{ }}` span's full content, already stripped) is a BARE variable
    # reference (see REGEX_BARE_VAR_REF) that resolves to nothing. Any
    # other shape (filters, operators, function calls, literals) is left
    # alone regardless of strict: - see UndefinedVariableError's own
    # comment for why that's deliberate, not a gap in this check.
    private def raise_if_strict_undefined(inner : String) : Nil
      # Jinja COMPILES the whole template before evaluating any of it, so
      # an unresolvable filter/test name is fatal even in a clause the
      # evaluation's own `and`/`or` short-circuiting never reaches - and it
      # wins over an undefined name in the same expression, since the
      # compile happens first (live-verified vs 2.21.6: gcoop-libre.ssh's
      # `ansible_distribution == 'Debian' and ansible_distribution_version
      # | version_compare('8', '<')`, a filter removed from ansible-core,
      # fails the set_fact on every distribution). Jinja's compiler does
      # NOT resolve names under an inline conditional expression's soft
      # frame, though, so those stay runtime failures (`'a' | nogone if
      # cond else 'b'` passes while cond is false, live-verified).
      unless inline_conditional_expression?(inner)
        ConditionalEvaluator.validate_compile_time_names(inner, @vars)
      end
      if ConditionalEvaluator.chained_is_test?(inner)
        raise VariableSubstitutor::UnknownTestError.new("You cannot chain multiple tests with is")
      end
      # Jinja compiles the span before evaluating it: a malformed
      # expression (`1 +`, an empty `{{ }}`) is a template SYNTAX error
      # even when the lenient hand-rolled evaluator would otherwise fall
      # through (or crash on an empty operand). Let the engine parser
      # reject it. Compiled as a print statement, not a bare expression, for
      # the wording and character offsets real reports (OT-001).
      self.class.compile_span(" #{inner} ")
      unless inner.matches?(REGEX_BARE_VAR_REF)
        # Not a bare reference - but a filter chain STARTING from an
        # undefined bare reference is just as strictly fatal in
        # Ansible as the bare reference itself (see
        # Krikri.undefined_filter_chain_source).
        if undefined_name = Krikri.undefined_filter_chain_source(inner, @vars)
          # `undefined | mandatory(...)` never reaches the filter in
          # Ansible either - but there the UNDEFINED value flows into the
          # mandatory FILTER PLUGIN, which fails the task with Ansible's own
          # wrapper ("The filter plugin 'ansible.builtin.mandatory'
          # failed: <message>"), not the plain undefined-variable error
          # (live-verified vs 2.19.11).
          if Krikri.chain_first_filter?(inner, "mandatory")
            raise Krikri.mandatory_filter_error(inner, @vars)
          end
          raise Krikri.strict_undefined_error(undefined_name, @vars, decode: false)
        end
        # A chained-subscript/dot expression whose actual lookup would
        # fail - `pkg_upgrade_update_cmds[ansible_distribution_major_
        # version]["update"]` is the canonical case (round 194's
        # andrewrothstein.pkg-upgrade on Rocky 9.6: the role's vars/RedHat.
        # yml only has keys for ansible_distribution_major_version 7
        # and 8, so the second subscript misses, the whole expression
        # resolves to nil, and on Ansible the `when: ... is defined`
        # check evaluates False - so the task is SKIPPED, never run).
        # REGEX_BARE_VAR_REF deliberately rejects unquoted identifiers
        # inside the brackets (only `-?\d+` and `'...'`/`"..."` literal
        # keys are recognized as a bare ref) precisely to keep a
        # `dict[dynamic_var]` lookup from being misread as a flat
        # `dict.dynamic_var` reference, but the *strict* path here needs
        # to actually attempt the resolution rather than skip it. The
        # leading `[A-Za-z_]` requirement on the first character rules
        # out Jinja LITERAL expressions (list literals `['docker']` and
        # dict literals `{'a': 1}` both start with `[` and aren't
        # variable references at all - robertdebock.docker's own
        # `docker_pip_packages: "{{ ['docker'] }}"` would otherwise hit
        # this branch and the lookup would fail and the whole list
        # literal would be misreported as undefined).
        #
        # VariableLookup.resolve cannot answer this shape (its nested-
        # dynamic-key limit returns nil for `_docker_pip_packages[
        # ansible_facts['os_family']]`), and re-calling substitute_impl on
        # the inner would recurse unboundedly through strict probes. Use
        # ExpressionEvaluator's lenient path instead and check whether the
        # result is the undefined sentinel. For pkg-upgrade's
        # `pkg_upgrade_update_cmds[ansible_distribution_major_version]
        # ["update"]` on Rocky 9, ansible_distribution_major_version
        # resolves to "9", the dict lookup misses, and the inner-most
        # fallback renders the bare-name "undefined" - the whole
        # expression's text is therefore the 9-character string
        # "undefined". For docker's
        # `_docker_pip_packages[ansible_facts['os_family']]` on Debian,
        # every level resolves, the final value is the list ["docker"],
        # and ExpressionEvaluator's stringify returns its real text.
        # A conditional (`user_group.base if user_group is defined else
        # user_name`) is not an access chain: ansible only reads the arm
        # its guard selects, so the root of the access arm must not be
        # blamed when the guard routes around it (issue #210 - ansible
        # reports the else arm's undefined name, 'user_name', in its task-name
        # warning too, live-verified vs 2.21.6).
        if inner.matches?(/\A[A-Za-z_]/) &&
           (inner.includes?('.') || inner.includes?('[')) &&
           !inner.includes?('(') && !inner.includes?('|') &&
           !inner.matches?(/\s(if|else)\s/) &&
           self.class.with_strict_span { Krikri.expression_resolves_to_undefined?(inner, @vars) }
          raise Krikri.strict_undefined_error(inner, @vars, decode: false)
        end
        # Same strictness for an undefined root that is immediately
        # ACCESSED - `root.split(':') | map(...) | list` (round 0.9.879,
        # wcm_io_devops.conga_host_facts) where the source itself has
        # parens, so undefined_filter_chain_source's bare-ref requirement
        # never matched, and parens/pipes also rule the chained-subscript
        # branch above out. Deliberately LAST: where both probes apply (a
        # plain `root.attr`/`root[...]` chain with no parens/pipes), the
        # chained-subscript branch's message is the more specific one (it
        # names the whole expression or the dict-attribute miss, not just
        # the root). See undefined_access_chain_source's own comment.
        # BUT an undefined-tolerant first filter (`root.attr | default(x)`)
        # consumes the undefined exactly as the plain filter-chain probe
        # above already honors - Stouts.openvpn's own `{{ ansible_lsb.
        # codename | default(omit) }}` (ansible_lsb absent on hosts without
        # lsb-release, verified live against ansible-core 2.19.4: renders
        # to the omit marker, never raises) - so the access-chain probe
        # must not re-flag what the tolerant-filter rule already forgave.
        # Not for a conditional (see the dotted-chain probe above): its
        # leading `root.attr` is only one arm, and ansible reports whichever
        # arm the guard reads, so the root must not be blamed up front.
        if !ConditionalEvaluator.whole_condition_is_defined_test?(inner) &&
           !inner.matches?(/\s(if|else)\s/) && (undefined_name = Krikri.undefined_access_chain_source(inner, @vars))
          raise Krikri.strict_undefined_error(undefined_name, @vars, decode: false) unless Krikri.undefined_tolerant_first_filter?(inner)
        end
        # A filter chain's head inside its own parens - `(r.content |
        # from_json).tag_name` - starts with `(` and so escapes every probe
        # above (the access-chain probe wants a leading identifier, and
        # split_chain sees no top-level pipe), leaving the miss to surface
        # as the first filter's own input error instead of Ansible's
        # dict-attribute wording. Not for a conditional: only the selected
        # arm is evaluated, so a miss in the other arm must stay silent.
        if !inner.matches?(/\s(if|else)\s/) &&
           (miss = Krikri.parenthesized_filter_chain_miss(inner, @vars))
          raise UndefinedVariableError.new(Krikri.dict_attribute_miss_message(miss, Krikri.miss_type), miss, true)
        end
        # Issue #101 (round-confirmed vs ansible-core 2.19): indexing PAST
        # THE END of a list a method call produced (`s.split(':')[1]` with
        # s="a", or a registered result's `r.stdout.split(':')[1]`) fails
        # real arg finalization with "object of type 'list' has no
        # attribute 1" - but every earlier probe here passes that shape by
        # (a defined root means undefined_access_chain_source returns nil,
        # and the parens rule the chained-subscript and bare-ref branches
        # out), so the expression silently rendered the "undefined"
        # sentinel and the task succeeded. The bare-ref branch below owns
        # this wording for bare shapes; this is the same probe, run before
        # the non-bare early-return for the shapes only it can see. Its own
        # guards keep everything else exactly as lenient as today: a
        # `| default(...)` after the index is not a TRAILING bracket, so it
        # never reaches the check (Ansible answers that leniently too), and
        # a side-effecting lookup(...)/query(...) base is never evaluated a
        # second time.
        if msg = Krikri.bracket_index_failure_message(inner, @vars, decode: false)
          raise UndefinedVariableError.new(msg)
        end
        # A scalar subscript miss NESTED inside the expression (a dict
        # literal key inside a filter argument, a comparison operand) is
        # invisible to every probe above: it is no plain chain, and the
        # engine's scalar branches return a hintless undefined that the
        # strict probe never raises on - so the miss silently rendered as
        # the "\0u" key marker instead of failing the arg (issue #2330).
        if msg = Krikri.nested_quoted_key_miss_message(inner, @vars)
          raise UndefinedVariableError.new(msg)
        end
        # Every other shape (literals, function calls, operators,
        # filter chains whose source is defined, ...) is left alone
        # regardless of strict: - see UndefinedVariableError's own
        # comment for why that's deliberate, not a gap in this check.
        return
      end
      # `omit` is Ansible's magic bareword for "drop this parameter
      # entirely", not a variable anyone ever sets - so a bare
      # `{{ omit }}` looked undefined to this check and FAILED the task,
      # where Ansible renders it (to empty text mid-string, or to a
      # dropped parameter when it is the whole value). Verified against
      # ansible-core 2.19.4: `msg: "[{{ omit }}]"` prints "[]".
      return if inner == "omit"
      # `undef` is a Jinja GLOBAL FUNCTION (see NON_VAR_ROOT_NAMES and
      # krikri_jinja_filters.cr's registration), so a bare `{{ undef }}` is
      # not an undefined name: real hands the function object to the
      # render's finalization, which refuses to store it (issue #2815,
      # live-verified vs 2.21.6). Only the BARE name is this shape -
      # `undef(hint=...)` calls it (the hint's own failure owns that one)
      # and `undef | string` prints its repr, both left to the evaluator.
      if inner == "undef"
        error = UndefinedVariableError.new("Error rendering template: Type 'function' is unsupported for variable storage.")
        error.storage_refusal_repr = Krikri::UndefFunction::REPR
        raise error
      end
      # Same carve-out class for the Jinja2 boolean/null literals: a
      # bare `{{ none }}` is a real value (Python None), not an
      # undefined variable name - see JINJA_LITERAL_BAREWORDS
      # (round 952063).
      return if JINJA_LITERAL_BAREWORDS.includes?(inner)
      return if Krikri.python_method_read?(inner, @vars)
      resolved = VariableSubstitutor::VariableLookup.new(@vars).resolve(inner)
      unless resolved
        # Round 812045 (pluggero.bibata_cursor): a bracket index that
        # landed on Python None or ran past the end of a real list has
        # Ansible's own distinct failure wording (live-verified
        # against ansible-core 2.19.11) - prefer it over the generic
        # "'x' is undefined" whenever the miss is one this probe can pin
        # down. nil (undefined base, non-integer index, dict miss) falls
        # back to the generic message exactly as before.
        failure = Krikri.strict_undefined_failure(inner, @vars, decode: false)
        raise UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
      end
      # Resolved-value carve-out (same gap as the re-pass gate
      # in #re_template_resolved_value): for a name published as
      # execution-resolved, the stored text is verbatim content, not a
      # template level - probing it for an innermost undefined name
      # ("strictness following the chain") is exactly the re-scan
      # ansible-core never does on a resolved fact/module result.
      return if VarSubstitutor.resolved_var_name?(@host_name, inner.split(/[\.\[]/, 2)[0])
      raise_if_nested_value_undefined(resolved, inner)
    end

    # A resolved value that is ITSELF unrendered `{{ }}` text (a role
    # default computed from another variable - `phpmyadmin_mysql_
    # password: "{{ mysql_root_password }}"`, buluma.phpmyadmin's own
    # defaults/main.yml) is only as defined as whatever it bottoms out
    # at. Ansible templates recursively and reports the INNERMOST
    # missing name ("'mysql_root_password' is undefined", pointing at
    # the defaults file, not at the task's own `{{ phpmyadmin_mysql_
    # password }}`), because its Jinja2 rendering is one strict pass
    # over the whole chain rather than a lenient inner render feeding a
    # strict outer one.
    #
    # Without this, the outer check above saw a perfectly real @vars
    # entry, passed, and the inner re-render (JinjaRenderer#rerender_
    # nested_templates -> #substitute, LENIENT) collapsed the missing
    # innermost name to this codebase's literal "undefined" sentinel
    # text - baked in as if it were legitimate content, so the task
    # succeeded with the string "undefined" as, in that role's case,
    # phpMyAdmin's real MySQL password. The leniency itself is correct
    # and load-bearing everywhere else (`default()`, `is defined`, an
    # ordinarily-unset variable); what was wrong is that the STRICT
    # caller's strictness stopped at the first level instead of
    # following the chain.
    #
    # Recursion is via #substitute's own `strict:` path (not a
    # hand-rolled walk), so every shape it already handles - a partial
    # string `prefix-{{ x }}-suffix`, several spans in one value, a
    # chain several levels deep - is covered here identically, and its
    # existing depth guards bound the recursion.
    private def raise_if_nested_value_undefined(value : JSON::Any, name : String? = nil) : Nil
      self.class.with_suppressed_result_taint do
        raise_if_nested_value_undefined_body(value, name)
      end
    end

    private def raise_if_nested_value_undefined_body(value : JSON::Any, name : String? = nil) : Nil
      raw = value.raw
      return unless raw.is_a?(String) && raw.includes?("{{")
      # An `!unsafe`-tagged value or final rendered output is verbatim
      # content, definitionally defined - the strict probe here RENDERS it
      # (executing any lookup inside), which is exactly what the tag exists
      # to prevent.
      return if name ? VarSubstitutor.verbatim_var?(@vars, name, raw) : UnsafeValues.verbatim?(raw)
      # Whole-single-span scalars are probed through the memoized
      # structured evaluation instead of a second strict render - see
      # #substitute's memo comment (a side-effecting lookup in the value
      # must not run once per probe). A memo hit from an earlier reference
      # in the same operation answers the probe for free, and a successful
      # SCALAR result proves the value resolves (no nested undefined to
      # chase). Anything else - container results, nil/failed structured
      # evaluations, multi-span or block-tag text - falls through to the
      # original strict render below, unchanged.
      return if (memo = self.class.span_memo) && memo.has_key?(self.class.span_memo_key(@vars, raw))
      if (structured = VariableSubstitutor::Rerender.whole_span_structured(@vars, raw)) && structured_scalar?(structured)
        return
      end
      self.class.with_stored_value_render { substitute_impl(raw, true) }
    end

    private def structured_scalar?(value : JSON::Any) : Bool
      case value.raw
      when String, Int64, Float64, Bool, Nil
        true
      else
        false
      end
    end

    # Public form of the same probe, for the Jinja engine-context conversion
    # side (`JinjaRenderer.convert_var`) - see its call site for why
    # that path needs to ASK rather than raise: it hands the answer to
    # the Jinja engine as a real `Undefined`, whose own `default()`/`is defined`
    # semantics are what a lenient caller wants, instead of failing a
    # task the lenient caller never wanted failed.
    def unresolvable_template?(raw : String) : Bool
      return false unless raw.includes?("{{")
      memo_key = "#{@vars.object_id}\u0000#{@host_name}\u0000#{self.class.strict_span_active?}\u0000#{self.class.deferred_walk_active?}\u0000#{self.class.marker_eval_active?}\u0000#{raw}"
      memo = self.class.unresolvable_memo
      if memo && memo.has_key?(memo_key)
        return memo[memo_key]
      end
      verdict = self.class.with_suppressed_result_taint do
        self.class.with_deferred_leaf_scope(raw) do
          self.class.with_deferred_walk { unresolvable_template_verdict?(raw) }
        end
      end
      memo[memo_key] = verdict if memo
      verdict
    end

    # The trial render behind #unresolvable_template?, run inside its
    # deferred-leaf window (see #with_deferred_walk).
    private def unresolvable_template_verdict?(raw : String) : Bool
      # Same memoized-structured short-circuit as
      # #raise_if_nested_value_undefined: a memo hit (or a successful
      # scalar structured evaluation) proves the template resolves, and
      # anything else keeps the original strict render probe below so no
      # failure mode changes shape. Without this, preparing a var for the
      # engine's scope rendered the whole value once here and again in the
      # re-render - two runs of a side-effecting lookup where Ansible
      # runs one.
      return false if (memo = self.class.span_memo) && memo.has_key?(self.class.span_memo_key(@vars, raw))
      if evaluation = VariableSubstitutor::Rerender.whole_span_result(@vars, raw)
        unless evaluation.boxed.try(&.raw).is_a?(KrikriJinja::CondExprUndefined)
          return true if evaluation.undefined
          return false if structured_scalar?(evaluation.json)
        end
      end
      self.class.with_stored_value_render { substitute_impl(raw, true) }
      false
    rescue e : Krikri::LookupPluginError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | Krikri::FilterPluginError | Krikri::TestPluginError
      VariableSubstitutor::Rerender.re_raise_recursion(e)
      # A variable whose own template fails a plugin is still "defined" for
      # the undefined verdict; the read that consumes it raises the plugin's
      # own failure.
      false
    rescue e : UndefinedVariableError
      # Inside a strict templating operation the SPECIFIC failure must
      # propagate: a consumed missing attribute (`{{ d.missing == 'x' }}`
      # as a task-var value, read from a module arg) raises ansible's
      # attribute-shaped error at the use site - not a demoted "'v' is
      # undefined" for the variable that merely holds the template text
      # (live-verified matrix vs 2.19.11). Outside a strict span the
      # historical lenient verdict (var reads as undefined) stands.
      #
      # ansible-core 2.19.11 (live-verified) also tolerates a var whose
      # own plain `{{ }}` template bottoms out at a missing dict key
      # (`wb: "{{ wal['x86_64'] }}"` with no such key) when the consumer
      # only guards it (`wb | default(...)`, `wb is defined`): there the
      # miss flows OUT of the value unconsumed and the consumer decides -
      # so demote to undefined instead of raising. A genuine consumption
      # still fails with the innermost attribute wording, recovered from
      # the demoted "'wb' is undefined" by Krikri.chain_failure_failure.
      # Only demote when that chain can recover the wording (no block
      # tags, not unsafe text); anything else keeps the direct raise.
      if VarSubstitutor.strict_span_active? && e.attribute_miss?
        return true if raw.includes?("{{") && !raw.includes?("{%") && !raw.includes?("{#") && !UnsafeValues.verbatim?(raw)
        raise e
      end
      true
    end

    # The raising twin of #unresolvable_template?: renders *raw* (known to
    # contain Jinja markers) the way a strict caller - a task-level `when:`/
    # `assert:` - needs it rendered, raising UndefinedVariableError with
    # Ansible's INNERMOST-missing-name message ("'system_user' is undefined",
    # not the outer variable that merely holds the template text) when the
    # value bottoms out at a name set nowhere. Everything
    # substitute_impl(raw, true) already tolerates - `default()`,
    # `| d(...)`, `omit`, Jinja keywords, tolerant nested chains - stays
    # tolerated here, because the strictness is substitute_impl's own.
    def strict_render(raw : String) : String
      substitute_impl(raw, true)
    end

    SPAN_HEAD_REFERENCE_SHAPE = /\A[A-Za-z_][A-Za-z0-9_.\[\]"']*\z/

    # The filter-chain head of a span's expression when it has the plain
    # variable-reference shape, or nil.
    private def span_head_reference(span : String) : String?
      expr = span.strip
      expr = expr.split("|").first.strip if expr.includes?("|")
      expr if expr.matches?(SPAN_HEAD_REFERENCE_SHAPE)
    end

    # Whether the span's resolved value's own raw text (any string leaf,
    # containers included) references an execution-resolved (unsafe) root
    # identifier - see the span-gate comment in #substitute_impl_guarded.
    private def resolved_span_references_unsafe?(span : String) : Bool
      expr = span_head_reference(span) || return false
      resolved = VariableSubstitutor::VariableLookup.new(@vars).resolve(expr) || return false
      return true if resolved_value_has_unsafe_leaf?(resolved)
      referenced = Set(String).new
      collect_identifiers(resolved.raw, referenced)
      referenced.any? { |name| VarSubstitutor.resolved_var_name?(@host_name, name) }
    end

    # Whether any STRING leaf anywhere inside a resolved container value
    # is itself a registered hostile text. The exact-text registry holds
    # the leaves of an execution result, so a list/dict OF hostile strings
    # is tainted even though no single registry entry equals the whole
    # container - without this structural walk the span re-render gate
    # only ever saw the container's stringified form, whose exact text is
    # a member nowhere, and re-rendered hostile leaves as template text.
    private def resolved_value_has_unsafe_leaf?(value : JSON::Any) : Bool
      case raw = value.raw
      when String
        UnsafeValues.verbatim?(raw)
      when Array
        raw.any? { |element| resolved_value_has_unsafe_leaf?(element) }
      when Hash
        raw.each_value.any? { |element| resolved_value_has_unsafe_leaf?(element) }
      else
        false
      end
    end

    private def collect_identifiers(raw, found : Set(String)) : Nil
      case raw
      when String
        raw.scan(/[A-Za-z_][A-Za-z0-9_]*/).each { |match| found.add(match[0]) }
      when Array
        raw.each { |element| collect_identifiers(element, found) }
      when Hash
        raw.each_value { |element| collect_identifiers(element, found) }
      end
    end

    # Whether THIS mustache span (already stripped of its `{{ }}`) resolves,
    # via a variable lookup, to a raw value that is itself a template
    # (contains `{{`/`{%`/`{#`). Narrow on purpose: only bare/dotted/bracketed
    # refs and simple `x | filter` chains whose head is such a ref; literal
    # brace text stays verbatim. Called per span, never as a whole-text gate.
    # Returns the resolved raw value, or nil when the span shape/resolve
    # rules do not apply.
    private def re_template_resolved_value(span : String) : JSON::Any?
      expr = span_head_reference(span) || return nil
      # Resolved-value carve-out: a name published by
      # build_vars_context as execution-resolved (register:/set_fact:)
      # never counts as "raw value is itself a template" no matter
      # what its stored text looks like - ansible-core tags
      # such values resolved and passes them through verbatim,
      # while the content check below re-scanned the stored brace
      # text as another template level and died on the inner
      # never-defined name.
      return nil if VarSubstitutor.resolved_var_name?(@host_name, expr.split(/[\.\[]/, 2)[0])
      if v = VariableSubstitutor::VariableLookup.new(@vars).resolve(expr)
        # A value already recorded as rendered output (or !unsafe/execution
        # data) under this binding is final data, never another template
        # level to recurse into.
        if (text = v.as_s?) && VarSubstitutor.verbatim_value?(@vars, expr, text)
          return nil
        end
        # Oefenweb.apt (round 195): `name: "{{ apt_dependencies }}"`
        # where the var is a LIST of template strings (each element
        # like `{{ cond | ternary('python-apt', 'python3-apt') }}`).
        # Ansible templates the list elements when the
        # variable itself resolves; the old String-only check
        # never entered the re-pass, the list rendered with its
        # inner templates still literal, and apt tried to install
        # a package literally named "[{{ (ansible_facts['distribution'] =".
        return v if contains_rerenderable_template?(v.raw, expr)
      end
      nil
    end

    # Whether the value still carries template text, skipping string leaves
    # already inert under *expr*'s binding (final rendered output,
    # !unsafe/execution data): a container holding only such leaves has no
    # template level left to recurse into.
    private def contains_rerenderable_template?(value : JSON::Any::Type, expr : String, depth : Int32 = 0) : Bool
      return false if depth > 5
      case v = value
      when String
        (Krikri.templated_text?(v)) &&
          !VarSubstitutor.verbatim_value?(@vars, expr, v)
      when Array(JSON::Any)
        v.any? { |item| contains_rerenderable_template?(item.raw, expr, depth + 1) }
      when Hash(String, JSON::Any)
        v.each_value.any? { |item| contains_rerenderable_template?(item.raw, expr, depth + 1) }
      else
        false
      end
    end

    # The expression inside a whole `{{ ... }}` span for evaluation.
    # Ansible's Jinja lexer reads a `-` flush against the delimiters as a
    # whitespace-control marker, not an operator: `{{- a + b -}}` evaluates
    # `a + b`. Slicing the delimiters off the raw text left a trailing `-`
    # as a dangling binary operator and a leading `-` as unary negation
    # (andrewrothstein.stunnel, issue #3044). A `-` separated by whitespace
    # (`{{ -x }}`) stays part of the expression.
    def self.whole_span_expression(raw : String) : String
      inner, _, _ = apply_trim_markers(raw.strip[2..-3])
      if inner.includes?(',')
        begin
          return compile_span(" #{inner.strip} ").strip
        rescue VariableSubstitutor::TemplateSyntaxError
          # The evaluation that follows words the failure.
        end
      end
      inner.strip
    end

    def self.apply_trim_markers(inner : String) : {String, Bool, Bool}
      # Jinja2's trim markers are ADJACENT to the tag delimiters - the
      # `-` must be the very first/last character of the tag body
      # (`{{- expr }}`/`{{ expr -}}`). A `-` after intervening
      # whitespace (`{{ - expr }}`, `{{ -n < 0 }}`) is a unary minus, and
      # treating it as a trim marker both ate the operand's sign
      # (`{{ -n }}` rendered "5", not "-5") and stripped the literal
      # text before the span (`" => {{ -m < 0 }}"` lost its trailing
      # space), since that is what a trim marker means.
      lstrip_marker = inner.starts_with?('-')
      rstrip_marker = inner.ends_with?('-')
      inner = inner.lstrip.lchop('-') if lstrip_marker
      inner = inner.rstrip.rchop('-') if rstrip_marker
      {inner, lstrip_marker, rstrip_marker}
    end

    private def trim_builder_tail(result : String::Builder) : String::Builder
      buffered = result.to_s
      trimmed = buffered.rstrip
      trimmed_builder = String::Builder.new
      trimmed_builder << trimmed
      trimmed_builder
    end

    private def skip_leading_whitespace(text : String, from : Int32) : Int32
      j = from
      n = text.size
      while j < n && text[j].ascii_whitespace?
        j += 1
      end
      j
    end

    # Finds each `{{ ... }}` span in *text* and replaces it with the
    # block's return value, tracking brace depth (and quotes) inside the
    # expression so a literal `{}`/`{a: 1}` dict argument (e.g.
    # `default({})`, `combine({})`) is not mistaken for the span's own
    # closing `}}`.
    private def expand_mustache_spans(text : String, & : String -> String) : String
      result = String::Builder.new
      i = 0
      n = text.size
      while i < n
        if i + 1 < n && text[i] == '{' && text[i + 1] == '{'
          close_at = find_mustache_close(text, i + 2)
          if close_at
            inner = text[(i + 2)...close_at]
            # A `{{ expr -}}`/`{{- expr }}` whitespace-trim marker (real,
            # valid Jinja2 syntax on an expression tag, not just a block
            # tag) - this plain mustache-only scanner originally had no
            # concept of trim markers at all, so a leading/trailing "-"
            # was passed straight into the expression body (`'x'-`
            # instead of `'x'`), corrupting it into a dangling
            # arithmetic operator that resolved to "undefined". Stripping
            # the marker character here fixes the corrupted expression;
            # the surrounding-whitespace TRIM EFFECT the marker also
            # implies is applied below, once the marker's presence is
            # known.
            inner, lstrip_marker, rstrip_marker = self.class.apply_trim_markers(inner)

            # `{{- expr }}`: strip trailing whitespace already written to
            # the builder (Jinja2 strips back to, and including, the
            # preceding newline). Found via andrewrothstein.temurin's own
            # multi-line `|-` YAML block scalar building a download
            # filename out of `{{ part -}}` / `_{{ part -}}` spans, one
            # per line, relying on the trim markers to collapse the
            # block's own line breaks into a single-line string - without
            # this, every line break survived into the literal filename/
            # URL, breaking the download outright.
            result = trim_builder_tail(result) if lstrip_marker

            begin
              inner = self.class.compile_span(inner, reject: false)
              rendered = yield inner
            rescue e
              # Deliberate catch-all re-raise: provenance is attached to
              # every failure before it continues unchanged.
              # Provenance for ansible's nested finalization stanza: the
              # container-level "caused by" link points at the failing
              # entry's value token, which this text locates in the
              # task's own source (issue #803).
              self.class.record_failing_span(inner)
              e.span = inner if e.is_a?(TemplatedOriginSpan)
              raise e
            end
            result << rendered

            # `{{ expr -}}`: skip leading whitespace (through the next
            # newline) in the literal text immediately following the
            # closing `}}`, matching Jinja2's own `-%}`/`-}}` behavior.
            if rstrip_marker
              i = skip_leading_whitespace(text, close_at + 2)
              next
            end

            i = close_at + 2
            next
          else
            # A `{{` with no closing `}}` anywhere after it, or one whose
            # would-be body hits a stray single `}` first (`{{ var }`,
            # kostiantyn-nemchenko.patroni's own round-72000 default
            # `postgresql_apt_filename: "{{ __postgresql_apt_filename }"`
            # with a missing brace). ansible-core's Jinja2 hard-errors
            # on both shapes and stops the play right there; this scanner
            # used to copy the malformed text through verbatim and keep
            # going, masking the divergence point the way the doc's open
            # gap describes. Same scan state (quotes + nested-brace
            # depth) as the successful path, so a dict-literal body like
            # `{{ {"a": 1} }}` still parses as a valid span, and the two
            # Jinja2 messages are distinguished the way Jinja2
            # itself does (a stray `}` vs. end of template with no
            # closer at all).
            raise VariableSubstitutor::TemplateSyntaxError.new(malformed_mustache_message(text))
          end
        end
        result << text[i]
        i += 1
      end
      result.to_s
    end

    # Scans from *start* (just past the opening `{{`) for the `}}` that
    # closes this expression, treating any `{`/`}` that appears inside a
    # quoted string or inside a balanced `{...}` sub-expression as part of
    # the expression body rather than the terminator. Returns the index of
    # the first `}` of the closing `}}`, or nil if none is found.
    private def find_mustache_close(text : String, start : Int32) : Int32?
      state = MustacheScanState.new
      j = start
      n = text.size
      while j < n
        return j if state.closes_at?(text, j)
        j += 1
      end
      nil
    end

    # The failure for a `{{` span with no closer: the engine compiles the
    # whole text and names what Jinja would (an unterminated string, a stray
    # `}`, the end of the template).
    private def malformed_mustache_message(text : String) : String
      detail = "unexpected end of template, expected 'end of print statement'."
      begin
        KrikriJinja::Parser.parse(text, KrikriJinja::LexerOptions.new(trim_blocks: true, verbatim_expression_strings: true))
      rescue e : KrikriJinja::TemplateError
        detail = e.raw_message if e.kind.syntax?
      end
      TemplateSyntaxErrorText.wrap(detail)
    end

    # Per-character scan state for #find_mustache_close - split out so the
    # scanning loop itself stays a single branch, and the "is this `}` the
    # real close, an inner literal `}`, or the start of a nested `{...}`"
    # decision lives in one place. A `struct` (not `class`) keeps it on the
    # stack in #find_mustache_close's caller frame instead of allocating per
    # call. The mutating methods work because #find_mustache_close holds
    # `state` as a local variable (not a temporary).
    private struct MustacheScanState
      property depth = 0
      property quote : Char? = nil
      property? escaped = false
      property? outside_escaped = false

      def closes_at?(text : String, j : Int32) : Bool
        char = text[j]
        if q = quote
          if escaped?
            self.escaped = false
          elsif char == '\\'
            self.escaped = true
          elsif char == q
            self.quote = nil
          end
          return false
        end

        if outside_escaped?
          self.outside_escaped = false
          return false
        end

        case char
        when '\\'
          # A backslash-escaped quote OUTSIDE any string literal is
          # literal data, not a string opener - the scanner must consume
          # the pair. Without this, the JSON wire encoding of a Hash/list
          # task param (parse-time `to_json` escapes every inner quote to
          # `\"`, so a nested template arg's `default("")` reaches this
          # scanner as `default(\"\")`) opened a phantom quote that
          # swallowed the span's real `}}` and failed the whole value
          # with "Syntax error in template: unexpected '}'"
          # (xolyu.mariadb round-1300026: "Define mariadb_version.").
          # Real ansible never re-scans a dict as mustache text - it
          # templates the leaves natively - and Jinja2's own lexer treats
          # `\"` inside a literal the same way this now does.
          if j + 1 < text.size && (text[j + 1] == '\'' || text[j + 1] == '"')
            self.outside_escaped = true
          end
          false
        when '\'', '"'
          self.quote = char
          false
        when '{'
          self.depth += 1
          false
        when '}'
          brace_closes?(text, j)
        else
          false
        end
      end

      private def brace_closes?(text : String, j : Int32) : Bool
        if depth > 0
          self.depth -= 1
          false
        else
          j + 1 < text.size && text[j + 1] == '}'
        end
      end
    end

    def set_variable(name : String, value : String | JSON::Any) : Nil
      ensure_owned!
      @vars[name] = value.is_a?(JSON::Any) ? value : JSON::Any.new(value)
      # Invalidate rather than eagerly rebuild - same semantics, and the
      # next `substitute` rebuilds only whichever component it actually
      # needs. Nulling the renderer is what drops its memoized
      # JSON::Any -> KrikriJinja::AnyValue conversion of the old variable set,
      # so this must stay in step with JinjaRenderer's @template_vars.
      @evaluator = nil
      @renderer = nil
    end
  end
end
