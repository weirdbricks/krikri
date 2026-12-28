require "json"
require "http/client"
require "uri"
require "./inventory_pattern"
require "./file_url"
require "../plugin_helpers/tls_backend"
require "../lookup_plugins"

module Krikri
  module VariableSubstitutor
    # Scalar-returning lookups (config/env, inventory_hostnames, url, vars) -
    # extracted verbatim from expression_evaluator.cr (lookup-dispatch split).
    class ExpressionEvaluator
      private def evaluate_lookup_scalar(lookup_type : String?, parts : Array(String),
                                         kwargs : Array(String), query_mode : Bool = false,
                                         spelled_name : String? = nil) : String?
        case lookup_type
        when "first_found"
          lookup_first_found_term(parts, kwargs, spelled_name, query_mode)
        when "env"
          lookup_env(parts, kwargs, query_mode)
        when "config"
          lookup_config(parts, kwargs, query_mode)
        when "inventory_hostnames"
          lookup_inventory_hostnames(parts, kwargs, query_mode)
        when "url"
          lookup_url(parts, kwargs, query_mode)
        when "vars"
          lookup_vars(parts, kwargs, query_mode)
        end
      end

      # Shared lookup keyword-option helpers. Option values are templated
      # raw text; quoted literals are unquoted, bare expressions evaluated.
      private def lookup_option_value_text(raw_value : String) : String
        value = raw_value.strip
        if literal = quoted_string_literal(value)
          if text = literal.as_s?
            return text
          end
        end
        rendered = evaluate(value) rescue nil
        return rendered if rendered && rendered != "undefined"
        value
      end

      private def lookup_option_raw(kwargs : Array(String), key : String) : String?
        kwargs.each do |part|
          name, sep, raw = part.strip.partition('=')
          next if sep.empty?
          return lookup_option_value_text(raw) if name.strip.downcase == key.downcase
        end
        nil
      end

      # The Python type name a term would have (ansible's native_type_name).
      private def lookup_native_type_name(value : JSON::Any) : String
        case raw = value.raw
        when Nil     then "NoneType"
        when Bool    then "bool"
        when Int64   then "int"
        when Float64 then "float"
        when String  then Krikri.bigint_digits(raw) ? "int" : "str"
        when Array   then "list"
        when Hash    then "dict"
        else              "object"
        end
      end

      # type(term) as an ansible wrapped error prints it: lazy containers
      # carry ansible's concrete lazy class, scalars their plain type name.
      private def lookup_term_python_type(value : JSON::Any) : String
        case value.raw
        when Array
          "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>"
        when Hash
          "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict'>"
        else
          "<class '#{lookup_native_type_name(value)}'>"
        end
      end

      # type(term).__name__ for an object-attribute error (env's missing
      # 'split'): lazy containers name their concrete lazy class.
      private def lookup_term_object_type_name(value : JSON::Any) : String
        case value.raw
        when Array then "_AnsibleLazyTemplateList"
        when Hash  then "_AnsibleLazyTemplateDict"
        else            lookup_native_type_name(value)
        end
      end

      # Python's str.split()[0]: the first whitespace-delimited word, using
      # Unicode whitespace like str.split(); nil for an empty/whitespace-only
      # string (the caller then raises IndexError's wording).
      private def lookup_first_whitespace_word(raw : String) : String?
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

      # lookup('first_found', ...) - every positional term is fed through
      # first_found's _process_terms order: mappings carry files/paths/skip,
      # strings name files, nested lists recurse; the first existing file wins.
      private def lookup_first_found_term(parts : Array(String), kwargs : Array(String),
                                          spelled_name : String?, query_mode : Bool = false) : String
        terms = [] of JSON::Any
        parts[1..].each do |part|
          terms << first_found_params(part)
        end
        # The params variable's own leaves carry their declarations into
        # this render (see #with_lookup_params_container).
        first_term = parts[1]?
        result = VarSubstitutor.with_lookup_params_container(first_term, @vars) do
          evaluate_first_found_terms(terms, spelled_name, first_found_skip_option(kwargs))
        end
        return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if result == "[]"
        lookup_scalar_result([JSON::Any.new(result)], kwargs, query_mode)
      end

      private def lookup_env(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        default_kwarg = kwargs.find(&.strip.downcase.starts_with?("default="))
        if parts.size < 2
          return lookup_scalar_result([] of JSON::Any, kwargs, query_mode)
        end
        lookup_terms_sequence(parts, kwargs, query_mode) do |term|
          value = evaluate_lookup_term(term.strip)
          raw = value.raw
          unless raw.is_a?(String) && Krikri.bigint_digits(raw).nil?
            raise PythonLookupRunner::LookupError.new(
              "The lookup plugin 'env' failed: '#{lookup_term_object_type_name(value)}' object has no attribute 'split'"
            )
          end
          # ansible's env plugin reads only `term.split()[0]`, splitting on
          # all whitespace; an empty term is Python's IndexError.
          name = lookup_first_whitespace_word(raw) || raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'env' failed: list index out of range"
          )
          if env_value = ENV[name]?
            env_value
          elsif default_kwarg
            # Ansible's env lookup falls back to its `default=` option for a
            # missing variable, and the option value is TEMPLATED like the
            # vars lookup's (`lookup('env', 'X', default='fallback')`
            # renders "fallback", live-verified vs 2.19.11). The
            # `default=undef()` shape evaluates to ansible's undefined
            # marker with the plugin's own hint ("The environment variable
            # 'X' is not set."): a strict consumer fails the task with it
            # and `is defined` answers False - philnewm.houdini probes its
            # download credentials with `lookup('env', 'SIDEFX_CLIENT_ID',
            # default=undef()) is defined` and must fail the play when the
            # env vars are absent. The lenient "undefined" sentinel alone
            # cannot express the strict side, so the provenance rides in
            # @lookup_undef_default for the bare-call renderers to raise
            # with (see evaluate_bare_lookup_call).
            evaluated = evaluate(default_kwarg.split("=", 2)[1].strip)
            @lookup_undef_default = name if evaluated == "undefined"
            evaluated
          else
            ""
          end
        end
      end

      private def lookup_config(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String # ameba:disable Metrics/CyclomaticComplexity
        # lookup('config', 'OPTION'[, 'OPTION2', ...], wantlist=True) -
        # Ansible's own config lookup plugin, returning the resolved value
        # of one or more ansible.cfg / ANSIBLE_* settings from the
        # CONTROLLER (controller-side, plugin-scoped connection/ssh options
        # included). A plain lookup() joins all-string values with ",",
        # keeps a non-string/empty result in list form, and query()/
        # wantlist=True always keep the list (ansible's _invoke_lookup).
        options = {} of String => String
        kwargs.each do |part|
          key, sep, raw = part.strip.partition('=')
          next if sep.empty?
          k = key.strip
          next if k.downcase.in?("wantlist", "errors")
          options[k] = lookup_option_value_text(raw)
        end
        on_missing = options["on_missing"]? || "error"
        unless on_missing.in?("error", "skip", "warn")
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'config' failed: Invalid value '#{on_missing}' for config 'on_missing' for 'config' lookup plugin."
          )
        end
        show_origin = if options.has_key?("show_origin")
                        LookupPlugins.parse_bool(options["show_origin"]) || false
                      else
                        false
                      end
        plugin_kwargs = {} of String => String
        options.each do |k, v|
          next if k.downcase.in?("on_missing", "show_origin")
          plugin_kwargs[k] = v
        end

        values = [] of JSON::Any
        parts[1..].each do |part|
          term = evaluate_lookup_term(part.strip)
          unless term.raw.is_a?(String) && Krikri.bigint_digits(term.raw.as(String)).nil?
            raise PythonLookupRunner::LookupError.new(
              "The lookup plugin 'config' failed: Invalid setting identifier, #{lookup_python_str(term)} is not a <class 'str'>, its a #{lookup_term_python_type(term)}."
            )
          end
          config_name = term.raw.as(String)
          begin
            value, origin = lookup_config_value_and_origin(config_name, plugin_kwargs)
          rescue ex : PythonLookupRunner::LookupError
            message = ex.message || ""
            config_prefix = "The lookup plugin 'config' failed: "
            if on_missing != "error" && message.starts_with?("#{config_prefix}No config definition exists for ")
              if on_missing == "warn"
                ResultDisplay.emit_display_warning("Skipping #{config_name}: #{message[config_prefix.size..]}")
              end
              next
            end
            raise ex
          end
          values << (show_origin ? JSON::Any.new([value, JSON::Any.new(origin)]) : value)
        end
        lookup_scalar_result(values, kwargs, query_mode)
      end

      # The config lookup's resolved value plus origin: shared definitions
      # come from LookupPlugins, with the common connection/ssh plugin-scoped
      # options layered in before falling through to its unknown-option error.
      private def lookup_config_value_and_origin(name : String, plugin_kwargs : Hash(String, String)) : {JSON::Any, String}
        plugin_type = plugin_kwargs["plugin_type"]?.try(&.strip).presence
        plugin_name = plugin_kwargs["plugin_name"]?.try(&.strip).presence
        if plugin_type == "connection" && plugin_name == "ssh"
          if pair = lookup_ssh_config_value_and_origin(name)
            return pair
          end
        end
        LookupPlugins.ansible_config_value_and_origin(name, plugin_kwargs)
      end

      # Common connection/ssh option definitions (default/env/vars/types from
      # ansible's ssh.py documentation); variables take precedence over env
      # over the default, matching ConfigManager.
      private def lookup_ssh_config_value_and_origin(name : String) : {JSON::Any, String}?
        case name
        when "ssh_executable"
          lookup_config_plugin_option(["ansible_ssh_executable"], ["ANSIBLE_SSH_EXECUTABLE"], JSON::Any.new("ssh"), "string")
        when "port"
          lookup_config_plugin_option(["ansible_port", "ansible_ssh_port"], ["ANSIBLE_REMOTE_PORT"], JSON::Any.new(nil), "int")
        when "remote_user"
          lookup_config_plugin_option(["ansible_user", "ansible_ssh_user"], ["ANSIBLE_REMOTE_USER"], JSON::Any.new(nil), "string")
        when "private_key_file"
          lookup_config_plugin_option(["ansible_private_key_file", "ansible_ssh_private_key_file"], ["ANSIBLE_PRIVATE_KEY_FILE"], JSON::Any.new(nil), "string")
        when "host_key_checking"
          lookup_config_plugin_option(["ansible_host_key_checking", "ansible_ssh_host_key_checking"], ["ANSIBLE_HOST_KEY_CHECKING", "ANSIBLE_SSH_HOST_KEY_CHECKING"], JSON::Any.new(true), "bool")
        when "pipelining"
          lookup_config_plugin_option(["ansible_pipelining", "ansible_ssh_pipelining"], ["ANSIBLE_PIPELINING", "ANSIBLE_SSH_PIPELINING"], JSON::Any.new(false), "bool")
        when "timeout"
          lookup_config_plugin_option(["ansible_ssh_timeout"], ["ANSIBLE_TIMEOUT", "ANSIBLE_SSH_TIMEOUT"], JSON::Any.new(10_i64), "int")
        else
          return nil
        end
      end

      private def lookup_config_plugin_option(var_names : Array(String), env_names : Array(String),
                                              default : JSON::Any, kind : String) : {JSON::Any, String}
        var_names.each do |var_name|
          if value = @vars[var_name]?
            next if value.raw.nil?
            if converted = lookup_config_plugin_cast(value, kind)
              return {converted, "var: #{var_name}"}
            end
          end
        end
        env_names.reverse_each do |env_name|
          if raw = ENV[env_name]?
            if converted = lookup_config_plugin_cast(JSON::Any.new(raw), kind)
              return {converted, "env: #{env_name}"}
            end
          end
        end
        {default, "default"}
      end

      private def lookup_config_plugin_cast(value : JSON::Any, kind : String) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
        case kind
        when "string"
          case raw = value.raw
          when String  then value
          when Bool    then JSON::Any.new(raw ? "True" : "False")
          when Int64   then JSON::Any.new(raw.to_s)
          when Float64 then JSON::Any.new(raw.to_s)
          else              return nil
          end
        when "int"
          case raw = value.raw
          when Int64  then value
          when String then raw.strip.to_i64?.try { |int| JSON::Any.new(int) }
          when Bool   then JSON::Any.new(raw ? 1_i64 : 0_i64)
          else             return nil
          end
        when "bool"
          case raw = value.raw
          when Bool   then value
          when String then JSON::Any.new(AnsibleConfig.boolean(raw))
          when Int64  then JSON::Any.new(raw != 0)
          else             return nil
          end
        else
          return nil
        end
      end

      private def lookup_inventory_hostnames(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('inventory_hostnames', pattern[, pattern2, ...],
        # wantlist=True) - Ansible's own inventory_hostnames lookup
        # plugin over variables['groups'] (see InventoryPatterns). Zero
        # terms match nothing (no synthetic 'all').
        terms = parts[1..].compact_map do |part|
          evaluate(part.strip).presence
        end
        return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if terms.empty?

        groups = @vars["groups"]?.try(&.as_h?) || {} of String => JSON::Any
        named = InventoryPatterns.groups_from_vars(groups)
        hosts = InventoryPatterns.pattern_hosts(terms, named)
        lookup_scalar_result(hosts.map { |host| JSON::Any.new(host) }, kwargs, query_mode)
      end

      private def lookup_url(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('url', url_expr, wantlist=True) - Ansible's own
        # url lookup plugin, fetching a URL from the CONTROLLER (same
        # controller-side rule as env/first_found above). Entirely
        # unimplemented before - fell through to "undefined", so
        # cloudalchemy.prometheus's own checksum-pinning idiom
        # (`lookup('url', '.../sha256sums.txt', wantlist=True) |
        # list`, then looping over each line to find the right
        # architecture's checksum) never populated a real checksum -
        # `checksum:` on the subsequent get_url: task compared against
        # the literal string "undefined", always failing. The url_expr
        # itself is commonly a `+`-concatenation of literals and
        # variables (`'https://...v' + prometheus_version + '/...'`),
        # so it's rendered via the full #evaluate (not
        # #resolve_plus_operand, which only understands a single
        # operand) rather than a bare variable/literal lookup.
        return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if parts.size < 2

        # Ansible's `lookup()` Jinja function only returns a real
        # LIST when the call site explicitly passes `wantlist=True` -
        # otherwise it comma-joins the plugin's own (always-list)
        # result into a single plain STRING. split_lines=False (or any
        # non-true boolean spelling, invalid ones cast to false by
        # ansible's non-strict bool option conversion) returns the WHOLE
        # response body as one untouched string - diodonfrost.puppet_agent
        # feeds a PGP key through it into apt_key. The default line split
        # is Python str.splitlines() via the shared fetch_url_lines.
        split_lines = lookup_option_bool(kwargs, "split_lines", true)
        lines = [] of JSON::Any
        parts[1..].each do |part|
          url = evaluate(part.strip)
          lines.concat(fetch_url_lines(url, split_lines: split_lines).map { |line| JSON::Any.new(line) })
        end
        # The plugin returns one entry per line of every term;
        # query()/wantlist=True keep that list, a plain lookup()
        # comma-joins it and an empty response stays an empty list - all
        # of it ansible's _invoke_lookup convention, which a query() call
        # used to miss (it came back as the joined STRING wrapped in a
        # one-element list).
        lookup_scalar_result(lines, kwargs, query_mode)
      end

      private def lookup_vars(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('vars', 'variable_name'[, 'other_name', ...]) - Ansible's own
        # vars lookup plugin: an INDIRECT variable lookup, the name itself
        # coming from an expression (commonly a computed string).
        if parts.size < 2
          return lookup_scalar_result([] of JSON::Any, kwargs, query_mode)
        end
        default_kwarg = kwargs.find(&.strip.downcase.starts_with?("default="))
        default_value : JSON::Any? = nil
        if default_kwarg
          raw_default = default_kwarg.split("=", 2)[1].strip
          evaluated_default = evaluate_lookup_term(raw_default)
          # An explicit default=none (Python None) counts as absent, as in
          # ansible's vars lookup (`default is None` -> undefined).
          default_value = evaluated_default unless evaluated_default.raw.nil?
        end
        values = [] of JSON::Any
        parts[1..].each do |part|
          term = evaluate_lookup_term(part.strip)
          raw_name = term.raw
          unless raw_name.is_a?(String) && Krikri.bigint_digits(raw_name).nil?
            detail = "Variable name must be 'str' not '#{lookup_native_type_name(term)}'."
            error = PythonLookupRunner::LookupError.new("The lookup plugin 'vars' failed: #{detail}")
            error.cause_record = "#{detail}\nOrigin: <unknown>\n\n#{lookup_python_str(term)}"
            raise error
          end
          var_name = raw_name
          resolved = @lookup.resolve(var_name)
          if resolved
            # Ansible's vars lookup runs the found value through the templar
            # before returning it (see sscheib.openwrt_extroot's
            # lookup('ansible.builtin.vars', '_ext_quiet_assert')).
            values << @lookup.rerender_var_value(resolved, var_name)
          elsif default_value
            values << default_value
          else
            # ansible-core 2.21.6 vars.py wording, live-verified.
            raise UndefinedVariableError.new("No variable named '#{var_name}' was found.")
          end
        end
        lookup_scalar_result(values, kwargs, query_mode)
      end

      # Fetches *url* through LookupPlugins.fetch_url_lines, the one
      # implementation both engines share (redirects, the redirect budget,
      # the file: branch and ansible's failure wording). A failure raises
      # the hand-rolled arm's own LookupPluginError.
      private def fetch_url_lines(url : String, split_lines : Bool = true) : Array(String)
        LookupPlugins.fetch_url_lines(url, split_lines)
      rescue ex : PythonLookupRunner::LookupError
        raise LookupPluginError.new(ex.message.to_s)
      end
    end
  end
end
