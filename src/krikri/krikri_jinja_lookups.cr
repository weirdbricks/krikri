require "json"
require "krikri-jinja/krikri_jinja"
require "./ansible_config"
require "./collection_index"
require "./lookups/lookup_terms"
require "./lookups/first_found_support"
require "./lookups/file_parse_lookups"
require "./lookups/fileglob_resolver"
require "./lookups/subelements_lookup"
require "./lookups/merge_variables_lookup"
require "./lookups/lookup_errors_option"
require "./plugin_helpers/ansible_splitlines"
require "./plugin_helpers/template_directives"
require "./plugin_helpers/template_metadata"
require "./template_syntax_error_text"
require "./engine_plugin_argument_error"
require "./lookup_plugins"
require "./aws_secret_lookup"
require "./onepassword_lookup"
require "./python_lookup_runner"
require "./jinja_host_context"
require "./template_search_path_loader"
require "./vault"
require "./jinja_datetime"
require "./plugin_helpers/facts_gatherer"
require "./unsafe_values"
require "./lookup_replay"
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
          if args.empty?
            python_name = function_name == "lookup" ? "_lookup" : "_query"
            raise Krikri::PythonLookupRunner::LookupError.new(
              "Error rendering template: #{python_name}() missing 1 required positional argument: 'plugin_name'"
            )
          end
          name = text(args[0]).sub(/^ansible\.(builtin|legacy)\./, "")
          # ansible-core resolves (finds and IMPORTS) the lookup plugin
          # before it templates the lookup terms, so a plugin that cannot
          # load is reported ahead of an undefined term beside it
          # (issue #2496).
          marker = nil.as(AnyValue?)
          if undefined = args.compact_map { |arg| arg.raw.as?(KrikriJinja::Undefined) }.first?
            if error = lookup_plugin_load_failure(name, ctx)
              raise error
            end
            # An undefined term or name makes the lookup result that undefined
            # value, not an error: default()/is defined rescue it, while
            # consuming it fails naming the original missing name (issue #3576).
            marker = undefined_marker(undefined)
          end
          # ansible-core 2.19 poisons the whole lookup when an Undefined
          # marker reaches it as a kwarg (guidugli.postfix's
          # `lookup('ansible.builtin.vars', item, default=undef()) is
          # defined` probe): the call returns that marker without running
          # the plugin, so the is-defined guard answers False even for a
          # variable that exists. A literal default='x' still finds the var.
          if marker
            result = marker
          elsif (poisoned = kwargs.values.find { |kwarg| kwarg.raw.is_a?(KrikriJinja::Undefined) })
            # ansible-core 2.21.6 (live-verified, issue #3463): the poison
            # only discards the call for a SCALAR lookup(). A query()/q()
            # or wantlist=True call returns the LIST holding the marker -
            # the wantlist wrapping happens inside _invoke_lookup AFTER
            # the poisoned plugin result (the marker) comes back, so the
            # wrapped list is defined:
            # `query('env', 'X', default=undef()) is defined` answers True,
            # `| length` answers 1, and a bare strict render fails with the
            # marker's own hint - the list is defined, its element is not.
            # ...except the `vars` plugin, whose own default= IS its
            # fallback for a missing name: a poisoned default there
            # discards even a wantlist/query call (ansible answers
            # defined=False and fails the bare render even when the
            # named var exists - the plugin never runs).
            result = if (query_mode || truthy?(kwargs["wantlist"]?)) && name != "vars"
                       AnyValue.new([poisoned])
                     else
                       poisoned
                     end
          else
            # The replay wraps the errors= handling, so its warning prints once.
            PythonLookupRunner::LookupError.reset_engine_cause
            EngineErrorStash.clear
            result = begin
              LookupReplay.call(function_name, args, kwargs) do
                terms = prepare_lookup_terms(args[1..], ctx)
                with_lookup_errors(text(args[0]), kwargs, query_mode) do
                  lookup(name, terms, kwargs, ctx, query_mode, spelled_name: text(args[0]))
                end
              end
            rescue ex : PythonLookupRunner::LookupError
              PythonLookupRunner::LookupError.record_engine_cause(ex.cause_record)
              EngineErrorStash.record(ex)
              raise ex
            rescue ex : Krikri::UndefinedVariableError | Krikri::ExpressionFailure
              EngineErrorStash.record(ex)
              raise ex
            end
            # ansible-core's _invoke_lookup does ",".join(result) and, on
            # the TypeError that a non-string element raises, returns the
            # result's single element when it holds exactly one - so a
            # plain lookup() (not query(), no wantlist=True) whose list
            # result carries exactly ONE non-string element yields the
            # element itself, not a one-element list (issue #698). A
            # BIGINT_SENTINEL_PREFIX-marked string IS that element's
            # integer too. All-string results comma-join in the lookup arms;
            # query()/wantlist keep the list. vars/config/template hand back
            # the VALUE itself (ansible wraps it in a list first), so a
            # one-element list value there must not be unwrapped again.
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

    private def self.undefined_marker(undefined : KrikriJinja::Undefined) : AnyValue
      marker = KrikriJinja::StrictUndefined.new(undefined.name, chainable: true)
      marker.hint = undefined.hint if undefined.hint
      AnyValue.new(marker)
    end

    private def self.text(value : AnyValue) : String
      case raw = value.raw
      when String                      then raw
      when Nil, KrikriJinja::Undefined then ""
      else                                  KrikriJinja.to_json_any(value).to_s
      end
    end

    # Python's `term.split()[0]`: the first whitespace-delimited token, using
    # Unicode whitespace like str.split(); nil for an empty/whitespace-only
    # string (which then raises IndexError in the caller).
    private def self.first_whitespace_word(raw : String) : String?
      word = String::Builder.new
      started = false
      raw.each_char do |char|
        if char.whitespace?
          break if started
        else
          started = true
          word << char
        end
      end
      started ? word.to_s : nil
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

    # One lookup TERM as Python iterates it for together/nested: a list
    # yields its elements, a string one element per CHARACTER, a dict its
    # keys (zip_longest/product take the term itself, never a listified
    # copy). A non-iterable term fails like real instead of silently
    # contributing zero columns (issue #2753).
    private def self.iterable_term(value : AnyValue, plugin : String) : Array(AnyValue)
      if items = KrikriJinja.sequence_items(value)
        return items
      end
      case raw = value.raw
      when KrikriJinja::BigIntValue
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin '#{plugin}' failed: '_AnsibleTaggedInt' object is not iterable"
        )
      when String
        if Krikri.bigint_digits(raw)
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin '#{plugin}' failed: '_AnsibleTaggedInt' object is not iterable"
          )
        end
        raw.chars.map { |char| AnyValue.new(char.to_s) }
      when Hash then raw.keys.map { |key| KrikriJinja.decode_key(key) }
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
      row.flat_map { |item| KrikriJinja.sequence_items(item) || [item] }
    end

    # One engine-scope list variable as the strings real's fileglob hands
    # path_dwim_relative_stack (ansible_search_path).
    private def self.scope_string_list(ctx : KrikriJinja::Context, name : String) : Array(String)
      items = KrikriJinja.sequence_items(ctx[name])
      return [] of String unless items
      items.compact_map { |entry| entry.raw.as?(String) }
    end

    # The `__name__` of the Python type a term would have: what
    # together/nested's "object is not iterable" TypeError prints.
    private def self.python_type_name(value : AnyValue) : String
      case value.raw
      when KrikriJinja::BigIntValue then "_AnsibleTaggedInt"
      when String                   then Krikri.bigint_digits(value.raw.as(String)) ? "_AnsibleTaggedInt" : "str"
      when Int64                    then "int"
      when Float64                  then "float"
      when Bool                     then "bool"
      when Nil                      then "NoneType"
      when Array                    then "list"
      when Hash                     then "dict"
      when KrikriJinja::TupleValue  then "tuple"
      else                               "object"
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

    # Python type(term) as printed in a wrapped error chain: lazy containers
    # carry ansible's concrete lazy class, scalars their plain type name.
    private def self.python_qualified_type(value : AnyValue) : String
      case value.raw
      when Array
        "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>"
      when Hash
        "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict'>"
      else
        "<class '#{python_type_name(value)}'>"
      end
    end

    # type(term).__name__ for an object-attribute error (env's
    # "'<type>' object has no attribute 'split'"): lazy containers again
    # name their concrete lazy class rather than list/dict.
    private def self.python_object_type_name(value : AnyValue) : String
      case value.raw
      when Array                   then "_AnsibleLazyTemplateList"
      when Hash                    then "_AnsibleLazyTemplateDict"
      when KrikriJinja::TupleValue then "tuple"
      else                              python_type_name(value)
      end
    end

    # ansible's native_type_name(term) (module_utils.datatag): the plain
    # Python type name without the tagged-int wrapper.
    private def self.native_type_name(value : AnyValue) : String
      case raw = value.raw
      when Nil                      then "NoneType"
      when Bool                     then "bool"
      when Int64                    then "int"
      when Float64                  then "float"
      when String                   then Krikri.bigint_digits(raw) ? "int" : "str"
      when KrikriJinja::BigIntValue then "int"
      when Array                    then "list"
      when Hash                     then "dict"
      when KrikriJinja::TupleValue  then "tuple"
      else                               "object"
      end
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

    # Runs a lookup under the generic errors= option. ansible's
    # _invoke_lookup discards the whole run on a swallowed failure, so
    # query()/wantlist hand back [], and a plain lookup() None.
    private def self.with_lookup_errors(plugin : String, kwargs : Hash(String, AnyValue),
                                        query_mode : Bool, & : -> AnyValue) : AnyValue
      yield
    rescue ex : PythonLookupRunner::LookupError | Krikri::FirstFoundLookupError
      errors = kwargs["errors"]?.try(&.raw.as?(String))
      raise ex unless LookupErrorsOption.swallows?(plugin, errors, ex)
      (query_mode || truthy?(kwargs["wantlist"]?)) ? AnyValue.new([] of AnyValue) : AnyValue.new(nil)
    end

    # pipe.py / lines.py: run each term through `/bin/sh -c` and return each
    # term's stdout; a non-zero exit (or spawn failure) raises the plugin's
    # own failure wording.
    private def self.run_shell_lookup_terms(plugin : String, terms : Array(AnyValue)) : Array(String)
      terms.map do |term|
        command = text(term)
        output = IO::Memory.new
        status = Process.run("/bin/sh", ["-c", command], output: output, error: Process::Redirect::Close) rescue nil
        unless status.try(&.success?)
          rc = status.try(&.exit_code) || 1
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin '#{plugin}' failed: lookup_plugin.#{plugin}(#{command}) returned #{rc}"
          )
        end
        output.to_s
      end
    end

    # The string keyword options handed to a natively implemented lookup
    # plugin: wantlist/errors are Templar's generic options, never passed.
    private def self.lookup_string_options(kwargs : Hash(String, AnyValue)) : Hash(String, String)
      options = {} of String => String
      kwargs.each do |key, value|
        next if key.downcase.in?("wantlist", "errors")
        options[key] = plugin_option_text(value)
      end
      options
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
    # built-in arm: a lookup plugin returns a SEQUENCE, one entry per
    # term. query()/wantlist=True hand that sequence back as-is; a plain
    # lookup() comma-joins it and keeps the sequence only when the join
    # raises TypeError (a non-string element) - a one-element sequence then
    # unwraps to that element.
    private def self.lookup_sequence(values : Array(AnyValue), query_mode : Bool, kwargs : Hash(String, AnyValue)) : AnyValue
      return AnyValue.new(values) if query_mode || truthy?(kwargs["wantlist"]?)
      return AnyValue.new([] of AnyValue) if values.empty?
      joinable = values.all? do |value|
        (raw = value.raw).is_a?(String) && Krikri.bigint_digits(raw).nil?
      end
      return AnyValue.new(values.map { |value| value.raw.as(String) }.join(",")) if joinable
      values.size == 1 ? values[0] : AnyValue.new(values)
    end

    # A lookup plugin's BOOLEAN option (`file`'s rstrip/lstrip, template's
    # trim_blocks, first_found's skip, config's show_origin, url's
    # split_lines): a real Bool from the template, or a string through
    # ansible's boolean table (y/yes/on/1/true/t and n/no/off/0/false/f,
    # case-insensitive after stripping). An absent/nil value keeps the
    # option's own default; an unrecognized string casts to false.
    private def self.kwarg_bool_value(value : AnyValue, default : Bool) : Bool
      case raw = value.raw
      when Bool   then raw
      when Nil    then default
      when String then LookupPlugins.parse_bool(raw) || false
      when Int64  then raw != 0
      else             truthy?(value)
      end
    end

    private def self.kwarg_bool(kwargs : Hash(String, AnyValue), key : String, default : Bool) : Bool
      value = kwargs[key]?
      value ? kwarg_bool_value(value, default) : default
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
                                   options : KrikriJinja::LexerOptions,
                                   probe_vars : Hash(String, JSON::Any)? = nil) : KrikriJinja::Nodes::TemplateNode
      parsed = KrikriJinja::Parser.parse(source, options)
      if source.includes?("hostvars")
        VarSubstitutor.emit_template_hostvars_fact_deprecations(parsed, probe_vars || term_probe_vars(ctx))
      end
      parsed
    end

    # The variable scope a nested render's read-path analysis and lazy
    # resolver use: the calling host's stored vars RAW (never host.all_vars,
    # whose whole-scope source would eagerly prepare unselected siblings and
    # run their side-effecting lookups) overlaid by local scopes and *extra*.
    private def self.nested_probe_vars(ctx : KrikriJinja::Context,
                                       extra : Hash(String, AnyValue)) : Hash(String, JSON::Any)
      vars = {} of String => JSON::Any
      if host = ctx.host_context.as?(JinjaHostContext)
        host.vars.each { |key, value| vars[key] = value }
      end
      ctx.scopes.each do |scope|
        scope.each { |key, value| vars[key] = KrikriJinja.to_json_any(value) }
      end
      extra.each { |key, value| vars[key] = KrikriJinja.to_json_any(value) }
      vars
    end

    # The resolver a nested render resolves unscoped variables through: keep
    # the calling context's JinjaVarResolver (it already honors the
    # ExpressionReadPaths scope); for a host-context resolver that prepares
    # whole stored names (TemplateActionPlugin's deferred scope), build the
    # lazy per-access resolver over the raw vars instead.
    private def self.nested_render_resolver(ctx : KrikriJinja::Context,
                                            probe_vars : Hash(String, JSON::Any)) : KrikriJinja::VariableResolver?
      existing = ctx.resolver
      return existing if existing.is_a?(VariableSubstitutor::JinjaVarResolver)
      VariableSubstitutor::JinjaVarResolver.new(probe_vars, VarSubstitutor.new(vars: probe_vars))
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
      probe_vars = nested_probe_vars(ctx, extra)
      parsed = nested_parsed(ctx, source, options, probe_vars)
      accesses = VariableSubstitutor::ExpressionReadPaths.template_node_read_accesses(parsed, probe_vars)
      VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, probe_vars) do
        nested_engine(ctx, options, loader).render_parsed(
          parsed, variables, resolver: ctx.resolver,
          undefined: ctx.undefined, host_context: ctx.host_context
        )
      end
    end

    # Like #render_nested, but keeps the render's NATIVE value when it
    # emitted exactly one `{{ }}` chunk with no literal text (Ansible's
    # native_concat rule, via the engine's render_parsed_value): a lookup
    # of `{% set x = [1, 2] %}{{ x }}` returns the list, not its text.
    private def self.render_nested_result(ctx : KrikriJinja::Context, source : String,
                                          extra : Hash(String, AnyValue) = {} of String => AnyValue,
                                          loader : KrikriJinja::Loader? = nil,
                                          options : KrikriJinja::LexerOptions? = nil) : AnyValue
      variables = nested_variables(ctx, extra)
      options ||= KrikriJinja::LexerOptions.new(trim_blocks: true)
      probe_vars = nested_probe_vars(ctx, extra)
      parsed = nested_parsed(ctx, source, options, probe_vars)
      engine = nested_engine(ctx, options, loader)
      accesses = VariableSubstitutor::ExpressionReadPaths.template_node_read_accesses(parsed, probe_vars)
      # ansible's finalize maps a native None to the empty string, so a
      # whole-template `{{ none }}` would come back as "" (debug then printing
      # an empty msg) where real's template lookup returns None.
      rendered = VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, probe_vars) do
        engine.render_parsed_result(
          parsed, variables, resolver: nested_render_resolver(ctx, probe_vars),
          undefined: ctx.undefined, host_context: ctx.host_context
        )
      end
      result = rendered.value
      if result.raw == "" && rendered.result_nodes == 1 && rendered.none_outputs > 0
        return AnyValue.new(nil)
      end
      result
    end

    # Ansible's template lookup search path (plugins/lookup/template.py):
    # the looked-up file's own directory first, then each
    # ansible_search_path entry as `<p>/templates` and `<p>`. The loader
    # lets include/extends/import inside the looked-up file resolve.
    private def self.template_lookup_loader(ctx : KrikriJinja::Context, resolved_path : String) : KrikriJinja::Loader
      paths = [File.dirname(File.expand_path(resolved_path))]
      if entries = raw_scope_json(ctx, "ansible_search_path").try(&.as_a?)
        entries.each do |entry|
          if dir = entry.as_s?
            paths << File.join(dir, "templates")
            paths << dir
          end
        end
      end
      TemplateSearchPathLoader.new(paths)
    end

    # One variable as raw JSON from the local scopes or the host's stored
    # scope, without triggering the whole-scope materialization that
    # host.all_vars performs.
    private def self.raw_scope_json(ctx : KrikriJinja::Context, name : String) : JSON::Any?
      ctx.scopes.reverse_each do |scope|
        if value = scope[name]?
          return KrikriJinja.to_json_any(value)
        end
      end
      if host = ctx.host_context.as?(JinjaHostContext)
        if value = host.vars[name]?
          return value
        end
      end
      nil
    end

    # The calling task's variables for the config lookup's variable-precedence
    # layer (plugin-scoped options carry `vars` names like ansible_become_user):
    # local scopes over the host's stored vars, raw JSON without materializing
    # the whole lazy scope.
    private def self.config_lookup_variables(ctx : KrikriJinja::Context) : Hash(String, JSON::Any)
      vars = {} of String => JSON::Any
      if host = ctx.host_context.as?(JinjaHostContext)
        host.vars.each { |key, value| vars[key] = value }
      end
      ctx.scopes.each do |scope|
        scope.each { |key, value| vars[key] = KrikriJinja.to_json_any(value) }
      end
      vars
    end

    # Ansible's listify_lookup_plugin_terms: every lookup TERM that is a
    # string carrying Jinja markers (`'{{ var }}'`) is itself templated
    # before the plugin ever sees it (ansible-core emits a deprecation
    # warning steering authors to inline expressions, but still resolves
    # it). The rendered value recovers its native type (a list variable
    # flattens as a real list, not one repr string).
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
      # a lookup/query/q call: the probe's strict render would EXECUTE it
      # and the real render below would execute it again.
      unless Krikri.probe_has_side_effecting_call?(raw, term_probe_vars(ctx))
        if message = VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(raw, term_probe_vars(ctx))
          raise KrikriJinja::TemplateError.new(message, 0, kind: KrikriJinja::ErrorKind::Undefined)
        end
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
      role_path = scope_string(ctx, "role_path")
      case name
      when "env"
        # ansible's env plugin runs once per TERM: `term.split()[0]` splits
        # on any whitespace and fails empty/whitespace-only terms with
        # "list index out of range"; a non-string term fails with its
        # Python type's missing 'split' attribute.
        default = kwargs["default"]?
        values = terms.map do |term|
          unless term.raw.is_a?(String) && Krikri.bigint_digits(term.raw.as(String)).nil?
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'env' failed: '#{python_object_type_name(term)}' object has no attribute 'split'"
            )
          end
          var_name = first_whitespace_word(term.raw.as(String)) || raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'env' failed: list index out of range"
          )
          if value = ENV[var_name]?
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
        on_missing = if raw_on_missing = kwargs["on_missing"]?
                       plugin_option_text(raw_on_missing)
                     else
                       "error"
                     end
        unless on_missing.in?("error", "skip", "warn")
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'config' failed: Invalid value '#{on_missing}' for config 'on_missing' for 'config' lookup plugin."
          )
        end
        show_origin = kwarg_bool(kwargs, "show_origin", false)
        # The `key=value` kwargs (plugin_type/plugin_name for the config
        # lookup's plugin-scoped options) ride along so pathspec options and
        # plugin options resolve with ansible's own TYPE casting (a real
        # JSON list for DEFAULT_ROLES_PATH, not the colon-joined string).
        plugin_kwargs = {} of String => String
        kwargs.each do |kw_name, kw_value|
          next if kw_name.downcase.in?("wantlist", "errors", "on_missing", "show_origin")
          plugin_kwargs[kw_name] = text(kw_value)
        end
        config_variables = nil.as(Hash(String, JSON::Any)?)
        if plugin_kwargs.has_key?("plugin_type") || plugin_kwargs.has_key?("plugin_name")
          config_variables = config_lookup_variables(ctx)
        end
        values = [] of AnyValue
        terms.each do |term|
          unless term.raw.is_a?(String) && Krikri.bigint_digits(term.raw.as(String)).nil?
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'config' failed: Invalid setting identifier, #{KrikriJinja.stringify_repr(term)} is not a <class 'str'>, its a #{python_qualified_type(term)}."
            )
          end
          config_name = term.raw.as(String)
          begin
            value, origin = LookupPlugins.ansible_config_value_and_origin(config_name, plugin_kwargs, config_variables)
          rescue ex : Krikri::PythonLookupRunner::LookupError
            message = ex.message || ""
            config_prefix = "The lookup plugin 'config' failed: "
            if on_missing != "error" && message.starts_with?("#{config_prefix}No config definition exists for ")
              if on_missing == "warn"
                ResultDisplay.emit_display_warning(
                  "Skipping #{config_name}: #{message[config_prefix.size..]}"
                )
              end
              next
            end
            raise ex
          end
          converted = KrikriJinja.from_json_any(value)
          values << (show_origin ? AnyValue.new([converted, AnyValue.new(origin)]) : converted)
        end
        lookup_sequence(values, query_mode, kwargs)
      when "vars"
        # vars runs once per TERM. A name nothing defines is the plugin's
        # own undefined error ("No variable named 'x' was found.") unless
        # `default=` was given (an explicit None default counts as absent),
        # in which case that value is used instead.
        default = kwargs["default"]?
        values = [] of AnyValue
        terms.each do |term|
          unless term.raw.is_a?(String) && Krikri.bigint_digits(term.raw.as(String)).nil?
            detail = "Variable name must be 'str' not '#{native_type_name(term)}'."
            error = Krikri::PythonLookupRunner::LookupError.new("The lookup plugin 'vars' failed: #{detail}")
            error.cause_record = "#{detail}\nOrigin: <unknown>\n\n#{KrikriJinja.stringify(term)}"
            raise error
          end
          var_name = term.raw.as(String)
          value = ctx[var_name]
          if value.raw.is_a?(KrikriJinja::Undefined)
            if default && !default.raw.nil?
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
        # root with a match (FileglobResolver holds the shared rule,
        # issue #2749).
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
        # finalization (issue #829; issue #294 for the hand-rolled
        # evaluator's matching raise). The message keeps the term AS GIVEN
        # (ansible prints the un-expanded '~/.ssh/id_ecdsa.pub' shape),
        # like the template raise below.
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
          resolved = LookupPlugins.resolve_lookup_path(path, role_path,
            scope_string_list(ctx, "ansible_search_path"), scope_string(ctx, "playbook_dir"))
          unless File.exists?(resolved)
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'file' failed: Unable to access the file '#{path}': File not found. Use -vvvvv to see paths searched."
            )
          end
          content = begin
            LookupPlugins.read_loader_text(resolved)
          rescue ex : LookupPlugins::LoaderTextError
            error = Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'file' failed: Unable to access the file '#{path}': #{ex.message}")
            error.cause_record = ex.cause_record
            raise error
          rescue ex : IO::Error | File::Error
            # Distinguish a read failure (a directory, permission denied, ...)
            # from the missing-file case above: real chains the loader's
            # "An error occurred while trying to read the file '<resolved>':
            # [Errno N] <strerror>: '<resolved>'" detail under the term.
            errno = ex.is_a?(IO::Error) ? ex.os_error : nil
            detail = if errno.is_a?(Errno)
                       "[Errno #{errno.value}] #{errno.message}: #{KrikriJinja.py_repr_string(resolved)}"
                     elsif File.directory?(resolved)
                       "[Errno 21] Is a directory: #{KrikriJinja.py_repr_string(resolved)}"
                     else
                       ex.message.to_s
                     end
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'file' failed: Unable to access the file '#{path}': An error occurred while trying to read the file '#{resolved}': #{detail}"
            )
          end
          # Ansible's file lookup declares `rstrip` (default True) and
          # `lstrip` (default False) and applies them to the decoded text,
          # so the default answer strips ALL trailing whitespace.
          content = content.lstrip if kwarg_bool(kwargs, "lstrip", false)
          content = content.rstrip if kwarg_bool(kwargs, "rstrip", true)
          values << AnyValue.new(content)
        end
        lookup_sequence(values, query_mode, kwargs)
      when "pipe"
        # Both pipe.py and lines.py run once per term and RAISE on a
        # non-zero exit code ("lookup_plugin.<name>(<cmd>) returned <rc>"),
        # failing the task.
        # ansible's pipe.py appends `to_text(stdout).rstrip()`, so ALL
        # trailing whitespace goes, not just one newline.
        outputs = run_shell_lookup_terms("pipe", terms)
        lookup_sequence(outputs.map { |output| AnyValue.new(output.rstrip) }, query_mode, kwargs)
      when "lines"
        # lines.py returns `[to_text(l) for l in stdout.splitlines()]`:
        # interior blank lines stay as "" entries.
        lines = run_shell_lookup_terms("lines", terms).flat_map do |output|
          Krikri::PluginHelpers::AnsibleSplitlines.split(output).map { |line| AnyValue.new(line) }
        end
        lookup_sequence(lines, query_mode, kwargs)
      when "template"
        # Ansible names the template lookup's deprecated options once,
        # before the plugin's own per-term loop runs.
        ResultDisplay.emit_template_lookup_option_deprecations(kwargs.keys)
        values = [] of AnyValue
        terms.each do |term|
          values << lookup_template(ctx, text(term), kwargs, role_path)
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
        # yield nothing, where real renders `plain\n` verbatim. A missing
        # file warns and then fails with the plugin's parser wording.
        values = terms.map do |term|
          path = text(term)
          resolved = LookupPlugins.resolve_lookup_path(path, role_path,
            scope_string_list(ctx, "ansible_search_path"), scope_string(ctx, "playbook_dir"))
          unless File.exists?(resolved)
            ResultDisplay.emit_display_warning(
              "Unable to find '#{path}' in expected paths (use -vvvvv to see paths)"
            )
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'unvault' failed: Unable to find file matching \"#{path}\""
            )
          end
          content = begin
            LookupPlugins.read_loader_text(resolved)
          rescue ex : LookupPlugins::LoaderTextError
            error = Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'unvault' failed: #{ex.message}")
            error.cause_record = ex.cause_record
            raise error
          rescue ex : IO::Error | File::Error
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'unvault' failed: #{ex.message}"
            )
          end
          AnyValue.new(content)
        end
        lookup_sequence(values, query_mode, kwargs)
      when "dict"
        # dict.py extends one {key:, value:} entry per top-level key of
        # EVERY term and fails a term that is not a Mapping as a task
        # failure ("the 'dict' lookup plugin expects a dictionary, got
        # 'x' of type <class 'str'>)", issue #2752).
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
        lookup_sequence(terms.flat_map { |term| KrikriJinja.sequence_items(term) || [term] }, query_mode, kwargs)
      when "flattened"
        items = flatten(terms)
        # flattened's result goes through _invoke_lookup's convention
        # (issue #695): query()/wantlist=True and any non-string element
        # (including a BIGINT_SENTINEL_PREFIX-marked integer string) keep
        # the flattened list; only an all-string result comma-joins.
        list_form = query_mode || truthy?(kwargs["wantlist"]?) ||
                    items.any? do |item|
                      (raw = item.raw).is_a?(String) ? !Krikri.bigint_digits(raw).nil? : true
                    end
        list_form ? AnyValue.new(items) : AnyValue.new(items.map { |item| item.raw.as(String) }.join(","))
      when "together"
        # together.py hands each TERM straight to zip_longest, so a term
        # is iterated as Python iterates it: a list element-wise, a
        # string one element per CHARACTER, a dict its keys (issue #2753).
        #
        # Every zip row then goes through LookupBase._flatten, which
        # splices a list/tuple member into the row (issue #2863).
        if terms.empty?
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'together' failed: with_together requires at least one element in each list"
          )
        end
        arrays = terms.map { |term| iterable_term(term, "together") }
        size = arrays.max_of?(&.size) || 0
        rows = (0...size).map { |i| arrays.map { |array| array[i]? || AnyValue.new(nil) } }
        AnyValue.new(rows.map { |row| AnyValue.new(flatten_product_row(row)) })
      when "nested"
        if terms.empty?
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'nested' failed: with_nested requires at least one element in the nested list"
          )
        end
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
        names = visible_names(ctx)
        values = [] of AnyValue
        terms.each do |term|
          unless term.raw.is_a?(String) && Krikri.bigint_digits(term.raw.as(String)).nil?
            raise Krikri::PythonLookupRunner::LookupError.new(
              "The lookup plugin 'varnames' failed: Invalid setting identifier, \"#{KrikriJinja.stringify(term)}\" is not a string, it is a #{python_qualified_type(term)}"
            )
          end
          pattern = term.raw.as(String)
          regex = begin
            VariableSubstitutor::FilterEngine.cached_regex(pattern)
          rescue ex : Exception
            detail = "Unable to use \"#{pattern}\" as a search parameter: #{ex.message || "invalid regular expression"}"
            error = Krikri::PythonLookupRunner::LookupError.new("The lookup plugin 'varnames' failed: #{detail}")
            error.cause_record = detail
            raise error
          end
          names.each do |var_name|
            values << AnyValue.new(var_name) if regex.matches?(var_name)
          end
        end
        lookup_sequence(values, query_mode, kwargs)
      when "indexed_items"
        # LookupBase._flatten is ONE level: list/tuple terms have their
        # elements spliced, nested lists stay as items.
        items = terms.flat_map { |term| KrikriJinja.sequence_items(term) || [term] }
        lookup_sequence(items.map_with_index { |item, i| AnyValue.new([AnyValue.new(i.to_i64), item]) },
          query_mode, kwargs)
      when "random_choice"
        # random_choice.py returns `[secrets.choice(terms)]`: ONE whole
        # TERM out of the term list, never an element of a flattened
        # one, so a list term is a single choice (issue #2754). An empty
        # term list comes back as the empty sequence, which a plain
        # lookup() renders as [] (verified vs 2.21.6).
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
        initial = merge_variable_option(kwargs["initial_value"]?)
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
        # only via the third-term dict).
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
        # Ansible's url lookup declares split_lines as type: bool, using
        # ansible's y/yes/on/1/true/t vs n/no/off/0/false/f table.
        split_lines = kwarg_bool(kwargs, "split_lines", true)
        # The plugin returns one entry per line - for EVERY term, so the
        # per-term line lists are concatenated before the generic
        # lookup()/query() convention applies.
        lines = [] of String
        terms.each do |term|
          lines.concat(LookupPlugins.fetch_url_lines(text(term), split_lines: split_lines))
        end
        lookup_sequence(lines.map { |line| AnyValue.new(line) }, query_mode, kwargs)
      when "first_found"
        # The plugin hands back a one-element LIST; lookup()/query() then
        # _invoke_lookup it, so wantlist=True and query() keep that list
        # (`['/abs/path']`) while a plain lookup() comma-joins it to the
        # bare path (issue #2862). Every term feeds _process_terms in order.
        found = lookup_first_found(ctx, terms, role_path, spelled_name, kwargs)
        return found if found.raw.is_a?(Array)
        lookup_sequence([found], query_mode, kwargs)
      when "sequence"
        # A list of strings: a plain lookup() comma-joins it, query()/
        # wantlist=True keep the list. Keyword options apply to every term
        # and term-level shortcut/key=value options override them; with
        # kwargs and no terms ansible still runs one empty term.
        direct_options = {} of String => String
        kwargs.each do |key, value|
          next if key.downcase.in?("wantlist", "errors")
          next unless LookupPlugins::SEQUENCE_OPTION_FIELDS.includes?(key)
          direct_options[key] = plugin_option_text(value)
        end
        sequence_terms = if terms.empty? && !direct_options.empty?
                           [AnyValue.new("")]
                         else
                           terms
                         end
        values = [] of AnyValue
        sequence_terms.each do |term|
          LookupPlugins.sequence_lookup(text(term), direct_options).each do |value|
            values << AnyValue.new(value)
          end
        end
        lookup_sequence(values, query_mode, kwargs)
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
        # inventory_hostnames over the `groups` magic var, on shared
        # InventoryPatterns machinery. TaskExecutor#resolve_loop_lookup
        # evaluates legacy `with_inventory_hostnames:` sources as
        # `query('inventory_hostnames', term, wantlist=True)` here.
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
        # of an EMPTY match renders [] (a real empty list), not ""
        # (verified vs ansible-core 2.19.4).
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
      options = lookup_string_options(kwargs)
      term_values = flatten(terms).map { |term| plugin_option_text(term) }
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

    private def self.plugin_option_text(value : AnyValue) : String
      case raw = value.raw
      when Nil       then ""
      when String    then raw
      when Bool      then raw ? "true" : "false"
      when Int64     then raw.to_s
      when Float64   then raw.to_s
      when JSON::Any then plugin_option_json_text(raw)
      else                KrikriJinja.to_json_any(value).to_s
      end
    end

    # community.general.onepassword - natively implemented (same reason
    # as aws_secret above: the collection is deliberately supported and
    # the lookup wraps the `op` CLI on the controller, where
    # PythonLookupRunner cannot reach installed collections' plugins;
    # issue #1059). The wrapper prefix carries the name AS SPELLED and
    # the text below it is the plugin's own - including its Python
    # bytes-repr wart on a failed `op` run (live-verified vs ansible-core
    # 2.21 + community.general).
    private def self.lookup_onepassword(name : String, terms : Array(AnyValue),
                                        kwargs : Hash(String, AnyValue), query_mode : Bool) : AnyValue
      options = lookup_string_options(kwargs)
      term_values = flatten(terms).map { |term| plugin_option_text(term) }
      begin
        result = Krikri::OnePasswordLookup.run(term_values, options)
      rescue ex : Krikri::OnePasswordLookup::Error
        raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' failed: #{ex.message}")
      end
      converted = KrikriJinja.from_json_any(JSON::Any.new(result))
      items = converted.raw.as?(Array(AnyValue))
      return converted unless items
      lookup_sequence(items, query_mode, kwargs)
    end

    private def self.flatten(terms : Array(AnyValue)) : Array(AnyValue)
      # The flattened lookup deep-flattens JSON list terms only; real
      # ansible-core leaves a tuple term as one item here (issue #3618
      # corpus 3618-lookup-tuple-terms), unlike items/indexed_items/cartesian
      # which treat it as a sequence (KrikriJinja.sequence_items).
      terms.flat_map do |term|
        if raw = term.raw.as?(Array)
          flatten(raw)
        else
          [term]
        end
      end
    end

    private def self.lookup_template(ctx : KrikriJinja::Context, path : String,
                                     kwargs : Hash(String, AnyValue), role_path : String?) : AnyValue
      resolved = LookupPlugins.resolve_template_lookup_path(path, role_path,
        scope_string_list(ctx, "ansible_search_path"), scope_string(ctx, "playbook_dir"))
      unless File.exists?(resolved)
        # find_file_in_search_path prints this warning for a lookup file
        # the search paths cannot find, for every errors mode
        # (live-verified vs 2.19.11: warn and ignore carry the task
        # past the missing file, strict still fails after the warning).
        ResultDisplay.emit_display_warning(
          "Unable to find '#{path}' in expected paths (use -vvvvv to see paths)"
        )
        # template.py raises with the term AS GIVEN ("the template file
        # %s could not be found for the lookup" % term, never the
        # search-path-joined candidate: live-verified 2.19.11 for an
        # absolute term outside any role AND a relative one inside one)
        # and the generic wrapper prefixes the message as "The lookup
        # plugin 'template' failed: ..." (issue #248).
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'template' failed: the template file #{path} could not be found for the lookup"
        )
      end
      content = begin
        LookupPlugins.read_loader_text(resolved)
      rescue ex : LookupPlugins::LoaderTextError
        error = Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'template' failed: #{ex.message}")
        error.cause_record = ex.cause_record
        raise error
      end
      # A leading `#jinja2:` directive line sets template-engine overrides;
      # it is stripped before rendering. Lookup kwargs are the base overlay
      # and the header overlay wins for keys it names, matching ansible's
      # TemplateOverrides._extract_template_overrides on top of kwargs.
      directive, content = begin
        PluginHelpers::TemplateDirectives.parse(content)
      rescue ex : PluginHelpers::TemplateDirectives::Error
        raise Krikri::PythonLookupRunner::LookupError.new(TemplateSyntaxErrorText.wrap(ex.message || ""))
      end
      # Escape marker-namespace characters in the looked-up source so the
      # caller's one wire/display unescape restores them verbatim; without it
      # literal sentinel bytes in the file would decode into control chars.
      content = Krikri.escape_user_markers(content)
      lexer_options = template_lexer_options(kwargs, directive)
      content = PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, lexer_options)
      template_vars = kwargs["template_vars"]?.try(&.raw.as?(Hash(String, AnyValue))) || {} of String => AnyValue
      extra = template_metadata_vars(ctx, path, resolved)
      template_vars.each { |key, value| extra[key] = value }
      # Ansible's template lookup keeps the template's trailing newlines
      # (live-verified vs ansible-core 2.19.11), so restore whatever the
      # source had beyond the rendered result's own, as lookup_file.cr does.
      # ansible-core 2.19.11 attributes a play_hosts read deprecation
      # raised inside a lookup('template') render to the LOOKUP's template
      # file as Origin (path alone, no line/column) - registered on the
      # fiber for the render's variable reads (play_hosts_read_origin).
      # The template lookup's engine is STRICT-undefined (ansible-core
      # 2.21's template.py templates through `_engine.template` with no
      # lenient override), so a file reading an undefined variable fails
      # the calling task there. Same strict-undefined probe the
      # double-templated lookup TERM path (#prepare_lookup_terms) uses;
      # skipped when the template itself carries a lookup/query/q call,
      # whose strict re-render would execute it twice.
      VarSubstitutor.push_current_template_file(resolved)
      begin
        # Before the strict probe below: real printed the hostvars-mediated
        # fact deprecation even when the render then failed, and the probe
        # raises without rendering.
        probe_vars = nested_probe_vars(ctx, extra)
        VarSubstitutor.emit_template_source_hostvars_fact_deprecations(content, probe_vars)
        unless Krikri.probe_has_side_effecting_call?(content, probe_vars)
          if failure = VariableSubstitutor::JinjaRenderer.strict_render_undefined_failure(content, probe_vars)
            raise TemplateRenderUndefinedError.new(failure.message, resolved, failure.blamed_name)
          end
        end
        result = TemplateLookupRecursion.with_guard do
          render_nested_result(ctx, content, extra, template_lookup_loader(ctx, resolved), lexer_options)
        end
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
      # body that never runs - live-verified vs 2.19.x). A source with no
      # block/comment markup, an empty file, or an expression yielding ""
      # still renders "" exactly as Ansible does.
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
      # lenient nil the other render failures degrade to (issue #2427).
      # The shared wording decides which shapes those are - see
      # Krikri.template_type_error_wording.
      if msg = Krikri.template_type_error_wording(ex.raw_message)
        raise Krikri::PythonLookupRunner::LookupError.new(msg)
      end
      # Any other render failure inside the looked-up file (for example a
      # macro called without a required parameter: "parameter 'b' was not
      # provided") is an unhandled engine TemplateError real lets unwind
      # through the calling task's arg finalization, pointing the innermost
      # cause at the template file.
      raise TemplateLookupRenderError.new(ex.raw_message, File.expand_path(resolved.to_s),
        Krikri.undefined_message_blamed_name(ex.raw_message))
    end

    # A template lookup kwarg rendered to its option text, keeping *default*
    # when absent/None.
    private def self.template_option_text(kwargs : Hash(String, AnyValue), key : String, default : String) : String
      value = kwargs[key]?
      return default unless value
      case value.raw
      when Nil, KrikriJinja::Undefined then default
      else                                  plugin_option_text(value)
      end
    end

    # The TemplateOverrides-equivalent LexerOptions for lookup('template'):
    # kwargs form the base overlay (variable/comment delimiters, trim_blocks
    # defaulting true), then a `#jinja2:` header's directive overlay replaces
    # the keys it names. Shared with the hand-rolled evaluator through
    # PluginHelpers::TemplateDirectives (issues #3610, #3744).
    private def self.template_lexer_options(kwargs : Hash(String, AnyValue),
                                            directive : PluginHelpers::TemplateDirectives::Directive) : KrikriJinja::LexerOptions
      option_texts = {} of String => String
      {"variable_start_string", "variable_end_string", "comment_start_string",
       "comment_end_string", "block_start_string", "block_end_string"}.each do |key|
        option_texts[key] = template_option_text(kwargs, key, "") if kwargs.has_key?(key)
      end
      option_texts["trim_blocks"] = kwarg_bool(kwargs, "trim_blocks", true).to_s if kwargs.has_key?("trim_blocks")
      option_texts["lstrip_blocks"] = kwarg_bool(kwargs, "lstrip_blocks", false).to_s if kwargs.has_key?("lstrip_blocks")
      begin
        PluginHelpers::TemplateDirectives.lexer_options(option_texts, directive)
      rescue ex : PluginHelpers::TemplateDirectives::Error
        raise Krikri::PythonLookupRunner::LookupError.new(TemplateSyntaxErrorText.wrap(ex.message || ""))
      end
    end

    # Ansible's generate_ansible_template_vars for lookup('template'):
    # metadata about the looked-up file (path/fullpath/host/uid/mtime/
    # run_date/destpath) plus the default ansible_managed, the latter only
    # when the calling vars do not already define it. template_vars= is
    # layered over these by the caller and wins. Shared through
    # PluginHelpers::TemplateMetadata (issues #3610, #3744).
    private def self.template_metadata_vars(ctx : KrikriJinja::Context, path : String,
                                            resolved : String) : Hash(String, AnyValue)
      meta = PluginHelpers::TemplateMetadata.generate(path, resolved, !calling_vars_define?(ctx, "ansible_managed"))
      vars = {} of String => AnyValue
      vars["template_path"] = AnyValue.new(meta.path)
      vars["template_fullpath"] = AnyValue.new(meta.fullpath)
      vars["template_host"] = AnyValue.new(meta.host)
      vars["template_uid"] = KrikriJinja.from_json_any(meta.uid)
      vars["template_destpath"] = AnyValue.new(nil)
      if mtime = meta.mtime
        vars["template_mtime"] = AnyValue.new(Krikri::JinjaDateTime::DateTime.new(mtime))
      end
      vars["template_run_date"] = AnyValue.new(Krikri::JinjaDateTime::DateTime.new(meta.run_date))
      if managed = meta.ansible_managed
        vars["ansible_managed"] = AnyValue.new(managed)
      end
      vars
    end

    # Whether the calling vars already define *name* (key presence, raw
    # host scope + local scopes) without materializing the whole scope.
    private def self.calling_vars_define?(ctx : KrikriJinja::Context, name : String) : Bool
      if host = ctx.host_context.as?(JinjaHostContext)
        return true if host.vars.has_key?(name)
      end
      ctx.scopes.any? { |scope| scope.has_key?(name) }
    end

    # Mutable option state for one first_found _process_terms walk: a
    # mapping term resets files/paths/skip to that mapping's values, while
    # a following string/list term keeps the current paths/skip options.
    class FirstFoundLookupState
      property paths : Array(String)
      property? skip : Bool
      property pending_paths : Array(String)?

      def initialize(@paths : Array(String) = [] of String, @skip : Bool = false,
                     @pending_paths : Array(String)? = nil)
      end
    end

    # `first_found` with terms shaped as `{files:, paths:, skip:}` mappings,
    # strings, or nested sequences: _process_terms builds the candidate list
    # in real order across EVERY term, carrying the current paths/skip
    # option state (a mapping resets it), and the first existing file wins.
    # No match raises unless the final skip state is true.
    private def self.lookup_first_found(ctx : KrikriJinja::Context, terms : Array(AnyValue), role_path : String?,
                                        spelled_name : String? = nil,
                                        kwargs : Hash(String, AnyValue) = {} of String => AnyValue) : AnyValue
      effective_terms = terms
      if effective_terms.empty? && (files_kwarg = kwargs["files"]?)
        effective_terms = first_found_kwarg_items(ctx, files_kwarg).map { |item| AnyValue.new(item) }
      end
      pending_paths = kwargs["paths"]?.try { |value| first_found_kwarg_items(ctx, value) }
      state = FirstFoundLookupState.new([] of String, kwarg_bool(kwargs, "skip", false), pending_paths)
      candidates = [] of {String, Array(String)}
      effective_terms.each do |term|
        collect_first_found_term(ctx, term, role_path, state, candidates)
      end
      candidates.each do |(candidate, roots)|
        paths = candidate.starts_with?("/") ? [candidate] : roots.map { |root| File.join(root, candidate) }
        paths.each do |path|
          return AnyValue.new(File.expand_path(path)) if File.exists?(path)
        end
      end
      return AnyValue.new([] of AnyValue) if state.skip?
      raise Krikri::FirstFoundLookupError.new(
        "The lookup plugin '#{spelled_name || "first_found"}' failed: No file was found when using first_found."
      )
    end

    # Ansible's _process_terms for one term, in order: a mapping resets
    # paths/skip and joins each of its files under each paths entry (paths
    # default [] -> filenames as given), a string contributes one filename
    # split on , ; using the current paths/skip, a sequence recurses through
    # its entries. Empty rendered names are rejected.
    private def self.collect_first_found_term(ctx : KrikriJinja::Context, term : AnyValue,
                                              role_path : String?, state : FirstFoundLookupState,
                                              candidates : Array({String, Array(String)})) : Nil
      case raw = term.raw
      when KrikriJinja::Undefined
        first_found_undefined!(term)
      when Hash
        files_items = first_found_option_items(ctx, raw["files"]?)
        path_items = first_found_option_items(ctx, raw["paths"]?)
        state.pending_paths = nil
        rendered_paths = Krikri::Lookups::FirstFoundSupport.split_items(
          path_items, "the \"paths\" option", ",:;", "',:;'",
          ->(item : String) { first_found_value_origin(item, ctx) })
        state.paths = rendered_paths
        state.skip = if hash_skip = raw["skip"]?
                       kwarg_bool_value(hash_skip, false)
                     else
                       false
                     end
        rendered_files = Krikri::Lookups::FirstFoundSupport.split_items(
          files_items, "the 'files' option", ",;", "',;'",
          ->(item : String) { first_found_value_origin(item, ctx) })
        add_first_found_candidates(ctx, role_path, rendered_files, rendered_paths, candidates)
      when String
        rendered = render_nested(ctx, raw)
        return if rendered.empty?
        if pending = state.pending_paths
          state.paths = Krikri::Lookups::FirstFoundSupport.split_items(
            pending, "the \"paths\" option", ",:;", "',:;'",
            ->(item : String) { first_found_value_origin(item, ctx) })
          state.pending_paths = nil
        end
        filelist = Krikri::Lookups::FirstFoundSupport.split_items(
          [rendered], "files", ",;", "',;'",
          ->(item : String) { first_found_value_origin(item, ctx) })
        add_first_found_candidates(ctx, role_path, filelist, state.paths, candidates)
      when Array, KrikriJinja::TupleValue
        (KrikriJinja.sequence_items(term) || [] of AnyValue).each do |item|
          collect_first_found_term(ctx, item, role_path, state, candidates)
        end
      else
        # A term real's _process_terms rejects ("Invalid term supplied").
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'first_found' failed: Invalid term supplied. A string, dict or list is required, not '#{python_type_name(term)}')."
        )
      end
    end

    private def self.first_found_option_items(ctx : KrikriJinja::Context, value : AnyValue?) : Array(String)
      return [] of String unless value
      return [] of String if value.raw.nil?
      first_found_check_defined!(value)
      rendered = case raw = value.raw
                 when String
                   Krikri.parse_json_or_python_literal(render_nested(ctx, raw))
                 else
                   KrikriJinja.to_json_any(value)
                 end
      Krikri::Lookups::FirstFoundSupport.option_list(rendered).map do |item|
        render_nested(ctx, item)
      end
    end

    private def self.first_found_kwarg_items(ctx : KrikriJinja::Context, value : AnyValue) : Array(String)
      return [] of String if value.raw.nil?
      first_found_check_defined!(value)
      rendered = case raw = value.raw
                 when String
                   Krikri.parse_json_or_python_literal(render_nested(ctx, raw))
                 else
                   KrikriJinja.to_json_any(value)
                 end
      Krikri::Lookups::FirstFoundSupport.option_list(rendered).map do |item|
        render_nested(ctx, item)
      end
    end

    private def self.first_found_check_defined!(value : AnyValue) : Nil
      if items = KrikriJinja.sequence_items(value)
        items.each { |item| first_found_check_defined!(item) }
      else
        case raw = value.raw
        when KrikriJinja::Undefined
          first_found_undefined!(value)
        when Hash
          raw.each_value { |item| first_found_check_defined!(item) }
        end
      end
    end

    private def self.first_found_value_origin(value : String, ctx : KrikriJinja::Context) : String?
      host_name = scope_string(ctx, "inventory_hostname")
      LookupTerms.string_value_origin(value, term_probe_vars(ctx), host_name)
    end

    private def self.add_first_found_candidates(ctx : KrikriJinja::Context, role_path : String?,
                                                files : Array(String), paths : Array(String),
                                                candidates : Array({String, Array(String)})) : Nil
      if paths.empty?
        roots = first_found_default_roots(ctx, role_path)
        files.each { |file| next if file.empty?; candidates << {file, roots} }
      else
        # Real _process_terms order: each path, then each file.
        paths.each do |path|
          next if path.empty?
          roots = LookupPlugins.resolve_first_found_roots(path, role_path)
          files.each { |file| next if file.empty?; candidates << {file, roots} }
        end
      end
    end

    private def self.first_found_default_roots(ctx : KrikriJinja::Context, role_path : String?) : Array(String)
      LookupPlugins.resolve_first_found_default_roots(role_path, scope_string(ctx, "playbook_dir"))
    end

    # An undefined value nested inside a first_found term (e.g.
    # `{'files': [missing_var]}`) must fail the task with the undefined
    # value's own message instead of stringifying to "" and matching the
    # playbook directory.
    private def self.first_found_undefined!(value : AnyValue) : NoReturn
      undefined = value.raw.as(KrikriJinja::Undefined)
      raise KrikriJinja::TemplateError.new(KrikriJinja.undefined_message(undefined), 0,
        kind: KrikriJinja::ErrorKind::Undefined)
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
            spread = KrikriJinja.sequence_items(item) || [item]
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
      if items = KrikriJinja.sequence_items(term)
        return items
      end
      case raw = term.raw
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
      unless source
        if message = CollectionIndex.lookup_removal_message(name)
          return PythonLookupRunner::LookupUnavailableError.new("load",
            "The lookup plugin '#{name}' failed to load: #{message}", chained: false)
        end
        return nil
      end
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
      # errors= option handling). The typed LookupError is what
      # JinjaRenderer#render! re-raises as a hard task failure - same
      # message shape the hand-rolled dispatch raises.
      unless source
        if message = CollectionIndex.lookup_removal_message(name)
          raise PythonLookupRunner::LookupUnavailableError.new("load",
            "The lookup plugin '#{name}' failed to load: #{message}", chained: false)
        end
        raise PythonLookupRunner::LookupError.new("The lookup plugin '#{name}' was not found.")
      end

      # Before the plugin runs, so errors= cannot swallow what ansible
      # raises at load.
      if message = PythonLookupRunner.hashi_vault_load_failure(name)
        raise PythonLookupRunner::LookupError.new(message)
      end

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
        raise ex
      end
      # ansible's lookup()/query() accept only a Sequence from the plugin
      # (is_sequence excludes str/bytes): anything else raises
      # "returned <class 'X'> instead of <class 'list'>".
      unless outcome.sequence
        raise PythonLookupRunner::LookupError.new(
          "The lookup plugin '#{name}' failed: returned #{outcome.type_repr} instead of <class 'list'>")
      end
      result = KrikriJinja.from_json_any(outcome.value)
      items = result.raw.as?(Array(AnyValue))
      return result unless items
      lookup_sequence(items, query_mode, kwargs)
    end
  end
end

Krikri::KrikriJinjaLookups.register
