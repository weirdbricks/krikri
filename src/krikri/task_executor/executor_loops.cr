require "./executor"
require "../loop_item_keys"
require "../lookup_replay"
require "../filetree_lookup"
require "../lookups/subelements_lookup"
require "../template_syntax_error_text"

module Krikri
  class TaskExecutor
    # The empty key/index path: the loop item ITSELF is the tagged value (a
    # scalar item rendered from a bare fact reference), so any read of the
    # loop variable reaches it (see
    # VarSubstitutor#emit_loop_item_fact_deprecation). Shared and frozen:
    # callers must not mutate it (paths are only ever appended to a copy).
    WHOLE_ITEM_PATH = [] of String

    # with_file: (its contents are the items) and a deferred with_dict:
    # source carry their loop in fields of their own, so a `with_file:`/
    # `with_dict: <scalar>` include_tasks: must count as looped here too or
    # the linear dispatcher routes it to the one-shot include path (issue
    # #2920).
    private def task_has_loop?(task : Task) : Bool
      !task.loop_kw.items.nil? || !task.loop_kw.fileglob.nil? || !task.loop_kw.first_found.nil? ||
        !task.loop_kw.template.nil? || !task.loop_kw.flattened.nil? || !task.loop_kw.subelements_list.nil? ||
        !task.loop_kw.nested_sources.nil? || !task.loop_kw.together_sources.nil? || !task.loop_kw.filetree.nil? ||
        !task.loop_kw.lookup_plugin.nil? || !task.loop_kw.sequence_terms.nil? || !task.loop_kw.sequence_type_error.nil? ||
        !task.loop_kw.file.nil? || !task.loop_kw.dict_terms.nil?
    end

    # with_sequence: is a query() over the sequence lookup, resolved per
    # host during task finalization: real interpolates the terms, then the
    # plugin's argument parsing, integer coercion and sanity_check decide
    # the items. Its refusals fail the TASK with the lookup's own
    # [ERROR] block (issue #2804), never the playbook at parse time.
    private def resolve_loop_sequence(task : Task, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)
      items = [] of JSON::Any
      scalar = task.loop_kw.sequence_scalar?
      (task.loop_kw.sequence_terms || [] of String).each do |term|
        expand_sequence_term(term, vars_context, scalar).each do |text|
          begin
            items.concat(LoopResolver.with_sequence(text))
          rescue ex : LookupPlugins::SequenceSpecError
            raise LoopLookupError.new("The lookup plugin 'sequence' failed: #{ex.message}")
          end
        end
      end
      # A term that is not TEXT to the plugin, refused when real reaches it
      # (after any earlier term ran). The wrapper composes real's two-part
      # block: the headline names the plugin failure and the inner
      # TypeError, then the caused-by record repeats the inner message.
      if typed = task.loop_kw.sequence_type_error
        raise sequence_typed_lookup_error(typed)
      end
      items
    end

    # The terms real gets from ONE with_sequence source term. A whole
    # `{{ }}` term is templated either way, but the result is then handled
    # by the SOURCE SHAPE: a scalar source goes through
    # resolve_to_container, so a rendered LIST becomes the plugin's whole
    # term list (`{{ [] }}` iterates nothing) while an INT/float/bool/
    # mapping stays itself (the plugin's TypeError, exactly like an
    # unquoted YAML int); a YAML-list element is only templated, so a
    # rendered list is still ONE list term and is refused as such. Mixed
    # literal text (`start=1 end={{ n }}`) renders as a string.
    private def expand_sequence_term(term : String, vars_context : Hash(String, JSON::Any), scalar : Bool) : Array(String)
      stripped = term.strip
      return [term] if UnsafeValues.verbatim?(term)
      if stripped.includes?("{{") && !mixed_template_text?(stripped)
        bare = stripped.size > 4 ? VarSubstitutor.whole_span_expression(stripped) : ""
        if !bare.empty? && (structured = structured_loop_source_value(bare, vars_context))
          if list = structured.as_a?
            if scalar
              return list.map_with_index do |element, index|
                element.as_s? ||
                  raise sequence_typed_value_error(element, sequence_plain_number?(bare, index))
              end
            end
            raise sequence_typed_value_error(structured)
          elsif text = structured.as_s?
            return [text]
          else
            raise sequence_typed_value_error(structured)
          end
        end
      end
      [VarSubstitutor.new(vars: vars_context).substitute(term, strict: true)]
    end

    # Whether element *index* of a templated list term is a number the
    # expression itself built, rather than one read out of YAML data.
    # Ansible tags a number at YAML load time and the sequence lookup's
    # TypeError names that tag, so only a value that never passed through
    # the loader is a plain Python int/float (live-verified vs 2.21.6,
    # issues #2810/#2814). Filters that pass their items along keep the tag
    # (`| list`, `| unique`, `| sort`, `| reject`, `| flatten`), while a
    # literal list, `range()` and a value-rebuilding filter
    # (`| map('int')`, `| to_json | from_json`) hand the plugin plain
    # numbers even when the input came from YAML.
    private def sequence_plain_number?(bare : String, index : Int32) : Bool
      base, filters = split_sequence_filter_chain(bare)
      return true if filters.any? { |filter| sequence_number_rebuilding_filter?(filter) }
      return true if base.strip.matches?(/\Arange\s*\(/)
      texts = sequence_literal_element_texts(base)
      if texts && filters.any? { |filter| sequence_filter_name(filter) == "flatten" }
        texts = flatten_sequence_element_texts(texts)
      end
      text = texts.try(&.[index]?).try(&.strip)
      !!(text && text.matches?(/\A[+-]?(?:\d[\d_]*(?:\.[\d_]*)?|\.[\d_]+)(?:[eE][+-]?\d+)?\z/))
    end

    # Filters that build NEW values instead of passing their input's items
    # along, so the numbers they emit are plain ints/floats: `| map('int')`
    # over a YAML-sourced list hands the plugin plain ints (live-verified
    # vs 2.21.6, issue #2814), and a JSON round trip rebuilds them the same
    # way.
    private def sequence_number_rebuilding_filter?(filter : String) : Bool
      case sequence_filter_name(filter)
      when "map", "to_json", "from_json", "int", "float", "bool", "round" then true
      else                                                                     false
      end
    end

    # A filter name without its arguments (`sort(reverse=true)` -> `sort`),
    # dropping any FQCN prefix.
    private def sequence_filter_name(filter : String) : String
      name = filter.strip[/\A[A-Za-z_][\w.]*/]? || return ""
      name.split('.').last? || ""
    end

    # Split a whole `{{ }}` expression into its base and its filter chain at
    # top level, the way Jinja reads `base | f1 | f2`.
    private def split_sequence_filter_chain(bare : String) : Tuple(String, Array(String))
      parts = ConditionalEvaluator.split_top_level(bare, '|', include_parens: true)
      return {bare, [] of String} unless parts && parts.size > 1
      base = parts.shift
      {base, parts}
    end

    # The source text of each element when *bare* is a list the expression
    # itself built, nil otherwise. A concat of literal lists (`[1] + [2]`)
    # is the same construction and keeps per-element provenance, and so is a
    # parenthesized literal (`([1, 2])`, Jinja's bracketed-less tuple
    # `(1, 2)`), which real hands the plugin as plain numbers too
    # (live-verified vs 2.21.6).
    private def sequence_literal_element_texts(bare : String) : Array(String)?
      stripped = strip_sequence_outer_parens(bare)
      if parts = ConditionalEvaluator.split_top_level(stripped, '+', include_parens: true)
        if parts.size > 1
          texts = [] of String
          parts.each do |part|
            operand = sequence_literal_element_texts(part)
            return nil unless operand
            texts.concat(operand)
          end
          return texts
        end
      end
      return ConditionalEvaluator.split_top_level(stripped[1..-2], ',', include_parens: true) if stripped.starts_with?('[') && stripped.ends_with?(']')
      # A parenthesized tuple has no brackets left to mark it as a list.
      elements = ConditionalEvaluator.split_top_level(stripped, ',', include_parens: true)
      elements && elements.size > 1 ? elements : nil
    end

    # Drop a group of parentheses wrapping the WHOLE expression, so
    # `([1, 2])` classifies like `[1, 2]`. A `(...)` whose closing paren is
    # not the last character (an arithmetic/boolean group, `(a) + (b)`)
    # leaves an unbalanced tail that the separator split refuses.
    private def strip_sequence_outer_parens(bare : String) : String
      stripped = bare.strip
      while stripped.starts_with?('(') && stripped.ends_with?(')') &&
            !ConditionalEvaluator.split_top_level(stripped[1..-2], ',', include_parens: true).nil?
        stripped = stripped[1..-2].strip
      end
      stripped
    end

    # `| flatten` splices a nested literal's own elements into the term
    # list, so each of them still carries its own provenance.
    private def flatten_sequence_element_texts(texts : Array(String)) : Array(String)
      texts.flat_map do |text|
        stripped = text.strip
        nested = stripped.starts_with?('[') && stripped.ends_with?(']') ? ConditionalEvaluator.split_top_level(stripped[1..-2], ',', include_parens: true) : nil
        nested ? flatten_sequence_element_texts(nested) : [text]
      end
    end

    private def sequence_typed_lookup_error(parse_message : String) : LoopLookupError
      LoopLookupError.new(
        "The lookup plugin 'sequence' failed: #{parse_message}",
        body_message: "The lookup plugin 'sequence' failed.",
        cause_message: parse_message)
    end

    private def sequence_typed_value_error(value : JSON::Any, plain_number : Bool = false) : LoopLookupError
      sequence_typed_lookup_error(
        LoopResolver.with_sequence_typed_term_error(
          LoopResolver.sequence_term_repr(value),
          LoopResolver.sequence_term_type_name(value, plain_number)))
    end

    # Runs *tasks* against *hosts* as one shared batch: one "TASK [...]"
    # banner per task, fanned out across every currently-active host via
    # the same forkable/parallel path #run uses at the top level - not
    # resolved and re-run host-by-host in full serial passes. This is the
    # single engine behind both the play's own top-level task list AND
    # any nested list reached via include_tasks:/block:/rescue:/always:.
    #
    # --step gate state (see step_allows? in executor_run_loop.cr): once
    # the user answers "continue", no later task is asked about again.
    @step_continue = false

    # JSON.parse or nil for malformed text. Modifier rescues
    # (`(JSON.parse(x) rescue nil)`) rescue EVERY exception, hiding bugs
    # in the parse itself; the stdlib parser raises only ParseException
    # for malformed input, and an invalid-encoding string can raise
    # ArgumentError while scanning it.
    private def try_parse_json_array(text : String) : Array(JSON::Any)?
      begin
        JSON.parse(text).as_a?
      rescue JSON::ParseException | ArgumentError
        nil
      end
    end

    private def try_parse_json_object(text : String) : Hash(String, JSON::Any)?
      begin
        JSON.parse(text).as_h?
      rescue JSON::ParseException | ArgumentError
        nil
      end
    end

    private def resolve_with_file(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil) : Array(JSON::Any)?
      entries = task.loop_kw.file
      return nil unless entries

      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      role_path = vars_context["role_path"]?.try(&.as_s?)
      paths = [] of String

      entries.each do |entry|
        substituted = substitutor.substitute(entry, strict: true)

        if substituted.starts_with?('[')
          parsed = try_parse_json_array(substituted)
          if parsed
            paths.concat(parsed.map(&.to_s))
            next
          end
        end

        paths << substituted
      end

      paths.map do |path|
        # Ansible's `file` lookup expands a `~`-prefixed term against the
        # controller user's home BEFORE the search-path walk (issue #52:
        # lookup('file', ...) got this already); the with_file: loop resolves
        # the same terms through the same lookup, so gurkalov.deploy_user's
        # `with_file: "{{ public_keys }}"` with the lnovara.deploy-user
        # default `~/.ssh/id_rsa.pub` must not fall through to a
        # role-relative `files/~/.ssh/...` join.
        expanded = LookupPlugins.expand_home(path)
        resolved = expanded.starts_with?('/') || !role_path ? expanded : File.join(role_path, "files", expanded)
        begin
          JSON::Any.new(File.read(resolved).chomp)
        rescue File::Error
          # Real runs with_file: through the file lookup, so a missing file
          # is that plugin's bare failure (no chain, no "Task failed:"
          # prefix) - live-verified vs 2.21.6; LoopLookupError renders
          # exactly that shape at the loop-resolution call sites.
          raise LoopLookupError.new("The lookup plugin 'file' failed: Unable to access the file '#{resolved}': File not found. Use -vvvvv to see paths searched.")
        end
      end
    end

    # The STRUCTURED value of a complex loop source, for the type names
    # the loop/with_dict error messages report - the rendered text loses
    # Python's None (renders ""), which misreported `d.get('missing')` as
    # a 'str' loop source instead of 'NoneType'. nil when the structured
    # evaluation itself fails (the caller falls back to parsing the
    # rendered text).
    private def structured_loop_source_value(bare : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      expression_evaluator_for(vars_context).evaluate_structured(bare)
    rescue Exception
      nil
    end

    # A filter chain resolving to Python None renders as "" in the text
    # above, so wrapping that text would iterate with an empty-STRING
    # item where real ansible iterates the None itself, shown as
    # (item=None). Recover the structured value to preserve None; a
    # genuine empty-string resolution stays "" (real prints (item=)).
    private def filter_chain_loop_item(result : String, bare : String, vars_context : Hash(String, JSON::Any)) : JSON::Any
      structured = structured_loop_source_value(bare, vars_context)
      return JSON::Any.new(nil) if structured && structured.raw.nil?
      # A bool item stays a real bool (ansible natively types the loop
      # source), else its "True" text fails a later strict `when:` on a
      # fact set from `item` (issue #469). Ansible types every non-string
      # scalar the same way, so `loop: ["{{ port | default(omit) }}"]`
      # iterates a real int rather than its "443" text (issue #2065).
      return structured if structured && !structured.as_s?
      JSON::Any.new(result)
    end

    # Ansible templates the whole loop-source string, so a mixed
    # literal-plus-{{ }} value ("{{ os | lower }}.yml") is real text
    # around one expression, not a single whole-string expression - the
    # bare-expression path below would evaluate the leftover fragments
    # as one expression and wrongly report the template undefined.
    private def mixed_template_text?(template : String) : Bool
      template.includes?("{{") &&
        !(template.strip.starts_with?("{{") &&
          template.strip.ends_with?("}}") &&
          template.strip.scan("{{").size == 1)
    end

    private def resolve_loop_template(task : Task, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      kind = task.loop_kw.template_kind
      return nil unless kind

      # with_sequence: has no loop_kw.template string: its term list (or the
      # plugin's typed-term refusal) was carried from the parse instead.
      if kind == "with_sequence"
        return resolve_loop_sequence(task, vars_context)
      end

      template = task.loop_kw.template
      return nil unless template
      # Real compiles the loop source before resolving it, where the lenient
      # resolvers below would read a malformed one as some other value.
      if (source = template.strip).starts_with?("{{") && source.ends_with?("}}") && source.scan("{{").size == 1
        VarSubstitutor.compile_span(source[2...-2])
      end

      # with_items:'s implicit one-level flatten must splice a nested-list
      # ELEMENT, but the raw source list's elements can still be unrendered
      # `{{ ... }}` template strings here (ypid.wine's
      # `wine__base_packages: ["{{ [] if not debian }}", "winetricks"]`) -
      # flattening them NOW would splice nothing and hand back one "[]"
      # item per empty element where Ansible iterates only the real
      # packages. Flag the task instead: every consumer of this resolver
      # renders its items first (each with its own established
      # strictness), then applies flatten_with_items_one_level on the
      # rendered values.
      task.loop_kw.items_needs_flatten = true if kind == "with_items"

      # A BARE (no {{ }}/{% %}/{# #}) scalar loop: source is LITERAL text to
      # real's templar (no templating markers -> no evaluation -> "strongswan"
      # itself), and the typing check then fails it:
      # "The `loop` value must resolve to a 'list', not 'str'."
      # The variable-resolution path
      # below would wrongly look the word up as a variable.
      if kind == "loop" && !Krikri.templated_text?(template)
        raise LoopTypeError.new("The `loop` value must resolve to a 'list', not 'str'.")
      end

      # An untrusted source is that string itself, whatever it spells: the
      # keyword takes it as it would any other str.
      return untrusted_loop_source(kind, template) if UnsafeValues.unsafe_for?(kind, template)

      value = begin
        # Rendering the source reaches the container's own leaves - real
        # templates the variable to build the filter chain's input, so a
        # top-level fact inside a leaf warns at THAT leaf's declaration
        # (entercloudsuite.ansible_cfssl's
        # `with_items: "{{ certificate_directive | dict2items }}"`, issue
        # #2430). Registering the container here as well as around the item
        # render (see #render_loop_items_strict_or_raise) keeps one Origin
        # resolver for both reads.
        with_loop_source_container(template, vars_context) do
          # Block-tag Jinja is a template render, not a bare reference or a
          # `{{ }}` expression: the hand-rolled evaluator misread
          # `{% if %}...{% endif %}` as a dict literal (it starts with `{`
          # and ends with `}`), and a lenient render lost consumed
          # undefineds and native types (issue #3578).
          if template.includes?("{%") || template.includes?("{#")
            render_loop_block_tag_source(template, vars_context)
          else
            resolve_template_value(template, vars_context)
          end
        end
      rescue ex : Krikri::FilterPluginError
        # A filter PLUGIN that failed inside the source's own value (a
        # nested `| mandatory` miss, see issue #2411) is the loop keyword's
        # lookup-shaped error in ansible - the bare plugin message with an
        # Origin at the keyword's VALUE token and no "Task failed:" prefix,
        # exactly like the undefined-source chain below. Letting it escape
        # killed the whole run with an unhandled exception instead.
        raise LoopLookupError.new(ex.message.to_s, origin_known: true)
      end
      # A loop source resolving to the omit sentinel. The DIRECT form
      # (`with_items: "{{ var }}"`, var itself `"{{ x | default(omit) }}"`
      # as a role param - orachide.springboot_service, issue #2402) fails
      # the task: the sentinel is not a list, and real refuses that
      # whole-template Omit result at keyword finalization instead of
      # iterating it as a scalar item (which then died on `{{ item.name }}`
      # with "object of type 'str' has no attribute 'name'"). The
      # ARRAY-WRAPPED form templates each element on its own and real's
      # finalizer OBLITERATES an omit element, so `with_items: ["{{ var }}"]`
      # iterates NOTHING (task skipped) rather than failing - live-verified
      # vs 2.21.6 for loop:, with_items: and with_list:.
      if value.try(&.as_s?) == Krikri::OMIT_SENTINEL
        return [] of JSON::Any if task.loop_kw.template_array_wrapped?
        raise LoopOmitError.new("A template was resolved to an Omit scalar.")
      end
      # A one-element-array source around a bare fact reference resolves to
      # that fact's own (deprecated) value, which the single iteration then
      # re-reads later - ansible tags the value, not the name (issue #1221).
      VarSubstitutor.mark_loop_source_fact_tether(template, vars_context) if value && task.loop_kw.template_array_wrapped?

      # A complex template - `with_items: "{{ some_list | default([]) |
      # map(attribute='path') | difference(another | list) }}"` (used by
      # dev-sec os_hardening's yum gpg-check tasks) - isn't a plain variable
      # reference, so resolve_template_value returns nil. Evaluate it as a
      # filter chain via ExpressionEvaluator instead, then parse the
      # resulting (possibly empty) list into loop items. Without this the
      # loop resolved to nil, the task ran once, and `item` was the literal
      # `{{ ... }}` template string.
      unless value
        # Ansible templates the loop source as a whole string, so mixed
        # literal-plus-expression text ("{{ os | lower }}.yml") renders
        # to a scalar and with_items scalar-wraps it; feeding the raw
        # mixed text to the bare-expression evaluator below misreads the
        # literal prefix as part of one expression and raises
        # "'{{ os | lower }}' is undefined". strict: true keeps an
        # undefined name inside the template fatal.
        if kind == "with_items" && mixed_template_text?(template)
          rendered = VarSubstitutor.new(vars: vars_context).substitute(template.strip, strict: true)
          return [JSON::Any.new(rendered)]
        end

        # Strip any {{ }} wrapper around the template expression, then
        # hand the bare expression to the filter-chain evaluator.
        bare = template.strip
        if bare.starts_with?("{{") && bare.ends_with?("}}")
          bare = VarSubstitutor.whole_span_expression(bare)
        end
        # A loop source whose value is undefined but which passes
        # through a filter first (`loop: "{{ environment_list |
        # dict2items }}"`, buluma.environment) never reached
        # resolve_template_value's own raise above - the filter chain
        # took the lenient ExpressionEvaluator path and FilterEngine
        # coerced the missing value into an empty hash/list, so the task
        # silently produced zero items instead of failing. Raising the
        # same UndefinedVariableError here hands it to
        # resolve_loop_items_or_raise, so the skip-vs-fail-by-when:
        # matrix applies unchanged.
        if undefined_name = Krikri.undefined_filter_chain_source(bare, vars_context)
          # `undefined | mandatory` is not a plain undefined variable here:
          # ansible hands the undefined value to the mandatory FILTER
          # PLUGIN, whose own wrapper fails the loop source. Real reports
          # that as a lookup-shaped loop-source error - the bare plugin
          # message, an Origin at the keyword's VALUE token, no
          # "Task failed:" prefix and no "Provide a list" tail
          # (live-verified vs 2.21.6, issue #1528).
          if Krikri.chain_first_filter?(bare, "mandatory")
            raise LoopLookupError.new(
              Krikri.mandatory_filter_error(bare, vars_context).message.to_s,
              origin_known: true
            )
          end
          raise Krikri.strict_undefined_error(undefined_name, vars_context)
        end

        signal_before = KrikriJinja.miss_count
        result = begin
          with_loop_source_container(template, vars_context) do
            evaluated, tagged_values = VarSubstitutor.with_fact_value_probe do
              expression_evaluator_for(vars_context).evaluate(bare)
            end
            VarSubstitutor.pending_loop_source_tagged_values = tagged_values
            evaluated
          end
        rescue ex : VariableSubstitutor::FilterEngine::FilterFailureError
          # A filter that raised over a value the lenient chain had already
          # fabricated from a missing attribute is not the failure real
          # ansible reports: its undefined MARKER stops the chain at the
          # miss (issue #2354, azavea.terraform's
          # `checksums.content.split('\n') | select(...) | list | first`
          # in `with_items:`). Ask the shared consumed-miss verdict first;
          # a genuine empty-sequence failure with no miss in the span keeps
          # its own wording.
          raise ex unless (probe = Krikri.consumed_miss_failure(bare, vars_context, signal_before))

          raise UndefinedVariableError.new(probe.message, probe.blamed_name)
        end

        # The strict-undefined probe (see Krikri.strict_undefined_probe_
        # message): a loop source whose expression CONSUMED a missing
        # attribute (`d.missing == 'x'`, `(d | default({})).y`, a ternary
        # over one) fails the task with the attribute-shaped error,
        # before any loop typing is considered.
        if (probe = Krikri.consumed_miss_failure(bare, vars_context, signal_before))
          raise UndefinedVariableError.new(probe.message, probe.blamed_name)
        end

        # A whole-source omit resolution fails the loop before any typing
        # is considered - ansible-core: "A template was resolved to an
        # Omit scalar." (verified vs 2.21.6,
        # `loop: "{{ d.missing | default(omit) }}"`). LoopOmitError keeps
        # it in the keyword-finalization class instead of the
        # when:-evaluation chain, whose "Task failed:" prefix and
        # task-name Origin real never prints for it (issue #2402). An
        # ARRAY-WRAPPED element that resolves to omit is obliterated
        # instead (see the direct path's comment), leaving zero items.
        if result == Krikri::OMIT_SENTINEL
          return [] of JSON::Any if task.loop_kw.template_array_wrapped?
          raise LoopOmitError.new("A template was resolved to an Omit scalar.")
        end

        # A whole-source template whose expression ultimately renders to the
        # "undefined" sentinel is strictly fatal for loop:/with_items: (the
        # undefined-source matrix), and the message follows the same
        # dict-miss refinement as everywhere else (a single-element
        # array-wrapped source `loop: ["{{ d['missing'] }}"]` fails with
        # "object of type 'dict' has no attribute 'missing'", body
        # referencing item or not - the whole loop list is templated
        # up-front). Without this, the array-wrapped fallback below turned
        # the sentinel into ONE loop item equal to the literal string
        # "undefined" and ran the task with it.
        if result == "undefined"
          if failure = Krikri.strict_undefined_probe_failure(bare, vars_context)
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          raise Krikri.strict_undefined_error(bare, vars_context)
        end

        if kind == "with_dict"
          # A with_dict: filter chain (dev-sec os_hardening's sysctl
          # tasks: `sysctl_config | combine(...) | combine(...)`) renders
          # to JSON object text via VariableLookup#format_value, not an
          # array - parse_list_result's as_a? would reject it outright
          # (a plain filter-chain gap here would otherwise make the whole
          # loop resolve to nil, running the task once with `item` undefined).
          hash_result = try_parse_json_object(result)
          unless hash_result
            # The chain's resolved TERM. The rendered TEXT loses Python's
            # type for a None result (`d.get('missing')` renders ""), so
            # prefer the STRUCTURED value and fall back to the parsed
            # text only when there is none.
            term = structured_loop_source_value(bare, vars_context) ||
                   Krikri.parse_json_or_python_literal(result)
            # A list resolution rides the lookup's own term semantics -
            # each element is one dictionary term, exactly like the
            # direct-resolution path below - but only in the BARE source
            # shape: an array-wrapped source's explicit YAML list is
            # itself ONE term, so the whole list is refused as a
            # non-Mapping (live-verified vs 2.21.6: `with_dict: - "{{
            # 'a,b'.split(',') }}"` refuses ['a', 'b']).
            if (list_result = term.as_a?) && !task.loop_kw.template_array_wrapped?
              return dict_lookup_terms(list_result)
            end
            # Every other non-dictionary resolution (a scalar, a null, a
            # list in the array-wrapped shape) is the dict lookup's own
            # type refusal.
            raise dict_lookup_type_error(term)
          end
          return LoopResolver.with_dict(hash_result.transform_keys(&.to_s))
        end

        parsed = parse_list_result(result, vars_context)
        if parsed && kind == "with_items"
          # Ansible's with_items: flattens its resolved list by one
          # level - a filter chain like `results | map(attribute='stdout_
          # lines') | list | unique` produces a list of one-element lists,
          # and ansible-playbook iterates the bare inner scalars, not
          # the nested lists (a task whose `item` stays a nested list
          # instead of the already-flattened scalar package name breaks).
          parsed = flatten_with_items_one_level(parsed)
        end
        if parsed
          # A filter chain reaching this path resolved the whole one-element
          # source array, so loop:/with_list: keep it as ONE iteration whose
          # item is that list - the same rule the direct-resolution path
          # below applies (`loop: ["{{ bl | sort }}"]` really is one item).
          return [JSON::Any.new(parsed)] if task.loop_kw.template_array_wrapped? && (kind == "loop" || kind == "with_list")
          return parsed
        end
        # A filtered single-element array source (`with_items: ["{{ x |
        # dirname }}"]`) evaluates to a
        # SCALAR - parse_list_result only recognizes list shapes, so it
        # returned nil here and the function bailed with no loop items at
        # all: the task ran once with `item` unbound ("'item' is
        # undefined") where Ansible flattens the one-element array
        # one level and iterates ONCE with the scalar as `item`. Same
        # array-wrapped fallback the direct-resolution path below applies.
        return [filter_chain_loop_item(result, bare, vars_context)] if task.loop_kw.template_array_wrapped?
        # A complex `loop:` source that resolved to a non-list scalar
        # gets the same hard type error the direct scalar form already
        # raises (e.g. `loop: "{{ d.missing is defined }}"` → "The `loop`
        # value must resolve to a 'list', not 'bool'."). with_list: is the
        # lookup-
        # based legacy spelling instead, so its non-list term follows the
        # lookup convention below; with_items: keeps its own
        # scalar-wrapping convention (see the direct path's comment).
        if kind == "loop"
          resolved = structured_loop_source_value(bare, vars_context) ||
                     Krikri.parse_json_or_python_literal(result)
          # LoopTypeError (not UndefinedVariableError): a defined source
          # resolving to a non-list is real's task-finalization TypeError
          # - never when:-shielded, bare registered msg, own [ERROR]
          # block (see emit_loop_source_error_block).
          raise LoopTypeError.new(
            "The `loop` value must resolve to a 'list', not '#{python_type_name(resolved)}'.")
        end
        # with_items:/with_list: scalar-wrap a non-list filter-chain
        # resolution exactly like the direct path above (`with_items: "{{
        # myscalar }}"` iterates ONCE with the scalar as item) - without
        # this the filter-chain source (`{{ xclip_packages |
        # default('xclip') }}`, nephelaiio.xclip) falls through to
        # `return nil` and runs the task ONCE with `item` unbound ("'item' is
        # undefined") instead of looping once with the scalar. with_list:
        # wraps too: ansible listifies every lookup term, so a DEFINED null
        # behind a filter chain (`with_list: "{{ pkgs | default([]) }}"`,
        # andiveloper.hadoop - `default` only replaces undefined names)
        # iterates once with `item=None` and the task's own `when:` skips it,
        # where this raised "not 'NoneType'" and failed the play (issue
        # #1390).
        if kind == "with_items" || kind == "with_list"
          return [filter_chain_loop_item(result, bare, vars_context)]
        end
        return nil
      end

      case kind
      when "with_items"
        # with_items: has its OWN, distinct legacy scalar-wrapping
        # behavior - Ansible ALWAYS wraps a non-list resolution
        # into a single-item iteration, whether the source was written
        # array-wrapped (`with_items: ["{{ var }}"]`) or as a DIRECT
        # scalar template (`with_items: "{{ var }}"`, no square
        # brackets at all): `with_items: "{{ myscalar }}"` (myscalar:
        # "ruby") succeeds with exactly one iteration, `item=ruby`, no
        # error. A block-tag expression resolving to a plain scalar (a
        # `{%- if -%}...{%- endif -%}` package_requirements value) would
        # otherwise hit the `loop:`-only strict-fail branch below ("The
        # `loop` value must resolve to a 'list', not 'str'.") - the two
        # directives do not share that strict-fail rule for a
        # non-array-wrapped scalar source.
        #
        # Same one-level flatten as the filter-chain path above:
        # Ansible's with_items: splices any nested-list ELEMENT of the
        # resolved list into the outer iteration.
        # Only applies when the resolution is an actual array - the
        # scalar-wrapping fallback stays untouched (a scalar
        # `with_items: "{{ myscalar }}"` still iterates once as-is).
        # The flatten itself happens at the call sites, AFTER each item
        # is rendered (see the loop_items_needs_flatten flag set above) -
        # splicing here would see raw `{{ ... }}` strings, not the lists
        # they resolve to.
        if list = value.as_a?
          # The array-wrapped source's own fact tether (set above for
          # `with_items: - "{{ ansible_<fact> }}"`) does not survive this
          # branch: the loop items here are the resolved list's ELEMENTS,
          # and ansible tags the list value itself, not what iterating it
          # hands out - so real warns once at the source and never again
          # for a read of `item` (live-verified against 2.21.6 on
          # YasuhiroABE.homegw-network's `with_items:` entry holding
          # `"{{ ansible_interfaces }}"`, issue #1788). A SCALAR-wrapped
          # source still keeps it below, where the single item IS the
          # tagged value.
          VarSubstitutor.clear_loop_source_fact_tether
          list
        else
          [value]
        end
      when "loop", "with_list"
        # A single-element array holding one bare `{{ var }}` span
        # (`loop: ["{{ scalar_var }}"]`) is what routed this whole task
        # here in the first place (see find_loop_template's own
        # "flatten one level" comment) - but that parse-time heuristic
        # can't know whether `var` will turn out to be a list or a
        # scalar; only this runtime resolution can. `value.as_a?` alone
        # returns nil for a scalar, which fell through every other
        # resolver too and left the task with NO loop items at all -
        # not skipped, not looped, just run once with `item` whatever
        # (usually nothing) happened to already be in scope, silently
        # "undefined" instead of the real value. Verified against
        # ansible-playbook directly: `loop:` treats a resolved-to-scalar
        # single-element ARRAY-WRAPPED source as exactly one iteration
        # with that scalar as `item`.
        #
        # Ansible's loop: is `items = template(the whole source
        # list)`: the source LIST is the item list, so a one-element
        # array whose element templates to a list stays exactly ONE
        # iteration whose item is that whole list - never its elements.
        # `loop: ["{{ bl }}"]` is one item `['a','b','c']`, while
        # the DIRECT scalar form (`loop: "{{ bl }}"`, no square brackets
        # in the YAML at all) really does iterate the list - there the
        # templated value IS the item list.
        #
        # with_list: is loop: under its legacy name (Ansible
        # rewrites it to the same `loop:` machinery), with exactly one
        # difference: it tolerates a scalar in EITHER shape -
        # `with_list: "{{ myscalar }}"` runs once with that scalar as
        # `item`, where loop: hard-fails (see the raise below).
        #
        # The array-wrapped leniency that strict-fails is only real for
        # the loop: form above - task.loop_kw.template_array_wrapped? is
        # false for the DIRECT scalar form, and there Ansible hard-
        # fails a non-list resolution instead: a `null` or scalar-string
        # source fails with `The `loop` value must resolve to a 'list',
        # not 'NoneType'.` / `...not 'str'.`. Reuses UndefinedVariableError (not a new
        # exception type) purely so it flows through the exact same
        # resolve_loop_items_or_raise -> WhenEvaluationError rescue
        # plumbing every other loop-source failure already does - it
        # isn't really an "undefined variable" here, just a convenient
        # existing raise-and-get-rescued channel.
        if list = value.as_a?
          task.loop_kw.template_array_wrapped? ? [value] : list
        elsif kind == "with_list" || task.loop_kw.template_array_wrapped?
          [value]
        else
          # LoopTypeError (not UndefinedVariableError) - see the
          # filter-chain path's own comment above: a defined source
          # resolving to a non-list is real's task-finalization
          # TypeError, never when:-shielded.
          raise LoopTypeError.new(
            "The `loop` value must resolve to a 'list', not '#{python_type_name(value)}'.")
        end
      when "with_dict"
        hash = value.as_h?
        unless hash
          # The BARE source shape (`with_dict: "{{ var }}"`, no YAML list
          # wrapper) resolving to a LIST: the resolution IS the lookup's
          # terms, so each element is one dictionary term and a
          # non-dictionary element fails at the lookup's own refusal - the
          # same semantics the literal list form gets (see the parse-time
          # branch / resolve_loop_dict_terms). An empty resolution is zero
          # terms, zero items, task "skipping".
          if (arr = value.as_a?) && !task.loop_kw.template_array_wrapped?
            return dict_lookup_terms(arr)
          end
          # Every other non-Mapping resolution - a DEFINED null (e.g.
          # `vulhub_envs:`), a scalar, or a list under the
          # array-wrapped shape - is the dict lookup's own type refusal,
          # refused before the task ever runs (it never skips). The
          # array-wrapped shape's explicit YAML list is itself ONE lookup
          # TERM, and lookup/dict.py requires every term to be a Mapping
          # (`with_dict:\n  - "{{ git_users }}"`, volker-raschek.git,
          # issue #2345).
          raise dict_lookup_type_error(value)
        end
        LoopResolver.with_dict(hash.transform_keys(&.to_s))
      when "with_nested"
        # Only the DIRECT scalar forms (`with_nested: "{{ var }}"` /
        # `with_together: "{{ var }}"`) still reach here - the array forms
        # are routed to resolve_loop_nested/resolve_loop_together by the
        # parser. LoopResolver.source_terms splits the rendered source into
        # lookup TERMS, and each term is itself the sequence that gets
        # iterated (see LoopResolver.source_term_elements): a string term
        # contributes one element per CHARACTER
        # (`with_nested: "{{ combos }}"` and
        # `with_together: "{{ combos }}"` over ["cd", [1]] yield [c,1]/[d,1]
        # and [c,1]/[d,None], same as the literal array form), and a mapping
        # term contributes its keys (issue #2884).
        lists = LoopResolver.source_terms(value).map { |entry| LoopResolver.source_term_elements(entry) }
        LoopResolver.with_nested(lists)
      when "with_together"
        lists = LoopResolver.source_terms(value).map { |entry| LoopResolver.source_term_elements(entry) }
        LoopResolver.with_together(lists)
      when "with_indexed_items"
        list = value.as_a? || [value]
        LoopResolver.with_indexed_items(list)
      end
    end

    # Renders a loop SOURCE with its container registered, so a top-level
    # fact read inside one of that container's leaves warns at the leaf's
    # own declaration the way real's templating of the source does (see
    # VarSubstitutor.with_preparing_loop_source_container). A source that
    # only COPIES its container's members into the items (dict2items) leaves
    # those members to the item render instead - see
    # VarSubstitutor.with_deferred_container_leaves.
    private def with_loop_source_container(template : String, vars_context : Hash(String, JSON::Any), & : -> T) : T forall T
      VarSubstitutor.with_deferred_container_leaves(template) do
        VarSubstitutor.with_preparing_loop_source_container(
          template, vars_context, VarSubstitutor.host_from_vars(vars_context)) do
          yield
        end
      end
    end

    LOOP_LOOKUP_TERM_VAR = "krikri_loop_lookup_term"

    # Generic legacy `with_<lookup>:` source (with_url:, with_lines:,
    # with_env:, with_pipe:, ...). Ansible converts the keyword to
    # `loop: "{{ lookup('<plugin>', <terms>, wantlist=True) }}"` with each
    # term templated against the variable context first
    # (listify_lookup_plugin_terms), then runs the lookup plugin on the
    # controller ONCE over the whole term set and iterates its result. One
    # call, never one per term, is what the aggregate plugins need:
    # cartesian takes the product over all its lists, flattened recurses
    # over all of them, and random_choice picks one term out of the set
    # (issue #2757). Term-independent plugins (lines, file, ...) happen to
    # agree either way. Terms reach the lookup as VALUES through reserved
    # variables, so a rendered value containing commas, quotes, or `{{ }}`
    # text cannot break the argument split. Returns nil when the task has
    # no generic lookup source at all.
    private def resolve_loop_lookup(task : Task, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      plugin = task.loop_kw.lookup_plugin
      raw_terms = task.loop_kw.lookup_terms
      # An empty term list still runs the lookup: real passes it on as an
      # empty terms sequence, which zero-items most plugins (the task then
      # skips) but refuses for some (cartesian's "requires at least one
      # element in each list"). Returning nil here instead ran the task once
      # with `item` unbound.
      return nil unless plugin && raw_terms

      # The plugin name comes from the YAML key itself; anything beyond a
      # plain lookup-plugin name shape can't be dispatched sensibly.
      unless plugin.matches?(/^[A-Za-z0-9_.]+$/)
        raise UndefinedVariableError.new("Invalid lookup plugin name in loop source: '#{plugin}'")
      end

      # Terms are rendered ONCE (author templates), then handed to the
      # lookup as VALUES through one reserved variable per argument - never
      # spliced into expression source text. Splicing re-templated the
      # `{{ }}` inside a term's string literal, so host-derived text
      # reaching a term (`with_env: "{{ r.stdout }}"`) executed
      # `lookup('pipe', ...)` on the controller; Ansible passes terms as
      # data. Jinja markers left in a rendered term are data, so they are
      # registered as unsafe text and never rendered again.
      terms = raw_terms.map { |term| loop_lookup_term_value(term, vars_context) }
      # `with_x: "{{ some_list }}"` IS the term list; the same template as a
      # sequence element is one list term, which is what random_choice picks
      # whole and cartesian multiplies (issue #2754).
      terms = terms.first.as_a? || terms if task.loop_kw.lookup_scalar?

      term_context = vars_context.dup
      arguments = terms.map_with_index do |term, index|
        name = "#{LOOP_LOOKUP_TERM_VAR}_#{index}"
        UnsafeValues.mark_value(term)
        term_context[name] = term
        name
      end
      # A lookup with no surviving terms still runs: real calls the plugin
      # with an empty term list, which is a refusal for some (cartesian's
      # "requires at least one element in each list") and zero items for
      # most.
      arguments_source = arguments.empty? ? "" : "#{arguments.join(", ")}, "
      result = begin
        VariableSubstitutor::ExpressionEvaluator.new(term_context)
          .evaluate_structured("query('#{plugin}', #{arguments_source}wantlist=true)")
      rescue ex : UndefinedVariableError
        raise ex
      rescue ex : PythonLookupRunner::LookupError
        # A lookup plugin's own failure (unreadable file, HTTP error)
        # fails the TASK like Ansible - and unlike an undefined TERM
        # variable it is never when:-shielded: real runs the with_
        # keyword's lookup before any conditional, so a failing lookup
        # fatals even behind a false when: (dilerous.vxflex_createcluster's
        # with_ini: over a missing conf.txt). LoopLookupError (not
        # UndefinedVariableError) keeps
        # the failure out of resolve_loop_items_or_raise's undefined-
        # loop-source when-gate and rides the bodyless Origin: <unknown>
        # + invoke_lookup() [ERROR] block the with_<lookup>: machinery
        # prints.
        raise LoopLookupError.new(ex.message || "The lookup plugin '#{plugin}' failed")
      rescue ex : KrikriJinja::TemplateError
        # The engine wraps a lookup plugin's own failure (raised inside
        # its registered lookup/query function) into a Runtime
        # TemplateError that keeps the plugin's message, so the typed
        # rescue above never sees it - re-classify by raw message so the
        # failure still fails the task behind a false when: (issue #774).
        # Any other engine failure keeps the generic conversion below.
        msg = ex.raw_message
        if msg.starts_with?("The lookup plugin '")
          raise LoopLookupError.new(msg)
        end
        if msg.empty?
          raise UndefinedVariableError.new("The lookup plugin '#{plugin}' failed")
        end
        raise UndefinedVariableError.new(msg, Krikri.undefined_message_blamed_name(msg))
      rescue ex
        # A lookup plugin's own failure (unreadable file, HTTP error)
        # fails the TASK, like Ansible - it must never escape as an
        # unhandled exception that kills the whole controller run.
        blamed = case ex
                 when ConditionalEvaluator::UndefinedVariableError then ex.blamed_name
                 end
        blamed ||= Krikri.undefined_message_blamed_name(ex.message)
        raise UndefinedVariableError.new(ex.message || "The lookup plugin '#{plugin}' failed", blamed)
      end
      if result.nil? || result.raw.nil?
        raise UndefinedVariableError.new(
          "The lookup plugin '#{plugin}' failed or is not available for this loop source")
      end
      result.as_a? || [result]
    end

    # One `with_<lookup>:` term as real templates it: containers are templated
    # all the way down, a whole-expression string keeps its native value, any
    # other template renders as text.
    private def loop_lookup_term_value(term : JSON::Any, vars_context : Hash(String, JSON::Any)) : JSON::Any
      if list = term.as_a?
        return JSON::Any.new(list.map { |item| loop_lookup_term_value(item, vars_context) })
      end
      if hash = term.as_h?
        return JSON::Any.new(hash.transform_values { |item| loop_lookup_term_value(item, vars_context) })
      end
      str = term.as_s?
      return term unless str && str.includes?("{{") && !UnsafeValues.verbatim?(str)
      stripped = str.strip
      if stripped.starts_with?("{{") && stripped.ends_with?("}}") && stripped.scan("{{").size == 1
        bare = VarSubstitutor.whole_span_expression(stripped)
        value = VariableSubstitutor::ExpressionEvaluator.new(vars_context).evaluate_structured(bare)
        raise Krikri.strict_undefined_error(bare, vars_context) unless value
        return value
      end
      JSON::Any.new(VarSubstitutor.new(vars: vars_context).substitute(str, strict: true))
    end

    # with_community.general.filetree: resolve each raw source string
    # (ordinarily `{{ role_path }}/templates/<dir>`) against the variable
    # context, then hand the resolved directories to FiletreeLookup for
    # the real lookup plugin's recursive walk. Returns the entry list, or
    # nil when the task has no filetree source at all. A source that
    # resolves to one of the project's own no-value sentinels (a missing
    # var, e.g. an optional `{{ some_dir | default(omit) }}`-style
    # source) yields no items rather than walking a literal
    # "undefined"/"" directory - os.walk of a nonexistent path is empty,
    # never an error, and the sentinel strings are never real paths.
    private def resolve_loop_filetree(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil) : Array(JSON::Any)?
      sources = task.loop_kw.filetree
      return nil unless sources

      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      role_path = vars_context["role_path"]?.try(&.as_s?)

      resolved = [] of String
      sources.each do |raw|
        substituted = substitutor.substitute(raw).strip
        case substituted
        when "undefined", "", "[]", "{}"
          next
        end
        resolved << substituted
      end

      FiletreeLookup.resolve(resolved, role_path).map { |props| JSON.parse(props.to_json) }
    end

    # with_subelements: is the subelements LOOKUP applied to the keyword's
    # terms, so the plugin's own refusals are what a failing task reports: a
    # source that supplies too few terms ("expects a list of two or three
    # items,"), a first term that is not a dict or a list (a bare `my_list`
    # stays literal text - issue #1957), a missing subkey, a non-dict element
    # and the skip_missing flag all come from subelements.py. Reconstructing
    # them here instead made a source that omits the subkey fall out of the
    # loop machinery entirely, running the task once with `item` unbound
    # where real fails the lookup (issue #2830).
    #
    # Real's Task._get_loop_items builds those terms: a YAML sequence supplies
    # one term per element, while any OTHER value is ONE term resolved as a
    # whole template expression first - so `"{{ [parents, 'key'] }}"` is the
    # plugin's two terms, but `"{{ parents }}"` is one list term and is
    # refused, even though both resolve to a list.
    private def resolve_loop_subelements(task : Task, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      raw_terms = task.loop_kw.subelements_terms
      return nil unless raw_terms

      terms = if task.loop_kw.subelements_scalar?
                value = subelements_term_value(raw_terms[0], vars_context)
                value.as_a? || [value]
              else
                raw_terms.map { |term| subelements_term_value(term, vars_context) }
              end

      begin
        SubelementsLookup.evaluate(terms)
      rescue ex : SubelementsLookup::Error
        raise LoopLookupError.new("The lookup plugin 'subelements' failed: #{ex.message}")
      end
    end

    # One lookup term as real templates it (templar.template, one term at a
    # time): a string carrying no template syntax stays the literal text, a
    # whole-expression string renders to its NATIVE value (so a term can be a
    # list or dict the plugin then walks), and any other string renders as
    # text. YAML containers and numbers pass through as parsed. Strict, so an
    # undefined reference keeps the loop-source error shape real reports.
    private def subelements_term_value(term : JSON::Any, vars_context : Hash(String, JSON::Any)) : JSON::Any
      str = term.as_s?
      return term unless str && str.includes?("{{") && !UnsafeValues.verbatim?(str)
      stripped = str.strip
      if stripped.starts_with?("{{") && stripped.ends_with?("}}") && stripped.scan("{{").size == 1
        bare = stripped.size > 4 ? VarSubstitutor.whole_span_expression(stripped) : ""
        if value = structured_loop_source_value(bare, vars_context)
          return value
        end
      end
      JSON::Any.new(VarSubstitutor.new(vars: vars_context).substitute(str, strict: true))
    end

    # Whether a loop term carries its own template syntax - the only form
    # ansible evaluates before handing the term to a lookup.
    private def templated_term?(term : String) : Bool
      stripped = term.strip
      stripped.includes?("{{") || stripped.includes?("{%") || stripped.includes?("{#")
    end

    # with_community.general.flattened: resolve each raw source string
    # (normally `{{ some_list_var }}`) against the variable context, collect
    # the resulting lists into one loop-item list in source order. A source
    # that resolves to a non-list (e.g. an undefined var) yields no items,
    # matching the collection's tolerance for optional source lists. The
    # one-level flatten itself happens at the call sites, after the items
    # are rendered (see the loop_items_needs_flatten flag set below).
    # Returns the collected items, or nil when the task has no flattened
    # source at all.
    private def resolve_loop_flattened(task : Task, vars_context : Hash(String, JSON::Any), host_name : String = "localhost") : Array(JSON::Any)?
      sources = task.loop_kw.flattened
      return nil unless sources

      # Flatten one level at the CALL SITES, after each item is rendered -
      # the raw source list's elements can still be unrendered `{{ ... }}`
      # template strings here (ypid.wine's `wine__base_packages:
      # ["{{ [] if not debian }}", ..., "winetricks"]`), and splicing them
      # now would splice nothing and hand back one "[]" item per empty
      # element where Ansible iterates only the real packages. Every
      # consumer of this resolver renders its items first (each with its
      # own established strictness), then applies
      # flatten_with_items_one_level on the rendered values.
      task.loop_kw.items_needs_flatten = true

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host_name)
      result = [] of JSON::Any
      sources.each do |source|
        # A literal nested list term (`with_flattened: [[1,2], [3]]`) is
        # one of the lists the real flattened lookup recurses into, not a
        # source string to substitute: the parser kept its YAML shape, so
        # hand it to the same recursive flatten. The old string
        # serialization bound "[1, 2]" and "[3]" as two items where real
        # iterates 1, 2, 3 (issue #2757).
        if source.as_a?
          result.concat(flatten_literal_terms(source))
          next
        end
        # Any other non-string literal (an int, bool, null) is the term
        # itself - real appends it unchanged.
        unless raw = source.as_s?
          result << source
          next
        end
        if UnsafeValues.verbatim?(raw)
          result << source
          next
        end
        value = if raw.includes?("{%") || raw.includes?("{#")
                  render_loop_block_tag_source(raw, vars_context)
                else
                  resolve_template_value(raw, vars_context)
                end

        # A complex template - `"{{ sys_accs_cond | default([]) |
        # difference(os_ignore_users) | list }}"` (dev-sec os_hardening's
        # own "change system accounts" task) - isn't a plain variable
        # reference, so #resolve_template_value returns nil.
        # #resolve_template_value only understands a bare `{{ var }}`/
        # `{{ var.dotted }}` shape; mirror #resolve_loop_template's own
        # ExpressionEvaluator fallback for anything `{{ }}`-wrapped but
        # more complex than that, before ever falling through to
        # "treat the whole source as one literal string item" below -
        # otherwise the filter chain rendered to ONE JSON-array-shaped
        # STRING ("[\"daemon\",\"bin\",...]") pushed as a single item,
        # instead of being evaluated and flattened into real per-item
        # loop iterations (`user: name={{ item }}` then tried to
        # useradd a literal string containing commas and brackets as
        # one username).
        stripped = raw.strip
        if !value && stripped.starts_with?("{{") && stripped.ends_with?("}}")
          rendered = substitutor.substitute(stripped, strict: true)
          # A source whose `when:` clause skipped its registering task
          # renders through the bare-variable path to the literal string
          # `"undefined"` (e.g. `{{ mysql_users_wo_passwords.query_result }}`
          # with no `| default(...)` filter and the register never set).
          # parse_list_result
          # correctly returns nil on "undefined" (it isn't valid JSON),
          # but then the code falls through to the literal-source branch
          # below and pushes the substituted raw template as ONE loop
          # item, producing a single `item=undefined` iteration that
          # then crashes downstream as `DROP USER undefined@%`.
          # Ansible's with_community.general.flattened correctly yields
          # zero items for a missing-var source (skipping the whole
          # task when all sources are empty). The "undefined" sentinel
          # is the project's own (well-established) convention for
          # "no value", and the same with_community.general.flattened
          # code path already does the analogous skip for the `{{ var |
          # default([]) }}` shape - this just makes the no-filter
          # bare-`{{ var }}` shape match the same skip behavior. The
          # check is `rendered.strip not in no-value sentinels` rather
          # than a more general "parse as JSON" because the whole
          # point is that the strings "undefined", "", "[]", and "{}"
          # are the project's own no-value sentinels (a bare
          # `{{ missing_var }}` reference renders to "undefined"; a
          # `{{ missing_var | default([]) }}` filter chain where the
          # whole `missing_var` is undefined renders to ""; a
          # `{{ existing_var.list | default([]) }}` chain where the
          # var IS set but the underlying value is itself an empty
          # list renders to "[]"; same for "{}" on an empty dict). A
          # filter chain that legitimately produced a non-empty list,
          # a non-empty dict, a string, or any other value would never
          # render to any of these four strings through this
          # evaluator.
          if rendered.strip != "undefined" && rendered.strip != "" && rendered.strip != "[]" && rendered.strip != "{}" && (parsed = parse_list_result(rendered, vars_context))
            value = JSON::Any.new(parsed)
          end
        end

        if value
          if value.raw.is_a?(Array)
            # Elements are pushed as-is here, including nested lists and
            # still-unrendered template strings - the call sites' post-
            # render one-level flatten splices whatever an element turns
            # out to be a list (see the loop_items_needs_flatten flag set
            # above).
            value.as_a.each { |item| result << item }
          else
            result << value
          end
        else
          # A literal source (not a bare `{{ var }}` reference or a
          # `{{ }}`-wrapped filter-chain expression at all) - dev-sec
          # os_hardening's own with_flattened sources are mostly plain
          # literal paths ('/usr/local/sbin', '/usr/local/bin', ...)
          # mixed with exactly one templated (often-empty-by-default)
          # list source. Previously `next unless value` dropped every
          # literal source outright, so a loop mixing literal paths with
          # one templated source produced ZERO items instead of the
          # literal paths themselves - found via os-hardening's own
          # "find files with write-permissions for group" task (6
          # literal paths + `{{ os_env_extra_user_paths }}`, default
          # `[]`), which skipped outright instead of running find
          # against any of the 6 real directories. Still substituted
          # (not just pushed raw) in case a literal source has `{{ }}`
          # embedded alongside other text, not only as the whole string.
          #
          # A `{{ }}`-wrapped source whose only variable is missing
          # also lands here (the complex-template fallback at the
          # top of this loop ALSO returns nil for it now - see the
          # `rendered.strip != "undefined"` guard there). The same
          # skip-for-missing-var policy applies: a substituted result
          # that is one of the project's own no-value sentinels - the
          # literal string "undefined" (a bare `{{ missing_var }}`
          # reference), the empty string "" (a `{{ missing_var |
          # default([]) }}` filter chain where the filter's
          # undefined?-check on a fully-missing variable doesn't
          # trigger the default - verified by test_eval9.cr: `q.r |
          # default([])` with `q` missing returns ""), OR the string
          # "[]" (a `{{ existing_var.query_result | default([]) }}`
          # chain where the var IS set but the underlying value is
          # itself an empty list, so the finalization renders it as
          # the JSON-string "[]") - is "no value", not "one item with
          # that value". Ansible's with_community.general.
          # flattened yields zero items for any of these no-value
          # sentinels. Pushing the bogus value would cascade into
          # downstream `{{ item.X }}` rendering as "undefined" again
          # (or as nothing for ""), which then crashes for any tool
          # that tries to use the bogus value (devsec.mysql_hardening's
          # DROP USER undefined@% is the live example that surfaced
          # this). A legitimate literal source that wants the bare
          # string "[]" pushed as one item is implausible - roles
          # iterate lists, not the string representation of a list.
          substituted = substitutor.substitute(raw).strip
          case substituted
          when "undefined", "", "[]", "{}"
            # no items from this source - all four are "the engine
            # has no value to give this loop" sentinels
          else
            # A template-led source (`{% set list = [] %}...{{ list }}`,
            # ypid.dm's "Ensure alternative display managers are absent")
            # reaches no earlier branch: it neither matches a bare
            # `{{ name }}` nor starts with `{{`, so only here is it
            # rendered. Real's templar resolves such a source to the
            # native LIST it renders (`['gdm3']` -> one `gdm3` item, and
            # `item` in the task is that string), so iterate the parsed
            # elements like the resolved-value path above; pushing the
            # rendered text whole bound the Python-style repr text as a
            # single item (`(item=['gdm3'])`).
            if templated_term?(raw) && (list = parse_list_result(substituted, vars_context))
              list.each { |item| result << item }
            else
              result << JSON::Any.new(substituted)
            end
          end
        end
      end
      result
    end

    # Real flattened.py's _check_list_of_one_list + _do_flatten over one
    # literal term: a single-element list unwraps until it reaches a
    # non-list (so [[1]] is the one item 1) and every multi-element list
    # recurses, which is what makes `with_flattened: [[1,2], [3]]` iterate
    # 1, 2, 3 instead of binding a list per source.
    private def flatten_literal_terms(term : JSON::Any) : Array(JSON::Any)
      loop do
        list = term.as_a?
        break unless list && list.size == 1
        term = list[0]
      end
      if list = term.as_a?
        list.flat_map { |element| flatten_literal_terms(element) }
      else
        [term]
      end
    end

    # with_nested: resolve each raw source string (a `{{ var }}` list
    # reference, a filter chain, a literal scalar, or a JSON-serialized
    # literal sub-array - see loop_kw.nested_sources) against the variable
    # context, turn each into its element list, and take the cartesian
    # product via LoopResolver.with_nested. Mirrors resolve_loop_flattened's
    # own defer-until-runtime design; strictness mirrors resolve_loop_
    # template (a bare undefined source raises, a filter chain rendering to
    # the "undefined" sentinel raises, and both flow through
    # resolve_loop_items_or_raise like every other loop-source failure).
    private def resolve_loop_nested(task : Task, vars_context : Hash(String, JSON::Any), host_name : String = "localhost") : Array(JSON::Any)?
      sources = task.loop_kw.nested_sources
      return nil unless sources

      LoopResolver.with_nested(nested_together_source_lists(sources, vars_context, host_name))
    end

    # Resolve each raw with_nested:/with_together: source string to its
    # element list: a bare `{{ var }}`/filter-chain source through
    # resolve_template_value + the expression evaluator, a literal source
    # through substitution (a JSON-array rendering expands; a string term
    # iterates per character; the whole-string "undefined" sentinel stays
    # one item). Shared by resolve_loop_nested and resolve_loop_together,
    # which differ only in the combinator applied to the lists.
    private def nested_together_source_lists(sources : Array(String), vars_context : Hash(String, JSON::Any), host_name : String) : Array(Array(JSON::Any))
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host_name)
      sources.map do |raw|
        value = resolve_template_value(raw, vars_context)

        unless value
          bare = raw.strip
          if bare.starts_with?("{{") && bare.ends_with?("}}")
            bare = VarSubstitutor.whole_span_expression(bare)
            # Ansible fails a nested/together source whose filter chain
            # pipes a genuinely undefined variable through a strict filter
            # (issue #242: `{{ groups.x | union(cert) }}` with no such
            # group), so with when: false the task prints a single
            # skipping line - not one per item of the defined sides. The
            # lenient evaluator below instead reads the missing side as
            # empty and iterates the others; intercept before it runs so
            # the raise routes through resolve_loop_items_or_raise's
            # skip-vs-fail handling.
            if undefined_name = Krikri.undefined_filter_chain_source(bare, vars_context)
              raise Krikri.strict_undefined_error(undefined_name, vars_context)
            end
            result = expression_evaluator_for(vars_context).evaluate(bare)
            if result == "undefined"
              raise Krikri.strict_undefined_error(bare, vars_context)
            end
            parsed = parse_list_result(result, vars_context)
            value = JSON::Any.new(parsed) if parsed
          end
        end

        if value
          LoopResolver.source_term_elements(value)
        else
          # A literal source (possibly with embedded {{ }} text) - substituted
          # as one string; only when the substitution renders to JSON array
          # text does it expand to multiple elements (the literal sub-array
          # entry form).
          substituted = substitutor.substitute(raw).strip
          if substituted.starts_with?('[') && (parsed = try_parse_json_array(substituted))
            parsed
          else
            # The whole-string "undefined" sentinel keeps the old one-item
            # shape (the engine-has-no-value sentinel resolve_loop_flattened
            # also skips); a literal that substituted to a plain STRING term
            # is iterated per CHARACTER, same as the parse-time literal
            # path (with x=12, `with_nested: ["a-{{ x }}-b", [1]]`
            # iterates a,-,1,2,-,b).
            if substituted == "undefined"
              [JSON::Any.new(substituted)]
            else
              LoopResolver.source_term_elements(JSON::Any.new(substituted))
            end
          end
        end
      end
    end

    # The dict lookup plugin's own type refusal, the ONE place that builds
    # it: lookup/dict.py raises it for every non-Mapping term
    # ("the 'dict' lookup plugin expects a dictionary, got '<str(term)>' of
    # type <class '<type(term)>')", no trailing period), and every with_dict:
    # route - a literal term list, a templated source, a filter chain -
    # funnels its refusal through here.
    private def dict_lookup_type_error(term : JSON::Any) : LoopLookupError
      LoopLookupError.new(
        "The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, " \
        "got '#{python_str(term)}' of type <class '#{dict_term_type_name(term)}'>)")
    end

    # The class name the dict lookup prints for a non-Mapping term. Ansible
    # templates every term before the lookup runs, so a resolved scalar
    # reaches it as its internal tagged class - str, int and float alike -
    # while a bool is not taggable and stays plain (live-verified vs
    # ansible-core 2.21.6: bare `with_dict: ldap_auth_config`,
    # `with_dict: 5`, `with_dict: 1.5` and `with_dict: true` print
    # _AnsibleTaggedStr / _AnsibleTaggedInt / _AnsibleTaggedFloat / bool).
    # A templated LIST is the lazy template container, not a plain list -
    # even a literal list term, which ansible's term templating still wraps
    # (live-verified vs 2.21.6: `with_dict: - [1, 2]` and `with_dict: - "{{
    # git_users }}"` with `git_users: []` both print
    # _AnsibleLazyTemplateList, issue #2345).
    private def dict_term_type_name(term : JSON::Any) : String
      case term.raw
      when String  then Krikri::TAGGED_STR_TYPE
      when Int64   then Krikri::TAGGED_INT_TYPE
      when Float64 then Krikri::TAGGED_FLOAT_TYPE
      when Array   then Krikri::LAZY_TEMPLATE_LIST_TYPE
      else              python_type_name(term)
      end
    end

    # The dict lookup plugin's own term semantics (lookup/dict.py: every
    # term must be a Mapping, each contributes one {'key','value'} entry per
    # key, and the lookup validates every term BEFORE any item is produced -
    # so one non-dictionary term fails the whole task, never a partial
    # iteration). Shared by the literal with_dict:-as-list path
    # (resolve_loop_dict_terms) and the runtime templated-source path in
    # resolve_loop_template.
    private def dict_lookup_terms(terms : Array(JSON::Any)) : Array(JSON::Any)
      items = [] of JSON::Any
      terms.each do |term|
        term_hash = term.as_h?
        raise dict_lookup_type_error(term) unless term_hash
        items.concat(LoopResolver.with_dict(term_hash.transform_keys(&.to_s)))
      end
      items
    end

    # A literal `with_dict:` LIST that contains a non-dictionary element
    # (parse-time branch in PlaybookParser): the elements are the dict
    # lookup's terms, validated here where the LoopLookupError channel
    # (bodyless Origin: <unknown> block, bare registered msg) lives.
    private def resolve_loop_dict_terms(task : Task) : Array(JSON::Any)?
      terms = task.loop_kw.dict_terms
      return nil unless terms && (arr = terms.as_a?)
      dict_lookup_terms(arr)
    end

    # What each loop keyword makes of a `!unsafe` scalar source
    # (live-verified vs ansible-core 2.21.6).
    private def untrusted_loop_source(kind : String, text : String) : Array(JSON::Any)
      value = JSON::Any.new(text)
      case kind
      when "loop"               then raise LoopTypeError.new("The `loop` value must resolve to a 'list', not 'str'.")
      when "with_dict"          then raise dict_lookup_type_error(value)
      when "with_indexed_items" then LoopResolver.with_indexed_items([value])
      when "with_nested"        then LoopResolver.with_nested([LoopResolver.source_term_elements(value)])
      when "with_together"      then LoopResolver.with_together([LoopResolver.source_term_elements(value)])
      else                           [value]
      end
    end

    # with_together: zip the per-source lists elementwise via
    # LoopResolver.with_together instead of the cartesian product
    # resolve_loop_nested takes.
    private def resolve_loop_together(task : Task, vars_context : Hash(String, JSON::Any), host_name : String = "localhost") : Array(JSON::Any)?
      sources = task.loop_kw.together_sources
      return nil unless sources

      LoopResolver.with_together(nested_together_source_lists(sources, vars_context, host_name))
    end

    # The one-level splice `with_items:` applies to a resolved list: a
    # nested-list element contributes its own elements as items.
    private def flatten_with_items_one_level(items : Array(JSON::Any)) : Array(JSON::Any)
      items.flat_map { |item| item.as_a? || [item] }
    end

    # The FLATTENED item list together with the per-item fact tags that go
    # with it: `with_items:` contributes one extra item per element an inner
    # list holds, so the SOURCE item's tags must be repeated for each of
    # them - left unaligned, every tag lands on the wrong item and a label
    # render reads the tag of some other one. Both the executed loop and the
    # skipped-block printer flatten through here (issue #2451: the skipped
    # path had no tags at all to align).
    private def flatten_with_aligned_item_tags(items : Array(JSON::Any), tagged_item_paths : Array(Array(Array(String)))) : Tuple(Array(JSON::Any), Array(Array(Array(String))))
      aligned = [] of Array(Array(String))
      items.each_with_index do |item, idx|
        item_paths = tagged_item_paths[idx]? || [] of Array(String)
        if inner = item.as_a?
          inner.size.times { aligned << item_paths }
        else
          aligned << item_paths
        end
      end
      {flatten_with_items_one_level(items), aligned}
    end

    # The YAML keyword that carried this task's loop source, for the
    # embedded-template lookup-constant [WARNING]'s Origin (issue #339):
    # ansible's templar inherits the templated value's own position, which
    # for loop source values is the first character after the keyword AS
    # WRITTEN (`loop: ` vs `with_items: ` pin different calls - issue #228
    # established the same convention for error origins). Same derivation
    # shape locate_loop_source_line uses above; with_flattened is left out
    # for its same two-spellings reason. nil when only a `with_*` generic
    # lookup source with a dotted plugin spelling is present - the written
    # key can't be reconstructed from the plugin name then, and the
    # best-effort Origin convention (see emit_jinja_const_template_warning)
    # rather than a wrong needle line is the fallback.
    private def loop_source_keyword(task : Task) : String?
      task.loop_kw.template_kind || task.loop_kw.literal_kind ||
        (task.loop_kw.first_found ? "with_first_found" : nil) ||
        (task.loop_kw.fileglob ? "with_fileglob" : nil) ||
        (task.loop_kw.file ? "with_file" : nil) ||
        (task.loop_kw.subelements_list ? "with_subelements" : nil) ||
        (task.loop_kw.nested_sources ? "with_nested" : nil) ||
        (task.loop_kw.together_sources ? "with_together" : nil) ||
        (task.loop_kw.filetree ? "with_community.general.filetree" : nil) ||
        task.loop_kw.lookup_plugin.try { |plugin| plugin.includes?(".") ? nil : "with_#{plugin}" }
    end

    # Pushes the loop SOURCE's own file position for the duration of the
    # block, for the paths that render the source's own text OUTSIDE
    # #resolve_loop_items_or_raise (include_vars' with_first_found
    # candidates, a literal loop: list's per-item renders). ansible tags a
    # top-level fact read there at the source ELEMENT that named the fact
    # (mullholland.ntp's include_vars + with_first_found, issue #956), so
    # the read hook needs the same site the loop-keyword renders get.
    private def with_loop_source_site(task : Task, & : -> T) : T forall T
      key = loop_source_keyword(task)
      return yield unless key && (path = task.source_file)
      VarSubstitutor.push_loop_source_site(path, task.source_line, key)
      begin
        yield
      ensure
        VarSubstitutor.pop_loop_source_site
      end
    end

    # The WhenEvaluationError for an UndefinedVariableError raised while a
    # loop source or item renders, carrying the "Origin:" stanza its cause
    # link should print when the miss belongs to something other than a
    # playbook line: a lookup('template') render reports the template FILE
    # itself, the way real's own render failure does (live-verified vs
    # 2.21.6, issue #1512), not the loop source that invoked it.
    private def when_error_for(ex : UndefinedVariableError) : WhenEvaluationError
      err = WhenEvaluationError.new(ex.message, detail_kind: WhenEvaluationError.detail_kind_for(ex), undefined_name: WhenEvaluationError.undefined_name_for(ex))
      if ex.is_a?(TemplateRenderUndefinedError)
        # Newline-terminated like origin_context_block, so the chain
        # printer's own trailing newline still leaves the blank line
        # before the fatal result line.
        err.cause_origin = ErrorBlock.origin_context(File.expand_path(ex.template_path), 0, nil, show_content: false) + "\n"
      end
      err
    end

    # *enclosing_conditional_false* is set by the skip printer for a looped
    # child of a when:-false block: real PREPENDS the block's clause to the
    # child's own when: list, so that False clause short-circuits the whole
    # conditional and the child's own clauses are never evaluated - not even
    # to raise. Without it, a child whose own clause dereferences the
    # still-unbound `item` (robertdebock.autofs's "Create mountpoints" behind
    # `when: autofs_maps is defined`, issue #2092) reported a conditional
    # error block real never prints.
    private def resolve_loop_items_or_raise(task : Task, host : Host, vars_context : Hash(String, JSON::Any), enclosing_conditional_false : Bool = false, & : -> Array(JSON::Any)?) : Array(JSON::Any)?
      # A source that resolves but is never executed (a when:-false block's
      # skip printer) must not leave its one-element-array fact tether for
      # the next task's loop to pick up.
      VarSubstitutor.clear_loop_source_fact_tether
      VarSubstitutor.clear_pending_loop_source_tagged_values
      # While the loop's own value renders, register its playbook position
      # under its YAML keyword so warnings originate there (#339); the
      # ensure below pops it, guarded so an outer registration survives.
      loop_key = loop_source_keyword(task)
      loop_param_registered = false
      if loop_key && task.source_file
        VarSubstitutor.set_current_task_param(task.source_file, task.source_line, loop_key, task.loop_kw.template)
        VarSubstitutor.push_loop_source_site(task.source_file, task.source_line, loop_key)
        loop_param_registered = true
      end
      yield
    rescue ex : VariableSubstitutor::FilterEngine::FilterFailureError
      # A filter PLUGIN failure (`The filter plugin '...' failed: ...`) is
      # real's BARE lookup-shaped failure at the loop keyword's VALUE token
      # (issue #3578); a bare built-in message like first's "No first item,
      # sequence was empty." keeps the generic "Task failed:" chain.
      message = ex.message.to_s
      if message.starts_with?("The filter plugin '") || message.starts_with?("The test plugin '") ||
         message.starts_with?("The lookup plugin '")
        raise LoopLookupError.new(message, origin_known: true,
          cause_text: PluginFailure.split_chain(message)[1])
      end
      raise WhenEvaluationError.new(message)
    rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
      # Same degrade-to-failed-task treatment as the UndefinedVariableError
      # case below - a loop: source referencing a filter/test this engine
      # doesn't implement (a role-local filter_plugins/ module krikri
      # can't execute at all - a real, understood scope limit) would
      # otherwise propagate as an unrescued exception all the way out of
      # #run and crash the ENTIRE krikri-playbook process instead of just
      # failing this one
      # task, losing every other host/task the run would otherwise have
      # completed. ansible-core reports the unknown filter/test as a
      # template syntax error pinned at the loop keyword's VALUE token
      # with a BARE registered msg (no "Task failed:" prefix) - the same
      # LoopLookupError(origin_known: true) shape the FirstFoundLookupError
      # rescue below uses, not a when:-evaluation failure (issue #119).
      raise LoopLookupError.new(TemplateSyntaxErrorText.wrap(ex.message.to_s), origin_known: true)
    rescue ex : VariableSubstitutor::TemplateSyntaxError
      raise LoopLookupError.new(ex.message || TemplateSyntaxErrorText::BARE, origin_known: true)
    rescue ex : KrikriJinja::TemplateError
      # No engine error may escape the loop-source render and kill the
      # whole run (issue #3578). Translate each class into the task failure
      # the hand-rolled `{{ }}` path produces: an undefined consumption
      # fails the task with its cause chain, a plugin failure keeps the
      # bare lookup-shaped wording, a compile error keeps its syntax
      # wording, and any other runtime template error fails the task.
      msg = ex.raw_message.sub(/\Aline \d+: /, "")
      if msg.starts_with?("The filter plugin '") || msg.starts_with?("The test plugin '") ||
         msg.starts_with?("The lookup plugin '")
        cause = if ex.is_a?(Krikri::FilterPluginTemplateError)
                  ex.cause_record || PluginFailure.split_chain(msg)[1]
                else
                  PluginFailure.split_chain(msg)[1]
                end
        raise LoopLookupError.new(msg, origin_known: true, cause_text: cause)
      end
      if detail = PluginFailure.executed_filter_detail(msg)
        cause = ex.is_a?(Krikri::FilterPluginTemplateError) ? ex.cause_record || PluginFailure.split_chain(detail)[1] : PluginFailure.split_chain(detail)[1]
        raise LoopLookupError.new(detail, origin_known: true, cause_text: cause)
      end
      if ex.kind == KrikriJinja::ErrorKind::Undefined
        if failure = Krikri.chain_failure_failure(msg, vars_context)
          raise when_error_for(UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?))
        end
        wording = Krikri.jinja_attribute_miss_wording(msg)
        raise when_error_for(UndefinedVariableError.new(wording, Krikri.undefined_message_blamed_name(wording)))
      end
      raise WhenEvaluationError.new(msg.empty? ? "expression evaluation failed" : msg)
    rescue ex : Krikri::ExpressionFailure
      # A lookup (or plugin) failing inside the loop source's own template
      # is a task failure, never a silent empty loop, and never
      # when:-shielded - real runs the loop source before any conditional.
      # Its Origin is the loop keyword's VALUE token (origin_known: true,
      # issues #12 and #774), unlike the with_first_found: keyword's
      # bodyless Origin: <unknown> shape.
      msg = ex.message || "lookup failed"
      cause = case ex
              when Krikri::FilterPluginError
                ex.cause_record || PluginFailure.split_chain(msg)[1]
              when Krikri::TestPluginError
                ex.cause_record || ex.cause_text || PluginFailure.split_chain(msg)[1]
              when Krikri::LookupPluginError
                ex.cause_record
              else
                PluginFailure.split_chain(msg)[1]
              end
      raise LoopLookupError.new(msg, origin_known: true, cause_text: cause)
    rescue ex : UndefinedVariableError
      # Real templates delegate_to: before when:, so a failing delegate
      # render fails the task even behind a False when:; an empty render
      # becomes None and the when: decides as before.
      if task.delegate_to
        begin
          resolve_delegate_host(task, host, vars_context, strict: true)
        rescue err : WhenEvaluationError
          raise err unless err.is_a?(EmptyDelegateError)
        end
      end
      if !enclosing_conditional_false && (when_condition = task.when_condition)
        # Only a clean False skips: real evaluates when: before the loop
        # source, and any raise (a separate undefined name, a bare access
        # to the unbound loop var) falls through to the loop error below
        # after its deferred block is displayed. The probe goes through
        # evaluate_when/evaluate_when_items so fact-read deprecations and
        # per-clause positions match a normal when: evaluation; the
        # second rescue covers only the raw engine errors its pre-render
        # checks let through unwrapped - anything else propagates.
        substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
        when_probe_error : WhenEvaluationError? = nil
        skippable = begin
          if task.when_condition_list
            !evaluate_when_items(task, vars_context, host, substitutor)
          else
            !evaluate_when(when_condition, vars_context, host, substitutor, task)
          end
        rescue err : WhenEvaluationError
          when_probe_error = err
          false
        rescue ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::UntrustedExpressionError | ConditionalEvaluator::OrderingTypeError | KrikriJinja::TemplateError | Krikri::ExpressionFailure | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | RenderExpressionError
          false
        end
        return nil if skippable
        emit_deferred_loop_when_error_block(task, host, when_probe_error) if when_probe_error
      end

      raise when_error_for(ex)
    ensure
      if loop_param_registered
        VarSubstitutor.pop_loop_source_site
        VarSubstitutor.pop_current_task_param
      end
    end

    # The registered task result for a loop-source typing/lookup failure
    # (LoopTypeError / LoopLookupError): real's registered fatal msg is
    # the BARE error - NO "Task failed:" prefix and NO "Module failed:"
    # middle. Whether the fatal dump carries
    # changed is MODULE-KEYED exactly like when_error_result's: every
    # module but debug: dumps it ("fatal: [host]: FAILED! =>
    # {"changed": false, "msg": "The lookup plugin 'first_found'
    # failed: ..."}" - live-verified vs 2.21.6, issue #987
    # eggermontrob.mailserver), while debug: dumps msg alone
    # (Ansible's callback _clean_results keeps only msg for a debug:
    # result that has one).
    # _ansible_loop_source_error is what suppresses ResultDisplay's own
    # generic "Task failed."/"Module failed." chain block
    # (emit_task_error_block) for this failure: the [ERROR] block comes
    # from emit_loop_source_error_block instead.
    private def loop_source_error_result(ex : WhenEvaluationError, task : Task? = nil) : JSON::Any
      msg = ex.message || "The `loop` value must resolve to a 'list'."
      fields = {"changed" => false, "failed" => true, "msg" => msg}
      fields["_ansible_task_error_msg_only"] = true if task && debug_module?(task)
      fields["_ansible_loop_source_error"] = true
      # Loop-source resolution runs before ansible post-validates the
      # task's keywords, so a templated ignore_errors: never applies to
      # this failure (see Task#ignore_errors_before_keyword_templating?).
      fields["_ansible_pre_keyword_failure"] = true
      JSON.parse(fields.to_json)
    end

    @@loop_source_error_seen = Set(String).new

    # The [ERROR] block ansible-core prints before the fatal line
    # for a loop-source typing/lookup failure - NOT the "Task failed."
    # chain block a module failure gets:
    #
    #   a) LoopTypeError - the `loop:` keyword's own TypeError:
    #
    #     [ERROR]: The `loop` value must resolve to a 'list', not 'NoneType'.
    #     Origin: <abs task file>:<line>:<col>   <- the loop VALUE token
    #     (loop + 2 preceding source lines, numbered)
    #                ^ column <col>
    #     (blank)
    #     Provide a list of items/templates, or a template resolving to a list.
    #     (blank)
    #
    #     The tail is the raised error class's own help_text
    #     (LoopTypeError#help_text): LoopOmitError, the omit-scalar
    #     subclass, prints AnsibleValueOmittedError's "Callers must be
    #     prepared to handle this value..." line there instead
    #     (live-verified vs 2.21.6, issue #2402).
    #
    #     The Origin's column is the loop keyword's VALUE start (the quote
    #     of `"{{ x }}"`), NOT the task's name key and NOT the `loop:` key
    #     itself. The two-line-lookback
    #     excerpt + caret is the same SourceContext layout
    #     origin_context_block already renders byte-identically.
    #   b) LoopLookupError - a with_<lookup>: type refusal:
    #
    #     [ERROR]: <lookup plugin error>
    #     Origin: <unknown>
    #     (blank)
    #     invoke_lookup()
    #     (blank)
    #
    #     (a with_dict over a defined null).
    #   c) LoopLookupError with origin_known (a lookup that failed INSIDE
    #   the loop source's own template - `loop: "{{ query('first_found',
    #   'nope.yml') }}"`, issue #12):
    #
    #     [ERROR]: <lookup plugin error>
    #     Origin: <abs task file>:<line>:<col>   <- the loop VALUE token
    #     (loop + 2 preceding source lines, numbered)
    #                ^ column <col>
    #     (blank)
    #
    #     - the same excerpt shape as LoopTypeError but WITHOUT its
    #     "Provide a list..." tail. origin_known=false keeps the (b)
    #     bodyless shape: the with_<lookup>: keyword machinery invokes the
    #     lookup through helpers that carry no source position, so real
    #     prints `Origin: <unknown>` + the bare `invoke_lookup()` frame
    #     line (with_first_found: on a module task, on include_tasks: and
    #     on include_vars:, issue #12).
    # Deduped by full text like every other block (Display._deduplicate) -
    # the Origin's file:line:col makes it task-unique.
    private def emit_loop_source_error_block(task : Task, ex : WhenEvaluationError) : Nil
      msg = ex.message || ""
      return if msg.empty?

      # The origin-known branches below both pin the loop keyword in the
      # task's source file; read it once.
      source_file = begin
        path = task.source_file || @playbook_file
        path && File.file?(path) ? {path, File.read_lines(path)} : nil
      end

      if ex.is_a?(LoopControlInvalidNameError)
        origin = keyword_value_origin(task, ex.keyword)
        node = ErrorBlock::Node.new("Invalid '#{ex.keyword}'.")
        node.with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new("Invalid variable name '#{ex.name}'.",
            source_context: origin,
            help_text: "Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores."))
        ErrorBlock.emit(node)
        return
      end
      if ex.is_a?(LoopControlConversionError)
        origin = keyword_value_origin(task, ex.keyword)
        ErrorBlock.emit(ErrorBlock.keyword_chain(ex.keyword, ex.conversion, origin, origin))
        return
      end

      text = if ex.is_a?(LoopControlKeywordError)
               "[ERROR]: #{msg}\n#{keyword_value_origin(task, ex.keyword)}\n\n"
             elsif ex.is_a?(LoopLookupError) && ex.origin_known?
               return unless source_file && (pos = locate_loop_source_line(source_file[1], task))
               path, lines = source_file

               String.build do |io|
                 io << "[ERROR]: " << msg << "\n"
                 if plugin_cause = ex.cause_text
                   wrapper = PluginFailure.wrapper_without_detail(msg, plugin_cause)
                   io << "\n" << wrapper << "\n"
                 elsif load_failure = LookupLoadFailure.split(msg)
                   io << "\n" << load_failure[0] << "\n"
                 end
                 io << origin_context_block(path, lines, pos[0] + 1, pos[1])
                 io << "\n"
                 if plugin_cause
                   io << "<<< caused by >>>\n\n" << plugin_cause << "\n\n"
                 elsif load_failure
                   io << "<<< caused by >>>\n\n" << load_failure[1] << "\n\n"
                 end
               end
             elsif ex.is_a?(LoopLookupError)
               body_message, cause_message = LookupLoadFailure.split(msg) || {ex.body_message, ex.cause_message}
               String.build do |io|
                 io << "[ERROR]: " << msg << "\n"
                 if body = body_message
                   io << "\n"
                   io << body << "\n"
                   io << "Origin: <unknown>\n"
                   io << "\n"
                   io << "invoke_lookup()\n"
                   io << "\n"
                   io << "<<< caused by >>>\n"
                   io << "\n"
                   io << cause_message.to_s << "\n"
                   io << "\n"
                 else
                   io << "Origin: <unknown>\n"
                   io << "\n"
                   io << "invoke_lookup()\n"
                   io << "\n"
                 end
               end
             elsif ex.is_a?(LoopTypeError)
               return unless source_file && (pos = locate_loop_source_line(source_file[1], task))
               path, lines = source_file

               String.build do |io|
                 io << "[ERROR]: " << msg << "\n"
                 io << origin_context_block(path, lines, pos[0] + 1, pos[1])
                 io << "\n"
                 io << ex.help_text << "\n"
                 io << "\n"
               end
             else
               return
             end
      return unless @@loop_source_error_seen.add?(text)
      puts text
    end

    # Real displays a `when:` that raised against an UNBOUND item -
    # the deferred loop-source error's own conditional pass - as its own
    # [ERROR] block and only then re-raises the loop error. Its shape is
    # the ONE-record form - the clause label plus the detail, with the
    # failing clause's own Origin - never the "Task failed." chain a
    # task-level conditional failure gets, because the displayed error
    # carries no task result:
    #
    #   [ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined
    #   Origin: <abs file>:<clause value line>:<col>
    #   (2 leading context lines + the clause line, caret under the column)
    #   (blank)
    #
    # Shared by both sites that defer an error past the conditional pass: the
    # loop-SOURCE resolution (resolve_loop_items_or_raise) and the strict
    # loop-ITEM render (render_loop_items_strict_or_raise, whose enclosing-
    # block skip-display pass passes emit_when_error: false because real
    # short-circuits a merged conditional that is already False and reports
    # nothing). The fatal line names the loop error there either way - the
    # conditional block is extra context, never the failure.
    #
    # It lands on STDERR, not stdout: this block comes from `display.error`
    # straight out of the task executor, not from a task result, so a
    # transcript's stdout-then-stderr ordering puts it after the PLAY RECAP.
    #
    # The non-boolean class is the one displayed error that carries
    # its own cause chain and help text, so real renders it as the longer
    # shape - the clause label as its own segment, then the detail with the
    # same Origin, then the ALLOW_BROKEN_CONDITIONALS hint.
    private def emit_deferred_loop_when_error_block(task : Task, host : Host?, ex : WhenEvaluationError) : Nil
      msg = ex.message || ""
      return if msg.empty?
      msg = decorate_conditional_value_origin(task, msg, host)
      return unless conditional_evaluation_failure?(msg)
      inner = msg.starts_with?("Task failed: ") ? msg["Task failed: ".size..] : msg
      inner = "#{WHEN_EXPRESSION_FAILED_PREFIX}#{inner}" unless inner.starts_with?(WHEN_EXPRESSION_FAILED_PREFIX)

      source_context = nil
      if (task_pos = task_origin_position(task)) &&
         (cause = conditional_cause_position(task, "when", nil, task_pos))
        source_context = ErrorBlock.origin_context(cause[:path], cause[:idx] + 1, cause[:col])
      end

      detail = inner[WHEN_EXPRESSION_FAILED_PREFIX.size..]
      case ex.detail_kind
      when WhenEvaluationError::DetailKind::NonBooleanResult
        label = ErrorBlock::Node.new("#{WHEN_EXPRESSION_FAILED_PREFIX.rstrip(": ")}.", source_context: source_context)
        label.with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new(detail, source_context: source_context,
            help_text: "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."))
        ErrorBlock.emit_stderr(label)
      when WhenEvaluationError::DetailKind::UntrustedExpression
        label = ErrorBlock::Node.new("#{WHEN_EXPRESSION_FAILED_PREFIX.rstrip(": ")}.", source_context: source_context)
        label.with_chain(ErrorBlock::DIRECT_CAUSE, true,
          ErrorBlock::Node.new(detail, source_context: source_context,
            help_text: ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP))
        ErrorBlock.emit_stderr(label)
      when WhenEvaluationError::DetailKind::UndefinedName
        undefined_name = ex.undefined_name
        if undefined_name &&
           (task_pos = task_origin_position(task)) &&
           (clause = conditional_cause_position(task, "when", nil, task_pos)) &&
           !clause[:raw].matches?(/(?<![A-Za-z0-9_])#{Regex.escape(undefined_name)}(?![A-Za-z0-9_])/) &&
           (cause_origin = undef_chain_var_origin(task, undefined_name, reachable_from: clause[:raw]) ||
                           task_var_reference_origin(task, undefined_name, reachable_from: clause[:raw]))
          # A deferred loop when:-failure reached through a failing var VALUE
          # is the three-record chain emit_when_error_chain builds for the
          # non-deferred shape: ErrorBlock's brief message concatenates the
          # clause-labelled middle link with the bare cause, giving real's
          # head line, and the two events follow as their own records - the
          # middle link at the when: token, the cause at the value that read
          # it (issue #2378, live-verified vs 2.21.6).
          label = ErrorBlock::Node.new("#{WHEN_EXPRESSION_FAILED_PREFIX}Error while evaluating conditional.",
            source_context: source_context)
          label.with_chain(ErrorBlock::DIRECT_CAUSE, true,
            ErrorBlock::Node.new("'#{undefined_name}' is undefined",
              source_context: ErrorBlock.origin_context(cause_origin.path, cause_origin.line, cause_origin.column)))
          ErrorBlock.emit_stderr(label)
        else
          ErrorBlock.emit_stderr(ErrorBlock::Node.new(inner, source_context: source_context))
        end
      else
        ErrorBlock.emit_stderr(ErrorBlock::Node.new(inner, source_context: source_context))
      end
    end

    # The loop keyword's VALUE token position for the task whose source
    # we're looking at - the written `loop:`/`with_<lookup>:` key line
    # after the task's own `- name:`/start, column just past `<key>: `
    # (the same value-token convention locate_param_key_position uses).
    # When `missing` names the undefined variable ansible reported on, the
    # position narrows to the first list ELEMENT whose own template
    # references it - ansible templates the items in order and stops at
    # the first failing one (issue #228). With `element_index` - the ordinal
    # of the literal list element whose own render raised - the block-sequence
    # branch pins THAT element's value token instead of the first one, which
    # is where ansible's per-element Templar call reports it (issue #2001).
    private def locate_loop_source_line(lines : Array(String), task : Task, missing : String? = nil, element_index : Int32? = nil) : {Int32, Int32}?
      # Dedicated with_* branches record their sources in their own task
      # fields (never loop_kw.template_kind/literal_kind), so the kind
      # comes from those fields; ansible pins the caused-by Origin at that
      # keyword's VALUE token whatever with_* spelling carries it (#291).
      # with_flattened can't ride along: both spellings share one field, so
      # the written key line can't be derived from the task alone.
      kind =
        task.loop_kw.template_kind || task.loop_kw.literal_kind ||
          (task.loop_kw.subelements_list ? "with_subelements" : nil) ||
          (task.loop_kw.nested_sources ? "with_nested" : nil) ||
          (task.loop_kw.together_sources ? "with_together" : nil) ||
          (task.loop_kw.filetree ? "with_community.general.filetree" : nil) ||
          "loop"
      if inline = mid_line_keyword_value(task, kind)
        return inline
      end
      from_idx =
        if base = locate_name_line(lines, task)
          base[0]
        else
          return nil unless task.source_line > 0 && task.source_line <= lines.size
          task.source_line - 1
        end
      # A next-TASK entry at the task's own indent ends the scan; a nested
      # param element (`argv:`'s `- "true"`) is deeper-indented and doesn't.
      task_indent = lines[from_idx].size - lines[from_idx].lstrip.size
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if stripped.starts_with?("- ") && idx != from_idx && (line.size - line.lstrip.size) <= task_indent
        key_text = "#{kind}:"
        next unless stripped.starts_with?(key_text)
        key_idx = line.index(key_text)
        next unless key_idx
        rest = line[(key_idx + kind.size + 1)..]
        if rest.strip.empty?
          # Block-sequence value (`with_items:` with the item on the next
          # line): ansible pins the Origin at a list element's value
          # token, not at the end of the key line (issue #88). With the
          # reported undefined name it is the first element whose own
          # template uses that name - ansible templates the items in
          # order and stops at the first failing one (issue #228).
          # Sequence entries may sit at the SAME indent as their key in
          # YAML, so only a dedent (the next task/play) ends the search;
          # blank and comment-only lines are skipped in between.
          key_indent = line.size - line.lstrip.size
          first_element_pos = nil
          # Continuation lines of a block-mapping element are deeper than
          # its dash; skip them so a failing LATER element is still reached.
          element_dash_idx : Int32? = nil
          # Sibling-element ordinal, counted only for the elements the walk
          # actually visits (a nested list under a block-mapping element is
          # a continuation, not a sibling).
          element_ordinal = 0
          ((idx + 1)...lines.size).each do |val_idx|
            val_line = lines[val_idx]
            val_stripped = val_line.strip
            next if val_stripped.empty? || val_stripped.starts_with?("#")
            val_indent = val_line.size - val_line.lstrip.size
            break if val_indent < key_indent
            if (element_dash = element_dash_idx) && val_indent > element_dash
              next
            end
            if val_stripped.starts_with?("- ")
              dash_idx = val_indent
              element_dash_idx = dash_idx
              after_dash = val_line[(dash_idx + 1)..]
              pos = {val_idx, dash_idx + 2 + (after_dash.size - after_dash.lstrip.size)}
              if missing.nil? && element_index
                return pos if element_ordinal == element_index
                element_ordinal += 1
                next
              end
              # A flow-mapping/flow-list element (`- { line: 'Port {{ x }}' }`)
              # is pinned by ansible at the failing scalar's opening quote,
              # not at the `{` (issue #312).
              if missing && (after_dash.lstrip.starts_with?('{') || after_dash.lstrip.starts_with?('[')) &&
                 (quote_pos = first_missing_quoted_element(after_dash, missing))
                return {val_idx, dash_idx + 2 + quote_pos}
              end
              if missing
                first_element_pos ||= pos
                # A BLOCK-mapping element (`- key: "M2_HOME"` with the
                # failing value on a deeper `value:` line) does not end at
                # the dash line the way a scalar element does: ansible
                # pins the caused-by Origin at the failing INNER scalar's
                # value token, the opening quote of a quoted value or the
                # first character of a plain one (issue #314:
                # `value: "{{ install_dir }}"` reports
                # the `value:` line at the quote's column, and even an
                # inline `- key: "{{ install_dir }}"` is pinned at that
                # quote, not at the element start). Scan the element's own
                # lines in order and keep the element start only when
                # nothing in it references the missing name.
                if block_mapping_element?(after_dash) &&
                   (block_pos = first_block_mapping_missing_value(lines, val_idx, dash_idx, after_dash, missing))
                  return block_pos
                end
                return pos if loop_element_references_missing?(after_dash, missing)
              else
                return pos
              end
            else
              # The keyword's value is a block MAPPING scalar written on its
              # own line under the key (`with_dict:` newline
              # `  "{{ ... }}"`): ansible pins the Origin at that scalar's
              # first character - opening quote included - not at the end
              # of the key line (the caused-by Origin is the value's line/column, not a key-line-derived one).
              break if val_indent <= key_indent
              if missing && !(val_stripped.includes?("{{") && val_stripped.matches?(/\b#{Regex.escape(missing)}\b/))
                break
              end
              return {val_idx, val_indent + 1}
            end
          end
          return first_element_pos if first_element_pos
        end
        if missing && (quote_pos = first_missing_quoted_element(rest, missing))
          # Flow-list value: ansible's Origin is the FAILING element's
          # opening quote, not the `[` that starts the list
          # (issue #228).
          return {idx, key_idx + kind.size + 1 + quote_pos + 1}
        end
        column = key_idx + kind.size + 1 + (rest.size - rest.lstrip.size) + 1
        return {idx, column}
      end
      nil
    end

    # Does a block-sequence loop element's raw value text reference the
    # undefined name the failure reported? Word boundaries keep
    # `group_git_cloning` from matching inside `all_group_git_cloning`
    # (issue #228's defining repro).
    private def loop_element_references_missing?(after_dash : String, missing : String) : Bool
      return false unless after_dash.includes?("{{")
      !!after_dash.match(/\b#{Regex.escape(missing)}\b/)
    end

    # Inline flow-list value (`["ok", "{{ undef }}"]`, the text after the
    # loop keyword): 0-based offset of the opening quote of the first
    # quoted scalar whose own {{ }} template references the undefined
    # name. Quoted, because that quote is the value token ansible pins
    # the Origin at (issue #228).
    private def first_missing_quoted_element(rest : String, missing : String) : Int32?
      missing_re = /\b#{Regex.escape(missing)}\b/
      first_pos = nil
      {/"([^"]*)"/, /'([^']*)'/}.each do |pattern|
        rest.scan(pattern).each do |match|
          body = match[1]?
          next unless body
          next unless body.includes?("{{") && !!body.match(missing_re)
          pos = match.begin(0)
          first_pos = pos if first_pos.nil? || pos < first_pos
        end
      end
      first_pos
    end

    # Is a block-sequence element's text a block mapping (`- key: value`,
    # or `- key:` with the value nested deeper)? YAML makes any plain
    # text carrying a `key:`-shaped colon a mapping entry, so the failing
    # token can sit on a line other than the dash's - unlike a quoted or
    # flow scalar (`- "x"`, `- { ... }`), which is all on one line.
    private def block_mapping_element?(after_dash : String) : Bool
      plain = after_dash.lstrip
      return false if plain.empty? || plain[0].in?('"', '\'', '{', '[')
      plain.includes?(": ") || plain.ends_with?(":")
    end

    # The failing value token inside a BLOCK-mapping loop element
    # (`- key: "M2_HOME"` / `value: "{{ install_dir }}"`, issue #314):
    # walks the element's own lines in order - the dash line's inline
    # value plus every line indented deeper than the dash, until the next
    # `- ` at dash indent or a dedent - because ansible templates the
    # element's scalars in order and pins the caused-by Origin at the
    # first one referencing the missing name (a quoted value at its
    # opening quote, a plain one at its start, same token rules as the
    # flow-map case, issue #312). nil when nothing in the element
    # references the name, leaving the caller's element-start fallback in
    # place.
    private def first_block_mapping_missing_value(
      lines : Array(String), val_idx : Int32, dash_idx : Int32, after_dash : String, missing : String,
    ) : {Int32, Int32}?
      ((val_idx)..(lines.size - 1)).each do |idx|
        if idx == val_idx
          text = after_dash.lstrip
          next if text.empty?
          col0 = dash_idx + 1 + (after_dash.size - after_dash.lstrip.size)
        else
          raw = lines[idx]
          stripped = raw.strip
          next if stripped.empty? || stripped.starts_with?("#")
          break unless (raw.size - raw.lstrip.size) > dash_idx
          text, col0 = block_mapping_element_line_value(stripped, raw.size - raw.lstrip.size)
        end
        if (offset = block_mapping_value_missing_offset(text, missing))
          return {idx, col0 + offset + 1}
        end
      end
      nil
    end

    # The value-token region of one element line, as (text, 0-based
    # column of the text's first character): the payload after a nested
    # `- ` entry dash, or the value side of a `key: value` line. A lone
    # `-`, or a `key:` whose value is nested deeper, contributes no token
    # on its own line, returned as an empty text.
    private def block_mapping_element_line_value(stripped : String, indent : Int32) : {String, Int32}
      text = stripped
      col0 = indent
      return {"", col0} if text == "-"
      if text.starts_with?("- ")
        dash_tail = text[2..]
        lead = dash_tail.size - dash_tail.lstrip.size
        col0 += 2 + lead
        text = dash_tail.lstrip
      end
      # A plain `key:` (colon-space, or a colon at end of line) is a
      # mapping entry and the pinned token lives in its value; anything
      # else is the scalar itself.
      colon_idx = text.index(": ")
      colon_idx = text.size - 1 if colon_idx.nil? && text.ends_with?(":")
      if colon_idx
        tail = text[(colon_idx + 1)..]
        lead = tail.size - tail.lstrip.size
        return {tail.lstrip, col0 + colon_idx + 1 + lead}
      end
      {text, col0}
    end

    # 0-based offset within a block-mapping element line's value text of
    # the token ansible pins the caused-by Origin at: the opening quote
    # of the first quoted scalar whose own {{ }} template references the
    # missing name, else the plain value's first character (issue #314). nil when the value does not reference it.
    private def block_mapping_value_missing_offset(value : String, missing : String) : Int32?
      if (quote_pos = first_missing_quoted_element(value, missing))
        return quote_pos
      end
      return nil unless loop_element_references_missing?(value, missing)
      value.size - value.lstrip.size
    end

    # ansible tags the VALUE a deprecated fact read produced, and a loop item
    # that IS such a value (or holds one) keeps that tag for every read inside
    # the item's own templating operations. The item render's fact-read probe
    # only sees the tag while the item's template still holds the fact read; a
    # source the `set_fact:`/`register:` write already resolved renders
    # nothing at all, so the stored value's own recorded paths decide where
    # the tag sits inside each item (issue #2451: apham0001.pure_ftpd's
    # `with_dict: "{{ pureftpd_config_compiled }}"` iterates
    # `{'key': ..., 'value': 8}` items whose `value` member IS the
    # `ansible_processor_cores` read). Placement is by the value's own
    # identity - the descent real's per-value tags imply - so an untagged
    # sibling stays silent.
    private def seed_stored_tagged_item_paths(task : Task, vars_context : Hash(String, JSON::Any), host_name : String,
                                              items : Array(JSON::Any),
                                              tagged_item_paths : Array(Array(Array(String)))) : Nil
      return unless template = task.loop_kw.template
      return unless name = VarSubstitutor.bare_reference_name(template)
      paths = VarSubstitutor.stored_tagged_value_paths(host_name, name)
      return if paths.empty?
      source = vars_context[name]?
      return unless source
      items.each_with_index do |item, index|
        next unless index < tagged_item_paths.size
        values = paths.compact_map { |path| VarSubstitutor.access_subtree(source, path) }
        seed_tagged_paths_for_item(item, index, values, tagged_item_paths)
      end
    end

    # Append, to item *index*'s tagged paths, where each of *values* landed
    # inside the item (the item itself for a whole-item match, else the
    # unique nested path), skipping paths already recorded.
    private def seed_tagged_paths_for_item(item : JSON::Any, index : Int32, values : Array(JSON::Any), tagged_item_paths : Array(Array(Array(String)))) : Nil
      seeded = [] of Array(String)
      values.each do |value|
        if item == value
          seeded << WHOLE_ITEM_PATH
        elsif found = VarSubstitutor.unique_nested_value_path(item, value)
          seeded << found
        end
      end
      return if seeded.empty?
      existing = tagged_item_paths[index]
      tagged_item_paths[index] = existing + seeded.reject { |path| existing.includes?(path) }
    end

    # A filtered loop source (`users | flatten(1)`) resolves its items before
    # the item render, so the item's own text no longer carries the fact leaf;
    # place the fact's resolved value where it landed inside each item instead,
    # by value identity, so later reads of that member warn at their own sites.
    private def seed_source_tagged_item_paths(items : Array(JSON::Any),
                                              tagged_item_paths : Array(Array(Array(String))),
                                              tagged_values : Array(JSON::Any)) : Nil
      return if tagged_values.empty?
      items.each_with_index do |item, index|
        next unless index < tagged_item_paths.size
        seed_tagged_paths_for_item(item, index, tagged_values, tagged_item_paths)
      end
    end

    # Ansible resolves a task's module/action plugin before it ever
    # looks at what the loop would iterate over - an unresolvable module
    # is a fatal error regardless of whether the loop it's attached to
    # turns out to have zero items. Shared by when_passes? (the per-item/
    # non-looped path, called at least once whenever there's ≥1 loop item
    # to evaluate a when: against) and execute_looped_task's empty-loop
    # case (loop_items.empty?, where when_passes? is never reached at all
    # - nothing to iterate means nothing to call it on - so this module
    # check would otherwise silently never run and the task would just
    # print "skipping:" instead of the fatal rc=4 Ansible gives).
    # Found via robertdebock.postgres's "Create postgres database" task:
    # community.postgresql.postgresql_db, looped over the (empty-by-
    # default) postgres_databases, with the community.postgresql
    # collection not installed.
    # Renders every loop item strictly (deep_render_item's default), with
    # Ansible's when:-before-loop ordering on failure: a task-level
    # `when:` that evaluates False leniently (including the `when: item is
    # defined` idiom with `item` unbound) means the task is SKIPPED before
    # any item would ever have been templated (live-verified: `when:
    # false` + undefined loop item → skipping, never an error; `when:
    # true` + undefined item → task failed). Returns nil for
    # that skip case; raises WhenEvaluationError for the genuine failure
    # (the execute_looped_task call site turns it into one clean failed
    # task, same as a loop-source resolution failure).
    #
    # emit_when_error is false only for print_skipped_looped_task's
    # display pass: an enclosing block's when: is already False there, so
    # real short-circuits the merged conditional and never reports a
    # raising own when: - the caller collapses the render failure to the
    # plain skip line.
    private def render_loop_items_strict_or_raise(
      task : Task,
      loop_items : Array(JSON::Any),
      vars_context : Hash(String, JSON::Any),
      host : Host,
      tagged_item_paths : Array(Array(Array(String))),
      source_tether : Bool = false,
      emit_when_error : Bool = true,
    ) : NamedTuple(items: Array(JSON::Any)?, payload_items: Array(JSON::Any))
      host_name = host.name
      source_tagged_values = VarSubstitutor.take_pending_loop_source_tagged_values
      begin
        unsafe_items = loop_items_derive_from_unsafe_data?(task, host_name)
        # Unsafe-derived items are already rendered data (their whole source
        # was one direct reference) - the pass below would be their second
        # render, so it is skipped and the values are marked instead (see
        # loop_items_derive_from_unsafe_data?). Author-template items always
        # get their first render.
        #
        # Each item's render is probed for where a deprecated fact's own
        # value ended up, since ansible tags the value and a later read
        # that reaches it warns again (see
        # VarSubstitutor#emit_loop_item_fact_deprecation). Its own first
        # render is the block at the item's declaration.
        # with_nested:/with_together: carry their bare `{{ var }}` sources
        # as independent term lists (task.loop_kw.template is nil), so each
        # one's container is registered for the item render too - otherwise
        # the fact read inside a nested item leaf has no placeable Origin
        # and the INJECT_FACTS_AS_VARS block vanishes (issue #1223).
        # with_flattened: has the same shape (its sources live in
        # task.loop_kw.flattened, never loop_kw.template), so a leaf of the list
        # it iterates is equally unplaceable without this - and real warns
        # at that leaf's declaration exactly as it does for loop:. Only its
        # string sources name a container; a literal nested list has no
        # variable to register.
        flattened_containers = task.loop_kw.flattened.try(&.compact_map(&.as_s?))
        nested_containers = task.loop_kw.nested_sources || task.loop_kw.together_sources ||
                            flattened_containers || [] of String
        # with_flattened:'s keyword has no locatable position (its two
        # spellings collapse into one task field), so its item render pass
        # also has no templating-operation identity from the loop site -
        # real renders the whole list in ONE templar call and its shared
        # deprecate tag keeps only the first fact access, so a list whose
        # several leaves read the same fact warns once (live-verified vs
        # 2.21.6), not once per item.
        pass_op = task.loop_kw.flattened ? "loop-items:#{task.source_file}:#{task.source_line}:#{task.object_id}" : nil
        # Which element's own render raised, so the failure's cause stanza
        # can point at that element instead of the loop keyword's first one
        # (issue #2001).
        failing_item_index : Int32? = nil
        rendered = VarSubstitutor.with_loop_item_render_op(pass_op) do
          VarSubstitutor.with_preparing_loop_source_containers(nested_containers, vars_context, host_name) do
            VarSubstitutor.with_preparing_loop_source_container(task.loop_kw.template, vars_context, host_name) do
              if unsafe_items
                loop_items.each { tagged_item_paths << (source_tether ? [WHOLE_ITEM_PATH] : [] of Array(String)) }
                # Unsafe-derived items are already the payload form (their
                # whole source was one direct reference - no mapping key
                # was lifted into a key field, and a marked field would be
                # replaced by its own text, a no-op), so both representations
                # are the same array.
                {items: loop_items, payload_items: loop_items}
              else
                # Real's templar drops an Omit value out of the container
                # holding it during template finalization, so a loop-source
                # member that renders to `omit` is not an iteration at all -
                # never labelled, never printed, never counted.
                # systemli.apache24's `with_items:` builds one
                # `{{ 'mpm_x' if ... else omit }}` entry per mpm and its real
                # run iterates only the two that are not the configured one
                # (issue #2470).
                collected_items = [] of JSON::Any
                collected_payloads = [] of JSON::Any
                loop_items.each_with_index do |item, index|
                  failing_item_index = index
                  rendered_item, tagged_paths = VarSubstitutor.with_fact_read_probe { deep_render_item(item, vars_context, host_name) }
                  next if rendered_item.as_s? == OMIT_SENTINEL
                  tagged_item_paths << (source_tether ? tagged_paths + [WHOLE_ITEM_PATH] : tagged_paths)
                  collected_items << rendered_item
                  # The result-payload twin of the rendered item (issue
                  # #3786): a mapping-key-derived key field keeps its raw
                  # text there, everything else stays rendered.
                  collected_payloads << loop_item_payload_form(item, rendered_item)
                end
                {items: collected_items, payload_items: collected_payloads}
              end
            end
          end
        end
        rendered_items = rendered[:items]
        mark_unsafe_loop_items(rendered_items) if unsafe_items
        seed_source_tagged_item_paths(rendered_items, tagged_item_paths, source_tagged_values)
        seed_stored_tagged_item_paths(task, vars_context, host_name, rendered_items, tagged_item_paths)
        {items: rendered_items, payload_items: rendered[:payload_items]}
      rescue ex : UndefinedVariableError
        # Same A/B/C scoping as resolve_loop_items_or_raise above
        # (redhat_sap.sap_hana_hsr): this is the rescue the
        # user's exact case shape flows through - a LITERAL loop: list whose
        # entries embed an undefined `{{ }}` template never fails at
        # loop-source resolution (the literal list resolves fine), only
        # here, when the items themselves are strictly rendered - and the
        # conditional's own verdict decides: a cleanly-False clause skips
        # (A/C - an unbound `item` read through a tolerant definedness test
        # answers False rather than raising), anything else dies on the item
        # render's own error, after displaying the conditional's own block
        # when it raised (B, and issue #1867's
        # `item is none or item | length == 0`).
        if when_condition = task.when_condition
          substitutor = VarSubstitutor.new(vars: vars_context, host_name: host_name)
          skippable = begin
            if task.when_condition_list
              !evaluate_when_items(task, vars_context, host, substitutor)
            else
              !evaluate_when(when_condition, vars_context, host, substitutor, task)
            end
          rescue err : WhenEvaluationError
            emit_deferred_loop_when_error_block(task, host, err) if emit_when_error
            false
          rescue ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::UntrustedExpressionError | ConditionalEvaluator::OrderingTypeError | KrikriJinja::TemplateError | Krikri::ExpressionFailure | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | RenderExpressionError
            # Same unwrapped engine errors as resolve_loop_items_or_raise's
            # twin probe: never a clean verdict, so the item error wins.
            # Anything else is a programming error and propagates.
            false
          end
          return {items: nil, payload_items: [] of JSON::Any} if skippable
        end
        err = when_error_for(ex)
        err.failing_item_index = failing_item_index
        raise err
      rescue ex : KrikriJinja::TemplateError
        # The engine re-wraps anything a registered lookup/filter function
        # raises, so a plugin's own failure reaches here as a TemplateError
        # carrying its wording - routed like the raw exceptions below.
        err = loop_item_render_failure(task, ex)
        err.failing_item_index = failing_item_index
        raise err
      rescue ex : Exception
        # A lookup failure inside a loop item's own template (`lookup('file',
        # '~/.ssh/id_rsa.pub')` on a host without that file, ngine_io.
        # exoscale_compute) is a failed TASK in Ansible ("The lookup
        # plugin 'file' failed: ..."), never a process crash - this render
        # ran OUTSIDE every other rescue (the substitute_task_params one,
        # the resolve_loop_items_or_raise one above), so the bare Exception
        # escaped to #run and killed the whole binary with a stack trace
        # instead of failing exactly this task. Deliberately NOT routed
        # through the when:-skippable check above: Ansible fails the
        # task even when a `when:` would have skipped it (its keyword
        # finalization happens before the when: verdict matters - the
        # dockpack.gitlab_runner delegate_to case), and a lookup error is
        # a host-state problem, not an undefined reference.
        err = loop_item_render_failure(task, ex)
        err.failing_item_index = failing_item_index
        raise err
      end
    end

    # The ONE loop-source resolution funnel every looped task form
    # (regular task, handler, include_tasks/include_role/include_vars,
    # the when:-false skip printer) calls, so a new loop keyword source
    # cannot land on only some paths (the handler path had drifted to
    # omitting with_fileglob/with_file/with_dict/loop lookup sources
    # before issue #3497). Sources only resolve when the task actually
    # carries their keyword, so the full chain is safe for every caller.
    private def resolve_task_loop_items(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      enclosing_conditional_false : Bool = false,
    ) : Array(JSON::Any)?
      loop_shared_sub = task.loop_kw.fileglob || task.loop_kw.file ? VarSubstitutor.new(vars: vars_context, host_name: host.name) : nil
      items = resolve_loop_items_or_raise(task, host, vars_context, enclosing_conditional_false: enclosing_conditional_false) do
        task.loop_kw.items || resolve_loop_dict_terms(task) ||
          resolve_first_found(task, host, vars_context) ||
          resolve_fileglob(task, host, vars_context, shared: loop_shared_sub) ||
          resolve_with_file(task, host, vars_context, shared: loop_shared_sub) ||
          resolve_loop_template(task, vars_context) ||
          resolve_loop_nested(task, vars_context, host.name) ||
          resolve_loop_together(task, vars_context, host.name) ||
          resolve_loop_flattened(task, vars_context, host.name) ||
          resolve_loop_subelements(task, vars_context) ||
          resolve_loop_filetree(task, host, vars_context, shared: loop_shared_sub) ||
          resolve_loop_lookup(task, vars_context)
      end
      check_loop_control_keywords(task, host, vars_context) if items && !items.empty?
      items
    end

    # The loop_control values resolved for one task on one host. Kept off
    # Task: a task is shared by every host fiber, while loop_control
    # templates resolve per host (and per task run).
    private struct ResolvedLoopControl
      getter loop_var : String?
      getter index_var : String?
      getter? extended : Bool
      getter pause : Float64

      def initialize(@loop_var : String?, @index_var : String?, @extended : Bool, @pause : Float64)
      end
    end

    @loop_control_resolutions = Hash({UInt64, String}, ResolvedLoopControl).new

    private def resolved_loop_control(task : Task, host_name : String?) : ResolvedLoopControl
      if host_name && (entry = @loop_control_resolutions[{task.object_id, host_name}]?)
        return entry
      end
      ResolvedLoopControl.new(task.loop_kw.var, task.index_var, task.loop_kw.extended?, 0.0)
    end

    private def loop_var_for(task : Task, host_name : String?) : String?
      resolved_loop_control(task, host_name).loop_var
    end

    private def loop_var_name_for(task : Task, host_name : String?) : String
      loop_var_for(task, host_name) || "item"
    end

    private def index_var_for(task : Task, host_name : String?) : String?
      resolved_loop_control(task, host_name).index_var
    end

    private def loop_extended_for?(task : Task, host_name : String?) : Bool
      resolved_loop_control(task, host_name).extended?
    end

    private def loop_pause_for(task : Task, host_name : String?) : Float64
      resolved_loop_control(task, host_name).pause
    end

    private def sleep_before_loop_item(task : Task, host : Host, idx : Int32) : Nil
      return if idx == 0
      pause = loop_pause_for(task, host.name)
      sleep(pause.seconds) if pause > 0
    end

    # Real post-validates loop_control: once, after the loop source resolves,
    # in LoopControl's attribute order (loop_var, index_var, label, pause,
    # extended) and then validates the two variable names. The resolved values
    # are what every loop path binds/displays.
    private def check_loop_control_keywords(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      templates = task.loop_control_templates || Hash(String, String).new
      loop_var = resolve_loop_control_name(task, "loop_var", templates, task.loop_kw.var, host, vars_context)
      index_var = resolve_loop_control_name(task, "index_var", templates, task.index_var, host, vars_context)
      pause = resolve_loop_control_pause(task, templates, host, vars_context)
      extended = resolve_loop_control_extended(task, templates, host, vars_context)
      if loop_var && !valid_loop_variable_name?(loop_var)
        raise LoopControlInvalidNameError.new("loop_var", loop_var)
      end
      if index_var && !valid_loop_variable_name?(index_var)
        raise LoopControlInvalidNameError.new("index_var", index_var)
      end
      @loop_control_resolutions[{task.object_id, host.name}] = ResolvedLoopControl.new(loop_var, index_var, extended, pause)
    end

    private def resolve_loop_control_name(task : Task, keyword : String, templates : Hash(String, String),
                                          literal : String?, host : Host, vars_context : Hash(String, JSON::Any)) : String?
      if expr = templates[keyword]?
        result = render_keyword_template(task, keyword, expr, vars_context, host: host)
        if ex = result.error
          raise LoopControlKeywordError.new(keyword, loop_control_failure_message(ex)) if render_failure?(ex)
          raise ex
        end
        rendered = result.value
        return nil if rendered == Krikri::OMIT_SENTINEL
        return rendered
      end
      literal
    end

    private def resolve_loop_control_pause(task : Task, templates : Hash(String, String),
                                           host : Host, vars_context : Hash(String, JSON::Any)) : Float64
      if expr = templates["pause"]?
        result = render_keyword_template(task, "pause", expr, vars_context, host: host)
        if ex = result.error
          raise LoopControlKeywordError.new("pause", loop_control_failure_message(ex)) if render_failure?(ex)
          raise ex
        end
        rendered = result.value
        return 0.0 if rendered == Krikri::OMIT_SENTINEL
        return convert_loop_pause_text(task, rendered)
      end
      return 0.0 unless raw = task.loop_kw.pause_raw
      convert_loop_pause_raw(task, raw)
    end

    private def loop_pause_conversion_error(task : Task, value_repr : String) : LoopControlConversionError
      LoopControlConversionError.new("pause", KeywordMessage.conversion(value_repr, "float"))
    end

    private def convert_loop_pause_text(task : Task, rendered : String) : Float64
      stripped = rendered.strip
      if parsed = stripped.to_f?
        return parsed
      end
      return 1.0 if stripped.downcase == "true"
      return 0.0 if stripped.downcase == "false"
      raise loop_pause_conversion_error(task, ResultDisplay.python_repr(JSON::Any.new(rendered)))
    end

    private def convert_loop_pause_raw(task : Task, raw : JSON::Any) : Float64
      case value = raw.raw
      when Nil     then 0.0
      when Bool    then value ? 1.0 : 0.0
      when Int64   then value.to_f64
      when Float64 then value
      when String  then convert_loop_pause_text(task, value)
      else              raise loop_pause_conversion_error(task, ResultDisplay.python_repr(raw))
      end
    end

    private def resolve_loop_control_extended(task : Task, templates : Hash(String, String),
                                              host : Host, vars_context : Hash(String, JSON::Any)) : Bool
      if expr = templates["extended"]?
        result = render_keyword_template(task, "extended", expr, vars_context, host: host)
        if ex = result.error
          raise LoopControlKeywordError.new("extended", loop_control_failure_message(ex)) if render_failure?(ex)
          raise ex
        end
        rendered = result.value
        return false if rendered == Krikri::OMIT_SENTINEL
        decided = ansible_become_string_boolean(rendered)
        return decided unless decided.nil?
        raise LoopControlConversionError.new("extended", KeywordMessage.conversion(ResultDisplay.python_repr(JSON::Any.new(rendered)), "bool"))
      end
      task.loop_kw.extended?
    end

    private def loop_control_failure_message(ex : Exception) : String
      message = ex.is_a?(KrikriJinja::TemplateError) ? ex.raw_message : ex.message.to_s
      compile_failure = case ex
                        when KrikriJinja::TemplateError then ex.kind.syntax?
                        else
                          ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError) ||
                            message.starts_with?("No filter named") || message.starts_with?("No test named")
                        end
      return message if !compile_failure || TemplateSyntaxErrorText.prefixed?(message)
      TemplateSyntaxErrorText.wrap(message)
    end

    private def valid_loop_variable_name?(name : String) : Bool
      return false unless name.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      !{"True", "False", "None", "true", "false", "none", "not"}.includes?(name)
    end

    # The shared strict loop-item render: pushes the loop keyword's
    # source site, takes the loop-source fact tether and renders every
    # item before binding (the task/handler/skip paths all go through
    # here so a render-semantics fix lands once).
    private def render_task_loop_items(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      loop_items : Array(JSON::Any),
      tagged_item_paths : Array(Array(Array(String))),
      take_tether : Bool = true,
      emit_when_error : Bool = true,
    ) : NamedTuple(items: Array(JSON::Any)?, payload_items: Array(JSON::Any))
      source_tether = take_tether ? VarSubstitutor.take_loop_source_fact_tether : false
      with_loop_source_site(task) do
        render_loop_items_strict_or_raise(task, loop_items, vars_context, host, tagged_item_paths, source_tether, emit_when_error: emit_when_error)
      end
    end

    # The shared loop-error chain for a strict loop-source/item render
    # failure: prefixes "Task failed: " once, emits the [ERROR] chain and
    # returns the WhenEvaluationError the caller books. Both the
    # regular-task and handler funnels use this so their wording cannot
    # drift.
    private def loop_render_failure_error(task : Task, host : Host, ex : WhenEvaluationError) : WhenEvaluationError
      prefixed = ex.message.to_s.starts_with?("Task failed: ") ? ex.message.to_s : "Task failed: #{ex.message}"
      emit_loop_error_chain(task, prefixed, host, ex.cause_origin, ex.failing_item_index)
      WhenEvaluationError.new(prefixed)
    end

    private record PreparedLoopItems,
      items : Array(JSON::Any)? = nil,
      payload_items : Array(JSON::Any) = [] of JSON::Any,
      tagged_item_paths : Array(Array(Array(String))) = [] of Array(Array(String)),
      error : WhenEvaluationError? = nil,
      loop_error_chain_emitted : Bool = false,
      item_render_skipped : Bool = false

    # Resolve a task's or handler's loop source, render every item
    # strictly and apply the with_items: flatten in one place. Both the
    # regular-task path (executor_run_loop) and the handler path
    # (executor_handlers) call this; they cannot share
    # execute_looped_task itself because its per-item execution pipeline
    # (batching, per-item delegate/facts, finish_looped_task aggregates)
    # is regular-task-only, and handler results flow through
    # HandlerRunner's halt/display instead. The loop-source
    # LoopTypeError/LoopLookupError [ERROR] block and a strict item
    # render's loop-error chain are emitted here; a loop-source
    # WhenEvaluationError is returned unemitted so run_loop can still
    # apply its delegate_to:-before-when check before printing the chain.
    private def prepare_loop_items(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      enclosing_conditional_false : Bool = false,
      emit_when_error : Bool = true,
    ) : PreparedLoopItems
      # One loop pipeline's mapping-key provenance window (issue #3786):
      # the source resolution's with_dict/dict2items marks and the item
      # render's payload-form pass (render_loop_items_strict_or_raise)
      # consult within it, and the window closes with the pipeline - a
      # mark never leaks into another task's literal loop items.
      Krikri::LoopItemKeys.with_item_key_marks do
        tagged_item_paths = [] of Array(Array(String))
        loop_items = begin
          resolve_task_loop_items(task, host, vars_context, enclosing_conditional_false: enclosing_conditional_false)
        rescue ex : LoopTypeError | LoopLookupError
          emit_loop_source_error_block(task, ex)
          return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths, error: ex)
        rescue ex : WhenEvaluationError
          return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths, error: ex)
        end
        return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths) unless loop_items
        rendered = begin
          render_task_loop_items(task, host, vars_context, loop_items, tagged_item_paths, emit_when_error: emit_when_error)
        rescue ex : LoopLookupError
          emit_loop_source_error_block(task, ex)
          return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths, error: ex)
        rescue ex : WhenEvaluationError
          err = loop_render_failure_error(task, host, ex)
          return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths, error: err, loop_error_chain_emitted: true)
        end
        rendered_items = rendered[:items]
        if rendered_items.nil?
          return PreparedLoopItems.new(tagged_item_paths: tagged_item_paths, item_render_skipped: true)
        end
        payload_items = rendered[:payload_items]
        if task.loop_kw.items_needs_flatten?
          rendered_items, tagged_item_paths = flatten_with_aligned_item_tags(rendered_items, tagged_item_paths)
          # The payload twins flatten the same way: a flatten only ever
          # splits LIST items, and a payload twin never changes an item's
          # top-level shape, so the two arrays stay index-aligned.
          payload_items = flatten_with_items_one_level(payload_items)
        end
        PreparedLoopItems.new(items: rendered_items, payload_items: payload_items, tagged_item_paths: tagged_item_paths)
      end
    end

    private def loop_item_render_failure(task : Task, ex : Exception) : WhenEvaluationError
      loop_item_plugin_failure(task, ex) || WhenEvaluationError.new(ex.message || "Failed to render loop item")
    end

    # A lookup/filter/test PLUGIN failing while a loop item's own template
    # renders (nil when the exception is not a plugin failure). ansible
    # reports these through the machinery that invoked the plugin rather
    # than as a template error: a legacy `with_<lookup>:` keyword templates
    # its terms inside _invoke_lookup, which carries no source position, so
    # real prints the plugin's bare message, `Origin: <unknown>` and the
    # invoke_lookup() frame (live-verified vs 2.21.6 on Anthony25.
    # kubernetes-ampache's with_items: over lookup('template',
    # 'configmap.yml.j2'), whose null `kubernetes_ampache_config` role
    # default makes ansible.builtin.indent fail). A `loop:` list renders as
    # the task's own template, so its Origin stays the keyword's value token
    # (live-verified vs 2.21.6).
    private def loop_item_plugin_failure(task : Task, ex : Exception) : LoopLookupError?
      msg = ex.is_a?(KrikriJinja::TemplateError) ? ex.raw_message : (ex.message || "")
      return nil unless msg.starts_with?("The lookup plugin '") ||
                        msg.starts_with?("The filter plugin '") ||
                        msg.starts_with?("The test plugin '")
      cause = if ex.is_a?(Krikri::FilterPluginError)
                ex.cause_record || PluginFailure.split_chain(msg)[1]
              elsif ex.is_a?(Krikri::TestPluginError)
                ex.cause_record || ex.cause_text || PluginFailure.split_chain(msg)[1]
              elsif ex.is_a?(Krikri::FilterPluginTemplateError)
                ex.cause_record || PluginFailure.split_chain(msg)[1]
              elsif ex.is_a?(Krikri::LookupPluginError)
                ex.cause_record
              else
                PluginFailure.split_chain(msg)[1]
              end
      LoopLookupError.new(msg, origin_known: !loop_source_is_lookup_keyword?(task), cause_text: cause)
    end

    # Whether the task's loop list comes from a legacy `with_<lookup>:`
    # keyword (with_items included - it IS the items lookup) rather than
    # `loop:`/its with_list alias. See loop_item_plugin_failure.
    private def loop_source_is_lookup_keyword?(task : Task) : Bool
      {task.loop_kw.template_kind, task.loop_kw.literal_kind}.any? { |kind| kind.try(&.starts_with?("with_")) }
    end

    # task_executor.py (`run()` -> `_run_loop` -> `_check_loop_control`,
    # 2.21.6): a looped task whose loop_var (default "item") is already in
    # the task's variables - the outer include_tasks: loop's item threaded
    # into the included task's vars - warns once per run before the loop
    # binds it, the loop_var itself as the obj dump under Origin: <unknown>.
    #
    # The check lives INSIDE _run_loop, so it only runs for a loop that is
    # actually about to iterate: `run()` skips a zero-item loop directly
    # and routes a loop source it could not template to the non-loop path,
    # neither of which ever reaches _run_loop. Callers therefore pass the
    # RESOLVED items (post loop-source render), never the declared terms -
    # macunha1.confluent_kafka's `when: item.group is defined` over an
    # include's threaded item read the whole task as skipped with real
    # printing nothing at all (issue #2337), and gwerlas.system's empty
    # `with_subelements:` inside a looped include_tasks: printed neither
    # this line nor the deprecated-import blocks that task's own `vars:`
    # would have raised (issue #2336).
    #
    # Its msg names the VARIABLE, not the loop: Display.warning(msg:
    # f"The variable {var_value!r} is {conflict}."), with the same help
    # text and obj.
    private def warn_loop_var_collision(task : Task, host : Host, vars_context : Hash(String, JSON::Any), loop_items : Array(JSON::Any)) : Nil
      return if loop_items.empty?
      loop_var = loop_var_name_for(task, host.name)
      return unless vars_context.has_key?(loop_var)
      Krikri::ResultDisplay.emit_display_warning(
        "The variable '#{loop_var}' is already in use.\n" \
        "Origin: <unknown>\n\n" \
        "#{loop_var}\n\n" \
        "You should set the `loop_var` value in the `loop_control` option for the task to something else to avoid variable collisions and unexpected behavior."
      )
    end

    # Bind one loop iteration into *vars_context* and render the task's
    # vars: against it. The ONE copy every loop path uses (sequential,
    # batched, notify): three hand-copied versions drifted - only the
    # sequential one skipped keys a set_fact in this same loop already
    # wrote, so a batched/notify iteration re-seeded them from vars:.
    # *set_fact_keys* is that loop's accumulated set_fact names (nil for
    # a path that cannot observe one). loop_control.loop_var REPLACES
    # "item" (real binds only the custom name); task.vars entries for
    # the loop's own names never clobber the fresh binding (an included
    # task inherits its outer loop's item under the same key).
    private def bind_loop_item_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any), item : JSON::Any, idx : Int32, all_items : Array(JSON::Any), set_fact_keys : Set(String)?) : Nil
      loop_var = loop_var_for(task, host.name)
      index_var = index_var_for(task, host.name)
      vars_context["item"] = item unless loop_var
      vars_context[loop_var] = item if loop_var
      vars_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
      if index_var
        vars_context[index_var] = JSON::Any.new(idx.to_i64)
        vars_context["ansible_index_var"] = JSON::Any.new(index_var)
      end
      vars_context["ansible_loop"] = ansible_loop_vars(all_items, idx) if loop_extended_for?(task, host.name)
      task.vars.each do |key, raw_value|
        next if (key == "item" && loop_var.nil?) || key == loop_var || key == index_var || key == "ansible_loop_var" || key == "ansible_index_var"
        next if set_fact_keys.try(&.includes?(key)) || set_fact_outranks_task_var?(host.name, key)
        vars_context[key] = raw_value
      end
      render_task_vars(task, vars_context, host.name)
    end

    private def execute_looped_task(
      task : Task,
      host : Host,
      base_vars_context : Hash(String, JSON::Any),
      loop_items : Array(JSON::Any),
      exec_host : Host = host,
      tagged_item_paths : Array(Array(Array(String))) = [] of Array(Array(String)),
      payload_items : Array(JSON::Any) = [] of JSON::Any,
    )
      # An empty loop means the task skips cleanly - Ansible resolves
      # a looped task's module per-item inside _execute_internal, so with
      # zero items the module name is NEVER resolved and an unimplemented
      # module here is never reported (a looped missing-module task over
      # an empty list is a plain `skipping:`, rc=0; zero-iteration loops
      # would otherwise drive a bogus rc=4 "unavailable modules" exit on
      # an otherwise-green run).
      # A NON-empty loop's registration still happens per-item inside
      # when_passes?.
      #
      # *loop_items* arrive already strictly rendered, with_items:-flattened
      # and with their tagged paths from the shared prepare_loop_items
      # funnel (executor_run_loop), which is also the handler path's
      # loop-source/render entry point (issue #3497).
      rendered_items = loop_items

      # The loop-source render succeeded and there is something to iterate,
      # which is exactly the point real's _run_loop (and its loop_control
      # check) is reached - see warn_loop_var_collision.
      warn_loop_var_collision(task, host, base_vars_context, rendered_items)

      # Per-item fact target, for delegate_to:/delegate_facts: - only ever
      # diverges from `host` in the non-batched branch below (batching is
      # excluded outright for a delegate_to: task by loop_batch_eligible?).
      fact_hosts = Array(Host).new(rendered_items.size, host)
      # Per-item delegate target for the `ok: [source -> target]` host
      # line - tracked separately from fact_hosts (which only diverges
      # under delegate_facts:; the delegated DISPLAY applies to any
      # delegate_to: task).
      delegate_hosts = Array(Host).new(rendered_items.size, host)

      # Per-item `when:`-skipped items in the batched path must print their
      # "skipping:" line in iteration order alongside the executed items,
      # not during the batch-prep loop (which runs before the shared SSH
      # round trip, so its eager prints would lead the later-executed
      # items - a display-order divergence from real). Keyed idx -> what
      # finish_looped_task needs to replay the item's real registered
      # result; left empty by the one-at-a-time path, which prints its own
      # skips in order inside execute_task_once.
      # Per-item `when:`-failure [ERROR] chains print immediately before
      # THAT item's failed line in iteration order (ansible interleaves
      # block and failed line per item), so
      # both loop paths defer the emission to finish_looped_task's
      # in-order display instead of printing at their catch sites - the
      # batch-prep loop runs before any item displays, and the
      # one-at-a-time path collects its results before finishing too.
      # finish_looped_task detects the failing items off the result msg.
      skipped_items = Hash(Int32, SkippedLoopItem).new
      # Both paths render each iteration's when:/args/loop_control.label in
      # this fiber, in iteration order, so the per-item fact state below can
      # ride one frame whose flag is set per item (see
      # VarSubstitutor#emit_loop_item_fact_deprecation).
      VarSubstitutor.push_loop_item_fact_state(loop_var_name_for(task, host.name))
      # Deprecation blocks raised while the iterations template their own
      # when:/args. Real's worker runs each item in its own
      # DeferredWarningContext, so those blocks ride the item's result and
      # display at the item's own display point, after the module warnings
      # the result carries (callback/__init__.py's _handle_warnings prints
      # warnings before deprecations; live-verified vs 2.21.6: a looped
      # find: whose templated path read a top-level fact printed the
      # module's own [WARNING] line first, then both blocks, then the ok
      # line - and issue #1563's mysql_user connector warning led the same
      # task's args block the same way). Emitting at read time instead put
      # every item's reads ahead of the module's warnings and ahead of the
      # earlier items' own output. One window covers the whole pass because
      # a looped task's args template the same source text for every item,
      # so the blocks dedupe to the same single replay per distinct text:
      # finish_looped_task seeds them at the first item's display.
      item_deprecations = [] of ResultDisplay::PendingDeprecation
      # Real runs each iteration in its own DeferredWarningContext, so an
      # item's result carries only the entries THAT iteration raised - the
      # read of a top-level fact while templating the item's args lands on
      # the item, which matters as soon as the registered results are
      # printed or iterated (issue #1668, cameronbroe.nvm). The batched
      # path shares one window across the pass and slices each item's
      # entries back out; the sequential path takes a fresh window per item
      # so the item can be displayed before the next one starts.
      item_deprecation_ranges = Array(Tuple(Int32, Int32)?).new(rendered_items.size, nil)
      state = LoopFinishState.new
      label_base_context = task.loop_kw.label ? (base_vars_context || build_vars_context(task, host)) : nil
      batched = loop_batch_eligible?(task, host, exec_host, base_vars_context)
      item_results = Array(JSON::Any?).new(rendered_items.size, nil)
      # One shared task-vars `ansible_facts` namespace for the whole pass (see
      # #begin_loop_task_vars_facts): real's worker shares one task_vars dict
      # across a loop's items, and the action plugin's discovery write lands
      # in that shared dict - so the first item's interpreter discovery
      # satisfies every later item's _get_shebang gate and only the first
      # item's result stamps the fact (issue #3029). Every item's
      # vars_context references this one namespace.
      loop_facts, loop_facts_prev = begin_loop_task_vars_facts(task, base_vars_context)
      ResultDisplay.begin_task_deprecation_capture if batched
      begin
        if batched
          item_results = execute_looped_task_batched(task, host, base_vars_context, rendered_items, skipped_items, tagged_item_paths, item_deprecation_ranges, loop_facts)
        else
          # A running (not re-dup'd-from-base) vars_context
          # carries each iteration's ansible_facts forward
          # into the next - Ansible does the same for
          # set_fact:, and dev-sec os_hardening's own account-
          # list building depends on it: `set_fact:
          # system_users: "{{ system_users | default([]) +
          # [item] }}"` inside a loop needs iteration N to see
          # iteration N-1's accumulated list, not the loop's
          # starting value every time.
          running_vars_context = base_vars_context.dup
          # The pass's shared `ansible_facts` namespace replaces the base
          # dict snapshot every item inherits (see above) - the per-item
          # dups below all reference this same namespace, so the stamp-once
          # discovery write reaches them all.
          running_vars_context["ansible_facts"] = JSON::Any.new(loop_facts)
          # set_fact names THIS loop has already written (see the
          # per-item ansible_facts merge below) - they outrank the
          # task's own vars: for every later iteration even though
          # merge_ansible_facts only publishes them to @set_facts once
          # the whole loop finishes (finish_looped_task). That is
          # exactly what a `set_fact: x: "{{ x + [item] }}"` loop with
          # a `vars: {x: []}` seed relies on (ansible accumulates; the
          # pre-fix engine re-read the seed every iteration and kept
          # only the last item).
          loop_set_fact_keys = Set(String).new
          rendered_items.each_with_index do |item, idx|
            sleep_before_loop_item(task, host, idx)
            ResultDisplay.begin_task_deprecation_capture
            item_deprecation_start = ResultDisplay.task_deprecation_capture_size
            vars_context = running_vars_context.dup
            VarSubstitutor.loop_item_fact_tagged_paths = (tagged_item_paths[idx]? || [] of Array(String))
            VarSubstitutor.loop_item_fact_index = idx
            # Binding + per-item vars: re-render: see bind_loop_item_vars
            # (a task var referencing `item` was rendered once before
            # `item` existed; an inherited outer-loop item under the
            # same key must never clobber this loop's fresh binding).

            # A task-level vars: that references `item`
            # (linux-system-roles/kernel_settings' own
            # `vars: {new_item: "{{ {item.name: new_value}
            # }}"}` on a looped set_fact:) was only ever
            # rendered *once*, by build_vars_context, before
            # this loop even started - when `item` was still
            # unbound. Every iteration then reused that same
            # first (wrong) rendered value instead of
            # recomputing it against its own item. Restoring
            # task.vars' original unrendered text before each
            # iteration's render_task_vars call fixes this;
            # cheap enough even for a task whose vars: don't
            # reference item at all (identical result either
            # way), so no need to detect which case this is.
            #
            # `task.vars` also carries an inherited "item"/
            # loop_var binding when this task lives inside an
            # include_tasks: file whose OWN include statement
            # was itself looped (execute_include_tasks
            # propagates the outer iteration's item into
            # every included task's `vars` so a non-looped
            # included task can still see it - see the
            # comment there). When the included task ALSO has
            # its own `loop:`, blindly re-applying every
            # `task.vars` key here clobbered the fresh,
            # correct inner-loop "item"/loop_var binding set
            # two lines above with that stale OUTER value,
            # right before this same key would otherwise have
            # been used to render/execute the task - `{{ item
            # }}` (or a custom loop_var) inside the included
            # task's own loop resolved to the outer include's
            # item on every inner iteration instead of the
            # inner loop's real one. Found via robertdebock.
            # diskspace's own `mount.yml`, `include_tasks:`d
            # in a loop with `loop_var: mount`, whose own
            # `mount | Check space available` task loops
            # `ansible_facts['mounts']` under the default
            # `item` - the disk-space assertion never once
            # matched a real mount entry, so the whole role's
            # actual purpose (failing on low disk space)
            # silently never fired. The loop's own binding
            # must always win over an inherited one for the
            # same key.
            begin
              bind_loop_item_vars(task, host, vars_context, item, idx, rendered_items, loop_set_fact_keys)
            rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
              raise WhenEvaluationError.new(ex.message)
            end

            # delegate_to: templated against the loop variable
            # itself (geerlingguy.kubernetes' own "Set the
            # kubeadm join command globally.": `delegate_to:
            # "{{ item }}"`, `with_items: "{{ groups['all'] }}"`)
            # must be re-resolved per iteration, against THIS
            # item's own vars_context - the outer `exec_host`
            # passed into this method was resolved once, before
            # the loop ever bound "item", so a templated
            # delegate_to always saw it as undefined and
            # resolved to a host literally named "undefined"
            # (crashing the SSH connection outright, not just
            # producing a wrong result).
            # strict: true - the loop variable IS bound in this
            # item's vars_context, so a delegate_to:
            # referencing a genuinely undefined var fails the
            # task here (as WhenEvaluationError, caught by the
            # execute_looped_task call site's degrade-to-one-
            # clean-failed-task rescue) instead of resolving a
            # Host literally named "undefined".
            item_exec_host = task.delegate_to ? resolve_delegate_host(task, host, vars_context, strict: true) : exec_host
            # The delegate's own ansible_delegated_vars/connection magic
            # for THIS item. A templated delegate_to: naming its host from
            # the loop variable is only known here, and real hands these
            # vars to the item's when:/args exactly as it does for a
            # literal delegate_to: (issue #1304).
            if (delegate_text = task.delegate_to) && delegate_to_templated?(delegate_text)
              apply_delegated_task_vars(task, host, item_exec_host.name, vars_context)
            end
            fact_hosts[idx] = item_exec_host if task.delegate_facts? && task.delegate_to
            delegate_hosts[idx] = item_exec_host if task.delegate_to

            # A label that cannot template only WARNS (ansible-core 2.21's
            # _populate_item_label, see item_label_for) and keeps the raw
            # loop value as this item's label - the item then runs (or
            # skips) exactly as it would with a working label (issue
            # #2413).
            item_label = item_label_for(task, item, vars_context, host)
            # A when:-false item defers its "skipping:" line to
            # finish_looped_task like the batched path does: the
            # executed items are displayed there too, so printing the
            # skip inline here would put every skip ahead of them
            # (Ansible prints in iteration order).
            when_already_passed = task.when_condition.nil?
            if task.when_condition
              precheck_errored = false
              passes = begin
                # defer_unavailable_module: a when:-passing item on
                # an unported module must NOT skip here - Ansible
                # finalizes the args AFTER the when: and BEFORE the
                # module resolves, per item, so an undefined
                # variable in the args is a failed item ("Task
                # failed: Finalization of task args ... failed"),
                # not a silent skip (e.g. a looped task whose args
                # reference an undefined hostname: real fails the first
                # such task and halts the host, where skipping would
                # only die later on a genuinely unresolvable module
                # name in a deeper role).
                when_passes?(task, vars_context, host, item_label: item_label, defer_stats: true, defer_display: true, item: item, defer_unavailable_module: true)
              rescue WhenEvaluationError
                precheck_errored = true
                true # execute_task_once re-evaluates and turns the raise into a real failed result
              end
              unless passes
                skipped = SkippedLoopItem.new(item_label, @last_false_condition,
                  ResultDisplay.result_deprecations_since(item_deprecation_start))
                skipped_items[idx] = skipped
                # This iteration's own clause reads (a fact, a tagged stored
                # value) display ahead of its skip line, like every other
                # item's blocks - real prints them from the item's
                # DeferredWarningContext, before the line the item's skip
                # produces (live-verified vs 2.21.6).
                item_deprecation_ranges[idx] = {item_deprecation_start, ResultDisplay.task_deprecation_capture_size}
                complete_sequential_loop_item(state, task, host, rendered_items, item, idx, nil, skipped, fact_hosts, base_vars_context, delegate_hosts, tagged_item_paths, item_deprecations, label_base_context)
                next
              end
              when_already_passed = !precheck_errored
            end
            # No check-mode gate here: real's per-item attempt
            # loop runs under --check too (issue #1175,
            # live-verified vs 2.21.6: a looped yum task's items
            # each print their FAILED - RETRYING lines and carry
            # the attempts key in check mode).
            result = if plan = retry_plan(task, host, vars_context)
                       # Ansible retries each loop item independently
                       # under until:/retries:, so the loop_items branch
                       # must reach the until branch rather than return
                       # early and drop retries for looped tasks.
                       run_until_retries(task, host, vars_context, plan[0], item_exec_host, defer_loop_stats: true, item_label: item_label,
                         retry_attempts: plan[1], retry_delay: plan[2])
                     else
                       execute_task_once(task, host, vars_context, item_label: item_label, exec_host: item_exec_host, defer_loop_stats: true, loop_item: item, loop_index: idx, defer_when_chain: true, when_passed: when_already_passed)
                     end
            # Real labels the item while it RECORDS the result (its worker's
            # _populate_item_label), i.e. inside that iteration's own
            # DeferredWarningContext, so the label's read rides the item's
            # deprecations and replays at its display point. Without a
            # loop_control.label that read is the bare loop-var resolution,
            # whose block has no Origin - and it is filed on the result all
            # the same (issue #2376: galaxyproject.pulsar's first loop, whose
            # registered `results` carry it, live-verified vs 2.21.6).
            file_loop_item_label_deprecation(task, host, idx, tagged_item_paths, vars_context)
            item_deprecation_ranges[idx] = {item_deprecation_start, ResultDisplay.task_deprecation_capture_size}
            # A nil from a looped execute_task_once call on an
            # unported module is the arg-finalized unavailable
            # skip (execute_task_once returns nil silently for a
            # looped caller so this site owns the bookkeeping with
            # the item bound) - record it like the when:-false
            # flow above so the "skipping:" line prints from
            # finish_looped_task in iteration order.
            if result.nil? && task.unavailable_module && python_module_source_for(task).nil?
              perform_skip(task, host, item_label, defer_stats: true, defer_display: true, item: item, vars_context: vars_context)
              skipped = SkippedLoopItem.new(item_label, nil)
              skipped_items[idx] = skipped
              complete_sequential_loop_item(state, task, host, rendered_items, item, idx, nil, skipped, fact_hosts, base_vars_context, delegate_hosts, tagged_item_paths, item_deprecations, label_base_context)
              next
            end
            if result && (facts = result["ansible_facts"]?) && (facts_hash = facts.as_h?)
              set_fact_result = task.module_name.ends_with?("set_fact")
              facts_hash.each do |key, value|
                running_vars_context[key] = value
                loop_set_fact_keys << key if set_fact_result
              end
            end
            item_results[idx] = result
            complete_sequential_loop_item(state, task, host, rendered_items, item, idx, result, nil, fact_hosts, base_vars_context, delegate_hosts, tagged_item_paths, item_deprecations, label_base_context, payload_items[idx]?)
          end
        end
      rescue ex : Exception
        # An exception escaping the whole pass (a when:/args failure the
        # caller degrades to one failed result) never reaches a display
        # point, so replay the blocks before re-raising instead of
        # dropping them.
        ResultDisplay.flush_task_deprecation_capture_for_display
        raise ex
      ensure
        VarSubstitutor.pop_loop_item_fact_state
        end_loop_task_vars_facts(loop_facts_prev)
        item_deprecations.concat(ResultDisplay.take_task_deprecation_capture)
      end

      if batched
        attach_looped_item_result_deprecations(item_results, item_deprecation_ranges, item_deprecations)
      end
      finish_looped_task(task, host, rendered_items, item_results, fact_hosts, base_vars_context, delegate_hosts, skipped_items, tagged_item_paths, item_deprecations, item_deprecation_ranges, state, !batched, label_base_context, payload_items)
    end

    # Files each iteration's own controller-side deprecation entries on that
    # iteration's result, before the aggregate is built: real runs every
    # item under its own DeferredWarningContext, so a fact read while
    # templating the item's args rides the item, and a later task that
    # prints the registered results (or loops over them) shows it
    # (issue #1668, cameronbroe.nvm).
    private def attach_looped_item_result_deprecations(item_results : Array(JSON::Any?), ranges : Array(Tuple(Int32, Int32)?), pending : Array(ResultDisplay::PendingDeprecation)) : Nil
      ranges.each_with_index do |range, idx|
        next unless range
        next unless result = item_results[idx]?
        entries = ResultDisplay.result_deprecations_in_range(pending, range[0], range[1])
        ResultDisplay.attach_result_deprecations(result, entries)
      end
    end

    # The blocks one iteration of a looped task raised, sliced back out of
    # the pass-wide capture the same way its result's deprecation entries
    # are (see #attach_looped_item_result_deprecations). nil when that
    # iteration raised none.
    private def loop_item_held_deprecations(pending : Array(ResultDisplay::PendingDeprecation),
                                            ranges : Array(Tuple(Int32, Int32)?),
                                            idx : Int32) : Array(ResultDisplay::PendingDeprecation)?
      range = ranges[idx]?
      return nil unless range
      upper = Math.min(range[1], pending.size)
      lower = Math.min(range[0], upper)
      return nil if lower >= upper
      pending[lower...upper]
    end

    # Closes THIS item's own deprecation window and displays the item
    # immediately (ansible emits the item result before starting the next
    # iteration), then attaches the held blocks to the item's result so a
    # later task reading the registered aggregate still sees them.
    private def complete_sequential_loop_item(state : LoopFinishState, task : Task, host : Host, loop_items : Array(JSON::Any),
                                              item : JSON::Any, idx : Int32, result : JSON::Any?, skipped : SkippedLoopItem?,
                                              fact_hosts : Array(Host), base_vars_context : Hash(String, JSON::Any),
                                              delegate_hosts : Array(Host), tagged_item_paths : Array(Array(Array(String))),
                                              item_deprecations : Array(ResultDisplay::PendingDeprecation),
                                              label_base_context : Hash(String, JSON::Any)?,
                                              payload_item : JSON::Any? = nil) : Nil
      pending = ResultDisplay.take_task_deprecation_capture
      item_deprecations.concat(pending)
      if result
        ResultDisplay.attach_result_deprecations(result, ResultDisplay.result_deprecations_in_range(pending, 0, pending.size))
      end
      process_looped_item(state, task, host, loop_items, item, idx, result, skipped, fact_hosts, base_vars_context, delegate_hosts, tagged_item_paths, pending, label_base_context, payload_item)
    end

    # Whether execute_looped_task can send every surviving item through
    # one shared SSH round trip instead of one per item. Loop iterations
    # of a single task can never reference each other's *remote* results
    # (Ansible has no such semantic for a command's stdout/rc), unlike
    # mixed-task batching's references_register? check - but set_fact:
    # is purely controller-side and each iteration's result (its
    # ansible_facts) genuinely does need to carry into the next (see the
    # running_vars_context comment above) - a single upfront batch script
    # can't do that, so it's excluded here rather than silently losing
    # the accumulation.
    #
    # changed_when:/failed_when: do NOT need excluding here (they used
    # to be, copied over from task_batcher.cr's retroactive_verdict?
    # category for *mixed*-task batching, where the real concern is a
    # later task's changed_when referencing an earlier task's *not-yet-
    # applied* register: result) - execute_looped_task_batched already
    # calls apply_changed_failed_when per item, after the batch script
    # returns, using that item's own result. There's no cross-item
    # reference to get wrong the way mixed-task batching has. Excluding
    # it here bought nothing and cost a lot: konstruktoid-hardening's
    # "Find possible suid binaries" loops `command -v` over 411 items
    # with `changed_when: false, failed_when: false` (an extremely
    # common idiom for "this is read-only, never report changed") -
    # falling back to one real SSH round trip *per item* turned a task
    # that should take a couple of seconds into many minutes, consistent
    # with two separate real-host runs both dying of a `timeout 2400`
    # wrapper at the exact same point (identical line counts) rather
    # than any actual host/network failure.
    private def loop_batch_eligible?(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any)) : Bool
      return false unless @batching_enabled
      return false unless exec_host == host
      return false if task.module_name.ends_with?("set_fact")
      return false if task.delegate_to
      # A templated action:/local_action: resolves per item inside
      # execute_task_once; the batched-loop path pre-builds every
      # iteration's step from the parse-time params, which don't exist
      # for it yet.
      return false if task.templated_action
      return false if task.until_condition
      # See TaskBatcher.needs_controller_control_flow?: a `retries:`-only
      # attempt loop is just as sequential as an until: one.
      return false if task.retries_explicit?
      # raw:'s result is the connection's own pty capture, reshaped per item
      # only by the one-at-a-time path (see TaskBatcher::raw_task?), so a
      # batched loop of raw tasks loses that shape exactly as a grouped one
      # does (issue #960).
      return false if TaskBatcher.raw_task?(task)
      # A `timeout:` task's deadline is per ITEM in real: its SIGALRM
      # wraps each iteration's own handler.run (_run_loop calls _execute
      # per item, so every item gets a fresh full budget: a real-host
      # round diverged here, the batched loop letting a `sleep 30` item
      # run to completion and print `changed` under `timeout: 4`). One shared
      # SSH round trip cannot enforce a per-item deadline, so these fall
      # back to the one-at-a-time path, whose per-item dispatch carries
      # the deadline (execute_task_once -> PluginManager.execute_plugin,
      # remote kill included).
      return false if task.timeout_kw.value || task.timeout_kw.expr
      # loop_control.pause waits between iterations, which a shared SSH
      # round trip cannot do: run these one at a time.
      return false if loop_pause_for(task, host.name) != 0.0
      # An `async:` item is a DETACHED job the controller then polls, so each
      # iteration owns an ASYNC POLL/OK/FAILED line and a result carrying
      # ansible_job_id/results_file/started/finished. A batched loop runs
      # every item synchronously inside one SSH round trip, which silently
      # dropped all of it (issue #2466: amtega.packages' looped async dnf
      # printed a plain failed: line with no ASYNC FAILED above it, where
      # real printed "ASYNC FAILED on testhost: jid=<jid>" first). Same
      # exclusion TaskBatcher.needs_controller_control_flow? makes for a
      # non-looped async: task, including its templated-async_raw case -
      # async: only resolves to seconds per item inside execute_task_once.
      return false if task.async_seconds || task.async_raw
      # An unported module with no role-private library/ source can never be
      # dispatched by a batch script (there is no plugin binary to upload),
      # and the batched path's per-item when:-pre-check must not silently
      # skip a when:-passing item before its args are finalized - Ansible
      # fails such an item at "Finalization of task args" (a looped task
      # with an undefined arg variable).
      # Route these to the one-at-a-time path, which finalizes args per item.
      return false if task.unavailable_module && python_module_source_for(task).nil?
      return false if PluginManager.local_connection?(exec_host, vars_context, context_first: true)
      true
    end

    # Runs *loop_items* through one shared SSH round trip. When: is
    # evaluated per item up front (safe: an item's when: depends only on
    # `item` + the base context, both known before any remote call) and
    # skips are recorded exactly as the one-at-a-time path does via
    # when_passes? itself. Returns one result per item (nil = skipped or
    # never reached), consumed afterward by finish_looped_task exactly
    # like the one-at-a-time path's own results.
    private def execute_looped_task_batched(
      task : Task,
      host : Host,
      base_vars_context : Hash(String, JSON::Any),
      loop_items : Array(JSON::Any),
      skipped_items : Hash(Int32, SkippedLoopItem),
      tagged_item_paths : Array(Array(Array(String))),
      item_deprecation_ranges : Array(Tuple(Int32, Int32)?),
      loop_facts : Hash(String, JSON::Any),
    ) : Array(JSON::Any?)
      item_results = Array(JSON::Any?).new(loop_items.size, nil)
      item_contexts = Hash(Int32, Hash(String, JSON::Any)).new
      steps = [] of BatchScript::Step
      step_indices = [] of Int32
      # The result-time work in ITEM order - a step's interpretation and a
      # deferred argspec-violation discovery stamp (see
      # defer_interpreter_discovery_stamp) interleave exactly as the items
      # run: real decides each violation's stamp after the items before it
      # have either persisted discovery (a clean run) or left it pending (a
      # failure, #2684). Entries: {nil, item index} for a deferred stamp,
      # {step position, item index} for a step.
      result_order = [] of {Int32?, Int32}
      loop_items.each_with_index do |item, idx|
        item_deprecation_start = ResultDisplay.task_deprecation_capture_size
        vars_context = base_vars_context.dup
        VarSubstitutor.loop_item_fact_tagged_paths = (tagged_item_paths[idx]? || [] of Array(String))
        VarSubstitutor.loop_item_fact_index = idx
        # Binding + per-item vars: re-render (build_vars_context rendered
        # the task's vars: once, before "item" existed). A batched loop
        # never carries a set_fact
        # accumulation (loop_batch_eligible? refuses set_fact:), so
        # there is no per-loop set_fact key set to skip here - that
        # difference from the sequential path is inherent, not drift.
        begin
          bind_loop_item_vars(task, host, vars_context, item, idx, loop_items, nil)
        rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
          raise WhenEvaluationError.new(ex.message)
        end
        # The pass's shared `ansible_facts` namespace (see
        # #begin_loop_task_vars_facts) replaces the base snapshot this item's
        # dup inherited - every item references the one namespace real's
        # shared task_vars dict represents, so the first item's stamp-once
        # discovery write (#record_discovery_in_loop_task_vars) gates every
        # later item's stamp in the ordered result walk below.
        vars_context["ansible_facts"] = JSON::Any.new(loop_facts)
        item_contexts[idx] = vars_context

        # Per item, not per call: each iteration builds its own context
        # (base.dup + "item"), but when: and the step preparation both
        # read that same one.
        item_substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

        # Same keyword-before-when: ordering as execute_batch_group's
        # pre-render (issue #1427): ansible validates the play context -
        # this item's own or its parent block's become_user: - before the
        # item's when:, so a fact read templating the keyword prints its
        # deprecation block ahead of the clause's own. become: joins that
        # pre-conditional pass, rendered first because PlayContext
        # declares it ahead of become_user: (issue #1845).
        pre_become_flag_done = false
        pre_become_flag_error : Exception? = nil
        pre_become_user : String? = nil
        pre_become_user_done = false
        pre_become_user_error : Exception? = nil
        if task.when_condition
          begin
            resolve_task_become_flag(task, host, vars_context, item_substitutor)
            pre_become_flag_done = true
          rescue err
            pre_become_flag_error = err
          end
          begin
            pre_become_user = resolve_task_become_user(task, host, vars_context, item_substitutor)
            pre_become_user_done = true
          rescue err
            pre_become_user_error = err
          end
        end

        begin
          item_lbl = item_label_for(task, item, vars_context, host)
          unless when_passes?(task, vars_context, host, item_label: item_lbl, shared: item_substitutor, defer_stats: true, defer_display: true, item: item)
            # Defer the "skipping:" print to finish_looped_task so it lands
            # in iteration order with the executed items (Ansible's ordering);
            # printing here (during batch-prep, before the shared round
            # trip) would put skips ahead of the changed/ok lines.
            skipped_items[idx] = SkippedLoopItem.new(item_lbl, @last_false_condition,
              ResultDisplay.result_deprecations_since(item_deprecation_start))
            # The iteration's own clause reads display ahead of its skip
            # line, like every other item's blocks (see the one-at-a-time
            # path's identical record).
            item_deprecation_ranges[idx] = {item_deprecation_start, ResultDisplay.task_deprecation_capture_size}
            next
          end
        rescue ex : WhenEvaluationError
          # Same rationale as execute_task_once's own identical rescue -
          # a real failed result here (not a silent skip) lets
          # finish_looped_task's aggregation correctly count this as
          # failed=1, not skipped=1.
          #
          # The chain block result_display suppresses (via
          # _ansible_when_error_emitted) prints immediately before this
          # item's failed line - finish_looped_task emits it there, in
          # iteration order (the batch-prep loop runs before any item
          # displays). The chain dedups per distinct text, and
          # non-conditional failures (var-render) no-op.
          item_results[idx] = when_error_result(ex, task, host, loop_item: item, loop_index: idx, pre_keyword_failure: true)
          next
        end

        case outcome = prepare_batch_step(task, host, vars_context, shared: item_substitutor,
          pre_become_flag_done: pre_become_flag_done, pre_become_flag_error: pre_become_flag_error,
          pre_become_user: pre_become_user, pre_become_user_done: pre_become_user_done,
          pre_become_user_error: pre_become_user_error)
        when JSON::Any
          item_results[idx] = outcome
          result_order << {nil, idx} if deferred_discovery_stamp?(outcome)
        when BatchScript::Step
          # ignore_errors: is per-*task*, but forced true here regardless
          # of the task's own value: today's loop always attempts every
          # item even after an earlier one fails, and the script's fail-
          # fast (built for the mixed-task batch case, where a failure
          # really should stop the remaining tasks) would otherwise halt
          # the script on the first failing item without ignore_errors:,
          # silently changing that continue-after-failure behavior as a
          # side effect of batching it.
          steps << BatchScript::Step.new(outcome.plugin_target, outcome.config_json, true,
            outcome.module_name, outcome.become_user, outcome.params, outcome.become_flags, outcome.become_method)
          step_indices << idx
          result_order << {steps.size - 1, idx}
        end
        # Same per-item label read the one-at-a-time path files after its own
        # item ran: real's _populate_item_label runs when the item's result is
        # recorded, so the read belongs to that item's deprecations (issue
        # #2376: the batched loop left the item's list one entry short, while
        # its console block still printed from the display point).
        file_loop_item_label_deprecation(task, host, idx, tagged_item_paths, vars_context)
        item_deprecation_ranges[idx] = {item_deprecation_start, ResultDisplay.task_deprecation_capture_size}
      end

      step_results = if steps.empty?
                       # Controller-side item results only (a deferred stamp
                       # still needs its position, so the walk below runs even
                       # with no round trip).
                       Hash(Int32, JSON::Any).new
                     else
                       run_batch_steps(host, ConnectionSettings.resolve(host, item_contexts[step_indices.first]), steps, vars: item_contexts[step_indices.first])
                     end

      result_order.each do |step_pos, idx|
        vars_context = item_contexts[idx]
        if step_pos
          next unless interpreted = step_results[step_pos]?

          # Same invocation.module_args attach the one-at-a-time path does
          # inside execute_task_once - the batched path's per-item results
          # silently lacked it (pre-strict templates read `item.invocation`
          # as undefined, strict-undefined templating fails the task: Turgon37.
          # ssh_server's own `{{ ... | union([item.invocation.module_args.
          # creates]) }}` set_fact over the registered results).
          interpreted = attach_batch_step_invocation(task, steps[step_pos], interpreted, InvocationInjection.enabled?(vars_context))
          interpreted = shape_script_result(task, interpreted)
          interpreted = stamp_interpreter_discovery(task, host, host, vars_context, interpreted)
          item_results[idx] = apply_batch_build_changed_failed_when(task, interpreted, vars_context, host)
        else
          next unless (violation = item_results[idx])
          # A batched loop is never delegated (loop_batch_eligible? refuses
          # delegate_to:), so this resolves to the host itself - resolved
          # anyway so the stamp stays honest if that ever changes, the exec
          # host execute_task_once's identical hook gets from its caller.
          exec_host = resolve_delegate_host(task, host, vars_context)
          item_results[idx] = apply_deferred_discovery_stamp(task, host, exec_host, vars_context, violation)
        end
      end

      item_results
    end

    # The REGISTER name a loop source reads as a bare aggregate reference
    # `"{{ <name>.results }}"` (see #loop_item_tagged_paths).
    private def registered_loop_source_name(task : Task) : String?
      template = task.loop_kw.template
      return nil unless template
      template.strip.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\.results\s*\}\}\z/).try(&.[1])
    end

    # The paths inside THIS loop item whose value ansible tagged as a
    # deprecated fact's own. Two sources: the item render's own probe (see
    # render_loop_items_strict_or_raise), and - for a loop iterating a
    # REGISTERED aggregate - the tags recorded when the aggregate was
    # written, which ansible echoes into every per-item result under the
    # loop variable's name, so this loop's items carry them on. The label
    # templating is where that tag trips again (issue #2376:
    # galaxyproject.pulsar's `label: "{{ item.item }}"` over a loop whose
    # items came from `"{{ ansible_user_id }}"`, live-verified vs 2.21.6).
    private def loop_item_tagged_paths(task : Task, host : Host, index : Int32,
                                       tagged_item_paths : Array(Array(Array(String)))) : Array(Array(String))
      paths = tagged_item_paths[index]? || [] of Array(String)
      register_name = registered_loop_source_name(task)
      if register_name
        registered = VarSubstitutor.registered_result_item_tagged_paths(host.name, register_name)
        registered[index]?.try &.each { |path| paths << path unless paths.includes?(path) }
      end
      paths
    end

    # Whether the loop_control.label's own template reaches one of the item's
    # tagged values: real templates the label as its own operation and keeps
    # the item's members unrendered until an access reaches one, so
    # `label: "{{ item.changed }}"` prints nothing while
    # `label: "{{ item.item }}"` trips the tag (issue #2376, live-verified
    # vs 2.21.6).
    private def label_reads_tagged_path?(label : String, loop_var : String, tagged : Array(Array(String)),
                                         vars_context : Hash(String, JSON::Any)) : Bool
      expressions = label.scan(/\{\{(.*?)\}\}/m).map(&.[1])
      return false if expressions.empty?
      expressions.any? do |expression|
        VariableSubstitutor::ExpressionReadPaths.with_scope(expression, vars_context) do
          VarSubstitutor.reads_tagged_item_paths?(loop_var, tagged)
        end
      end
    end

    # One iterated item whose `when:` evaluated false: everything
    # finish_looped_task needs to replay Ansible's registered shape for
    # it - the label its `skipping:` line shows, and the expression real
    # reports as that item's own `false_condition` (which is per-item, not
    # per-task: a `when:` LIST's failing clause, or the single condition
    # itself, evaluated against THIS item's bindings). `deprecations` are
    # the controller blocks this item's own clause read raised - real files
    # them on the item's skip dict, so the registered `results` a later loop
    # iterates carry them too (issue #2360).
    private record SkippedLoopItem, label : String, false_condition : String?, deprecations : Array(JSON::Any) = [] of JSON::Any

    # Per-loop bookkeeping accumulated as each item displays. Ansible emits
    # each item's result callback immediately after that item runs, so the
    # one-at-a-time path fills this during execution while the batched path
    # (whose items all complete together) fills it in finish_looped_task.
    private class LoopFinishState
      getter results = [] of JSON::Any
      property? any_changed = false
      property? any_failed = false
      property? any_unreachable = false
      property? any_when_failed = false
      property? any_pre_keyword_failure = false
      property? any_post_templating_failure = false
      property? any_unresolved_ignore_errors = false
      property executed_count = 0
    end

    # The INJECT_FACTS_AS_VARS block ansible prints while it LABELS a loop
    # item whose bound value IS a deprecated fact's own value (live-verified
    # against 2.21.6, issue #1221). A loop_control.label is rendered as its
    # own template, so the block carries the label's VALUE token; without
    # one ansible resolves the loop variable's NAME as a bare identifier
    # template (`resolve_variable_expression`), which carries an Origin only
    # when the task spelled out `loop_var:` - otherwise the untagged name
    # prints the "While processing 'item'" form with `Origin: <unknown>` and
    # the name itself as the excerpt.
    #
    # Every path that renders a loop item's label calls this - the executed
    # and batched loops, the looped include, and the skipped-block printer -
    # so "does this item trip it at all" is decided HERE rather than at each
    # call site: an item carrying no tag means its label render reaches no
    # deprecated value, and real prints nothing (issue #2451: the
    # skipped-block printer was the one path that asked nothing and dropped
    # the block PeterMosmans.apache2's skipped security-config loop earned).
    private def emit_loop_item_label_fact_deprecation(task : Task, tagged : Array(Array(String)),
                                                      vars_context : Hash(String, JSON::Any)) : Nil
      return if tagged.empty?
      loop_var = vars_context["ansible_loop_var"]?.try(&.as_s?) || task.loop_kw.var || "item"
      if label = task.loop_kw.label
        return unless label_reads_tagged_path?(label, loop_var, tagged, vars_context)
        origin = ResultDisplay.param_value_origin(task.source_file, task.source_line, "label", text: label)
        VarSubstitutor.emit_fact_deprecation(origin)
        return
      end
      if task.loop_kw.var && (origin = ResultDisplay.param_value_origin(task.source_file, task.source_line, "loop_var", text: task.loop_kw.var))
        VarSubstitutor.emit_fact_deprecation(origin)
      else
        ResultDisplay.emit_unplaced_top_level_fact_deprecation(loop_var)
      end
    end

    # Files one iteration's label read inside THAT iteration's deprecation
    # range, right before the range is recorded: real records the label while
    # it records the item's result, so the read rides the item's own
    # deprecations as well as its display point. Both loop paths call this,
    # so the batched one no longer leaves the entry off a registered result
    # (issue #2376).
    private def file_loop_item_label_deprecation(task : Task, host : Host, idx : Int32,
                                                 tagged_item_paths : Array(Array(Array(String))),
                                                 vars_context : Hash(String, JSON::Any)) : Nil
      emit_loop_item_label_fact_deprecation(task, loop_item_tagged_paths(task, host, idx, tagged_item_paths), vars_context)
    end

    # One loop item's display label: the loop_control.label rendered
    # against a context carrying THIS item (plus loop_var/index_var/
    # ansible_loop and the task's own vars: re-rendered per item), or the
    # item's plain Python repr when no label is configured. Shared by the
    # executed loop's aggregation (finish_looped_task) and the
    # skipped-block per-item skip printer (print_skipped_looped_task).
    # *label_base_context* is nil when the task has no loop_control.label
    # (and then no context is built at all - the common case).
    private def loop_item_display_label(task : Task, item : JSON::Any, idx : Int32, loop_items : Array(JSON::Any), label_base_context : Hash(String, JSON::Any)?, host : Host) : String
      return item_display(item) unless base = label_base_context
      label_context = loop_item_bound_context(task, item, idx, loop_items, base, host)
      # The vars: themselves already got
      # their real per-item verdict during execution.
      begin
        render_task_vars(task, label_context, host.name)
      rescue VariableSubstitutor::FilterEngine::UnknownFilterError | WhenEvaluationError
        nil
      end
      item_label_for(task, item, label_context, host)
    end

    # One loop ITEM's view of the task's vars: the base context with this
    # item bound (item/loop_var/index_var/ansible_loop) and the task's own
    # `vars:` re-applied in their RAW form, since base_vars_context
    # rendered them once before "item" existed. Callers that need them
    # settled call render_task_vars on the copy; ansible's own per-item
    # keyword post-validation sees exactly these bindings.
    private def loop_item_bound_context(task : Task, item : JSON::Any, idx : Int32, loop_items : Array(JSON::Any), base : Hash(String, JSON::Any), host : Host) : Hash(String, JSON::Any)
      item_context = base.dup
      # A custom loop_var REPLACES the automatic "item" binding - real
      # binds the loop value only under the loop_var's own name - so under
      # one, a task's own `vars: item:` (re-applied below) is what its
      # loop_control.label must see. Rheinwerk.update_scollector_config
      # loops the COLLECTOR INDEX under _update_scollector_config_index
      # with `vars: item: "{{ collectors[_update_scollector_config_index]
      # }}"`, its label reading `item.filename`: keeping the raw loop value
      # under "item" left `.filename` read off an Integer, so the label
      # failed and the item line printed `(item=None)` where real shows the
      # rendered label (issue #2201).
      loop_var = loop_var_for(task, host.name)
      index_var = index_var_for(task, host.name)
      item_context["item"] = item
      if loop_var
        item_context[loop_var] = item
      end
      item_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
      item_context["ansible_loop"] = ansible_loop_vars(loop_items, idx) if loop_extended_for?(task, host.name)
      # loop_control.index_var is bound during execution -
      # a label referencing it (`label: "LBL-{{ i }}"`)
      # rendered as "LBL-undefined" without the binding
      # here (the label sees the index).
      if index_var
        item_context[index_var] = JSON::Any.new(idx.to_i64)
        item_context["ansible_index_var"] = JSON::Any.new(index_var)
      end
      # Re-apply the task's own `vars:` with this item bound, same as both
      # execution paths do (see aisbergg.beats' loop_control.label, which
      # rendered "undefined" for a task var referencing item). Only the
      # DEFAULT loop_var shadows a task var named `item` - under a custom
      # loop_var real never binds `item`, so the task's own definition must
      # land here (issue #2201 above).
      task.vars.each do |key, raw_value|
        next if (key == "item" && loop_var.nil?) || key == loop_var || key == index_var || key == "ansible_loop_var" || key == "ansible_index_var"
        next if set_fact_outranks_task_var?(host.name, key)
        item_context[key] = raw_value
      end
      item_context
    end

    # ansible post-validates every task keyword per loop ITEM
    # (TaskExecutor._run_loop copies the task and re-templates no_log
    # against that item's own vars), so a role's `no_log: "{{ item.vtype ==
    # 'password' }}"` censors only the secret iterations. Resolving the
    # expression once against base_vars_context - built before "item" was
    # bound - printed those items' dicts in full (ucr.mailman3's debconf
    # loops, issue #1572).
    private def resolve_loop_item_no_log(task : Task, item : JSON::Any, idx : Int32, loop_items : Array(JSON::Any), base_vars_context : Hash(String, JSON::Any)?, host : Host) : Bool
      return task.no_log? unless task.no_log_expr
      base = base_vars_context || build_vars_context(task, host)
      item_context = loop_item_bound_context(task, item, idx, loop_items, base, host)
      # A task var referencing the item only renders now that it is bound;
      # its per-item verdict belongs to the execution path, so a rendering
      # failure here leaves the expression to resolve as-is.
      begin
        render_task_vars(task, item_context, host.name)
      rescue VariableSubstitutor::FilterEngine::UnknownFilterError | WhenEvaluationError
        nil
      end
      resolve_task_no_log(task, item_context)
    end

    # The oneline callback prints the aggregate with every item in it, so an
    # item whose own no_log: resolves true is censored here (issue #2970).
    private def censor_loop_items(task : Task, host : Host, loop_items : Array(JSON::Any), base_vars_context : Hash(String, JSON::Any)?, aggregate : Hash(String, JSON::Any)) : JSON::Any
      entries = aggregate["results"]?.try(&.as_a?)
      return JSON::Any.new(aggregate) unless entries && task.no_log_expr && entries.size == loop_items.size
      censored = entries.map_with_index do |entry, idx|
        resolve_loop_item_no_log(task, loop_items[idx], idx, loop_items, base_vars_context, host) ? Krikri::Oneline.censored_result(entry, exception: Krikri.result_failed_flag(entry)) : entry
      end
      JSON::Any.new(aggregate.merge({"results" => JSON::Any.new(censored)}))
    end

    # One loop item's display and result-entry construction. The
    # one-at-a-time path calls this right after an item completes so the
    # item's result line lands before the next item's own output (ansible's
    # _run_loop sends each item callback as it finishes); the batched path
    # calls it once the shared round trip has finished.
    private def process_looped_item(state : LoopFinishState, task : Task, host : Host, loop_items : Array(JSON::Any), item : JSON::Any, idx : Int32, result : JSON::Any?, skipped : SkippedLoopItem?, fact_hosts : Array(Host)?, base_vars_context : Hash(String, JSON::Any)?, delegate_hosts : Array(Host)?, tagged_item_paths : Array(Array(Array(String)))?, held : Array(ResultDisplay::PendingDeprecation), label_base_context : Hash(String, JSON::Any)?, payload_item : JSON::Any? = nil) : Nil
      # The result-payload twin of *item* (issue #3786): every field of
      # the payload's item binding - the registered per-item result, the
      # display dumps and the skip entries - carries this, whose
      # mapping-key-derived key field keeps the raw text the way ansible's
      # untemplated result export does. *item* itself (the rendered one)
      # stays the source of the label, the no_log verdicts and the error
      # chains, matching real's templar-mediated reads.
      payload = payload_item || item
      unless held.empty?
        ResultDisplay.defer_captured_deprecations_for_display(held)
      end
      # ansible labels the item AFTER it ran, by templating the loop
      # variable's own NAME (or loop_control.label) as a fresh template -
      # reading an item that IS a deprecated fact's own value trips the
      # deprecation there, so this block lands after the item's when:/args
      # blocks and before its line. See #emit_loop_item_label_fact_deprecation.
      # A when:-skipped item is labelled only while real DISPLAYS its
      # result, so a skip whose export died (see
      # skipped_result_displayed?) never gets this block - the
      # shared verdict is asked once here and reused by the line below
      # (issue #2384). An executed item always displays.
      item_displayed = skipped.nil? || skipped_result_displayed?(task, item_level: true, vars_context: base_vars_context)
      if item_displayed
        emit_loop_item_label_fact_deprecation(task, loop_item_tagged_paths(task, host, idx, tagged_item_paths), label_base_context || base_vars_context || {} of String => JSON::Any)
      end
      # A per-item `when:`-false iteration prints in iteration order so the
      # "skipping:" line interleaves with the executed items exactly as
      # Ansible does.
      if skipped
        # Real shows the held blocks ahead of the skip line (see
        # perform_skip's own replay for the solo path).
        ResultDisplay.flush_task_deprecation_capture_for_display
        connection_host = host.name
        shown = skipped_loop_item_censored_label(task, base_vars_context) || skipped.label
        item_no_log = task.no_log_raw_truthy? || resolve_loop_item_no_log(task, item, idx, loop_items, base_vars_context, host)
        base_vars_context.try { |vars| warn_skipped_no_log(task, vars) }
        # Same module-keyed -v dump rule the skipped-block printer uses
        # (see skipped_loop_item_suffix_for): debug shows the short
        # {false_condition, item} dump, everything else the full cleaned
        # per-item skip result.
        # Under the oneline stdout callback the per-item skip lines are
        # not rendered at all - the loop's single aggregate line carries
        # the skipped items in its results array. Real's callback also
        # prints nothing when exporting the item result raises (the
        # `displayed` verdict above, issue #2378).
        unless Krikri::Oneline.enabled? || !item_displayed
          puts "skipping: [#{connection_host}] => (item=#{shown}) #{skipped_loop_item_suffix_for(task, skipped.false_condition || task.when_condition, payload, idx, no_log: item_no_log, host_name: host.name)}".colorize(:cyan)
        end
        # Real records EVERY iterated item in the registered `results`,
        # the when:-false ones included - dropping them left a later
        # `loop: "{{ registered.results }}"` iterating an empty list and
        # printing a single bare `skipping:` where Ansible prints one line
        # per skipped item (konstruktoid.hardening's audit loop over an
        # earlier all-skipped loop's results).
        state.results << JSON::Any.new(loop_item_skip_result(task, payload, idx, skipped.false_condition, skipped.deprecations, host.name))
        return
      end

      unless result
        # Nothing to display for this item (its skip line already
        # printed): do not leak the held blocks into a later item.
        ResultDisplay.flush_task_deprecation_capture_for_display
        return
      end

      # A looped until: item's retry lines belong to THIS item's output:
      # ansible's retry callback fires while the item runs and the item's
      # result is displayed right after its last attempt, so the lines sit
      # between the item's own attempts and its status line - not every
      # item's attempt lines packed ahead of every item's result, which is
      # what printing them inline (before this in-order display) produced.
      if result_hash = result.as_h?
        result_hash.delete("_ansible_retry_lines").try(&.as_a?).try &.each do |line|
          puts line.as_s? || line.to_s
        end
      end

      # loop_control.label renders against this item, so it needs a
      # context carrying it - this method is handed only the results.
      # No label configured -> no context needed at all.
      item_label = loop_item_display_label(task, item, idx, loop_items, label_base_context, host)

      # A plugin can voluntarily skip a single loop item by returning
      # "skipped": true itself (unarchive's creates:-already-exists
      # check being the canonical case) - the single-task path has
      # always honored that, but this looped path treated such a
      # result as a normal execution: it printed "ok:", counted in
      # ok=/changed=, and even fed merge_ansible_facts. Ansible
      # instead prints each individually-skipped item as its own
      # "skipping: [host] => (item=...)" line (cyan) and leaves it out
      # of the executed set entirely - only the items that actually
      # ran decide the task's ok=/changed= recap bucket.
      if result["skipped"]?.try(&.as_bool) || false
        # Real displays a result's captured deprecations with that
        # result, ahead of its own status line - a check-mode-skipped
        # item's args/label reads included (the module skip happens
        # after arg finalization). This branch prints the skip line
        # inline instead of going through display_result, which owns
        # that flush for executed items. The item's module warnings come
        # first, like every other result display path (see
        # ResultDisplay.emit_result_warnings).
        ResultDisplay.emit_result_warnings(result)
        ResultDisplay.flush_task_deprecation_capture_for_display
        connection_host = host.name
        # no_log censors the loop item on the skipping line too (Ansible prints `(item=(censored due to no_log))` - the item
        # can itself be the secret)
        item_no_log = resolve_loop_item_no_log(task, item, idx, loop_items, base_vars_context, host)
        item_shown = item_no_log ? "(censored due to no_log)" : item_label
        unless Krikri::Oneline.enabled?
          puts "skipping: [#{connection_host}] => (item=#{item_shown}) #{Krikri::ResultDisplay.skip_result_suffix(result, payload, loop_var_for(task, host.name), module_name: task.module_name, no_log: item_no_log)}".colorize(:cyan)
        end
      else
        state.executed_count += 1
        merge_ansible_facts(fact_hosts.try(&.[idx]) || host, result, task.module_name.ends_with?("set_fact"), task)

        changed = Krikri.result_changed_flag(result)
        failed = Krikri.result_failed_flag(result)
        state.any_changed = true if changed
        state.any_failed = true if failed
        state.any_unreachable = true if unreachable_task_result?(result)
        state.any_when_failed = true if failed && result["_ansible_task_error_msg_only"]?.try(&.as_bool) == true
        if failed
          state.any_unresolved_ignore_errors = true if Krikri.unresolved_ignore_errors_result?(result)
          if pre_keyword_failure_result?(result)
            state.any_pre_keyword_failure = true
          else
            state.any_post_templating_failure = true
          end
        end

        item_delegate = delegate_hosts.try(&.[idx])
        delegate_target = item_delegate && item_delegate != host ? item_delegate.name : nil

        # An SSH-level unreachable loop item displays as ansible's own
        # per-item `failed:` line (the result carries no `failed` flag,
        # so the generic display below would show it as bare `ok:` -
        # issue #275's looped unreachable-delegate repro). Real instead
        # prints the item's [ERROR]/"Task failed." connection block
        # right before its `failed:` line (identical repeats dedup at
        # Display level, so a whole loop against one dead delegate shows
        # the block once); the msg is the task-level error brief + the
        # ssh transport's own error, never the "Failed to upload ..."
        # framing this engine's dispatch produces, because ansible's
        # exception there is raised by the ssh connection plugin.
        # The msg names the connection host ansible actually dialled -
        # the DELEGATE's own ansible_host (issue #1688: for a local
        # origin delegating to an ssh host, real's msg names the
        # delegate's 192.0.2.x, never the origin's inventory name) - so
        # a delegated item composes it off the delegate host, the same
        # host the dispatch itself resolved.
        # The block's shape: one plain segment for a DELEGATED item
        # whatever the ORIGIN host's own connection is (issue #1688,
        # live-verified vs 2.21.6 - same rule the non-looped
        # report_unreachable path already follows, issue #650), and the
        # chain shape only for a non-delegated item on a local origin
        # (see loop_unreachable_error_node for real's two shapes).
        if unreachable_task_result?(result) && !Krikri::Oneline.enabled?
          # A censored item keeps the same lines with the transport's
          # text and the item's payload hidden (live-verified vs 2.21.6,
          # issue #2970).
          item_censored = resolve_loop_item_no_log(task, item, idx, loop_items, base_vars_context, host)
          msg_host = delegate_target && item_delegate ? item_delegate : host
          unreachable_msg = item_censored ? "Task failed: Failed to connect to the host via ssh: <error censored due to no log>" : unreachable_loop_item_msg(result, base_vars_context, msg_host)
          if result_h = result.as_h?
            # ansible's converted item result carries no transport
            # stderr and no module invocation (the module never ran);
            # the exception placeholder is what real's aggregate fatal
            # shows per entry.
            result_h.delete("stderr")
            result_h.delete("_ansible_ssh_error")
            result_h.delete("invocation")
            result_h["msg"] = JSON::Any.new(unreachable_msg)
            result_h["exception"] = JSON::Any.new("(traceback unavailable)")
          end
          ResultDisplay.flush_task_deprecation_capture_for_display
          ErrorBlock.emit(ResultDisplay.loop_unreachable_error_node(
            unreachable_msg,
            ResultDisplay.error_origin_context(task),
            local_origin: delegate_target.nil? && PluginManager.local_connection?(host, base_vars_context || {} of String => JSON::Any),
          ))
          host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
          dump = JSON::Any.new({
            "ansible_loop_var" => JSON::Any.new(loop_var_name_for(task, host.name)),
            "changed"          => JSON::Any.new(changed),
            "msg"              => JSON::Any.new(unreachable_msg),
            "unreachable"      => JSON::Any.new(true),
          })
          append_loop_item_bindings(task, dump.as_h, payload, idx, host.name)
          # Real's per-item dump strips the exception the block above
          # already displayed (only the aggregate fatal's own results
          # array keeps it).
          display_dump = JSON::Any.new(dump.as_h.reject("exception"))
          if item_censored
            puts %(failed: [#{host_label}] (item=(censored due to no_log)) => {"censored": #{ResultDisplay::NO_LOG_CENSORED_MESSAGE.to_json}, "changed": false}).colorize(:red)
            state.results << censored_unreachable_entry
            return
          end
          puts "failed: [#{host_label}] (item=#{item_label}) => #{ResultDisplay.python_json_dump(display_dump)}".colorize(:red)
          result_hash = unreachable_loop_entry(dump)
          # The iteration's own DeferredWarningContext rides the aggregate
          # even though the item line above strips it: real's results array
          # keeps the blocks the delegate/label reads raised (issue #2438's
          # `fatal: ... UNREACHABLE!` payload, live-verified against
          # 2.21.6).
          unless held.empty?
            ResultDisplay.attach_result_deprecations(
              result_hash, ResultDisplay.result_deprecations_in_range(held, 0, held.size))
          end
          state.results << result_hash
          return
        end

        # A when:-evaluation failure's [ERROR] chain prints immediately
        # before THIS item's failed line, once per failing item (two
        # failing items each print their own block - the per-item lineage
        # origin in the msg makes the texts distinct, so the chain's
        # Display-level dedup only collapses identical repeats). The
        # looped paths defer the
        # emission here from their catch sites (a solo task emits at
        # its own catch, before its fatal line); the msg is already
        # decorated with the failing item's own origin, so the chain
        # re-uses it verbatim.
        #
        # The result's own marker decides, not the msg's wording: an
        # ACTION's conditional-shaped failure (assert:'s `that:` syntax
        # error) carries the same wording but was never a when:
        # evaluation, and real prints only the action's own chain for
        # it (issue #1645, standardtech_bot.substrate_deployer). That
        # second block went unnoticed while the task had no `when:` of
        # its own - both texts then pinned the same Origin and
        # Display's dedup dropped the repeat - and printed as a bogus
        # duplicate under any `when:`, the role's import_tasks: line
        # included.
        if failed && result["_ansible_when_error_emitted"]?.try(&.as_bool?) == true &&
           (fail_msg = result["msg"]?.try(&.as_s?))
          ResultDisplay.flush_task_deprecation_capture_for_display
          emit_when_error_chain(task, fail_msg, host, loop_item: item, loop_index: idx,
            cause_text: result["_ansible_conditional_cause"]?.try(&.as_s?))
        end
        # A batch-prepared (or solo) finalization failure carries its
        # [ERROR] chain block stashed on the result (see
        # stash_finalization_error_block) - print it in iteration order,
        # just before this item's failed line, where Ansible puts it.
        TaskExecutor.flush_deferred_finalization_error_block(result)
        ResultDisplay.display_result(host, result, resolve_task_diff_mode(task, base_vars_context), item_label: item_label, ignore_errors: resolve_failure_ignore_errors(task, result, base_vars_context), no_log: resolve_loop_item_no_log(task, item, idx, loop_items, base_vars_context, host), module_name: task.module_name, delegate_target: delegate_target, source_task: task, loop_item: payload, loop_var_name: loop_var_for(task, host.name), loop_index_var: index_var_for(task, host.name), loop_index: idx)
      end

      result_hash = result.as_h.dup
      # Each failed item keeps its own exception placeholder in results[].
      backfill_failure_exception(result_hash, suppress: result_hash.has_key?("_ansible_no_exception_backfill"))
      # Same private-key strip register_result does - a looped task's
      # per-item results land in the registered aggregate, and
      # Ansible never exposes these controller/transport keys there.
      strip_private_result_keys(result_hash)
      # Ansible's as_result_dict derives stdout_lines/stderr_lines for
      # every result carrying stdout/stderr, per ITEM as well as solo (a
      # looped pause item registers `..., user_input, stdout_lines,
      # stderr_lines`), and appends them after the plugin's own keys -
      # which is why this runs BEFORE the bindings are added, leaving
      # normalize!'s loop-item restack to move ansible_loop_var/item
      # ahead of the payload and the derived lines last (issue #2657).
      result_hash = with_command_lines_augmented(JSON::Any.new(result_hash)).as_h
      append_loop_item_bindings(task, result_hash, payload, idx, host.name)
      state.results << JSON::Any.new(result_hash)
    end

    # Shared aggregation for a completed loop's per-item results (used by
    # both the batched and one-at-a-time paths) so register:/notify:/
    # stats/halt bookkeeping stays byte-identical regardless of which
    # transport produced the results.
    private def finish_looped_task(task : Task, host : Host, loop_items : Array(JSON::Any), item_results : Array(JSON::Any?), fact_hosts : Array(Host)? = nil, base_vars_context : Hash(String, JSON::Any)? = nil, delegate_hosts : Array(Host)? = nil, skipped_items : Hash(Int32, SkippedLoopItem) = Hash(Int32, SkippedLoopItem).new, tagged_item_paths : Array(Array(Array(String)))? = nil, item_deprecations : Array(ResultDisplay::PendingDeprecation) = [] of ResultDisplay::PendingDeprecation, item_deprecation_ranges : Array(Tuple(Int32, Int32)?) = [] of Tuple(Int32, Int32)?, state : LoopFinishState = LoopFinishState.new, items_already_processed : Bool = false, label_base_context : Hash(String, JSON::Any)? = nil, payload_items : Array(JSON::Any) = [] of JSON::Any) : Nil
      label_base_context ||= task.loop_kw.label ? (base_vars_context || build_vars_context(task, host)) : nil
      # The blocks each iteration raised (see execute_looped_task's capture
      # window) display with THAT item's own result, after its module
      # warnings - real runs every iteration in its own
      # DeferredWarningContext, so the callback prints that item's warnings
      # and then its deprecations. A loop whose items read different facts
      # therefore interleaves one block per reading item with the item lines
      # (issue #2438); the block a later item merely repeats still collapses
      # into the earlier one through the run-wide dedupe.
      all_item_deprecations = item_deprecations
      unless items_already_processed
        loop_items.each_with_index do |item, idx|
          held = loop_item_held_deprecations(all_item_deprecations, item_deprecation_ranges, idx) || [] of ResultDisplay::PendingDeprecation
          process_looped_item(state, task, host, loop_items, item, idx, item_results[idx], skipped_items[idx]?, fact_hosts, base_vars_context, delegate_hosts, tagged_item_paths, held, label_base_context, payload_items[idx]?)
        end
      end
      results = state.results
      any_changed = state.any_changed?
      any_failed = state.any_failed?
      any_unreachable = state.any_unreachable?
      any_when_failed = state.any_when_failed?
      any_pre_keyword_failure = state.any_pre_keyword_failure?
      any_post_templating_failure = state.any_post_templating_failure?
      any_unresolved_ignore_errors = state.any_unresolved_ignore_errors?
      executed_count = state.executed_count

      # Guard for anything a display point never reached (an item with no
      # display at all): replaying claims each block's dedupe, so an entry
      # that did already print stays a no-op. Never touches an OUTER window
      # (a nested loop's) the way a flush would.
      all_item_deprecations.each { |pending| ResultDisplay.replay_deprecation(pending) }

      # Ansible's own aggregate rule (task_executor.py): the loop result
      # starts out skipped and any item that did NOT report itself skipped
      # clears the flag - an item result with no `skipped` key at all
      # counts as executed. Both shapes of when:-skip (all items vs some)
      # and a plugin-side per-item skip fall out of that single rule.
      all_items_skipped = results.all? { |entry| entry.as_h["skipped"]?.try(&.as_bool) == true }

      # ignore_errors: for a loop that failed at least one item. A
      # post-validation keyword failure (#2471) never became a real
      # boolean, so the templated form is not honoured at all - the same
      # rule a pre-post-validation failure follows. A pre-post-validation
      # failure (when:/loop-source raise) only contributes its literal
      # boolean form, while a post-templating one resolves normally;
      # ansible ORs the two across the loop's item results
      # (UnifiedTaskResult#ignore_errors is `any(...)` over loop_results).
      loop_ignore_errors = if any_unresolved_ignore_errors
                             task.ignore_errors_before_keyword_templating?
                           elsif any_pre_keyword_failure
                             task.ignore_errors_before_keyword_templating? ||
                               (any_post_templating_failure && resolve_task_ignore_errors(task, base_vars_context))
                           else
                             resolve_task_ignore_errors(task, base_vars_context)
                           end

      # Aggregate the whole loop into ONE recap entry, matching
      # Ansible: a looped task counts once, not once per item.
      #   - 0 items executed (all skipped, or an empty loop) -> skipped=1
      #   - >=1 item executed -> ok=1 (plus changed=1 if any item changed),
      #     or failed=1 if any item failed (honoring ignore_errors).
      # The per-item `skipping:`/`changed:`/`ok:` lines above are display
      # only; Ansible prints those but sums the task once in the recap.
      #
      # The registered loop aggregate (Ansible's own shape - `results`,
      # then `skipped`, then flags, then `msg` - see the construction
      # below) is built for EVERY looped task now, not only registered
      # ones: under the oneline stdout callback this aggregate IS the
      # task's whole per-host display - the real callback renders exactly
      # this shape (one `host | STATE => {results...}` line, or the
      # command-family `| rc=-1 | (stdout) ` shape for command/shell
      # loops, live-verified) instead of the per-item lines.
      aggregate = {} of String => JSON::Any
      if loop_items.empty?
        aggregate["changed"] = JSON::Any.new(false)
        aggregate["failed"] = JSON::Any.new(false)
        aggregate["skipped"] = JSON::Any.new(true)
        # 2.21's empty-loop aggregate carries BOTH reason keys with the
        # same text (live-verified: skip_reason AND skipped_reason both
        # "No items in the list"), where krikri emitted only
        # skipped_reason.
        aggregate["skip_reason"] = JSON::Any.new("No items in the list")
        aggregate["skipped_reason"] = JSON::Any.new("No items in the list")
        # The one value ansible-core tags with deprecate_value, so any
        # later templating operation that consumes it warns - see
        # ResultDisplay.emit_skipped_reason_deprecation.
        Krikri::ResultDisplay.mark_deprecated_skipped_reason("No items in the list")
        aggregate["results"] = JSON::Any.new(results)
      else
        aggregate["results"] = JSON::Any.new(results)
        # Real's build_loop_result extends the aggregate's `warnings` from
        # every item's own list, exactly as it extends `deprecations`
        # (ansible/_internal/_task.py's `_extend_warnings(item.warnings)`):
        # item order, and WITHOUT deduping. A loop whose items warn with
        # the same text therefore registers that text once per warning
        # item, while the callback's Display dedupe still prints it once
        # (live-verified vs 2.21.6, issue #2702: a two-item loop of a
        # module that warns on every run registers
        # [`same warning`, `same warning`] and prints one [WARNING] line);
        # an item that warned not at all carries no `warnings` key, so a
        # loop that never warned registers none either.
        aggregate_warnings = [] of JSON::Any
        results.each do |entry|
          entry["warnings"]?.try(&.as_a?).try &.each { |warning| aggregate_warnings << warning }
        end
        aggregate["warnings"] = JSON::Any.new(aggregate_warnings) unless aggregate_warnings.empty?
        # Real's build_loop_result extends the aggregate's `deprecations`
        # from every item's own list, in item order and WITHOUT deduping
        # (ansible/_internal/_task.py's `_extend_deprecations(item.
        # deprecations)`): two items that each read a top-level fact leave
        # two identical entries on the loop's registered result
        # (live-verified vs 2.21.6, issue #1668).
        aggregate_deprecations = [] of JSON::Any
        results.each do |entry|
          entry["deprecations"]?.try(&.as_a?).try &.each { |deprecation| aggregate_deprecations << deprecation }
        end
        aggregate["deprecations"] = JSON::Any.new(aggregate_deprecations) unless aggregate_deprecations.empty?
        # 2.21's UnifiedTaskResult exports `skipped` only when true
        # (`result or None`), so a successful loop's aggregate carries no
        # `skipped` key (live-verified TOPLOOP shape). `changed`/`failed`
        # stay bool-always.
        aggregate["skipped"] = JSON::Any.new(true) if all_items_skipped
        # UnifiedTaskResult#unreachable is any(loop_result.unreachable) and
        # exports only when true, so an unreachable item makes the whole
        # registered aggregate carry "unreachable": true even though the
        # item itself does not count as failed (live-verified vs 2.21.6,
        # issue #3936).
        aggregate["unreachable"] = JSON::Any.new(true) if any_unreachable
        aggregate["changed"] = JSON::Any.new(true) if any_changed
        if any_failed
          aggregate["failed"] = JSON::Any.new(true)
          aggregate["msg"] = JSON::Any.new("One or more items failed")
        end
        unless aggregate.has_key?("msg")
          aggregate["msg"] = JSON::Any.new(all_items_skipped ? "All items skipped" : "All items completed")
        end
        aggregate["changed"] = JSON::Any.new(any_changed) unless aggregate.has_key?("changed")
        aggregate["failed"] = JSON::Any.new(false) unless aggregate.has_key?("failed")
      end

      if executed_count == 0
        # Nothing executed - either the loop source was genuinely empty
        # (0 items total) or every item was itself individually skipped
        # (e.g. unarchive's creates:-already-exists check). Both get one
        # bare trailing `skipping: [host]` line: the empty case printed
        # nothing at all otherwise, and the all-items-skipped case needs
        # it IN ADDITION to its own per-item `skipping: => (item=...)`
        # lines above: Ansible emits the bare line in BOTH shapes, so
        # both share this same executed_count == 0 condition.
        connection_host = host.name
        # Real -v distinguishes the two shapes: an empty loop's trailing
        # line stays bare, while a loop whose every item was skipped
        # (by when: or by a check-mode/plugin-side skip) carries
        # {"changed": false, "msg": "All items skipped"}.
        all_skipped = !skipped_items.empty? ||
                      item_results.any? { |res| res.try { |entry| entry["skipped"]?.try(&.as_bool) == true } }
        # Real's trailing dump is module-keyed too (see skip_line_suffix_
        # all_skipped): a debug loop's trailing line carries only
        # {"msg": "All items skipped"}, every other module's adds
        # "changed": false. An empty loop source (0 items, so nothing was
        # ever skipped by condition) gets the distinct "No items in the
        # list" dump instead.
        trailing_no_log = skipped_no_log?(task, base_vars_context)
        trailing_suffix = if all_skipped
                            Krikri::ResultDisplay.skip_line_suffix_all_skipped(changed: !debug_module?(task), no_log: trailing_no_log)
                          elsif loop_items.empty?
                            Krikri::ResultDisplay.skip_line_suffix_empty_loop(no_log: trailing_no_log, has_changed: !debug_module?(task))
                          else
                            ""
                          end
        # Real's aggregate dispatch is the second one the same skipped-item
        # export kills - but only for a loop ITERATED and skipped by its
        # when: (see #skipped_result_callback_dropped?); a source that
        # resolved to zero items never goes through the keyword's
        # post-validation at all, so its bare line always prints.
        dropped = !skipped_items.empty? && skipped_result_callback_dropped?(task, item_level: false, vars_context: base_vars_context)
        puts Krikri::Oneline.skip_line(connection_host, trailing_suffix).colorize(:cyan) unless dropped
        @results[host.name]["skipped"] += 1
      else
        # Any item that failed at the SSH transport level makes the whole
        # looped task UNREACHABLE, not failed - same booking (and same
        # ignore_unreachable: handling) as finish_single_task's
        # non-looped path, and report_unreachable has already halted (or
        # ignored) the host, so the failed-based halt below is skipped.
        if any_unreachable
          if Krikri::Oneline.enabled?
            # The oneline callback's own aggregate line keeps the
            # single-task unreachable report.
            delegate_target = delegate_display_target(task, host, base_vars_context)
            delegate_host = delegate_hosts.try(&.find { |delegate| delegate.name != host.name })
            report_unreachable(task, host, @unreachable_ssh_errors[host.name]?, no_log: resolve_task_no_log(task, base_vars_context), delegate_target: delegate_target, delegate_host: delegate_host)
          else
            # Real closes a looped unreachable task with the loop
            # aggregate's own fatal: the label carries the RAW
            # delegate_to text - ansible builds the task-level host label
            # straight off the task keyword, so `{{ ctl }}`/`{{ item }}`
            # print literally even though the per-item lines above carry
            # the resolved per-item names - the loop's own aggregate msg
            # ("All items completed", even with skipped entries in the
            # mix), and the registered per-item entries inside, with
            # "exception": "(traceback unavailable)" per converted item
            # and no `skipped` key - a register keeps that key on a
            # when:-skipped item, this dump drops it (live-verified vs
            # 2.21.6: `loop: [1, 2]` with `when: item == 2` on a dead
            # endpoint, issue #1707's looped shape).
            fatal_label = (delegate = task.delegate_to) && !delegate.empty? ? "#{host.name} -> #{delegate}" : host.name
            fatal_results = results.map do |entry|
              hash = entry.as_h?
              next entry unless hash && hash.has_key?("skipped")
              JSON::Any.new(hash.reject { |key, _| key == "skipped" })
            end
            fatal_json = JSON::Any.new({
              "changed"     => JSON::Any.new(false),
              "msg"         => JSON::Any.new("All items completed"),
              "results"     => JSON::Any.new(fatal_results),
              "unreachable" => JSON::Any.new(true),
            })
            if resolve_task_no_log(task, base_vars_context)
              censored = fatal_results.map { |entry| entry["censored"]? ? entry : censored_unreachable_entry }
              puts %(fatal: [#{fatal_label}]: UNREACHABLE! => {"censored": #{ResultDisplay::NO_LOG_CENSORED_MESSAGE.to_json}, "changed": false, "results": #{ResultDisplay.python_json_dump(JSON::Any.new(censored))}}).colorize(:red)
            else
              puts "fatal: [#{fatal_label}]: UNREACHABLE! => #{ResultDisplay.python_json_dump(fatal_json)}".colorize(:red)
            end
            if task.ignore_unreachable?
              # Same accounting report_unreachable's ignored branch does:
              # the run carries on (rc 0), the task counts ok AND ignored.
              @results[host.name]["ok"] += 1
              @results[host.name]["ignored"] += 1
              puts "...ignoring".colorize(:cyan)
            else
              @results[host.name]["unreachable"] += 1
              @halted_hosts << host.name
            end
          end
          @unreachable_hosts << host.name unless task.ignore_unreachable?
        else
          aggregate_result = JSON.parse({
            "changed" => JSON::Any.new(any_changed),
            "failed"  => JSON::Any.new(any_failed),
          }.to_json)
          ResultDisplay.update_stats(@results[host.name], aggregate_result, loop_ignore_errors)
          # A when:-failed item's aggregate: real closes the item list
          # with the task-level fatal (see any_when_failed) BEFORE the
          # ...ignoring line. Both are default-callback output - the
          # oneline callback's aggregate line below already carries the
          # failure.
          # The same _clean_results strips `results` off a debug: loop's
          # aggregate, so the callback no longer treats it as a loop result
          # and prints its fatal line, whatever failed the item.
          # A censored (no_log:) aggregate has no msg to clean down to, so it
          # keeps `results` and prints no fatal line.
          debug_aggregate = any_failed && debug_module?(task) && !resolve_task_no_log(task, base_vars_context)
          if (any_when_failed || debug_aggregate) && !Krikri::Oneline.enabled?
            # The task-level fatal closing a loop with a when:-failed
            # item carries the delegated label too (CallbackBase.
            # host_label reads the task keyword).
            delegate_target = delegate_display_target(task, host, base_vars_context)
            fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
            puts "fatal: [#{fatal_host_label}]: FAILED! => {\"msg\": \"One or more items failed\"}".colorize(:red)
          end
          # A looped task with ignore_errors: that had at least one item
          # fail prints a single bare `...ignoring` after the per-item
          # lines (Ansible prints it once for the whole task, not per item).
          # The per-item display no longer emits it (the loop-failure branch
          # in result_display returns before that suffix).
          unless Krikri::Oneline.enabled?
            puts "...ignoring".colorize(:red) if any_failed && loop_ignore_errors
          else
            # The single per-host aggregate line (the real oneline
            # callback's only rendering of a looped task).
            ResultDisplay.display_result(host, censor_loop_items(task, host, loop_items, base_vars_context, aggregate), resolve_task_diff_mode(task, base_vars_context), no_log: resolve_task_no_log(task, base_vars_context), module_name: task.module_name, source_task: task)
          end
        end
      end

      # Same run-time-dedup credit finish_single_task applies: at least
      # one item completed non-skipped, so the identity "ran" for this
      # host (issue #320). The all-items-skipped shape above never gets
      # here - real's role._had_task_run likewise never turns on when a
      # loop skipped every item.
      mark_role_dep_ran(task, host) if executed_count > 0
      # ansible only reads a task's notify: in its strategy's branch for
      # a result that is none of failed/unreachable/skipped, so a loop
      # with one failed item never notifies - even when ignore_errors:
      # makes the play carry on, and even when other items changed
      # (live-verified vs 2.21.6: a fail+change loop prints no handler).
      if any_changed && !any_failed && !any_unreachable && (notify_list = task.notify)
        if notify_list.any?(&.includes?("{{"))
          notify_looped_items(task, host, loop_items, item_results, skipped_items, notify_list, base_vars_context)
        else
          notify_handlers(task, host, notify_list)
        end
      end

      if register_name = task.register
        unless register_name.empty?
          # ansible-core 2.21's UnifiedTaskResult export: the aggregate
          # leads with changed/failed/msg and the results land last, while
          # each per-item entry moves its loop-wrapper keys ahead of the
          # module payload (ResultShape's comment carries the live-verified
          # shape table). The aggregate here bypasses register_result, so
          # the same normalization runs at this write.
          ResultShape.normalize_registered!(aggregate, loop_results: true)
          store_registered_var(host, register_name, JSON::Any.new(aggregate))
          # Each per-item result echoes the loop item back under the loop
          # variable's name, and ansible's deprecate tag rides that object -
          # so a later read of the aggregate trips the block again (see
          # VarSubstitutor#record_loop_result_tagged_paths).
          VarSubstitutor.record_loop_result_tagged_paths(host.name, register_name,
            loop_var_name_for(task, host.name), tagged_item_paths || [] of Array(Array(String)))
          @hv_generation += 1
        end
      end

      # The aggregate is what rescue: reads as ansible_failed_result. It is
      # not one failed module's result, so it takes no exception placeholder.
      # A copy, since register: already holds this very hash.
      failed_aggregate = aggregate.dup
      failed_aggregate["_ansible_no_exception_backfill"] = JSON::Any.new(true)
      halt_if_failed(task, host, any_failed && !any_unreachable, JSON::Any.new(failed_aggregate), ignore_errors: loop_ignore_errors)
    end

    # The msg real gives an SSH-level unreachable loop item: the task-level
    # error brief + the ssh transport's own error detail, stripped of the
    # "Failed to upload ...: " framing this engine's dispatch puts in front
    # of it - ansible's exception there is raised by the ssh connection
    # plugin, so the detail is just its `ssh: ...` line (the same detail
    # the non-looped report_unreachable path extracts).
    private def unreachable_loop_item_msg(result : JSON::Any, vars_context : Hash(String, JSON::Any)?, host : Host) : String
      raw = PluginManager.unreachable_ssh_error(result) || result["msg"]?.try(&.as_s?) || ""
      detail = PluginStagingRefusalError.refusal_text?(raw) || SSHManager::RemoteStagingFailureError.staging_failure_text?(raw) ? raw.strip : ssh_transport_detail(raw)
      inner = PluginStagingRefusalError.refusal_text?(detail) || SSHManager::RemoteStagingFailureError.staging_failure_text?(detail) ? detail : SSHUnreachableMsg.unreachable_msg(detail, vars_context, host)
      "Task failed: #{inner}"
    end

    # A LOOPED task's templated notify: resolves PER ITEM. ansible-core
    # post_validates the task once per loop iteration with the loop var
    # bound (task_executor._run_loop), and every result_item carries its
    # own rendered `_ansible_notify` (the "may be item-specific, ie.
    # `notify: service {{item}}`" comment there), so `notify: "Restart
    # {{ item }}"` notifies one rendered handler name per executed item.
    # Rendering it once against the task-level context - which has no
    # `item` - rendered "Restart undefined" and aborted the whole run
    # with HandlerNotFoundError where real notified the per-item names
    # fine:
    # - only EXECUTED items contribute: a when:-false item's early return
    #   carries no `_ansible_notify` (skipped_items covers both loop
    #   paths' when:-false bookkeeping);
    # - the gate is the loop AGGREGATE's changed flag (the strategy tests
    #   task_result.is_changed() once for the whole loop), so an unchanged
    #   sibling item's rendered name still notifies when another item
    #   changed - real does this too;
    # - a rendered name matching no handler aborts with the same
    #   HandlerNotFoundError any unmatched notification raises, carrying
    #   the RENDERED name ("Restart b", not the raw template).
    # Literal (untemplated) notify lists never enter here - the notify
    # site dispatches them straight to #notify_handlers.
    private def notify_looped_items(task : Task, host : Host, loop_items : Array(JSON::Any), item_results : Array(JSON::Any?), skipped_items : Hash(Int32, SkippedLoopItem), notify_list : Array(String), base_vars_context : Hash(String, JSON::Any)?) : Nil
      # Each item's execution left ITS OWN rendered names in the
      # post-validation cache; this dispatch re-renders every item against
      # its bound context, so drop the last item's entry rather than let
      # the first item notify with names rendered for another item.
      @rendered_notify_names.delete({task, host})
      context_base = base_vars_context || build_vars_context(task, host)
      loop_items.each_with_index do |item, idx|
        next if skipped_items.has_key?(idx)
        next unless item_results[idx]
        vars_context = context_base.dup
        # Same binding + per-item task.vars re-render as both execution
        # paths (a task var referencing `item` rendered once before
        # `item` existed gives notify: a stale value). The loop's own
        # set_fact writes are already published facts here (the loop
        # finished), so set_fact_outranks_task_var? inside the helper
        # covers them; a vars: failure stays swallowed exactly as
        # before - the items already ran, and real renders notify:
        # best-effort at this point rather than failing the run.
        begin
          bind_loop_item_vars(task, host, vars_context, item, idx, loop_items, nil)
        rescue VariableSubstitutor::FilterEngine::UnknownFilterError | WhenEvaluationError
          nil
        end
        notify_handlers(task, host, notify_list, vars_context)
      end
    end

    # The registered `results` entry for one iterated item whose `when:`
    # evaluated false. Ansible's per-item conditional skip is the SAME
    # dict its non-looped task skip uses
    # (`dict(changed=False, skipped=True, skip_reason='Conditional
    # result was False') | result_context`, the conditional's own
    # false_condition landing last) with this item's loop bindings appended
    # - for the all-skipped and mixed loops alike, so the key order here is
    # fixed by real, not chosen.
    #
    # *deprecations* are the blocks the item's own clause read raised; on
    # 2.21 they are declared fields, so real exports them right after
    # `skipped`, ahead of the skip context (see ResultShape's LEAD_KEYS).
    private def loop_item_skip_result(task : Task, item : JSON::Any, idx : Int32, condition : String?,
                                      deprecations : Array(JSON::Any) = [] of JSON::Any,
                                      host_name : String? = nil) : Hash(String, JSON::Any)
      # The bare literal `false` stays a bool, exactly as in the non-looped
      # shape (register_skip_result): a false_condition is the EXPRESSION
      # real echoes, and `false` was a bool before it was ever a string.
      false_condition = (condition == "false" || condition == "False") ? JSON::Any.new(false) : JSON::Any.new(condition || "")
      entry = {
        "changed" => JSON::Any.new(false),
        "skipped" => JSON::Any.new(true),
      } of String => JSON::Any
      # Real's exported result carries the window's collected blocks among
      # the declared fields, ahead of the skip context (2.21.6: changed,
      # failed, skipped, deprecations, skip_reason, false_condition).
      entry["deprecations"] = JSON::Any.new(deprecations) unless deprecations.empty?
      entry["skip_reason"] = JSON::Any.new("Conditional result was False")
      entry["false_condition"] = false_condition
      append_loop_item_bindings(task, entry, item, idx, host_name)
      entry
    end

    # The result-payload form of one loop item (issue #3786): real's result
    # export carries the BOUND lookup object in the payload's `item` field,
    # which for with_dict/dict2items holds the raw mapping key (the export
    # serializes it without templating), while every other field - and the
    # bound item the label and module args read - carries the rendered
    # form. Returns *rendered* unchanged unless one of its top-level fields
    # holds a mapping-key-marked raw string (see LoopItemKeys), in which
    # case that one field keeps the raw text in the payload copy.
    private def loop_item_payload_form(raw_item : JSON::Any, rendered_item : JSON::Any) : JSON::Any
      raw_hash = raw_item.as_h?
      rendered_hash = rendered_item.as_h?
      return rendered_item unless raw_hash && rendered_hash
      converted : Hash(String, JSON::Any)? = nil
      raw_hash.each do |field, raw_value|
        next unless (key_text = raw_value.as_s?) && Krikri::LoopItemKeys.item_key_marked?(field, key_text)
        next unless rendered_hash.has_key?(field)
        converted ||= rendered_hash.dup
        converted[field] = raw_value
      end
      converted ? JSON::Any.new(converted) : rendered_item
    end

    # The loop bindings real appends to EVERY registered per-item result -
    # the item under its loop variable, then `ansible_loop_var`, then the
    # index pair - in that order (an executed `debug` item reads
    # msg/failed/changed/item/ansible_loop_var, with index_var's
    # `i`/`ansible_index_var` after them when loop_control sets one).
    #
    # loop_control.loop_var REPLACES "item" - ansible-core's
    # registered per-item result carries the CUSTOM key only (plus
    # ansible_loop_var), never "item" (out.results[0].keys() with
    # loop_var: p is ['msg', 'failed', 'changed', 'p', 'ansible_loop_var']).
    # Found benchmarking githubixx.containerd's own "Set
    # modprobe_location" (`loop_control: { loop_var: path }` +
    # `modprobe_locations.results | ... | map(attribute='path')`).
    private def append_loop_item_bindings(task : Task, entry : Hash(String, JSON::Any), item : JSON::Any, idx : Int32, host_name : String? = nil) : Nil
      # Real's result export drops a binding whose value is None, so a null
      # item contributes no loop-var key at all - only ansible_loop_var
      # survives (see ResultDisplay.merge_loop_item_bindings).
      loop_var = loop_var_for(task, host_name)
      index_var = index_var_for(task, host_name)
      unless item.raw.nil?
        if loop_var
          entry[loop_var] = item
        else
          entry["item"] = item
        end
      end
      entry["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
      if index_var
        entry[index_var] = JSON::Any.new(idx.to_i64)
        entry["ansible_index_var"] = JSON::Any.new(index_var)
      end
    end

    # The loop `results` entry ansible records for an item whose host went
    # unreachable: its strategy converts the raised
    # AnsibleConnectionFailure into exactly {changed, msg, unreachable}
    # plus the loop bindings and an exception placeholder, so none of this
    # engine's raw dispatch keys (`failed`, `stdout`, `stderr`,
    # `_connection_failure`) may ride along - the aggregate's `results`
    # array is dumped verbatim (issue #1663's loop shape, live-verified
    # vs 2.21.6). *dump* is the per-item result already carrying its loop
    # bindings.
    private def censored_unreachable_entry : JSON::Any
      JSON::Any.new({
        "censored"  => JSON::Any.new(ResultDisplay::NO_LOG_CENSORED_MESSAGE),
        "changed"   => JSON::Any.new(false),
        "exception" => JSON::Any.new("(traceback unavailable)"),
      })
    end

    private def unreachable_loop_entry(dump : JSON::Any) : JSON::Any
      entry = dump.as_h.dup
      entry["exception"] = JSON::Any.new("(traceback unavailable)")
      JSON::Any.new(entry)
    end

    # Render a loop item for display purposes (Ansible shows `(item=...)`).
    # loop_control.extended - Ansible's `ansible_loop` dict for the
    # current iteration. Keys and semantics over a 3-item loop: index is
    # 1-based, revindex counts down
    # from length, and nextitem/previtem are ABSENT (not null) at the
    # ends, so `| default(...)` is what a playbook uses there.
    private def ansible_loop_vars(items : Array(JSON::Any), idx : Int32) : JSON::Any
      entry = Hash(String, JSON::Any).new
      entry["index"] = JSON::Any.new((idx + 1).to_i64)
      entry["index0"] = JSON::Any.new(idx.to_i64)
      entry["revindex"] = JSON::Any.new((items.size - idx).to_i64)
      entry["revindex0"] = JSON::Any.new((items.size - idx - 1).to_i64)
      entry["first"] = JSON::Any.new(idx == 0)
      entry["last"] = JSON::Any.new(idx == items.size - 1)
      entry["length"] = JSON::Any.new(items.size.to_i64)
      entry["allitems"] = JSON::Any.new(items)
      entry["nextitem"] = items[idx + 1] if idx + 1 < items.size
      entry["previtem"] = items[idx - 1] if idx > 0
      JSON::Any.new(entry)
    end

    # loop_control.label - what the per-item line shows instead of the
    # raw item. Rendered against that item's own context, so it can name
    # a field of the item.

    # What a task's attempt loop should be, or nil when it runs once:
    # `until:` gives the clause to evaluate; `retries:` on its own gives
    # the attempts with no clause (ansible's implicit `not failed`, see
    # run_until_retries); and a play whose third-party strategy plugin
    # this engine had to ignore supplies the attempts for a task that
    # wrote neither (issue #1542). Fields: {until condition, retries,
    # delay}.
    #
    # Spelled as explicit returns, NOT as one if/elsif expression whose
    # value the method returns: Crystal 1.22.3 miscompiles that shape under
    # `--release` when the return is a nilable tuple with a nilable member
    # (here `{String?, Int32, Float64}?`; a non-nilable outer tuple, a
    # non-nilable member or a plain nilable scalar all compiled correctly).
    # With every condition false it still returned the third branch's tuple,
    # so EVERY task took the attempt-loop path in execute_task: a
    # `when:`-skipped task then lost the deprecation window
    # begin_task_deprecation_capture opens on the solo path (registering no
    # deprecations) and batching never ran at all. Only release builds
    # showed it - the corpus case 1745-deferred-when-keeps-deprecations
    # (issue #1839) went red under `./build.sh --release` and stayed green
    # on debug, same commit. Reproducer reported upstream as
    # crystal-lang/crystal#18046; keep the explicit returns until that is
    # fixed and a release-built corpus replay is green without them.
    private def retry_plan(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : {String?, Int32, Float64}?
      if until_condition = task.until_condition
        return {until_condition, task.retries, task.delay}
      end
      explicit = task.retries_explicit?
      if explicit && (raw = task.retries_template)
        explicit = false if render_retry_keyword(task, "retries", raw, host, vars_context) == Krikri::OMIT_SENTINEL
      end
      if explicit
        return {nil, task.retries, task.delay}
      end
      fallback = @strategy_retry_fallback
      if fallback > 0
        return {nil, fallback, @strategy_retry_delay}
      end
      nil
    end

    # Shared `until:` retry core - drives task.retries/task.delay attempts
    # of execute_task_once (or the caller's attempt_body) until the rendered
    # condition passes. Used both by execute_task_with_retries (single task,
    # displays its final result) and, per item, by execute_looped_task's
    # non-batched path (Ansible retries each loop item independently).
    # A nil condition is a `retries:`-only loop (retry_plan's own comment):
    # there is nothing to render, and a failed attempt is the retry signal.
    # The attempt_body Proc overrides the per-attempt body: execute_handler_
    # plugin_once passes its own single-attempt body so a handler's
    # until:/retries:/delay: retries too - real prints the same
    # FAILED - RETRYING callback lines and attempts key for handlers
    # (issue #620, live-verified vs real ansible-playbook).
    # ansible-core 2.21 labels an until:/retries: condition failure with the
    # clause that raised it, exactly like `when:` ("Task failed: An 'until'
    # expression failed: <detail>", live-captured vs 2.21.6).
    UNTIL_EXPRESSION_FAILED_PREFIX = ConditionalEvaluator.conditional_clause_label("until") + ": "

    # The clause-labelled detail for an until: condition that raised, worded
    # through the shared conditional-failure table every clause boundary
    # uses (when:, changed_when:/failed_when:, assert: that:, groups:).
    private def until_expression_failure(ex : Exception, task : Task? = nil, host : Host? = nil,
                                         until_condition : String? = nil,
                                         render_phase : Bool = false) : String
      clause = until_condition || ""
      message = ex.message.to_s
      template_origin = !!(task && host && until_condition &&
                           PlusMinusOperandError.operand_type_message?(message) &&
                           value_failure_var_origin(task, message, reachable_from: until_condition, host: host))
      detail = ConditionalEvaluator.conditional_failure_detail(ex, clause,
        render_phase: render_phase, template_origin: template_origin)
      if ex.is_a?(ConditionalEvaluator::ConditionalBooleanError) && task && until_condition
        # The non-boolean class carries the clause's own value position
        # ("at '<file>:line:col'"), the same data-lineage labeling when:
        # applies (live-verified vs 2.21.6).
        detail = decorate_conditional_value_origin(task, detail, host,
          operand: until_condition, clause_key: "until", clause_raw: until_condition)
      end
      "Task failed: #{UNTIL_EXPRESSION_FAILED_PREFIX}#{detail}"
    end

    private def run_until_retries(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      until_condition : String?,
      exec_host : Host = host,
      defer_loop_stats : Bool = false,
      item_label : String? = nil,
      attempt_body : Proc(JSON::Any?)? = nil,
      retry_attempts : Int32? = nil,
      retry_delay : Float64? = nil,
    ) : JSON::Any?
      register_name = task.register
      # Total runs = 1 + max(0, retries) when retries was given (retries: 0
      # is a single run: no until evaluation, no attempts key); an until
      # task with retries unset runs 1 + 3 (parser's implicit default).
      # retries:/delay: templates render here, strict like become:/no_log: -
      # an undefined or int()-refused value fails the task before the module
      # runs; any other template failure keeps the lenient default.
      retries_value = retry_attempts || task.retries
      delay_value = retry_delay || task.delay
      if raw = task.retries_template
        begin
          retries_value = templated_retry_int(raw, retries_value, "retries", host, vars_context, task)
        rescue ex : UndefinedVariableError
          return retry_keyword_failure_result(task, host, vars_context, ex)
        end
      end
      if raw = task.delay_template
        begin
          delay_value = templated_retry_float(raw, delay_value, host, vars_context, task)
        rescue ex : UndefinedVariableError
          return retry_keyword_failure_result(task, host, vars_context, ex)
        end
      end
      # A check-mode ACTION-level skip is Ansible's AnsibleActionSkip
      # (ActionBase#run's _supports_check_mode=False gate raises it
      # before the action body - uri under --check), and the raise
      # leaves the whole for-attempt loop before it can retry: one run,
      # no FAILED - RETRYING lines and no attempts key, whatever the
      # until: says (live-verified vs 2.21.6: uri + `until: 1 == 2` +
      # retries: 2 under --check just prints "skipping:" once). A
      # module's own returned skipped: result (command's check-mode
      # "would have run" skip, wait_for_connection's action-body skip)
      # is NOT this class - real retries and stamps that one like any
      # other result.
      if resolve_task_check_mode(task, vars_context) && ACTION_SKIPS_CHECK_MODE_MODULES.includes?(task.module_name)
        result = attempt_body ? attempt_body.call : execute_task_once(task, host, vars_context, item_label: item_label, exec_host: exec_host, defer_loop_stats: defer_loop_stats)
        if result && register_name && !register_name.empty?
          register_result(host, register_name, result)
          vars_context[register_name] = @registered_vars[host.name][register_name]
        end
        return result
      end
      total_runs = 1 + (retries_value < 0 ? 0 : retries_value)
      # Real clamps a negative delay to 1.
      delay = delay_value < 0 ? 1.0 : delay_value
      result = nil
      attempt = 0
      condition_met = false
      exception_escape = false
      # A LOOPED task's retry lines wait for the item's own display point
      # (see finish_looped_task): ansible's callback prints them while the
      # item runs, and the loop displays each item's result as soon as its
      # last attempt returns, so the lines precede THAT item's status line
      # - not every item's attempt lines ahead of every item's result.
      retry_lines = [] of String
      # Ansible's v2_runner_retry stamps the line with
      # CallbackBase.host_label, which reads the task's delegate_to:
      # keyword - a delegated retry line reads
      # "FAILED - RETRYING: [host -> delegate]:" (live-verified vs 2.21.6,
      # issue #1450).
      delegate_target = delegate_display_target(task, host, vars_context)
      retry_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
      # Real's DeferredWarningContext wraps the WHOLE attempt loop
      # (task_executor.py's _execute around _execute_internal, with
      # utr.finalize_warnings replacing the final result's lists
      # afterwards), so every attempt's warnings and deprecations reach the
      # user with the task's last result, not just that attempt's own: a
      # retried apt update prints the retry warnings of each failed attempt,
      # while krikri showed the last attempt's only (issue #2071:
      # dj-wasabi.telegraf). The context dedups identical entries, keeping
      # each one's first occurrence.
      attempt_warnings = [] of JSON::Any
      attempt_deprecations = [] of JSON::Any
      attempt_discovery_notes = [] of String
      seen_attempt_warnings = Set(String).new
      seen_attempt_deprecations = Set(String).new

      while attempt < total_runs
        attempt += 1
        result = attempt_body ? attempt_body.call : execute_task_once(task, host, vars_context, item_label: item_label, exec_host: exec_host, defer_loop_stats: defer_loop_stats)
        break unless result
        merge_attempt_messages(result, attempt_warnings, attempt_deprecations, attempt_discovery_notes,
          seen_attempt_warnings, seen_attempt_deprecations)

        # Ansible applies a run's own ansible_facts as each attempt
        # RETURNS (the action plugin writes them inside handler.run, so
        # the next until: evaluation already sees the fact the attempt
        # just set - live-verified vs 2.21.6: set_fact with `until: _p
        # is defined` succeeds on attempt 1), and the write targets the
        # delegate_facts: delegate exactly like the plain path's
        # fact_host rule. This retry core was the only place facts were
        # never merged at all - a single until:/retries: task lost its
        # set_fact entirely (issue #1110: the next task's
        # hostvars['localhost'] read found nothing).
        fact_target = (task.delegate_facts? && task.delegate_to) ? exec_host : host
        merge_ansible_facts(fact_target, result, task.module_name.ends_with?("set_fact"), task)
        # A fact applied to the task's own host is visible under its bare
        # name for the rest of the task (the next attempt's until:
        # check), the same running-context carry execute_looped_task does
        # between items; a delegate_facts: fact stays off the origin's
        # bare names exactly as in real. Real also merges the attempt's
        # facts into the task vars' own `ansible_facts` namespace
        # (task_executor.py's update_task_vars over the CACHEABLE_FACT
        # layer), which is where the retry's interpreter resolution finds
        # the interpreter the first attempt discovered and where a later
        # attempt's `ansible_facts.<name>` reads it.
        if fact_target == host && (facts = result["ansible_facts"]?) && (facts_hash = facts.as_h?)
          facts_hash.each { |key, value| vars_context[key] = value }
          ns_facts = (vars_context["ansible_facts"]?.try(&.as_h?) || Hash(String, JSON::Any).new).dup
          facts_hash.each { |key, value| ns_facts[key] = value }
          vars_context["ansible_facts"] = JSON::Any.new(ns_facts)
        end

        # An action-level failure (the result's _ansible_action_level marker,
        # e.g. unarchive's missing-dest check) is an EXCEPTION in Ansible's
        # executor: it propagates out of handler.run() and escapes the whole
        # attempt loop - task_executor.py converts it to a result only in the
        # exception handler OUTSIDE the for-attempt loop - so it is never
        # retried, never evaluated against until:, and never gets the loop's
        # attempts key. The first result is the final one, exactly as the
        # plugin produced it (issue #131).
        # An arg-finalization failure is the other escape shape: ansible
        # raises it before the module runs, outside the attempt loop as
        # well, so the until:/retries: task is never retried either (issue
        # #587 ground truth: no FAILED - RETRYING lines, no attempts key).
        # script: is the exception to the action-level escape: its
        # non-zero-exit failure
        # is a RETURNED dict, not a raise - real's attempt loop calls
        # handler.run() directly, and the action-context error raise for a
        # returned dict happens in _execute(), OUTSIDE this loop - so it
        # retries normally ("FAILED - RETRYING" still prints and the
        # final result keeps the attempts key, while the [ERROR] block
        # still reads "Action failed:").
        # yum/dnf get the same exemption: real's dnf action plugin RETURNS
        # its backend-resolution failure (`result.update({'failed': True,
        # ...})` in dnf.py) instead of raising, so the attempt loop treats
        # it as an ordinary failed result and retries it.
        if result_hash = result.as_h?
          action_plugin_name = task.action_name || task.module_name
          # script's action-level results split two ways (both marked by
          # the plugin/shape_script_result): the non-zero-exit failure is
          # a RETURNED dict (carries rc) and retries like any module
          # failure, while a controller-side raise (e.g. the relative
          # chdir AnsibleActionFail) has no rc and escapes the attempt
          # loop like any other action exception.
          action_level = result_hash["_ansible_action_level"]?.try(&.as_bool?) == true &&
                         !DICT_FAILURE_ACTION_PLUGINS.includes?(action_plugin_name) &&
                         !(SCRIPT_MODULES.includes?(action_plugin_name) && result_hash.has_key?("rc"))
          finalization = result_hash["_ansible_finalization_failure"]?.try(&.as_bool?) == true
          # A when:-EVALUATION error (broken strict conditional, unknown
          # filter/test in a clause) is the third escape shape: real
          # evaluates when: BEFORE the attempt loop even starts
          # (task_executor.py's _execute_internal raises out of the
          # conditional check at lines 397-419, the for-attempt loop
          # begins at 530), so a when: failure on an until:/retries: task
          # aborts on the first pass - no FAILED - RETRYING lines and no
          # attempts key (issue #547, lean_delivery.gitlab_runner's
          # "Register gitlab-runner" printed three retry lines real never
          # does). execute_task_once converts the raise to a failed
          # result, so the loop sees it as an ordinary failed attempt
          # unless it is caught here.
          when_error = result_hash["_ansible_when_error_emitted"]?.try(&.as_bool?) == true
          # A become/connection failure is the fourth escape shape, and the
          # same rule as the three above: real's attempt loop only ever
          # sees RETURNED results, while a become failure is RAISED out of
          # handler.run() by the connection plugin (task_executor.py's own
          # note on the loop reads "exceptions raised anywhere here bypass
          # failed_when, `until` retries, intra-loop
          # register/register-projections"), so such a task runs ONCE - no
          # FAILED - RETRYING lines, no attempts key, recap failed=1
          # (issue #986: cloudweeb.apache_exporter's `get_url`
          # delegate_to: localhost, inheriting the play's become: true on a
          # controller whose sudo needs a password, printed five retry
          # lines real never does; live-verified vs 2.21.6). The
          # `_connection_failure` marker is NOT the test - a module whose
          # output fails to parse carries it too, yet real returns that one
          # as an ordinary result dict and DOES retry it (live-verified vs
          # 2.21.6 with a module printing non-JSON), hence the dedicated
          # raise marker.
          raise_escape = result_hash["_ansible_raise_escape"]?.try(&.as_bool?) == true
          # An SSH transport failure is the fifth escape shape, for the
          # same reason: real's attempt loop only ever sees RETURNED
          # results, while the connection plugin RAISES
          # AnsibleConnectionFailure - so no further attempt runs, no
          # FAILED - RETRYING line prints, and the result carries no
          # attempts key. Without this a host that died under an
          # until:/retries: task printed retry lines ansible never does
          # (issue #1663: three attempts against the dead transport, then
          # the UNREACHABLE report).
          unreachable = result_hash["unreachable"]?.try(&.as_bool?) == true
          if Krikri.result_failed_flag(result) && (action_level || finalization || when_error || raise_escape || unreachable)
            if register_name && !register_name.empty?
              register_result(host, register_name, result)
              vars_context[register_name] = @registered_vars[host.name][register_name]
            end
            exception_escape = true
            break
          end
        end

        if register_name && !register_name.empty?
          register_result(host, register_name, result)
          vars_context[register_name] = @registered_vars[host.name][register_name]
        end

        if total_runs > 1
          if condition = until_condition
            substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
            until_render_phase = false
            begin
              if ConditionalEvaluator.empty_conditional?(condition)
                raise ConditionalEvaluator::TemplateDelimiterError.new(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE)
              end
              if ConditionalEvaluator.untrusted_conditional?("until", condition, vars_context)
                raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
              end
              pending_delimiters_deprecation = conditional_delimiters_deprecation_text(task, condition, "until", vars_context)
              # The clause's value position rides the fiber as its templated
              # param site, so a top-level fact alias read while the clause
              # resolves deprecates with the until: value's own Origin
              # (live-verified vs 2.21.6) - the position the delimiters
              # deprecation reports too, after the render, as in real
              # (issue #1800).
              condition_met = with_conditional_param_site(task, "until", condition) do
                # One attempt shares its lookup results across the template
                # render, the strict probe and the evaluation (issue #3585).
                LookupReplay.scope do |_|
                  until_render_phase = true
                  substituted_condition = if ConditionalEvaluator.render_embedded_constants?(condition)
                                            substitutor.substitute(condition)
                                          else
                                            condition
                                          end
                  until_render_phase = false
                  emit_conditional_delimiters_deprecation(pending_delimiters_deprecation)
                  ConditionalEvaluator.raise_templated_undefined_condition(condition, substituted_condition, vars_context)
                  # strict/raise_undefined: real evaluates an until: like a when: -
                  # an undefined name raises, and the final result must be a real
                  # boolean (live-verified vs 2.21.6: `until: r.stdout` on
                  # "hi" fails "An 'until' expression failed: Conditional result
                  # (True) was derived from value of type 'str' ...").
                  ConditionalEvaluator.evaluate(substituted_condition, vars_context, strict: true, raise_undefined: true)
                end
              end
              break if condition_met
            rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | UndefinedVariableError | ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::OrderingTypeError | ConditionalEvaluator::UntrustedExpressionError | ConditionalEvaluator::TemplateDelimiterError | RenderExpressionError | Krikri::ExpressionFailure
              # An ansible-compiled until: condition fails the WHOLE task the
              # first time it raises: one fatal "Task failed: An 'until'
              # expression failed: <detail>" after the first attempt's run,
              # recap failed=1, host halts (unless ignore_errors:) - the same
              # clause-labelled shape the when: evaluator uses, live-captured
              # vs 2.21.6 for an unknown filter, an unknown test, an undefined
              # name and a raising filter. The raise is caught HERE so it
              # fails this task rather than escaping the run. The chain's
              # caused-by Origin is
              # pinned at the until: value token, the position real reports
              # for it (issue #318).
              until_error = until_expression_failure(ex, task, host, condition, until_render_phase)
              cause_text = plugin_failure_cause(ex)
              emit_when_error_chain(task, until_error, host, clause_key: "until", clause_raw: condition, cause_text: cause_text)
              failed_result = when_error_result(WhenEvaluationError.new(until_error, cause_text), task, host, clause_key: "until", clause_raw: condition)
              if register_name && !register_name.empty?
                register_result(host, register_name, failed_result)
                vars_context[register_name] = @registered_vars[host.name][register_name]
              end
              return attach_looped_retry_lines(failed_result, retry_lines) if defer_loop_stats
              return failed_result
            end
          elsif !Krikri.result_failed_flag(result)
            # A `retries:`-only attempt loop has no clause to evaluate:
            # ansible's condition is literally `self._task.until or [not
            # utr.failed]` (task_executor.py), so a successful attempt
            # ends the loop here while a failed one falls through to the
            # retry line below. The same shape backs the ignored-strategy
            # retry fallback (issue #1542).
            condition_met = true
            break
          end
        end

        break if attempt >= total_runs

        # This attempt's result is discarded by the retry that follows, and
        # so is any interpreter-discovery commit it made (see
        # discard_retried_interpreter_discovery).
        discard_retried_interpreter_discovery(task, host, exec_host, vars_context, result)

        # Ansible's v2_runner_retry callback line (default callback plugin),
        # printed after every failed attempt that still has retries left,
        # before the delay sleep. Ansible's task_name is the task's get_name()
        # (the same text the TASK banner shows); the loop item is NOT part
        # of the line. Color DEBUG - plain text in a non-tty run.
        # The line counts the retries REMAINING AFTER this one
        # (retries: 3 prints 2, 1, 0).
        # get_name() prefixes the role name, so this line carries the same
        # "<role> : " prefix the TASK banner does (issue #959).
        retry_line = "FAILED - RETRYING: [#{retry_host_label}]: #{render_task_display_label(task, host)} (#{total_runs - attempt - 1} retries left)."
        if defer_loop_stats
          retry_lines << retry_line
        elsif free_strategy?
          # Under free/host_pinned ansible's default callback prints the
          # TASK banner lazily, on the task's first RESULT, so these lines
          # land AHEAD of it (live-verified vs ansible-core 2.21.6).
          # krikri's free path prints the banner up front inside the
          # per-task buffer it flushes afterwards, so go straight to the
          # real STDOUT to keep them ahead of that banner (issue #1472).
          OutputRouting.puts_live(retry_line)
        else
          puts retry_line
        end
        sleep(delay.seconds)
      end

      # Ansible's post-loop shape: the registered
      # result of an until task carries an attempts int - the successful
      # attempt's 1-based number, or the retries value when the loop ran
      # out (real sets attempts = total_runs - 1 there even though
      # total_runs runs actually happened), and marks the result
      # failed: true (the fatal display + ...ignoring/recap follow from
      # the ordinary failure pipeline below). 2.21 drops the exhausted
      # result's controller-projected "(traceback unavailable)" exception
      # (live-verified vs 2.21.6: a retries-exhausted loop item reads
      # changed,failed,msg,attempts,ansible_loop_var,item with no
      # exception), so the exhausted branch only marks failed now. A
      # single-run until task (retries: 0) gets NEITHER key (Ansible never
      # engages the loop machinery). The escape shapes above (action-level,
      # finalization, when:, raise-marked become/connection, and a raised
      # SSH transport failure) keep the loop from ever engaging, so they
      # skip the key the same way a single-run task does.
      if result && total_runs > 1 && !exception_escape
        result_hash = result.as_h.dup
        result_hash["attempts"] = JSON::Any.new((condition_met ? attempt : total_runs - 1).to_i64)
        unless condition_met
          # A module that SUCCEEDED but never satisfied until: real 2.21
          # reports no controller exception placeholder on the exhausted
          # result (live-verified with command: /bin/true and with debug:
          # both carry changed/failed/msg/attempts and no exception,
          # while an until on a FAILING module does). The marker keeps
          # register_result's failed-result backfill off for this shape,
          # and ResultDisplay's block emitter off with it - real prints no
          # [ERROR] block for an until that ran out on a healthy module.
          module_failed = result_hash["failed"]?.try(&.as_bool?) == true
          result_hash["_ansible_no_exception_backfill"] = JSON::Any.new(true) unless module_failed
          result_hash["failed"] = JSON::Any.new(true)
        end
        result = JSON::Any.new(result_hash)
        if register_name && !register_name.empty?
          register_result(host, register_name, result)
          vars_context[register_name] = @registered_vars[host.name][register_name]
        end
      end

      defer_loop_stats ? attach_looped_retry_lines(result, retry_lines) : result
    end

    # Folds one attempt's result-carried warnings and deprecations into the
    # run-wide union (see the accumulators in run_until_retries) and writes
    # the union back onto that attempt's result, which is the shape real's
    # utr.finalize_warnings leaves for the callback and register.
    private def merge_attempt_messages(
      result : JSON::Any?,
      warnings : Array(JSON::Any),
      deprecations : Array(JSON::Any),
      discovery_notes : Array(String),
      seen_warnings : Set(String),
      seen_deprecations : Set(String),
    ) : Nil
      return unless hash = result.try(&.as_h?)
      if list = hash["warnings"]?.try(&.as_a?)
        list.each do |warning|
          key = warning.as_s? || warning.to_json
          warnings << warning if seen_warnings.add?(key)
        end
      end
      if list = hash["deprecations"]?.try(&.as_a?)
        list.each do |deprecation|
          key = deprecation.to_json
          deprecations << deprecation if seen_deprecations.add?(key)
        end
      end
      # The controller-side interpreter-discovery line is the task's too,
      # like every other warning here: only the loop's FIRST attempt
      # discovers (it is the only one whose result carries the fact), and
      # real still prints that line once for a loop that ends on a later
      # attempt (live-verified vs 2.21.6, issue #2700: an exhausted retry
      # of `command: /bin/false` shows the "See https://..." line while its
      # fatal dict carries no facts at all).
      if list = hash["_ansible_discovery_warning"]?.try(&.as_a?)
        list.each do |note|
          text = note.as_s? || note.to_s
          discovery_notes << text unless discovery_notes.includes?(text)
        end
      end
      hash["warnings"] = JSON::Any.new(warnings) unless warnings.empty?
      hash["deprecations"] = JSON::Any.new(deprecations) unless deprecations.empty?
      hash["_ansible_discovery_warning"] = JSON::Any.new(discovery_notes.map { |note| JSON::Any.new(note) }) unless discovery_notes.empty?
    end

    # Hangs a LOOPED until: task's retry lines on the item result so the
    # loop's display point prints them just before that item's own line
    # (see finish_looped_task, which strips the marker). Registered before
    # this runs, so a `register:` of the task never sees the marker.
    private def attach_looped_retry_lines(result : JSON::Any?, lines : Array(String)) : JSON::Any?
      return result if lines.empty?
      result_hash = result.try(&.as_h?) || return result
      copy = result_hash.dup
      copy["_ansible_retry_lines"] = JSON::Any.new(lines.map { |line| JSON::Any.new(line) })
      JSON::Any.new(copy)
    end

    # Same int coercion real applies to a templated retries:/delay: value:
    # int() of a rendered string accepts integers and floats ("2.0" -> 2).
    # A value int() refuses, and an unresolvable reference inside the
    # template, are KEYWORD failures like become:/no_log:'s (issue #694):
    # real fails the task before the module runs, so the failure raises
    # out of here (caught by the caller) instead of degrading to the
    # implicit default. A template failing for any OTHER reason (unknown
    # filter, syntax) keeps the parsed default: failing those here would
    # turn an evaluator coverage gap into a task failure real reports
    # differently.
    # The delay twin of templated_retry_int: Ansible's delay field is
    # a float, so a templated fractional delay keeps its fraction.
    private def render_retry_keyword(task : Task, keyword : String, raw : String, host : Host, vars_context : Hash(String, JSON::Any)) : String?
      expr = task.templated_keywords[keyword]? || raw
      result = render_keyword_template(task, keyword, expr, vars_context, host: host)
      return nil if result.error
      result.value.strip
    end

    private def templated_retry_float(raw : String, fallback : Float64, host : Host, vars_context : Hash(String, JSON::Any), task : Task) : Float64
      rendered = render_retry_keyword(task, "delay", raw, host, vars_context) || return fallback
      return fallback if rendered == Krikri::OMIT_SENTINEL
      rendered.to_f? || raise KeywordIntError.new("delay", rendered)
    end

    private def templated_retry_int(raw : String, fallback : Int32, keyword : String, host : Host, vars_context : Hash(String, JSON::Any), task : Task) : Int32
      rendered = render_retry_keyword(task, keyword, raw, host, vars_context) || return fallback
      return fallback if rendered == Krikri::OMIT_SENTINEL
      (rendered.to_i? || rendered.to_f?.try(&.to_i)) ||
        raise KeywordIntError.new(keyword, rendered)
    end

    # The failed result for a retries:/delay: keyword-templating failure,
    # registered the way the attempt loop's own escapes register their
    # results - real books the keyword failure against the task's register
    # too (the follow-up task sees the var as defined).
    private def retry_keyword_failure_result(task : Task, host : Host, vars_context : Hash(String, JSON::Any), ex : UndefinedVariableError) : JSON::Any
      result = keyword_failure_json(ex, task)
      if register_name = task.register
        unless register_name.empty?
          register_result(host, register_name, result)
          vars_context[register_name] = @registered_vars[host.name][register_name]
        end
      end
      result
    end

    private def execute_task_with_retries(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      plan : {String?, Int32, Float64},
      exec_host : Host = host,
    )
      result = run_until_retries(task, host, vars_context, plan[0], exec_host,
        retry_attempts: plan[1], retry_delay: plan[2])

      return unless result

      # A skipped result whose until: passed (a check-mode module skip,
      # an action-level check-mode skip) shows as Ansible's bare
      # "skipping:" line and books the skipped counter - the same branch
      # finish_single_task takes for one (live-verified vs 2.21.6:
      # `command:` under --check with a passing until: prints
      # "skipping: [localhost]" and recap skipped=1, its attempts key
      # living on the registered result only). A skipped result whose
      # until: EXHAUSTED is failed by the retry core and falls through
      # to the fatal display below, exactly like real.
      if result["skipped"]?.try(&.as_bool) == true && !Krikri.result_failed_flag(result)
        ResultDisplay.flush_task_deprecation_capture_for_display
        puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.skip_result_suffix(result, module_name: task.module_name, no_log: resolve_task_no_log(task, vars_context))).colorize(:cyan)
        @results[host.name]["skipped"] += 1
        return
      end

      # An SSH-transport failure inside an attempt loop is still
      # Ansible's UNREACHABLE, never a failed task: ansible's raised
      # AnsibleConnectionFailure escapes the until:/retries: loop
      # outright, so the host is booked unreachable and halted instead
      # of counted failed=. Without this branch the loop fell straight
      # through to the fatal display, dumping the raw
      # `_connection_failure` payload as `fatal: ... FAILED!` and
      # booking failed= (issue #1663's shape, where ansible-playbook
      # recapped unreachable=1 failed=0 and exited 4).
      if unreachable_task_result?(result)
        ResultDisplay.flush_task_deprecation_capture_for_display
        delegate_host = exec_host.name != host.name ? exec_host : nil
        report_unreachable(task, host, PluginManager.unreachable_ssh_error(result), no_log: resolve_task_no_log(task, vars_context), delegate_target: delegate_host.try(&.name), delegate_host: delegate_host)
        @unreachable_hosts << host.name unless task.ignore_unreachable?
        return
      end

      changed = Krikri.result_changed_flag(result)
      failed = Krikri.result_failed_flag(result)
      # Same rule as the plain and looped paths: a result ansible books
      # as failed never notifies - an until: that ran out of retries on a
      # changed-but-failing module does not fire its handler even under
      # ignore_errors:.
      if changed && !failed && (notify_list = task.notify)
        notify_handlers(task, host, notify_list)
      end

      # Same stashed-finalization-block flush as the plain path (see
      # executor_task_exec's display_result call): the [ERROR] chain block
      # goes under the task's own banner, just before the fatal line -
      # without it an until:/retries: task whose args fail to finalize
      # silently drops the block (issue #587).
      TaskExecutor.flush_deferred_finalization_error_block(result)

      # The same result-aware ignore_errors: decision the plain path books
      # through: a keyword post-validation failure never became a real
      # boolean, so a templated ignore_errors: is not honoured for it
      # (issue #2471).
      ignore_errors = resolve_failure_ignore_errors(task, result, vars_context)
      if @adhoc
        ResultDisplay.display_adhoc_result(host, result, @diff_mode, module_name: task.module_name, source_task: task)
      else
        # Same delegate marker as the plain execute path (see
        # executor_task_exec's display_result call): this until:/retries:
        # path displayed its result WITHOUT `-> <target>`, printing
        # `ok: [host]` where ansible-playbook prints `ok: [host ->
        # localhost]` (a delegate_to: localhost task with until:).
        ResultDisplay.display_result(host, result, resolve_task_diff_mode(task, vars_context), ignore_errors: ignore_errors, no_log: resolve_task_no_log(task, vars_context), source_task: task, module_name: task.module_name, delegate_target: exec_host && exec_host != host ? exec_host.name : nil)
      end
      ResultDisplay.update_stats(@results[host.name], result, ignore_errors)
      # Same run-time-dedup credit as the plain path (issue #320): an
      # until:-retrying task that completed produced a non-skipped result.
      mark_role_dep_ran(task, host)
      halt_if_failed(task, host, failed, result)
    end
  end
end
