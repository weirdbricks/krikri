require "json"
require "krikri-jinja/krikri_jinja"
require "./ansible_config"
require "./collection_index"
require "./lookups/lookup_terms"
require "./lookups/file_parse_lookups"
require "./lookups/fileglob_resolver"
require "./lookups/subelements_lookup"
require "./lookups/merge_variables_lookup"
require "./plugin_helpers/ansible_splitlines"
require "./engine_plugin_argument_error"
require "./lookup_plugins"
require "./aws_secret_lookup"
require "./onepassword_lookup"
require "./python_lookup_runner"
require "./jinja_host_context"
require "./template_search_path_loader"
require "./vault"
require "./unsafe_values"
require "./variable_substitutor/filter_engine"
require "./lookups/inventory_pattern"
require "./template_lookup_recursion"

module Krikri
  # Ansible's `lookup()` / `query()` / `q()` on the krikri-jinja engine.
  # The built-in lookup types run on the controller here; any other name
  # dispatches to a role-local (or playbook-adjacent) `lookup_plugins/*.py`
  # through the controller's python3. wantlist/errors are Templar's generic
  # options, never passed to a plugin.
  module KrikriJinjaLookups
    alias AnyValue = KrikriJinja::AnyValue

    def self.register : Nil
      {"lookup" => false, "query" => true, "q" => true}.each do |function_name, query_mode|
        KrikriJinja.register_default_function(function_name) do |args, kwargs, ctx|
          raise KrikriJinja::TemplateError.new("#{function_name}() requires a lookup name", 0) if args.empty?
          name = text(args[0]).sub(/^ansible\.(builtin|legacy)\./, "")
          # ansible-core resolves (finds and IMPORTS) the lookup plugin
          # before it templates the lookup terms, so a plugin that cannot
          # load is reported ahead of an undefined term beside it
          # (maxrainer.firewall_generic: `lookup('rules', fw_rules_file)`
          # with fw_rules_file undefined still fails with the `rules`
          # plugin's "failed to load" error - issue #2496).
          if args.any? { |arg| arg.raw.is_a?(KrikriJinja::Undefined) }
            if error = lookup_plugin_load_failure(name, ctx)
              raise error
            end
            # ansible-core fails the lookup argument's undefined name before the
            # plugin runs; the lenient Undefined would otherwise stringify to ""
            # and the plugin would run on an empty (then literal "undefined") term.
            args.each do |arg|
              next unless (undefined = arg.raw.as?(KrikriJinja::Undefined))
              raise KrikriJinja::TemplateError.new(KrikriJinja.undefined_message(undefined), 0, kind: KrikriJinja::ErrorKind::Undefined)
            end
          end
          # ansible-core 2.19 poisons the whole lookup when an Undefined
          # marker reaches it as a kwarg (guidugli.postfix's
          # `lookup('ansible.builtin.vars', item, default=undef()) is
          # defined` probe): the call returns that marker without running
          # the plugin, so the is-defined guard answers False even for a
          # variable that exists. A literal default='x' still finds the var.
          if (poisoned = kwargs.values.find { |kwarg| kwarg.raw.is_a?(KrikriJinja::Undefined) })
            result = poisoned
          else
            result = lookup(name, prepare_lookup_terms(args[1..], ctx), kwargs, ctx, query_mode,
              spelled_name: text(args[0]))
            # ansible-core's _invoke_lookup does ",".join(result) and, on
            # the TypeError that a non-string element raises, returns the
            # result's single element when it holds exactly one - so a
            # plain lookup() (not query(), no wantlist=True) whose list
            # result carries exactly ONE non-string element yields the
            # element itself, not a one-element list (issue #698). A
            # BIGINT_SENTINEL_PREFIX-marked string IS that element's
            # integer too. All-string results still comma-join in the
            # plugin branches above; query()/wantlist keep the list.
            # vars/config/template hand back the VALUE itself (ansible wraps
            # it in a list first), so a one-element list value there must
            # not be unwrapped a second time.
            if !query_mode && !truthy?(kwargs["wantlist"]?) && !name.in?("vars", "config", "template") &&
               (raw = result.raw).is_a?(Array(AnyValue)) && raw.size == 1 &&
               (!(element = raw[0].raw).is_a?(String) || !Krikri.bigint_digits(element).nil?)
              result = raw[0]
            end
            if query_mode && !result.raw.is_a?(KrikriJinja::Undefined) && !result.raw.nil? && !result.raw.is_a?(Array)
              result = AnyValue.new([result])
            end
          end
          result
        end
      end
    end

    private def self.text(value : AnyValue) : String
      case raw = value.raw
      when String                      then raw
      when Nil, KrikriJinja::Undefined then ""
      else                                  KrikriJinja.to_json_any(value).to_s
      end
    end

    # The plugin-facing keyword arguments: Templar consumes wantlist and
    # errors itself, so they never reach a lookup plugin. A None value
    # stays None (csvfile's `default` only answers when it was given).
    private def self.lookup_plugin_kwargs(kwargs : Hash(String, AnyValue)) : Hash(String, String?)
      options = {} of String => String?
      kwargs.each do |key, value|
        next if key.in?("wantlist", "errors")
        options[key] = case raw = value.raw
                       when Nil                    then nil
                       when String                 then raw
                       when KrikriJinja::Undefined then nil
                       else                             text(value)
                       end
      end
      options
    end

    private def self.json(value : AnyValue) : JSON::Any
      KrikriJinja.to_json_any(value)
    end

    private def self.list(value : AnyValue) : Array(AnyValue)
      case raw = value.raw
      when Array then raw
      else            [] of AnyValue
      end
    end

    # One lookup TERM as Python iterates it for together/nested: a list
    # yields its elements, a string one element per CHARACTER, a dict its
    # keys (zip_longest/product take the term itself, never a listified
    # copy). A non-iterable term fails like real instead of silently
    # contributing zero columns (issue #2753).
    private def self.iterable_term(value : AnyValue, plugin : String) : Array(AnyValue)
      case raw = value.raw
      when Array                   then raw
      when KrikriJinja::TupleValue then raw.items
      when String                  then raw.chars.map { |char| AnyValue.new(char.to_s) }
      when Hash                    then raw.keys.map { |key| KrikriJinja.decode_key(key) }
      else
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin '#{plugin}' failed: '#{python_type_name(value)}' object is not iterable"
        )
      end
    end

    # LookupBase._flatten applied to ONE product row: a list/tuple member is
    # spliced into the row, every other member stays an element. Deliberately
    # one level only (unlike the `flattened` lookup's recursive flatten), so
    # a list nested inside a member survives.
    private def self.flatten_product_row(row : Array(AnyValue)) : Array(AnyValue)
      row.flat_map do |item|
        case raw = item.raw
        when Array                   then raw
        when KrikriJinja::TupleValue then raw.items
        else                              [item]
        end
      end
    end

    # One engine-scope list variable as the strings real's fileglob hands
    # path_dwim_relative_stack (ansible_search_path).
    private def self.scope_string_list(ctx : KrikriJinja::Context, name : String) : Array(String)
      raw = ctx[name].raw
      return [] of String unless raw.is_a?(Array(AnyValue))
      raw.compact_map { |entry| entry.raw.as?(String) }
    end

    # The `__name__` of the Python type a term would have: what
    # together/nested's "object is not iterable" TypeError prints.
    private def self.python_type_name(value : AnyValue) : String
      case value.raw
      when String                  then "str"
      when Int64                   then "int"
      when Float64                 then "float"
      when Bool                    then "bool"
      when Nil                     then "NoneType"
      when Array                   then "list"
      when Hash                    then "dict"
      when KrikriJinja::TupleValue then "tuple"
      else                              "object"
      end
    end

    # dict.py interpolates `type(term)` into its not-a-dict error. A
    # lookup term reaches a plugin as one of ansible's lazy containers,
    # so a list term names the concrete lazy class (live-verified vs
    # 2.21.6); scalars keep their plain Python type name.
    private def self.python_type(value : AnyValue) : String
      return "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>" if value.raw.is_a?(Array)
      "<class '#{python_type_name(value)}'>"
    end

    private def self.truthy?(value : AnyValue?) : Bool
      return false unless value
      case raw = value.raw
      when Nil, KrikriJinja::Undefined then false
      when Bool                        then raw
      when String                      then !raw.empty?
      when Int64                       then raw != 0
      when Float64                     then raw != 0.0
      when Array                       then !raw.empty?
      when Hash                        then !raw.empty?
      else                                  true
      end
    end

    private def self.scope_string(ctx : KrikriJinja::Context, name : String) : String?
      value = ctx[name]
      value.raw.as?(String)
    end

    # A lookup plugin's empty result under the generic errors= option:
    # ansible's _invoke_lookup discards the whole run, so query()/wantlist
    # hand back [], and a plain lookup() None.
    private def self.lookup_error_result(query_mode : Bool, kwargs : Hash(String, AnyValue)) : AnyValue
      (query_mode || truthy?(kwargs["wantlist"]?)) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil)
    end

    # An ansible-core config-manager rejection (an invalid option choice)
    # ends real's chain with its own cause stanza: the params stanza keeps
    # only the first sentence and the last one carries the "Valid values
    # are" tail. Same shape as ini's rejected `type` (issue #2748).
    private def self.merge_variables_lookup_error(ex : Krikri::MergeVariablesLookup::Error) : PythonLookupRunner::LookupError
      error = PythonLookupRunner::LookupError.new(
        "The lookup plugin 'community.general.merge_variables' failed: #{ex.message}")
      error.cause_record = "#{ex.message} #{ex.help_text}" if ex.help_text
      error
    end

    # A merge_variables option value as the plugin receives it: this engine's
    # native value, so a list literal is already an array and `none` is Nil.
    private def self.merge_variable_option(value : AnyValue?) : JSON::Any?
      value.try { |option| KrikriJinja.to_json_any(option) }
    end

    # ansible-core's _invoke_lookup result convention, shared by every
    # built-in arm above: a lookup plugin returns a SEQUENCE, one entry per
    # term. query()/wantlist=True hand that sequence back as-is; a plain
    # lookup() comma-joins it and keeps the sequence only when the join
    # raises TypeError (a non-string element) - a one-element sequence then
    # unwraps to that element. Every arm used to look at terms[0] only and
    # return a bare scalar, so `lookup('file', a, b)` read just a and
    # `lookup('env', 'X', wantlist=True)` was not a list at all.
    private def self.lookup_sequence(values : Array(AnyValue), query_mode : Bool, kwargs : Hash(String, AnyValue)) : AnyValue
      return AnyValue.new(values) if query_mode || truthy?(kwargs["wantlist"]?)
      return AnyValue.new([] of AnyValue) if values.empty?
      joinable = values.all? do |value|
        (raw = value.raw).is_a?(String) && Krikri.bigint_digits(raw).nil?
      end
      return AnyValue.new(values.map { |value| value.raw.as(String) }.join(",")) if joinable
      values.size == 1 ? values[0] : AnyValue.new(values)
    end

    # A lookup plugin's BOOLEAN option (`file`'s rstrip/lstrip): a real Bool
    # from the template, or a string through the same conversion table
    # AnsibleModule's bool type applies ('false'/'no'/'0'/'off' turn it
    # off). An absent/unparseable value keeps the option's own default.
    private def self.kwarg_bool(kwargs : Hash(String, AnyValue), key : String, default : Bool) : Bool
      value = kwargs[key]?
      return default unless value
      case raw = value.raw
      when Bool   then raw
      when Nil    then default
      when String then !raw.strip.downcase.in?("false", "no", "0", "off", "")
      else             truthy?(value)
      end
    end

    # Every name visible to the rendering template: its local scopes plus
    # the host's whole variable scope.
    private def self.visible_names(ctx : KrikriJinja::Context) : Array(String)
      names = [] of String
      if host = ctx.host_context.as?(JinjaHostContext)
        names.concat(host.vars.keys)
      end
      ctx.scopes.each { |scope| names.concat(scope.keys) }
      names.uniq
    end

    # Variables a nested template sees: the calling template's local
    # scopes (then the lazy scope through the resolver), plus *extra*.
    private def self.nested_variables(ctx : KrikriJinja::Context,
                                      extra : Hash(String, AnyValue)) : Hash(String, AnyValue)
      variables = {} of String => AnyValue
      ctx.scopes.each { |scope| scope.each { |key, value| variables[key] = value } }
      extra.each { |key, value| variables[key] = value }
      variables
    end

    # Parses a nested template source and emits the hostvars fact
    # deprecation with the FILE as Origin when it reads hostvars (before
    # the render, so a later failure still prints it first).
    private def self.nested_parsed(ctx : KrikriJinja::Context, source : String,
                                   options : KrikriJinja::LexerOptions) : KrikriJinja::Nodes::TemplateNode
      parsed = KrikriJinja::Parser.parse(source, options)
      if source.includes?("hostvars")
        VarSubstitutor.emit_template_hostvars_fact_deprecations(parsed, term_probe_vars(ctx))
      end
      parsed
    end

    private def self.nested_engine(ctx : KrikriJinja::Context, options : KrikriJinja::LexerOptions,
                                   loader : KrikriJinja::Loader?) : KrikriJinja::Engine
      if loader
        KrikriJinja.derive_engine(loader, options, ctx.undefined, ctx.host_context)
      else
        KrikriJinja.default_engine
      end
    end

    # Renders a nested template string against the calling template's own
    # variables (its local scopes, then the lazy scope), plus *extra*.
    private def self.render_nested(ctx : KrikriJinja::Context, source : String,
                                   extra : Hash(String, AnyValue) = {} of String => AnyValue,
                                   loader : KrikriJinja::Loader? = nil) : String
      variables = nested_variables(ctx, extra)
      options = KrikriJinja::LexerOptions.new(trim_blocks: true)
      parsed = nested_parsed(ctx, source, options)
      nested_engine(ctx, options, loader).render_parsed(
        parsed, variables, resolver: ctx.resolver, undefined: ctx.undefined, host_context: ctx.host_context
      )
    end

    # Like #render_nested, but keeps the render's NATIVE value when it
    # emitted exactly one `{{ }}` chunk with no literal text (Ansible's
    # native_concat rule, via the engine's render_parsed_value): a lookup
    # of `{% set x = [1, 2] %}{{ x }}` returns the list, not its text.
    private def self.render_nested_result(ctx : KrikriJinja::Context, source : String,
                                          extra : Hash(String, AnyValue) = {} of String => AnyValue,
                                          loader : KrikriJinja::Loader? = nil) : AnyValue
      variables = nested_variables(ctx, extra)
      options = KrikriJinja::LexerOptions.new(trim_blocks: true)
      parsed = nested_parsed(ctx, source, options)
      engine = nested_engine(ctx, options, loader)
      # render_parsed_value captures chunks AFTER the engine finalize runs,
      # and ansible's finalize maps a native None to the empty string - so a
      # whole-template `{{ none }}` came back as "" (debug then printed an
      # empty msg) where real's template lookup returns None (debug prints
      # `{}`). Record the pre-finalize chunk values too; a single None chunk
      # whose finalized text is "" is returned natively.
      pre_chunks = [] of KrikriJinja::AnyValue
      original_finalize = engine.finalize
      engine.finalize = ->(value : KrikriJinja::AnyValue) {
        pre_chunks << value
        original_finalize ? original_finalize.call(value) : value
      }
      result = engine.render_parsed_value(
        parsed, variables, resolver: ctx.resolver, undefined: ctx.undefined, host_context: ctx.host_context
      )
      if result.raw.is_a?(String) && result.raw == "" && pre_chunks.size == 1 && pre_chunks[0].raw.nil?
        return pre_chunks[0]
      end
      result
    end

    # Ansible's template lookup search path (plugins/lookup/template.py):
    # the looked-up file's own directory first, then each
    # ansible_search_path entry as `<p>/templates` and `<p>`. The default
    # shared engine has no loader, so a template lookup using
    # include/extends/import rendered an empty result instead of the file
    # (WS-038/040/042/043/045/046).
    private def self.template_lookup_loader(ctx : KrikriJinja::Context, resolved_path : String) : KrikriJinja::Loader
      paths = [File.dirname(File.expand_path(resolved_path))]
      if entries = term_probe_vars(ctx)["ansible_search_path"]?.try(&.as_a?)
        entries.each do |entry|
          if dir = entry.as_s?
            paths << File.join(dir, "templates")
            paths << dir
          end
        end
      end
      TemplateSearchPathLoader.new(paths)
    end

    # Ansible's listify_lookup_plugin_terms: every lookup TERM that is a
    # string carrying Jinja markers (`'{{ var }}'` - the "double-templated"
    # idiom rhaamo.snmpd's own `query('flattened',
    # '{{ snmpd_debian_packages }}')` uses, round 5460199) is itself
    # templated before the plugin ever sees it (ansible-core emits a
    # deprecation warning steering authors to inline expressions, but
    # still resolves it). The engine previously handed the plugin the
    # LITERAL unrendered text, so flattened saw one string item
    # `{{ snmpd_debian_packages }}` instead of the three packages. The
    # rendered value recovers its native type (a list variable flattens
    # as a real list, not one repr string).
    private def self.prepare_lookup_terms(terms : Array(AnyValue), ctx : KrikriJinja::Context) : Array(AnyValue)
      terms.map { |term| prepare_lookup_term(term, ctx) }
    end

    # One lookup TERM: a string carrying markers is the double-templated
    # constant above, and a container of them is the same rule applied to
    # every leaf (LookupTerms#deep_render - ansible's templating of a term
    # recurses into containers, see that module for the live divergence).
    private def self.prepare_lookup_term(term : AnyValue, ctx : KrikriJinja::Context) : AnyValue
      raw = term.raw
      if raw.is_a?(String)
        return term unless LookupTerms.templated_leaf?(raw)
        prepare_lookup_term_string(raw, ctx)
      elsif LookupTerms.templated_leaves?(term)
        LookupTerms.deep_render(term) { |leaf| prepare_lookup_term_string(leaf, ctx) }
      else
        term
      end
    end

    private def self.prepare_lookup_term_string(raw : String, ctx : KrikriJinja::Context) : AnyValue
      # Host-derived text (register results, !unsafe scalars, anything
      # the taint registry tracks) is verbatim DATA, never template
      # source - the same gate every other re-render path consults. A
      # hostile target's `{{ lookup('pipe', ...) }}`-shaped stdout
      # flowing into a lookup term must print verbatim, not execute.
      return AnyValue.new(raw) if UnsafeValues.verbatim?(raw)
      # ALLOW_EMBEDDED_TEMPLATES off: real skips _trust_jinja_constants
      # entirely, so the term reaches the plugin as the constant it is -
      # no re-render, no warning (issue #2948).
      return AnyValue.new(raw) unless AnsibleConfig.embedded_templates_enabled?
      # Same ansible-core 2.19 "Jinja constant strings should not contain
      # embedded templates" warning the hand-rolled lookup dispatch emits
      # for its own re-render of such a term: this is the native-typed
      # whole-span route (set_fact values, debug msg containers), where
      # the same double-templated lookup constant renders HERE instead -
      # leaving that route silent would warn for one idiom shape and not
      # another. Only with a task param registered on the current fiber
      # (no task context, no warning), and before the render, matching
      # where _trust_jinja_constants warns.
      VariableSubstitutor::ExpressionEvaluator.emit_jinja_const_template_warning if raw.includes?("{{")
      # Ansible re-renders the constant under its strict-undefined
      # environment, so an undefined variable inside the term fails the
      # templating ("'ssh_key' is undefined" -> wrapped by the task-arg
      # finalization with the param it failed on) instead of the term
      # degrading to ""/the raw literal and the lookup plugin receiving
      # an empty argument. The lenient render_nested below cannot detect
      # this, so the same strict-undefined probe the hand-rolled lookup
      # dispatch runs for its own re-render answers it - nil when the
      # constant consumes no undefined value (a defined variable, a
      # `| default(...)` guard). Skipped when the constant itself carries
      # a lookup/query call: the probe's strict render would EXECUTE it
      # and the real render below would execute it again.
      if !raw.includes?("lookup(") && !raw.includes?("query(") &&
         (message = VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(raw, term_probe_vars(ctx)))
        raise KrikriJinja::TemplateError.new(message, 0, kind: KrikriJinja::ErrorKind::Undefined)
      end
      rendered = begin
        render_nested(ctx, raw)
      rescue ex : KrikriJinja::TemplateError
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(ex, raw)
          raise Krikri::PythonLookupRunner::LookupError.new(wrapped.message || "")
        end
        raw
      rescue
        raw
      end
      KrikriJinja.from_json_any(Krikri.parse_json_or_python_literal(rendered))
    end

    # The strict-undefined probe's variable scope for a lookup-term
    # constant: the calling template's own local scopes layered over the
    # host's whole variable scope - the same order render_nested resolves
    # names in, so a local scope shadowing a host variable is not
    # misreported as undefined. #all_vars, not #vars: a name the render left
    # unprepared for laziness (issue #2945) is still a defined variable the
    # looked-up file may read, and probing without it would call the file's
    # read undefined where real renders the value.
    private def self.term_probe_vars(ctx : KrikriJinja::Context) : Hash(String, JSON::Any)
      vars = {} of String => JSON::Any
      if host = ctx.host_context.as?(JinjaHostContext)
        vars.merge!(host.all_vars)
      end
      ctx.scopes.each do |scope|
        scope.each { |key, value| vars[key] = KrikriJinja.to_json_any(value) }
      end
      vars
    end

    private def self.lookup(name : String, terms : Array(AnyValue), kwargs : Hash(String, AnyValue),
                            ctx : KrikriJinja::Context, query_mode : Bool = false,
                            spelled_name : String? = nil) : AnyValue
      first = terms[0]? || AnyValue.new(nil)
      role_path = scope_string(ctx, "role_path")
      case name
      when "env"
        # ansible's env plugin runs once per TERM (`term.split()[0]`, so a
        # term with trailing words still names the first word), and its
        # sequence of values is what lookup()/query() then act on.
        default = kwargs["default"]?
        values = terms.map do |term|
          var_name = text(term).split(' ', remove_empty: true).first? || ""
          if var_name.empty?
            AnyValue.new("")
          elsif (value = ENV[var_name]?)
            AnyValue.new(value)
          else
            # ansible's env lookup falls back to its `default=` option for a
            # missing variable (`lookup('env', 'X', default='fallback')`
            # renders "fallback", live-verified vs 2.19.11); the
            # `default=undef()` shape never reaches here - the poisoned-kwarg
            # check above already turned the whole lookup undefined.
            default && !default.raw.nil? ? default : AnyValue.new("")
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "config"
        names = terms.map { |term| text(term) }.reject { |term| term.empty? || term.downcase.starts_with?("wantlist=") }
        # The `key=value` kwargs (plugin_type/plugin_name for the config
        # lookup's plugin-scoped options) ride along so pathspec options and
        # plugin options resolve with ansible's own TYPE casting (a real
        # JSON list for DEFAULT_ROLES_PATH, not the colon-joined string).
        plugin_kwargs = {} of String => String
        kwargs.each { |kw_name, kw_value| plugin_kwargs[kw_name] = text(kw_value) }
        values = names.map { |config_name| KrikriJinja.from_json_any(LookupPlugins.ansible_config_typed_value(config_name, plugin_kwargs)) }
        if names.size > 1 || truthy?(kwargs["wantlist"]?) || terms.any? { |term| text(term).downcase.starts_with?("wantlist=true") }
          AnyValue.new(values)
        else
          values[0]? || AnyValue.new("")
        end
      when "vars"
        # vars runs once per TERM. A name nothing defines is the plugin's
        # own undefined error ("No variable named 'x' was found.") unless
        # `default=` was given, in which case that value is used instead.
        default = kwargs["default"]?
        values = [] of AnyValue
        terms.each do |term|
          var_name = text(term)
          if var_name.empty?
            values << AnyValue.new(nil)
            next
          end
          value = ctx[var_name]
          if value.raw.is_a?(KrikriJinja::Undefined)
            if default
              values << default
            else
              # ansible's vars plugin hands back an UNDEFINED carrying this
              # hint, not an immediate raise: `| default(...)` and
              # `is defined` consume it (both verified against 2.21.6),
              # while any unguarded render fails with the hint text.
              undefined = KrikriJinja::StrictUndefined.new(var_name, chainable: true)
              undefined.hint = "No variable named '#{var_name}' was found."
              values << AnyValue.new(undefined)
            end
          else
            values << value
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "fileglob"
        # fileglob.py returns the existing files matching each pattern,
        # concatenated, and an empty list when none match (never an
        # error). Resolution follows the term's shape: a term carrying a
        # directory component dwims that dirname to the FIRST existing
        # directory on the task's search stack and globs only there,
        # while a bare filename walks ansible_search_path's
        # `<p>/files/<term>` then `<p>/<term>` and stops at the first
        # root with a match (FileglobResolver holds the shared rule).
        # Without this arm an engine-side lookup (every .j2 template)
        # fell through to python_lookup and failed "The lookup plugin
        # 'fileglob' was not found." (issue #2749).
        values = [] of AnyValue
        search_path = scope_string_list(ctx, "ansible_search_path")
        basedir = scope_string(ctx, "playbook_dir") || Dir.current
        terms.each do |term|
          FileglobResolver.matches(text(term), search_path, role_path, basedir).each do |path|
            values << AnyValue.new(path)
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "file"
        # Ansible's file lookup RAISES when the file cannot be found or
        # read ("Unable to access the file '<path>': File not found. Use
        # -vvvvv to see paths searched."), failing the task's arg
        # finalization - the hand-rolled evaluator's own lookup_file
        # (lookups/lookup_file.cr) has raised that way since its
        # "undefined"-sentinel regression (issue #294), but this
        # engine-side copy silently returned None, and a var whose value
        # is itself a template reaches ONLY this copy (recursive
        # re-templating), so russia9.initial_server_setup's
        # `key: "{{ ssh_key }}"` with ssh_key holding
        # `lookup('file', ...id_ecdsa.pub)` of a file the controller
        # lacks rendered null and the task SUCCEEDED where real ansible
        # fails the play (issue #829). Under the generic errors= option,
        # warn warns and carries on and ignore just carries on, both
        # returning an empty result; only strict, the default, fails - the
        # same split the template lookup below makes. The message keeps the
        # term AS GIVEN (ansible prints the un-expanded
        # '~/.ssh/id_ecdsa.pub' shape), like the template raise below.
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        values = [] of AnyValue
        terms.each do |term|
          if term.raw.nil?
            ResultDisplay.emit_display_warning(
              "Invalid request to find a file that matches a \"null\" value"
            )
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'file' failed: Unable to access the file None: File not found. Use -vvvvv to see paths searched."
            )
          end
          path = text(term)
          resolved = LookupPlugins.resolve_lookup_path(path, role_path)
          if (content = (File.read(resolved) rescue nil))
            # Ansible's file lookup declares `rstrip` (default True) and
            # `lstrip` (default False) and applies them to the decoded text,
            # so the default answer strips ALL trailing whitespace, not just
            # one newline (`chomp` left the rest, diverging for any file
            # ending in a blank line or trailing spaces).
            content = content.lstrip if kwarg_bool(kwargs, "lstrip", false)
            content = content.rstrip if kwarg_bool(kwargs, "rstrip", true)
            values << AnyValue.new(content)
            next
          end
          if errors_option == "warn"
            ResultDisplay.emit_display_warning(
              "An error occurred while running the lookup plugin 'file': Unable to access the file '#{path}': File not found. Use -vvvvv to see paths searched."
            )
            return lookup_error_result(query_mode, kwargs)
          end
          return lookup_error_result(query_mode, kwargs) if errors_option == "ignore"
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'file' failed: Unable to access the file '#{path}': File not found. Use -vvvvv to see paths searched."
          )
        end
        lookup_sequence(values, query_mode, kwargs)
      when "pipe"
        # Both pipe.py and lines.py run once per term and RAISE on a
        # non-zero exit code ("lookup_plugin.<name>(<cmd>) returned <rc>"),
        # failing the task. The generic errors= option goes on with an
        # empty result (warn warns first) - the same split the file case
        # above makes.
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        values = [] of AnyValue
        terms.each do |term|
          command = text(term)
          output = IO::Memory.new
          status = Process.run("/bin/sh", ["-c", command], output: output, error: Process::Redirect::Close) rescue nil
          unless status.try(&.success?)
            rc = status.try(&.exit_code) || 1
            if errors_option == "warn"
              ResultDisplay.emit_display_warning(
                "An error occurred while running the lookup plugin 'pipe': lookup_plugin.pipe(#{command}) returned #{rc}"
              )
              return lookup_error_result(query_mode, kwargs)
            end
            return lookup_error_result(query_mode, kwargs) if errors_option == "ignore"
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'pipe' failed: lookup_plugin.pipe(#{command}) returned #{rc}"
            )
          end
          # ansible's pipe.py appends `to_text(stdout).rstrip()`, so ALL
          # trailing whitespace goes, not just one newline (`chomp` left
          # "x\n" for printf "x\n\n", where ansible yields "x").
          values << AnyValue.new(output.to_s.rstrip)
        end
        lookup_sequence(values, query_mode, kwargs)
      when "lines"
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        lines = [] of AnyValue
        terms.each do |term|
          command = text(term)
          output = IO::Memory.new
          status = Process.run("/bin/sh", ["-c", command], output: output, error: Process::Redirect::Close) rescue nil
          unless status.try(&.success?)
            rc = status.try(&.exit_code) || 1
            if errors_option == "warn"
              ResultDisplay.emit_display_warning(
                "An error occurred while running the lookup plugin 'lines': lookup_plugin.lines(#{command}) returned #{rc}"
              )
              return lookup_error_result(query_mode, kwargs)
            end
            return lookup_error_result(query_mode, kwargs) if errors_option == "ignore"
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'lines' failed: lookup_plugin.lines(#{command}) returned #{rc}"
            )
          end
          # lines.py returns `[to_text(l) for l in stdout.splitlines()]`:
          # interior blank lines stay as "" entries (only the final line
          # terminator is dropped), so rejecting empties lost real output.
          Krikri::PluginHelpers::AnsibleSplitlines.split(output.to_s).each { |line| lines << AnyValue.new(line) }
        end
        lookup_sequence(lines, query_mode, kwargs)
      when "template"
        # Ansible names the template lookup's deprecated options once,
        # before the plugin's own per-term loop runs.
        ResultDisplay.emit_template_lookup_option_deprecations(kwargs.keys)
        values = [] of AnyValue
        terms.each do |term|
          rendered = lookup_template(ctx, text(term), kwargs, role_path)
          raw = rendered.raw
          # lookup_template returns nil/[] for the generic errors= modes'
          # not-found outcome; the plugin's whole run is discarded there,
          # so no earlier term's result survives either.
          return lookup_error_result(query_mode, kwargs) if raw.nil? || (raw.is_a?(Array) && raw.empty?)
          values << rendered
        end
        lookup_sequence(values, query_mode, kwargs)
      when "password"
        # kwargs= are the plugin's own options (chars/length/encrypt/...);
        # they apply to every term, and a term's embedded key=value pairs
        # override them.
        password_kwargs = {} of String => JSON::Any
        kwargs.each { |key, value| password_kwargs[key] = KrikriJinja.to_json_any(value) }
        values = terms.map do |term|
          begin
            AnyValue.new(LookupPlugins.password_lookup(text(term), role_path, password_kwargs))
          rescue ex : LookupPlugins::PasswordLookupError
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'password' failed: #{ex.message}"
            )
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "unvault"
        # unvault.py only reads the controller-side file and hands back its
        # text; a file that is not vault-armored needs no secret at all
        # (issue #2861). Requiring a password up front made a plain file
        # yield nothing, where real renders `plain\n` verbatim.
        password = Krikri::Vault.password
        values = terms.map do |term|
          path = text(term)
          begin
            content = File.read(LookupPlugins.resolve_lookup_path(path, role_path))
            if Krikri::Vault.encrypted?(content)
              password ? AnyValue.new(Krikri::Vault.decrypt(content, password)) : AnyValue.new(nil)
            else
              AnyValue.new(content)
            end
          rescue
            AnyValue.new(nil)
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "dict"
        # dict.py extends one {key:, value:} entry per top-level key of
        # EVERY term and fails a term that is not a Mapping as a task
        # failure ("the 'dict' lookup plugin expects a dictionary, got
        # 'x' of type <class 'str'>"). This arm used to read terms[0]
        # only and treat a non-dict as an empty dict, so
        # `lookup('dict', 'x')` answered [] and succeeded where real
        # fails (issue #2752).
        rows = [] of AnyValue
        terms.each do |term|
          hash = term.raw.as?(Hash(String, AnyValue))
          unless hash
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin '#{spelled_name || name}' failed: the 'dict' lookup plugin expects a dictionary, got '#{KrikriJinja.stringify(term)}' of type #{python_type(term)})"
            )
          end
          hash.each do |key, value|
            rows << AnyValue.new({"key" => KrikriJinja.decode_key(key), "value" => value})
          end
        end
        AnyValue.new(rows)
      when "list"
        # list/items/flattened/varnames are the list-producing lookups:
        # their result goes through the same _invoke_lookup convention as
        # every plugin (comma-join for lookup(), list for query()).
        lookup_sequence(terms, query_mode, kwargs)
      when "items"
        lookup_sequence(terms.flat_map { |term| term.raw.is_a?(Array) ? list(term) : [term] }, query_mode, kwargs)
      when "flattened"
        items = flatten(terms)
        # query() is Ansible's list-forcing sibling: the plugin's own
        # scalar comma-join is lookup()-only, so a `query('flattened', ...)`
        # result must stay the real flattened list (previously the
        # comma-joined STRING came back and the register wrapper wrapped
        # it into a one-element list - `query('flattened', pkg_list)`
        # yielded `["a,b"]`). ansible-core's _invoke_lookup joins with
        # ",".join and returns the sequence AS-IS when that raises
        # TypeError - only an all-string result comma-joins; one
        # non-string element (an Int64, or a BIGINT_SENTINEL_PREFIX-marked
        # string, which IS an integer too wide for Int64 - issue #695)
        # keeps the real list. Joining a marked string used to leak the
        # marker into the rendered text.
        list_form = query_mode || truthy?(kwargs["wantlist"]?) ||
                    items.any? do |item|
                      (raw = item.raw).is_a?(String) ? !Krikri.bigint_digits(raw).nil? : true
                    end
        list_form ? AnyValue.new(items) : AnyValue.new(items.map { |item| item.raw.as(String) }.join(","))
      when "together"
        # together.py hands each TERM straight to zip_longest, so a term
        # is iterated as Python iterates it: a list element-wise, a
        # string one element per CHARACTER, a dict its keys. `list(term)`
        # collapsed every non-list term to zero columns, so
        # `query('together','x','y')` came back [] where real answers
        # [["x","y"]] (issue #2753).
        #
        # Every zip row then goes through LookupBase._flatten, which
        # splices a list/tuple member into the row: `together([['a','b'],
        # [1]])` is real's `[["a","b"],[1]]`, not `[[["a","b"]],[[1]]]`
        # (issue #2863).
        arrays = terms.map { |term| iterable_term(term, "together") }
        size = arrays.max_of?(&.size) || 0
        rows = (0...size).map { |i| arrays.map { |array| array[i]? || AnyValue.new(nil) } }
        AnyValue.new(rows.map { |row| AnyValue.new(flatten_product_row(row)) })
      when "nested"
        rows = terms.map { |term| iterable_term(term, "nested") }.reduce([[] of AnyValue]) do |acc, array|
          acc.flat_map { |row| array.map { |item| row + [item] } }
        end
        # Same per-row LookupBase._flatten as together above: real's
        # `nested([[1,2],[3]], ['a'])` is `[[1,2,"a"],[3,"a"]]`
        # (issue #2863).
        AnyValue.new(rows.map { |row| AnyValue.new(flatten_product_row(row)) })
      when "cartesian"
        lookup_cartesian(terms)
      when "varnames"
        patterns = terms.compact_map { |term| VariableSubstitutor::FilterEngine.cached_regex(text(term)) rescue nil }
        names = visible_names(ctx).select { |var_name| patterns.any?(&.matches?(var_name)) }.map { |var_name| AnyValue.new(var_name) }
        lookup_sequence(names, query_mode, kwargs)
      when "indexed_items"
        AnyValue.new(list(first).map_with_index { |item, i| AnyValue.new([AnyValue.new(i.to_i64), item]) })
      when "random_choice"
        # random_choice.py returns `[secrets.choice(terms)]`: ONE whole
        # TERM out of the term list, never an element of a flattened
        # one, so a list term is a single choice -
        # query('random_choice', ['one','two']) is [["one","two"]]. This
        # arm flat_mapped the terms and sampled one of their ELEMENTS
        # (issue #2754). An empty term list comes back as the empty
        # sequence, which a plain lookup() renders as [] (verified vs
        # 2.21.6).
        terms.empty? ? AnyValue.new([] of AnyValue) : lookup_sequence([terms.sample], query_mode, kwargs)
      when "community.general.random_string"
        # Only the FQCN spelling resolves community.general's random_string
        # in real - a bare `random_string` is "The lookup plugin
        # 'random_string' was not found." (issue #2762), so the bare name
        # must fall through to python_lookup's not-found failure. The pinned
        # release (12.5.0) ignores positional terms and generates from the
        # keyword options alone.
        opts = kwargs.compact_map { |key, value| {key, text(value)} }.to_h
        begin
          AnyValue.new(Krikri::LookupPlugins.random_string_generate(opts))
        rescue ex : Krikri::LookupPlugins::RandomStringError
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'community.general.random_string' failed: #{ex.message}"
          )
        end
      when "community.general.merge_variables"
        # FQCN-only for the same reason as random_string (issue #2763). The
        # plugin returns ONE element (the merge result, or None when nothing
        # matched and no initial_value was given), so query() keeps [result]
        # and a plain lookup() unwraps it.
        patterns = terms.map { |term| text(term) }
        # Ansible validates every option before running the plugin, so this
        # happens even when there is no term (issue #2799).
        options = begin
          Krikri::MergeVariablesLookup.build_options(
            merge_variable_option(kwargs["pattern_type"]?),
            merge_variable_option(kwargs["override"]?),
            merge_variable_option(kwargs["groups"]?),
            merge_variable_option(kwargs["dict_merge"]?),
            merge_variable_option(kwargs["list_merge"]?),
            merge_variable_option(kwargs["type_conflict_merge"]?),
            merge_variable_option(kwargs["default_merge"]?),
            merge_variable_option(kwargs["list_transformations"]?))
        rescue ex : Krikri::MergeVariablesLookup::Error
          raise merge_variables_lookup_error(ex)
        end
        # The plugin loops over its terms and returns [] for an empty list
        # (real 12.5.0 has no required-term check).
        return AnyValue.new([] of AnyValue) if patterns.empty?
        initial = kwargs["initial_value"]?.try { |value| KrikriJinja.to_json_any(value) }
        merged = begin
          Krikri::MergeVariablesLookup.evaluate(term_probe_vars(ctx), patterns, initial, options,
            ->(warning : String) { ResultDisplay.emit_display_warning(warning) })
        rescue ex : Krikri::MergeVariablesLookup::Error
          raise merge_variables_lookup_error(ex)
        end
        AnyValue.new([merged ? KrikriJinja.from_json_any(merged) : AnyValue.new(nil)])
      when "subelements"
        # The term shapes, error wording and the pop-the-subkey-out rows all
        # come from Krikri::SubelementsLookup, shared with the hand-rolled
        # evaluator. A missing subkey fails the lookup (with skip_missing
        # only via the third-term dict), where this arm used to contribute
        # zero rows silently.
        begin
          rows = Krikri::SubelementsLookup.evaluate(terms.map { |term| KrikriJinja.to_json_any(term) })
        rescue ex : Krikri::SubelementsLookup::Error
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'subelements' failed: #{ex.message}"
          )
        end
        lookup_sequence(rows.map { |row| KrikriJinja.from_json_any(row) }, query_mode, kwargs)
      when "url"
        # split_lines=False (Ansible's own url lookup option) returns the
        # WHOLE response body as one untouched string - diodonfrost.
        # puppet_agent feeds a PGP key through it into apt_key, and the
        # default stripped/comma-joined line handling breaks the armor.
        # Ansible's url lookup declares split_lines as type: bool, whose
        # conversion also maps the string forms ('false'/'no'/'0') to
        # false - the same table the hand-rolled path matches below.
        split_lines = case raw = kwargs["split_lines"]?.try(&.raw)
                      when String then !raw.downcase.in?("false", "no", "0", "off", "")
                      when Nil    then true
                      else             truthy?(kwargs["split_lines"]?)
                      end
        # The plugin returns one entry per line - for EVERY term, so the
        # per-term line lists are concatenated before the generic
        # lookup()/query() convention applies (a query() used to come back
        # as the comma-joined STRING wrapped in a one-element list).
        lines = [] of String
        terms.each do |term|
          found = LookupPlugins.fetch_url_lines(text(term), split_lines: split_lines)
          return AnyValue.new(nil) if found.nil?
          lines.concat(found)
        end
        lookup_sequence(lines.map { |line| AnyValue.new(line) }, query_mode, kwargs)
      when "first_found"
        # The plugin hands back a one-element LIST; lookup()/query() then
        # _invoke_lookup it, so wantlist=True and query() keep that list
        # (`['/abs/path']`) while a plain lookup() comma-joins it to the
        # bare path. Returning the path itself ignored wantlist and made
        # query() wrap the scalar as a JSON string (issue #2862).
        found = lookup_first_found(ctx, first, kwargs, role_path, spelled_name)
        return found if found.raw.is_a?(Array)
        lookup_sequence([found], query_mode, kwargs)
      when "sequence"
        # A list of strings: a plain lookup() comma-joins it, query()/
        # wantlist=True keep the list.
        lookup_sequence(LookupPlugins.sequence_lookup(text(first)).map { |value| AnyValue.new(value) },
          query_mode, kwargs)
      when "csvfile"
        # One value per TERM (the plugin concatenates its results), TAB
        # delimited by default, with the shared plugin's own errors.
        values = LookupPlugins.csvfile_lookup(
          terms.map { |term| text(term) }, lookup_plugin_kwargs(kwargs), role_path)
        lookup_sequence(values.map { |value| AnyValue.new(value) }, query_mode, kwargs)
      when "ini"
        # Every term contributes the option's value; configparser
        # semantics and the plugin's own error texts live in the shared
        # module.
        values = LookupPlugins.ini_lookup(
          terms.map { |term| text(term) }, lookup_plugin_kwargs(kwargs), role_path)
        lookup_sequence(
          values.map { |value| value.nil? ? AnyValue.new(nil) : AnyValue.new(value) },
          query_mode, kwargs)
      when "inventory_hostnames"
        # inventory_hostnames over the `groups` magic var - the same
        # throwaway-InventoryManager plugin the hand-rolled evaluator
        # implements for direct `{{ lookup('inventory_hostnames', ...) }}`
        # text, on shared InventoryPatterns machinery. This arm is what
        # every legacy `with_inventory_hostnames:` loop source actually
        # rides: TaskExecutor#resolve_loop_lookup evaluates the source as
        # `query('inventory_hostnames', term, wantlist=True)` HERE, so
        # without the arm such loops fell through to python_lookup and
        # failed with "lookup plugin (inventory_hostnames) not found"
        # (and the false-block skip path degraded them to one bare
        # skipping line instead of per-item lines).
        # variables['groups'] is in every real task's context; absent
        # here, the real plugin's throwaway manager is empty, so matching
        # means an empty result (+ its own unmatched-pattern warning),
        # never a failure.
        groups = ctx.host_context.as?(JinjaHostContext)
          .try(&.vars["groups"]?.try(&.as_h?)) || {} of String => JSON::Any
        hosts = InventoryPatterns.pattern_hosts(
          flatten(terms).map { |term| text(term) },
          InventoryPatterns.groups_from_vars(groups)
        )
        # query() is Ansible's list-forcing sibling, and a SCALAR lookup()
        # of an EMPTY match renders [] (a real empty list), not "" - the
        # exact convention the hand-rolled lookup_inventory_hostnames
        # already pins (verified vs ansible-core 2.19.4).
        list_form = query_mode || truthy?(kwargs["wantlist"]?) || hosts.empty?
        list_form ? AnyValue.new(hosts.map { |host| AnyValue.new(host) }) : AnyValue.new(hosts.join(","))
      when "aws_secret", "amazon.aws.aws_secret"
        lookup_aws_secret(name, terms, kwargs, query_mode)
      when "onepassword", "community.general.onepassword"
        lookup_onepassword(spelled_name || name, terms, kwargs, query_mode)
      else
        python_lookup(name, terms, kwargs, ctx, query_mode)
      end
    end

    # amazon.aws.aws_secret - natively implemented (see AwsSecretLookup for
    # why: the collection is deliberately supported and the lookup runs on
    # the controller, where the PythonLookupRunner cannot reach installed
    # collections' plugins). The helper raises the plugin's own message;
    # the generic wrapper prefix and hard-failure here match real
    # ("The lookup plugin '<name as spelled>' failed: Failed to find secret
    # x (ResourceNotFound)", live-verified vs amazon.aws 10.1.1) - the same
    # convention lookup_template's not-found raise rides.
    private def self.lookup_aws_secret(name : String, terms : Array(AnyValue),
                                       kwargs : Hash(String, AnyValue), query_mode : Bool) : AnyValue
      options = {} of String => String
      kwargs.each do |key, value|
        next if key.downcase.in?("wantlist", "errors")
        options[key] = aws_secret_text(value)
      end
      term_values = flatten(terms).map { |term| aws_secret_text(term) }
      begin
        result = Krikri::AwsSecretLookup.run(term_values, options,
          warning_sink: ->(warning : String) { ResultDisplay.emit_display_warning(warning) })
      rescue ex : Krikri::AwsSecretLookup::Error
        raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' failed: #{ex.message}")
      end
      converted = KrikriJinja.from_json_any(JSON::Any.new(result))
      # Same list-form convention as python_lookup's own dispatch: a
      # list-shaped result is comma-joined into a scalar only for a plain
      # lookup() that got something - query()/wantlist=True/an empty result
      # stay a real list.
      items = converted.raw.as?(Array)
      if items.nil? || items.empty? || query_mode || truthy?(kwargs["wantlist"]?)
        return converted
      end
      AnyValue.new(items.map { |item| text(item) }.join(","))
    end

    private def self.aws_secret_text(value : AnyValue) : String
      case raw = value.raw
      when Nil       then ""
      when String    then raw
      when Bool      then raw ? "true" : "false"
      when Int64     then raw.to_s
      when Float64   then raw.to_s
      when JSON::Any then aws_secret_json_text(raw)
      else                KrikriJinja.to_json_any(value).to_s
      end
    end

    private def self.aws_secret_json_text(raw : JSON::Any) : String
      case raw.raw
      when Nil     then ""
      when String  then raw.as_s
      when Bool    then raw.as_bool ? "true" : "false"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      else              raw.to_json
      end
    end

    # community.general.onepassword - natively implemented (same reason
    # as aws_secret above: the collection is deliberately supported and
    # the lookup wraps the `op` CLI on the controller, where
    # PythonLookupRunner cannot reach installed collections' plugins), so
    # the old dispatch fell through to python_lookup and its "was not
    # found" failure - or, through the hand-rolled evaluator's "undefined"
    # sentinel, to a silent success with the literal text (issue #1059).
    # The wrapper prefix carries the name AS SPELLED and the text below it
    # is the plugin's own - including its Python bytes-repr wart on a
    # failed `op` run (live-verified vs ansible-core 2.21 +
    # community.general).
    private def self.lookup_onepassword(name : String, terms : Array(AnyValue),
                                        kwargs : Hash(String, AnyValue), query_mode : Bool) : AnyValue
      options = {} of String => String
      kwargs.each do |key, value|
        next if key.downcase.in?("wantlist", "errors")
        options[key] = aws_secret_text(value)
      end
      term_values = flatten(terms).map { |term| aws_secret_text(term) }
      begin
        result = Krikri::OnePasswordLookup.run(term_values, options)
      rescue ex : Krikri::OnePasswordLookup::Error
        # The generic lookup errors= option swallows a dispatched plugin
        # failure (the same split the file/template arms make): warn warns
        # and carries on, ignore just carries on, both with an empty
        # result - [] under wantlist=True/query(), None otherwise.
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        if errors_option.in?("warn", "ignore")
          if errors_option == "warn"
            ResultDisplay.emit_display_warning(
              "An error occurred while running the lookup plugin '#{name}': #{ex.message}")
          end
          return (query_mode || truthy?(kwargs["wantlist"]?)) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil)
        end
        raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' failed: #{ex.message}")
      end
      converted = KrikriJinja.from_json_any(JSON::Any.new(result))
      # Same list-form convention as python_lookup's own dispatch: a
      # list-shaped result comma-joins for a plain lookup() of strings
      # only - query()/wantlist=True/empty/non-string results stay a real
      # list (issue #695's rule).
      items = converted.raw.as?(Array(AnyValue))
      return converted unless items && !items.empty? && !(query_mode || truthy?(kwargs["wantlist"]?))
      return converted unless items.all? do |item|
                                (raw = item.raw).is_a?(String) && Krikri.bigint_digits(raw).nil?
                              end
      AnyValue.new(items.map { |item| item.raw.as(String) }.join(","))
    end

    private def self.flatten(terms : Array(AnyValue)) : Array(AnyValue)
      terms.flat_map { |term| term.raw.is_a?(Array) ? flatten(list(term)) : [term] }
    end

    private def self.lookup_template(ctx : KrikriJinja::Context, path : String,
                                     kwargs : Hash(String, AnyValue), role_path : String?) : AnyValue
      resolved = LookupPlugins.resolve_template_lookup_path(path, role_path)
      unless File.exists?(resolved)
        # find_file_in_search_path prints this warning for a lookup file
        # the search paths cannot find, for every errors mode
        # (live-verified vs 2.19.11: warn and ignore carry the task
        # past the missing file, strict still fails after the warning).
        ResultDisplay.emit_display_warning(
          "Unable to find '#{path}' in expected paths (use -vvvvv to see paths)"
        )
        # The generic lookup errors= option decides what the missing
        # file does (live-verified 2.19.11 against every mode): only
        # strict, the default, fails the task; warn warns and carries
        # on, ignore just carries on, and both
        # return None ([ ] under wantlist=True), never the raise. The
        # old silent nil matched the lenient modes but masked strict's
        # failure, which is what issue #248's role rode through.
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        if errors_option == "warn"
          ResultDisplay.emit_display_warning(
            "An error occurred while running the lookup plugin 'template': the template file #{path} could not be found for the lookup"
          )
          return truthy?(kwargs["wantlist"]?) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil)
        end
        return truthy?(kwargs["wantlist"]?) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil) if errors_option == "ignore"
        # template.py raises with the term AS GIVEN ("the template file
        # %s could not be found for the lookup" % term, never the
        # search-path-joined candidate: live-verified 2.19.11 for an
        # absolute term outside any role AND a relative one inside one)
        # and the generic wrapper prefixes the message as "The lookup
        # plugin 'template' failed: ..." - the same typed LookupError
        # routing the 'cartesian' raise travels.
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'template' failed: the template file #{path} could not be found for the lookup"
        )
      end
      content = File.read(resolved)
      first_line_end = content.index('\n')
      first_line = first_line_end ? content[0...first_line_end] : content
      if first_line.strip.starts_with?("#jinja2:")
        content = first_line_end ? content[(first_line_end + 1)..] : ""
      end
      extra = kwargs["template_vars"]?.try(&.raw.as?(Hash(String, AnyValue))) || {} of String => AnyValue
      # Ansible's template lookup keeps the template's trailing newlines
      # (live-verified vs ansible-core 2.19.11), so restore whatever the
      # source had beyond the rendered result's own, as lookup_file.cr does.
      # ansible-core 2.19.11 attributes a play_hosts read deprecation
      # raised inside a lookup('template') render to the LOOKUP's template
      # file as Origin (path alone, no line/column), not to the calling
      # task param - registered on the fiber for the render's variable
      # reads to pick up (play_hosts_read_origin).
      # The template lookup's engine is STRICT-undefined (ansible-core
      # 2.21's template.py templates through `_engine.template` with no
      # lenient override), so a file reading a variable nothing defines
      # fails the calling task there - Anthony25.kubernetes-netbox's
      # configmap.yml.j2 reads an undefined
      # `kubernetes_netbox_cors_origin_whitelist` and real ansible stops
      # with "'kubernetes_netbox_cors_origin_whitelist' is undefined"
      # pointing at the template file, while the lenient render below
      # wrote an empty value into the rendered text instead. Same
      # strict-undefined probe the double-templated lookup TERM path
      # (#prepare_lookup_terms) uses; skipped when the template itself
      # carries a lookup/query call, whose strict re-render would
      # execute it twice.
      VarSubstitutor.push_current_template_file(resolved)
      begin
        # Before the strict probe below: real printed the hostvars-mediated
        # fact deprecation even when the render then failed, and the probe
        # raises without rendering.
        VarSubstitutor.emit_template_source_hostvars_fact_deprecations(content, term_probe_vars(ctx))
        if !content.includes?("lookup(") && !content.includes?("query(")
          probe_vars = term_probe_vars(ctx)
          extra.each { |key, value| probe_vars[key] = KrikriJinja.to_json_any(value) }
          if message = VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(content, probe_vars)
            raise TemplateRenderUndefinedError.new(message, resolved)
          end
        end
        result = TemplateLookupRecursion.with_guard { render_nested_result(ctx, content, extra, template_lookup_loader(ctx, resolved)) }
      ensure
        VarSubstitutor.pop_current_template_file
      end
      # A native container/scalar (single output chunk, no literal text -
      # including a {% set %} block's native value) returns as-is; only a
      # string result keeps the source's trailing newlines and the
      # zero-output None collapse.
      rendered = result.raw.as?(String)
      return result unless rendered
      missing = (content.size - content.rstrip('\n').size) - (rendered.size - rendered.rstrip('\n').size)
      rendered += "\n" * missing if !rendered.empty? && missing > 0
      # Ansible's template lookup yields None, not "", when the render
      # produces no output at all (only block tags / comments, or a loop
      # body that never runs - live-verified vs 2.19.x), so a var holding
      # the lookup becomes None where we used to give "" (2 bytes apart in
      # the rendered config: linux-system-roles.logging's rsyslog subrole
      # renders its empty custom_templates list as "None" vs our ""). A
      # source with no block/comment markup, an empty file, or an
      # expression yielding "" still renders "" exactly as Ansible does.
      return AnyValue.new(nil) if VariableSubstitutor::Rerender.zero_output_blank?(content, rendered)
      AnyValue.new(rendered)
    rescue TemplateLookupRecursion::Error
      raise TemplateRenderUndefinedError.new(TemplateLookupRecursion::MESSAGE, resolved.to_s)
    rescue ex : KrikriJinja::TemplateError
      # The template lookup depth guard's error arrives wrapped by the
      # engine's evaluator; it and an engine include/import cycle both
      # carry ansible's recursive-loop wording and belong to the template
      # FILE (the same Origin chain a strict-undefined template miss uses),
      # not to a swallowed nil render.
      if ex.raw_message == TemplateLookupRecursion::MARKER
        raise TemplateRenderUndefinedError.new(TemplateLookupRecursion::MESSAGE, File.expand_path(resolved.to_s))
      end
      if Krikri::VariableSubstitutor::Rerender.recursion_error?(ex)
        raise TemplateRenderUndefinedError.new(ex.raw_message, File.expand_path(resolved.to_s))
      end
      if wrapped = Krikri::EnginePluginArgumentError.from_template_error(ex, content || "")
        raise Krikri::PythonLookupRunner::LookupError.new(wrapped.message || "")
      end
      # A render failure inside the looked-up file that real words itself -
      # a filter plugin's OWN runtime TypeError, or Python's iteration
      # TypeError from `{% for %}`/`{% if ... in %}` over a scalar - is
      # never an AnsibleError real can attach a source position to, so it
      # escapes the template lookup as a bare failure instead of the
      # lenient nil the other render failures degrade to. Anthony25.
      # kubernetes-ampache's configmap.yml.j2 indents a null role default
      # (`kubernetes_ampache_config:` with no value): real stops on the
      # FIRST with_items entry with the filter-plugin wording and no "Task
      # failed:" prefix, while swallowing it here let krikri render the
      # entry as empty text and fail later on an unrelated entry.
      # andrewrothstein.sshd's sshd_config.j2 tests `'Port' in sshd_config`
      # over a null default: real fails the task with "Error rendering
      # template: argument of type 'NoneType' is not iterable"
      # (live-verified vs 2.21.6, issue #2427) where this arm returned nil
      # and the task silently succeeded. The shared wording decides which
      # shapes those are - see Krikri.template_type_error_wording.
      if msg = Krikri.template_type_error_wording(ex.raw_message)
        raise Krikri::PythonLookupRunner::LookupError.new(msg)
      end
      # Any other render failure inside the looked-up file (for example a
      # macro called without a required parameter: "parameter 'b' was not
      # provided") is an unhandled engine TemplateError real lets unwind
      # through the calling task's arg finalization, pointing the innermost
      # cause at the template file. Only recursion errors keep their
      # existing lenient path here (another branch owns surfacing them).
      if template_path = resolved
        raise TemplateLookupRenderError.new(ex.raw_message, File.expand_path(template_path))
      end
      AnyValue.new(nil)
    end

    # `first_found` with a `{files:, paths:, skip:}` term: the first
    # existing file under the (rendered) search paths; no match raises
    # unless skip is set OR the caller passed `errors='ignore'` - the
    # generic lookup errors option (first_found's own `errors:` sub-key
    # aside), which makes Ansible's plugin return None instead of
    # raising. That None matters: `params: "{{ lookup('first_found',
    # params_, errors='ignore') }}"` + `when: params | length > 0`
    # (lotusnoir.apps_consul_exporter, round 5210000) fails on real
    # ansible with "object of type 'NoneType' has no len()", while the
    # old raise here degraded downstream to an empty STRING whose
    # length is 0 - the task silently skipped. An errors= kwarg value
    # other than 'ignore' keeps the raise (Ansible re-raises there).
    private def self.lookup_first_found(ctx : KrikriJinja::Context, term : AnyValue, kwargs : Hash(String, AnyValue), role_path : String?, spelled_name : String? = nil) : AnyValue
      hash = term.raw.as?(Hash(String, AnyValue))
      # first_found accepts three term shapes: the {files:, paths:, skip:}
      # dict, a plain LIST of candidate filenames (recursively flattened by
      # _process_terms) and a single STRING filename. Only the dict was
      # handled here, so `lookup('first_found', ['files/a.txt'])` found
      # nothing and failed where real returns the path (issue #2862).
      files = if hash
                first_found_param(ctx, hash["files"]?) || [] of String
              else
                first_found_files(term)
              end
      paths = (hash ? first_found_param(ctx, hash["paths"]?) : nil) || ["files", "templates", "vars", "."]
      roots = paths.flat_map { |path| LookupPlugins.resolve_first_found_roots(render_nested(ctx, path), role_path) }
      files.each do |file|
        rendered = render_nested(ctx, file)
        # An absolute candidate is its own path - ansible's
        # path_dwim_relative_stack tests it directly instead of joining it
        # under a search root (see ExpressionEvaluator#first_found_candidates,
        # issue #1847).
        candidates = rendered.starts_with?("/") ? [rendered] : roots.map { |root| File.join(root, rendered) }
        candidates.each do |candidate|
          # Real returns unfrackpath(found) - always absolute - so a found
          # path never depends on the caller's cwd spelling (issue #2862:
          # the plain-list term found './files/a.txt' where real reported
          # '<work>/files/a.txt').
          return AnyValue.new(File.expand_path(candidate)) if File.exists?(candidate)
        end
      end
      return AnyValue.new([] of AnyValue) if truthy?(hash.try(&.["skip"]?))
      if (errors_val = kwargs["errors"]?) && text(errors_val).strip.downcase == "ignore"
        return AnyValue.new(nil)
      end
      raise Krikri::FirstFoundLookupError.new(
        "The lookup plugin '#{spelled_name || "first_found"}' failed: No file was found when using first_found."
      )
    end

    private def self.first_found_param(ctx : KrikriJinja::Context, value : AnyValue?) : Array(String)?
      return nil unless value
      case raw = value.raw
      when Array
        raw.map { |item| text(item) }
      when String
        rendered = Krikri.parse_json_or_python_literal(render_nested(ctx, raw))
        (rendered.as_a? || [rendered]).map { |item| item.as_s? || item.to_s }
      end
    end

    # first_found's plain LIST/STRING term form as the candidate filenames
    # real's _process_terms produces: a nested Sequence recurses into its
    # entries (only the dict's `files:` option has a different shape), a
    # string is one candidate.
    private def self.first_found_files(term : AnyValue) : Array(String)
      case raw = term.raw
      when Array
        raw.flat_map { |item| first_found_files(item) }
      when String
        [raw]
      else
        # A term real's _process_terms rejects ("Invalid term supplied").
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'first_found' failed: Invalid term supplied. A string, dict or list is required, not '#{python_type_name(term)}')."
        )
      end
    end

    # The community.general cartesian lookup (see the hand-rolled
    # evaluator's evaluate_lookup_list "cartesian" case for the full
    # semantics): an itertools.product over every argument, a string or
    # other non-iterable argument wrapping as a single-element list, a
    # dict iterating its keys, an empty argument making the whole
    # product empty and zero arguments the plugin's own hard error -
    # live-verified against ansible-core 2.19.11 + community.general
    # 12.5.0 (znerol.ssh_kba, round 5410000).
    private def self.lookup_cartesian(terms : Array(AnyValue)) : AnyValue
      if terms.empty?
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'cartesian' failed: with_cartesian requires at least one element in each list"
        )
      end
      cartesian_lists = terms.map { |term| lookup_cartesian_term(term) }
      cartesian_rows = cartesian_lists.reduce([[] of AnyValue]) do |acc, cartesian_list|
        acc.flat_map do |cartesian_row|
          cartesian_list.flat_map do |item|
            spread = item.raw.as?(Array) || [item]
            [cartesian_row + spread]
          end
        end
      end
      AnyValue.new(cartesian_rows.map { |row| AnyValue.new(row) })
    end

    # One cartesian lookup argument through
    # listify_lookup_plugin_terms: a list iterates as-is, a dict
    # iterates its keys, a string is ITS OWN element (stripped) rather
    # than iterating its characters, and every other scalar wraps as a
    # single-element list.
    private def self.lookup_cartesian_term(term : AnyValue) : Array(AnyValue)
      case raw = term.raw
      when Array
        raw
      when Hash
        raw.keys.map { |key| AnyValue.new(key) }
      when String
        [AnyValue.new(raw.strip)]
      else
        [term]
      end
    end

    # The load failure of the role-local / playbook-adjacent
    # `lookup_plugins/<name>.py` *name* resolves to, for a caller to raise -
    # nil when it resolves to nothing (every name implemented natively
    # above, and every builtin ansible-core itself provides) or imports
    # cleanly, since ansible's loader imports those fine and it is their
    # terms that fail.
    private def self.lookup_plugin_load_failure(name : String, ctx : KrikriJinja::Context) : PythonLookupRunner::LookupUnavailableError?
      return nil if name.empty?
      source = PythonLookupRunner.find_source(name, scope_string(ctx, "role_path"),
        scope_string(ctx, "playbook_dir"))
      return nil unless source
      PythonLookupRunner.load_error(name, source)
    end

    private def self.python_lookup(name : String, terms : Array(AnyValue), kwargs : Hash(String, AnyValue),
                                   ctx : KrikriJinja::Context, query_mode : Bool = false) : AnyValue
      host = ctx.host_context.as?(JinjaHostContext)
      role_path = scope_string(ctx, "role_path")
      playbook_dir = scope_string(ctx, "playbook_dir")
      source = PythonLookupRunner.find_source(name, role_path, playbook_dir)
      # Ansible fails the task the moment a lookup plugin cannot be found
      # ("The lookup plugin 'nope.nope.php_version' was not found." -
      # the plugin loader's own error, before any plugin run or
      # errors= option handling); the old "lookup plugin (name) not
      # found" TemplateError got swallowed by the renderer's
      # give-back-the-text fallback instead of failing. The typed
      # LookupError is what JinjaRenderer#render! re-raises as a hard
      # task failure - same message shape the hand-rolled dispatch
      # raises for the same condition.
      unless source
        if message = PythonLookupRunner.hashi_vault_load_failure(name)
          raise PythonLookupRunner::LookupError.new(message)
        end
      end
      raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' was not found.") unless source

      options = {} of String => JSON::Any
      kwargs.each do |key, value|
        next if key.downcase.in?("wantlist", "errors")
        options[key] = json(value)
      end
      variables = host ? host.lookup_variables : {"omit" => JSON::Any.new(Krikri::OMIT_SENTINEL)}
      outcome = begin
        PythonLookupRunner.call_lookup_result(name, source, terms.map { |term| json(term) }, variables, options)
      rescue ex : PythonLookupRunner::LookupUnavailableError
        return AnyValue.new(nil) if ex.unavailable?
        return AnyValue.new(nil) if kwargs["errors"]?.try { |value| text(value).downcase } == "ignore"
        raise ex
      end
      # ansible's lookup()/query() accept only a Sequence from the plugin
      # (is_sequence excludes str/bytes): anything else raises
      # "returned <class 'X'> instead of <class 'list'>" inside the same
      # try the generic errors= option guards, so warn/ignore carry on
      # with None ([] under wantlist/query) instead of failing the task.
      unless outcome.sequence
        detail = "returned #{outcome.type_repr} instead of <class 'list'>"
        errors_option = kwargs["errors"]?.try { |value| text(value).strip.downcase }
        if errors_option.in?("warn", "ignore")
          if errors_option == "warn"
            ResultDisplay.emit_display_warning(
              "An error occurred while running the lookup plugin '#{name}': #{detail}")
          end
          return (query_mode || truthy?(kwargs["wantlist"]?)) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil)
        end
        raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' failed: #{detail}")
      end
      result = KrikriJinja.from_json_any(outcome.value)
      # Same list-form convention as the hand-rolled evaluator's
      # evaluate_custom_python_lookup: a list-shaped result is
      # comma-joined into a scalar for a plain lookup() - ansible's
      # lookup()/query() distinction (live-verified vs ansible-playbook:
      # lookup() of a plugin returning ['bob','alice'] renders
      # "bob,alice"), while query()/wantlist=True/an empty result stay a
      # real list. Without this a resolved lookup fed the WHOLE list to
      # its consumer (issue #519: ansible_become_user became
      # "['bob']" instead of "bob" and the owning task still failed).
      items = result.raw.as?(Array(AnyValue))
      return result unless items && !items.empty? &&
                           !(query_mode || truthy?(kwargs["wantlist"]?))
      # ansible-core's _invoke_lookup joins with ",".join and returns the
      # sequence AS-IS when that raises TypeError - only an all-string
      # result comma-joins; one non-string element (an Int64, or a
      # BIGINT_SENTINEL_PREFIX-marked string, which IS an integer too
      # wide for Int64 - issue #695) keeps the real list. Joining a
      # marked string used to leak the marker into the rendered text.
      return result unless items.all? do |item|
                             (raw = item.raw).is_a?(String) && Krikri.bigint_digits(raw).nil?
                           end
      AnyValue.new(items.map { |item| item.raw.as(String) }.join(","))
    end
  end
end

Krikri::KrikriJinjaLookups.register
