require "./templated_origin_span"
require "../timing_profile"
require "../unsafe_values"
require "json"
require "../variable_substitutor"
require "../python_filter_runner"
require "../python_lookup_runner"
require "../jinja_host_context"
require "../template_search_path_loader"
require "../engine_plugin_argument_error"
require "./jinja_var_resolver"
require "./omit_value"
require "../krikri_jinja_filters"
require "../unknown_filter"
require "../ansible_value_tags"
require "../lookup_replay"
require "../param_sentinels"
require "../jinja_datetime"

module Krikri
  # A container member whose own template bottoms out at an unset name
  # (the lazy container walk's deferral, issue #422). Ansible renders the
  # member strictly at the read, so `is defined`/`default()` see undefined
  # and any consumer raises the leaf's own missing-name hint; containers
  # still carrying an UNREAD member convert it back to its raw template
  # text when stored into JSON, preserving the lazy-container behavior the
  # rest of the pipeline relies on (issue #3075).
  class DeferredUndefined < KrikriJinja::StrictUndefined
    getter raw_template : String
    getter blamed_name : String?

    def initialize(@raw_template : String, hint : String, @blamed_name : String? = nil)
      super(nil, chainable: true)
      self.hint = hint
    end
  end

  # Debug `var:`'s replacing-marker mode hands undefined container leaves to
  # the engine as this strict marker (not DeferredUndefined, whose
  # stringifying-filter guard would hard-fail) so consuming filters trip a
  # normal strict-undefined error that becomes the inline marker, while
  # untouched leaves stay structural. Carries the leaf Origin for the
  # warning block.
  class MarkerUndefined < KrikriJinja::StrictUndefined
    getter raw_template : String
    getter blamed_name : String?
    getter origin : String?

    def initialize(@raw_template : String, hint : String, @blamed_name : String? = nil, @origin : String? = nil)
      super(nil, chainable: true)
      self.hint = hint
    end
  end

  module VariableSubstitutor
    # Renders and evaluates task-param Jinja (`{{ }}` and `{% %}`) on the
    # shared krikri-jinja engine, against a lazily prepared variable scope
    # (JinjaVarResolver).
    class JinjaRenderer
      @vars : Hash(String, JSON::Any)
      # When true, string-literal escapes are decoded (vanilla Jinja
      # semantics) instead of passed through verbatim. Only the
      # conditional/assert path sets this; inline task-param `{{ }}`
      # templating keeps it false, matching ansible-core (its inline
      # lexer doubles backslashes; `when:` expressions decode normally).
      @decode : Bool
      # When set, every `{{ }}` output node's pre-finalize value of the next
      # render is recorded here (see #render_capturing_chunks!).
      @render_chunks : Array(KrikriJinja::AnyValue)?
      # The text each recorded chunk rendered to, and the render's own node
      # output before render_measured!'s trailing-newline repair - together
      # they tell literal text nodes apart from a render that is nothing but
      # that one output node (see #sole_output_chunk?).
      @render_chunk_texts : Array(String)?
      @render_node_output : String?

      # When set, renders through a derived engine carrying this loader so
      # `{% include %}`/`{% extends %}`/`{% import %}` inside a template
      # lookup file resolve against Ansible's template search path - the
      # default shared engine has no loader (WS-038/040/042/043/045/046).
      @loader : KrikriJinja::Loader?
      # lookup('template') carries its own LexerOptions (lookup kwargs and
      # `#jinja2:` header overrides) and metadata variables that are real
      # engine values (datetime host objects) rather than JSON::Any of the
      # ordinary variable store.
      @lexer_options : KrikriJinja::LexerOptions?
      @extra_values : Hash(String, KrikriJinja::AnyValue)?
      @custom_template_cache = Hash(String, KrikriJinja::Nodes::TemplateNode).new

      def initialize(@vars : Hash(String, JSON::Any), @decode : Bool = false,
                     @loader : KrikriJinja::Loader? = nil,
                     lexer_options : KrikriJinja::LexerOptions? = nil,
                     extra_values : Hash(String, KrikriJinja::AnyValue)? = nil)
        @lexer_options = lexer_options
        @extra_values = extra_values
      end

      # True if *name* resolves as a filter on the shared engine, including
      # a collection-qualified name (`ansible.builtin.ternary`) by its
      # trailing segment, as a render would resolve it.
      def self.known_filter?(name : String) : Bool
        KrikriJinja.default_known_filter?(name) || KrikriJinja.default_known_filter?(collection_member(name))
      end

      # The test-side twin of #known_filter?, for ConditionalEvaluator's
      # compile-time test-name pre-pass (an unknown `is <name>` in a
      # `when:` must hard-fail even when and/or short-circuiting never
      # reaches that clause).
      def self.known_test?(name : String) : Bool
        KrikriJinja.default_known_test?(name) || KrikriJinja.default_known_test?(collection_member(name))
      end

      private def self.collection_member(name : String) : String
        name.count('.') >= 2 ? name.rpartition('.')[2] : name
      end

      # Parsed once per distinct template source and reused: the source is
      # the raw, not-yet-substituted task-param text (dozens to a few
      # hundred distinct strings per run, never per host or loop item), a
      # parsed node is immutable, and every render gets fresh variables.
      # Separate caches for the decoding and verbatim literal modes, since
      # that choice is made at parse time.
      @@jinja_template_cache = Hash(String, KrikriJinja::Nodes::TemplateNode).new
      @@jinja_decode_template_cache = Hash(String, KrikriJinja::Nodes::TemplateNode).new

      private def cached_template(source : String) : KrikriJinja::Nodes::TemplateNode
        if @lexer_options
          @custom_template_cache[source] ||= KrikriJinja::Parser.parse(source, jinja_options)
        else
          cache = @decode ? @@jinja_decode_template_cache : @@jinja_template_cache
          cache[source] ||= KrikriJinja::Parser.parse(source, jinja_options)
        end
      end

      private def jinja_options : KrikriJinja::LexerOptions
        if options = @lexer_options
          return options
        end
        KrikriJinja::LexerOptions.new(
          trim_blocks: true, lstrip_blocks: false, verbatim_expression_strings: !@decode
        )
      end

      # Render a template containing Jinja2 control structures, raising
      # on any failure instead of swallowing it - for a caller (like
      # `ExpressionEvaluator`'s own delegation branches) that wants to
      # fall back to a DIFFERENT rendering strategy on failure, rather
      # than `#render`'s own "give back the original unrendered text"
      # behavior, which would be actively wrong for a caller expecting a
      # real evaluated value.
      def render!(text : String) : String
        # The render-side trigger for the deferred filter_plugins scan:
        # real Ansible loads every filter_plugins file of the loaded
        # roles (+ the playbook-adjacent dir) when the Templar first
        # compiles a template that USES a filter, printing each
        # unloadable file's "Skipping plugin" warning inline at that
        # point - never at role load, and never for a marker-bearing
        # string without a filter (issue #307, verified vs 2.19.11).
        # Playbook dir for the playbook-adjacent plugin directory comes
        # from the render scope's own vars; role-local directories are
        # already registered by RoleLoader, so vars without the magic
        # var still scan those.
        Krikri::PythonFilterRunner.scan_for_filter_use(cached_template(text), @vars["playbook_dir"]?.try(&.as_s?))
        rendered = TimingProfile.measure("controller.jinja", "controller.jinja") do
          # The render's own value provenance, for a filter that deprecates
          # its INPUT (see VarSubstitutor#opaque_value_origin).
          VarSubstitutor.with_prepared_value_scope { render_measured!(text) }
        end
        # A template file (or a block tag) rendering a container that
        # carries the deprecated `skipped_reason` leaf serializes that
        # leaf into its output, which is what reveals the tag in real -
        # see ResultDisplay.emit_skipped_reason_deprecation.
        if Krikri::ResultDisplay.deprecated_skipped_reason_rendered?(rendered)
          Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
        end
        rendered
      rescue e : KrikriJinja::TemplateError
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, text)
          raise wrapped
        end
        raise e
      end

      # Render *text* while recording each `{{ }}` output node's native value,
      # in emission order. ansible-core 2.19's native typing is decided by the
      # template's RUNTIME output chunks (issue #1686, live-verified vs 2.21.5):
      # a render that emits exactly one chunk keeps that chunk's type - a
      # `{% set l = ['a','b'] %}{{ l }}` set_fact IS the list - while every
      # multi-chunk render (`{% for i in [1,2] %}{{ i }}{% endfor %}` -> "12")
      # and every literal-text chunk finalizes a plain str. Block-local names
      # (`{% set %}` targets, `for` targets) only exist inside the render, so
      # the chunk values must be captured during it - the old span-only-render
      # heuristic (retemplated_loop_source_value) cannot see them at all.
      # Literal TextNode output carries no chunk (it is already a plain str),
      # which is also why an otherwise single-chunk render may still be a
      # plain str - see #sole_output_chunk?.
      # Fresh capture arrays per render, so a previous render's chunks never
      # leak into this one's verdict (render_measured! also clears them when
      # a render! retry re-enters it).
      @render_output_nodes : Int64 = 0_i64
      @render_nil_output_nodes : Int64 = 0_i64

      def output_node_rendered? : Bool
        @render_output_nodes > 0
      end

      def nil_output_node_rendered? : Bool
        @render_nil_output_nodes > 0
      end

      private def start_chunk_capture : Nil
        @render_chunks = [] of KrikriJinja::AnyValue
        @render_chunk_texts = [] of String
        @render_node_output = nil
        @render_output_nodes = 0_i64
        @render_nil_output_nodes = 0_i64
      end

      def render_capturing_chunks!(text : String) : String
        start_chunk_capture
        render!(text)
      rescue e : KrikriJinja::TemplateError
        Rerender.re_raise_recursion(e)
        # A set_fact-style caller renders through here rather than #render,
        # and an unknown filter/test NAME must still get the same one-chance
        # role-local plugin retry and real's own wording - without it the
        # engine's bare `line 1: unknown filter "failed"` for a
        # `{% if x|failed %}` fact escaped the whole finalization chain
        # (issue #2293).
        retried = retry_unknown_feature!(text, e)
        raise e unless retried
        retried
      end

      # #render_capturing_chunks! for a FINAL value (a task argument, see
      # #render_strict!): the chunk capture has to survive the strict
      # failure wording, since a task argument that is a block tag keeps
      # its output nodes' native type (issue #2815) and must still fail
      # exactly like #render_strict! when the render raises.
      def render_strict_capturing_chunks!(text : String) : String
        start_chunk_capture
        render_strict!(text)
      end

      # The chunk values #render_capturing_chunks! recorded (empty for a render
      # that emitted no `{{ }}` output node - text-only or block-only templates).
      def captured_chunks : Array(KrikriJinja::AnyValue)
        @render_chunks || Array(KrikriJinja::AnyValue).new
      end

      # True when the render captured by #render_capturing_chunks! emitted
      # nothing but one `{{ }}` output node - no literal text node beside it.
      # ansible's native_concat keeps an output node's type only for a
      # genuinely one-node render; a single literal text node ("[] x",
      # "[] + {% if %}[]{% endif %}") makes it join the nodes into a plain
      # str instead (live-verified vs 2.21.6, issue #2300). The recorded
      # output is the one the template's own nodes produced, so the
      # trailing newlines render_measured! re-adds never read as text.
      def sole_output_chunk? : Bool
        texts = @render_chunk_texts
        output = @render_node_output
        return false unless texts && output
        texts.size == 1 && output == texts[0]
      end

      # The shared default engine, or a derived copy carrying this
      # renderer's template-loader (template lookup files can use
      # include/extends/import).
      private def render_engine : KrikriJinja::Engine
        if loader = @loader
          KrikriJinja.derive_engine(loader, jinja_options)
        else
          KrikriJinja.default_engine
        end
      end

      private def render_measured!(text : String) : String
        VarSubstitutor.with_prepare_var_memo do
          render_measured_body!(text)
        end
      end

      private def render_measured_body!(text : String) : String
        # The lazy variable scope is built once per renderer (@vars is
        # fixed for a renderer's lifetime) and shared with #evaluate_value!;
        # each render gets its own context, so a template's `{% set %}`
        # never leaks into a later render off the same renderer. `environment`
        # needs no engine global: Ansible's vars manager sets it from the
        # task's environment keyword (task.environment), so it resolves from
        # @vars like any other name and never from the controller's ENV.
        template = cached_template(text)
        # The hostvars-mediated top-level fact reads of a template file
        # (or a param's block-tag text) warn with no name resolution to
        # hook: the deprecated value comes back out of a plain Hash
        # subscript. Emitted before the render, so a render that later
        # fails still printed the block first, like real.
        if text.includes?("hostvars")
          VarSubstitutor.emit_template_hostvars_fact_deprecations(template, @vars)
        end
        # jinja2 resolves the template root frame's every loaded name as the
        # frame opens, so a fact read inside a branch this render will not
        # enter still trips its deprecation - see
        # VarSubstitutor.emit_template_frame_open_reads.
        VarSubstitutor.emit_template_frame_open_reads(template, @vars, jinja_resolver)
        engine = render_engine
        chunks = @render_chunks
        texts = @render_chunk_texts
        if chunks
          # A render! retry (unknown filter/test registered, then re-rendered)
          # re-enters render_measured! - the failed attempt's partial chunks
          # must not survive into the retry's verdict.
          chunks.clear
          texts.clear if texts
        end
        accesses = if text.includes?("vars") || text.includes?("lookup") || text.includes?("query")
                     {} of String => Array(Array(String))?
                   else
                     VariableSubstitutor::ExpressionReadPaths.template_node_read_accesses(template, @vars)
                   end
        rendered = if chunks
                     render_captured_value(engine, template, accesses, chunks, texts)
                   else
                     JinjaRenderer.decode_marked_text(
                       VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, @vars) do
                         engine.render_parsed(
                           template, resolver: jinja_resolver, undefined: KrikriJinja::Undefined.new(nil, chainable: true),
                           host_context: jinja_host_context
                         )
                       end
                     )
                   end
        @render_node_output = rendered if @render_chunk_texts
        # trim_blocks eats the newline after a block tag that ENDS its
        # line, so a folded `>` scalar whose source ends in a bare
        # `{% endif %}\n` renders one newline short of what Ansible
        # reports: it counts the trailing newlines of the template
        # source against those of the rendered result and appends the
        # deficit (live-verified vs 2.19.11, issue 287 - folded
        # `shell: >` + `{% if %}` keeps its final newline). Exactly the
        # count-vs-count convention TemplateActionPlugin#render_once
        # already applies to real .j2 template files; a fully-empty
        # render still stays empty, and a result already ENDING in more
        # newlines than the source had is left alone.
        if !rendered.empty? && (missing = trailing_newline_count(text) - trailing_newline_count(rendered)) > 0
          rendered += "\n" * missing
        end
        rendered
      end

      private def render_captured_value(engine : KrikriJinja::Engine, template : KrikriJinja::Nodes::TemplateNode,
                                        accesses : Hash(String, Array(Array(String))?) | Nil,
                                        chunks : Array(KrikriJinja::AnyValue), texts : Array(String)?) : String
        result = VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, @vars) do
          engine.render_parsed_result(
            template, resolver: jinja_resolver, undefined: KrikriJinja::Undefined.new(nil, chainable: true),
            host_context: jinja_host_context
          )
        end
        value = JinjaRenderer.decode_marked_value(result.value)
        @render_output_nodes += result.result_nodes
        @render_nil_output_nodes += result.none_outputs
        if (raw = value.raw).is_a?(String)
          return JinjaRenderer.decode_marked_text(raw)
        end
        chunks << value
        captured = KrikriJinja.stringify(value)
        texts << captured if texts
        captured
      end

      private def trailing_newline_count(string : String) : Int32
        string.size - string.rstrip('\n').size
      end

      # Iterating a mapping (`{% for k in d %}`, `d | list`, `d | dictsort`)
      # yields the engine's marked key strings, while real ansible yields the
      # Python scalar the YAML key resolved to (issue #2824). Decode a marked
      # key back to that scalar wherever such a value crosses into this
      # codebase - the same decode the dict2items/keys() paths already do.
      def self.decode_marked_values(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when String
          if decoded = Krikri.key_marker_value(raw)
            return decoded
          end
          text = decode_marked_text(raw)
          text == raw ? value : JSON::Any.new(text)
        when Array
          JSON::Any.new(raw.map { |item| decode_marked_values(item) })
        when Hash
          JSON::Any.new(raw.transform_values { |item| decode_marked_values(item) })
        else
          value
        end
      end

      def self.decode_marked_value(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
        case raw = value.raw
        when String
          if decoded = Krikri.key_marker_value(raw)
            KrikriJinja.from_json_any(decoded)
          else
            text = decode_marked_text(raw)
            text == raw ? value : KrikriJinja::AnyValue.new(text)
          end
        when Array
          KrikriJinja::AnyValue.new(raw.map { |item| decode_marked_value(item) })
        when ::Krikri::GroupTupleValue
          # A groupby tuple is a namedtuple: its .grouper/.list attributes are
          # part of its type, so it keeps its class while its members decode.
          KrikriJinja::AnyValue.new(::Krikri::GroupTupleValue.new(raw.items.map { |item| decode_marked_value(item) }))
        when KrikriJinja::TupleValue
          KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new(raw.items.map { |item| decode_marked_value(item) }))
        when Hash
          KrikriJinja::AnyValue.new(raw.transform_values { |item| decode_marked_value(item) })
        else
          value
        end
      end

      # Converts a prepared variable value into the engine's scope. A
      # container member the lazy walk DEFERRED (its template bottoms out
      # at an unset name, issue #422) is UNDEFINED on access, not its raw
      # template text - ansible renders the member strictly at the read, so
      # `is defined`/`default()` answer what an undefined value answers and
      # any consumer still raises the leaf's own missing-name message.
      def self.engine_value_from_json(value : JSON::Any) : KrikriJinja::AnyValue
        case raw = value.raw
        when String
          return KrikriJinja::AnyValue.new(Krikri::OmitValue::INSTANCE) if raw == Krikri::OMIT_SENTINEL
          # A YAML-parsed date/datetime stored in the variable/fact JSON as
          # its temporal wire marker (issue #3626) is a native Python
          # datetime.date/datetime, not a str: decode it back to the host
          # object so str/isoformat/repr/type_debug all see the real type.
          if info = Krikri.temporal_wire_info(raw)
            if host = JinjaDateTime.host_value(info[:kind], info[:iso])
              return host
            end
          end
          if info = VarSubstitutor.deferred_leaf_info(raw)
            KrikriJinja.note_miss
            if VarSubstitutor.marker_eval_active?
              KrikriJinja::AnyValue.new(Krikri::MarkerUndefined.new(raw, info[0], info[1], VarSubstitutor.deferred_leaf_origin(raw)))
            else
              KrikriJinja::AnyValue.new(Krikri::DeferredUndefined.new(raw, info[0], info[1]))
            end
          else
            KrikriJinja.from_json_any(value)
          end
        when Array
          KrikriJinja::AnyValue.new(raw.map { |item| engine_value_from_json(item) })
        when Hash
          hash = {} of String => KrikriJinja::AnyValue
          raw.each { |key, item| hash[key] = engine_value_from_json(item) }
          KrikriJinja::AnyValue.new(hash)
        else
          KrikriJinja.from_json_any(value)
        end
      end

      # A container result can still carry a deferred member the expression
      # never read (lazy container semantics, issue #422): give it back its
      # raw template text so the existing deferred-leaf leak checks decide
      # when a whole-structure consumer actually forces it (issue #3075).
      def self.restore_deferred_members(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
        case raw = value.raw
        when Krikri::DeferredUndefined
          KrikriJinja::AnyValue.new(raw.raw_template)
        when Array
          restored = KrikriJinja::AnyValue.new(raw.map { |item| restore_deferred_members(item) })
          AnsibleValueTags.copy_tag(value, restored)
          restored
        when KrikriJinja::TupleValue
          restored = KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new(raw.items.map { |item| restore_deferred_members(item) }))
          AnsibleValueTags.copy_tag(value, restored)
          restored
        when Hash
          hash = {} of String => KrikriJinja::AnyValue
          raw.each { |key, item| hash[key] = restore_deferred_members(item) }
          restored = KrikriJinja::AnyValue.new(hash)
          AnsibleValueTags.copy_tag(value, restored)
          restored
        else
          value
        end
      end

      # A marker embedded in rendered text (`d | list | join`, a `{% for %}`
      # body concatenating `{{ k }}{{ k }}`) has no value boundary the
      # engine still knows, so its payload runs to the next character the
      # kind's syntax does not admit. key_marker_repr spells the scalar the
      # way Python's str() rendered it there.
      MARKER_TEXT_PATTERN = Regex.new(
        Regex.escape(KrikriJinja::KEY_MARKER) + "(?:i:-?\\d+|b:(?:true|false)|f:-?\\d+(?:\\.\\d+)?(?:e[+-]?\\d+)?|n)"
      )

      def self.decode_marked_text(text : String) : String
        # Binary content (a b64decode'd raw key) is not valid UTF-8: the
        # pattern search would raise ArgumentError on it, and its bytes
        # cannot carry the marker in any case.
        return text unless text.valid_encoding? && text.includes?(KrikriJinja::KEY_MARKER)
        text.gsub(MARKER_TEXT_PATTERN) do |match|
          # Jinja's output finalize renders None as EMPTY text (`{{ k }}` for
          # a None key prints nothing), while repr spells it None.
          if (parts = Krikri.key_marker_parts(match)) && parts[0] == 'n'
            ""
          else
            Krikri.key_marker_repr(match) || match
          end
        end
      end

      # The strict-undefined TEMPLATE probe: renders *text* once on the
      # krikri-jinja engine with Ansible's strict-undefined environment and
      # returns ansible-core 2.19's error message when the render CONSUMED
      # an undefined value (a missing attribute/key on a native dict/list/
      # scalar, an undefined name) - nil when the render succeeded or
      # failed for a non-undefined reason (unknown construct, syntax gap:
      # the probe must never turn an evaluator capability gap into a task
      # failure). Same message conversion and out-of-scope declines as
      # Krikri.strict_undefined_probe_message, which this complements for
      # MIXED-text/container values an expression probe cannot parse.
      def self.strict_render_undefined_message(text : String, vars : Hash(String, JSON::Any)) : String?
        strict_render_undefined_failure(text, vars).try(&.message)
      end

      # The structured verdict behind #strict_render_undefined_message:
      # wording plus the blamed name/attribute-miss flag raise sites carry
      # on UndefinedVariableError without re-parsing messages later.
      #
      # *renderer*: probe through the instance that will render the value,
      # so a variable prepared here (which may run a lookup) is not prepared
      # a second time.
      def self.strict_render_undefined_failure(text : String, vars : Hash(String, JSON::Any),
                                               renderer : JinjaRenderer? = nil) : Krikri::StrictUndefinedFailure?
        failure, _clean = strict_render_undefined_probe(text, vars, renderer)
        failure
      end

      # Like #strict_render_undefined_failure, plus whether the strict probe
      # rendered the text cleanly (no undefined consumed, no declined engine
      # error). Callers with their own static pre-scan use the clean verdict
      # to avoid flagging a name in an operand short-circuiting never reaches.
      def self.strict_render_undefined_probe(text : String, vars : Hash(String, JSON::Any),
                                             renderer : JinjaRenderer? = nil) : {Krikri::StrictUndefinedFailure?, Bool}
        failure, slice_swallowed, clean = strict_render_probe_verdict(text, vars, renderer)
        return {failure, false} if failure
        return {nil, clean} unless slice_swallowed
        # A slice consumed the missing attribute (the engine's slice
        # evaluation raises a bare "cannot slice" that drops the
        # undefined's own hint), so the first probe could not name the
        # miss. Re-probe with every slice bracket turned into a plain
        # subscript: the intermediate chain link now travels through the
        # engine's undefined-chaining path, whose consumption raises with
        # the hint ("'dict object' has no attribute 'mdm'") real
        # ansible-core reports for `{% if h in groups['mdm'][::2] %}`.
        # Quoted/nested bracket tokens are left alone (a quoted key is
        # never a slice), and a rewrite that still can't name a miss
        # simply declines like the first pass did.
        rewritten = text.gsub(/\[[^\[\]'"]*\]/) { |bracket| bracket.includes?(':') ? "[0]" : bracket }
        return {nil, false} unless rewritten != text
        failure2, _, clean2 = strict_render_probe_verdict(rewritten, vars, renderer)
        {failure2, failure2.nil? && clean2}
      end

      # One strict render of *text*; {structured failure, nil} for an
      # undefined consumption / clean render, and whether the render
      # failed on a SLICE applied to an undefined value instead (the
      # engine reports that as a kind=Runtime "cannot slice ..." without
      # the hint, so the caller can run its hint-recovering second pass).
      private def self.strict_render_probe_verdict(text : String, vars : Hash(String, JSON::Any),
                                                   renderer : JinjaRenderer? = nil) : {Krikri::StrictUndefinedFailure?, Bool, Bool}
        (renderer || new(vars)).render_strict_probe(text)
        {nil, false, true}
      rescue e : KrikriJinja::TemplateError
        Rerender.re_raise_recursion(e)
        return {nil, true, false} if e.kind == KrikriJinja::ErrorKind::Runtime &&
                                     e.raw_message.matches?(/cannot slice KrikriJinja::(Strict)?Undefined\z/)
        return {nil, false, false} unless e.kind == KrikriJinja::ErrorKind::Undefined
        msg = e.raw_message
        if failure = Krikri.strict_undefined_failure_from_template_error(e)
          return {failure, false, false}
        end
        # Same decline as Krikri.strict_undefined_probe_message: the
        # engine's plain container wording for a subscript miss is rewritten
        # elsewhere, while a message naming ansible's own lazy container is
        # a consumed filter marker and keeps that exact text (issue #2805).
        if msg.includes?("has no element") && !msg.includes?(Krikri::LAZY_TEMPLATE_DICT_TYPE) && !msg.includes?(Krikri::LAZY_TEMPLATE_LIST_TYPE)
          return {nil, false, false}
        end
        return {nil, false, false} if msg.matches?(/has no attribute '\d+'\z/)
        # The engine's attribute-miss wording -> ansible-core's, empty
        # string key included (the lazy-dict shape, see
        # Krikri.dict_attribute_miss_message).
        wording = Krikri.jinja_attribute_miss_wording(msg)
        blamed = Krikri.undefined_message_blamed_name(msg)
        {Krikri::StrictUndefinedFailure.new(wording, blamed, wording.includes?("has no attribute")), false, false}
      rescue e
        Rerender.re_raise_recursion(e)
        {nil, false, false}
      end

      # The instance half of .strict_render_undefined_message: one strict
      # render of *text*; raises on undefined consumption (caught by the
      # class method above), propagates nothing else. The resolver is strict
      # too: a stored variable whose own template bottoms out at a missing
      # name would otherwise arrive as a LENIENT Undefined that a list
      # literal like `[ok, bad]` stores without consuming, so the probe saw
      # no failure and the real render silently produced None (issue #3578).
      protected def render_strict_probe(text : String) : String
        template = cached_template(text)
        # Narrow container preparation to the members the probed template's
        # AST actually reads, so an unselected sibling holding a side-effecting
        # lookup is neither executed nor failed by the probe (issue #3604).
        accesses = VariableSubstitutor::ExpressionReadPaths.template_node_read_accesses(template, @vars)
        VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, @vars) do
          render_engine.render_parsed(
            template, resolver: JinjaVarResolver.new(@vars, VarSubstitutor.new(vars: @vars), true, @extra_values),
            undefined: KrikriJinja.ansible_strict_undefined,
            host_context: jinja_host_context
          )
        end
      end

      # A template-compile parser failure translated to Jinja2's own
      # wording, before any strict-undefined name scan runs: a malformed
      # tag (`{% if x %}` with no endif) is a COMPILE error that wins over
      # the condition's undefined name on real ansible (issue #3578).
      def template_parse_error_detail(text : String) : String?
        cached_template(text)
        nil
      rescue e : KrikriJinja::TemplateError
        Rerender.re_raise_recursion(e)
        e.raw_message if e.kind.syntax?
      end

      # Render a template containing Jinja2 control structures
      def render(text : String) : String
        render!(text)
      rescue e : KrikriJinja::TemplateError
        # A mutual-template cycle's recursion error raised inside the
        # engine's lazy variable preparation (prepare_var -> substitute)
        # arrives wrapped as a TemplateError. It must NEVER take the
        # lenient give-back-the-original-text path below: the
        # still-templated text re-entered the outer re-pass loop and was
        # re-rendered forever (the round-5460170 hang). Unwrapped to the
        # real TemplateRecursionError so the cycle fails the task the way
        # ansible-core's own "recursive loop detected in template" does.
        Rerender.re_raise_recursion(e)
        # An unknown FILTER or TEST name must never degrade to the
        # original unrendered text here: Jinja2/Ansible hard-fails
        # the task at compile time ("No filter named 'X'." / "No test
        # named 'X'.", TemplateAssertionErrors), while the
        # swallow-to-original-text fallback below turned an unknown name
        # inside a `{% %}`-bearing value into silently-wrong downstream
        # output (sunfoxcz.dkim's `dkim_domains is not list`, where
        # Ansible fails immediately with "No test named 'list'.").
        # Every other failure keeps the lenient give-back-the-text
        # behavior (a lenient-undefined `{% if %}` is deliberate here).
        if retried = retry_unknown_feature!(text, e)
          return retried
        end
        raise_filter_plugin_type_error(e)
        text
      rescue e : Krikri::FirstFoundLookupError | Krikri::PipeLookupError | Krikri::PythonLookupRunner::LookupError | Krikri::LookupPluginError | Krikri::TemplateRenderUndefinedError | Krikri::FilterPluginError | Krikri::TestPluginError
        # Same reasoning as the unknown-filter case above: each of these is
        # a hard task failure in Ansible, never the lenient
        # give-back-the-text fallback (which turned it into the
        # "undefined" sentinel string at whatever consumer came next):
        # first_found's own no-match failure; a non-zero pipe-command
        # exit; a custom lookup plugin that RAN and raised (only an
        # unavailable mechanism degrades, and it degrades inside the
        # dispatch, never as this exception); a lookup('template') file
        # reading an undefined variable, whose empty render the lenient
        # fallback let through as if the variable had been defined
        # (issue #1512); a filter/test plugin's own error. Re-raised
        # unchanged.
        raise e
      rescue e
        # Same recursion carve-out as the TemplateError arm above: a raw
        # TemplateRecursionError re-raised from a nested render lands here
        # too, and returning the original text on it re-opened the outer
        # re-pass loop forever.
        Rerender.re_raise_recursion(e)
        # Return original text on failure
        text
      end

      # The raising counterpart of #render, for a caller whose value is FINAL
      # output rather than leniently-read stored text: a module ARGUMENT
      # carrying a block tag. ansible's templar renders such an argument and
      # fails the task when that render fails, while #render gives back the
      # original text for the lenient readers of a stored value - so a failing
      # `{% set x = 5 %}{{ x | join(',') }}` msg reached the debug action as
      # that literal template text where real failed "The filter plugin
      # 'ansible.builtin.join' failed: 'int' object is not iterable" (issue
      # #2808). Same conversions #render applies before giving back (an
      # unknown filter/test name, a filter plugin's own TypeError), except
      # that a filter plugin which RAN and raised keeps its plugin wrapper so
      # the arg-finalization chain words it like real; every other engine
      # error is re-raised for that chain's own rewording (an operand
      # TypeError, a failing test plugin) or its task failure.
      def render_strict!(text : String) : String
        render!(text)
      rescue e : KrikriJinja::TemplateError
        Rerender.re_raise_recursion(e)
        # A function or bound method reaching variable storage is real's own
        # failure, not an engine gap: the arg-finalization chain words it
        # "Error rendering template: Type '<type>' is unsupported for
        # variable storage." and prints the object's repr as its innermost
        # record (issues #2806 and #2815, live-verified vs 2.21.6).
        if e.is_a?(Krikri::VariableStorageError)
          raise Krikri::UndefinedVariableError.storage_refusal(e)
        end
        if retried = retry_unknown_feature!(text, e)
          return retried
        end
        raise_filter_plugin_type_error(e)
        if detail = PluginFailure.executed_filter_detail(e.raw_message)
          raise PluginFailure.filter_plugin_error(e, detail)
        end
        # A `+`/`-` between mismatched types: real words it in Python's
        # TypeError shape with the UNTAGGED names a `{% set %}` literal or
        # computed value reports (the variable-held spelling is the arg
        # finalization's own default - see #from_engine_message).
        if operand = PlusMinusOperandError.from_engine_message(e.raw_message, tagged_scalars: false)
          raise operand
        end
        if wording = Krikri.bare_attribute_error_wording(e.raw_message)
          raise Krikri::UndefinedVariableError.new(wording)
        end
        raise e
      end

      # An unknown FILTER or TEST name gets a last chance to be a
      # role-local (or playbook-adjacent) `filter_plugins/*.py` /
      # `test_plugins/*.py` plugin - Ansible loads those on the controller
      # at template-compile time - registered on the shared engine and
      # rendered again (looping for a template naming more than one, or a
      # role-local one beside a genuinely unknown one). Returns the retried
      # render, or nil when the failure is about something else, leaving the
      # lenient/wording policy to the caller.
      private def retry_unknown_feature!(text : String, error : KrikriJinja::TemplateError) : String?
        outcome = UnknownFilter.retry_render(
          error,
          ->(name : String) { UnknownFilter.ensure_shared_python_filter(name, @vars) },
          ->(name : String) { KrikriJinjaFilters.ensure_shared_python_test(name, @vars) }
        ) { render!(text) }
        return outcome.value if outcome.success?

        remaining = outcome.unwrap_error
        if test_name = UnknownFilter.unknown_name(remaining, "test")
          test_error = if compile_time_test_name?(text, test_name)
                         UnknownTestError.new("No test named '#{test_name}'.", test_name)
                       else
                         UnknownTestError.new("Error rendering template: No test named '#{test_name}' found.", test_name)
                       end
          # The engine error's line in the rendered text (issue #3796):
          # a lookup('template') render pairs it with the template file
          # so the finalization chain's innermost stanza Origins at the
          # file's line+caret; every other consumer ignores it.
          test_error.template_origin_line = remaining.line
          raise test_error
        end
        if filter_name = UnknownFilter.unknown_name(remaining)
          raise_unknown_filter(text, filter_name)
        end
        nil
      end

      # Real's unknown-filter failure, worded by the Jinja compiler FRAME the
      # call sits in (live-verified vs 2.21.6, issue #2293): a filter inside
      # an if condition or a conditional expression lives in a SOFT frame,
      # which Jinja only resolves when that frame runs, so real reports it as
      # a RENDER failure ("Error rendering template: No filter named
      # 'failed' found."); every other construct resolves the name while
      # compiling and fails "Syntax error in template: No filter named
      # 'failed'." (the frame rule itself lives in
      # PythonFilterRunner.collect_compile_time_filter_calls).
      private def raise_unknown_filter(text : String, name : String) : Nil
        unless compile_time_filter_name?(text, name)
          raise TemplateRenderError.new(UnknownFilter.render_wording(name))
        end
        raise UnknownFilter.error(name)
      end

      private def compile_time_filter_name?(text : String, name : String) : Bool
        Krikri::PythonFilterRunner.collect_compile_time_filter_calls(cached_template(text))
          .any? { |(call_name, _line)| call_name == name }
      end

      # The renderer's OWN lexer options decide the parse: a
      # `#jinja2:` custom-delimiter template carries no `{{`/`{%`/`{#` for
      # #templated_text?, so gating on that alone sent its text to the
      # bare-expression parser, which failed - and a bare `rescue true`
      # then classified a test sitting in an if block's SOFT frame as a
      # compile-time call, picking the wrong wording (issue #3797). A
      # parse that still fails classifies as NOT compile-time: the soft
      # "Error rendering template: ... found." wording is the one real
      # uses for a deferred name, never the stronger compile-time claim.
      private def compile_time_test_name?(text : String, name : String) : Bool
        if @lexer_options || Krikri.templated_text?(text)
          Krikri::PythonFilterRunner.collect_compile_time_test_calls(cached_template(text)).includes?(name)
        else
          Krikri::PythonFilterRunner.collect_compile_time_expression_test_calls(cached_expression(text)).includes?(name)
        end
      rescue
        false
      end

      # A filter plugin's OWN runtime TypeError is a hard task failure in
      # real, never the lenient give-back-the-text fallback of #render. It
      # reaches here from a lookup('template', ...) whose render indents a
      # null (Anthony25.kubernetes-ampache's configmap.yml.j2 over the
      # role's own empty `kubernetes_ampache_config:`): giving back the
      # file's source text made the loop item that literal `{{ }}` text and
      # pushed the failure onto an unrelated entry instead of the
      # filter-plugin one real stops on.
      private def raise_filter_plugin_type_error(error : KrikriJinja::TemplateError) : Nil
        return unless msg = Krikri.filter_plugin_type_error_message(error.raw_message)
        raise Krikri::FilterPluginError.new(msg, msg)
      end

      # Evaluates *expr* (bare Jinja expression text, no surrounding
      # `{{ }}`) and returns its RAW structured result as `JSON::Any`
      # (nil for a genuinely undefined result - the same nilable
      # convention `VariableLookup#resolve`/`#resolve_simple`/etc.
      # already use) instead of `#render!`'s always-a-String output.
      #
      # `#render!` always produces a String - fine for a FINAL `{{ }}`
      # substitution, but wrong for a caller (like `ExpressionEvaluator`'s
      # delegation branches) that hands the result to something expecting
      # structured data, or that formats an Array/Hash result through this
      # codebase's own `VariableLookup#format_value` (its JSON-compact
      # style) so the internal "render sub-expression to a String,
      # `JSON.parse` it back" round trip keeps working.
      #
      # Evaluated by krikri-jinja against the same lazy variable scope the
      # task-param path always had (JinjaVarResolver), with Ansible's
      # chainable lenient undefined and the inline-literal escape handling
      # #shared_env picks (verbatim for task params, decoded for
      # `when:`/`assert:`).
      #
      # An unknown filter gets one chance to be a role-local (or
      # playbook-adjacent) `filter_plugins/*.py` filter: it is registered
      # on the shared engine and the evaluation retried once. The same
      # one-chance retry applies to an unknown TEST name (a role-local
      # `test_plugins/*.py` test - Aisbergg.networkmanager's `value is
      # list`, round 2300110). Anything else is re-raised untouched so
      # the caller's own fallback engages.
      # Without this gate a delegated chain's unknown-filter error reached
      # the hand-rolled fallback, whose suffix walk collapsed the whole
      # expression to "undefined" - diodonfrost.vagrant's `{{
      # (vagrant_index.content | from_json).versions | list |
      # sort_versions | last }}` (role-local filter_plugins/
      # sort_versions.py) rendered the literal string "undefined" into a
      # download URL while ansible-playbook resolved 2.4.3.
      def evaluate_value!(expr : String) : JSON::Any?
        retrying_unknown_filter(expr) { |source| evaluate_value_once!(source) }
      end

      # #evaluate_value!'s boxed twin: the same evaluation, side effects and
      # errors, handing back the engine's own value next to the JSON form.
      # The JSON conversion demotes exactly the Python types ansible's own
      # filters report (a dictsort pair becomes a list, `safe`'s string a
      # plain str), so a caller that stores the value must keep the boxed
      # one (issue #2890).
      def evaluate_value_typed!(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        retrying_unknown_filter(expr) { |source| evaluate_value_once_typed(source) }
      end

      # #evaluate_value_typed!'s twin for a stored variable value: keeps a
      # false else-less inline conditional as its own engine value instead
      # of discarding it as undefined (issue #2889, live-verified vs
      # ansible-core 2.21.6). The JSON form of that value is null, so
      # callers that only need the JSON still see undefined's nil-like form.
      def evaluate_value_typed_preserving_cond_undefined!(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        retrying_unknown_filter(expr) { |source| evaluate_value_once_typed(source, preserve_cond_undefined: true, allow_range: true) }
      end

      # #evaluate_value_typed!'s twin that KEEPS an undefined result as its
      # engine value instead of reporting nil: a stored variable's own
      # template that bottoms out at an unset name is UNDEFINED for `is
      # defined`/`default()` (not the raw template text), and callers that
      # need to tell that apart from a genuine None need the marker.
      def evaluate_value_with_undefined_typed!(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        retrying_unknown_filter(expr) { |source| evaluate_value_once_typed(source, include_undefined: true, allow_range: true) }
      end

      # The expression's own engine value when it is UNDEFINED, else nil.
      # Both value entry points above deliberately report every undefined
      # result as nil, but a storage seam must tell the one undefined that
      # cannot be stored (a false else-less inline conditional) from the
      # marker an unresolved name yields, which fails with its own message
      # instead (issue #2916, live-verified vs ansible-core 2.21.6). Only
      # ever called from an error/empty-render path, so the second
      # evaluation costs nothing on the common shapes.
      def evaluate_undefined!(expr : String) : KrikriJinja::Undefined?
        retrying_unknown_filter(expr) do |source|
          evaluate_any!(source).raw.as?(KrikriJinja::Undefined)
        end
      end

      # Typed evaluation of one expression node for error wording: the
      # engine's own value, still carrying its host tag (ansible_tagged) and
      # Python container type, so a TypeError can name the runtime class real
      # prints. Lenient undefined keeps a missing name inspectable instead
      # of raising.
      def self.evaluate_node_for_type(node : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : KrikriJinja::AnyValue?
        resolver = JinjaVarResolver.new(vars, VarSubstitutor.new(vars: vars), false)
        KrikriJinja.default_engine.evaluate_parsed(
          node,
          resolver: resolver,
          undefined: KrikriJinja::Undefined.new(nil, chainable: true),
          host_context: JinjaHostContext.new(vars)
        )
      rescue
        nil
      end

      private def self.tagged_name(value : KrikriJinja::AnyValue, plain : String, tagged : String) : String
        value.ansible_tagged? ? tagged : plain
      end

      def self.runtime_type_name(value : KrikriJinja::AnyValue) : String # ameba:disable Metrics/CyclomaticComplexity
        case value.raw
        when Nil                      then "NoneType"
        when Bool                     then "bool"
        when KrikriJinja::BigIntValue then "int"
        when Int64                    then tagged_name(value, "int", "_AnsibleTaggedInt")
        when Float64                  then tagged_name(value, "float", "_AnsibleTaggedFloat")
        when String                   then tagged_name(value, "str", "_AnsibleTaggedStr")
        when KrikriJinja::Markup      then "Markup"
        when Array                    then tagged_name(value, "list", "_AnsibleLazyTemplateList")
        when Hash                     then tagged_name(value, "dict", "_AnsibleLazyTemplateDict")
        when KrikriJinja::TupleValue  then tagged_name(value, "tuple", "_AnsibleLazyAccessTuple")
        when KrikriJinja::RangeValue  then "range"
        when KrikriJinja::Undefined   then "UndefinedMarker"
        else                               KrikriJinja.type_label(value)
        end
      end

      private def self.membership_operand_unhashable_type(value : KrikriJinja::AnyValue) : String?
        case raw = value.raw
        when Array
          runtime_type_name(value)
        when Hash
          runtime_type_name(value)
        when KrikriJinja::TupleValue
          raw.items.each do |item|
            if found = membership_operand_unhashable_type(item)
              return found
            end
          end
          nil
        end
      end

      private def self.membership_iterable?(value : KrikriJinja::AnyValue) : Bool
        case value.raw
        when String, KrikriJinja::Markup, Array, Hash, KrikriJinja::TupleValue,
             KrikriJinja::RangeValue, KrikriJinja::GeneratorValue
          true
        else
          false
        end
      end

      # The exact Python TypeError wording for a membership test over these
      # operand values, or nil when the failure is not one membership raises.
      def self.membership_type_error_wording(item : KrikriJinja::AnyValue?, container : KrikriJinja::AnyValue?) : String?
        return nil unless container
        unless membership_iterable?(container)
          return "argument of type '#{runtime_type_name(container)}' is not iterable"
        end
        case container.raw
        when String, KrikriJinja::Markup
          unless item
            return "'in <string>' requires string as left operand, not UndefinedMarker"
          end
          iraw = item.raw
          if iraw.is_a?(KrikriJinja::Undefined)
            return "'in <string>' requires string as left operand, not UndefinedMarker"
          end
          unless iraw.is_a?(String) || iraw.is_a?(KrikriJinja::Markup)
            return "'in <string>' requires string as left operand, not #{runtime_type_name(item)}"
          end
        when Hash
          if item && (ut = membership_operand_unhashable_type(item))
            return "unhashable type: '#{ut}'"
          end
        end
        nil
      end

      # Whether an expression is a plain access chain rooted at a
      # subscript (a dotted/indexed lookup, optionally wrapped in `not`).
      # Bracket-miss rewording uses this to avoid engine-evaluating a
      # filter call, arithmetic, or boolean expression a second time.
      def self.access_chain_with_subscript?(source : String, decode : Bool = true) : Bool
        node = KrikriJinja.parse_expression(source, KrikriJinja::LexerOptions.new(verbatim_expression_strings: !decode))
        subscript_access_chain?(node)
      rescue
        false
      end

      private def self.subscript_access_chain?(node : KrikriJinja::Nodes::ExprNode) : Bool
        case node
        when KrikriJinja::Nodes::GetitemNode, KrikriJinja::Nodes::SliceNode
          true
        when KrikriJinja::Nodes::GetattrNode
          subscript_access_chain?(node.obj)
        when KrikriJinja::Nodes::UnaryOpNode
          node.op == "not" && subscript_access_chain?(node.operand)
        else
          false
        end
      end

      # The membership TypeError wording recovered from the expression's
      # own AST operands (used when only an engine error and source text
      # are in hand). Nil for any expression that is not a membership test
      # or whose operands cannot be inspected.
      def self.membership_expression_error_wording(source : String, vars : Hash(String, JSON::Any), decode : Bool = true, lookup_mark : Int32? = nil) : String?
        node = KrikriJinja.parse_expression(source, KrikriJinja::LexerOptions.new(verbatim_expression_strings: !decode))
        wording = nil.as(String?)
        # Ansible templates the expression once, so replay the lookup results
        # the failed evaluation already recorded instead of running them again.
        LookupReplay.replaying_from(lookup_mark) do
          wording = membership_expression_error_wording_from_node(node, vars)
        end
        wording
      rescue
        nil
      end

      private def self.membership_expression_error_wording_from_node(node : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : String?
        case node
        when KrikriJinja::Nodes::CompareNode
          node.ops.each_with_index do |op, i|
            next unless op == "in" || op == "not in"
            left_node = i == 0 ? node.left : node.comparators[i - 1]
            right_node = node.comparators[i]
            item = evaluate_node_for_type(left_node, vars)
            container = evaluate_node_for_type(right_node, vars)
            if wording = membership_type_error_wording(item, container)
              return wording
            end
          end
        end
        nil
      end

      # The role-local filter/test registration retry every evaluation
      # entry point shares (see UnknownFilter.retry_render).
      private def retrying_unknown_filter(expr : String, &block : String -> T) : T forall T
        begin
          block.call(expr)
        rescue e : KrikriJinja::TemplateError
          # The engine wraps a nested prepare_var's TemplateRecursionError
          # (a mutual-template cycle detected by the shared depth guard)
          # into a TemplateError; unwrapping it here keeps the recursion
          # error propagating instead of flowing into the unknown-filter/
          # unknown-test retry machinery below, which re-runs the same
          # cycle (the round-5460170 hang).
          Rerender.re_raise_recursion(e)
          if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, expr)
            raise wrapped
          end
          outcome = UnknownFilter.retry_render(
            e,
            ->(name : String) { UnknownFilter.ensure_shared_python_filter(name, @vars) },
            ->(name : String) { KrikriJinjaFilters.ensure_shared_python_test(name, @vars) }
          ) { block.call(expr) }
          return outcome.unwrap_value if outcome.success?
          error = outcome.unwrap_error
          if translated = soft_unknown_name_error(error)
            raise translated
          end
          raise error
        end
      end

      # An unknown name inside an inline conditional expression's soft frame
      # fails at RUNTIME in real ansible-core 2.21.6, worded "Error rendering
      # template: No filter/test named 'x' found." - unlike a compile-time
      # name, which ExpressionEvaluator resolves to its Syntax-error wording.
      private def soft_unknown_name_error(error : KrikriJinja::TemplateError) : Exception?
        return nil unless error.raw_message.ends_with?(" found.")
        if test_name = UnknownFilter.unknown_name(error, "test")
          return UnknownTestError.new("Error rendering template: No test named '#{test_name}' found.", test_name)
        end
        if filter_name = UnknownFilter.unknown_name(error)
          return TemplateRenderError.new(UnknownFilter.render_wording(filter_name))
        end
        nil
      end

      # Parsed once per distinct expression source (task-param template
      # strings number in the dozens to hundreds per run, never per host or
      # loop item) and reused: a parsed node is immutable, and every
      # evaluation gets fresh variables. Separate caches for the decoding
      # and verbatim literal modes, since that choice is made at parse time.
      @@jinja_expression_cache = Hash(String, KrikriJinja::Nodes::ExprNode).new
      @@jinja_decode_expression_cache = Hash(String, KrikriJinja::Nodes::ExprNode).new

      private def cached_expression(source : String) : KrikriJinja::Nodes::ExprNode
        cache = @decode ? @@jinja_decode_expression_cache : @@jinja_expression_cache
        cache[source] ||= KrikriJinja.parse_expression(
          source, KrikriJinja::LexerOptions.new(verbatim_expression_strings: !@decode)
        )
      end

      @jinja_resolver : JinjaVarResolver?
      @jinja_host_context : JinjaHostContext?

      private def jinja_resolver : JinjaVarResolver
        @jinja_resolver ||= JinjaVarResolver.new(@vars, VarSubstitutor.new(vars: @vars), false, @extra_values)
      end

      private def jinja_host_context : JinjaHostContext
        @jinja_host_context ||= JinjaHostContext.new(@vars)
      end

      # `when:`, `failed_when:` and the other clause evaluations enter here
      # directly, with no span around them, so the expression's own read
      # paths are scoped here for the same reason #evaluate_stripped_span
      # scopes its span (issue #2144).
      private def evaluate_value_once!(expr : String) : JSON::Any?
        VariableSubstitutor::ExpressionReadPaths.with_scope(expr, @vars) do
          evaluate_value_once_parsed!(expr)
        end
      end

      private def evaluate_value_once_parsed!(expr : String) : JSON::Any?
        evaluate_value_once_typed(expr).try(&.[1])
      end

      private def evaluate_value_once_typed(expr : String, preserve_cond_undefined : Bool = false,
                                            include_undefined : Bool = false,
                                            allow_range : Bool = false) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        VariableSubstitutor::ExpressionReadPaths.with_scope(expr, @vars) do
          value = evaluate_any!(expr)
          if value.raw.is_a?(KrikriJinja::Undefined)
            next {value, JSON::Any.new(nil)} if include_undefined ||
                                                (preserve_cond_undefined && value.raw.is_a?(KrikriJinja::CondExprUndefined))
            next nil
          end
          if allow_range && (range = value.raw.as?(KrikriJinja::RangeValue))
            result = structured_result(JSON::Any.new(range.repr))
            VarSubstitutor.taint_result(@vars, expr, result)
            next {value, result}
          end
          # A bound method crossing into variable storage is a hard task
          # failure in ansible, not a JSON-conversion gap: the chain's
          # innermost record keeps "Type 'method' is unsupported for variable
          # storage." and the method's repr (issue #2806, live-verified vs
          # 2.21.6). The bare `undef` name is the same refusal with the
          # function type (issue #2815).
          Krikri.refuse_unstorable(value)

          result = structured_result(JinjaRenderer.elide_omitted(KrikriJinja.to_json_any(JinjaRenderer.restore_deferred_members(value))))
          VarSubstitutor.taint_result(@vars, expr, result) unless undefined_in_value?(value)
          {value, result}
        end
      end

      private def undefined_in_value?(value : KrikriJinja::AnyValue) : Bool
        case raw = value.raw
        when KrikriJinja::Undefined  then true
        when Array                   then raw.any? { |item| undefined_in_value?(item) }
        when Hash                    then raw.each_value.any? { |item| undefined_in_value?(item) }
        when KrikriJinja::TupleValue then raw.items.any? { |item| undefined_in_value?(item) }
        else                              false
        end
      end

      # Real debug evaluates its `var:` argument under ansible's REPLACING
      # marker behavior (action/debug.py's RoutingMarkerBehavior): every
      # undefined leaf becomes the inline `<< error N - ... >>` marker and
      # its message is recorded, while the evaluated container's shape is
      # preserved (`[a]` stays a one-element list, a dict whose VALUE is
      # undefined keeps its key). The markers are numbered in evaluation
      # order across the whole result, which is the numbering real's
      # warning block repeats.
      def evaluate_value_with_undefined_markers!(expr : String, errors : Array(Tuple(String, String?))) : JSON::Any
        VariableSubstitutor::ExpressionReadPaths.with_scope(expr, @vars) do
          value = VarSubstitutor.with_deferred_leaf_scope(expr) do
            VarSubstitutor.with_marker_eval do
              VarSubstitutor.with_deferred_walk { evaluate_any!(expr, marker_mode: true) }
            end
          end
          key_message = undefined_dict_key_message(expr)
          if key_message.nil? && contains_undefined_dict_key?(value)
            key_message = "'missing' is undefined"
          end
          result = if message = key_message
                     # An undefined dict-literal KEY has no entry to carry
                     # a marker in (real prints the marker in the KEY's
                     # place, and the engine's \0u key has lost the name),
                     # so the whole result collapses to that key's marker -
                     # live-verified vs 2.21.6 on `{a: b}`, `{a: zzz}` and
                     # `{c: {a: b}}`. Keys evaluate before values, so the
                     # key's miss is the one real reports even when a value
                     # is undefined too.
                     errors << {message, nil}
                     JSON::Any.new(undefined_marker(errors.size, message))
                   else
                     marked_value(value, errors)
                   end
          structured_result(JinjaRenderer.elide_omitted(result))
        end
      rescue e : KrikriJinja::TemplateError
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, expr)
          raise wrapped
        end
        # Builtin filters such as indent raise the underlying Python
        # TypeError bare; ansible words that as the filter plugin's own
        # failure, the same conversion the task-arg path applies (issue
        # #3609). A plugin wrapper the filter already carries is left
        # intact by #filter_plugin_type_error_message.
        raw = e.raw_message.sub(/\Aline \d+: /, "")
        if msg = Krikri.filter_plugin_type_error_message(raw)
          raise Krikri::FilterPluginError.new(msg, raw)
        end
        raise e
      end

      # The conversion + deprecation half every structured evaluation
      # shares: a result that IS a value carrying the deprecated
      # `skipped_reason` leaf is the whole-value read real warns for - see
      # ResultDisplay.emit_skipped_reason_deprecation. A nested OPERAND of
      # a condition is no templating operation of its own, so it stays
      # silent - see ResultDisplay.suppress_container_read_deprecation.
      # A marked dict key that reached the result as a VALUE (a mapping's
      # iteration, `list`, `dictsort`) becomes the Python scalar here too
      # (issue #2824).
      private def structured_result(result : JSON::Any) : JSON::Any
        if !Krikri::ResultDisplay.container_read_deprecation_suppressed? &&
           Krikri::ResultDisplay.deprecated_skipped_reason_read?(result)
          Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
        end
        JinjaRenderer.decode_marked_values(result)
      end

      # ansible's inline marker for one replaced undefined leaf (see
      # #evaluate_value_with_undefined_markers!). *number* is 1-based.
      private def undefined_marker(number : Int32, message : String) : String
        "<< error #{number} - #{message} >>"
      end

      # The marker conversion itself: undefined leaves become marker
      # strings, containers keep their shape and their declaration order.
      private def marked_value(value : KrikriJinja::AnyValue, errors : Array(Tuple(String, String?))) : JSON::Any
        case raw = value.raw
        when KrikriJinja::Undefined
          message = Krikri.jinja_attribute_miss_wording(raw)
          origin = raw.is_a?(Krikri::MarkerUndefined) ? raw.as(Krikri::MarkerUndefined).origin : nil
          errors << {message, origin}
          JSON::Any.new(undefined_marker(errors.size, message))
        when Array
          JSON::Any.new(raw.map { |item| marked_value(item, errors) })
        when KrikriJinja::TupleValue
          JSON::Any.new(raw.items.map { |item| marked_value(item, errors) })
        when KrikriJinja::GeneratorValue
          JSON::Any.new(raw.materialize.map { |item| marked_value(item, errors) })
        when Hash
          JSON::Any.new(raw.transform_values { |item| marked_value(item, errors) })
        else
          KrikriJinja.to_json_any(value)
        end
      end

      # Whether any dict literal in the result had an UNDEFINED key - the
      # engine encodes that as its \0u dict-key marker (see
      # KrikriJinja.dict_key), which no user value can produce.
      private def contains_undefined_dict_key?(value : KrikriJinja::AnyValue) : Bool
        undefined_key = "#{KrikriJinja::KEY_MARKER}u"
        case raw = value.raw
        when Hash
          raw.each_key.any? { |key| key == undefined_key } ||
            raw.each_value.any? { |item| contains_undefined_dict_key?(item) }
        when Array
          raw.any? { |item| contains_undefined_dict_key?(item) }
        when KrikriJinja::TupleValue
          raw.items.any? { |item| contains_undefined_dict_key?(item) }
        when KrikriJinja::GeneratorValue
          raw.items.any? { |item| contains_undefined_dict_key?(item) }
        else
          false
        end
      end

      # Whether *expr* uses a bare (possibly dotted) name as a dict literal
      # KEY that no variable defines - the shape whose undefined key
      # collapses the whole result to a marker (see
      # #evaluate_value_with_undefined_markers!). A text-level check, so a
      # caller that already has a probe message can tell that collapse
      # apart from an ordinary whole-value undefined.
      def undefined_dict_literal_key?(expr : String) : Bool
        dict_literal_key_texts(expr).any? do |key|
          next false if key.empty? || key.includes?("(")
          !@vars.has_key?(key.split(/[.[]/, 2).first)
        end
      end

      # The name behind an undefined dict-literal key, recovered from the
      # expression text because the engine's key marker dropped it, or nil
      # when every key it can see resolves. A key expression with a call is
      # never probed: it could have side effects, and the probe must not
      # run one twice.
      private def undefined_dict_key_message(expr : String) : String?
        dict_literal_key_texts(expr).each do |key|
          next if key.empty? || key.includes?("(")
          begin
            if message = Krikri.strict_undefined_probe_message(key, @vars)
              return message
            end
          rescue e
            Rerender.re_raise_recursion(e)
            next
          end
        end
        nil
      end

      # The KEY expression of every dict literal in *expr*, in document
      # order (nested literals included). Quoted keys are skipped: their
      # text can never be an undefined name.
      private def dict_literal_key_texts(expr : String) : Array(String)
        entries = [] of Tuple(String, Int32, Int32)
        depth = 0
        index = 0
        order = 0
        while index < expr.size
          case expr[index]
          when '\'', '"'
            index = skip_quoted(expr, index)
          when '{'
            depth += 1
            if close = matching_delimiter(expr, index, '{', '}')
              split_top_level(expr[(index + 1)...close], ',').each do |entry|
                colon = top_level_index(entry, ':')
                next unless colon
                key = entry[0...colon].strip
                unless key.empty? || key.starts_with?('\'') || key.starts_with?('"')
                  entries << {key, depth, order}
                  order += 1
                end
              end
            end
            index += 1
          when '}'
            depth -= 1 if depth > 0
            index += 1
          else
            index += 1
          end
        end
        entries.sort_by! { |entry| {-entry[1], entry[2]} }
        entries.map { |entry| entry[0] }
      end

      # The index just past the string literal opening at *start*.
      private def skip_quoted(text : String, start : Int32) : Int32
        quote = text[start]
        escaped = false
        index = start + 1
        while index < text.size
          char = text[index]
          if escaped
            escaped = false
          elsif char == '\\' && quote == '"'
            escaped = true
          elsif char == quote
            return index + 1
          end
          index += 1
        end
        text.size
      end

      # The index of the delimiter closing the one at *start*, or nil when
      # it is unbalanced.
      private def matching_delimiter(text : String, start : Int32, open : Char, close : Char) : Int32?
        depth = 0
        index = start
        while index < text.size
          case text[index]
          when '\'', '"'
            index = skip_quoted(text, index)
            next
          when open
            depth += 1
          when close
            depth -= 1
            return index if depth == 0
          end
          index += 1
        end
        nil
      end

      # *text* split on *separator* where it sits outside quotes and
      # brackets.
      private def split_top_level(text : String, separator : Char) : Array(String)
        parts = [] of String
        start = 0
        depth = 0
        index = 0
        while index < text.size
          case text[index]
          when '\'', '"'
            index = skip_quoted(text, index)
            next
          when '{', '[', '('
            depth += 1
          when '}', ']', ')'
            depth -= 1 if depth > 0
          when separator
            if depth == 0
              parts << text[start...index]
              start = index + 1
            end
          end
          index += 1
        end
        parts << text[start..]
        parts
      end

      # The index of the first *needle* outside quotes and brackets, or
      # nil.
      private def top_level_index(text : String, needle : Char) : Int32?
        depth = 0
        index = 0
        while index < text.size
          case text[index]
          when '\'', '"'
            index = skip_quoted(text, index)
            next
          when '{', '[', '('
            depth += 1
          when '}', ']', ')'
            depth -= 1 if depth > 0
          when needle
            return index if depth == 0
          end
          index += 1
        end
        nil
      end

      # The evaluated AnyValue behind an expression, with every scope,
      # deprecation and filter-plugin side effect the structured path owes
      # (see #evaluate_value_once_parsed!, whose conversion half this
      # deliberately leaves to its callers).
      private def evaluate_any!(expr : String, marker_mode : Bool = false) : KrikriJinja::AnyValue
        VarSubstitutor.with_prepare_var_memo do
          evaluate_any_body!(expr, marker_mode)
        end
      end

      private def evaluate_any_body!(expr : String, marker_mode : Bool = false) : KrikriJinja::AnyValue
        node = cached_expression(expr)
        # Real evaluates an expression inside ONE templating operation, and
        # using a variable as a whole value there finalizes every leaf of
        # the container it holds under that operation's audit context -
        # which keeps only the first fact access. When no render site names
        # the operation (assert:'s `that:`), that identity is what the
        # deprecation record needs (issue #1827). Only the OUTERMOST
        # evaluation mints it: the leaves it resolves render inside it and
        # share that context, while a SUBSCRIPTED use resolves one leaf per
        # access, its own operation (see VarSubstitutor.@@expression_op_scopes).
        scoped = VarSubstitutor.expression_eval_depth == 0 &&
                 ConditionalEvaluator.whole_value_use?(node)
        VarSubstitutor.enter_expression_eval
        VarSubstitutor.push_expression_op_scope if scoped
        begin
          # The operation's value provenance, for a filter that deprecates
          # its INPUT (see VarSubstitutor#opaque_value_origin), must cover
          # the frame-open reads below too: emit_expression_fact_deprecations
          # resolves string-named variables to trigger their deprecations,
          # and a resolver cache hit inside the engine would otherwise skip
          # the note that records this operation's Origin.
          value = VarSubstitutor.with_prepared_value_scope do
            # Same deferred filter_plugins trigger as #render! (a structured
            # expression's own AST decides, so `{{ 1 + 1 }}` stays silent
            # where `{{ x | first }}` triggers, exactly like real ansible);
            # every structured-eval path (whole-span native typing, msg
            # leaves, conditional structured probes) funnels through here.
            # Real compiles the expression before its frame opens, so a
            # filter_plugins import's deprecation prints ahead of the fact
            # reads the expression then makes (issue #2262).
            Krikri::PythonFilterRunner.scan_for_filter_use(node, @vars["playbook_dir"]?.try(&.as_s?))
            JinjaRenderer.force_whole_structure_leaves!(expr, @vars) unless marker_mode
            # jinja2 reads every name the expression loads as the frame opens,
            # before this engine's lazy resolution would - see
            # VarSubstitutor.emit_expression_fact_deprecations.
            resolver = marker_mode ? JinjaVarResolver.new(@vars, VarSubstitutor.new(vars: @vars), true) : jinja_resolver
            undefined = marker_mode ? KrikriJinja.ansible_strict_undefined : KrikriJinja::Undefined.new(nil, chainable: true)
            VarSubstitutor.emit_expression_fact_deprecations(node, @vars, resolver)
            KrikriJinja.default_engine.evaluate_parsed(
              node, resolver: resolver,
              undefined: undefined, host_context: jinja_host_context
            )
          end
          value
        ensure
          VarSubstitutor.pop_expression_op_scope if scoped
          VarSubstitutor.exit_expression_eval
        end
      end

      # Ansible's `omit` inside a CONTAINER removes that entry
      # rather than leaving a placeholder in it - verified against
      # ansible-core 2.19.4: `{{ [1, v_omit, 3] }}` renders `[1, 3]` and
      # `{{ {'a': 1, 'b': v_omit} }}` renders `{"a": 1}`. The engine builds
      # such a literal itself (this is the raw-value path every bracket/
      # dict expression takes), so it sees `omit` as the ordinary string
      # this engine represents it with, and kept it - the literal
      # sentinel text then landed in whatever the list/dict fed.
      #
      # ExpressionEvaluator's own literal-array/dict builders need the
      # same treatment separately: the two evaluators share no
      # implementation, so this bug class has to be fixed once in each
      # (see AGENTS.md). Only containers are touched here - a bare
      # scalar `omit` must survive intact this far, since that is what
      # tells the caller to drop a whole parameter.
      def self.elide_omitted(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Array
          JSON::Any.new(raw.reject { |item| item.as_s? == Krikri::OMIT_SENTINEL }
            .map { |item| elide_omitted(item) })
        when Hash
          kept = Hash(String, JSON::Any).new
          raw.each do |key, item|
            next if item.as_s? == Krikri::OMIT_SENTINEL
            kept[key] = elide_omitted(item)
          end
          JSON::Any.new(kept)
        else
          value
        end
      end

      # Filters whose every legitimate implementation serializes the WHOLE
      # structure it is applied to - every nested string is read by
      # definition, so Ansible's container materialization forces a deep
      # strict template of all of them (the fail-on-whole-container-
      # consumption half of the issue #422 laziness matrix, live-verified
      # vs 2.19.11: rendering `{{ BOOTSTRAP.ssh }}` fails with
      # 'ansible_port' is undefined even though a key access does not).
      WHOLE_STRUCTURE_FILTER_NAMES = %w[to_json to_nice_json to_yaml to_nice_yaml]

      # The fail-on-consumption counterpart of prepare_var's lazy nested
      # leaves (see #prepare_rerender_walk): when the expression's root is
      # unconditionally a bare name piped into a whole-structure serializer,
      # whose stored value is a still-templated container, render the
      # container strictly BEFORE the chain runs - the same raise (same
      # class, same innermost "'x' is undefined" message) the old eager
      # variable-scope conversion produced for these shapes, and what
      # nested_container_undefined_filter_test spec'd against real
      # ansible-core. A strictly-rendered leaf feeds the serializer the
      # same rendered value scope conversion used to hand it; only leaves
      # that would genuinely raise in Ansible change the outcome here, so
      # the guard is a no-op for every already-rendered structure.
      def self.force_whole_structure_leaves!(expr : String, vars : Hash(String, JSON::Any)) : Nil
        head = whole_structure_deferred_head(expr, vars) || return
        rerender_nested_templates(head, VarSubstitutor.new(vars: vars))
      end

      # The chain-head value #force_whole_structure_leaves! must render
      # strictly, or nil when the expression's shape or the variable's
      # provenance means the serializer can see no deferred leaves. Decided
      # from the parsed AST - only a serializer FilterNode at the ROOT over a
      # bare NameNode counts, so an untaken conditional arm, boolean op or
      # other wrapper that merely contains the serializer text is never
      # forced (issue #3604: `{{ p | to_json if false else true }}`).
      # Counts only a bare-name head (`root | to_json`, not a dotted or
      # filtered head) whose stored value is a still-templated container,
      # excluding an execution-resolved root (verbatim content, never
      # re-rendered - the shared resolved-value carve-out) and an unsafe root.
      private def self.whole_structure_deferred_head(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
        root = whole_structure_root_name(expr) || return nil
        raw = vars[root]?
        return unless raw
        return unless (raw_raw = raw.raw).is_a?(Array) || raw_raw.is_a?(Hash)
        return if VarSubstitutor.resolved_var_name?(VarSubstitutor.host_from_vars(vars), root)
        return if VarSubstitutor.unsafe_root?(vars, expr)
        return unless unforced_template_text?(raw.to_s, vars)
        raw
      end

      # The bare variable name a whole-structure serializer is applied to at
      # the expression's root, or nil for any other shape.
      private def self.whole_structure_root_name(expr : String) : String?
        node = KrikriJinja.parse_expression(expr.strip)
        filter = node.as?(KrikriJinja::Nodes::FilterNode) || return nil
        return nil unless WHOLE_STRUCTURE_FILTER_NAMES.includes?(filter.name.split('.').last)
        filter.target.as?(KrikriJinja::Nodes::NameNode).try(&.name)
      rescue
        nil
      end

      # A stored container still carries template source a strict render
      # would chase, and no side-effecting lookup a forced pass would run
      # twice (the probe convention every evaluation path in this file
      # follows - the engine's own scope preparation runs lookups once).
      private def self.unforced_template_text?(text : String, vars : Hash(String, JSON::Any)) : Bool
        return false unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
        !Krikri.probe_has_side_effecting_call?(text, vars)
      end

      # Names currently being prepared on this fiber. A lazy-var chain
      # whose levels are all DISTINCT names is legitimate recursive
      # resolution and must render to full depth the way Ansible's own
      # templar does (znerol.ssh_kba round 5460170). Only a REPEATING name
      # is a genuine runaway risk, so the guard fires when a name re-enters
      # its own preparation: the raw value passes through unrendered, the
      # same lenient bail the old flat depth cap used.
      @@prepare_vars_active = {} of Fiber => Array(String)

      # A variable's value after recursive re-templating, or nil when it is
      # undefined - what JinjaVarResolver hands the engine for *name*.
      # *boxed_cell* receives the boxed value when the leaf's JSON form cannot
      # carry its Python type (see Rerender.whole_span_typed): the reading
      # filter gets the object real's templar produced, not its JSON
      # reduction.
      def self.prepare_var(raw_value : JSON::Any, substitutor : VarSubstitutor, name : String = "", boxed_cell : Array(KrikriJinja::AnyValue?)? = nil) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
        LookupReplay.scope do |_|
          key = prepare_var_memo_key(raw_value, substitutor, name)
          memo = key ? VarSubstitutor.prepare_var_memo : nil
          if key && memo && memo.has_key?(key)
            entry = memo[key]
            if boxed_cell && (boxed = entry.boxed)
              boxed_cell << boxed
            end
            return entry.json
          end
          result = prepare_var_unscoped(raw_value, substitutor, name, boxed_cell)
          # Never memoize a still-templated bail-out result (repeat-name
          # guard / deferred container), only a settled value or undefined.
          cacheable = true
          if res = result
            if text = res.as_s?
              cacheable = false if Krikri.templated_text?(text)
            end
          end
          if key && memo && cacheable
            memo[key] = VariableSubstitutor::PrepareVarMemoEntry.new(result, boxed_cell.try(&.last?))
          end
          result
        end
      end

      # Only pure whole-span variable references (`{{ v1 }}` alias chains)
      # are memoized: their result depends solely on the scope identity and
      # the raw text, so nested fresh resolvers can reuse it without
      # changing lazy-container, marker, or side-effecting behavior.
      private def self.prepare_var_memo_key(raw_value : JSON::Any, substitutor : VarSubstitutor, name : String) : String?
        raw = raw_value.raw
        return nil unless raw.is_a?(String)
        return nil if name.empty?
        return nil if VarSubstitutor.deferring_container_leaves?
        return nil if VarSubstitutor.marker_eval_active?
        return nil if raw.includes?(".update(")
        stripped = raw.strip
        return nil unless VarSubstitutor.single_top_level_span?(stripped)
        inner = VarSubstitutor.whole_span_expression(stripped)
        return nil unless inner.matches?(Krikri::REGEX_BARE_VAR_REF)
        "#{substitutor.vars.object_id}\u0000#{substitutor.host_name}\u0000#{VarSubstitutor.strict_span_active?}\u0000#{name}\u0000#{raw}"
      end

      private def self.prepare_var_unscoped(raw_value : JSON::Any, substitutor : VarSubstitutor, name : String = "", boxed_cell : Array(KrikriJinja::AnyValue?)? = nil) : JSON::Any?
        base_name = name.split(/[\.\[]/, 2)[0]
        # Resolved-value carve-out (0.9.1267 gap, same one
        # re_template_from_variable?/raise_if_strict_undefined apply):
        # a name published by build_vars_context as execution-resolved
        # (register:/set_fact:) holds VERBATIM content, not a template
        # level - the re-render below re-scanned brace text that
        # ansible-core never re-scans on a resolved fact/module result
        # (a set_fact value containing literal `{{ ... }}` rendered to
        # the "undefined" sentinel / an undefined value here instead of
        # passing through as-is).
        if VarSubstitutor.resolved_var_name?(substitutor.host_name, base_name)
          return raw_value
        end
        # *base_name* decides a `!unsafe` text's verdict: the tag taints
        # the scalar the author wrote, not a different variable that
        # spells the same text (see UnsafeValues.unsafe_for?).
        site = VarSubstitutor.published_var_site(substitutor.host_name, base_name)
        if (raw_unsafe = raw_value.raw).is_a?(String) && UnsafeValues.unsafe_for?(base_name, raw_unsafe, site)
          # The value is never re-rendered, but it keeps the native YAML
          # type ansible-core gave the tagged scalar (see
          # UnsafeValues.native_value?) - the engine and every filter must
          # see a bool/int/float/null, not its text.
          return UnsafeValues.with_native_type(raw_value)
        end

        # Register this value as the one being re-rendered on the fiber, so
        # a top-level fact read inside it is attributed to this value's own
        # Origin - which is where ansible-core's INJECT_FACTS_AS_VARS
        # deprecation points (see VarSubstitutor#fact_read_origin). The
        # innermost in-progress value wins, matching real's lazy per-value
        # templating. Registered BEFORE the unresolvable-template verdict
        # below: that probe renders the value too (real renders it lazily at
        # the use site, so `{{ myvar is defined }}` warns), and a memoized
        # probe would otherwise leave the fact read attributed to the
        # template that merely read the variable.
        VarSubstitutor.push_preparing_var(substitutor.host_name, base_name, raw_value.raw.as?(String), raw_value)
        VarSubstitutor.with_stored_value_render do
          begin
            # A variable whose own stored value is `{{ }}` text bottoming out
            # at a name set nowhere (`phpmyadmin_mysql_password: "{{
            # mysql_root_password }}"` with no `mysql_root_password`
            # anywhere) is UNDEFINED, not "defined, with the seven-character
            # value `undefined`" - which is what the lenient re-render below
            # otherwise hands the engine, since `VarSubstitutor#substitute`
            # renders any unresolved lookup as that literal sentinel text.
            # The engine then saw an ordinary non-empty string: `| default('x')`
            # returned "undefined" instead of "x", `is defined` was True
            # where Ansible says False, and `when: v | default('') !=
            # ''` ran a task Ansible skips.
            #
            # Returning nil (an undefined value to the engine) instead lets
            # Jinja's OWN undefined semantics answer all three, which is exactly
            # what they exist for - no sentinel string doing double duty.
            # The complementary half (a STRICT caller - module-arg
            # finalization - failing the task rather than rendering
            # anything) is `VarSubstitutor#raise_if_nested_value_undefined`,
            # which fires before this conversion is ever reached.
            rendered = if site_raw = raw_value.raw.as?(String)
                         LookupReplay.with_variable(substitutor.vars, site_raw) do
                           prepare_var_render(raw_value, substitutor, boxed_cell, base_name)
                         end
                       else
                         prepare_var_render(raw_value, substitutor, boxed_cell, base_name)
                       end
            # Ansible 2.19.11 turns a variable whose stored text uses block
            # tags (`{% for %}`/`{% if %}`) and renders to nothing into None,
            # while `{{ "" }}` and a literal '' stay "" - so
            # `v.rstrip(";")` fails with "'NoneType' has no attribute
            # 'rstrip'" there. inofix.yapkg's `yapkg_list` (a for-loop over
            # an empty list) hit this; krikri kept "" and ran the task
            # Ansible fails.
            if rendered && (src = raw_value.raw).is_a?(String) &&
               (text = rendered.as_s?) && Rerender.zero_output_blank?(src, text)
              return JSON::Any.new(nil)
            end
            rendered
          ensure
            VarSubstitutor.pop_preparing_var
          end
        end
      end

      private def self.prepare_var_render(raw_value : JSON::Any, substitutor : VarSubstitutor,
                                          boxed_cell : Array(KrikriJinja::AnyValue?)?, base_name : String) : JSON::Any?
        probe_mark = nil.as(Int32?)
        if (raw = raw_value.raw).is_a?(String)
          if VarSubstitutor.marker_eval_active? && (alias_value = marker_alias_target(raw, substitutor, base_name))
            return alias_value
          end
          probe_mark = LookupReplay.mark
          if substitutor.unresolvable_template?(raw)
            return nil
          end
        end

        active = @@prepare_vars_active[Fiber.current] ||= Array(String).new
        if active.includes?(base_name)
          return raw_value
        end
        active.push(base_name)
        begin
          # The strict-span nested-leaf deferral (see #prepare_rerender_walk).
          if probe_mark && LookupReplay.advanced_since?(probe_mark)
            rendered = nil.as(JSON::Any?)
            LookupReplay.replaying_from(probe_mark) do
              rendered = prepare_rerender_walk(raw_value, substitutor, boxed_cell, owner: base_name)
            end
            rendered
          else
            prepare_rerender_walk(raw_value, substitutor, boxed_cell, owner: base_name)
          end
        ensure
          active.pop
          @@prepare_vars_active.delete(Fiber.current) if active.empty?
        end
      end

      # prepare_var's recursive re-templating walk. Container values
      # inside a strict templating operation (module-arg/param
      # finalization) or a `when:`/conditional evaluation walk their
      # nested leaves DEFERRED: ansible-core's lazy templating renders a
      # dict variable's values per-access, so a key access or conditional
      # that never reaches a sibling leaf must not fail on that leaf's
      # undefined reference - live-verified vs 2.19.11
      # (ansibleguy.linux_bootstrap, issue #422): next to an untouched
      # `ssh.port: "{{ ansible_port }}"` sibling,
      # `{{ BOOTSTRAP.hostname | default(inventory_hostname) }}` and
      # `when: BOOTSTRAP.install_tools` both evaluate fine, while an
      # access that DOES read the sibling still renders it strictly at
      # the access point (the round-952484 machinery: the hand-rolled
      # chain-head fallback's map/selectattr attribute extraction and
      # dotted-lookup re-render, the strict probes,
      # #force_whole_structure_leaves! for whole-container serializers,
      # and substitute_impl's brace re-pass) - so the fail-on-access
      # half of Ansible's matrix is preserved, not forced here. The same
      # deferral applies inside #unresolvable_template?'s verdict probe
      # (VarSubstitutor #deferred_walk_active?): when the engine merely
      # ASKS whether a variable bottoms out, an untouched sibling must
      # not answer "unresolvable" (issue #422 - the
      # `line: "127.0.1.1 {{ inventory_hostname }} {% if BOOTSTRAP.hostname
      # is defined %}..."` block-tag arg, whose strict render probe
      # resolves BOOTSTRAP through unresolvable_template? and must not
      # fail on the untouched sibling). Outside those contexts the walk
      # stays EAGER, exactly as the lenient
      # hand-rolled callers that never deferred have always relied on.
      private def self.prepare_rerender_walk(raw_value : JSON::Any, substitutor : VarSubstitutor, boxed_cell : Array(KrikriJinja::AnyValue?)? = nil, owner : String? = nil) : JSON::Any
        # A dict2items loop source hands this container's members to the loop
        # UNRENDERED (see VarSubstitutor#member_copying_loop_source?): real
        # finalizes them when the items it built are templated, and that item
        # render is where a bare fact reference records the value the item
        # then carries.
        return raw_value if VarSubstitutor.deferring_container_leaves?
        marker_eval = VarSubstitutor.marker_eval_active?
        deferred = deferred_rerender_walk?(marker_eval)
        # ansible-core renders a lazy container's members only when an access
        # reaches them: `p[chosen]` never runs the sibling whose own value is
        # a controller-side lookup (issue #3007), and a list index narrows to
        # its selected element the same way (issue #3604). Keep the unselected
        # members as their raw stored text so only a later whole read runs them.
        if (raw_value.raw.is_a?(Hash) || raw_value.raw.is_a?(Array)) && owner &&
           !JinjaVarResolver.materializing_vars? &&
           (paths = VariableSubstitutor::ExpressionReadPaths.read_paths(owner))
          return rerender_selected_container(raw_value, substitutor, paths, deferred, nil, owner) unless paths.empty?
          return raw_value
        end
        # Both dicts and lists are lazy containers in ansible: a member is
        # rendered only when a read reaches it, so a filter argument that
        # ignores it stays lazy while a reader raises there (issue #3596).
        if (raw_value.raw.is_a?(Hash) || raw_value.raw.is_a?(Array)) && deferred
          rerender_nested_templates(raw_value, substitutor, true, owner: owner)
        else
          rerender_nested_templates(raw_value, substitutor, boxed_cell: boxed_cell, owner: owner)
        end
      end

      private def self.deferred_rerender_walk?(marker_eval : Bool) : Bool
        VarSubstitutor.strict_span_active? || VarSubstitutor.conditional_eval_active? ||
          VarSubstitutor.deferred_walk_active? || marker_eval
      end

      # #rerender_nested_templates over only the subtrees *paths* reach from
      # the container *raw_value* - the members ansible's lazy container
      # would template at the access the expression makes. Unreached members
      # keep their raw stored text, so their templates - including lookups
      # with side effects and fact reads - never run (issue #3007).
      private def self.rerender_selected_container(raw_value : JSON::Any, substitutor : VarSubstitutor,
                                                   paths : Array(Array(String)), defer_unresolved : Bool,
                                                   deferred_leaves : Hash(String, String)?, owner : String?,
                                                   base_path : Array(String) = [] of String) : JSON::Any
        case raw = raw_value.raw
        when Hash
          selected = Hash(String, JSON::Any).new(initial_capacity: raw.size)
          raw.each do |key, item|
            selected[key] = rerender_selected_member(item, key, substitutor, paths, defer_unresolved, deferred_leaves, owner, base_path)
          end
          JSON::Any.new(selected)
        when Array
          selected = raw.map_with_index do |item, index|
            rerender_selected_member(item, index.to_s, substitutor, paths, defer_unresolved, deferred_leaves, owner, base_path)
          end
          JSON::Any.new(selected)
        else
          rerender_nested_templates(raw_value, substitutor, defer_unresolved, deferred_leaves, owner: owner, path: base_path)
        end
      end

      # Re-renders only the members *paths* reach, keeping unreached siblings
      # raw - the lazy-container half a template render's scope preparation
      # needs (issue #3007).
      def self.rerender_container_paths(raw_value : JSON::Any, substitutor : VarSubstitutor,
                                        paths : Array(Array(String)), defer_unresolved : Bool = false,
                                        deferred_leaves : Hash(String, String)? = nil, owner : String? = nil) : JSON::Any
        return raw_value if paths.empty?
        rerender_selected_container(raw_value, substitutor, paths, defer_unresolved, deferred_leaves, owner)
      end

      private def self.rerender_selected_member(item : JSON::Any, key : String, substitutor : VarSubstitutor,
                                                paths : Array(Array(String)), defer_unresolved : Bool,
                                                deferred_leaves : Hash(String, String)?, owner : String?,
                                                base_path : Array(String) = [] of String) : JSON::Any
        deep = [] of Array(String)
        whole = false
        paths.each do |path|
          next unless path.first? == key
          if path.size == 1
            whole = true
          else
            deep << path[1..]
          end
        end
        if whole
          rerender_nested_templates(item, substitutor, defer_unresolved, deferred_leaves, owner: owner, path: base_path + [key])
        elsif !deep.empty?
          rerender_selected_container(item, substitutor, deep, defer_unresolved, deferred_leaves, owner, base_path + [key])
        else
          item
        end
      end

      # The `hostvars` magic variable: every host's vars re-templated.
      # Each entry is gated by THAT host's own
      # unsafe-name registry - another host's registered results/set_facts/
      # facts are unsafe exactly like the current host's (a hostile target
      # reachable through `hostvars['other']` gets no re-render either),
      # while the host's author-defined template vars still render - and
      # each entry re-renders in THAT HOST'S OWN scope (HostvarsContext):
      # Ansible's HostVarsVars templar renders `hostvars['other'].x`
      # with the other host's vars, never the reading host's.
      # When *paths* is given, only the host entries and keys the expression
      # reads are prepared (the path shape hostvars['h'].key.nested -> paths
      # [["h", "key", "nested"]]); other hosts/keys keep their raw stored text
      # so an unselected sibling's lookup never runs or fails (issue #3604).
      def self.prepare_hostvars(raw_value : JSON::Any, substitutor : VarSubstitutor, defer_unresolved : Bool = false, deferred_leaves : Hash(String, String)? = nil, paths : Array(Array(String))? = nil) : JSON::Any
        hosts = raw_value.as_h? || return raw_value
        return raw_value if paths && paths.empty?
        prepared_hosts = Hash(String, JSON::Any).new(initial_capacity: hosts.size)
        hosts.each do |host_name, entry|
          host_paths = if paths
                         selected = [] of Array(String)
                         whole_host = false
                         paths.each do |path|
                           next unless path.first? == host_name
                           rest = path[1..]
                           if rest.empty?
                             whole_host = true
                           else
                             selected << rest
                           end
                         end
                         whole_host ? nil : selected
                       end
          prepared_hosts[host_name] = if paths && host_paths.try(&.empty?)
                                        entry
                                      else
                                        prepare_hostvars_entry(host_name, entry, substitutor, defer_unresolved, deferred_leaves, host_paths)
                                      end
        end
        JSON::Any.new(prepared_hosts)
      end

      private def self.prepare_hostvars_entry(host_name : String, entry : JSON::Any, substitutor : VarSubstitutor, _defer_unresolved : Bool = false, deferred_leaves : Hash(String, String)? = nil, paths : Array(Array(String))? = nil) : JSON::Any
        return entry if paths && paths.empty?
        host_subs = HostvarsContext.substitutor_for(host_name, substitutor.vars)
        hash = entry.as_h? || return rerender_nested_templates(entry, host_subs, true, deferred_leaves)
        prepared = Hash(String, JSON::Any).new(initial_capacity: hash.size)
        hash.each do |key, value|
          prepared[key] = if VarSubstitutor.resolved_var_name?(host_name, key)
                            value
                          elsif paths
                            prepare_hostvars_member(key, value, host_subs, paths, deferred_leaves)
                          else
                            rerender_nested_templates(value, host_subs, true, deferred_leaves, owner: key)
                          end
        end
        JSON::Any.new(prepared)
      end

      # A hostvars member is rendered lazily by ansible's HostVarsVars at
      # the read, so a selected member whose own template bottoms out at an
      # unset name is marked deferred (an undefined marker carrying the
      # message/Origin) rather than left as raw template text or raised
      # while preparing the whole hostvars dict.
      private def self.prepare_hostvars_member(key : String, value : JSON::Any, host_subs : VarSubstitutor,
                                               paths : Array(Array(String)),
                                               deferred_leaves : Hash(String, String)?) : JSON::Any
        whole = false
        deep = [] of Array(String)
        paths.each do |path|
          next unless path.first? == key
          if path.size == 1
            whole = true
          else
            deep << path[1..]
          end
        end
        if whole
          rerender_nested_templates(value, host_subs, true, deferred_leaves, owner: key)
        elsif !deep.empty?
          rerender_selected_container(value, host_subs, deep, true, deferred_leaves, owner: key)
        else
          value
        end
      end

      # Native value of a full template string (block tags included), for
      # callers resolving a templated value to a container: ansible's
      # native_concat keeps a container when the render emitted exactly one
      # `{{ }}` chunk and no literal text, else returns the rendered string.
      def self.evaluate_template_native(source : String, vars : Hash(String, JSON::Any),
                                        strict : Bool = true) : JSON::Any?
        node = KrikriJinja::Parser.parse(
          source,
          KrikriJinja::LexerOptions.new(verbatim_expression_strings: true)
        )
        value = VarSubstitutor.with_prepared_value_scope do
          force_whole_structure_leaves!(source, vars)
          resolver = JinjaVarResolver.new(vars, VarSubstitutor.new(vars: vars), strict)
          PythonFilterRunner.scan_for_filter_use(node, vars["playbook_dir"]?.try(&.as_s?))
          KrikriJinja.default_engine.render_parsed_value(
            node, resolver: resolver,
            undefined: strict ? KrikriJinja.ansible_strict_undefined : KrikriJinja::Undefined.new(nil, chainable: true),
            host_context: JinjaHostContext.new(vars)
          )
        end
        return nil if value.raw.is_a?(KrikriJinja::Undefined)
        result = KrikriJinja.to_json_any(restore_deferred_members(value))
        VarSubstitutor.taint_result(vars, source, result)
        result
      end

      # Parse one `{{ }}` expression with task-param (verbatim string)
      # lexer options, for callers that need the AST (templated args:).
      def self.parse_verbatim_expression(source : String) : KrikriJinja::Nodes::ExprNode
        KrikriJinja.parse_expression(
          source,
          KrikriJinja::LexerOptions.new(verbatim_expression_strings: true)
        )
      end

      # A dict literal in a templated `args:` value: evaluate each mapping
      # value in sorted key order (ansible's ChainTemplar.get sorts keys and
      # templates each value lazily), wrapping a failing value with the same
      # "Error while resolving value for '<key>'" message. Real resolves a
      # plain variable reference as data without touching it; only the
      # literal-dict shape is evaluated here.
      def self.evaluate_dict_expression_node(dict : KrikriJinja::Nodes::DictExprNode, source : String,
                                             vars : Hash(String, JSON::Any), strict : Bool = true) : JSON::Any
        evaluated = VarSubstitutor.with_prepared_value_scope do
          force_whole_structure_leaves!(source, vars)
          resolver = JinjaVarResolver.new(vars, VarSubstitutor.new(vars: vars), strict)
          VarSubstitutor.emit_expression_fact_deprecations(dict, vars, resolver)
          PythonFilterRunner.scan_for_filter_use(dict, vars["playbook_dir"]?.try(&.as_s?))
          pairs = [] of {String, KrikriJinja::Nodes::ExprNode}
          dict.keys.each_with_index do |key_node, idx|
            key_value = KrikriJinja.default_engine.evaluate_parsed(key_node, resolver: resolver,
              undefined: strict ? KrikriJinja.ansible_strict_undefined : KrikriJinja::Undefined.new(nil, chainable: true),
              host_context: JinjaHostContext.new(vars))
            pairs << {KrikriJinja.stringify(key_value), dict.values[idx]}
          end
          pairs.sort_by! { |pair| pair[0] }
          result = Hash(String, JSON::Any).new
          pairs.each do |key_text, value_node|
            begin
              value = KrikriJinja.default_engine.evaluate_parsed(value_node, resolver: resolver,
                undefined: strict ? KrikriJinja.ansible_strict_undefined : KrikriJinja::Undefined.new(nil, chainable: true),
                host_context: JinjaHostContext.new(vars))
              result[key_text] = if value.raw.is_a?(KrikriJinja::Undefined)
                                   JSON::Any.new(nil)
                                 else
                                   elide_omitted(KrikriJinja.to_json_any(restore_deferred_members(value)))
                                 end
            rescue e : Exception
              detail = e.is_a?(KrikriJinja::TemplateError) ? e.raw_message : e.message.to_s
              if e.is_a?(KrikriJinja::TemplateError) && e.kind.syntax?
                raise TemplateSyntaxError.new(Krikri::TemplateSyntaxErrorText.wrap(detail))
              end
              wrapped = UndefinedVariableError.new("Error while resolving value for '#{key_text}': #{detail}",
                Krikri.undefined_message_blamed_name(detail))
              wrapped.value_resolution_wrapped = true
              raise wrapped
            end
          end
          result
        end
        result = JSON::Any.new(evaluated)
        VarSubstitutor.taint_result(vars, source, result)
        result
      end

      # Structured (typed) evaluation of a bare expression against the
      # LAZY variable scope every other evaluation path uses
      # (JinjaVarResolver -> prepare_var's recursive re-templating).
      # Callers must not use KrikriJinja.evaluate_expression directly
      # with a full vars context: that API converts the whole hash
      # EAGERLY (KrikriJinja.from_json_any), so a variable whose stored
      # value is itself unrendered Jinja (an author vars file loaded by
      # include_vars, a role default) reaches the engine as literal
      # text - `{{ __pk | list }}` over an include_vars-loaded template
      # produced the template's own characters as a list instead of
      # rendering it first (linux-system-roles.postgresql, round
      # 981063). Returns nil for an undefined result.
      # The strict undefined VALUE an expression evaluates to, if any: the
      # strict probe needs it because a filter that propagates its undefined
      # operand (see the marker-aware filter dispatch) returns the marker as
      # the expression's result rather than raising.
      def self.evaluate_structured_undefined(source : String, vars : Hash(String, JSON::Any), decode : Bool = true) : KrikriJinja::Undefined?
        value = evaluate_structured_value(source, vars, strict: true, decode: decode)
        if value.raw.is_a?(KrikriJinja::Undefined)
          return first_undefined_in_value(value)
        end
        if undefined = first_undefined_in_value(value)
          # A speculative probe whose result still carries an undefined
          # marker has produced no real output: tainting its raw leaf text
          # as rendered output would turn later legitimate templates holding
          # the same text verbatim.
          return undefined
        end
        result = KrikriJinja.to_json_any(restore_deferred_members(value))
        if !Krikri::ResultDisplay.container_read_deprecation_suppressed? &&
           Krikri::ResultDisplay.deprecated_skipped_reason_read?(result)
          Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
        end
        nil
      rescue e : KrikriJinja::TemplateError
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, source)
          raise wrapped
        end
        raise e
      end

      # The first strict undefined anywhere in an evaluated value - a filter
      # that propagated its marker leaves it nested in a list/dict, where a
      # consumer (rendering, to_json_any) still fails with that marker's
      # message.
      private def self.first_undefined_in_value(value : KrikriJinja::AnyValue) : KrikriJinja::Undefined?
        raw = value.raw
        return raw if raw.is_a?(KrikriJinja::Undefined)
        items = case raw
                when Array                       then raw
                when Hash                        then raw.values
                when KrikriJinja::TupleValue     then raw.items
                when KrikriJinja::GeneratorValue then raw.items
                end
        return nil unless items
        items.each do |item|
          next if item.raw.is_a?(Krikri::DeferredUndefined)
          if found = first_undefined_in_value(item)
            return found
          end
        end
        nil
      end

      private def self.evaluate_structured_value(source : String, vars : Hash(String, JSON::Any), strict : Bool, decode : Bool = true) : KrikriJinja::AnyValue
        VarSubstitutor.with_prepared_value_scope do
          force_whole_structure_leaves!(source, vars)
          node = KrikriJinja.parse_expression(source, KrikriJinja::LexerOptions.new(verbatim_expression_strings: !decode))
          resolver = JinjaVarResolver.new(vars, VarSubstitutor.new(vars: vars), strict)
          # See VarSubstitutor.emit_expression_fact_deprecations: the reads
          # jinja2's frame-open name resolution makes happen before the
          # evaluation, whichever arm this engine's lazy resolution reaches.
          # The prepared-value scope wraps them so a filter deprecating that
          # value still finds its Origin (see opaque_value_origin).
          VarSubstitutor.emit_expression_fact_deprecations(node, vars, resolver)
          # Same deferred filter_plugins trigger as #render!/#evaluate_value!
          # (see PythonFilterRunner#scan_for_filter_use): callers of this
          # class-level entry (conditional probes, handler/loop structured
          # sources) never touch the instance methods.
          PythonFilterRunner.scan_for_filter_use(node, vars["playbook_dir"]?.try(&.as_s?))
          KrikriJinja.default_engine.evaluate_parsed(
            node,
            resolver: resolver,
            # ansible_strict_undefined (CHAINABLE, like ansible-core's own
            # StrictUndefined): a missing attribute on an undefined value
            # stays undefined until CONSUMED - `nope.x is defined` answers
            # False (live-verified vs 2.19.11) instead of raising at the
            # access.
            undefined: strict ? KrikriJinja.ansible_strict_undefined : KrikriJinja::Undefined.new(nil, chainable: true),
            host_context: JinjaHostContext.new(vars)
          )
        end
      end

      def self.evaluate_structured(source : String, vars : Hash(String, JSON::Any), strict : Bool = false, decode : Bool = true) : JSON::Any?
        value = evaluate_structured_value(source, vars, strict, decode)
        return nil if value.raw.is_a?(KrikriJinja::Undefined)
        result = KrikriJinja.to_json_any(restore_deferred_members(value))
        VarSubstitutor.taint_result(vars, source, result)
        # A structured result that IS a result carrying the deprecated
        # `skipped_reason` leaf is the whole-value read real warns for -
        # see ResultDisplay.emit_skipped_reason_deprecation. A nested
        # OPERAND of a condition is no templating operation of its own,
        # so it stays silent - see ResultDisplay.suppress_container_read_deprecation.
        if !Krikri::ResultDisplay.container_read_deprecation_suppressed? &&
           Krikri::ResultDisplay.deprecated_skipped_reason_read?(result)
          Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
        end
        result
      rescue e : KrikriJinja::TemplateError
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, source)
          raise wrapped
        end
        raise e
      end

      # The `{{ dict.update(other) }}{{ dict }}` mutate-for-side-effect-
      # then-reread idiom (both operands bare names; found round 755/753,
      # `jtyr.nsswitch`/`jtyr.motd`): call `.update()` purely for its
      # mutating side effect, discard its `None` return, then render the
      # now-merged dict. Ansible's templar preserves the result as a
      # genuine dict (`_AnsibleLazyTemplateDict`, private ansible-core
      # internals - see KNOWN_MISSING.md); replicating that faithfully
      # (deferred evaluation + type preservation through the whole vars
      # pipeline) is a major architectural undertaking, not attempted
      # here. This instead special-cases exactly that shape - no
      # arbitrary Jinja expression inside `.update(...)` - by reading both
      # dicts from the vars store, merging (Python dict.update's own
      # shallow-merge, top-level-key-overrides semantics), and persisting
      # the merge back onto the target variable (Python's real in-place
      # mutation, visible to any LATER reference of it too - not just this
      # one). Anything else falls through to the general string-rendering
      # path.
      UPDATE_THEN_REREAD_RE = /\A\{\{\s*([A-Za-z_]\w*)\.update\(\s*([A-Za-z_]\w*)\s*\)\s*\}\}\{\{\s*\1\s*\}\}\z/

      # defer_unresolved: when set, a nested leaf whose template bottoms out
      # at a name set nowhere is left in its raw, unrendered form instead of
      # raising - Jinja2/Ansible templates a container's values LAZILY,
      # on actual access, so a filter chain that never reads a leaf
      # (`mylist | selectattr('state', ...)` never touching a sibling `name:`
      # whose template references an intentionally-undefined caller var,
      # round 952484 / stackhpc.libvirt-vm) must not fail the whole chain on
      # it. Engine-scope preparation of a CONTAINER variable
      # (prepare_var's Hash/Array walk) sets it inside a strict
      # templating operation for exactly this reason - Ansible renders
      # such a variable's values per-access and an untouched leaf is
      # never forced (issue #422), while the lenient/conditional walk
      # stays eager like the hand-rolled chain-head fallback expects.
      # The default (false)
      # keeps the pre-existing strict behavior for every caller that
      # renders a structure as a WHOLE (the to_json-family guards in
      # FilterEngine) - those access every leaf by definition, where
      # Ansible fails just as this strict path does. A deferred leaf that
      # IS later accessed is rendered strictly at its access point (the
      # per-span re-template in VarSubstitutor#substitute_impl,
      # FilterEngine's map/selectattr attribute extraction), restoring
      # fail-on-access semantics there.
      private def self.rerender_string_value(raw : String, value : JSON::Any, substitutor : VarSubstitutor, defer_unresolved : Bool = false, deferred_leaves : Hash(String, String)? = nil, boxed_cell : Array(KrikriJinja::AnyValue?)? = nil, owner : String? = nil, path : Array(String) = [] of String) : JSON::Any
        # Unsafe gate (UnsafeValues.unsafe_for?, the shared value-level
        # registry): a leaf whose exact text was recorded from an execution
        # result (module result / fact / set_fact write) is verbatim
        # content, never template source - no matter which author-defined
        # container it now sits inside. This is the leaf-level half of the
        # gate: prepare_var checks the TOP-level string only, so without
        # this a hostile string nested inside an author var (or walked by
        # the template action plugin's whole-scope preparation,
        # prepare_template_vars_json) was still re-rendered into an
        # executed lookup on the controller. *owner* keeps a `!unsafe`
        # text verbatim only for the binding the author tagged.
        site = owner ? VarSubstitutor.published_var_site(substitutor.host_name, owner) : nil
        return UnsafeValues.with_native_type(value) if UnsafeValues.unsafe_for?(owner, raw, site)

        if merged = update_then_reread_merge(raw, substitutor)
          return merged
        end

        # `{%`/`{#` need the same re-render as `{{`: a variable whose own
        # value is a pure block-tag template (`traefik_install_ver: '{% if
        # traefik_ver.major | int >= 2 %}2{% else %}{{ traefik_ver.major
        # }}{% endif %}'`, round 200 andrewrothstein.traefik) used to reach
        # the engine's scope still raw whenever the OUTER re-pass loop could
        # not save it - most notably as a FILTER-CHAIN head (`{{
        # traefik_install_ver | upper }}` applied `upper` to the literal
        # `{% IF FLAG %}...{% ENDIF %}` text, mangling the tag keywords so
        # no later pass could ever parse them) and as a `default()`
        # argument. The outer loop only sees the ALREADY-filtered result,
        # so the re-render has to happen here, at conversion time, for
        # every construct that reads the variable through the engine's
        # context.
        unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
          return value
        end
        # A leaf that is a bare/dotted reference to a name set nowhere is
        # rendered STRICT, and callers that consume the whole structure as
        # a WHOLE must FAIL the render on it. Found via a role
        # `my_config: {foo: {bar: "{{ some_undefined_var }}"}}` fed through
        # `{{ my_config | to_json }}`/`| to_nice_yaml`: ansible-playbook
        # fails immediately (materializing a container forces a deep strict
        # template of its values, reporting the innermost missing name),
        # while krikri quietly wrote {"foo":{"bar":"undefined"}}.
        # substitute's own strictness already forgives exactly what Ansible
        # does: `default()`/`d()`-guarded leaves, `omit`, literals,
        # operators (raise_if_strict_undefined's own bare-ref rule), so
        # deliberately-lenient nested values keep rendering.
        #
        # Ansible does NOT fail on an UNTOUCHED leaf, though: its lazy
        # containers template only what an access reaches. A role dict with
        # a sibling leaf `ssh.port: "{{ ansible_port }}"` pointing at a
        # name set nowhere still answers
        # `{{ BOOTSTRAP.hostname | default(inventory_hostname) }}` fine
        # (ansibleguy.linux_bootstrap, issue #422 - krikri failed the
        # hostname task on the untouched sibling's undefined reference).
        # That laziness is the defer_unresolved walk (prepare_var's
        # container recursion), while every strict whole-structure caller
        # keeps the raise.
        begin
          # A nested leaf's own render is the value real templates at the
          # moment a fact inside it is read - registered so the
          # INJECT_FACTS_AS_VARS deprecation points at the leaf's own
          # declaration (issue #1030).
          VarSubstitutor.with_preparing_leaf(raw) do
            rendered = VarSubstitutor.with_stored_value_render { render_leaf_value(raw, value, substitutor, boxed_cell) }
            VarSubstitutor.note_bare_fact_value(raw, substitutor.vars, rendered)
            rendered
          end
        rescue e : Krikri::UndefinedVariableError
          # The defer_unresolved carve-out (see the cheat-sheet comment on
          # #rerender_nested_templates below): out of a strict render that
          # proved the leaf bottoms out at a name set nowhere, the chain
          # gets either the raw still-templated form (round-952484
          # laziness) or the marked form (the template action plugin's
          # collecting walk, #mark_deferred_undefined_leaf), and only a
          # caller asking for neither raises. The rescue brackets ALL of
          # the leaf's strict render sites: for the engine's deferred walk
          # the live raise for a `{{ ansible_port }}`-style leaf comes from
          # the whole-span structured probe (its strict-span check), not
          # from the substitute call the carve-out originally wrapped.
          # Extracted so this method stays within ameba's
          # cyclomatic-complexity ceiling.
          raise e unless defer_unresolved
          mark_deferred_undefined_leaf(e, raw, value, deferred_leaves, substitutor.host_name, owner, path)
        end
      end

      private def self.marker_lenient_sentinel?(structured : JSON::Any, raw : String) : Bool
        VarSubstitutor.marker_eval_active? && structured.as_s? == "undefined" && raw.includes?("{{")
      end

      # Debug `var:`'s marker mode: a leaf that is only a reference to
      # another variable (`a: "{{ l }}"`, `c: "{{ d.k }}"`) resolves to that
      # variable's prepared value (the lazy container or its deferred leaf),
      # not the hand-rolled evaluator's lenient "undefined" sentinel.
      private def self.marker_alias_target(raw : String, substitutor : VarSubstitutor, avoid_name : String? = nil) : JSON::Any?
        return nil unless VarSubstitutor.marker_eval_active?
        parts = marker_reference_parts(raw) || return nil
        root = parts[0]
        return nil if root == avoid_name
        base = substitutor.vars[root]?
        return nil unless base
        prepared = prepare_var(base, substitutor, root) || return nil
        descend_prepared_value(prepared, parts[1..])
      end

      private def self.marker_reference_parts(raw : String) : Array(String)?
        text = raw.strip
        return nil unless VarSubstitutor.single_top_level_span?(text)
        inner = VarSubstitutor.whole_span_expression(text)
        return nil unless inner.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[['"][^'"]+['"]\])*\z/)
        parts = [] of String
        inner.scan(/[A-Za-z_][A-Za-z0-9_]*|\[['"]([^'"]+)['"]\]/) do |match|
          if key = match[1]?
            parts << key
          elsif (token = match[0]) && !token.starts_with?('[')
            parts << token
          end
        end
        parts.empty? ? nil : parts
      end

      private def self.descend_prepared_value(value : JSON::Any, parts : Array(String)) : JSON::Any?
        current = value
        parts.each do |part|
          case raw_value = current.raw
          when Hash
            current = raw_value[part]? || return nil
          when Array
            index = part.to_i?
            return nil unless index && index >= 0 && index < raw_value.size
            current = raw_value[index]
          else
            return nil
          end
        end
        current
      end

      # The strict-render body of #rerender_string_value: whole-span
      # values keep the expression's NATIVE type (ansible-core 2.19 native
      # typing - see Rerender.whole_span_structured): a vars entry
      # `b: "{{ 42 }}"` is the int 42, `"{{ '42' }}"` the str "42",
      # `"{{ none }}"` None. nil (undefined, engine failure, or not
      # actually whole-span) falls back to the substitute path below,
      # which only re-runs the evaluation for a value that just resolved
      # to nothing, so a side-effecting lookup in a whole-span value still
      # runs exactly once.
      private def self.render_leaf_value(raw : String, value : JSON::Any, substitutor : VarSubstitutor, boxed_cell : Array(KrikriJinja::AnyValue?)? = nil) : JSON::Any
        # A caller that must keep the Python type asks for it in the same
        # evaluation, never a second one: a side-effecting lookup in the
        # value runs once either way.
        if boxed_cell
          if evaluation = Rerender.whole_span_typed(substitutor.vars, raw)
            boxed_cell << evaluation[1]
            return evaluation[0]
          end
        elsif alias_value = marker_alias_target(raw, substitutor)
          return alias_value
        elsif structured = Rerender.whole_span_structured(substitutor.vars, raw)
          return structured unless marker_lenient_sentinel?(structured, raw)
        end

        # The whole-span fast path needs ONE top-level `{{` spanning the
        # whole value, which is exactly the definition
        # VarSubstitutor.single_top_level_span? implements (quote-aware,
        # unlike the naked starts_with/ends_with check this used until
        # GitHub issue #282): `"{{ dirs }} + {{ extra | default(omit) }}"`
        # also starts with `{{` and ends with `}}` while holding TWO
        # spans and literal text between them, so it was funnelled into
        # render_pure_mustache_value, whose container-shape heuristic
        # then re-evaluated the brace-mangled inner text (`dirs }} + {{
        # extra ...`) as an expression - the engine silently evaluated
        # only the leading name and the whole value collapsed to the
        # FIRST span's own list (`['a', 'b']`), dropping the literal
        # remainder. timorunge.custom_nginx's own vars/main.yml builds
        # its directory list exactly that way and hashes the rendered
        # TEXT (`{{ custom_nginx_all_directories | hash('sha1') }}` into
        # checksum_catalog.yml.j2), so the dropped remainder diverged
        # the catalog from real ansible (real core.py hashes the
        # plain-str render "['a', 'b'] + ['c']"). Also pass output: for
        # everything that is NOT a whole single span - mixed text is a
        # plain str in real Jinja, whose interpolation of a container
        # literal is Python's repr, so the string's own content has to
        # be the repr form, not the JSON-compact internal one (the same
        # convention the module-arg finalization path records at
        # TaskExecutor#task_param_generic_substitution's native_containers branch).
        whole_span = VarSubstitutor.single_top_level_span?(raw.strip)
        # A block-tag leaf keeps its single output node's native type too
        # (issue #2815): a role var `"{% set l = ['a','b'] %}{{ l }}"` used
        # as a task arg reaches the action as the LIST on real, so the
        # re-render asks for the chunk-typed wire and decodes it below.
        block_tags = raw.includes?("{%") || raw.includes?("{#")
        rendered = substitutor.substitute(raw, strict: true, output: !whole_span, native: block_tags)
        stripped = raw.strip
        if whole_span
          render_pure_mustache_value(rendered, stripped, substitutor)
        else
          # Real ansible (confirmed against upstream, GitHub issue #388)
          # renders a template that produces ZERO output nodes - block
          # tags only, no literal text, no `{{ }}` spans - to None, not
          # "": its native concat of an empty node list is None. The
          # shared gate keeps span-sourced emptiness (`{{ '' }}{{ '' }}`)
          # the string "" those spans own.
          return JSON::Any.new(nil) if Rerender.zero_output_blank?(raw, rendered)
          if block_tags && (typed = Krikri.native_typed_scalar(rendered))
            return typed
          end
          JSON::Any.new(rendered)
        end
      end

      # The defer_unresolved carve-out's two outcomes, split out of
      # #rerender_string_value (see that method's rescue block): a leaf
      # whose template bottoms out at a name set nowhere comes back either
      # in its raw, still-templated form (round-952484 laziness - a chain
      # that never touches it succeeds) or, when the caller is collecting
      # strict-undefined leaves (TemplateActionPlugin's
      # prepare_template_vars_json walk), as a UNDEFINED_LEAF_MARKER-wrapped
      # real-Ansible message (rounds 5300003 wasilak.centos-hashiui /
      # 5300004 SathiyarajPeriyannan.vsphere). Real ansible-core keeps such
      # a leaf as a FORWARDING-undefined value inside the vars scope and
      # only fails when a template actually touches it; krikri's engine
      # scope is eagerly built JSON, so an unmarked leaf survived the walk
      # as its raw `{{ bind_addr }}` text and a template that read it
      # rendered that file-destined text verbatim (rc=0) where
      # ansible-playbook died with `'bind_addr' is undefined`. The walk has
      # already proved the leaf bottoms out at a name set nowhere, so the
      # marker carries the exception's own innermost message - the engine
      # scope's conversion (TemplateActionPlugin#engine_scope_value) turns
      # it into a strict Undefined there, without any re-probe (a fresh
      # probe would re-run a side-effecting lookup the walk already ran
      # once). Raises the original error itself when neither carve-out
      # applies; hands back the walk's own leaf value otherwise.
      private def self.mark_deferred_undefined_leaf(e : Krikri::UndefinedVariableError, raw : String,
                                                    value : JSON::Any,
                                                    deferred_leaves : Hash(String, String)?,
                                                    host_name : String? = nil, owner : String? = nil,
                                                    path : Array(String) = [] of String) : JSON::Any
        message = e.message || "undefined variable"
        unless deferred_leaves
          # No collecting walk: leave the raw template text so an access
          # that never reads this leaf succeeds (issue #422), and record
          # it so a strict span that DOES see the text in its output can
          # fail on the read (VarSubstitutor.deferred_leaf_leak_info).
          blamed = e.blamed_name || Krikri.undefined_message_blamed_name(message)
          origin = owner ? VarSubstitutor.published_var_origin(host_name, owner, path) : nil
          VarSubstitutor.record_deferred_leaf(raw, message, blamed, origin)
          return value
        end
        deferred_leaves[raw] = message
        JSON::Any.new(UNDEFINED_LEAF_MARKER_OPEN + message + UNDEFINED_LEAF_MARKER_CLOSE)
      end

      # The `{{ dict.update(other) }}{{ dict }}` mutate-for-side-effect-
      # then-reread idiom (both operands bare names): perform dict.update's
      # own shallow-merge, top-level-key-overrides semantics, and persist
      # the merge back onto the target variable (matching Python's real
      # in-place mutation, visible to any LATER reference of it too - not
      # just this one). Returns nil for anything that doesn't match this
      # exact shape, so the caller falls through to the general
      # string-rendering path.
      private def self.update_then_reread_merge(raw : String, substitutor : VarSubstitutor) : JSON::Any?
        # Binary/non-UTF-8 strings reach here during scope preparation too;
        # PCRE2 raises on an invalid UTF-8 subject, and this ASCII template
        # idiom can never match one anyway. Leave it for the consumer.
        return nil unless raw.valid_encoding?
        m = UPDATE_THEN_REREAD_RE.match(raw.strip) || return nil
        target_name, arg_name = m[1], m[2]
        target = substitutor.vars[target_name]?
        arg = substitutor.vars[arg_name]?
        return nil unless target && target.raw.is_a?(Hash) && arg && arg.raw.is_a?(Hash)

        # Each dict's OWN values need the same recursive re-render
        # every other nested-template value in this codebase gets
        # (see #rerender_nested_templates just below) - found live
        # via jtyr.nsswitch's real `nsswitch__default` (round
        # confirm-860s): every one of its values is itself a bare
        # `{{ nsswitch_passwd }}`-style indirection to a real list.
        # Merging the RAW dict (unrendered `{{ }}` text still in
        # every value) silently corrupted the rendered
        # /etc/nsswitch.conf - `{{ val | join(' ') }}` treated the
        # literal template text as a string and iterated its
        # CHARACTERS, one per line, which broke NSS `passwd:`
        # resolution (and `sudo`, and the whole host) instead of
        # raising anything - confirmed on a real host before this
        # fix, not merely theorized.
        merged = rerender_nested_templates(target, substitutor).as_h.dup
        rerender_nested_templates(arg, substitutor).as_h.each { |key, val| merged[key] = val }
        merged_json = JSON::Any.new(merged)
        substitutor.vars[target_name] = merged_json
        merged_json
      end

      # A nested-template variable whose ENTIRE value (no other literal
      # characters around it) is a `{{ }}` expression can itself render to
      # a real array/dict - substitutor.substitute always returns a
      # formatted STRING, so this re-parses the render back (the JSON
      # parse-back every other rerender site already does;
      # robertdebock.docker's `_docker_pip_packages[...]` default was the
      # one gap). Rules:
      # - Restricted to a PURE `{{ }}` value (the same line
      #   VariableLookup#rerender_if_templated draws): literal characters
      #   outside the span stay literal - geerlingguy.nginx's
      #   `nginx_worker_processes: '"{{ ... }}"'` deliberately renders the
      #   quoted string `"1"`, and reparsing that would strip the quotes
      #   Ansible keeps.
      # - Parse-back only when the rendered text is container-SHAPED
      #   (`[...]`/`{...}`): Ansible's default (non-jinja2_native)
      #   templating does NOT re-infer a scalar type from rendered text, so
      #   a rendered "3" stays the string "3" through any number of
      #   indirections (buluma.bind's `bind_python_version == '3'` broke
      #   once numeric-looking strings were re-typed).
      # - Exact "True"/"False"/"None" however IS re-typed natively: those
      #   are Python's own repr of a boolean/None, and Ansible's templar
      #   preserves a whole-single-template value's native TYPE
      #   (galaxyproject.postfix's `__postfix_debian`, round 812025) - the
      #   string "False" is non-empty and therefore always truthy to Jinja,
      #   so a nested ternary conditioned on it picked the wrong branch.
      #   Exact-match only, so a string that merely begins with those
      #   letters is untouched.
      private def self.render_pure_mustache_value(rendered : String, stripped : String, substitutor : VarSubstitutor) : JSON::Any
        stripped_rendered = rendered.strip
        # A rendered output that STARTS WITH `{{` is always string TEXT
        # containing braces (any real container render - JSON or Python
        # repr - starts `{"`/`{`/`[`), never a container literal. Treating
        # it as one re-evaluated the output's inner text as an expression,
        # and the engine silently evaluated only the part before the first
        # unquoted `}}` (`'{{' }} literal {{ '}}'` -> `{{`), truncating a
        # perfectly good string render.
        if stripped_rendered.starts_with?("{{")
          JSON::Any.new(rendered)
        elsif stripped_rendered.starts_with?('[') || stripped_rendered.starts_with?('{')
          # A container literal built from a Python-style dict/set
          # expression (`{ 'Virtual': v } if cond else { 'X': y }`,
          # jtyr.motd's own motd_info__default) finalizes to
          # single-quoted Python-repr text ("{'Virtual': 'NO'}"),
          # which is not valid JSON - JSON.parse fails, and used to
          # fall all the way back to a plain STRING here, so a later
          # `{% for key, value in item %}` over it crashed with
          # "cannot unpack multiple values" instead of seeing the
          # real dict (confirmed live against a real host running
          # jtyr.motd). Falling back to a genuine STRUCTURAL
          # evaluation (`evaluate_value!`, already used elsewhere for
          # exactly this "get the real structured value, not a
          # stringify-then-reparse round trip" need) instead of
          # giving up to a plain string recovers the real
          # array/dict without the JSON-text detour at all.
          inner = VarSubstitutor.whole_span_expression(stripped)
          structured = begin
            JinjaRenderer.new(substitutor.vars).evaluate_value!(inner)
          rescue e
            Rerender.re_raise_recursion(e)
            nil
          end
          (BigJson.parse(rendered) rescue nil) || structured || JSON::Any.new(rendered)
        elsif stripped_rendered.in?("True", "False", "None")
          Krikri.parse_json_or_python_literal(stripped_rendered)
        else
          JSON::Any.new(rendered)
        end
      end

      # Ansible's recursive re-templating applies at every level of a nested
      # structure, not just a top-level scalar (geerlingguy.postgresql's
      # `auth_method: "{{ postgresql_auth_method }}"` nested inside a list
      # of dicts once landed unrendered in pg_hba.conf): this walks
      # Array/Hash values recursively, re-rendering every String leaf that
      # still contains "{{". Exposed as a class method so FilterEngine and
      # ExpressionEvaluator apply the identical recursive re-render.
      #
      # *owner* is the variable binding the value was read through, when the
      # caller knows it, and it narrows a `!unsafe` text's verdict to that
      # binding (UnsafeValues.unsafe_for?, issue #2918). It travels into the
      # container arms - a nested leaf is still part of the variable the
      # author declared it under - and include_vars's `name:` wrap records
      # the new root as a binding too (UnsafeValues.alias_binding).
      def self.rerender_nested_templates(value : JSON::Any, substitutor : VarSubstitutor, defer_unresolved : Bool = false, deferred_leaves : Hash(String, String)? = nil, boxed_cell : Array(KrikriJinja::AnyValue?)? = nil, owner : String? = nil, path : Array(String) = [] of String) : JSON::Any
        case raw = value.raw
        when String
          rerender_string_value(raw, value, substitutor, defer_unresolved, deferred_leaves, boxed_cell, owner, path)
        when Array
          rerender_array_items(raw, substitutor, defer_unresolved, deferred_leaves, owner, path)
        when Hash
          rendered = Hash(String, JSON::Any).new(initial_capacity: raw.size)
          raw.each { |key, item| rendered[key] = rerender_nested_templates(item, substitutor, defer_unresolved, deferred_leaves, owner: owner, path: path + [key]) }
          JSON::Any.new(rendered)
        else
          value
        end
      end

      # #rerender_nested_templates' list arm, which announces the reads real
      # ansible never makes rather than truncating the list.
      #
      # Real templates a container's items lazily and IN ORDER, and an item
      # that bottoms out at a name set nowhere ends that render: every item
      # after it stays unrendered, so the reads it would have made never
      # happen. One item's text can still be needed (a filter chain that only
      # counts, sorts or indexes the list must see them all, and #422 keeps a
      # deferred ITEM itself raw for exactly that reason), so the walk keeps
      # rendering them and silences the fact reads instead. timorunge
      # .freeipa_client's install options put an undefined `--domain=` item
      # before a `default(ansible_fqdn)` one, `| join` raises on the first,
      # and real printed no INJECT_FACTS_AS_VARS block at all where rendering
      # the last item printed one (issue #2252).
      private def self.rerender_array_items(raw : Array(JSON::Any), substitutor : VarSubstitutor, defer_unresolved : Bool, deferred_leaves : Hash(String, String)?, owner : String? = nil, path : Array(String) = [] of String) : JSON::Any
        past_unresolvable = false
        rendered = raw.map_with_index do |item, index|
          if past_unresolvable
            VarSubstitutor.suppress_eager_scope_deprecations do
              rerender_nested_templates(item, substitutor, defer_unresolved, deferred_leaves, owner: owner, path: path + [index.to_s])
            end
          else
            deferrals_before = VarSubstitutor.deferred_leaf_count
            value = rerender_nested_templates(item, substitutor, defer_unresolved, deferred_leaves, owner: owner, path: path + [index.to_s])
            # Only a DEFERRAL ends real's render. A missing name the item's
            # own template tolerates (`default()`, `is defined`) renders
            # there, so the walk goes on past it, as does one this walk
            # would raise on instead of deferring.
            past_unresolvable = defer_unresolved &&
                                (VarSubstitutor.deferred_leaf_count > deferrals_before ||
                                 still_unresolved_leaf?(item, value))
            value
          end
        end
        JSON::Any.new(rendered)
      end

      private def self.still_unresolved_leaf?(item : JSON::Any, value : JSON::Any) : Bool
        source = item.raw.as?(String)
        output = value.raw.as?(String)
        return false unless source && output && source == output
        source.includes?("{{") || source.includes?("{%") || source.includes?("{#")
      end
    end
  end
end
