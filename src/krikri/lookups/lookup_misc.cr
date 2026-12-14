require "json"
require "../lookup_plugins"
require "./subelements_lookup"

module Krikri
  module VariableSubstitutor
    # Miscellaneous lookups (sequence, random_string, merge_variables,
    # subelements, password, csvfile, ini) - extracted verbatim from
    # expression_evaluator.cr (lookup-dispatch split).
    class ExpressionEvaluator
      private def evaluate_lookup_misc(lookup_type : String?, parts : Array(String), kwargs : Array(String), query_mode : Bool = false, spelled_name : String? = nil) : String?
        case lookup_type
        when "sequence"
          # lookup('sequence', 'start=1 end=5 stride=1 format=web%02d')
          # - Ansible's own sequence lookup: generates a numeric
          # range (the classic with_sequence: source), formatted via
          # format= (Python %-style, Crystal's String#% is the same
          # printf-family syntax) when given.
          raw_arg = parts[1]?.try { |part| evaluate(part.strip) }
          return "undefined" unless raw_arg
          evaluate_sequence_lookup(raw_arg, kwargs, query_mode)
        when "indexed_items"
          # lookup('indexed_items', list) - Ansible's own
          # indexed_items lookup: [index, item] pairs (Python's
          # enumerate()), the classic with_indexed_items: source.
          source = parts[1]?.try { |part| evaluate_lookup_term(part.strip) }
          return "undefined" unless source
          lookup_single_element_result(lookup_array(source).map_with_index { |item, i| JSON::Any.new([JSON::Any.new(i.to_i64), item]) }, kwargs, query_mode)
        when "random_choice"
          # random_choice.py returns `[secrets.choice(terms)]`: ONE whole
          # TERM out of the term list, never an element of a flattened
          # one, so a list term is a single choice -
          # query('random_choice', ['one','two']) is [["one","two"]].
          # This arm flat_mapped the terms and sampled one of their
          # ELEMENTS (issue #2754). An empty term list returns the empty
          # sequence, which a plain lookup() renders as [] but a query()
          # as [] too (live-verified vs 2.21.6). The result goes through
          # #lookup_scalar_result so a scalar choice stays plain text
          # ("only") while a list choice keeps Python repr form.
          terms = parts[1..].map { |part| evaluate_lookup_term(part.strip) }
          return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if terms.empty?
          lookup_scalar_result([terms.sample], kwargs, query_mode)
        when "subelements"
          lookup_subelements(parts, kwargs, query_mode)
        when "random_string"
          # Only community.general's FQCN spelling resolves this plugin in
          # real. A bare `random_string` is "The lookup plugin
          # 'random_string' was not found." (ansible's lookup loader searches
          # ansible.builtin plus the ansible_builtin_runtime.yml redirect
          # table, which has no entry for it - issue #2762), so this arm
          # declines the bare name and lets the dispatch's not-found path
          # answer.
          return nil unless spelled_name == "community.general.random_string"
          lookup_random_string(kwargs)
        when "merge_variables"
          lookup_merge_variables(parts, kwargs)
        end
      end

      # lookup('community.general.random_string', length=N, base64=bool, ...)
      # - community.general's random_string lookup: generates a random
      # string on the CONTROLLER for secrets/salts (juju4.pocketid's own
      # `secret: "{{ lookup('community.general.random_string',
      # length=secretlength, base64=secretbase64) }}"`). The generation
      # pipeline lives in LookupPlugins so the krikri-jinja arm runs the
      # same code. The pinned release (12.5.0) has no positional-term check,
      # so real IGNORES search terms and generates from the keyword options
      # alone (live-verified vs 2.21.6 + community.general 12.5.0).
      private def lookup_random_string(kwargs : Array(String)) : String
        opts = kwargs.compact_map do |term|
          key, sep, value = term.partition('=')
          sep.empty? ? nil : {key.strip, evaluate(value)}
        end.to_h
        LookupPlugins.random_string_generate(opts)
      rescue ex : LookupPlugins::RandomStringError
        raise LookupPluginError.new("The lookup plugin 'community.general.random_string' failed: #{ex.message}")
      end

      # lookup('community.general.merge_variables', pattern, ...,
      # pattern_type='suffix', initial_value=[]) - community.general's
      # merge_variables lookup: collects every variable NAME in scope
      # matching the given pattern(s), sorts them alphabetically (the
      # real plugin's documented order), and merges their values in that
      # order (dicts deep-merge, lists concatenate, anything else the
      # later value replaces). The no-match path is the one real roles
      # hit most: thulium_drake.sshd (round 813042) defines
      # sshd_configs: "{{ lookup('community.general.merge_variables',
      # '_sshd_configs__to_merge', pattern_type='suffix',
      # initial_value=[]) }}" where NO variable ends with the suffix -
      # Ansible returns initial_value untouched (rendered, not
      # "undefined"), so `when: sshd_configs | length > 0` skips the
      # task cleanly; unimplemented here, the lookup fell through to the
      # "undefined" fallback and resolve_loop_template turned the
      # literal sentinel into a fatal UndefinedVariableError instead.
      # Scoped to what real roles use: no groups:/override:/dict_merge:
      # cross-host options (same scope decision as random_string).
      private def lookup_merge_variables(parts : Array(String), kwargs : Array(String)) : String
        patterns = parts[1..].map { |part| evaluate(part.strip) }
        return "undefined" if patterns.empty?

        opts = kwargs.compact_map do |term|
          key, sep, value = term.partition('=')
          sep.empty? ? nil : {key.strip, value}
        end.to_h
        pattern_type = opts["pattern_type"]?.try { |raw| evaluate(raw.strip) } || "regex"
        # initial_value: may itself be a template (`initial_value=[]`),
        # so render it through the same machinery before parsing.
        initial = opts["initial_value"]?.try { |raw| Krikri.parse_json_or_python_literal(evaluate(raw.strip)) }

        matched = @vars.keys.select { |name| merge_variables_matches?(name, pattern_type, patterns) }.sort!
        return initial ? initial.to_json : "[]" if matched.empty?

        result = initial
        matched.each do |name|
          result = merge_variables_combine(result, @vars[name])
        end
        result ? result.to_json : "[]"
      end

      private def merge_variables_matches?(name : String, pattern_type : String, patterns : Array(String)) : Bool
        patterns.any? do |pattern|
          case pattern_type
          when "prefix" then name.starts_with?(pattern)
          when "suffix" then name.ends_with?(pattern)
          else               name.matches?(Regex.new(pattern))
          end
        end
      end

      # One merge step for #lookup_merge_variables: nil seed adopts the
      # first value outright, dict+dict deep-merges (later wins on
      # scalar collisions), list+list concatenates, anything else the
      # later value replaces - the real plugin's default merge shape.
      private def merge_variables_combine(current : JSON::Any?, value : JSON::Any) : JSON::Any
        return value unless current
        current_h, value_h = current.as_h?, value.as_h?
        if current_h && value_h
          merged = current_h.dup
          value_h.each do |key, sub|
            merged[key] = merged.has_key?(key) ? merge_variables_combine(merged[key], sub) : sub
          end
          return JSON::Any.new(merged)
        end
        current_a, value_a = current.as_a?, value.as_a?
        return JSON::Any.new(current_a + value_a) if current_a && value_a
        value
      end

      private def lookup_subelements(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('subelements', list_of_dicts, 'subkey', {
        # skip_missing: true}) - Ansible's own subelements lookup. The
        # term shapes, error wording and the pop-the-subkey-out rows all
        # live in Krikri::SubelementsLookup so this arm and krikri-jinja
        # behave identically; an absent subkey fails the lookup unless the
        # third term is a dict with skip_missing.
        terms = parts[1..].map { |part| evaluate_lookup_term(part.strip) }
        begin
          result = Krikri::SubelementsLookup.evaluate(terms)
        rescue ex : Krikri::SubelementsLookup::Error
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'subelements' failed: #{ex.message}"
          )
        end
        # One source dict with one child yields exactly one [parent,
        # child] row - a non-string element, so ansible's _invoke_lookup
        # unwraps it to the row itself (issue #698), not a one-element
        # list of it.
        lookup_single_element_result(result, kwargs, query_mode)
      end

      # Keyword arguments (`file='x.csv', field=1, default='MISSING'`)
      # join the inline key=value tokens; their VALUES are still
      # expressions (quoted literals, vars) and get evaluated here.
      private def parser_lookup_opts(tokens : Array(String), kwargs : Array(String)) : Hash(String, String)
        opts = Hash(String, String).new
        tokens.each do |token|
          k, sep, v = token.partition('=')
          opts[k] = v unless sep.empty?
        end
        kwargs.each do |term|
          k, sep, v = term.partition('=')
          next if sep.empty?
          rendered = evaluate(v.strip) rescue nil
          rendered = nil if rendered == "undefined"
          opts[k] = rendered || v.strip
        end
        opts
      end

      private def evaluate_csvfile_lookup(raw_arg : String, kwargs : Array(String) = [] of String) : String
        tokens = raw_arg.strip.split(/\s+/)
        key = tokens[0]?
        return "undefined" unless key

        opts = parser_lookup_opts(tokens[1..], kwargs)

        file = opts["file"]?
        return "undefined" unless file
        # Ansible's csvfile lookup defaults to a TAB delimiter, not a comma
        # (live-verified vs 2.19.11: a comma file with no delimiter= given
        # finds nothing and answers default).
        delimiter = opts["delimiter"]? || "\t"
        col = opts["col"]?.try(&.to_i) || 1
        default = opts["default"]?

        begin
          File.each_line(resolve_lookup_path(file)) do |line|
            fields = line.split(delimiter)
            next unless fields[0]?.try(&.strip) == key
            return (fields[col]? || "").strip
          end
        rescue
        end
        default || "undefined"
      end

      private def evaluate_ini_lookup(raw_arg : String, kwargs : Array(String) = [] of String) : String
        tokens = raw_arg.strip.split(/\s+/)
        value_key = tokens[0]?
        return "undefined" unless value_key

        opts = parser_lookup_opts(tokens[1..], kwargs)

        file = opts["file"]?
        return "undefined" unless file
        resolved = resolve_lookup_path(file)
        unless File.exists?(resolved)
          # Ansible's ini lookup fails the task when the file cannot be
          # found in any search path - find_file_in_search_path answers
          # None and the plugin raises on it, never falling back to the
          # default or an empty result (live-verified vs 2.19.11: even a
          # `default=` option does not rescue the missing file). It warns
          # with the term as written first. dilerous.vxflex_createcluster
          # drives a with_ini: loop over exactly this missing-file shape,
          # and the failure must reach the task even behind a false when:
          # (the loop source is evaluated before any conditional).
          ResultDisplay.emit_display_warning(
            "Unable to find '#{file}' in expected paths (use -vvvvv to see paths)"
          )
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'ini' failed: Invalid filename None."
          )
        end
        wanted_section = opts["section"]? || "DEFAULT"
        default = opts["default"]?

        begin
          current_section = "DEFAULT"
          File.each_line(resolved) do |raw_line|
            line = raw_line.strip
            next if line.empty? || line.starts_with?(';') || line.starts_with?('#')
            if line.starts_with?('[') && line.ends_with?(']')
              current_section = line[1..-2]
              next
            end
            next unless current_section == wanted_section
            k, sep, v = line.partition('=')
            return v.strip if sep != "" && k.strip == value_key
          end
        rescue
        end
        default || "undefined"
      end

      private def evaluate_sequence_lookup(raw_arg : String, kwargs : Array(String), query_mode : Bool = false) : String
        tokens, opts = parse_sequence_opts(raw_arg)
        tokens.each do |token|
          key, sep, val = token.partition('=')
          opts[key] = val unless sep.empty?
        end

        start = opts["start"]?.try(&.to_i) || 1
        stride = opts["stride"]?.try(&.to_i) || 1
        count = opts["count"]?.try(&.to_i)
        finish = opts["end"]?.try(&.to_i)
        format = opts["format"]?

        # The plugin's own sanity_check: without it a backwards range whose
        # stride is not negative silently became an empty list where real
        # fails the task (issue #2756).
        if message = LookupPlugins.sequence_sanity_error(start, stride, count, finish, format)
          raise LookupPluginError.new("The lookup plugin 'sequence' failed: #{message}")
        end
        return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if count == 0 || stride == 0

        total = LookupPlugins.sequence_total(start, stride, count, finish) || return lookup_scalar_result([] of JSON::Any, kwargs, query_mode)
        values = (0...total).map { |i| start + i * stride }
        # The plugin returns a list of strings: a plain lookup() comma-joins
        # them, query()/wantlist=True keep the list.
        formatted = format ? values.map { |v| (format % v) rescue v.to_s } : values.map(&.to_s)
        lookup_scalar_result(formatted.map { |v| JSON::Any.new(v) }, kwargs, query_mode)
      end

      # Splits the sequence lookup's raw argument into its remaining
      # tokens and an opts hash, handling the plugin's shortcut positional
      # form (`[start-]end[/stride][:format]`: '1-5', '5', '2-10/2',
      # '4:host%02d') - only when the whole first token has no "=" at all,
      # so it doesn't collide with the key=value form's own values (a
      # format= string could itself contain a literal "-").
      private def parse_sequence_opts(raw_arg : String) : {Array(String), Hash(String, String)}
        tokens = raw_arg.strip.split(/\s+/)
        opts = Hash(String, String).new
        if tokens[0]? && !tokens[0].includes?('=') && (shortcut = tokens[0].match(/^(?:(\d+)-)?(\d+)(?:\/(\d+))?(?::(.+))?$/))
          opts["start"] = shortcut[1] if shortcut[1]?
          opts["end"] = shortcut[2]
          opts["stride"] = shortcut[3] if shortcut[3]?
          opts["format"] = shortcut[4] if shortcut[4]?
          tokens = tokens[1..]
        end
        {tokens, opts}
      end

      # The hand-rolled evaluator's arm of Ansible's password lookup. The
      # plugin logic (chars/encrypt/ident/seed, its file format and the
      # /dev/null special case) lives in LookupPlugins so both engines run
      # exactly the same code.
      private def evaluate_password_lookup(raw_arg : String, kwargs : Array(String) = [] of String) : String
        options = Hash(String, JSON::Any).new
        kwargs.each do |token|
          key, separator, value = token.partition('=')
          next if separator.empty?
          rendered = evaluate(value.strip) rescue value.strip
          rendered = value.strip if rendered == "undefined"
          options[key.strip] = JSON::Any.new(rendered)
        end
        LookupPlugins.password_lookup(raw_arg, @vars["role_path"]?.try(&.as_s?), options)
      rescue ex : LookupPlugins::PasswordLookupError
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'password' failed: #{ex.message}"
        )
      end
    end
  end
end
