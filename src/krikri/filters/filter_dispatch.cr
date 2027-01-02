require "json"
require "../filter_signatures"
require "../param_sentinels"
require "../plugin_failure"
require "../python_keyword_suggestion"
require "../unknown_filter"
require "./filter_names"

module Krikri
  module VariableSubstitutor
    # The `case filter_name` dispatch behind FilterEngine#apply - every supported
    # filter's implementation branch (REGEX_FILTER_CALL, the name/args parser,
    # serves only this dispatch's unknown-filter error message)
    class FilterEngine
      # The name part includes dots so a collection-qualified unknown
      # filter WITH arguments (`nephelaiio.plugins.sorted_get(overrides)`)
      # reports its full dotted name in the unknown-filter error, exactly
      # as Ansible names it - `\w+` alone stopped at the first dot,
      # so the whole `name(args)` text became the "filter name" in the
      # message. Implemented dotted names DO exist (the ansible.utils
      # family dispatches under its FQCN spelling), and this regex
      # matches them whole, so the dotted name reaches the dispatch.
      REGEX_FILTER_CALL = /^([\w.]+)\s*\((.*)\)$/m

      # Apply a single filter to a value.
      # Example: myvar | default('value')
      #
      # Any exception a filter's own body raises surfaces as the
      # FilterFailureError every caller already turns into a clean task
      # failure, wrapped the way ansible-core 2.21 words it: "The filter
      # plugin '<fqcn>' failed: <cause>" (live-verified: `'abc' |
      # regex_replace('[', '')` inside a task param fails "Finalization of
      # task args for 'ansible.builtin.file' failed: Error while resolving
      # value for 'path': The filter plugin 'ansible.builtin.regex_replace'
      # failed: unterminated character set at position 0"). Before this a
      # bare ArgumentError escaped the dispatch entirely and CRASHED the
      # run with an unhandled exception on the `when:`/`failed_when:`/
      # assert paths, which have no generic rescue of their own.
      def apply(value : JSON::Any, filter_expr : String, chain_root : String? = nil) : JSON::Any
        dispatch_filter(value, filter_expr, chain_root)
      rescue ex : UndefinedVariableError | RenderExpressionError | KrikriJinja::TemplateError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::TemplateSyntaxError | UnknownFilterError | FilterPluginError | TestPluginError | IpAddrCore::IpError | PipeLookupError | FirstFoundLookupError | PythonLookupRunner::LookupError
        # Templating, lookup and test/filter-PLUGIN failures carry their own
        # wording at the caller (see executor_run_loop's `when:` rescues);
        # only a built-in filter's own raise gets the wrapper. UnknownFilterError
        # covers FilterFailureError, so an already-wrapped failure re-raises
        # unchanged instead of gaining a second prefix.
        raise ex
      rescue ex : VariableSubstitutor::FilterCore::SetOperandError
        detail = ex.message || "filter failed"
        message = PluginFailure.message("filter", filter_plugin_display_name(filter_expr), detail)
        raise Krikri::FilterPluginError.new(message, detail, ex.chained? ? detail : nil)
      rescue ex : Exception
        message = ex.message || "filter failed"
        raise ex if message.starts_with?("The filter plugin '")
        raise FilterFailureError.new(PluginFailure.message("filter", filter_plugin_display_name(filter_expr), message))
      end

      # The FQCN ansible-core names a filter plugin by in its error wrapper:
      # core filters are registered as `ansible.builtin.<name>` (so a bare
      # `| regex_replace` still reports the fully-qualified spelling), while
      # a dotted spelling (ansible.utils.*, community.general.*) is already
      # the resolved plugin name.
      private def filter_plugin_display_name(filter_expr : String) : String
        stripped = filter_expr.strip
        name = stripped.match(REGEX_FILTER_CALL).try(&.[1]) || stripped
        # json_query is supplied by community.general on this host and
        # ansible's loader reports every spelling (bare, ansible.builtin.*,
        # community.general.*) as that plugin (UF-004).
        if name == "json_query" || name == "ansible.builtin.json_query" || name == "community.general.json_query"
          return "community.general.json_query"
        end
        return name if name.includes?('.')
        "ansible.builtin.#{name}"
      end

      # Python's `list(seq)` as the `join`/`first`/`last` filters do it: a
      # JSON array stays itself, a dict iterates over its KEYS, a string
      # per CHARACTER (a bigint-marked string IS the integer, see
      # Krikri.bigint_sentinel, not text to iterate), and everything else
      # raises the TypeError wording ansible-core reports - live-verified
      # against 2.21.6 for None, int, bool and float (issue #1781). The
      # message is raised bare so #apply wraps it as "The filter plugin
      # '<fqcn>' failed: ...", exactly like Python's own filter
      # exceptions.
      private def python_iterable_items(value : JSON::Any, reversible : Bool = false) : Array(JSON::Any)
        # `last` drives reversed(seq) in Jinja's do_last, whose TypeError names
        # "not reversible" where list(seq) and the other iterable filters name
        # "not iterable" (live-verified vs 2.21.6).
        kind = reversible ? "reversible" : "iterable"
        case raw = value.raw
        when Array then value.as_a
        when Hash  then raw.keys.map { |key| JSON::Any.new(key) }
        when String
          raise "'int' object is not #{kind}" if Krikri.bigint_digits(raw)
          raw.chars.map { |char| JSON::Any.new(char.to_s) }
        when Nil     then raise "'NoneType' object is not #{kind}"
        when Bool    then raise "'bool' object is not #{kind}"
        when Float64 then raise "'float' object is not #{kind}"
        when Int64   then raise "'int' object is not #{kind}"
        else              raise "'#{raw.class}' object is not #{kind}"
        end
      end

      # Python's type name for the operand of a non-iterable filter failure.
      private def python_iterable_type_name(value : JSON::Any) : String
        case raw = value.raw
        when Nil          then "NoneType"
        when Bool         then "bool"
        when Float64      then "float"
        when Int64, Int32 then "int"
        when String       then Krikri.bigint_digits(raw) ? "int" : "str"
        when Array        then "list"
        when Hash         then "dict"
        else                   raw.class.to_s
        end
      end

      # Ansible's reverse filter returns text reversed, sequences reversed,
      # and wraps the TypeError of any other operand as "argument must be
      # iterable: ..." (live-verified vs 2.21.6).
      private def reverse_python_value(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Array
          JSON::Any.new(raw.reverse)
        when Hash
          JSON::Any.new(raw.keys.reverse!.map { |key| JSON::Any.new(key) })
        when String
          raise "argument must be iterable: 'int' object is not iterable" if Krikri.bigint_digits(raw)
          JSON::Any.new(raw.reverse)
        else
          raise "argument must be iterable: '#{python_iterable_type_name(value)}' object is not iterable"
        end
      end

      # combine/lists_mergeby's shared kwarg pre-parse: `recursive=` and
      # `list_merge=` are read as raw TEXT (not #split_positional_and_kwargs)
      # because `recursive` must arrive at the krikri-jinja registration as a
      # real Bool - its text form would be truthy to the registration's
      # `truthy?`. Returns {recursive, list_merge, positional args in order}.
      private def parse_combine_kwargs(filter_args : String) : {Bool, String, Array(String)}
        recursive = false
        list_merge = "replace"
        positional = [] of String
        split_top_level_args(filter_args).each do |arg|
          part = arg.strip
          m = part.match(/^recursive\s*=\s*(.+)$/)
          if m
            v = m[1].strip.downcase
            recursive = v == "true" || v == "1"
          else
            m = part.match(/^list_merge\s*=\s*(.+)$/)
            if m
              list_merge = m[1].strip.delete("'\"")
            else
              positional << part
            end
          end
        end
        {recursive, list_merge, positional}
      end

      # The positional argument that names map's inner filter, or nil when the
      # call has only `name=value` keyword arguments (Jinja's prepare_map only
      # treats args[0] as the filter name; a kwargs-only call has none).
      private def map_inner_filter_name(filter_args : String) : String?
        split_top_level_args(filter_args).each do |arg|
          part = arg.strip
          next if part.empty? || part.match(/^[A-Za-z_]\w*\s*=(?!=)/)
          return parse_filter_arg(part)
        end
        nil
      end

      private def dispatch_filter(value : JSON::Any, filter_expr : String, chain_root : String? = nil) : JSON::Any
        @chain_root = chain_root if chain_root
        # `ansible.builtin.`-prefixed filter names (a real, if uncommon,
        # spelling - Ansible's own core filters are all reachable
        # via this FQCN too, not just the bare name) never matched any
        # `case filter_name` branch below at all, silently falling to
        # the unknown-filter passthrough - found live via
        # prometheus.prometheus.prometheus's own `map('ansible.builtin.
        # fileglob') | flatten | map('ansible.builtin.realpath')` chain
        # (round 30). Stripped once here so every filter branch below
        # matches either spelling.
        filter_expr = filter_expr.lchop("ansible.builtin.") if filter_expr.starts_with?("ansible.builtin.")
        filter_name = filter_expr.partition('(')[0].strip
        if STRINGIFYING_FILTERS.includes?(filter_name)
          key_only = KEY_ONLY_STRINGIFYING_FILTERS.includes?(filter_name) && value.raw.is_a?(Hash)
          strict_render_deferred_leaves(value, skip_hash_values: key_only)
        end
        # The ansible.utils ipaddr family's FQCN spelling (`| ansible.utils.
        # ipaddr`) dispatches under the dotted name itself (see the family
        # branch below); the BARE spelling (`| ipaddr`) must never resolve:
        # it is not a core filter and real ansible-core fails it ("Syntax
        # error in template: No filter named 'ipaddr'.") against the
        # ansible.netcommon release krikri pins (8.1.0), which ships no
        # ipaddr plugin and no redirect to ansible.utils - bersace.dockerdns
        # round, issue #335, the same treatment ipwrap gets (#134). The
        # ansible.netcommon FQCN spellings stay dotted (and therefore
        # unknown, see the family branch) for that same release, #2499.
        # Deliberately NO "strip to the bare name, like ansible.builtin."
        # carve-out here.
        # Same treatment for community.general's collection-qualified
        # spellings (`| community.general.lists_mergeby`) - a community.
        # general filter is commonly reachable both ways, so gate the
        # strip on a bare name this dispatch actually implements and let a
        # genuinely-unknown `community.general.foo` still error with the
        # full FQCN in the message, as Ansible names it.
        if filter_expr.starts_with?("community.general.")
          rest = filter_expr.lchop("community.general.")
          bare = rest.match(/^(\w+)/).try(&.[1])
          filter_expr = rest if bare && KNOWN_FILTER_NAMES.includes?(bare)
        end

        if match = filter_expr.match(REGEX_FILTER_CALL)
          filter_name = match[1]
          filter_args = match[2]
        else
          filter_name = filter_expr
          filter_args = ""
        end

        case filter_name
        when "fileglob"
          # Ansible's ansible.builtin.fileglob LOOKUP plugin, usable
          # as a filter via `map('ansible.builtin.fileglob')` (distinct
          # from the separate `with_fileglob:` loop keyword, which
          # TaskExecutor#resolve_fileglob already handles). Ansible
          # returns the empty list for a pattern matching no files (not
          # an error) - without this, an unrecognized filter name fell
          # to the passthrough below, leaving the RAW glob pattern
          # string as if it were already a real, matched file path.
          # No sort: Ansible's fileglob lookup (this is the lookup-as-filter
          # form) returns glob.glob() results in raw readdir order, not
          # sorted - sorting would diverge from real ansible output.
          JSON::Any.new(Dir.glob(as_string(value)).map { |pth| JSON::Any.new(pth) })
        when "realpath"
          # Non-strict like os.path.realpath: a path whose final component
          # does not exist is still resolved lexically (issue #2866).
          JSON::Any.new(FilterCore.realpath(as_string(value)))
        when "default", "d"
          # "d" is Jinja2/Ansible's extremely common shorthand alias for
          # "default" (linux-system-roles uses it pervasively - 268
          # occurrences combined across just the logging and journald
          # roles: `inner_item.suffix | d('conf')`, `__rsyslog_enabled |
          # d(false)`, etc). Unrecognized before this, "d(...)" fell to
          # the unknown-filter passthrough below, silently returning the
          # *original* (often undefined) value unchanged instead of the
          # default - masked whenever the value happened to already be
          # defined (the passthrough and a real default filter agree in
          # that case), but any genuinely-undefined value stayed
          # undefined instead of getting its default, appearing as
          # "undefined"/empty text at the template-rendering layer.
          #
          # The 2-arg boolean form (`default(fallback, true)`) also needs
          # to treat any FALSY value as needing the default, not just
          # undefined/nil/empty-string (what undefined? alone catches) -
          # a real int 0 or bool false slipped through here previously.
          # Found via geerlingguy.php's own `pm.max_requests = {{
          # item.pool_pm_max_requests | default(500, true) }}`: a real
          # int 0 (meaning "unlimited" - a legitimate, deliberately-set
          # value, not a mistake) is falsy, so Ansible replaces it
          # with 500 here; this filter previously only ever checked
          # undefined?, leaving the real int 0 in place.
          #
          # The argument is read BEFORE the undefined check, because real
          # validates its type as the filter's first statement - an undefined
          # value with a bad boolean argument fails on the argument, not on
          # the fallback (issue #2487).
          display_name = filter_plugin_display_name(filter_expr)
          boolean_arg = default_boolean_arg?(filter_args, display_name)
          if undefined?(value) || (boolean_arg && !truthy?(value))
            resolve_default_arg(filter_args, display_name)
          else
            value
          end
        when "upper"
          undefined_passthrough?(value) ? value : transform_string(value, &.upcase)
        when "lower"
          undefined_passthrough?(value) ? value : transform_string(value, &.downcase)
        when "capitalize"
          transform_string(value, &.capitalize)
        when "title"
          transform_string(value) { |text| text.split.map(&.capitalize).join(" ") }
        when "trim"
          undefined_passthrough?(value) ? value : transform_string(value, &.strip)
        when "dirname"
          # Ansible/Jinja2 filter (Python's os.path.dirname) -
          # entirely unimplemented, so it fell through to the unknown-
          # filter passthrough (returning the full path unchanged), found
          # via geerlingguy.mysql's own "Ensure error log directory
          # exists": `path: "{{ mysql_log_error | dirname }}"` with
          # `state: directory`. Left unchanged, that created a directory
          # at the *full* log-error path itself ("/var/log/mysql/
          # mysql.err") rather than its parent ("/var/log/mysql"), so
          # mysqld's own attempt to open its error log at that same path
          # found a directory instead of a file and failed to start.
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.dirname(as_string(value)))
        when "basename"
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.basename(as_string(value)))
        when "win_basename"
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.win_basename(as_string(value)))
        when "win_dirname"
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.win_dirname(as_string(value)))
        when "win_splitdrive"
          # ntpath.splitdrive's 2-tuple, rendered as the [drive, tail] list
          # real ansible returns from `{{ path | win_splitdrive }}`.
          if undefined_passthrough?(value)
            value
          else
            drive, tail = FilterCore.win_splitdrive(as_string(value))
            JSON::Any.new([JSON::Any.new(drive), JSON::Any.new(tail)])
          end
        when "length", "count"
          # Python's len() on a None/float/int/bool input raises
          # TypeError, which Ansible wraps as "The filter plugin
          # 'ansible.builtin.length' failed: object of type 'NoneType'
          # has no len()" (lotusnoir.apps_consul_exporter round 5210000:
          # first_found errors='ignore' no-match -> None -> `params |
          # length > 0` in a when:, real fails the task, krikri's raw
          # raise got the generic "Error while evaluating conditional:"
          # prefix instead of the filter-plugin wrapper).
          begin
            JSON::Any.new(length_of(value).to_i64)
          rescue ex : FilterPluginError
            raise ex
          rescue ex
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.length", ex.message || "filter failed"),
              ex.message || "filter failed")
          end
        when "replace"
          args = parse_filter_args(filter_args)
          # jinja2's do_replace requires `old` and `new`; a missing one is
          # Python's own TypeError, never a silent no-op/delete (issue
          # #2732). An undefined operand still passes through unrendered.
          if !undefined_passthrough?(value) && args.size < 2
            missing = args.empty? ? "old" : "new"
            cause = "do_replace() missing 1 required positional argument: '#{missing}'"
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.replace", cause), cause)
          end
          # The args.size < 2 raise above already covers this branch (it only
          # runs for a non-undefined operand), so gsub is unconditional here.
          undefined_passthrough?(value) ? value : transform_string(value) { |text| text.gsub(args[0], args[1]) }
        when "split"
          # Python's str.split(sep, maxsplit): an explicit separator is
          # literal (empty fields survive, an empty separator is a
          # ValueError), no separator / an explicit None splits on
          # whitespace runs, and a non-negative maxsplit keeps the
          # remainder as the last field (issue #2724). An explicit None
          # maxsplit is TypeError, never the default -1. A non-string
          # operand is str.split's own descriptor TypeError.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["sep", "maxsplit"])
          separator_value = kwargs["sep"]? || positional[0]?
          separator = if separator_value.nil? || separator_value.raw.nil?
                        nil
                      elsif (text = separator_value.as_s?) && !Krikri.bigint_digits(text)
                        text
                      else
                        raise "must be str or None, not #{split_separator_type_name(separator_value)}"
                      end
          maxsplit_value = kwargs["maxsplit"]? || positional[1]?
          maxsplit = if maxsplit_value.nil?
                       -1_i64
                     elsif (raw = maxsplit_value.raw).is_a?(Bool)
                       raw ? 1_i64 : 0_i64
                     elsif (number = maxsplit_value.as_i64?)
                       number
                     else
                       raise "'#{python_arg_type_name(maxsplit_value)}' object cannot be interpreted as an integer"
                     end
          text = if (raw_text = value.as_s?) && !Krikri.bigint_digits(raw_text)
                   raw_text
                 else
                   raise "descriptor 'split' for 'str' objects doesn't apply to a '#{lazy_python_type_name(value)}' object"
                 end
          JSON::Any.new(FilterCore.split_string(text, separator, maxsplit).map { |part| JSON::Any.new(part) })
        when "sort"
          # Jinja2's do_sort(value, reverse=False, case_sensitive=False,
          # attribute=None), which ansible.builtin.sort exposes: the
          # positional slots are real, an unknown keyword is refused by
          # CPython before do_sort's body runs, and Python's sorted()
          # refuses a mixed-type list instead of imposing an order
          # (issue #2729, live-verified vs 2.21.6).
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          if unknown = kwargs.keys.find { |key| !{"reverse", "case_sensitive", "attribute"}.includes?(key) }
            raise PythonKeywordSuggestion.unexpected_keyword("do_sort", unknown,
              ["environment", "value", "reverse", "case_sensitive", "attribute"])
          end
          reverse = truthy?(positional[0]? || kwargs["reverse"]? || JSON::Any.new(false))
          case_sensitive = truthy?(positional[1]? || kwargs["case_sensitive"]? || JSON::Any.new(false))
          attribute_arg = positional[2]? || kwargs["attribute"]?
          attribute = nil
          if attribute_arg && !attribute_arg.raw.nil?
            if (text = attribute_arg.raw.as?(String)) && !Krikri.bigint_digits(text)
              attribute = text
            else
              items = python_iterable_items(value)
              if (first = items.first?)
                word = sort_attribute_wording_json(attribute_arg)
                raise "object of type '#{sort_type_name(first)}' has no attribute #{word}"
              end
            end
          end
          JSON::Any.new(sort_json(python_iterable_items(value), reverse: reverse,
            case_sensitive: case_sensitive, attribute: attribute))
        when "version_sort"
          # community.general.version_sort (issue #3012): sorted(value,
          # key=LooseVersion, reverse=False), shared with the engine
          # registration through FilterCore.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["reverse"])
          reverse = truthy?(positional[0]? || kwargs["reverse"]? || JSON::Any.new(false))
          FilterCore.version_sort(value, reverse)
        when "unique"
          seen = Set(String).new
          JSON::Any.new(as_array(value).select { |item| seen.add?(item.to_json) })
        when "flatten"
          # flatten(levels=none, skip_nulls=true) - Ansible's own
          # filter (not standard Jinja2): flattens nested lists, by
          # default completely (levels=none), skipping null items by
          # default. Both the `{{ }}` engine registration and the
          # hand-rolled evaluator route through this branch. Found
          # live-verifying prometheus.prometheus.node_exporter: its own
          # _common role's checksum-file parsing (`... | map(
          # 'regex_findall', ...) | map('flatten') | map('reverse')`)
          # needs this to collapse each line's single
          # `[[checksum, filename]]` match-list down to a flat
          # `[checksum, filename]` pair before `reverse` swaps it into
          # `[filename, checksum]` for `dict()`.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          FilterSignatures.check!(FilterSignatures::FLATTEN, positional.size, kwargs.keys)
          levels = kwargs["levels"]? || positional[0]?
          skip_nulls_arg = kwargs["skip_nulls"]? || positional[1]?
          skip_nulls = skip_nulls_arg ? truthy?(skip_nulls_arg) : true
          # Real flatten (core.py's `for element in mylist`) iterates
          # whatever container it receives, so a DICT operand iterates to
          # its KEYS - and only the operand: core.py's is_sequence is a
          # Sequence check, which a dict nested inside the input fails,
          # so nested dicts stay ordinary items there. #as_array reduced
          # the dict operand to [], so `vars | flatten(levels=1) |
          # select('match', '^default_java_') | list` - kaos2oak.java's
          # own loop source, round 5300002 (Ansible's `vars` magic var is
          # always a dict) - returned empty and the task silently
          # skipped, failing the play downstream on the missing variable.
          # A STRING operand iterates to its CHARACTERS the same way
          # (`for element in "..."` is Python's own per-char iteration,
          # live-verified vs ansible-playbook 2.19.11: a str-typed
          # combined-list var like timorunge.custom_nginx's
          # `custom_nginx_all_directories` - GitHub issue #282 - yields
          # one file item per character, not one per directory), a char
          # is never a Sequence so the levels machinery below never
          # recurses on it, and #as_array's non-array coercion turned
          # this operand into [] instead.
          JSON::Any.new(flatten_python_array(python_iterable_items(value), levels, skip_nulls))
        when "reverse"
          reverse_python_value(value)
        when "join"
          # Jinja2's do_join is `sep.join(map(str, value))`: a str operand
          # iterates per CHARACTER and a dict over its KEYS, but a
          # non-iterable operand raises Python's TypeError instead of
          # yielding an empty string. as_array's lenient `[]` coercion used
          # to swallow every non-array operand, which is what let a
          # `--check` run of thechip911.hardening pass a task real ansible
          # fails: a skipped `command:` registers a result with no
          # `stderr`, so `ssh_version.stderr | regex_search(...)` is None
          # and the join raises "'NoneType' object is not iterable" (issue
          # #1781). Live-verified against ansible-core 2.21.6 for None,
          # int, bool and float.
          sep = filter_args.strip.empty? ? "" : parse_filter_arg(filter_args)
          items = python_iterable_items(value)
          JSON::Any.new(items.map { |v| as_string(v) }.join(sep))
        when "list"
          # Jinja's do_list is Python's list(): a dict yields its KEYS (never
          # its values, so a deferred dict member must stay unread), a string
          # per CHARACTER, and any non-iterable raises the "'<type>' object
          # is not iterable" TypeError that #apply wraps as the filter-plugin
          # failure (live-verified vs ansible-core 2.21.6; issue #3985).
          JSON::Any.new(python_iterable_items(value))
        when "first"
          # Jinja2's `first`/`last` (do_first/do_last) take `list(seq)`
          # first, so they accept exactly the iterables `join` does: a
          # plain string per CHARACTER (`"hello" | first` -> "h"), a dict
          # over its KEYS, and any other operand is Python's TypeError
          # rather than nil. python_iterable_items carries that wording
          # ("'NoneType' object is not iterable", issue #1781), which
          # #apply wraps as "The filter plugin '<fqcn>' failed: ...".
          # `as_array`'s lenient `[]` used to swallow every
          # non-array operand, so a --check run of andrewrothstein.
          # miniconda passed a task real ansible fails: a skipped
          # `command:` registers a result whose stdout is "", and
          # `"" | regex_search(version_output, '\1')` is None (no match),
          # making `| first` raise (issue #2441, live-verified vs
          # ansible-core 2.21.6).
          #
          # An empty sequence - the empty ARRAY as well as the empty
          # STRING - raises the StopIteration wording instead, matching
          # do_first: `next(iter(seq))` against an empty sequence. That
          # surfaces to a real playbook run as a hard "No first item,
          # sequence was empty." task-arg error the moment anything
          # (`.split`, `.join`, ...) touches the result. Found
          # benchmarking robertdebock.mount_options (round 140): a
          # corrupted `opts: ",nodev"` from `ansible_mounts |
          # selectattr(...) | first` on an empty match silently flowed
          # through as `nil` before this fix, failing much LATER with a
          # confusing, unrelated mount(8) error instead of failing
          # immediately with a clear message at the actual source task.
          # The raise is FilterFailureError, not a bare Exception: the
          # filter WAS found and ran, it just failed - and the typed
          # class is what routes the failure through Ansible's own
          # wording channels (the task-arg finalization chain wrapping
          # it "Error while resolving value for 'KEY': ...", issue #548,
          # and the conditional/loop channels instead of an untyped
          # exception crashing the whole run). StopIteration is NOT a
          # Python AnsibleFilterError, so the message carries no "The
          # filter plugin ... failed" wrapper - real words it bare
          # (lean_delivery.jmeter, live-probed vs 2.19.11).
          items = python_iterable_items(value)
          raise FilterFailureError.new("No first item, sequence was empty.") if items.empty?
          items.first
        when "last"
          items = python_iterable_items(value, reversible: true)
          raise FilterFailureError.new("No last item, sequence was empty.") if items.empty?
          items.last
        when "min"
          items = python_iterable_items(value)
          raise FilterFailureError.new("No aggregated item, sequence was empty.") if items.empty?
          jinja_extreme(items, prefer_less: true) || JSON::Any.new(nil)
        when "max"
          items = python_iterable_items(value)
          raise FilterFailureError.new("No aggregated item, sequence was empty.") if items.empty?
          jinja_extreme(items, prefer_less: false) || JSON::Any.new(nil)
        when "int"
          # A BIGINT_SENTINEL_PREFIX-marked string IS an integer too wide
          # for Int64 (see Krikri::BIGINT_SENTINEL_PREFIX) - Python's
          # int(x) on an int is the identity, so the marked value passes
          # through unchanged (its digits stay available to every later
          # renderer/comparison).
          if value.raw.is_a?(String) && Krikri.bigint_digits(value.raw.as(String))
            return value
          end
          # Jinja2's own `int` filter (do_int) truncates a native
          # float/int directly (Python's `int(42.5) == 42`) - going
          # through #as_string first (as this used to do unconditionally)
          # turns a Float64 into its own decimal-point STRING repr
          # ("256.0"), and Crystal's strict `String#to_i64?` rejects any
          # decimal point outright, always falling to the `|| 0_i64`
          # default. `{{ 256.0 | int }}` (or ANY float, not just one
          # arriving via a division result) rendered "0" instead of
          # "256". Found via geerlingguy.swap's own check-size.yml
          # (`(stat.size / 1024 / 1024) | int`) once division itself was
          # fixed - a division result is always a float in Jinja2,
          # so nearly every `int`-filtered division hit this. A numeric
          # string still falls through to the string-parsing path below,
          # itself widened to accept "42.5"-style decimal strings the
          # same way Jinja2 does (int() on the string fails, falls
          # back to int(float(value))).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["base", "default"])
          default = kwargs["default"]? || positional[0]? || JSON::Any.new(0_i64)
          base = kwargs["base"]?.try(&.as_i64?) || positional[1]?.try(&.as_i64?) || 10_i64
          do_int(value, default, base)
        when "float"
          # A BIGINT_SENTINEL_PREFIX-marked wide integer overflows
          # Float64 more often than not (any RSA modulus). Python's
          # float(int) raises OverflowError("int too large to convert to
          # float") there and Ansible fails the task with it - the old
          # `to_f64? || 0.0` silently answered 0.0, a WRONG value (e.g.
          # `m | float > 1e300` rendered False where ansible fails the
          # task). The in-range spellings keep converting normally.
          if digits = value.raw.as?(String).try { |text| Krikri.bigint_digits(text) }
            f = digits.to_f64?
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.float", "int too large to convert to float"),
              "int too large to convert to float") if f.nil?
            JSON::Any.new(f)
          else
            case raw = value.raw
            when Int64, Int32
              JSON::Any.new(raw.to_f64)
            when Float64
              JSON::Any.new(raw)
            else
              JSON::Any.new(KrikriJinja.parse_python_float(as_string(value)) || 0.0)
            end
          end
        when "string"
          JSON::Any.new(as_string(value))
        when "bool"
          # Shared with the krikri-jinja registration so the two `bool`
          # implementations cannot drift (see KrikriJinjaFilters.ansible_bool).
          JSON::Any.new(KrikriJinjaFilters.ansible_bool(value))
        when "abs"
          # A marked wide integer abs()'s exactly like Python's: the
          # sign comes off the decimal text, magnitude untouched.
          if digits = value.raw.as?(String).try { |text| Krikri.bigint_digits(text) }
            JSON::Any.new(Krikri.bigint_sentinel(digits.lstrip('-')))
          else
            case raw = value.raw
            when Int64, Int32 then JSON::Any.new(raw.abs)
            when Bool         then JSON::Any.new(raw ? 1i64 : 0i64)
            when Float64      then JSON::Any.new(raw.abs)
            else
              raise "bad operand type for abs(): '#{sum_operand_type(value)}'"
            end
          end
        when "map"
          # map(attribute='x') or map('filtername', ...args) - real
          # Jinja2's map() has both forms; only attribute= was
          # implemented before. Real bug found benchmarking geerlingguy.
          # nfs's own "Ensure directories to export exist" task:
          # `nfs_exports | map('split') | map('first') | unique` (pulling
          # just the directory-path column out of each raw "/path
          # *(opts)" export line) silently no-op'd on the filter-name
          # form, leaving the WHOLE export line - options text included
          # - as the `file:` module's `path:`, creating a garbage
          # directory instead of the real export path. Recurses into
          # #apply for each item so any already-implemented filter (not
          # just split/first) works as a map() argument too -
          # parse_filter_args already strips the surrounding quotes off
          # a filter-name form's first argument ('split' -> "split"),
          # the same as any other quoted filter argument.
          #
          # The REST of the inner args (any actual filter arguments
          # beyond the filter name itself, e.g. the pattern in
          # `map('regex_findall', '^(...)$')`) must come from
          # split_top_level_args, not parse_filter_args - that one
          # preserves the original quote characters verbatim, where
          # parse_filter_args destructively strips them (needed for a
          # bare value, wrong here since inner_expr gets RE-PARSED by
          # #apply below, and an unquoted regex pattern full of its own
          # parens/`+`/`.` got misread as a bare expression instead of
          # a string literal). Real bug found live-verifying
          # prometheus.prometheus.node_exporter: `map('regex_findall',
          # '^([a-fA-F0-9]+)\\s+(.+)$')` silently became `regex_findall`
          # called with an effectively empty pattern, matching the
          # empty string at every position instead of the real
          # checksum/filename pairs.
          if attr = parse_kwarg(filter_args, "attribute")
            map_items = value.raw.is_a?(Hash) ? python_iterable_items(value) : as_array(value)
            # Jinja's prepare_map pops attribute= and default= and refuses
            # any remaining kwarg ("Unexpected keyword argument '<name>'")
            # - but only once `if value:` has passed, so a falsy operand
            # never reaches the check, and only for the pure attribute
            # form: a positional filter argument sends the kwargs to the
            # inner filter instead (issue #3819's precedence). The bare
            # raise gets #apply's plugin-failure wrapper naming map
            # (issue #3820).
            positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
            if positional.empty? && truthy?(value)
              if unknown = kwargs.keys.find { |key| !{"attribute", "default"}.includes?(key) }
                raise "Unexpected keyword argument '#{unknown}'"
              end
            end
            # A deferred leaf (see #strict_render_deferred_leaves) extracted
            # by map(attribute=...) is genuinely ACCESSED here -
            # Ansible renders it (and fails on an undefined-bottoming
            # template), and so did this engine before the chain head
            # stopped eagerly raising on the whole structure. Strict
            # re-render keeps that failure; already-rendered values pass
            # through the marker check untouched.
            JSON::Any.new(map_items.map do |item|
              # Ansible resolves a dotted attribute path through nested dicts,
              # not as one literal key.
              found = dotted_attr_value(item, attr)
              # An absent attribute is the strict undefined MARKER under
              # ansible-core 2.19+, so a consumer of the extracted list (a
              # `list`/`first`/`join` further down) fails the task with
              # "object of type '<type>' has no attribute '<part>'" where
              # this pipeline answered null (live-verified vs 2.21.6). Same
              # miss signal as selectattr_matches? - the strict probe owns
              # the wording (issue #2380).
              KrikriJinja.note_miss if found.nil?
              extracted = found || JSON::Any.new(nil)
              if (vars = @vars) && (raw_s = extracted.try(&.raw.as?(String))) &&
                 (raw_s.includes?("{{") || raw_s.includes?("{%") || raw_s.includes?("{#")) &&
                 !chain_root_unsafe? && !UnsafeValues.verbatim?(raw_s)
                JSON::Any.new(VarSubstitutor.new(vars: vars).strict_render(raw_s))
              else
                extracted
              end
            end)
          elsif inner_name = map_inner_filter_name(filter_args)
            inner_args = split_top_level_args(filter_args)[1..].join(", ")
            inner_expr = inner_args.empty? ? inner_name : "#{inner_name}(#{inner_args})"
            map_items = value.raw.is_a?(Hash) ? python_iterable_items(value) : as_array(value)
            JSON::Any.new(map_items.map do |item|
              begin
                apply(item, inner_expr)
              rescue ex : FilterFailureError
                # A filter that RAN and failed keeps its own failure wording
                # ("No first item, ...", the inner filter's plugin wrapper),
                # never map's wrapper - live-verified vs 2.21.6.
                raise ex
              rescue ex : UnknownFilterError | UnknownTestError
                cause = ex.message.to_s
                # A filter/test name passed to map() is resolved at runtime
                # by Jinja, so an unknown inner name is the OUTER map filter's
                # failure ("The filter plugin 'ansible.builtin.map' failed:
                # No filter named 'nosuchf'."). Letting the inner error escape
                # made ConditionalEvaluator classify it as a plain "Syntax
                # error in expression" for a when: clause.
                raise Krikri::FilterPluginError.new(
                  PluginFailure.message("filter", "ansible.builtin.map", cause), cause)
              end
            end)
          elsif truthy?(value)
            # Jinja's prepare_map indexes args[0] in the non-attribute branch
            # before iterating (and only after `if value:`), so a missing
            # filter argument - including a kwargs-only call - is map's own
            # plugin failure (issue #3938).
            raise "map requires a filter argument"
          else
            JSON::Any.new([] of JSON::Any)
          end
        when "select"
          apply_select(value, filter_args, false, "select")
        when "reject"
          apply_select(value, filter_args, true, "reject")
        when "selectattr"
          # selectattr('mount', 'equalto', mount.path) - dev-sec
          # os_hardening's own way of picking a single ansible_facts.mounts
          # entry out by its `mount` field, then chained into `| list |
          # first`. An unknown explicit test name is validated by the
          # select-family helpers and reported as the filter plugin's own
          # failure, matching real Jinja's runtime resolution.
          apply_selectattr(value, filter_args, false, "selectattr")
        when "rejectattr"
          # rejectattr('stat.exists') - the inverse of selectattr, with
          # the same argument shape, but its own no-test-given default
          # differs from selectattr's: Jinja2 3.x's own no-test
          # default for rejectattr is truthiness of the attribute value
          # (see the "truthy" case in selectattr_matches?), not
          # selectattr's "defined" presence check - a `stat.exists:
          # false` entry is perfectly well-defined but must still be
          # picked (rejected) here. Ansible's idiom for "run only if
          # ALL of a registered
          # looped stat:'s results say the file exists":
          # `_concat_stat.results | rejectattr('stat.exists') | list |
          # length == 0` - rejectattr picks out the results whose
          # stat.exists is falsy; an empty picked list means nothing is
          # missing. Found via round 813028's
          # volker-raschek.certificate_authority, whose shared
          # concatenate.yml helper task file gates a task exactly this
          # way - rejectattr was entirely unrecognized before, so the
          # when: hard-failed and the task was always skipped, even when
          # every stat'd file genuinely existed.
          apply_selectattr(value, filter_args, true, "rejectattr")
        when "to_datetime"
          # to_datetime('%b %d, %Y') - dev-sec os_hardening's own
          # password-ageing verification parses `chage -l`'s date output
          # this way, then subtracts two of them for a day-count assert.
          # Ansible's default format (no argument) is
          # '%Y-%m-%d %H:%M:%S'. Represented as a tagged JSON object
          # (epoch seconds) rather than a native type FilterEngine has no
          # concept of - ExpressionEvaluator's `-` operator (ARC:
          # combine_minus) knows to recognize and subtract two of these
          # into a timedelta, itself tagged the same way so `.days`
          # dotted access on the result works via the ordinary Hash-key
          # path.
          parse_to_datetime(value, filter_args.strip.empty? ? "%Y-%m-%d %H:%M:%S" : parse_filter_arg(filter_args))
        when "sum"
          # sum(attribute='packages', start=[]) - Jinja2's sum()
          # filter, entirely unimplemented before (fell through to the
          # unknown-filter passthrough, returning the *selected items
          # themselves* unchanged rather than summing/concatenating
          # them). With a list-valued start:, this concatenates each
          # item's attribute value (or the item itself, with no
          # attribute=) onto start - openstack.ansible-hardening's own
          # package install/removal tasks build their final package
          # list this way (`stig_packages_rhel7 | selectattr(...) |
          # selectattr(...) | sum(attribute='packages', start=[])`).
          # With a numeric start: (Jinja2's own default, 0), sums
          # the values/attributes as numbers instead. The reduction follows
          # CPython's builtin sum(), i.e. operator.add from start: a list
          # start concatenates and a non-list item is Python's own TypeError,
          # a string start is refused outright (sum() never joins), and a
          # dict start has no + at all (live-verified vs 2.21.6, issue
          # #2803 - the old branch silently coerced every non-list item to an
          # empty list and every container/string start to a number).
          attr = parse_kwarg(filter_args, "attribute")
          start_value = parse_kwarg_expr(filter_args, "start") || JSON::Any.new(0_i64)
          items = python_iterable_items(value).map do |item|
            if path = attr
              # sum(attribute=) resolves a dotted path exactly like map's
              # attribute form, and the reduction CONSUMES the value: an
              # absent segment is Jinja2's strict undefined marker, so
              # real 2.21.6 fails with "object of type 'dict' has no
              # attribute 'n'" where a bare `item[attr]?` miss became a
              # null this engine summed as 0 (and a non-dict item raised
              # Crystal's own JSON arity error instead). The miss goes on
              # the shared signal counter so the strict probe re-evaluates
              # the span and owns the wording, the same route
              # map/selectattr take (issue #2772).
              found = dotted_attr_value(item, path)
              KrikriJinja.note_miss if found.nil?
              found || JSON::Any.new(nil)
            else
              item
            end
          end

          if (start_string = start_value.raw.as?(String)) && !Krikri.bigint_digits(start_string)
            # CPython's sum() checks the start value's type before adding
            # anything, so even an EMPTY iterable fails here.
            raise "sum() can't sum strings [use ''.join(seq) instead]"
          elsif start_value.raw.is_a?(Array)
            result = start_value.as_a.dup
            items.each do |item|
              if item_array = item.as_a?
                result.concat(item_array)
              else
                raise "can only concatenate list (not \"#{sum_operand_type(item)}\") to list"
              end
            end
            JSON::Any.new(result)
          elsif start_value.raw.is_a?(Hash)
            # dict + anything has no Python meaning; real reaches the generic
            # operator error naming the controller's lazy dict wrapper.
            if item = items.first?
              raise "unsupported operand type(s) for +: '_AnsibleLazyTemplateDict' and '#{sum_operand_type(item)}'"
            end
            start_value
          else
            total = numeric(start_value)
            any_float = start_value.raw.is_a?(Float64)
            left_type = any_float ? "float" : "int"
            items.each do |item|
              any_float ||= item.raw.is_a?(Float64)
              left_type = "float" if any_float
              unless item.raw.is_a?(Int64 | Int32 | Float64 | Bool)
                raise "unsupported operand type(s) for +: '#{left_type}' and '#{sum_operand_type(item)}'"
              end
              total += numeric(item)
            end
            # Jinja2 keeps sum() of all-int items an int (`[1,2,3] |
            # sum` renders "6", not "6.0") - only a float input makes the
            # result a float.
            any_float ? JSON::Any.new(total) : JSON::Any.new(total.to_i64)
          end
        when "combine"
          # combine(other1, other2, ..., recursive=False, list_merge='replace')
          # - dict merge, later positional arguments win on key collisions.
          # dev-sec os_hardening chains several of these (`sysctl_config |
          # combine(sysctl_custom_config | default({})) | combine(...)`) to
          # layer per-OS overrides on top of role defaults; was previously
          # entirely unimplemented (fell through to the `else` passthrough
          # below), silently discarding every merge-in argument.
          #
          # Routes through the ONE native krikri-jinja `combine` registration
          # via #delegate_to_jinja_filter, with the positional dicts as
          # varargs. The kwarg parsing stays here (see #parse_combine_kwargs
          # for why it can't use #split_positional_and_kwargs): `recursive`
          # must arrive as a real Bool - the text "false" would be truthy to
          # the registration's `truthy?`. Contract enforced by
          # test/unit/lazy_dict_templating_test.cr (recursive deep-merge plus
          # every list_merge mode against ansible-core 2.19).
          recursive_arg, list_merge_arg, positional_args = parse_combine_kwargs(filter_args)
          jinja_kwargs = Hash(String, JSON::Any).new
          jinja_kwargs["recursive"] = JSON::Any.new(recursive_arg)
          jinja_kwargs["list_merge"] = JSON::Any.new(list_merge_arg)
          delegate_to_jinja_filter(
            "combine", value, jinja_kwargs,
            positional_args.map { |arg_expr| resolve_expression(arg_expr) },
          )
        when "lists_mergeby"
          # lists_mergeby(list2, list3, ..., 'key', recursive=False,
          # list_merge='replace') - community.general's own filter:
          # merges two or more lists of dicts into a single
          # list, resolving items that share the same merge-key value
          # by merging their dicts together (later lists win on
          # collisions, exactly like `combine`'s later-positional-wins;
          # `recursive=` and `list_merge=` carry combine's same
          # merge semantics). Items whose key value appears in only
          # one list pass through untouched; result order is by merge-key
          # value (see FilterCore.lists_mergeby - upstream ends with
          # `sorted(d.values(), key=itemgetter(index))`).
          # Routes through the ONE native krikri-jinja `lists_mergeby`
          # registration via #delegate_to_jinja_filter, same as
          # combine/dict2items; the merge key is resolved and passed as the
          # LAST vararg, the position the registration's signature expects.
          # The validation contract (non-list pre-index arguments, non-dict
          # items, invalid list_merge; keyless items are skipped) lives in
          # the registration, enforced by test/unit/lists_mergeby_test.cr
          # through this delegated path.
          recursive_arg, list_merge_arg, positional_args = parse_combine_kwargs(filter_args)
          if positional_args.any? { |part| part.matches?(/\A[A-Za-z_]\w*\s*=(?!=)/) }
            KrikriJinjaFilters.raise_plugin_failure("filter", "community.general.lists_mergeby",
              "'recursive' and 'list_merge' are the only valid keyword arguments.")
          end
          # Upstream raises AnsibleFilterError("At least one list and
          # index are needed.") when len(terms) < 2 (community.general
          # lists_mergeby.py): the piped list alone is one term with no
          # merge key, and the task fails on that wording rather than
          # silently merging nothing (issue #3804).
          raise "At least one list and index are needed." if positional_args.empty?
          merge_key = resolve_expression(positional_args.pop)
          jinja_kwargs = Hash(String, JSON::Any).new
          jinja_kwargs["recursive"] = JSON::Any.new(recursive_arg)
          jinja_kwargs["list_merge"] = JSON::Any.new(list_merge_arg)
          delegate_to_jinja_filter(
            "lists_mergeby", value, jinja_kwargs,
            positional_args.map { |arg_expr| resolve_expression(arg_expr) } + [merge_key],
          )
        when "strftime"
          # strftime(second=None, utc=False) - ansible-core's
          # strftime filter takes the PIPED value as the FORMAT string
          # and the epoch seconds as the first positional argument
          # (ansible-core source: `def strftime(string_format, second=None,
          # utc=False)`). Live-verified against 2.19.11:
          #   `'\%Y-\%m-\%d' | strftime(0, 'UTC')` -> "1970-01-01"
          # and the pre-2.19 idiom `ts | to_datetime | strftime('%H:%M')`
          # (piped datetime, format as the argument) now FAILS upstream
          # with "Invalid value for epoch value" - so the same shape
          # fails the task here too rather than rendering with the old
          # piped-as-epoch convention. No argument means "now" on both
          # engines (nondeterministic by design; benchmark plays that
          # need byte-stable output always pass an epoch).
          # Formatting uses Crystal's Time#to_s directive subset - the
          # same documented subset krikri_jinja_filters.cr's registration spells
          # out (Python-only %-d/%-m/%f render literally, they don't
          # raise).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["utc"])
          epoch_arg = positional[0]?
          utc_arg = positional[1]? || kwargs["utc"]?
          # Real order of operations: the epoch argument is validated
          # FIRST (float(second) inside strftime()), so the old
          # `ts | to_datetime | strftime('%H:%M')` idiom - piped datetime,
          # format as the epoch argument - fails with "Invalid value for
          # epoch value (%H:%M)" (live-verified against 2.19.11), NOT an
          # error about the format. A non-string piped value with no
          # epoch argument only fails later inside time.strftime().
          unless epoch_arg.nil? || epoch_arg.raw == nil
            epoch_txt = as_string(epoch_arg)
            seconds = epoch_txt.to_i64? || epoch_txt.to_f64?.try(&.to_i64)
            raise "Invalid value for epoch value (#{epoch_txt})" if seconds.nil?
          end
          unless value.raw.is_a?(String)
            raise "strftime: string_format must be a string (#{as_string(value).inspect})"
          end
          fmt = value.as_s
          # Python truthiness for the utc flag: anything but nil/false/0
          # /empty-string is truthy (real `if utc:` - so the literal
          # string 'UTC' IS truthy, and so is the string 'false').
          utc_truthy = case raw = utc_arg.try(&.raw)
                       when Nil     then false
                       when Bool    then raw
                       when Int64   then raw != 0
                       when Float64 then raw != 0.0
                       when String  then !raw.empty?
                       else              true
                       end
          time = if seconds
                   utc_truthy ? Time.unix(seconds) : Time.unix(seconds).to_local
                 else
                   utc_truthy ? Time.utc : Time.local
                 end
          JSON::Any.new(time.to_s(fmt))
        when "random"
          # Jinja2's do_random: an int operand means "random int less
          # than this" (Python's randrange), a sequence operand means
          # "random element" (choice), and a `seed=` kwarg makes both
          # deterministic. Found missing via lean_delivery.jenkins_slave's
          # own password generation:
          # `65534 | random(seed=inventory_hostname)` - a register:'d
          # password must come out IDENTICAL on every idempotent rerun on
          # the same host, which is exactly what the seed pins down.
          #
          # Delegates to the ONE native krikri-jinja `random` registration
          # (krikri_jinja_filters.cr) via #delegate_to_jinja_filter, same
          # seed= kwarg shape. Seeded runs use PyRandom on both engines, so
          # krikri and ansible-playbook produce the SAME value for the same
          # seed; unseeded runs stay NONdeterministic on both.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["seed", "start", "step"])
          args = positional.map(&.to_json)
          ["start", "step", "seed"].each do |name|
            if kwarg = kwargs[name]?
              args << "#{name}=#{kwarg.to_json}"
            end
          end
          result = KrikriJinja.evaluate_expression(
            "__value__ | random(#{args.join(", ")})", {"__value__" => value},
            host_context: JinjaHostContext.new(@vars || Hash(String, JSON::Any).new)
          )
          return result || JSON::Any.new(nil)
        when "dict2items"
          # dict2items(key_name='key', value_name='value') - Ansible's
          # own filter (NOT standard Jinja2; upstream Python/Jinja2 reject it as
          # "No filter named 'dict2items'"),
          # converts a dict to a list of {key: k, value: v} items so
          # `loop: "{{ my_dict | dict2items }}"` can iterate. dev-sec
          # os_hardening's own `os_hardening_set_os_variables.yml` uses
          # exactly this shape (`with_dict` semantics) to walk a flat
          # `{mount_point: {mode: ..., owner: ...}}` config.
          #
          # Routes through the ONE native krikri-jinja `dict2items`
          # registration (krikri_jinja_filters.cr) via
          # #delegate_to_jinja_filter. Contract enforced by
          # test/unit/filter_engine_test.cr:
          # insertion order, kwarg overrides, empty list for a non-dict
          # input, and undefined-input rejection handled upstream by
          # Krikri.undefined_filter_chain_source (the strict-undefined
          # entry points fire before any filter - including this one -
          # ever sees the value).
          key_name = parse_kwarg(filter_args, "key_name") || "key"
          value_name = parse_kwarg(filter_args, "value_name") || "value"
          delegate_to_jinja_filter(
            "dict2items", value,
            {"key_name" => key_name, "value_name" => value_name},
          )
        when "items2dict"
          # items2dict(key_name='key', value_name='value') - the inverse
          # of dict2items: takes a list of dicts (each having a `key_name`
          # field and a `value_name` field) and produces a single dict
          # mapping key_name -> value_name. Ansible's own filter,
          # same Python-ansible-only status.
          #
          # Routes through the ONE native krikri-jinja `items2dict`
          # registration (krikri_jinja_filters.cr) via
          # #delegate_to_jinja_filter, the same shape as dict2items.
          # Arbitrated against ansible-core 2.19.11: a non-string
          # key (`{'key': 1}`) must stringify (Ansible renders
          # `{"1": "x"}`) and a null input must raise (Ansible:
          # "items2dict requires a list, got NoneType instead").
          # The silent skip of non-dict or
          # missing-field elements (stricter in Ansible 2.19, which
          # raises) is the shared, spec-locked krikri contract on both
          # sides - both engines deliberately
          # tolerate a malformed element rather than fail the whole
          # filter (test/unit/filter_engine_test.cr). Undefined-input
          # rejection still happens upstream in
          # Krikri.undefined_filter_chain_source, before any filter runs.
          key_name = parse_kwarg(filter_args, "key_name") || "key"
          value_name = parse_kwarg(filter_args, "value_name") || "value"
          delegate_to_jinja_filter(
            "items2dict", value,
            {"key_name" => key_name, "value_name" => value_name},
          )
        when "regex_search"
          # regex_search(pattern, *group_refs) - Ansible's own
          # filter (not standard Jinja2): searches *pattern* anywhere in
          # value (Python re.search, not a full match). No match at all
          # resolves to Python None/JSON null - matching Ansible
          # exactly (it returns None, NOT undefined), so a downstream
          # `is not none` test sees the miss (buluma.cve_2024_3094's own
          # list-form failed_when gates on exactly that, round 189) and
          # `| default(...)` without a truthy second arg does NOT fire,
          # same as Jinja. A caller chaining `| first` on a no-match
          # fails the way Ansible's `None | first` does, instead of
          # silently succeeding on bogus data. Found via konstruktoid-
          # hardening's own `sshd_version.stderr_lines |
          # regex_search('OpenSSH_(...)', '\\1') | first` (extracting the
          # installed OpenSSH version) - previously unimplemented and
          # falling through to the `else` passthrough below, returning
          # `sshd_version.stderr_lines` *itself* unfiltered as "the
          # version", which downstream `is version(...)` comparisons then
          # read nonsense out of.
          # The semantics (group-ref grammar, the
          # always-a-list group_ref return, no-match -> null, the
          # multiline/ignorecase kwargs) live in the SHARED
          # FilterCore.regex_search core that the krikri-jinja-side
          # registration (krikri_jinja_filters.cr) calls too (see
          # FilterCore's comment for the full arbitrated contract). Every
          # positional
          # arg after the pattern is a group ref and contributes one
          # element of the returned list (Ansible's `*args` shape -
          # datadog.dd's parse-version.yml passes six refs on one call
          # and reads all six; only the first used to be collected here,
          # issue #1111). Ansible takes multiline/ignorecase as kwargs,
          # so kwarg-shaped args
          # are excluded from the positional group-ref slot here.
          positional_raw, kwargs = split_filter_args_with_kwargs(filter_args)
          if positional_raw.empty? && !kwargs.has_key?("regex")
            raise "regex_search() missing 1 required positional argument: 'regex'"
          end
          pattern_value = if positional_raw.empty?
                            kwargs["regex"]? || raise "regex_search() missing 1 required positional argument: 'regex'"
                          else
                            resolve_expression(positional_raw[0])
                          end
          pattern = as_string(pattern_value)
          group_refs = if positional_raw.size > 1
                         positional_raw[1..].map { |arg| as_string(resolve_expression(arg)) }
                       else
                         [] of String
                       end
          options = Regex::Options::None
          if kw = kwargs["multiline"]?
            # Python re.M only moves ^/$ to line boundaries - NOT
            # dot-matches-newline. Crystal's MULTILINE implies DOTALL
            # (Ruby semantics), so a pattern like 'Version:\\ .*:([\\d.]+)'
            # swallowed everything through to the next line and matched
            # an unrelated later line's capture (pluggero.openssh round
            # 981024: Version: 1:8.9p1... vs the Description's
            # "compat:1.1.4" line) - MULTILINE_ONLY is the
            # Python-equivalent flag.
            options |= Regex::Options::MULTILINE_ONLY if truthy?(kw)
          end
          if kw = kwargs["ignorecase"]?
            options |= Regex::Options::IGNORE_CASE if truthy?(kw)
          end

          case result = FilterCore.regex_search(as_simplerepr_text(value), pattern, group_refs, options)
          when String
            JSON::Any.new(result)
          when Array
            JSON::Any.new(result.map { |captured| JSON::Any.new(captured) })
          else
            JSON::Any.new(nil)
          end
        when "regex_findall"
          # regex_findall(pattern, multiline=False, ignorecase=False) -
          # Ansible's own filter (Python re.findall): every non-
          # overlapping match; with capture groups each match is a list of
          # that match's group strings (exactly ONE group -> flat scalars,
          # Python's own single-group return shape). Both the `{{ }}`
          # engine registration and the hand-rolled evaluator route
          # through this branch (the engine serializes its resolved args
          # back into this dispatch). Real bug found live-verifying
          # prometheus.prometheus.node_exporter: its own _common role's
          # checksum-file parsing (`raw.splitlines() | map('regex_
          # findall', '^([a-fA-F0-9]+)\\s+(.+)$') | ...`) silently no-
          # op'd (each line passed through unchanged instead of being
          # split into [checksum, filename]) - the whole checksum dict
          # ended up empty, failing every download's checksum check.
          # The match-shaping lives in the SHARED
          # FilterCore.regex_findall core that the krikri-jinja-side
          # registration (krikri_jinja_filters.cr) calls too. Ansible accepts
          # multiline/ignorecase both positionally (in that order) and
          # as named kwargs.
          args = split_top_level_args(filter_args)
          positional = args.reject { |arg| arg.strip.match(/^(multiline|ignorecase)\s*=/) }
          pattern = positional[0]?.try { |arg| as_string(resolve_expression(arg)) } || ""
          options = Regex::Options::None
          if truthy_arg?(parse_kwarg_expr(filter_args, "multiline"), positional[1]?)
            # Same Python-re.M-not-DOTALL rule as regex_search above:
            # Crystal's MULTILINE wrongly implies DOTALL.
            options |= Regex::Options::MULTILINE_ONLY
          end
          if truthy_arg?(parse_kwarg_expr(filter_args, "ignorecase"), positional[2]?)
            options |= Regex::Options::IGNORE_CASE
          end

          JSON::Any.new(FilterCore.regex_findall(as_simplerepr_text(value), pattern, options).map do |entry|
            entry.is_a?(String) ? JSON::Any.new(entry) : JSON::Any.new(entry.map { |group| JSON::Any.new(group) })
          end)
        when "regex_replace"
          # regex_replace(pattern, replacement='') - Ansible's own
          # filter: replaces every match of *pattern* in value with
          # *replacement* (Python re.sub, not just the first match),
          # backreferences (`\1`) in replacement substituted from the
          # matched capture groups. Entirely missing from this plain
          # `{{ }}` evaluator (and the shared engine registration, which
          # delegates here) - fell through to the unknown-filter
          # passthrough, returning value
          # completely unchanged. Found via geerlingguy.node_exporter's
          # own `_github_release.json.tag_name | regex_replace('^v?
          # ([0-9\.]+)$', '\1')` (stripping a GitHub release tag's
          # leading "v", e.g. "v1.12.1" -> "1.12.1") - the still-"v"-
          # prefixed version then built a download URL with a doubled
          # "v" ("vv1.12.1"), which doesn't exist as a real release.
          positional_raw, kwargs = split_filter_args_with_kwargs(filter_args)
          FilterSignatures.check!(FilterSignatures::REGEX_REPLACE, positional_raw.size, kwargs.keys)
          values = {} of String => JSON::Any
          slot_names = ["pattern", "replacement", "ignorecase", "multiline", "count", "mandatory_count"]
          slot_names.each_with_index do |name, idx|
            if kwargs.has_key?(name)
              values[name] = kwargs[name]
            elsif idx < positional_raw.size
              values[name] = resolve_expression(positional_raw[idx])
            end
          end
          pattern = values["pattern"]?.try { |arg| as_string(arg) } || ""
          replacement = values["replacement"]?.try { |arg| as_string(arg) } || ""
          options = Regex::Options::None
          if flag = values["ignorecase"]?
            options |= Regex::Options::IGNORE_CASE if truthy?(flag)
          end
          if flag = values["multiline"]?
            # Python re.M only moves ^/$ to line boundaries - NOT
            # dot-matches-newline; Crystal's MULTILINE implies DOTALL
            # (Ruby semantics), so MULTILINE_ONLY is the
            # Python-equivalent flag (same rule as regex_search above).
            options |= Regex::Options::MULTILINE_ONLY if truthy?(flag)
          end
          count = values["count"]?.try { |arg| python_index_arg(arg) } || 0_i64
          mandatory_count = values["mandatory_count"]?.try { |arg| python_index_arg(arg) } || 0_i64

          JSON::Any.new(FilterCore.regex_replace(as_simplerepr_text(value), pattern, replacement, options,
            count, mandatory_count))
        when "hash"
          # hash(algorithm='sha1') - Ansible's own filter
          # (ansible.plugins.filter.core), wrapping Python's
          # `hashlib.new()`. Defaults to sha1 when no argument is given.
          # Mirrors the krikri-jinja-side registration added for the same gap found via
          # geerlingguy.supervisor's own supervisord.conf.j2 (a `.j2`
          # template file, reaching krikri-jinja not this evaluator) - added
          # here too on the usual "check both evaluators" rule, since a
          # bare `{{ x | hash('sha256') }}` task param would only ever
          # reach this one.
          args = split_top_level_args(filter_args)
          # Spelled as written: hashlib's unsupported-algorithm text quotes
          # the name it was handed, not a lowercased copy (issue #2771).
          algorithm = args[0]?.try { |arg| as_string(resolve_expression(arg)) } || "sha1"
          container = value.raw.is_a?(Array) || value.raw.is_a?(Hash)
          hash_source = if container
                          # Ansible's filter hashes to_bytes(<the whole
                          # native value>) - for a list/dict that is
                          # Python's str(), i.e. the repr form
                          # (`['/usr/local/nginx', '/usr/local/nginx/build']`,
                          # single quotes and ", " separators), not the
                          # internal JSON spelling as_string emits
                          # (`["/usr/local/nginx","/usr/local/nginx/build"]`):
                          # timorunge.custom_nginx hashes role vars holding
                          # LISTS whose elements are themselves templates, and
                          # the sha1s diverged byte for byte on exactly this
                          # text (issue #282, live-verified vs 2.19). Python's
                          # str/repr walks nested containers too, so
                          # VariableLookup's repr (the same shape Ansible
                          # renders for `{{ listvar }}` in template text) is
                          # applied recursively, not just at the top. Deep
                          # rendering of every element template already
                          # happened before the filter chain head landed
                          # here; a full-structure consumer like this (and
                          # to_json) reads every leaf, so a deferred-undefined
                          # leaf left raw by defer_unresolved must still
                          # fail the chain ("'x' is undefined") instead of
                          # hashing its raw text.
                          VariableLookup.new(@vars || Hash(String, JSON::Any).new)
                            .python_repr(strict_render_deferred_leaves(value))
                        else
                          as_string(value)
                        end
          JSON::Any.new(FilterCore.hash(hash_source, algorithm))
        when "password_hash"
          # password_hash(hashtype='sha512', salt=None, salt_size=None,
          # rounds=None, ident=None) - Ansible's own filter
          # (passlib-backed), a salted crypt(3) hash suitable for
          # /etc/shadow, NOT a plain digest like `hash` above. Entirely
          # unimplemented - a `password: "{{ plaintext |
          # password_hash('sha512') }}"` (the standard way any role sets
          # a user's password, e.g. robertdebock.users) silently passed
          # the plaintext string straight through unfiltered, landing
          # verbatim in /etc/shadow. Covers the three crypt(3) schemes
          # passlib has that `openssl passwd` itself supports
          # (md5/sha256/sha512, matching /etc/shadow's own
          # $1$/$5$/$6$) - passlib-only schemes like bcrypt aren't
          # available without a real passlib port, same scope limit
          # already documented for the htpasswd plugin's own
          # crypt_scheme handling.
          #
          # Shape live-verified against ansible-core 2.19.11 (issue
          # #676): the THIRD positional is salt_size and the FOURTH is
          # rounds (the rounds kwarg is real, and rounds= is the
          # kwargs-only spelling); ident is accepted and ignored for the
          # crypt(3) schemes. The rounds marker is omitted only at
          # exactly 5000, and rounds/salt_size follow python falsiness
          # (0/false/'' are skipped). All hashing rules/error texts live
          # in FilterCore.password_hash, shared with the krikri-jinja
          # registration (which delegates here).
          positional, kwargs = split_positional_and_kwargs(filter_args,
            ["hashtype", "salt", "salt_size", "rounds"])
          hashtype = positional[0]? || kwargs["hashtype"]?
          hashtype = hashtype ? as_string(hashtype) : "sha512"
          salt_arg = positional[1]? || kwargs["salt"]?
          salt = salt_arg.nil? || salt_arg.try(&.raw).nil? ? nil : as_string(salt_arg)
          salt_size = positional[2]? || kwargs["salt_size"]?
          rounds = positional[3]? || kwargs["rounds"]?
          JSON::Any.new(FilterCore.password_hash(as_string(value), hashtype, salt, salt_size, rounds))
        when "type_debug"
          # type_debug - Ansible/Jinja2's own filter, returns
          # Python's type name for the value (matching `type(x).
          # __name__`) - used almost exclusively in role assert.yml
          # sanity checks (`my_list | type_debug == "list"`). Entirely
          # unimplemented - fell through to the unknown-filter
          # passthrough, returning the value's own rendered string
          # instead of a type name, so every one of these asserts failed
          # outright regardless of the actual (correct) variable type.
          # Found via robertdebock.httpd's own assert.yml (round 19).
          JSON::Any.new(FilterCore.type_debug(value))
        when "to_json"
          # to_json(**kwargs) - Ansible's own filter, wraps Python's
          # json.dumps() (default ", "/": " item/key separators, not
          # Crystal's own compact JSON::Any#to_json) - added here too on
          # the usual "check both evaluators" rule, matching the krikri-jinja-
          # side copy added for the same gap found via geerlingguy.
          # logstash's own 30-elasticsearch-output.conf.j2 (a `.j2`
          # template file, reaching krikri-jinja not this evaluator).
          # to_json forwards its **kwargs to json.dumps, so indent,
          # sort_keys and ensure_ascii all reach the dump (issue #2732;
          # `{'a': [1, 2]} | to_json(indent=2)` is multi-line in 2.21.6).
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          # Ansible's to_json(a, profile=..., vault_to_text=..., preprocess_unsafe=..., **kwargs)
          # binds the piped value to positional `a`, so a keyword `a` duplicates
          # that binding before **kwargs reaches json.dumps (live-verified vs
          # 2.21.6, issue #4015).
          if kwargs.has_key?("a")
            raise "to_json() got multiple values for argument 'a'"
          end
          FilterSignatures.check!(FilterSignatures::TO_JSON, positional.size, kwargs.keys)
          profile_name, profile_type_name = json_profile_arguments(kwargs["profile"]? || positional[0]?)
          FilterCore.validate_json_profile(profile_name, profile_type_name,
            kwargs.has_key?("vault_to_text") || positional.size >= 2,
            kwargs.has_key?("preprocess_unsafe") || positional.size >= 3)
          if kwargs.has_key?("cls")
            raise "json.dumps() got multiple values for keyword argument 'cls'"
          end
          indent_string : String? = nil
          if indent_arg = kwargs["indent"]?
            indent_string = case raw = indent_arg.raw
                            when Nil          then nil
                            when Bool         then raw ? " " : ""
                            when Int64, Int32 then raw > 0 ? " " * raw.to_i32 : ""
                            when Float64      then raise "can't multiply sequence by non-int of type 'float'"
                            when String       then raw
                            else                   raise "can't multiply sequence by non-int of type '#{python_arg_type_name(indent_arg)}'"
                            end
          end
          item_separator = indent_string.nil? ? ", " : ","
          key_separator = ": "
          if sep = kwargs["separators"]?
            parts = sep.as_a? || raise "cannot unpack non-iterable #{python_arg_type_name(sep)} object"
            if parts.size != 2
              raise "not enough values to unpack (expected 2, got #{parts.size})"
            end
            item_separator = as_string(parts[0])
            key_separator = as_string(parts[1])
          end
          sort_keys = (arg = kwargs["sort_keys"]?) ? truthy?(arg) : false
          ensure_ascii = (arg = kwargs["ensure_ascii"]?) ? truthy?(arg) : true
          JSON::Any.new(FilterCore.to_json_formatted(strict_render_deferred_leaves(value), indent_string,
            sort_keys, ensure_ascii, item_separator, key_separator))
        when "urlencode"
          # Jinja2's do_urlencode (ansible.builtin.urlencode) via the shared
          # engine implementation: string percent-encoded with `/` kept,
          # mapping/sequence pairs quote_plus'd, and pair-unpacking failures
          # (e.g. `['a','b'] | urlencode`) surfacing with CPython's
          # expected/got wording inside the filter-plugin wrapper (#3608).
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          if unknown = kwargs.keys.first?
            raise PythonKeywordSuggestion.unexpected_keyword("do_urlencode", unknown, ["value"])
          end
          unless positional.empty?
            raise "do_urlencode() takes 1 positional argument but #{positional.size + 1} were given"
          end
          if undefined_passthrough?(value)
            value
          else
            begin
              delegate_to_jinja_filter("urlencode", value, kwargs)
            rescue ex : KrikriJinja::TemplateError
              raise ex.raw_message
            end
          end
        when "b64encode"
          # b64encode(encoding='utf-8', urlsafe=False) - Ansible's own
          # filter. Entirely unimplemented before - a bare `{{ }}` task
          # param using it (as opposed to the same filter reaching
          # krikri-jinja via a `.j2` file, already registered separately in
          # krikri_jinja_filters.cr) fell through to the unknown-filter
          # passthrough, silently returning the plaintext value unencoded.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["encoding", "urlsafe"])
          encoding_arg = kwargs["encoding"]? || positional[0]?
          encoding = encoding_arg ? as_string(encoding_arg) : "utf-8"
          urlsafe_arg = kwargs["urlsafe"]? || positional[1]?
          urlsafe = urlsafe_arg ? truthy?(urlsafe_arg) : false
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.b64encode(as_string(value), urlsafe, encoding))
        when "b64decode"
          # b64decode(encoding='utf-8', urlsafe=False) - inverse of the
          # above. Ansible raises on invalid input rather than silently
          # passing it through; matched here via Base64's own DecodeError.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["encoding", "urlsafe"])
          encoding_arg = kwargs["encoding"]? || positional[0]?
          encoding = encoding_arg ? as_string(encoding_arg) : "utf-8"
          urlsafe_arg = kwargs["urlsafe"]? || positional[1]?
          urlsafe = urlsafe_arg ? truthy?(urlsafe_arg) : false
          JSON::Any.new(FilterCore.b64decode(as_string(value), urlsafe, encoding))
        when "from_json"
          # from_json() - Ansible's own filter, parses a JSON
          # string value into a real structure (the mirror of to_json
          # above) - commonly used on a registered command/uri result's
          # own stdout/content ("{{ result.stdout | from_json }}").
          #
          # json.loads raises TypeError on a non-string and ansible wraps
          # it as this filter's failure, so `7 | from_json` fails rather
          # than parsing "7"; a marked bigint can only have come from a
          # YAML-sourced wide int, which real reports as the tagged class.
          raw = value.raw
          if raw.is_a?(String)
            if Krikri.bigint_digits(raw)
              raise "the JSON object must be str, bytes or bytearray, not _AnsibleTaggedInt"
            end
          else
            raise "the JSON object must be str, bytes or bytearray, not #{lazy_python_type_name(value)}"
          end
          FilterCore.from_json(value.as_s)
        when "from_yaml"
          # from_yaml() - Ansible's own filter, parses a YAML
          # string into a real structure. Converts via YAML.parse ->
          # to_json -> JSON.parse (YAML's Any and JSON::Any aren't the
          # same type in Crystal) rather than hand-rolling a converter.
          # A non-string value is returned untouched, with ansible-core
          # 2.21's deprecation for the input (see
          # VarSubstitutor#emit_non_string_filter_deprecation).
          # A marked bigint rides as a string but is a Python int, so it
          # deprecates and passes through like any other non-string.
          unless (raw = value.raw.as?(String)) && !Krikri.bigint_digits(raw) || value.raw.nil?
            VarSubstitutor.emit_non_string_filter_deprecation("from_yaml", value)
          end
          FilterCore.from_yaml(value)
        when "json_query"
          # json_query(expr) - Ansible's own filter (from
          # `community.general`, commonly reachable as a bare name), a
          # full JMESPath query over the value. Found unimplemented via
          # itigoag.packages' own `packages_var_lower |
          # json_query(packages_var_query)` task.
          #
          # The {{ }} path dispatches DIRECTLY to
          # Krikri::JMESPath.evaluate_json_query rather than through
          # delegate_to_jinja_filter: the delegation's own inbound/outbound
          # JSON::Any <-> KrikriJinja::Value
          # bridge, plus the registration body's internal round-trip back
          # to JSON::Any for the JMESPath engine, would make this path pay four
          # tree conversions per call for a filter whose engine
          # (src/krikri/jmespath.cr) is already JSON::Any-native. The
          # error wrapping lives in that shared wrapper, so the
          # invalid-expression text still has exactly one source; the
          # krikri-jinja-side registration remains for real .j2 templates,
          # whose KrikriJinja::Value target must be bridged regardless.
          #
          # A quoted literal is the expression in its own right, but a
          # bare argument is an EXPRESSION Jinja evaluates before the
          # filter is called: `json_query(query)` hands the filter the
          # TEXT `query` holds, never the name itself. Passing the name
          # through verbatim made the engine look up a field called
          # `query`, get null, and silently succeed, so a following
          # `first` saw nil instead of the empty sequence Ansible fails
          # on (islander.alacritty, issue #1671).
          raw_expr = filter_args.strip
          expr = parse_filter_arg(raw_expr)
          unless quoted_literal?(raw_expr)
            resolved = resolve_default_expression(expr)
            expr = resolved.as_s? || expr
          end
          begin
            Krikri::JMESPath.evaluate_json_query(expr, value)
          rescue ex : Krikri::JMESPath::QueryError
            raise FilterFailureError.new(
              PluginFailure.message("filter", "community.general.json_query", ex.message || ""))
          end
        when "to_yaml"
          # to_yaml(**kwargs) - Ansible's own filter, a YAML dump
          # (real PyYAML default: block style, keys sorted). Converts
          # via value.to_json -> YAML.parse -> to_yaml (JSON is a valid
          # YAML flow-syntax subset, round-trips cleanly through
          # Crystal's own YAML formatter) - same approach the krikri-jinja-
          # side to_nice_yaml filter already uses, mirrored here for the
          # plain `{{ }}` evaluator. Unlike to_nice_yaml, doesn't accept
          # indent=/sort_keys= overrides - matches Ansible, where
          # to_yaml (unlike to_nice_yaml) takes no such kwargs of its
          # own beyond the underlying yaml.dump()'s already-implied
          # defaults.
          JSON::Any.new(FilterCore.to_yaml(strict_render_deferred_leaves(value)))
        when "checksum"
          # checksum() - Ansible's own filter (ansible.plugins.
          # filter.core), a plain sha1 hex digest - distinct from the
          # general-purpose `hash(algorithm=...)` filter above (which
          # defaults to sha1 too, but accepts other algorithms);
          # checksum specifically always means sha1, matching Ansible's
          # own hard-coded `hashlib.sha1(...)`. Its second parameter is a
          # callable, so any extra argument fails Python's own
          # "'str' object is not callable" (issue #2732).
          args = split_top_level_args(filter_args)
          unless args.empty?
            offending = resolve_expression(args[0])
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.checksum",
                "'#{lazy_python_type_name(offending)}' object is not callable"),
              "'#{lazy_python_type_name(offending)}' object is not callable")
          end
          JSON::Any.new(FilterCore.checksum(as_string(value)))
        when "union"
          # union(other) - Ansible's own filter, set union
          # preserving first-seen order (matches Ansible's own
          # `_unique_dedupe` list dedup approach, not naive
          # concatenation - a duplicate that appears within one of the
          # two source lists is also collapsed, not just cross-list
          # duplicates). Like intersect/difference above, `other` is
          # expected to be a variable reference - resolve_base_expression
          # has no `[...]` list-literal parser (only `{...}` dict
          # literals), a pre-existing gap shared by every filter here
          # that takes another list as its argument, not specific to
          # union.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          other = FilterCore.set_second_arg("union", positional, kwargs)
          left, right = FilterCore.union_operand_items(value, other)
          JSON::Any.new(FilterCore.union(left, right))
        when "path_join"
          # path_join(list) - Ansible filter: joins a list of path
          # components with os.path.join semantics (an absolute
          # component resets the accumulated path rather than appending
          # to it - Crystal's own File.join has no such reset). 2.21's
          # signature takes ONE argument (the piped value): the old
          # variadic form is gone, so an extra argument is Python's own
          # arity TypeError (issue #2867).
          args = parse_filter_args(filter_args)
          unless args.empty?
            cause = "path_join() takes 1 positional argument but #{1 + args.size} were given"
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.path_join", cause), cause)
          end
          if raw_text = value.as_s?
            unless Krikri.bigint_digits(raw_text)
              JSON::Any.new(FilterCore.path_join(raw_text))
            else
              raise "|path_join expects string or sequence, got <class 'int'> instead."
            end
          elsif raw_list = value.as_a?
            parts = raw_list.map do |item|
              text = item.as_s?
              if text.nil? || Krikri.bigint_digits(text)
                raise "join() argument must be str, bytes, or os.PathLike object, not '#{python_arg_type_name(item)}'"
              end
              text
            end
            JSON::Any.new(FilterCore.path_join(parts))
          else
            raise "|path_join expects string or sequence, got <class '#{python_arg_type_name(value)}'> instead."
          end
        when "splitext"
          # splitext() - Ansible filter, mirrors Python's
          # os.path.splitext: [root, ext] (ext includes the leading '.',
          # empty string if there's no extension).
          root, ext = FilterCore.splitext(as_string(value))
          JSON::Any.new([JSON::Any.new(root), JSON::Any.new(ext)])
        when "urldecode"
          # urldecode() - Ansible filter, percent-decodes a URL-
          # encoded string.
          JSON::Any.new(FilterCore.urldecode(as_string(value)))
        when "urlsplit"
          # urlsplit(query='', alias='urlsplit') - urllib.parse.urlsplit
          # through helpers.object_to_dict: raw netloc (userinfo kept),
          # port int/null, hostname lowercased with IPv6 brackets
          # stripped, absent components null, dir()-ordered keys
          # (issue #2727).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["query", "alias"])
          component = (positional[0]? || kwargs["query"]?).try(&.as_s?)
          alias_name = kwargs["alias"]?.try(&.as_s?) || "urlsplit"
          text = value.as_s? ||
                 raise "'#{python_arg_type_name(value)}' object has no attribute 'decode'"
          FilterCore.urlsplit(text, component, alias_name)
        when "zip", "zip_longest"
          # zip(*others)/zip_longest(*others, fillvalue=None) -
          # Ansible filters, Python's own zip()/itertools.zip_longest().
          #
          # Delegates to the ONE native krikri-jinja registration
          # (krikri_jinja_filters.cr) via #delegate_to_jinja_filter. The lists go through as varargs and
          # fillvalue= as a real kwarg, matching ansible-core 2.19
          # (live-verified: every positional argument is another LIST -
          # `zip_longest([3], '-')` zips three lists with null padding, it
          # never sets the fill).
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          signature = filter_name == "zip" ? FilterSignatures::ZIP : FilterSignatures::ZIP_LONGEST
          FilterSignatures.check!(signature, positional.size, kwargs.keys)
          delegate_to_jinja_filter(filter_name, value, kwargs, positional)
        when "product"
          # product(*others) - Ansible filter, Python's own
          # itertools.product(): Cartesian product of value and every
          # other list argument, each result row a list.
          #
          # Delegates to the ONE native krikri-jinja `product` registration
          # via #delegate_to_jinja_filter, same N-way shape as zip above,
          # with repeat= forwarded to itertools.product's pool repetition.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          FilterSignatures.check!(FilterSignatures::PRODUCT, positional.size, kwargs.keys)
          delegate_to_jinja_filter("product", value, kwargs, positional)
        when "escape", "e"
          # jinja2's escape() (alias e) - Ansible renders its result as HTML
          # text, so a value passed through it can no longer be read as a
          # filter NAME by the compile-time scan (issue #2455's
          # `lookup(...) | escape` on a set_fact value).
          JSON::Any.new(FilterCore.html_escape(as_simplerepr_text(value)))
        when "regex_escape"
          # regex_escape(re_type='python') - Ansible filter, escapes
          # regex special characters so the value can be embedded
          # literally into a larger pattern. re_type selects Python's
          # re.escape or POSIX basic-regex escaping.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["re_type"])
          re_type_arg = kwargs["re_type"]? || positional[0]?
          re_type = re_type_arg ? as_string(re_type_arg) : "python"
          JSON::Any.new(FilterCore.regex_escape(as_simplerepr_text(value), re_type))
        when "to_nice_json"
          # to_nice_json(indent=4, sort_keys=True, **kwargs) forwards to
          # to_json, so its named params and json.dumps options share the
          # krikri-jinja registration as the single implementation.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          begin
            delegate_to_jinja_filter("to_nice_json", strict_render_deferred_leaves(value), kwargs, positional)
          rescue ex : KrikriJinja::TemplateError
            raise FilterFailureError.new(ex.raw_message)
          end
        when "to_nice_yaml"
          # to_nice_yaml(indent=N, sort_keys=True) - Ansible filter.
          # NOT implemented natively here: the serializer itself is the
          # krikri-jinja-side registration (krikri_jinja_filters.cr's own
          # `to_nice_yaml` filter), delegated to below so the one
          # YAML emitter keeps one owner - indent= is ignored either way
          # (Crystal's YAML::Builder has no configurable indent width,
          # see that registration's own comment).
          #
          # This case had to appear here once the chain head grew lazy-leaf
          # deferral (see #strict_render_deferred_leaves): before, a
          # poisoned container (`my_config: {foo: {bar: "{{ undef_var }}"}}`
          # fed through `{{ my_config | to_nice_yaml }}`) died in the head
          # render - in the engine's context conversion -
          # with "'x' is undefined", and the dispatch never being reached
          # didn't matter. With the head deferring, the chain falls through
          # to this dispatch, where an unknown-filter error would have
          # replaced the real undefined-name message (caught by
          # test/unit/nested_container_undefined_filter_test.cr). The
          # strict re-render below restores fail-on-access, matching
          # Ansible for a serializer that reads every leaf.
          sort_keys = (kw = parse_kwarg_expr(filter_args, "sort_keys")) ? truthy?(kw) : true
          kwargs = Hash(String, JSON::Any).new
          kwargs["sort_keys"] = JSON::Any.new(sort_keys)
          delegate_to_jinja_filter("to_nice_yaml", strict_render_deferred_leaves(value), kwargs)
        when "human_readable"
          # human_readable(isbits=False, unit=None) - formatters.
          # bytes_to_human: always two decimals, isbits only changes the
          # suffix, unit's first letter forces the 1024 power, and a
          # non-numeric size is the plugin's own TypeError (issue #2725).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["isbits", "unit"])
          isbits = (flag = positional[0]? || kwargs["isbits"]?) ? truthy?(flag) : false
          unit = (positional[1]? || kwargs["unit"]?).try(&.as_s?)
          size = case raw = value.raw
                 when Int64   then raw.to_f
                 when Float64 then raw
                 when Bool    then raw ? 1.0 : 0.0
                 when String
                   digits = Krikri.bigint_digits(raw)
                   raise "human_readable() failed on bad input: '>=' not supported between instances of 'str' and 'int'" unless digits
                   digits.to_f
                 else
                   raise "human_readable() failed on bad input: '>=' not supported between instances of '#{lazy_python_type_name(value)}' and 'int'"
                 end
          JSON::Any.new(FilterCore.format_human_readable(size, isbits, unit))
        when "human_to_bytes"
          # human_to_bytes(default_unit=None, isbits=False) - the inverse
          # of human_readable; the unit is keyed off its first letter, the
          # result is a Python int, and an unparseable/invalid unit raises
          # with mathstuff's wrapper text (issue #2725).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["default_unit", "isbits"])
          default_unit = (positional[0]? || kwargs["default_unit"]?).try(&.as_s?)
          isbits = (flag = positional[1]? || kwargs["isbits"]?) ? truthy?(flag) : false
          begin
            FilterCore.human_to_bytes(python_str(value), default_unit, isbits)
          rescue ex : ArgumentError
            raise "human_to_bytes() can't interpret the input: #{ex.message}"
          end
        when "md5"
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.md5(as_string(value)))
        when "sha1"
          JSON::Any.new(FilterCore.sha1(as_string(value)))
        when "expanduser"
          # expanduser() - Ansible filter, mirrors Python's
          # os.path.expanduser: `~`/`~/x` expand to $HOME and `~user`
          # resolves through the passwd database; an unknown user is
          # left unchanged.
          JSON::Any.new(FilterCore.expanduser(as_string(value)))
        when "expandvars"
          # expandvars() - Ansible filter, mirrors Python's
          # os.path.expandvars: `$VAR`/`${VAR}` references (braced names
          # allow any characters up to '}') replaced from the
          # CONTROLLER's own environment, unset references left as-is.
          JSON::Any.new(FilterCore.expandvars(as_string(value)))
        when "normpath"
          # normpath() - Ansible filter, mirrors Python's
          # os.path.normpath: collapses `.`/`..`/redundant `/` without
          # making the path absolute (relative stays relative).
          undefined_passthrough?(value) ? value : JSON::Any.new(FilterCore.normpath(as_string(value)))
        when "relpath"
          # relpath(start='.') - Ansible filter, mirrors Python's
          # os.path.relpath: value expressed relative to *start*.
          #
          # Delegates to the ONE native krikri-jinja `relpath` registration
          # via #delegate_to_jinja_filter. start= is passed as a real kwarg
          # (live-verified against ansible-core 2.19: the kwarg form
          # is accepted there).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["start"])
          delegate_to_jinja_filter("relpath", value, kwargs, positional)
        when "commonpath"
          # commonpath() - Ansible filter, mirrors Python's
          # os.path.commonpath: the longest common directory prefix of
          # value (a list of paths).
          JSON::Any.new(FilterCore.commonpath(value))
        when "log"
          # log(base=math.e) - Ansible filter: natural log with no
          # argument, log base *base* otherwise.
          #
          # Delegates to the ONE native krikri-jinja `log` registration
          # via #delegate_to_jinja_filter. base= is a real kwarg in
          # ansible (live-verified `8 | log(base=2)` -> 3.0).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["base"])
          delegate_to_jinja_filter("log", value, kwargs, positional)
        when "pow"
          # pow(x) - Ansible filter: value raised to the power x.
          #
          # Delegates to the ONE native krikri-jinja `pow` registration
          # via #delegate_to_jinja_filter. Ansible's own parameter is
          # positional-only (`power(x, y)` - live-verified that
          # `pow(x=10)`/`pow(exponent=10)` both fail there), so only the
          # positional shape is fed through as a vararg.
          positional, kwargs = split_positional_and_kwargs(filter_args)
          delegate_to_jinja_filter("pow", value, kwargs, positional)
        when "to_uuid"
          # to_uuid(namespace=ANSIBLE_NAMESPACE) - Ansible filter, a
          # deterministic UUID5 (SHA1-based) - same input always
          # produces the same UUID. Ansible's own default namespace
          # ('361E6D51-FAEC-444A-9079-341386DA8E2E'), not the standard
          # DNS namespace real uuid5() implementations default to.
          # Positional or keyword (`to_uuid(x, ns)` / `to_uuid(x,
          # namespace=ns)` - real filter_plugin's plain second parameter).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["namespace"])
          namespace = kwargs["namespace"]? || positional[0]? || JSON::Any.new(FilterCore::ANSIBLE_UUID_NAMESPACE)
          JSON::Any.new(FilterCore.to_uuid(as_string(value), namespace))
        when "symmetric_difference"
          # symmetric_difference(other) - Ansible filter: elements
          # in exactly one of value/other, not both.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          other = FilterCore.set_second_arg("symmetric_difference", positional, kwargs)
          JSON::Any.new(FilterCore.symmetric_difference(FilterCore.set_operand_items(value, true), FilterCore.set_operand_items(other, false)))
        when "combinations"
          # combinations(n) - Ansible filter, Python's own
          # itertools.combinations(value, n): every n-length combination
          # (order-independent, no repeats) of value's own elements.
          #
          # Delegates to the ONE native krikri-jinja `combinations`
          # registration via #delegate_to_jinja_filter. n keeps its krikri
          # default of 2 on both engines (real itertools.combinations
          # REQUIRES r - live-verified "missing required argument 'r'
          # (pos 2)"; the shared default is a deliberate, spec-locked
          # divergence).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["n"])
          if n_arg = positional[0]? || kwargs["n"]?
            raw_n = n_arg.raw
            if raw_n.is_a?(Int64) && raw_n < 0
              raise "r must be non-negative"
            end
          end
          delegate_to_jinja_filter("combinations", value, kwargs, positional)
        when "permutations"
          # permutations(n=None) - Ansible filter, Python's own
          # itertools.permutations(value, n): every n-length ordered
          # arrangement (defaults to the full length of value).
          #
          # Delegates to the ONE native krikri-jinja `permutations`
          # registration via #delegate_to_jinja_filter, same shape as
          # combinations above.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["n"])
          if n_arg = positional[0]? || kwargs["n"]?
            raw_n = n_arg.raw
            if raw_n.is_a?(Int64) && raw_n < 0
              raise "r must be non-negative"
            end
          end
          delegate_to_jinja_filter("permutations", value, kwargs, positional)
        when "rekey_on_member"
          # rekey_on_member(data, key, duplicates='error') - Ansible
          # filter: converts a list of dicts into a dict keyed by each
          # element's own `key` field value.
          #
          # Delegates to the ONE native krikri-jinja `rekey_on_member`
          # registration via #delegate_to_jinja_filter. The shared
          # FilterCore core implements ansible's semantics: dict input
          # iterates its values, missing key fields and non-dict items
          # fail, and `duplicates=` accepts only 'error'/'overwrite'.
          # any_kwarg so an unknown keyword (e.g. `member=`, #3808)
          # reaches the registration, which reads `key=` and refuses any
          # other keyword the way CPython does.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          delegate_to_jinja_filter("rekey_on_member", value, kwargs, positional)
        when "extract"
          # extract(container, morekeys=None) - Ansible filter:
          # value is used as an index/key into *container* (commonly
          # piped from `map('extract', container)` over a list of
          # indices/keys); `morekeys` (a further key, or list of keys)
          # drills down into the extracted element.
          #
          # Ansible/Jinja raises when the key is absent from a
          # hash container (e.g. `map('extract', hostvars,
          # 'ansible_host')` with no host carrying `ansible_host`
          # aborts the play with "has no attribute") - a silent nil
          # here changes control flow by letting bad-inventory
          # playbooks run on. Found in dirless-infra's test-backend.yml
          # (commits 21077616/e7e1102d); the raise now lives in the
          # SHARED FilterCore.extract core that the krikri-jinja-side
          # registration (krikri_jinja_filters.cr) calls too - previously TWO
          # independently-maintained copies that 21077616 had to fix in
          # the same commit, and whose miss wording had already
          # diverged (this copy said "extract: key 'x' not found" for a
          # plain dict's first-level miss and labeled every non-dict
          # node 'dict'; Ansible's uniform getitem wording, now
          # shared, is arbitrated in FilterCore's comment).
          #
          # Hostvars detection stays hoisted HERE (this engine has no
          # HostVarsVarsDict wrapper - its hostvars is the plain JSON
          # hash @vars carries): container object identity with
          # @vars["hostvars"] supplies the "HostVarsVars" miss label
          # the core uses at every level under it, matching
          # Ansible's wrapper-typed per-host dicts.
          args = split_top_level_args(filter_args)
          container = args[0]?.try { |arg| resolve_expression(arg) }
          return JSON::Any.new(nil) unless container

          hostvars_label = nil
          if (vars = @vars) && (hostvars_var = vars["hostvars"]?) &&
             (hostvars_raw = hostvars_var.raw).is_a?(Hash) &&
             (container_raw_check = container.raw).is_a?(Hash) &&
             container_raw_check.same?(hostvars_raw)
            hostvars_label = "HostVarsVars"
          end
          keys = [value]
          if morekeys_arg = args[1]?
            # Ansible reports an undefined variable inside morekeys
            # ("'app' is undefined") before walking the container, so a miss
            # on an earlier key never masks it.
            pending = begin
              KrikriJinja.evaluate_expression_value(morekeys_arg, @vars || Hash(String, JSON::Any).new)
            rescue e : KrikriJinja::TemplateError
              if e.kind == KrikriJinja::ErrorKind::Undefined
                blamed = Krikri.undefined_fallback_blamed_name(morekeys_arg, @vars || Hash(String, JSON::Any).new) ||
                         Krikri.undefined_message_blamed_name(e.raw_message)
                raise UndefinedVariableError.new(e.raw_message, blamed)
              end
              nil
            end
            pending_items = pending.try { |any| any.raw.as?(Array) || [any] } || [] of KrikriJinja::AnyValue
            pending_items.each do |item|
              if (undef = item.raw.as?(KrikriJinja::Undefined))
                blamed = Krikri.undefined_blamed_name(undef, fallback_name: "missing")
                raise UndefinedVariableError.new(KrikriJinja.undefined_message(undef), blamed)
              end
            end
            morekeys = resolve_expression(morekeys_arg)
            # A null morekeys is Ansible's None: absent, not a
            # key (live-verified: `x | extract(mapping, none)` ->
            # mapping[x]).
            unless morekeys.raw.nil?
              morekeys.as_a? ? keys.concat(morekeys.as_a) : keys << morekeys
            end
          end
          # Ansible's extract answers a getitem miss with the undefined
          # MARKER rather than raising: the failure surfaces only when
          # the marker is consumed later (join, argument finalization),
          # outside the filter's own plugin wrapper, so real names just
          # the getitem miss (live-verified vs 2.21.6:
          # `map('extract', hostvars, ['missing', 'ip']) | join(',')`
          # fails "Error while resolving value for 'all_ips': object of
          # type 'HostVarsVars' has no attribute 'missing'", never with
          # a "The filter plugin 'ansible.builtin.extract' failed: "
          # prefix - issue #1966). Raising an already-final
          # FilterFailureError keeps the bare wording past #apply's
          # generic filter-failure rescue.
          extracted = begin
            FilterCore.extract(container, keys, hostvars_label)
          rescue ex
            # The wording is final, but the TYPE marks this as a getitem
            # miss - a marker ansible itself would have carried through
            # the chain - so the span layer can referee an
            # undefined-tolerant consumer (see ExtractMissError).
            raise ExtractMissError.new(ex.message.to_s)
          end
          # The container is the hostvars magic: the walked value belongs
          # to the host named by the FIRST key (`map('extract', hostvars,
          # 'who')` over a host-name list, `x | extract(hostvars, 'attr')`)
          # and re-renders in THAT host's scope, not the reading host's -
          # the same HostVarsVars semantics the direct `hostvars[h].attr`
          # lookups get. Hostile stored text stays gated (the value-level
          # registry), as does the whole chain when its root is an
          # execution-resolved value.
          attr_key = keys[1]?.try(&.as_s?)
          if hostvars_label && !chain_root_unsafe? &&
             (host = keys[0]?.try(&.as_s?)) &&
             (host_subs = HostvarsContext.substitutor_for?(host, @vars)) &&
             !(attr_key && VarSubstitutor.resolved_var_name?(host, attr_key))
            extracted = JinjaRenderer.rerender_nested_templates(extracted, host_subs)
          end
          extracted
        when "from_yaml_all"
          # from_yaml_all() - Ansible filter: parses a multi-
          # document YAML string (`---`-separated) into a list of parsed
          # documents.
          #
          # Delegates to the ONE native krikri-jinja `from_yaml_all`
          # registration via #delegate_to_jinja_filter. Invalid YAML
          # fails the task on both engines (live-verified
          # against ansible-core 2.19.11); the raised message is
          # the underlying YAML parse error.
          delegate_to_jinja_filter("from_yaml_all", value, Hash(String, JSON::Any).new)
        when "vault"
          # vault(secret, vault_id=None, salt=None) - Ansible
          # filter: encrypts value into ansible-vault ciphertext text
          # using *secret* as the vault password (an explicit filter
          # argument, NOT the session-wide --vault-password-file/
          # --ask-vault-pass secret Vault.password holds -
          # Ansible's own vault filter takes its own key this way too).
          # Secret is do_vault's own second parameter, so passing it both
          # positionally and by name is Python's "got multiple values for
          # argument 'secret'" instead of silently preferring one (issue
          # #2732; keyword-only is legal there).
          positional, kwargs = split_positional_and_kwargs(filter_args, ["secret", "salt", "vault_id", "wrap_object"])
          if positional.present? && kwargs.has_key?("secret")
            raise "do_vault() got multiple values for argument 'secret'"
          end
          secret_arg = positional[0]? || kwargs["secret"]?
          unless secret_arg
            cause = "do_vault() missing 1 required positional argument: 'secret'"
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.vault", cause), cause)
          end
          secret = as_string(secret_arg)
          JSON::Any.new(Vault.encrypt(as_string(value), secret))
        when "unvault"
          # unvault(secret) - Ansible filter, the inverse of vault
          # above: decrypts an ansible-vault ciphertext string using
          # *secret* as the password.
          positional, kwargs = split_positional_and_kwargs(filter_args, ["secret"])
          if positional.present? && kwargs.has_key?("secret")
            raise "do_unvault() got multiple values for argument 'secret'"
          end
          secret_arg = positional[0]? || kwargs["secret"]?
          unless secret_arg
            cause = "do_unvault() missing 1 required positional argument: 'secret'"
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.unvault", cause), cause)
          end
          secret = as_string(secret_arg)
          JSON::Any.new(Vault.decrypt(as_string(value), secret))
        when "format"
          # format(*args, **kwargs) - jinja2's own printf-style filter
          # (the name Ansible exposes it under too): `'%s-%s' | format(a, b)`
          # and `'%(v)s' | format(v=x)`. This plain `{{ }}` evaluator never
          # had it, so a task-arg like manala.ngrok's unarchive
          # `src: "...ngrok-%(version)s..." | format(version=...)` hard-failed
          # with "No filter named 'format'." while ansible-playbook rendered
          # the URL. Delegates to the ONE implementation (krikri-jinja's
          # py_format), which owns the positional-tuple and keyword-mapping
          # operands and CPython's error wording for both.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          begin
            delegate_to_jinja_filter("format", value, kwargs, positional)
          rescue ex : KrikriJinja::TemplateError
            # A filter that RAN and raised is Ansible's own filter-plugin
            # failure, not a syntax/unknown-filter error: 2.19.11 reports
            # `Error while resolving value for 'msg': The filter plugin
            # 'ansible.builtin.format' failed: 'missing'` (live-verified),
            # which is the FilterPluginError finalization chain below -
            # raw_message drops the engine's own "line N: " prefix, which
            # Ansible's wording never carries.
            cause = ex.raw_message
            raise Krikri::FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.format", cause), cause)
          end
        when "ternary"
          # ternary(true_val, false_val) - Ansible's own filter
          # (ansible.builtin, not standard Jinja2): `true_val` if value
          # is truthy, else `false_val`. Was entirely unimplemented here -
          # fell through to the `else` passthrough, returning *value itself*
          # unfiltered instead of either branch. Found via linux-system-
          # roles' journald role: `(is_ostree | d(false)) | ternary(
          # 'ansible.posix.rhel_rpm_ostree', omit)` as a module param
          # value, which reaches this evaluator (and the shared engine
          # registration that delegates here).
          #
          # Routes through the ONE native krikri-jinja `ternary`
          # registration (krikri_jinja_filters.cr)
          # via #delegate_to_jinja_filter. The bare-`omit` sentinel
          # handling is this branch's own load-bearing behavior:
          # a bare `omit` argument text
          # becomes OMIT_SENTINEL *before* delegation (resolving it as a
          # variable would yield null - #resolve_base_expression has no
          # `omit` concept - and the registration passes its arguments
          # through untouched, so the sentinel string then flows out
          # exactly like Ansible's omit object and is stripped by
          # the same substitute_task_params contract as before).
          # Arbitrated against ansible-core 2.19.11: the string
          # conditions "0"/"false"/"False" are TRUTHY (Python bool() on
          # a non-empty string), a missing true_val/
          # false_val argument raises like Ansible's Python
          # signature check, and
          # the optional third (none_val) argument is honored for a null
          # condition. Both
          # arguments are resolved eagerly instead of only the
          # chosen one - Jinja evaluates call arguments eagerly
          # too, and this engine's lenient resolution of an unchosen
          # undefined variable (null) keeps the picked branch identical.
          positional_raw = [] of String
          kwargs_raw = Hash(String, String).new
          split_top_level_args(filter_args).each do |arg|
            stripped = arg.strip
            next if stripped.empty?
            if match = stripped.match(/\A([A-Za-z_]\w*)\s*=(?!=)(.*)\z/m)
              kwargs_raw[match[1]] = match[2].strip
            else
              positional_raw << stripped
            end
          end
          if detail = FilterSignatures.error(FilterSignatures::TERNARY, positional_raw.size, kwargs_raw.keys)
            if detail.starts_with?("ternary() missing ")
              raise KrikriJinja::TemplateError.new(
                PluginFailure.message("filter", "ansible.builtin.ternary", detail), 0)
            end
            raise detail
          end
          varargs = positional_raw.map do |arg|
            arg == "omit" ? JSON::Any.new(OMIT_SENTINEL) : resolve_expression(arg)
          end
          kwargs = kwargs_raw.transform_values do |raw|
            raw == "omit" ? JSON::Any.new(OMIT_SENTINEL) : resolve_default_expression(raw)
          end
          delegate_to_jinja_filter("ternary", value, kwargs, varargs)
        when "intersect"
          # intersect(other) - Ansible's own filter (ansible.builtin,
          # not standard Jinja2): elements of *value* that also appear in
          # *other*, deduplicated, order taken from *value*. Was
          # previously unimplemented (fell through to the `else`
          # passthrough below, returning the *unfiltered* left-hand list)
          # - found via konstruktoid-hardening's own `ansible_facts.
          # packages.keys() | intersect(packages_blocklist)` (computing
          # which of a ~25-item denylist are actually installed): with no
          # filtering at all, that expression evaluated to literally every
          # installed package (600+), turning the next task's "remove
          # each blocklisted package" loop into "attempt to
          # apt-get-remove every installed package one at a time" -
          # correctness bug and a multi-hour hang, not just wrong data.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          other = FilterCore.set_second_arg("intersect", positional, kwargs)
          JSON::Any.new(FilterCore.intersect(FilterCore.set_operand_items(value, true), FilterCore.set_operand_items(other, false)))
        when "difference"
          # difference(other) - Ansible's own filter: elements of
          # *value* that do NOT appear in *other*, deduplicated, order
          # taken from *value*. Like intersect above, this fell through to
          # the unfiltered passthrough below (returning *value* itself
          # unchanged) - found via linux-system-roles/journald's `when:
          # __journald_required_facts | difference(ansible_facts.keys() |
          # list) | length > 0` gate around a `setup:` re-gather task: with
          # no filtering, the "still-needed facts" list was always the
          # full required-facts list regardless of what was already
          # gathered, so the guard never skipped - a redundant `setup:` re-
          # run every time instead of a correctness bug on its own, but a
          # PLAY RECAP divergence (task counted as "ok" instead of
          # "skipped") that would recur in any role using this common
          # required-facts guard pattern.
          positional, kwargs = split_positional_and_kwargs(filter_args, any_kwarg: true)
          other = FilterCore.set_second_arg("difference", positional, kwargs)
          JSON::Any.new(FilterCore.difference(FilterCore.set_operand_items(value, true), FilterCore.set_operand_items(other, false)))
          # No BARE ansible.utils name is in this when-list: they are
          # collection filters, not core, so they fall through to
          # krikri's unknown-filter failure like ansible-core does (issues
          # #134 and #335 - bersace.dockerdns rounds run bare
          # `ipaddr`/`ipaddr(1)`, the exact shapes real fails at template
          # compile or finalization). The ansible.netcommon FQCN spellings
          # of the three redirecting names are unknown for the same reason:
          # the pinned 8.1.0 ships no ipaddr plugin and no onward redirect
          # (issues #2064 and #2499).
        when "ansible.utils.ipaddr", "ansible.utils.ipv4", "ansible.utils.ipv6",
             "ansible.utils.ipsubnet", "ansible.utils.ipmath",
             "ansible.utils.next_nth_usable", "ansible.utils.previous_nth_usable",
             "ansible.utils.network_in_network", "ansible.utils.network_in_usable",
             "ansible.utils.ip4_hex", "ansible.utils.nthhost", "ansible.utils.ipwrap"
          # ansible.utils ipaddr family - shared core in ipaddr_core.cr,
          # mirrored against ansible-core 2.19.4 + ansible.utils +
          # netaddr 1.3.0 (every query probed live). Also registered on
          # the krikri-jinja side (krikri_jinja_filters.cr) under the
          # same spellings so .j2 template files and {% %} blocks
          # resolve the same names. The real plugins merge kwargs over
          # the positional args (`data.update(kwargs)`), so the keyword
          # spellings of the options (query/amount/index/offset/test/
          # delimiter, issue #3798) resolve through the same helpers.
          positional, kwargs = split_filter_args_with_kwargs(filter_args)
          short_name = filter_name.rpartition('.').last
          if detail = IpAddrCore.unsupported_kwargs_message(short_name, kwargs.keys)
            raise Krikri::FilterPluginError.new(PluginFailure.message("filter", filter_name, detail), detail)
          end
          bound = bind_family_options(short_name, value, positional, kwargs)
          if detail = IpAddrCore.validate_bound_options(bound)
            raise Krikri::FilterPluginError.new(PluginFailure.message("filter", filter_name, detail), detail)
          end
          case short_name
          when "ipaddr"
            version = bound["version"]?.try(&.as_i?)
            version = nil if version == 0
            alias_name = bound.has_key?("alias") ? family_option_text(bound, "alias") : "ipaddr"
            IpAddrCore.ipaddr(bound["value"], family_option_text(bound, "query"), version, alias_name)
          when "ipv4"
            IpAddrCore.ipaddr(bound["value"], family_option_text(bound, "query"), 4, "ipv4")
          when "ipv6"
            IpAddrCore.ipaddr(bound["value"], family_option_text(bound, "query"), 6, "ipv6")
          when "ipsubnet"
            IpAddrCore.ipsubnet(bound["value"], family_option_text(bound, "query"),
              family_option_optional_text(bound, "index"))
          when "ipmath"
            amount_arg = bound["amount"]?
            amount = amount_arg.try(&.as_i?)
            unless amount
              shown = amount_arg ? PythonRepr.repr(amount_arg) : "None"
              raise IpAddrCore::IpError.new("You must pass an integer for arithmetic; #{shown} is not a valid integer")
            end
            IpAddrCore.ipmath(bound["value"], amount)
          when "next_nth_usable"
            offset = bound["offset"]?.try(&.as_i?)
            raise IpAddrCore::IpError.new("Must pass in an integer") unless offset
            IpAddrCore.next_nth_usable(bound["value"], offset)
          when "previous_nth_usable"
            offset = bound["offset"]?.try(&.as_i?)
            raise IpAddrCore::IpError.new("Must pass in an integer") unless offset
            IpAddrCore.previous_nth_usable(bound["value"], offset)
          when "network_in_network"
            IpAddrCore.network_in_network(bound["value"], bound["test"]? || JSON::Any.new(nil))
          when "network_in_usable"
            IpAddrCore.network_in_usable(bound["value"], bound["test"]? || JSON::Any.new(nil))
          when "ip4_hex"
            IpAddrCore.ip4_hex(bound["arg"], family_option_text(bound, "delimiter"))
          when "nthhost"
            # the query is a string in the plugin's argspec ('7' and 7
            # both work live); the core parses it and returns FALSE for
            # empty/non-integer instead of erroring
            IpAddrCore.nthhost(bound["value"], family_option_text(bound, "query"))
          when "ipwrap"
            IpAddrCore.ipwrap(bound["value"], family_option_text(bound, "query"))
          else
            UnknownFilter.raise_error(filter_name)
          end
        else
          # Unknown filter - Ansible raises ("Syntax error in
          # template: No filter named 'bodsch.core.type'.", verified
          # live) and fails the task; this used to return *value*
          # unchanged, which is silent corruption: a third-party
          # collection's custom filter (bodsch.core.type,
          # bodsch.core.upgrade, ... - the whole no-arbitrary-Python
          # scope cut) left its operand un-filtered, and the downstream
          # `when:`/`set_fact:` built on it then failed with a confusing
          # type error ("Conditional result (True) was derived from
          # value of type 'dict'") instead of naming the unsupported
          # filter. Modules already report "unavailable modules"
          # explicitly; filters now degrade the same clear way.
          #
          # Only reached for a name NEITHER this engine NOR krikri-jinja
          # implements: ExpressionEvaluator tries krikri-jinja first
          # (#render_via_jinja_value) and only falls back here when
          # that raises, so every krikri-jinja-native filter name is resolved
          # before this branch can see it.
          #
          # Before raising, one last chance: a role-local
          # `filter_plugins/*.py` (or playbook-adjacent one) may define
          # the name - Ansible loads those on the controller the
          # same way it loads role-private `library/*.py` modules.
          # Delegated to the controller's own python3 (see
          # PythonFilterRunner); any failure there (no python3, plugin
          # error, an exception inside the filter) falls straight back
          # to the same raise as before, so roles without custom filter
          # plugins behave exactly as they did.
          if custom = try_python_filter(value, filter_name, filter_args)
            custom
          else
            UnknownFilter.raise_error(filter_name)
          end
        end
      end

      # The operand class name real's sum() TypeError reports: containers
      # reach the filter as the controller's lazy wrapper even as literals
      # (live-verified vs 2.21.6), while scalars keep the plain Python name.
      private def sum_operand_type(value : JSON::Any) : String
        case value.raw
        when Array then "_AnsibleLazyTemplateList"
        when Hash  then "_AnsibleLazyTemplateDict"
        else            python_arg_type_name(value)
        end
      end
    end
  end
end
