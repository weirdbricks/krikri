require "json"
require "krikri-jinja/krikri_jinja"
require "../task_executor/result_display"
require "../variable_substitutor/quote_scan_state"

module Krikri
  module VariableSubstitutor
    # Filter-argument parsing and resolution: top-level arg splitting, ternary/
    # literal/dict/array parsing, kwarg extraction, and the expression resolvers
    # that turn argument text into values
    class FilterEngine
      # `default(fallback)` or `default(fallback, boolean)` - Jinja2's
      # second (boolean) form, used by dev-sec os_hardening's own
      # `mount.src | default(mountinfo.device, true)` to also treat an
      # empty string as needing the default (undefined? below already does
      # that unconditionally, so the boolean itself doesn't need reading -
      # its only job here is making sure it isn't swallowed into the first
      # argument's own text). Splits on the top-level comma first, THEN
      # resolves just the first argument - previously the whole
      # "mountinfo.device, true" string (comma and all) was handed
      # straight to parse_filter_arg, which had no notion of a second
      # argument and returned that entire literal text as the "default"
      # value instead of resolving `mountinfo.device` as the variable
      # reference it is.
      # Whether `default(...)`'s optional second (boolean) argument is
      # present and true. ansible validates its PYTHON TYPE before anything
      # else (ansible_default's `validate_arg_type('boolean', boolean,
      # bool)`), so a role that passes its intended fallback second -
      # michaelsjp.ansible_role_bootstrap's
      # `bootstrap_hc_utils_version|default('', '0.0.3-1_all')` in its
      # hc-utils URL - fails the task instead of rendering the empty-string
      # fallback and downloading a bogus file name (issue #2487). Python's
      # capital-T `True` spelling is accepted too - it was previously
      # silently ignored (treated as false), which Jinja2 would honor.
      #
      # Only a value this engine can actually TYPE is judged: an argument
      # that comes back as its own source text is a name nothing defines or
      # an expression these resolvers don't parse, and failing a task on
      # that would turn an engine gap into a false divergence - it keeps
      # the old lenient read instead.
      private def default_boolean_arg?(args : String, plugin_name : String) : Bool
        _default_value, boolean = parse_default_filter_args(args, plugin_name)
        return false if boolean.nil? || boolean.empty?
        value = resolve_expression(boolean)
        return value.as_bool if value.raw.is_a?(Bool)
        return false if (raw = value.raw).is_a?(String) && raw == boolean

        cause = "The 'boolean' argument must be of type 'bool', not '#{python_arg_type_name(value)}'."
        # ansible's validate_arg_type hands the offending value to the
        # exception as its `obj`, so Display appends an Origin-less record
        # holding that value's str() - a None carries no context at all and
        # leaves the cause on the wrapper line (live-verified vs 2.21.6).
        record = if value.raw.nil?
                   nil
                 else
                   "#{cause}\nOrigin: <unknown>\n\n#{ResultDisplay.shorten_event_source(python_str(value))}"
                 end
        raise Krikri::FilterPluginError.new("The filter plugin '#{plugin_name}' failed: #{cause}", cause, record)
      end

      # Splits default()/d()'s argument list into the `default_value` and
      # `boolean` slots of ansible_default(value, default_value='',
      # boolean=False). `value` is the piped input, so a `value=` keyword is
      # Python's own "got multiple values for argument 'value'" binding
      # failure (§3605). Positional args fill default_value then boolean;
      # keyword args bind by name regardless of order, so
      # `default(default_value='D', boolean='x')` and
      # `default(boolean='x', default_value='D')` behave like real Python.
      # Returns {default_value_expression, boolean_expression}.
      private def parse_default_filter_args(args : String, plugin_name : String) : {String?, String?}
        default_value : String? = nil
        boolean : String? = nil
        default_value_keyword = false
        boolean_keyword = false
        positional_count = 0

        split_top_level_args(args).each do |part|
          part = part.strip
          if match = part.match(/\A([A-Za-z_]\w*)\s*=(?!=)(.*)\z/m)
            name = match[1]
            value = match[2].strip
            case name
            when "default_value"
              if default_value_keyword || positional_count > 0
                raise_default_binding_error(plugin_name, "ansible_default() got multiple values for argument 'default_value'")
              end
              default_value = value
              default_value_keyword = true
            when "boolean"
              if boolean_keyword || positional_count > 1
                raise_default_binding_error(plugin_name, "ansible_default() got multiple values for argument 'boolean'")
              end
              boolean = value
              boolean_keyword = true
            when "value"
              raise_default_binding_error(plugin_name, "ansible_default() got multiple values for argument 'value'")
            else
              raise_default_binding_error(plugin_name, "ansible_default() got an unexpected keyword argument '#{name}'")
            end
          else
            case positional_count
            when 0 then default_value = part
            when 1 then boolean = part
            else
              raise_default_binding_error(
                plugin_name,
                "ansible_default() takes from 1 to 3 positional arguments but #{positional_count + 2} were given")
            end
            positional_count += 1
          end
        end

        {default_value, boolean}
      end

      # Python's signature-binding failure for default()'s arguments - a
      # direct TypeError from the call, with no chained cause record.
      private def raise_default_binding_error(plugin_name : String, cause : String) : NoReturn
        raise Krikri::FilterPluginError.new(
          "The filter plugin '#{plugin_name}' failed: #{cause}", cause)
      end

      # to_json's profile= value as ansible consumes it: a falsy value
      # selects the default encoder without conflicting with the legacy
      # flags, while a truthy non-string reaches get_serialization_module_name's
      # isinstance check and fails there (live-verified vs 2.21.6, issue #3881).
      private def json_profile_arguments(arg : JSON::Any?) : {String?, String?}
        return {nil, nil} unless arg
        return {nil, nil} unless truthy?(arg)
        if raw = arg.as_s?
          return Krikri.bigint_digits(raw) ? {nil, "int"} : {raw, nil}
        end
        {nil, python_arg_type_name(arg)}
      end

      # Python's native_type_name(), the spelling validate_arg_type quotes back at the caller. A marked
      # bigint is an int (issue #3529), so it delegates to the shared name instead of reading `str` off
      # its sentinel-string storage.
      private def python_arg_type_name(value : JSON::Any) : String
        Krikri.python_type_name(value)
      end

      # The type name real's template-time TypeError reports for a
      # container/float operand: the controller's lazy/tagged wrapper
      # class rather than a plain Python name (live-verified vs 2.21.6 -
      # `123 | split` says 'int', `[1] | split` says
      # '_AnsibleLazyTemplateList').
      private def lazy_python_type_name(value : JSON::Any) : String
        if (text = value.as_s?) && Krikri.bigint_digits(text)
          return "_AnsibleTaggedInt"
        end
        case value.raw
        when Nil     then "NoneType"
        when Float64 then "_AnsibleTaggedFloat"
        when Array   then "_AnsibleLazyTemplateList"
        when Hash    then "_AnsibleLazyTemplateDict"
        else              python_arg_type_name(value)
        end
      end

      # Python's str() for the shapes a rejected argument can take: a list
      # renders as "['a', 'b']" and a mapping as "{'k': v}", never this
      # engine's JSON text.
      private def python_str(value : JSON::Any) : String
        case value.raw
        when Array, Hash
          ResultDisplay.python_repr(value)
        when Nil
          "None"
        else
          as_string(value)
        end
      end

      private def resolve_default_arg(args : String, plugin_name : String) : JSON::Any
        first_arg = parse_default_filter_args(args, plugin_name)[0] || ""

        # `default(omit)` - Ansible's magic variable that drops the
        # *parameter itself* from the module call rather than substituting
        # any real value (konstruktoid-hardening's "Allow outgoing
        # specified ports" task uses `proto: "{{ item.proto | default(omit)
        # }}"` to skip proto for loop items that don't specify one). `omit`
        # is a bare, unquoted identifier here - not a variable lookup - so
        # it's special-cased before falling into #resolve_expression, which
        # would otherwise treat it as an ordinary (undefined) variable
        # reference. See Krikri::OMIT_SENTINEL for where this value is
        # consumed (#substitute_task_params strips the whole param).
        return JSON::Any.new(OMIT_SENTINEL) if first_arg.strip == "omit"

        # A default value that's itself a `+`-concatenation of parenthesized
        # ternaries/filter chains (linux-system-roles/logging's rsyslog
        # subrole computing a config filename: `inner_item.filename | d(
        # (weight_expr) + "-" + (name_expr) + "." + (suffix_expr))`) is
        # beyond what resolve_expression below understands - it only ever
        # splits a ternary or a `|` filter chain, with no concept of a
        # top-level `+`/`-`/leading-paren operator chain. Delegating to the
        # full ExpressionEvaluator (which already handles all of that, and
        # gives identical results for the plain ternary-or-filter-chain
        # cases resolve_expression already covers) fixes the complex case
        # without touching every other resolve_expression caller.
        if top_level_plus_or_minus?(first_arg)
          return KrikriJinja.evaluate_expression(first_arg, @vars || Hash(String, JSON::Any).new) ||
            JSON::Any.new(nil)
        end

        resolve_expression(first_arg)
      end

      # A quoted string stays a string; `None` (Jinja/Python's null
      # literal, e.g. the "mountinfo" vars: default in the same task)
      # becomes JSON null; a purely-numeric argument is parsed as a number
      # so `x | default(0)` doesn't stringify to `"0"` for what should
      # stay numeric downstream (e.g. a following `+`-style comparison);
      # anything else is a variable reference (possibly dotted/indexed),
      # resolved against @vars the same way {{ }} substitution would -
      # falling back to the literal text only when no @vars context was
      # given at all (a caller that never needs this, e.g. a filter chain
      # evaluated with no variable scope) or the reference doesn't resolve.
      private def resolve_default_expression(expr : String) : JSON::Any
        expr = expr.strip
        @chain_root = VarSubstitutor.expression_root(expr)

        # Jinja2's inline conditional expression (`'1' if COND else '0'`) -
        # dev-sec os_hardening's own dump:/passno: computation
        # (`default('1' if mount.fstype | default(mountinfo.fstype, true)
        # in ['ext3', 'ext4'] else '0', true)`) is written exactly this
        # way. Checked before the quoted-literal check below, which would
        # otherwise misparse the whole ternary as one big quoted string
        # (it starts with `'1'` and the false-branch ends with `'0'`, so
        # naive starts/ends-with-quote matching sees one string spanning
        # both).
        if ternary = split_ternary(expr)
          true_expr, condition, false_expr = ternary
          condition_true = ConditionalEvaluator.evaluate(condition, @vars || Hash(String, JSON::Any).new)
          return resolve_default_expression(condition_true ? true_expr : false_expr)
        end

        return JSON::Any.new(unescape_string_literal(expr[1..-2])) if quoted_literal?(expr)
        return JSON::Any.new(nil) if expr == "None"

        # A literal array/dict (`start=[]`, sum()'s own list-accumulator
        # kwarg default openstack.ansible-hardening's own package-list-
        # building filter chain relies on) - checked before the numeric/
        # var-lookup fallbacks below, which have no notion of `[`/`{` at
        # all and would otherwise resolve "[]" as an (undefined) variable
        # named "[]", stringified back to the literal text "[]" rather
        # than a real empty array.
        if expr.starts_with?('[') && expr.ends_with?(']')
          parsed = (JSON.parse(expr) rescue nil)
          return parsed if parsed && parsed.raw.is_a?(Array)
        elsif expr.starts_with?('{') && expr.ends_with?('}')
          parsed = (JSON.parse(expr) rescue nil)
          return parsed if parsed && parsed.raw.is_a?(Hash)
        end

        # A bare (unquoted) `true`/`false` - Jinja2/Python boolean
        # literals, most commonly `selectattr('value', 'sameas', true)`
        # (linux-system-roles/kernel_settings' own boolean-sysctl-value
        # guard). Checked before the int/float/var-lookup fallbacks below,
        # which would otherwise treat "true"/"false" as a variable name
        # (almost always undefined) and stringify it to the *text*
        # "true"/"false" rather than a real JSON boolean - `sameas`
        # specifically needs the real type to ever compare unequal to a
        # non-boolean attr_value.
        return JSON::Any.new(true) if expr == "true" || expr == "True"
        return JSON::Any.new(false) if expr == "false" || expr == "False"

        if int_val = expr.to_i64?
          return JSON::Any.new(int_val)
        elsif float_val = expr.to_f64?
          return JSON::Any.new(float_val)
        end

        if (vars = @vars) && !expr.empty?
          resolved = VariableLookup.new(vars).resolve(expr)
          resolved ? rerender_if_templated(resolved, expr) : JSON::Any.new(expr)
        else
          JSON::Any.new(expr)
        end
      end

      # General single-expression resolver: unlike #resolve_default_expression
      # (which only ever sees a bare variable reference, quoted literal, or
      # ternary - `default`'s own argument grammar), this also understands
      # a `|`-chained filter pipeline and a `{...}` dict literal, both of
      # which show up as `combine`'s own arguments (`combine(sysctl_overwrite
      # | default({}))`).
      #
      # The ternary check MUST run before chain-splitting on the whole
      # expression: dev-sec os_hardening's own `dump:`/`passno:` computation
      # nests a filter chain inside the ternary's own condition (`'1' if
      # mount.fstype | default(mountinfo.fstype, true) in [...] else '0'`),
      # so that top-level `|` belongs to the condition, not to a pipeline
      # applied to the whole ternary. #split_chain has no notion of ternary
      # syntax and would otherwise cut the expression in half right at that
      # pipe, turning "'1' if mount.fstype" into a nonsense base expression
      # and silently discarding the "in [...] else '0'" tail - which is
      # exactly what happened when this used to split_chain first and only
      # checked for ternary inside #resolve_base_expression (too late to
      # matter, since the mis-split had already happened).
      # ipaddr-family argument helpers: a query/count argument may be a
      # quoted literal or a variable/expression reference; resolve and
      # coerce to the core's own types.
      private def resolved_query_arg(arg : String?) : String
        return "" unless arg
        resolved = resolve_expression(arg.strip)
        case raw = resolved.raw
        when Nil
          ""
        when String
          raw
        else
          as_string(resolved)
        end
      end

      private def resolved_int_arg(arg : String?) : Int64?
        return nil unless arg
        resolved = resolve_expression(arg.strip)
        case raw = resolved.raw
        when Int64   then raw
        when Float64 then raw.to_i64
        when String  then raw.strip.to_i64?
        end
      end

      # ansible.utils ipaddr family option resolution (issue #3798): the
      # real plugins merge kwargs over the positional args
      # (`data.update(kwargs)`), so an option's effective value is the
      # kwarg when spelled `name=...` and the positional argument
      # otherwise. An int kwarg value (`ipsubnet(query=26)`) coerces to
      # the text form the core parses, exactly like the positional
      # spelling's own "26" -> "26" resolution.
      private def resolved_family_option_text(kwargs : Hash(String, JSON::Any), name : String, positional : String?) : String
        if (kwarg = kwargs[name]?)
          return family_kwarg_text(kwarg)
        end
        resolved_query_arg(positional)
      end

      # Same, for options that stay absent (nil) when not given at all
      # (ipsubnet's index), unlike the query-style options that default
      # to the empty text.
      private def resolved_family_optional_text(kwargs : Hash(String, JSON::Any), name : String, positional : String?) : String?
        if (kwarg = kwargs[name]?)
          return family_kwarg_text?(kwarg)
        end
        positional.try { |arg| resolved_query_arg(arg) }
      end

      # The integer options (ipmath's amount, the nth_usable filters'
      # offset) plus the text the real plugin's own "not a valid
      # integer" message interpolates when the value is not an integer.
      private def resolved_family_int(kwargs : Hash(String, JSON::Any), name : String, positional : String?) : {Int64?, String}
        if (kwarg = kwargs[name]?)
          {family_kwarg_int(kwarg), family_kwarg_text(kwarg)}
        else
          {resolved_int_arg(positional), positional || ""}
        end
      end

      private def family_kwarg_text(arg : JSON::Any) : String
        case raw = arg.raw
        when String  then raw
        when Int64   then raw.to_s
        when Float64 then raw.to_s
        else              ""
        end
      end

      private def family_kwarg_text?(arg : JSON::Any) : String?
        case raw = arg.raw
        when String  then raw
        when Int64   then raw.to_s
        when Float64 then raw.to_s
        end
      end

      private def family_kwarg_int(arg : JSON::Any) : Int64?
        case raw = arg.raw
        when Int64   then raw
        when Float64 then raw.to_i64
        when String  then raw.strip.to_i64?
        end
      end

      private def resolve_expression(expr : String) : JSON::Any
        expr = expr.strip
        @chain_root = VarSubstitutor.expression_root(expr)
        expr = unwrap_outer_parens(expr)

        if ternary = split_ternary(expr)
          true_expr, condition, false_expr = ternary
          condition_true = ConditionalEvaluator.evaluate(condition, @vars || Hash(String, JSON::Any).new)
          return resolve_expression(condition_true ? true_expr : false_expr)
        end

        # Same `+`/`-`/`~`-concatenation delegation resolve_default_arg
        # already has for default()'s own argument - resolve_expression
        # is the more general filter-ARGUMENT resolver (regex_replace's
        # pattern/replacement, selectattr's compare_value, etc.) and
        # never got the same fix, so a `~`-built argument fell straight
        # through to resolve_base_expression, which has no `~` concept
        # at all and returned the literal unparsed text as a bare
        # (always-undefined) variable-name lookup. Found via prometheus.
        # prometheus._common's own `regex_replace(ansible_collection_name
        # ~ '.', '')` (stripping a role's own collection-namespace
        # prefix off its FQCN) - the pattern arg stayed the literal text
        # "ansible_collection_name ~ '.'" instead of the real computed
        # "prometheus.prometheus.", so nothing ever matched and the full
        # FQCN was used verbatim as a systemd service name/template
        # filename, which don't exist under that name.
        if top_level_plus_or_minus?(expr)
          # Through JinjaRenderer rather than KrikriJinja.evaluate_expression
          # with raw @vars: ansible evaluates filter arguments eagerly, so a
          # `+`-concatenation whose operand is itself an erroring `{{ }}`
          # template (infrastructr.rancher_master's
          # `ternary('--acme-domain ' + rancher_master_host, omit)`) must
          # fail the task, not silently yield the unrendered literal text -
          # evaluate_expression can't render that nested template at all,
          # while JinjaRenderer's lazy JinjaVarResolver renders it and its
          # error propagates like ansible's (issue #530).
          vars = @vars || Hash(String, JSON::Any).new
          begin
            return JinjaRenderer.new(vars).evaluate_value!(expr) ||
              JSON::Any.new(nil)
          rescue e : KrikriJinja::TemplateError
            # The demoted-undefined wording recovery the strict-span
            # machinery already owns (see unresolvable_template? and
            # #evaluate_stripped_span's probe): a lenient Undefined consumed
            # by the `+` surfaces as the engine's operand wording, but real
            # ansible blames the INNERMOST render failure of the value the
            # operand holds ("object of type 'dict' has no attribute
            # 'nogrp'"), so re-derive it strictly before giving up. A probe
            # decline (a genuine type error the strict evaluation raises
            # identically) keeps the engine's own error.
            if failure = Krikri.strict_undefined_probe_failure(expr, vars)
              raise UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
            end
            # The probe declines when the engine's own error is not an
            # Undefined kind; the failing operand is then a templated var,
            # whose innermost render failure is what ansible reports.
            expr.gsub(/'[^']*'|"[^"]*"/, " ").scan(/[A-Za-z_][A-Za-z0-9_]*/).each do |ref|
              raw = vars[ref[0]]?.try(&.as_s?)
              next unless raw && raw.includes?("{{") && !raw.includes?("{%")
              VarSubstitutor.new(vars: vars).substitute(raw, strict: true)
            end
            raise e
          end
        end

        parts = self.class.split_chain(expr)
        return JSON::Any.new(nil) if parts.empty?
        parts[1..].reduce(resolve_base_expression(parts[0])) { |acc, filter_expr| apply(acc, filter_expr) }
      end

      private def resolve_base_expression(expr : String) : JSON::Any
        expr = expr.strip

        return JSON::Any.new(unescape_string_literal(expr[1..-2])) if quoted_literal?(expr)
        return JSON::Any.new(nil) if expr == "None"
        # Bare boolean literal (`true`/`false`, not a quoted string) -
        # same class of bug as ExpressionEvaluator's own identical fix:
        # real bug found benchmarking ansible-community.ansible-vault's
        # own `vault_tls_gossip: "{{ lookup('env', 'VAULT_TLS_GOSSIP') |
        # default(false, true) }}"` - the bare `false` fallback argument
        # fell through to a plain (always-undefined) variable lookup on
        # the literal identifier "false", resolving the whole default()
        # call to JSON null (stringifies to "") instead of the literal
        # false it was supposed to substitute.
        return JSON::Any.new(true) if expr == "true" || expr == "True"
        return JSON::Any.new(false) if expr == "false" || expr == "False"
        return parse_dict_literal(expr) if expr.starts_with?('{') && expr.ends_with?('}')
        return parse_array_literal(expr) if expr.starts_with?('[') && expr.ends_with?(']')

        if int_val = expr.to_i64?
          return JSON::Any.new(int_val)
        elsif float_val = expr.to_f64?
          return JSON::Any.new(float_val)
        end

        if (vars = @vars) && !expr.empty?
          resolved = VariableLookup.new(vars).resolve(expr)
          resolved ? rerender_if_templated(resolved, expr) : JSON::Any.new(nil)
        else
          JSON::Any.new(nil)
        end
      end

      # Parses a `{...}` dict literal (as seen in `default({})`/`combine({a:
      # 1})` arguments, not a real value already carried as JSON::Any) -
      # unquoted keys and single-quoted string values are both Jinja2
      # dict-literal syntax that plain `JSON.parse` would reject.
      private def parse_dict_literal(expr : String) : JSON::Any
        inner = expr[1..-2].strip
        return JSON::Any.new({} of String => JSON::Any) if inner.empty?

        h = {} of String => JSON::Any
        split_top_level_args(inner).each do |pair|
          key_part, sep, val_part = pair.partition(':')
          next if sep.empty?
          key = key_part.strip.strip("'\"")
          h[key] = resolve_expression(val_part.strip)
        end
        JSON::Any.new(h)
      end

      private def quoted_literal?(expr : String) : Bool
        (expr.starts_with?("'") && expr.ends_with?("'")) ||
          (expr.starts_with?('"') && expr.ends_with?('"'))
      end

      # Parses a `[...]` list literal - the array counterpart of
      # #parse_dict_literal, which #resolve_expression recurses into for
      # element values (so nested dicts/lists/scalars all resolve). A
      # dict literal's VALUE being an array (`combine({'l': [1, 2]})`,
      # `default(['a'])`) previously had no branch here at all - `[...]`
      # fell through to a plain (always-undefined) variable lookup and
      # every such value resolved to JSON null, silently DROPPING the
      # data. Found via the round-306 lazy-dict-templating battery's
      # combine(recursive=True, list_merge=...) shapes.
      private def parse_array_literal(expr : String) : JSON::Any
        inner = expr[1..-2].strip
        return JSON::Any.new([] of JSON::Any) if inner.empty?

        JSON::Any.new(split_top_level_args(inner).map { |element| resolve_expression(element.strip) })
      end

      # Strips a single layer of fully-wrapping parens, same rule as
      # ConditionalEvaluator's own copy of this (kept as a separate copy
      # here rather than shared, since the two live in different
      # modules): only unwraps when the parens enclose the *entire*
      # expression, not just its head. Needed so a `default(( 'a' if X
      # else 'b' ))` argument's own #split_ternary (below) actually sees
      # the ` if `/` else ` at depth 0 - real bug found benchmarking
      # ansible-community.ansible-vault's own `vault_tls_certs_path:
      # "{{ lookup('env', 'VAULT_TLS_DIR') | default(('/opt/vault/tls' if
      # (vault_install_hashi_repo) else '/etc/vault/tls'), true) }}"`:
      # the outer parens around the ternary put its own " if "/" else "
      # one level deep, so #split_ternary never matched and the whole
      # parenthesized text fell through to a plain (always-undefined)
      # variable lookup, silently resolving to "".
      private def unwrap_outer_parens(expr : String) : String
        return expr unless expr.starts_with?('(')

        depth = 0
        in_quotes = false
        quote_char = ' '
        expr.each_char_with_index do |char, idx|
          if (char == '"' || char == '\'') && (idx == 0 || expr[idx - 1] != '\\')
            if in_quotes && char == quote_char
              in_quotes = false
            elsif !in_quotes
              in_quotes = true
              quote_char = char
            end
          end

          next if in_quotes

          if char == '('
            depth += 1
          elsif char == ')'
            depth -= 1
            return expr if depth == 0 && idx < expr.size - 1
          end
        end

        expr[1..-2].strip
      end

      # Finds a top-level (outside quotes/brackets) " if " ... " else "
      # pair and splits *expr* into {true_branch, condition, false_branch}
      # - nil if this isn't a ternary at all.
      private def split_ternary(expr : String) : {String, String, String}?
        depth = 0
        quote_state = QuoteScanState.new
        if_pos = nil
        else_pos = nil

        i = 0
        while i < expr.size
          char = expr[i]
          if quote_state.quoted?
            quote_state.feed(char)
          elsif quote_state.enter(char)
          elsif char == '(' || char == '[' || char == '{'
            depth += 1
          elsif char == ')' || char == ']' || char == '}'
            depth -= 1
          elsif depth == 0
            if if_pos.nil? && expr[i..].starts_with?(" if ")
              if_pos = i
            elsif if_pos && else_pos.nil? && expr[i..].starts_with?(" else ")
              else_pos = i
            end
          end
          i += 1
        end

        return nil unless (start = if_pos) && (finish = else_pos)

        {expr[0...start].strip, expr[(start + 4)...finish].strip, expr[(finish + 6)..].strip}
      end

      # Splits a filter/test's parenthesized argument list on its
      # top-level commas (outside quotes and outside any nested
      # parens/brackets) WITHOUT stripping quotes from each segment - the
      # quoting itself is significant to callers like
      # resolve_default_expression (`'literal'` vs `variable_reference`),
      # unlike parse_filter_args' consumers, which want the quotes already
      # gone. Needed wherever a filter's own argument can itself contain a
      # nested filter call with its own comma
      # (`default('1' if x | default(y, true) in [...] else '0', true)` -
      # dev-sec os_hardening's dump:/passno: computation - the inner
      # `default(y, true)`'s comma must not split the outer call's args).
      # Whether *expr* has a top-level `+` or `-` outside any quote/bracket
      # nesting - used only to decide whether resolve_default_arg needs to
      # hand off to the full ExpressionEvaluator instead of this class's
      # own (ternary-or-filter-chain-only) resolve_expression.
      # Also checks for a top-level `~` - Jinja2's own string-concat
      # operator, distinct from `+` - not just "+"/"-". Found via
      # weareinteractive.users' own `user.home | default(users_home ~
      # '/' ~ user.username)` (building a user's home path from two
      # variables): a `~`-only default argument previously fell through
      # to #resolve_expression below, which has no `~` concept either,
      # so the whole default() argument resolved to nil, collapsing the
      # home path to an empty string ("File does not exist: . Use
      # state=touch to create it.").
      private def top_level_plus_or_minus?(expr : String) : Bool
        depth = 0
        quote_state = QuoteScanState.new
        expr.each_char do |char|
          if quote_state.quoted?
            quote_state.feed(char)
          elsif quote_state.enter(char)
          elsif "[({".includes?(char)
            depth += 1
          elsif "])}".includes?(char)
            depth -= 1
          elsif depth == 0 && (char == '+' || char == '-' || char == '~')
            return true
          end
        end
        false
      end

      # A backslash INSIDE a quoted literal escapes the character after it
      # (Jinja/Python lexing), so `"a\""` is one literal holding `a"` and
      # its middle quote does NOT end it. The `""`-quoted form is how the
      # jinja-side bridge hands already-resolved arguments back to this
      # evaluator (krikri_jinja_filters.cr re-serializes each one with
      # JSON's own escaping), so without the escape rule a pattern that
      # merely CONTAINS a double quote swallowed the comma after it:
      # jenstimmerman.vaultwarden's `regex_replace('.*"([^"]+)".*',
      # '\1')` reached regex_replace as the single pattern `"", "\1`,
      # matched nothing, and the printed webvault version stayed
      # `vault_version: "v2026.10.1"` instead of `v2026.10.1`
      # (issue #2400).
      private def split_top_level_args(args : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        depth = 0
        quote : Char? = nil
        escaped = false

        args.each_char do |char|
          if escaped
            escaped = false
            current << char
          elsif q = quote
            current << char
            if char == '\\'
              escaped = true
            elsif char == q
              quote = nil
            end
          elsif char == '\'' || char == '"'
            quote = char
            current << char
          elsif char == '(' || char == '[' || char == '{'
            depth += 1
            current << char
          elsif char == ')' || char == ']' || char == '}'
            depth -= 1
            current << char
          elsif char == ',' && depth == 0
            parts << current.to_s.strip
            current = String::Builder.new
          else
            current << char
          end
        end

        last = current.to_s
        parts << last.strip unless last.empty?
        parts
      end

      # Splits a filter's argument text the way every delegated Group-A
      # tail filter needs: resolved positional varargs plus `name=`-
      # prefixed kwargs, split on top-level commas (quote/bracket aware
      # via #split_top_level_args). Kwarg values go through the full
      # literal/expression resolver (like #parse_kwarg_expr's), so
      # `start=[]`-style non-string literals survive; a bareword that
      # misses every variable resolves to null, exactly like
      # #resolve_expression's own miss.
      private def split_positional_and_kwargs(filter_args : String, kwarg_names : Array(String) = [] of String, any_kwarg : Bool = false)
        positional = [] of JSON::Any
        kwargs = Hash(String, JSON::Any).new
        split_top_level_args(filter_args).each do |arg|
          part = arg.strip
          value_start : Int32? = nil
          name = if any_kwarg
                   # A keyword argument whose NAME isn't fixed up front -
                   # jinja2's own `|format(version=...)` shape, where the
                   # keywords are the format string's keys. An `==` stays a
                   # positional expression (comparison, never an argument
                   # name), as does anything that isn't an identifier.
                   match = part.match(/^([A-Za-z_]\w*)\s*=(?!=)/)
                   if match
                     value_start = match.end(0)
                     match[1]
                   end
                 else
                   kwarg_names.find { |candidate| part.starts_with?("#{candidate}=") }
                 end
          if name
            kwargs[name] = resolve_kwarg_value(part[value_start || (name.size + 1)..])
          else
            positional << resolve_expression(part)
          end
        end
        {positional, kwargs}
      end

      # Like #split_positional_and_kwargs but leaves positional arguments
      # as raw expression text, for filters that resolve their positional
      # slots themselves (and must tell missing required slots apart).
      private def split_filter_args_with_kwargs(filter_args : String) : {Array(String), Hash(String, JSON::Any)}
        positional = [] of String
        kwargs = Hash(String, JSON::Any).new
        split_top_level_args(filter_args).each do |arg|
          part = arg.strip
          next if part.empty?
          if match = part.match(/\A([A-Za-z_]\w*)\s*=(?!=)(.*)\z/m)
            kwargs[match[1]] = resolve_kwarg_value(match[2])
          else
            positional << part
          end
        end
        {positional, kwargs}
      end

      # A filter kwarg value: a parenthesized tuple literal (json.dumps'
      # separators=(',', ':')) becomes a JSON array, otherwise the ordinary
      # literal/expression resolver handles it.
      private def resolve_kwarg_value(text : String) : JSON::Any
        stripped = text.strip
        if stripped.starts_with?('(') && stripped.ends_with?(')')
          inner = stripped[1..-2].strip
          return JSON::Any.new([] of JSON::Any) if inner.empty?
          return JSON::Any.new(split_top_level_args(inner).map { |part| resolve_expression(part) })
        end
        resolve_default_expression(stripped)
      end

      # Unescapes the common backslash escape sequences a real Python/
      # Jinja2 single- or double-quoted string LITERAL supports (`\\` ->
      # `\`, `\'`/`\"` -> the literal quote, `\n`/`\t` -> real newline/
      # tab) - quoted_literal? extraction elsewhere in this file just
      # strips the surrounding quote characters, with no unescaping at
      # all. Found via prometheus.prometheus._common's own preflight.yml:
      # `reject('match', '.+:\\d+$')`, written inside a YAML `>-` folded
      # scalar (not a double-quoted YAML string, so YAML itself does no
      # backslash processing) - the regex pattern arrived as the two RAW
      # characters `\\d` (backslash, backslash, d) instead of the single
      # escaped backslash + digit-class `\d` real Python/Jinja string-
      # literal unescaping produces, so the regex matched a literal
      # "\d" substring instead of a digit run, and never matched real
      # host:port text like "0.0.0.0:9100" - `reject(...)` silently
      # rejected nothing.
      private def unescape_string_literal(text : String) : String
        KrikriJinja.decode_string_escapes(text, strict: false, combine_surrogates: true)
      end

      # Parses `name='value'`/`name="value"` out of a filter's argument
      # list - only what `map(attribute=...)` needs, not general keyword
      # argument parsing.
      # Recursively sorts a JSON object's keys - the JSON counterpart of
      # #sort_yaml_keys-style helpers already used for to_nice_yaml's own
      # the Jinja engine copy, needed here for to_nice_json's sort_keys= default.
      # Mirrors Python's os.path.normpath: collapses `.`/`..`/redundant
      # `/` segments without ever making a relative path absolute.
      # Interpolated regex literals are recompiled on every call (Crystal
      # does not cache them) - this sits on the map/sum/flatten/dict2items
      # hot path, so build the pattern once per name in a cache keyed by
      # the (fixed) set of kwarg names callers use.
      private def parse_kwarg(args : String, name : String) : String?
        pattern = KWARG_PATTERNS[name]?
        unless pattern
          pattern = Regex.new("#{Regex.escape(name)}\\s*=\\s*(['\"])(.*?)\\1")
          KWARG_PATTERNS[name] = pattern
        end
        if match = args.match(pattern)
          match[2]
        end
      end

      private KWARG_PATTERNS = Hash(String, Regex).new

      # A filter option Ansible accepts both positionally and as a
      # named kwarg (regex_findall's multiline/ignorecase): the named
      # form wins when both are present.
      private def truthy_arg?(named : JSON::Any?, positional : String?) : Bool
        return truthy?(named) if named
        positional ? truthy?(resolve_expression(positional)) : false
      end

      # Python's index-protocol conversion for regex_replace's count/
      # mandatory_count: bools are ints (True -> 1), ints pass, and any
      # other type raises the TypeError ansible reports from re.subn.
      private def python_index_arg(value : JSON::Any) : Int64
        case raw = value.raw
        when Bool         then raw ? 1_i64 : 0_i64
        when Int64, Int32 then raw.to_i64
        when String       then raise "'str' object cannot be interpreted as an integer"
        when Float64      then raise "'float' object cannot be interpreted as an integer"
        when Nil          then raise "'NoneType' object cannot be interpreted as an integer"
        else                   raise "'#{python_arg_type_name(value)}' object cannot be interpreted as an integer"
        end
      end

      # Same as parse_kwarg, but for a kwarg whose value isn't necessarily
      # a quoted string - `start=[]` (sum()'s own list-accumulator kwarg)
      # needs the full literal/expression resolver, not just quote
      # stripping.
      private def parse_kwarg_expr(args : String, name : String) : JSON::Any?
        split_top_level_args(args).each do |part|
          part = part.strip
          next unless part.starts_with?("#{name}=")
          return resolve_default_expression(part[(name.size + 1)..])
        end
        nil
      end

      # Parse a single filter argument (remove quotes)
      private def parse_filter_arg(arg : String) : String
        arg = arg.strip
        if arg.starts_with?("'") && arg.ends_with?("'")
          arg[1..-2]
        elsif arg.starts_with?('"') && arg.ends_with?('"')
          arg[1..-2]
        else
          arg
        end
      end

      # Parse multiple filter arguments
      private def parse_filter_args(args : String) : Array(String)
        # Simple parser - split by comma, handle quotes
        result = [] of String
        # String::Builder rather than `current += char`, which allocates a
        # whole new String per character (O(n^2) in the argument length) -
        # the same accumulator fix already applied to
        # ConditionalEvaluator.split_by_operator, and the same shape
        # #split_chain above already uses.
        current = String::Builder.new
        in_quotes = false
        quote_char = ' '
        escaped = false

        args.each_char do |char|
          if escaped
            escaped = false
            current << char
            next
          end
          case char
          when '\'', '"'
            if in_quotes && char == quote_char
              in_quotes = false
            elsif !in_quotes
              in_quotes = true
              quote_char = char
            else
              current << char
            end
          when ','
            if in_quotes
              current << char
            else
              result << current.to_s.strip
              current = String::Builder.new
            end
          else
            # Same in-literal escape rule as #split_top_level_args.
            escaped = true if in_quotes && char == '\\'
            current << char
          end
        end

        # Emptiness is tested on the *unstripped* accumulator, as before:
        # a trailing whitespace-only segment still contributes an empty
        # argument rather than being dropped.
        last = current.to_s
        result << last.strip unless last.empty?
        result.map { |arg| parse_filter_arg(arg) }
      end
    end
  end
end
