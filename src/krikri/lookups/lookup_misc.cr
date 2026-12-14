require "json"
require "../lookup_plugins"
require "./subelements_lookup"
require "./merge_variables_lookup"
require "./file_parse_lookups"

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
          # Same FQCN-only resolution as random_string (issue #2763).
          return nil unless spelled_name == "community.general.merge_variables"
          lookup_merge_variables(parts, kwargs, query_mode)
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
      # Scoped to what real roles use: every merge option 12.5.0 added
      # (dict_merge/list_merge/type_conflict_merge/default_merge/
      # list_transformations) plus `override` resolves in
      # Krikri::MergeVariablesLookup (issues #2799, #2809).
      private def lookup_merge_variables(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        patterns = parts[1..].map { |part| evaluate(part.strip) }
        opts = kwargs.compact_map do |term|
          key, sep, value = term.partition('=')
          sep.empty? ? nil : {key.strip, value}
        end.to_h
        # Ansible validates every option before running the plugin, so this
        # happens even when there is no term.
        options = begin
          Krikri::MergeVariablesLookup.build_options(
            merge_variable_option(opts["override"]?),
            merge_variable_option(opts["dict_merge"]?),
            merge_variable_option(opts["list_merge"]?),
            merge_variable_option(opts["type_conflict_merge"]?),
            merge_variable_option(opts["default_merge"]?),
            merge_variable_option(opts["list_transformations"]?))
        rescue ex : Krikri::MergeVariablesLookup::Error
          raise merge_variables_lookup_error(ex)
        end
        # The plugin loops over its terms and returns [] for an empty list
        # (real 12.5.0 has no required-term check).
        return lookup_scalar_result([] of JSON::Any, kwargs, query_mode) if patterns.empty?

        pattern_type = opts["pattern_type"]?.try { |raw| evaluate(raw.strip) } || "regex"
        # initial_value: may itself be a template (`initial_value=[]`),
        # so render it through the same machinery before parsing.
        initial = opts["initial_value"]?.try { |raw| Krikri.parse_json_or_python_literal(evaluate(raw.strip)) }

        result = begin
          Krikri::MergeVariablesLookup.evaluate(@vars, patterns, pattern_type, initial, options,
            ->(text : String) { ResultDisplay.emit_display_warning(text) })
        rescue ex : Krikri::MergeVariablesLookup::Error
          raise merge_variables_lookup_error(ex)
        end
        # The plugin returns ONE element (the merge result, or None when
        # nothing matched and no initial_value was given), so a query() keeps
        # the one-element list while a plain lookup() unwraps it (issue #2763
        # pinned [null] and [{...}] against real).
        lookup_single_element_result([result || JSON::Any.new(nil)], kwargs, query_mode)
      end

      # A merge_variables option value as the plugin receives it: the term
      # text rendered, then parsed back to its real type so a list literal
      # reaches the option as a list rather than as krikri's own text form.
      private def merge_variable_option(raw : String?) : JSON::Any?
        raw.try { |text| Krikri.parse_json_or_python_literal(evaluate(text.strip)) }
      end

      # An ansible-core config-manager rejection (an invalid option choice)
      # ends real's chain with its own cause stanza: the params stanza keeps
      # only the first sentence and the last one carries the "Valid values
      # are" tail. Same shape as ini's rejected `type` (issue #2748).
      private def merge_variables_lookup_error(ex : Krikri::MergeVariablesLookup::Error) : LookupPluginError
        error = LookupPluginError.new(
          "The lookup plugin 'community.general.merge_variables' failed: #{ex.message}")
        error.cause_record = "#{ex.message} #{ex.help_text}" if ex.help_text
        error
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

      # The plugin-facing keyword arguments: Templar consumes wantlist/
      # errors itself, so they never reach the plugin, and each value is
      # still an expression that gets evaluated here (a bare `None` is
      # Python's None, not the text "None").
      private def lookup_plugin_kwargs(kwargs : Array(String)) : Hash(String, String?)
        opts = {} of String => String?
        kwargs.each do |term|
          k, sep, v = term.partition('=')
          next if sep.empty?
          key = k.strip
          next if key.in?("wantlist", "errors")
          raw = v.strip
          if raw.in?("None", "none")
            opts[key] = nil
            next
          end
          rendered = evaluate(raw) rescue nil
          rendered = nil if rendered == "undefined"
          opts[key] = rendered || raw
        end
        opts
      end

      # lookup('csvfile', ...) - the shared csvfile plugin, so both
      # engines answer with the same TAB default, per-term option
      # overrides and error texts (Lookups::FileParseLookups::Csvfile).
      private def evaluate_csvfile_lookup(terms : Array(String), kwargs : Array(String),
                                          query_mode : Bool) : String
        begin
          values = Krikri::Lookups::FileParseLookups::Csvfile.run(
            terms, lookup_plugin_kwargs(kwargs)) { |file| resolve_lookup_path(file) }
        rescue ex : Krikri::Lookups::FileParseLookups::CsvMissingFileError
          ResultDisplay.emit_display_warning(
            "Unable to find '#{ex.name}' in expected paths (use -vvvvv to see paths)"
          )
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'csvfile' failed: expected str, bytes or os.PathLike object, not NoneType"
          )
        rescue ex : Krikri::Lookups::FileParseLookups::Error
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'csvfile' failed: #{ex.message}"
          )
        end
        lookup_scalar_result(values.map { |value| JSON::Any.new(value) }, kwargs, query_mode)
      end

      # lookup('ini', ...) - the shared configparser-backed ini plugin
      # (Lookups::FileParseLookups::Ini), which also fails a file with no
      # section headers or a vanished section exactly as real does.
      private def evaluate_ini_lookup(terms : Array(String), kwargs : Array(String),
                                      query_mode : Bool) : String
        begin
          values = Krikri::Lookups::FileParseLookups::Ini.run(
            terms, lookup_plugin_kwargs(kwargs)) { |file| resolve_lookup_path(file) }
        rescue ex : Krikri::Lookups::FileParseLookups::IniMissingFileError
          # ansible's ini lookup fails the task when the file cannot be
          # found in any search path - find_file_in_search_path answers
          # None and the plugin raises on it, never falling back to the
          # default or an empty result (live-verified: even a `default=`
          # option does not rescue the missing file). It warns with the
          # term as written first. dilerous.vxflex_createcluster drives a
          # with_ini: loop over exactly this missing-file shape, and the
          # failure must reach the task even behind a false when: (the
          # loop source is evaluated before any conditional).
          ResultDisplay.emit_display_warning(
            "Unable to find '#{ex.name}' in expected paths (use -vvvvv to see paths)"
          )
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'ini' failed: Invalid filename None."
          )
        rescue ex : Krikri::Lookups::FileParseLookups::InvalidTypeError
          error = PythonLookupRunner::LookupError.new(
            "The lookup plugin 'ini' failed: #{ex.message}")
          error.cause_record = ex.detail
          raise error
        rescue ex : Krikri::Lookups::FileParseLookups::Error
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'ini' failed: #{ex.message}"
          )
        end
        items = values.map { |value| value.nil? ? JSON::Any.new(nil) : JSON::Any.new(value) }
        lookup_scalar_result(items, kwargs, query_mode)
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
