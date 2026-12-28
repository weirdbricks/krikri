require "json"
require "../unsafe_values"
require "./expression_evaluator"
require "./quote_scan_state"
require "./jinja_renderer"

module Krikri
  module VariableSubstitutor
    # Python str() formatting of a float: non-finite values render as
    # "inf"/"-inf"/"nan" (Crystal's Float64#to_s says "Infinity"/"NaN")
    # and finite values use Python's repr spelling (issue #2857).
    def self.py_float_str(value : Float64) : String
      KrikriJinja.format_float(value)
    end

    # VariableLookup - Handles all forms of variable access
    # - Simple: {{ myvar }}
    # - Nested: {{ user.name.first }}
    # - Indexed: {{ array[0] }}, {{ dict['key'] }}
    class VariableLookup
      REGEX_METHOD_SPLIT      = /^split\(\s*(['"])(.*)\1\s*\)$/
      REGEX_METHOD_FIND       = /^find\(\s*(['"])(.*)\1\s*\)$/
      REGEX_METHOD_LSTRIP     = /^lstrip\(\s*(?:(['"])(.*)\1\s*)?\)$/
      REGEX_METHOD_RSTRIP     = /^rstrip\(\s*(?:(['"])(.*)\1\s*)?\)$/
      REGEX_METHOD_STRIP      = /^strip\(\s*(?:(['"])(.*)\1\s*)?\)$/
      REGEX_METHOD_LOWER      = /^lower\(\s*\)$/
      REGEX_METHOD_UPPER      = /^upper\(\s*\)$/
      REGEX_METHOD_STARTSWITH = /^startswith\(\s*(['"])(.*)\1\s*\)$/
      REGEX_METHOD_ENDSWITH   = /^endswith\(\s*(['"])(.*)\1\s*\)$/
      REGEX_METHOD_JOIN       = /^join\(\s*(.+?)\s*\)$/
      REGEX_METHOD_GET        = /^get\(\s*(.+)\s*\)$/

      # Characters whose presence in a bracket index means the index is a
      # Jinja expression ansible evaluates before subscripting (concat
      # `~`, arithmetic, call parens), not a literal/identifier key. A
      # quoted literal never reaches this check; an engine failure or a
      # non-key-shaped result keeps the literal-key fall-through.
      COMPUTED_INDEX_CHARS = {'~', '+', '*', '/', '%', '(', ')'}

      @vars : Hash(String, JSON::Any)

      # The host whose hostvars entry the CURRENT resolve is walking
      # within, when it descended through `hostvars[<host>]` - values
      # fetched inside that entry re-render in THAT host's scope (Ansible's
      # HostVarsVars templar), not the reading host's. Scoped per public
      # entry point, so one lookup object reused across expressions never
      # leaks one expression's origin into the next; the resolve_simple/
      # resolve_nested fallback in #resolve_index_key clears it too, since
      # an index key is the READING host's data.
      @origin : String? = nil

      # Whether quoted-literal escapes are decoded while resolving this
      # lookup. Conditional expressions (when:/assert:) follow Python/Jinja
      # string-literal decoding, while inline `{{ }}` templating keeps
      # escapes verbatim (ansible-core's inline lexer doubles backslashes).
      @decode_escapes : Bool = false

      # Set when a bracket walk missed on a non-string (typed) dict key,
      # so #resolve_indexed does not hand the expression to the engine's
      # plain-string-key fallback and silently match a string key like "1".
      @typed_index_miss : Bool = false

      def initialize(@vars : Hash(String, JSON::Any), @decode_escapes : Bool = false)
      end

      private def decoded_literal(text : String) : String
        @decode_escapes ? ConditionalEvaluator.decode_jinja_escapes(text) : text
      end

      private def with_reading_origin(& : -> T) : T forall T
        saved = @origin
        @origin = nil
        begin
          yield
        ensure
          @origin = saved
        end
      end

      # Unsafe gate (see VarSubstitutor.unsafe_root?): a value resolved
      # through an execution-resolved root (registered result / set_fact /
      # fact / loop item) is never re-rendered, no matter how much its text
      # looks like a template - ansible-core marks module results and
      # facts AnsibleUnsafe. Every rerender_if_templated call site here
      # consults this with the expression it resolved FROM.
      private def unsafe_root?(expr : String?) : Bool
        VarSubstitutor.unsafe_root?(@vars, expr)
      end

      # Simple variable lookup
      def simple(name : String) : String
        with_reading_origin do
          resolve_simple(name).try { |v| format_value(v) } || "undefined"
        end
      end

      # Nested variable access
      # Example: user.name, config.database.host
      def nested(expr : String) : String
        with_reading_origin do
          resolve_nested(expr).try { |v| format_value(v) } || "undefined"
        end
      end

      # Indexed access (array or hash)
      # Example: mylist[0], mydict['key']
      def indexed(expr : String) : String
        with_reading_origin do
          resolve_indexed(expr).try { |v| format_value(v) } || "undefined"
        end
      end

      # Public re-render entry for consumers that fetch a value by NAME at
      # runtime (the vars lookup plugin) rather than through a `{{ }}`
      # reference: Ansible's vars lookup runs the found value through the
      # templar, so a lazily-templated role var renders at the lookup
      # instead of surfacing as raw `{{ }}` text (round 5250000).
      def rerender_var_value(value : JSON::Any, source_expr : String? = nil) : JSON::Any
        return value if source_expr && unsafe_root?(source_expr)
        return value if source_expr && HostvarsContext.origin_unsafe?(@vars, source_expr)
        return value if source_expr && (raw = value.raw).is_a?(String) && VarSubstitutor.verbatim_value?(@vars, source_expr, raw)
        rerender_if_templated(value)
      end

      # Resolves any access form to its raw JSON::Any value (nil if
      # undefined) rather than a pre-stringified String - used by
      # FilterEngine so a filter chain (`{{ x | sort | join(',') }}`)
      # keeps real array/hash structure between filters.
      def resolve(expr : String) : JSON::Any?
        with_reading_origin do
          # The expression's own read paths, so a name reached through a
          # dotted access narrows to the members it reads; an untagged
          # sibling must not warn (issue #2183).
          VariableSubstitutor::ExpressionReadPaths.with_scope(expr, @vars) do
            resolve_scoped(expr)
          end
        end
      end

      private def resolve_scoped(expr : String) : JSON::Any?
        expr = expr.strip
        top_level_bracket = top_level_char_index(expr, '[')
        top_level_paren = top_level_char_index(expr, '(')
        top_level_dot = top_level_char_index(expr, '.')

        # Only a TOP-LEVEL `[` before any top-level `(` is an index
        # access: a bracket inside a call argument (`d.get(a['k'])`,
        # prometheus.prometheus.node_exporter) belongs to the call, not
        # the outer expression. A genuine indexed expression with a
        # dotted base (`ansible_facts.getent_passwd[item][4]`) still
        # routes here; resolve_indexed delegates its dotted prefix to
        # resolve_nested.
        if top_level_bracket && (!top_level_paren || top_level_bracket < top_level_paren)
          resolve_indexed(expr)
        elsif top_level_dot
          resolve_nested(expr)
        else
          resolve_simple(expr)
        end
      end

      # Depth-aware search for the first TOP-LEVEL occurrence of *char*
      # (outside quotes and bracketing). A char that is itself an opener
      # is reported before the depth adjustment rather than swallowed into
      # depth.
      private def top_level_char_index(expr : String, char : Char) : Int32?
        depth = 0
        quote_state = QuoteScanState.new

        expr.each_char.with_index do |itm, i|
          if quote_state.quoted?
            quote_state.feed(itm)
          elsif quote_state.enter(itm)
          elsif depth == 0 && itm == char
            return i
          elsif "([{".includes?(itm)
            depth += 1
          elsif ")]}".includes?(itm)
            depth -= 1
          end
        end

        nil
      end

      # Same depth-aware scan as #top_level_char_index, generalized to a
      # word (mirrors ExpressionEvaluator's private
      # #top_level_keyword_index); a naive `includes?` would fire on an
      # operator nested inside a quoted literal or bracketed operand.
      private def top_level_keyword_index(expr : String, keyword : String) : Int32?
        depth = 0
        quote_state = QuoteScanState.new

        expr.each_char.with_index do |itm, i|
          if quote_state.quoted?
            quote_state.feed(itm)
          elsif quote_state.enter(itm)
          elsif depth == 0 && expr[i, keyword.size]? == keyword
            return i
          elsif "([{".includes?(itm)
            depth += 1
          elsif ")]}".includes?(itm)
            depth -= 1
          end
        end

        nil
      end

      # Finds the `]` matching the `[` at *open_pos*, respecting nested
      # brackets and quoted strings (a plain `index(']')` stops at the
      # inner close of an indexed key like
      # `handler[ansible_facts['service_mgr']]`).
      private def matching_bracket_close(suffix : String, open_pos : Int32) : Int32?
        depth = 0
        quote_state = QuoteScanState.new

        (open_pos...suffix.size).each do |i|
          itm = suffix[i]
          if quote_state.quoted?
            quote_state.feed(itm)
          elsif quote_state.enter(itm)
          elsif "([{".includes?(itm)
            depth += 1
          elsif ")]}".includes?(itm)
            depth -= 1
            return i if depth == 0 && itm == ']'
          end
        end

        nil
      end

      # Walks a dotted/indexed suffix (`.stat.exists`, "[0].name",
      # ".days") against an already-resolved value, for callers that
      # computed the base themselves (`( a - b ).days` walks the result,
      # not a variable literally named "( a - b )").
      #
      # *walk_root* is the original variable expression when the walk
      # started from a @vars name; each step then re-renders the fetched
      # value before the next step, matching ansible-core 2.21.6 lazy
      # per-access templating (issue #2793). A computed result passes nil
      # and stays verbatim.
      def walk(start : JSON::Any, suffix : String, walk_root : String? = nil) : JSON::Any?
        with_reading_origin do
          walk_scoped(start, suffix, walk_root)
        end
      end

      private def walk_scoped(start : JSON::Any, suffix : String, walk_root : String? = nil) : JSON::Any?
        current = start
        pos = 0
        render_steps = walk_root.try { |root| !unsafe_root?(root) } || false

        while pos < suffix.size
          return nil unless current
          # A step's fetched value is where the NEXT step indexes in; if
          # it is still an unrendered play-var template (`cfg2['mm']
          # ['large']['provider']`, issue #2793) render it first.
          current = rerender_if_templated(current) if render_steps

          case suffix[pos]
          when '.'
            pos += 1
            dot_start = pos
            while pos < suffix.size && suffix[pos] != '.' && suffix[pos] != '['
              pos += 1
            end
            part = suffix[dot_start...pos]
            # Dotted numeric chains (`.0.0`) walk into nested lists/
            # dicts; apply_dotted_parts shares Hash lookup, string
            # methods and Array numeric-dot indexing with resolve_nested
            # (round 813338, xolyu.mariadb).
            current = apply_dotted_parts(current, [part])
          when '['
            close = matching_bracket_close(suffix, pos)
            return nil unless close
            current = index_into(current, resolve_index_key(suffix[(pos + 1)...close]))
            pos = close + 1
          else
            return nil
          end
        end

        current
      end

      private def resolve_simple(name : String) : JSON::Any?
        name = name.strip
        value = @vars[name]?
        # ansible-core 2.19.11 emits the play_hosts read deprecation each
        # time the magic variable resolves; its Origin comes from the
        # fiber's current render/param context (a read with no
        # reproducible Origin stays silent).
        Krikri::ResultDisplay.emit_play_hosts_deprecation(VarSubstitutor.play_hosts_read_origin) if value && name == "play_hosts"
        # ansible-core 2.21's internal-`vars`-dict deprecation (issue
        # #1028): resolving the `vars` name IS the tagged dict read;
        # Origin'd like the play_hosts read above.
        VarSubstitutor.emit_vars_dict_deprecation(VarSubstitutor.vars_dict_read_origin) if value && name == "vars"
        emit_fact_deprecation(name) if value
        # A task `vars:` value that rendered eagerly at vars-context build
        # recorded its fact readings for the consuming render
        # (VarSubstitutor.capture_var_deprecations).
        VarSubstitutor.flush_pending_var_deprecations(name) if value
        # The read's own provenance, for a filter that deprecates its INPUT
        # (see VarSubstitutor#opaque_value_origin).
        VarSubstitutor.note_prepared_value(VarSubstitutor.host_from_vars(@vars), name, value, value) if value
        typed(value)
      end

      # A value fetched from the vars structure, with an `!unsafe` scalar's
      # native YAML type restored (see UnsafeValues#with_native_type):
      # ansible-core types the tagged value at load time, so every read -
      # a filter chain head, a comparison operand, a nested member - must
      # see the bool/int/float/null it holds, not the text it was written
      # as.
      private def typed(value : JSON::Any?) : JSON::Any?
        value.try { |resolved| UnsafeValues.with_native_type(resolved) }
      end

      # ansible-core 2.21's INJECT_FACTS_AS_VARS deprecation fires when a
      # template RESOLVES a top-level fact alias - not when the fact is
      # only stored - so the read sites here (and JinjaVarResolver's) are
      # where real prints it. The Origin is the position of whatever value
      # real was templating at that moment
      # (VarSubstitutor#fact_read_origin).
      private def emit_fact_deprecation(name : String) : Nil
        # A loop item that IS a deprecated fact's own value trips the
        # deprecation again on every read, at this operation's site (see
        # VarSubstitutor#emit_loop_item_fact_deprecation).
        VarSubstitutor.emit_loop_item_fact_deprecation(name)
        # A value that came straight out of the `vars` dict still carries
        # its deprecation tag, so reading it trips it again (see
        # VarSubstitutor#set_vars_dict_tagged_name).
        VarSubstitutor.emit_vars_dict_tagged_value_deprecation(name, @vars)
        return unless VarSubstitutor.top_level_fact_name?(name, @vars)
        VarSubstitutor.emit_fact_deprecation(VarSubstitutor.fact_read_origin(name),
          VarSubstitutor.tagged_value_write(@vars, name))
      end

      # A dotted/bracket access landing on the deprecated leaf itself is
      # a read of the tagged value and warns, while every other leaf of
      # the same container stays silent (live-verified vs 2.21.6).
      private def emit_skipped_reason_leaf_read(container : JSON::Any, part : String) : Nil
        return unless part == "skipped_reason"
        return unless Krikri::ResultDisplay.deprecated_skipped_reason_result?(container)
        Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
      end

      # What a dict subscript read owes ansible besides the value: a
      # missing key trips the same strict-undefined signal the dotted
      # form raises, a fetched STRING key whose value is the deprecated
      # skipped_reason leaf warns, and a fetched hostvars entry re-anchors
      # the Origin to that host.
      private def note_dict_read(current : JSON::Any, key : String | Int32 | Float64, fetched : JSON::Any?) : Nil
        unless fetched
          KrikriJinja.note_miss
          return
        end
        return unless key.is_a?(String)
        emit_skipped_reason_leaf_read(current, key)
        enter_hostvars_origin(current, key)
      end

      # Marks *host* as the origin host when *current* IS the hostvars
      # magic container and *key* fetched one of its entries - every
      # later fetch inside that entry (and every internal re-render of a
      # fetched value) then renders in that host's scope. Identity check,
      # not name check: a plain variable the play names "hostvars" is
      # not the magic.
      private def enter_hostvars_origin(current : JSON::Any, key : String) : Nil
        return if @origin
        hostvars_raw = @vars["hostvars"]?.try(&.raw)
        return unless hostvars_raw.is_a?(Hash)
        current_hash = current.raw
        return unless current_hash.is_a?(Hash) && current_hash.same?(hostvars_raw)
        @origin = key
      end

      private def templated_value?(raw : String) : Bool
        raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
      end

      private def parse_rendered_value(rendered : String) : JSON::Any
        Krikri.parse_json_or_python_literal(rendered)
      end

      # Ansible's recursive re-templating: a role var whose own value is a
      # stored `{{ }}` string renders before a dotted/bracket step walks
      # into it (robertdebock.bootstrap's `bootstrap_facts_packages`,
      # round 18).
      private def rerender_if_templated(value : JSON::Any) : JSON::Any
        return value unless (raw = value.raw).is_a?(String) && templated_value?(raw)
        return value if UnsafeValues.verbatim?(raw)

        VarSubstitutor.note_bare_fact_template(raw, @vars)

        # Inside a hostvars entry (@origin) the value re-renders in that
        # host's scope, not the reading host's.
        render_vars = if origin = @origin
                        HostvarsContext.merged_vars(origin, @vars) || @vars
                      else
                        @vars
                      end

        # Depth guard shared with Rerender.if_templated: a mutually-
        # templated var pair must fail with ansible-core's recursive-loop
        # error, not overflow the stack.
        Rerender.with_depth_guard do
          # Register the leaf being prepared so a fact read inside points
          # the INJECT_FACTS_AS_VARS deprecation at the nested leaf
          # (issue #1030).
          VarSubstitutor.with_preparing_leaf(raw) do
            rendered = VarSubstitutor.with_stored_value_render { rerender_if_templated_inner(raw, render_vars) }
            VarSubstitutor.note_bare_fact_value(raw, render_vars, rendered)
            rendered
          end
        end
      end

      # Full-template re-render for block tags/comments or a value with
      # literal text around/multiple `{{ }}` spans. Inside a strict
      # templating operation the inner render is strict too
      # (live-verified vs 2.19.11). A template producing zero output nodes
      # is None, not "" (issue #388).
      private def rerender_full_template(render_vars : Hash(String, JSON::Any), raw : String) : JSON::Any
        rendered = strict_span_substitute(render_vars, raw) ||
                   parse_rendered_value(JinjaRenderer.new(render_vars).render(raw))
        # Same observed ansible behaviour as JinjaRenderer#
        # rerender_string_value: a template that produces ZERO output
        # nodes - block tags/comments only - is None, not "".
        return JSON::Any.new(nil) if (text = rendered.as_s?) && Rerender.zero_output_blank?(raw, text)
        rendered
      end

      # The strict-span half of the re-render paths: when the OUTER
      # templating operation is strict, re-render *raw* through the full
      # strict pipeline so a consumed missing attribute raises at the use
      # site. nil when no strict span is active.
      private def strict_span_substitute(render_vars : Hash(String, JSON::Any), raw : String) : JSON::Any?
        return nil unless VarSubstitutor.strict_span_active?
        parse_rendered_value(VarSubstitutor.new(vars: render_vars).substitute(raw, strict: true))
      end

      private def rerender_if_templated_inner(raw : String, render_vars : Hash(String, JSON::Any)) : JSON::Any
        # Block tags/comments need the full renderer - ExpressionEvaluator
        # only knows `{{ }}` spans. A non-whole-span value
        # (`"{{ path }}/nginx.conf"`, surrounding whitespace, or multiple
        # spans like `"{{ v }}-{{ r }}"`) also needs it because
        # ExpressionEvaluator expects a bare expression, not mixed text
        # (Oefenweb.nginx, round 18).
        whole_span = Rerender.whole_span_exact?(raw)
        unless whole_span
          return rerender_full_template(render_vars, raw)
        end

        inner = VarSubstitutor.whole_span_expression(raw)
        # Whole-single-span values keep the expression's NATIVE type
        # (ansible-core 2.19 native typing, see
        # Rerender.whole_span_structured): `{{ 42 }}` is the int 42,
        # `{{ '42' }}` the str "42". nil (undefined, engine failure) falls
        # back to the render path below.
        structured = Rerender.whole_span_structured(render_vars, raw)
        return structured if structured
        # Same strict-span propagation as the mixed path above: a
        # consumed missing attribute inside the value raises at the use
        # site.
        strict_span_substitute(render_vars, raw).try { |value| return value }
        rendered = ExpressionEvaluator.new(render_vars).evaluate(inner)
        parse_rendered_value(rendered)
      end

      private def resolve_nested_base(part : String) : JSON::Any?
        if literal = quoted_literal(part)
          JSON::Any.new(literal)
        elsif hash_literal_expr?(part)
          # A literal Jinja dict as the dotted-path base
          # (`{'x86_64': 'amd64', ...}.get(key, default)`): the base is a
          # literal, not a variable name, so reuse ExpressionEvaluator's
          # dict-literal parser (prometheus.prometheus.node_exporter).
          rendered = ExpressionEvaluator.new(@vars).evaluate(part)
          parse_rendered_value(rendered)
        else
          if @vars.has_key?(part)
            emit_fact_deprecation(part)
            # The `vars.x` shape of the internal-`vars`-dict read (issue
            # #1028) - the base name resolution is the tagged dict access.
            VarSubstitutor.emit_vars_dict_deprecation(VarSubstitutor.vars_dict_read_origin) if part == "vars"
          end
          typed(@vars[part]?)
        end
      end

      private def resolve_nested(expr : String) : JSON::Any?
        parts = split_dotted_parts(expr)
        # `' '.join(my_list)` - split_dotted_parts splits the quoted
        # receiver correctly (parts[0] == "' '", parts[1] ==
        # "join(my_list)"); resolve_nested_base handles the literal base
        # (Oefenweb.fail2ban).
        current = resolve_nested_base(parts[0])
        return nil unless current
        current = rerender_if_templated(current) unless unsafe_root?(expr)

        apply_dotted_parts(current, parts[1..-1], expr)
      end

      # Jinja2 3.x groupby yields _GroupTuple namedtuples (grouper/list
      # fields that also tuple-index). The groupby filter emits a
      # 2-element array, so these names resolve to the pair's elements.
      private def groupby_pair_attr(raw : Array(JSON::Any), part : String) : JSON::Any?
        return nil unless raw.size == 2 && (part == "grouper" || part == "list")
        raw[part == "grouper" ? 0 : 1]
      end

      # The dotted-suffix walking loop `resolve_nested` runs after
      # resolving its base; #apply_method_suffix also uses it for a
      # computed base (`lookup(...).method()`).
      #
      # *walk_root* is set only when *current* came from a @vars name
      # (resolve_nested): a fetched step value renders before the next
      # step indexes into it (issue #2793). A computed base
      # (lookup()/paren result) passes nil and stays verbatim.
      private def apply_dotted_parts(current : JSON::Any, parts : Array(String), walk_root : String? = nil) : JSON::Any?
        render_steps = walk_root.try { |root| !unsafe_root?(root) } || false
        parts.each do |part|
          current = rerender_if_templated(current) if render_steps
          current = apply_one_dotted_part(current, part)
          return nil unless current
        end

        current
      end

      # Array branch of #apply_one_dotted_part: numeric dot-indexing
      # into a list (`item.1` means `item[1]`), Jinja2's attribute-to-item
      # fallback (buluma.dotfiles gates on `item.1.stdout`). A non-numeric
      # part is a strict-undefined attribute miss; a numeric index is
      # owned by the bracket-index wording.
      private def apply_list_dotted_part(raw : Array(JSON::Any), part : String) : JSON::Any?
        if (pair = groupby_pair_attr(raw, part))
          return pair
        end
        index = part.to_i?
        # A non-numeric dot part against a list is Python's "object of
        # type 'list' has no attribute 'x'" miss - signal it for the
        # strict probe. A NUMERIC index is owned by the bracket-index
        # wording machinery and stays unsignaled.
        KrikriJinja.note_miss unless index
        return nil unless index
        index += raw.size if index < 0
        return nil unless index >= 0 && index < raw.size
        typed(raw[index])
      end

      # One dotted step of #apply_dotted_parts (split out for ameba's
      # cyclomatic-complexity ceiling).
      private def apply_one_dotted_part(current : JSON::Any, part : String) : JSON::Any?
        dict_method = hash_method_call(current, part)
        return dict_method if dict_method

        string_method = string_method_call(current, part)
        return string_method if string_method

        case raw = current.raw
        when Hash
          fetched = current[part]?
          # A missing key on a RESOLVED dict is a strict-undefined miss
          # signal (see Krikri.strict_undefined_probe_message) - the
          # probe, not this lookup, decides whether the miss was
          # consumed or tolerated.
          KrikriJinja.note_miss unless fetched
          return nil unless fetched
          emit_skipped_reason_leaf_read(current, part)
          enter_hostvars_origin(current, part)
          typed(fetched)
        when Array
          apply_list_dotted_part(raw, part)
        else
          # `.attr` on a scalar (str/int/bool/None) - Python's "object of
          # type 'str' has no attribute 'x'" - same miss signal.
          KrikriJinja.note_miss
          nil
        end
      end

      # Applies a dotted/method-call suffix (e.g. "splitlines()" after a
      # `lookup(...)` call) to an already-resolved value (round 199,
      # bodsch.tomcat).
      def apply_method_suffix(current : JSON::Any, suffix : String) : JSON::Any?
        return current if suffix.empty?

        with_reading_origin do
          suffix = suffix[1..] if suffix.starts_with?('.')
          apply_dotted_parts(current, split_dotted_parts(suffix))
        end
      end

      # Splits a dotted path on top-level "." only - outside quotes and
      # parens - so `distribution_version.split('.')[0]` keeps
      # "split('.')" whole for string_method_call.
      private def split_dotted_parts(expr : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        depth = 0
        quote_char = nil.as(Char?)

        expr.each_char do |char|
          if quote_char
            current << char
            quote_char = nil if char == quote_char
            next
          end

          case char
          when '\'', '"'
            quote_char = char
            current << char
          when '('
            depth += 1
            current << char
          when ')'
            depth -= 1
            current << char
          when '.'
            if depth == 0
              parts << current.to_s
              current = String::Builder.new
            else
              current << char
            end
          else
            current << char
          end
        end
        parts << current.to_s
        parts
      end

      # Python string method-call syntax for split/find/strip/lower/upper
      # on a String receiver (`distribution_version.split('.')[0]`).
      private def string_method_core_call(text : String, part : String) : JSON::Any?
        if part == "split()"
          # Python `str.split()` with no separator splits on whitespace
          # runs and drops empty pieces (robertdebock.bootstrap, round 18).
          return JSON::Any.new(text.split.map { |piece| JSON::Any.new(piece) })
        end

        if match = part.match(REGEX_METHOD_SPLIT)
          sep = decoded_literal(match[2])
          raise RenderExpressionError.new("empty separator") if sep.empty?
          pieces = text.split(sep)
          return JSON::Any.new(pieces.map { |piece| JSON::Any.new(piece) })
        end

        if match = part.match(REGEX_METHOD_FIND)
          index = text.index(decoded_literal(match[2]))
          return JSON::Any.new((index ? index : -1).to_i64)
        end

        if match = part.match(REGEX_METHOD_LSTRIP)
          # Python `str.lstrip(chars)` treats chars as a character SET
          # (no arg strips whitespace); buluma.ssh_keys uses `.lstrip('/')`.
          chars = match[2]?.try { |text_chars| decoded_literal(text_chars) }
          return JSON::Any.new(strip_chars(text, chars, left: true, right: false))
        end

        if match = part.match(REGEX_METHOD_RSTRIP)
          chars = match[2]?.try { |text_chars| decoded_literal(text_chars) }
          return JSON::Any.new(strip_chars(text, chars, left: false, right: true))
        end

        if match = part.match(REGEX_METHOD_STRIP)
          chars = match[2]?.try { |text_chars| decoded_literal(text_chars) }
          return JSON::Any.new(strip_chars(text, chars, left: true, right: true))
        end

        if result = string_method_case_call(text, part)
          return result
        end

        nil
      end

      # Python `str.lower()`/`str.upper()` method-call syntax
      # (logdna.logdna's `ansible_os_family.lower()` include path).
      private def string_method_case_call(text : String, part : String) : JSON::Any?
        return JSON::Any.new(text.downcase) if part =~ REGEX_METHOD_LOWER
        return JSON::Any.new(text.upcase) if part =~ REGEX_METHOD_UPPER
        nil
      end

      # Dispatch for Python string method-call syntax on a String receiver.
      private def string_method_call(current : JSON::Any, part : String) : JSON::Any?
        return nil unless current.raw.is_a?(String)
        text = current.as_s

        if result = string_method_core_call(text, part)
          return result
        end

        if part == "splitlines()"
          # Python `str.splitlines()` semantics: empty input -> [], one
          # trailing newline adds no final empty element. This plain
          # `{{ }}` path needs it explicitly; the Jinja engine handles block-tag
          # rendering (prometheus.prometheus.node_exporter, round 22).
          lines = text.empty? ? [] of String : text.split("\n")
          lines.pop if lines.last?.try(&.empty?)
          return JSON::Any.new(lines.map { |line| JSON::Any.new(line) })
        end

        if match = part.match(REGEX_METHOD_STARTSWITH)
          return JSON::Any.new(text.starts_with?(decoded_literal(match[2])))
        end

        if match = part.match(REGEX_METHOD_ENDSWITH)
          return JSON::Any.new(text.ends_with?(decoded_literal(match[2])))
        end

        if match = part.match(REGEX_METHOD_JOIN)
          # `SEP.join(iterable)` - current is the separator; the argument
          # is a variable reference or quoted literal (reverse of
          # `list | join(sep)`).
          arg = match[1]
          items = if literal = quoted_literal(arg)
                    [JSON::Any.new(literal)]
                  else
                    @vars[arg]?.try(&.as_a?)
                  end
          return nil unless items
          # Ansible re-templates each list element too (Oefenweb.fail2ban's
          # ternary second element).
          rendered = render_join_items(items, arg)
          # Python str.join raises TypeError for any non-string element;
          # never coerce via format_value.
          rendered.each_with_index do |item, index|
            next if item.raw.is_a?(String)
            raise RenderExpressionError.new(
              "sequence item #{index}: expected str instance, #{join_type_name(item)} found")
          end
          return JSON::Any.new(rendered.map(&.as_s).join(text))
        end

        nil
      end

      # Per-element re-render for join(), split out for complexity; carries
      # the unsafe gate - elements from an execution-resolved root stay
      # verbatim.
      private def render_join_items(items : Array(JSON::Any), source_expr : String) : Array(JSON::Any)
        items.map { |item| unsafe_root?(source_expr) ? item : rerender_if_templated(item) }
      end

      # Python class name str.join's TypeError reports for a non-string
      # element. Variable-sourced YAML scalars keep their ansible datatags
      # (verified vs 2.21.6: null -> NoneType, true -> bool, int ->
      # _AnsibleTaggedInt, float -> _AnsibleTaggedFloat, containers ->
      # lazy template list/dict).
      private def join_type_name(value : JSON::Any) : String
        case value.raw
        when Nil          then "NoneType"
        when Bool         then "bool"
        when Int64, Int32 then "_AnsibleTaggedInt"
        when Float64      then "_AnsibleTaggedFloat"
        when Hash         then "_AnsibleLazyTemplateDict"
        when Array        then "_AnsibleLazyTemplateList"
        when String       then "str"
        else                   value.raw.class.to_s
        end
      end

      # Python `str.lstrip/rstrip/strip(chars)`: chars (nil == whitespace)
      # is a character set, matching Crystal's
      # String#lstrip/rstrip/strip(String).
      private def strip_chars(text : String, chars : String?, left : Bool, right : Bool) : String
        result = text
        result = chars ? result.lstrip(chars) : result.lstrip if left
        result = chars ? result.rstrip(chars) : result.rstrip if right
        result
      end

      # A whole-string quoted literal (`'sep'`, `"sep"`) - nil for
      # anything else, including a bare variable name or a literal with
      # extra text around it.
      private def quoted_literal(expr : String) : String?
        stripped = expr.strip
        return nil if stripped.size < 2
        return nil unless (stripped[0] == '\'' && stripped[-1] == '\'') || (stripped[0] == '"' && stripped[-1] == '"')
        decoded_literal(stripped[1..-2])
      end

      # A whole-string literal Jinja dict (`{'a': 1}`); parsing is
      # delegated to ExpressionEvaluator's own dict-literal support.
      private def hash_literal_expr?(expr : String) : Bool
        stripped = expr.strip
        stripped.starts_with?('{') && stripped.ends_with?('}')
      end

      # Jinja2/Python dict method-call syntax (`.keys()`, `.values()`,
      # `.items()`) on a Hash (dev-sec os_hardening's
      # `ansible_facts.getent_passwd.keys() | list`).
      private def hash_method_call(current : JSON::Any, part : String) : JSON::Any?
        return nil unless current.raw.is_a?(Hash)
        hash = current.as_h

        case part
        when "keys()"
          JSON::Any.new(hash.keys.map { |key| decoded_hash_key(key) })
        when "values()"
          JSON::Any.new(hash.values)
        when "items()"
          JSON::Any.new(hash.map { |key, value| JSON::Any.new([decoded_hash_key(key), value]) })
        else
          if match = part.match(REGEX_METHOD_GET)
            dict_get(hash, match[1])
          end
        end
      end

      # A stored dict key decoded from the engine's key marker ("\0i:7",
      # "\0b:true", ...) back to its Python scalar for .keys()/.items().
      private def decoded_hash_key(key : String) : JSON::Any
        KrikriJinja.to_json_any(KrikriJinja.decode_key(key))
      end

      # Python `dict.get(key, default=None)` method-call syntax - a
      # lookup table like `{'x86_64': 'amd64'}.get(ansible_facts[
      # 'architecture'], ansible_facts['architecture'])`
      # (prometheus.prometheus.node_exporter).
      private def dict_get(hash : Hash(String, JSON::Any), args : String) : JSON::Any?
        parts = split_top_level_comma(args)
        return nil if parts.empty?

        key = resolve_get_arg(parts[0])
        unless key
          return parts[1]? ? resolve_get_arg(parts[1]) : nil
        end

        if found = hash_lookup_typed(hash, key)
          return found
        end
        parts[1]? ? resolve_get_arg(parts[1]) : nil
      end

      # Python dict lookup by key VALUE, preserving the typed key encoding
      # YAML/template dicts store non-string keys under. A typed miss never
      # falls back to stringifying the key ("1" must not hit int 1 or vice
      # versa).
      private def hash_lookup_typed(hash : Hash(String, JSON::Any), key : JSON::Any) : JSON::Any?
        case raw = key.raw
        when String
          hash[raw]?
        when Int64, Int32
          scalar = JSON::Any.new(raw.to_i64)
          hash[KrikriJinja.dict_key(KrikriJinja.from_json_any(scalar))]?
        when Float64, Bool, Nil
          hash[KrikriJinja.dict_key(KrikriJinja.from_json_any(key))]?
        else
          return nil
        end
      end

      private def split_top_level_comma(args : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        depth = 0
        quote_state = QuoteScanState.new

        args.each_char do |char|
          if quote_state.quoted?
            current << char
            quote_state.feed(char)
          elsif quote_state.enter(char)
            current << char
          elsif "[({".includes?(char)
            depth += 1
            current << char
          elsif "])}".includes?(char)
            depth -= 1
            current << char
          elsif char == ',' && depth == 0
            parts << current.to_s.strip
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s.strip
        parts.reject(&.empty?)
      end

      private def resolve_get_arg(expr : String) : JSON::Any?
        stripped = expr.strip
        if literal = quoted_literal(stripped)
          return JSON::Any.new(literal)
        end
        return JSON::Any.new(true) if stripped == "true" || stripped == "True"
        return JSON::Any.new(false) if stripped == "false" || stripped == "False"
        return JSON::Any.new(nil) if stripped == "none" || stripped == "None"
        if int_val = stripped.to_i64?
          return JSON::Any.new(int_val)
        end
        if stripped.matches?(/\A[+-]?\d+\z/)
          return JSON::Any.new(Krikri.bigint_sentinel(stripped.lchop('+')))
        end
        if float_val = stripped.to_f64?
          return JSON::Any.new(float_val)
        end

        resolve(stripped)
      end

      # Handles a base expression (bare name or dotted path) followed by
      # `[...]` index accessors and/or further `.attr` access, chained
      # left to right - `mylist[0]`, `mydict['key']`,
      # `ansible_facts.getent_passwd[item][4]`, `results[0].stat.exists`.
      # Delegates to `walk` for everything after the base.
      private def resolve_indexed(expr : String) : JSON::Any?
        base_end = expr.index('[')
        return nil unless base_end

        base_expr = expr[0...base_end].strip
        return nil if base_expr.empty?

        current = base_expr.includes?('.') ? resolve_nested(base_expr) : resolve_simple(base_expr)
        return nil unless current

        # Re-render a bracket-indexed base that is itself unrendered
        # `{{ }}` text (`docker_repo: "{{ docker_repo_ce_stable }}"`,
        # atosatto.docker-swarm).
        current = rerender_if_templated(current) unless unsafe_root?(expr)

        saved_typed_miss = @typed_index_miss
        @typed_index_miss = false
        result = walk(current, expr[base_end..], expr)
        typed_miss = @typed_index_miss
        @typed_index_miss = saved_typed_miss
        return result if result
        # A typed (int/float) subscript that missed a host hash key is a
        # real Python miss - do NOT let the engine's plain-string-key
        # fallback turn d[1] into d["1"]. Other shapes keep the engine
        # fallback for computed keys the hand-rolled walk cannot resolve.
        return engine_indexed_lookup(expr) if current.raw.is_a?(Hash) && !typed_miss
        result
      end

      # The engine's answer for a bracket expression the hand-rolled walk
      # missed on a hash (see #resolve_indexed). Side-effecting lookups are
      # never re-run here; only an engine ValueError/TemplateError is kept
      # lenient (nil), while a plugin failure propagates.
      private def engine_indexed_lookup(expr : String) : JSON::Any?
        return nil if expr.includes?("lookup(") || expr.includes?("query(")
        JinjaRenderer.new(@vars).evaluate_value!(expr)
      rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
        raise e
      rescue
        nil
      end

      # Routes an index key that is itself bracket-indexed
      # (`handler[ansible_facts['service_mgr']]`) through the full
      # `resolve` entry point, which dispatches indexed/nested/simple
      # correctly.
      private def resolve_bracket_index_key(index_expr : String) : String | Int32 | Float64 | Nil
        return nil unless top_level_char_index(index_expr, '[')

        resolved = resolve(index_expr).try { |value| unsafe_root?(index_expr) ? value : rerender_if_templated(value) }
        coerce_index_key(resolved)
      end

      # Normalizes a resolved index key to the types a dict/array
      # subscript accepts. A FLOAT index (YAML `percona_server_version:
      # 5.7` subscripting a float-keyed map, Oefenweb.percona_server) is
      # stored in the JSON engine under its string form ("5.7"), so it
      # needs the same numeric coercion ints get.
      private def coerce_index_key(value : JSON::Any?) : String | Int32 | Float64 | Nil
        case raw = value.try(&.raw)
        when String       then raw
        when Int64, Int32 then raw.to_i
        when Float64      then raw
        end
      end

      # A `[...]` index's inner text: a quoted string literal, an integer
      # literal, a bare identifier (`list[item]`), a bracket-indexed
      # expression, or a full sub-expression with its own filter chain
      # (`rsyslog_weight_map[inner_item.type | d('rules')]`, linux-
      # system-roles/logging) or boolean value expression.
      private def resolve_index_key(index_expr : String) : String | Int32 | Float64
        if quoted = quoted_index_literal(index_expr)
          return quoted
        end
        if integer = index_expr.to_i?
          return integer
        end
        if float = index_expr.to_f64?
          return float
        end

        if key = evaluate_computed_index(index_expr)
          return key
        end

        if key = resolve_expression_index_key(index_expr)
          return key
        end

        if bracket_key = resolve_bracket_index_key(index_expr)
          return bracket_key
        end

        # A bare-identifier index key (`dict[some_var]`) must re-render an
        # unrendered `{{ }}` value before using it as the key
        # (prometheus.prometheus.node_exporter's
        # `checksums[__common_binary_basename]`, round 22). The index key
        # is the READING host's data even mid-entry-walk
        # (`hostvars['h2'].list[item]`), so resolve and re-render with the
        # origin cleared.
        resolved = with_reading_origin do
          (resolve_simple(index_expr) || resolve_nested(index_expr)).try { |value| unsafe_root?(index_expr) ? value : rerender_if_templated(value) }
        end
        coerce_index_key(resolved) || index_expr
      end

      # An index key that is itself a boolean/value expression (`a or b`,
      # `a and b`) or filter chain (`x | d('rules')`): Jinja's `or`/`and`
      # are value-selectors, so route through ExpressionEvaluator#evaluate.
      # The keyword detection is depth-aware.
      private def resolve_expression_index_key(index_expr : String) : String | Int32 | Float64 | Nil
        if top_level_keyword_index(index_expr, " or ") ||
           top_level_keyword_index(index_expr, " and ") ||
           index_expr.includes?('|')
          evaluated = begin
            VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_value!(index_expr)
          rescue
            nil
          end
          case raw = evaluated.try(&.raw)
          when String       then return raw
          when Int64, Int32 then return raw.to_i
          when Float64      then return raw
          when Bool
            return raw ? 1 : 0
          end
          rendered = ExpressionEvaluator.new(@vars).evaluate(index_expr)
          return rendered
        end

        nil
      end

      # A computed index expression resolves to the key ansible would
      # subscript with through krikri-jinja (the same engine the
      # surrounding expression evaluates through). A non-string/int/float
      # result, engine failure or undefined member returns nil so
      # resolve_index_key's literal-key branches keep answering as before.
      private def evaluate_computed_index(index_expr : String) : (String | Int32 | Float64)?
        return nil unless computed_index_expression?(index_expr)

        evaluated = begin
          VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_value!(index_expr)
        rescue
          nil
        end
        case raw = evaluated.try(&.raw)
        when String       then return raw
        when Int64, Int32 then return raw.to_i
        when Float64      then return raw
          # A Bool/Nil/Array/Hash result is not a dict key ansible could
          # subscript with either - the literal-key branches in
          # resolve_index_key keep answering those, as before.
        end
      end

      private def quoted_index_literal(index_expr : String) : String?
        # A quoted string literal spanning the WHOLE index. First/last-char
        # equality alone would also match `'nftables' ~ '.service'` and hide
        # it from the computed-expression branch (guidugli.firewall).
        return nil if index_expr.size < 2
        quote = index_expr[0]
        return nil unless quote == '\'' || quote == '"'

        i = 1
        while i < index_expr.size
          char = index_expr[i]
          if char == '\\' && i + 1 < index_expr.size
            i += 2
            next
          end
          if char == quote
            return i == index_expr.size - 1 ? decoded_literal(index_expr[1...i]) : nil
          end
          i += 1
        end
        nil
      end

      private def computed_index_expression?(index_expr : String) : Bool
        index_expr.each_char.any? { |char| COMPUTED_INDEX_CHARS.includes?(char) }
      end

      # A YAML mapping key that was an int or float is stored under the
      # engine's key marker (issue #2801), so a subscript needs that same
      # encoding. Real Python matches dict keys by value: d[5] hits the int
      # key 5, while d["5"] does not.
      private def marked_key_lookup(current : JSON::Any, key : Int32 | Float64) : JSON::Any?
        hash = current.as_h? || return nil
        scalar = key.is_a?(Int32) ? JSON::Any.new(key.to_i64) : JSON::Any.new(key)
        hash[KrikriJinja.dict_key(KrikriJinja.from_json_any(scalar))]?
      end

      private def index_into(current : JSON::Any, key : String | Int32 | Float64) : JSON::Any?
        case current.raw
        when Array
          idx = key.is_a?(Int32) ? key : key.to_s.to_i?
          idx ? typed(current[idx]?) : nil
        when Hash
          fetched = key.is_a?(String) ? current[key]? : marked_key_lookup(current, key)
          @typed_index_miss = true if fetched.nil? && !key.is_a?(String)
          note_dict_read(current, key, fetched)
          typed(fetched)
        when String
          # Jinja2/Python character indexing on a plain string
          # (`elasticsearch_version[0]` in geerlingguy.elasticsearch's
          # 7.x version branch); negative indices match Python.
          idx = key.is_a?(Int32) ? key : key.to_s.to_i?
          return nil unless idx
          char = current.as_s[idx]?
          char ? JSON::Any.new(char.to_s) : nil
        end
      end

      # The FINAL, user-facing rendering of a `{{ }}` span's value:
      # identical to #format_value except a container comes out in Python's
      # `repr` form (`{{ ['a', 'b'] }}` -> `['a', 'b']`). Only the outermost
      # substitution may use this; internal callers need #format_value's
      # JSON (see its Array case).
      def format_value_output(value : JSON::Any) : String
        case value.raw
        when Array, Hash
          python_repr(value)
        else
          format_value(value)
        end
      end

      # Python's `repr` for a JSON::Any, used to render containers the
      # way Ansible does. Scalars follow Python's own spellings
      # (`True`/`False`/`None`); strings follow its quote choice: single
      # quotes normally, double quotes when the string contains a single
      # quote and no double quote, and single quotes with `\'` escapes
      # when it contains both (verified against Ansible's output
      # for all three shapes).
      def python_repr(value : JSON::Any) : String
        case raw = value.raw
        when String
          # A BIGINT_SENTINEL_PREFIX-marked string IS an integer too wide
          # for Int64 - Python's repr of an int is the bare digits.
          Krikri.bigint_digits(raw) || python_repr_string(raw)
        when Bool
          raw ? "True" : "False"
        when Nil
          # Only INSIDE a container: a bare `{{ none_var }}` renders as
          # empty text in Ansible, which #format_value handles.
          "None"
        when Array
          "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
        when Hash
          # A marked key is a Python scalar that the string-keyed JSON model
          # had to encode; repr prints it bare, not quoted (issues #2770,
          # #2801).
          "{" + raw.map { |key, item| "#{hash_key_repr(key)}: #{python_repr(item)}" }.join(", ") + "}"
        else
          format_value(value)
        end
      end

      # One dict key's repr: marked integer keys bare, everything else as a
      # Python string literal.
      private def hash_key_repr(key : String) : String
        Krikri.key_marker_repr(key) || Krikri.bigint_digits(key) || python_repr_string(key)
      end

      # Python's str repr escapes control characters (\n/\r/\t, \xNN for
      # the rest) because real output pins the escape TEXT - a raw newline
      # inside a rendered container breaks the one-line result display
      # (issue #2683).
      private def python_repr_string(value : String) : String
        Krikri::ResultDisplay.python_repr_string(value)
      end

      # Renders a variable's value the way Ansible/Jinja2 interpolates it
      # into template text - notably Python's capitalized True/False.
      # Public so FilterEngine's caller renders a filter chain's final
      # result the same way a plain variable lookup would.
      def format_value(value : JSON::Any) : String
        case value.raw
        when String
          # A BIGINT_SENTINEL_PREFIX-marked string is an integer too wide
          # for Int64 (see Krikri::BIGINT_SENTINEL_PREFIX); it renders as
          # bare digits and the bigint-aware parse reads the marker back
          # across round trips. Jinja2 never strips a rendered value's
          # own whitespace; only block-tag whitespace control does, on
          # the template text around a tag.
          if digits = Krikri.bigint_digits(value.as_s)
            digits
          else
            value.as_s
          end
        when Int64, Int32
          # `JSON::Any#as_i` narrows to Int32 and raises OverflowError for
          # Int64 values outside its range (`mounts[n].size_available`);
          # `raw.to_s` reads the union member directly.
          value.raw.to_s
        when Float64
          VariableSubstitutor.py_float_str(value.as_f)
        when Bool
          value.as_bool ? "True" : "False"
        when Array, Hash
          # JSON-compact for the internal render-to-String, parse-back
          # round trip (Python repr is not valid JSON; user-facing
          # container rendering goes through #format_value_output).
          # Native wire JSON keeps non-finite floats (issue #3111) and
          # bigint markers intact across the read-back parse.
          Krikri.encode_native_wire_json(value)
        when Nil
          ""
        else
          value.to_s
        end
      end
    end
  end
end
