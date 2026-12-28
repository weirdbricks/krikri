require "json"

module Krikri
  module VariableSubstitutor
    # List-producing lookups (list dispatch, together, flatten, varnames) -
    # extracted verbatim from expression_evaluator.cr (lookup-dispatch split).
    class ExpressionEvaluator
      private def evaluate_lookup_list(lookup_type : String?, parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String?
        case lookup_type
        when "list"
          # lookup('list', a, b, c) - Ansible's own list lookup:
          # returns every term given, as a real list (mainly exists so
          # a caller can always treat the result as a list regardless
          # of how many terms were given).
          lookup_scalar_result(parts[1..].map { |part| evaluate_lookup_term(part.strip) }, kwargs, query_mode)
        when "items"
          # lookup('items', list1, list2, ...) - Ansible's own
          # items lookup: flattens list/tuple terms one level
          # (itertools.chain, not a deep flatten) while every other term
          # (a bare string - its characters are NOT split - a dict, a
          # number, None) is kept as ONE item (live-verified against
          # ansible-core 2.19.11: `query('items', 'ab')` is ['ab'], not
          # ['a', 'b']).
          terms = parts[1..].flat_map do |part|
            value = evaluate_lookup_term(part.strip)
            value.as_a? || [value]
          end
          lookup_scalar_result(terms, kwargs, query_mode)
        when "flattened"
          # lookup('flattened', t1, t2, ...) - Ansible's own flattened
          # lookup: deep-flattens every term (nested lists flattened
          # recursively, non-list scalars kept as whole items - a string is
          # never split) and returns the flat list; via the scalar
          # `lookup()` spelling Ansible comma-joins the results. Was
          # entirely unimplemented here - fell through every case to the
          # "undefined" fallback, feeding the literal string "undefined" to
          # the consumer: HanXHX.debian_bootstrap's
          # `pkg: "{{ lookup('flattened', dbs_packages,
          # dbs_distro_packages) }}"` (round 821001) made the apt plugin
          # fail with "No package matching 'undefined' is available".
          items = lookup_flatten(parts[1..].map { |part| evaluate_lookup_term(part.strip) })
          lookup_scalar_result(items, kwargs, query_mode)
        when "together"
          evaluate_lookup_together(parts, kwargs, query_mode)
        when "nested"
          # lookup('nested', list1, list2, ...) - Ansible's own
          # nested lookup: a nested-loop Cartesian product of the given
          # lists (same shape as the `product` filter, but as lookup
          # terms rather than a piped value) - the classic with_nested:
          # source. Each product row then goes through LookupBase._flatten,
          # which EXTENDS a list/tuple member into the row instead of
          # nesting it: `nested([[1,2],[3]], ['a'])` is real's
          # `[[1, 2, "a"], [3, "a"]]`, not `[[[1,2],"a"], [[3],"a"]]`
          # (issue #2863).
          if parts.size <= 1
            raise LookupPluginError.new(
              "The lookup plugin 'nested' failed: with_nested requires at least one element in the nested list")
          end
          lists = parts[1..].map { |part| lookup_iterable_term(evaluate_lookup_term(part.strip), "nested") }
          result = lists.reduce([[] of JSON::Any]) { |acc, list| acc.flat_map { |row| list.map { |item| row + [item] } } }
          lookup_single_element_result(result.map { |row| JSON::Any.new(flatten_lookup_row(row)) }, kwargs, query_mode)
        when "lines"
          lookup_lines(parts, kwargs, query_mode)
        when "varnames"
          evaluate_lookup_varnames(parts, kwargs, query_mode)
        when "fileglob"
          evaluate_lookup_fileglob(parts, kwargs, query_mode)
        end
      end

      # LookupBase._flatten applied to ONE product row: every list/tuple
      # member is spliced into the row, everything else stays an element.
      # Applied only to the row, never recursively - a list nested inside a
      # member survives as an element.
      private def flatten_lookup_row(row : Array(JSON::Any)) : Array(JSON::Any)
        row.flat_map do |item|
          item.as_a? || [item]
        end
      end

      # lookup('together', list1, list2, ...) - Ansible's own
      # together lookup: zips the given lists together (itertools.
      # izip_longest, padding shorter lists with null), returning a list
      # of lists - the classic with_together: parallel-iteration source.
      # Pulled out of #evaluate_lookup_list's own case dispatch to keep
      # that method's cyclomatic complexity under the repo's threshold -
      # purely a split, no behavior change.
      private def evaluate_lookup_together(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        if parts.size <= 1
          raise LookupPluginError.new(
            "The lookup plugin 'together' failed: with_together requires at least one element in each list")
        end
        lists = parts[1..].map { |part| lookup_iterable_term(evaluate_lookup_term(part.strip), "together") }
        size = lists.max_of?(&.size) || 0
        # Same per-row LookupBase._flatten as nested: together.py's rows
        # are zip_longest tuples and `together([['a','b'],[1]])` is real's
        # `[["a", "b"], [1]]`, not `[[["a","b"]], [[1]]]` (issue #2863).
        rows = (0...size).map { |i| lists.map { |list| list[i]? || JSON::Any.new(nil) } }
        lookup_single_element_result(rows.map { |row| JSON::Any.new(flatten_lookup_row(row)) }, kwargs, query_mode)
      end

      # Ansible's own flattened lookup runs every term through
      # module_utils' deep `flatten` - nested lists flattened recursively,
      # non-list scalars kept as whole items (a string is never split).
      private def lookup_flatten(values : Array(JSON::Any)) : Array(JSON::Any)
        values.flat_map do |value|
          if (arr = value.as_a?)
            lookup_flatten(arr)
          else
            [value]
          end
        end
      end

      # lookup('varnames', 'regex1', 'regex2', ...) - Ansible's own
      # varnames lookup: for each term (outer) in order, compile the regex
      # (failing with Python re's wording) and append every variable name
      # (inner) matching it. Duplicates across/within terms are allowed and
      # non-string terms are the plugin's Invalid setting identifier error.
      private def evaluate_lookup_varnames(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        names = @vars.keys
        values = [] of JSON::Any
        parts[1..].each do |part|
          term = evaluate_lookup_term(part.strip)
          raw = term.raw
          unless raw.is_a?(String) && Krikri.bigint_digits(raw).nil?
            raise PythonLookupRunner::LookupError.new(
              "The lookup plugin 'varnames' failed: Invalid setting identifier, \"#{lookup_python_str(term)}\" is not a string, it is a #{lookup_term_python_type(term)}"
            )
          end
          pattern = term.raw.as(String)
          regex = begin
            VariableSubstitutor::FilterEngine.cached_regex(pattern)
          rescue ex : Exception
            detail = "Unable to use \"#{pattern}\" as a search parameter: #{ex.message || "invalid regular expression"}"
            error = PythonLookupRunner::LookupError.new("The lookup plugin 'varnames' failed: #{detail}")
            error.cause_record = detail
            raise error
          end
          names.each do |name|
            values << JSON::Any.new(name) if regex.matches?(name)
          end
        end
        lookup_scalar_result(values, kwargs, query_mode)
      end

      # The community.general Cartesian lookup: an itertools.product over
      # every argument. Each term goes through listify_lookup_plugin_terms
      # - a LIST iterates as-is, a string or any other non-iterable (int,
      # bool, None) wraps as a single-element list, and a dict iterates its
      # keys - so cartesian('ab', ['x','y']) yields [['ab', 'x'],
      # ['ab', 'y']] rather than iterating the string. Any EMPTY argument
      # makes the whole product empty (itertools.product semantics), and
      # zero arguments is the plugin's own hard error
      # ("with_cartesian requires at least one element in each list"),
      # which Ansible surfaces as a real task failure - the same
      # "The lookup plugin '<name>' failed: ..." message shape the generic
      # lookup routing already expects. Each row is the product tuple put
      # through LookupBase._flatten: nested LIST (and tuple) elements
      # spread one level into the row - cartesian([[1, 2], 3], ['x', 'y'])
      # yields [[1, 2, 'x'], [1, 2, 'y'], [3, 'x'], [3, 'y']] (live-verified
      # against ansible-core 2.19.11 + community.general 12.5.0). Pulled
      # out of #evaluate_lookup_list's own case dispatch to keep that
      # method's cyclomatic complexity under the repo's threshold - it
      # sits in #evaluate_lookup's dispatch chain instead of a case
      # there, and returns nil for any other lookup type.
      private def evaluate_lookup_cartesian(lookup_type : String?, parts : Array(String)) : String?
        return nil unless lookup_type == "cartesian"
        cartesian_lists = parts[1..].map { |part| lookup_cartesian_term(evaluate_lookup_term(part.strip)) }
        if cartesian_lists.empty?
          raise Krikri::PythonLookupRunner::LookupError.new(
            "The lookup plugin 'cartesian' failed: with_cartesian requires at least one element in each list"
          )
        end
        cartesian_rows = cartesian_lists.reduce([[] of JSON::Any]) do |acc, cartesian_list|
          acc.flat_map do |cartesian_row|
            cartesian_list.flat_map do |item|
              nested = item.as_a?
              widened_row = cartesian_row.dup
              nested ? widened_row.concat(nested) : widened_row << item
              [widened_row]
            end
          end
        end
        cartesian_rows.to_json
      end

      # One cartesian lookup argument through
      # listify_lookup_plugin_terms: a list iterates as-is (nested lists
      # left to the row's _flatten), a dict iterates its keys, a string is
      # ITS OWN element (stripped) rather than iterating its characters,
      # and every other scalar wraps as a single-element list.
      private def lookup_cartesian_term(value : JSON::Any) : Array(JSON::Any)
        if (array = value.as_a?)
          array
        elsif (hash = value.as_h?)
          hash.keys.map { |key| JSON::Any.new(key) }
        elsif (string = value.as_s?)
          [JSON::Any.new(string.strip)]
        else
          [value]
        end
      end

      private def lookup_array(value : JSON::Any?) : Array(JSON::Any)
        value.try(&.as_a?) || [] of JSON::Any
      end

      # One together/nested TERM as Python iterates it: the plugin hands
      # the term itself to zip_longest/product, so a list yields its
      # elements, a string one element per CHARACTER and a dict its keys.
      # lookup_array's list-only shape collapsed a string term to zero
      # columns, so `query('together','x','y')` came back [] where real
      # answers [["x","y"]] (issue #2753). A non-iterable term fails the
      # same way real does instead of contributing nothing.
      private def lookup_iterable_term(value : JSON::Any, plugin : String) : Array(JSON::Any)
        case raw = value.raw
        when Array then value.as_a
        when String
          if Krikri.bigint_digits(raw)
            raise PythonLookupRunner::LookupError.new(
              "The lookup plugin '#{plugin}' failed: '_AnsibleTaggedInt' object is not iterable"
            )
          end
          raw.chars.map { |char| JSON::Any.new(char.to_s) }
        when Hash then value.as_h.keys.map { |key| JSON::Any.new(key) }
        else
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin '#{plugin}' failed: '#{lookup_python_type_name(value)}' object is not iterable"
          )
        end
      end

      # Runs a per-TERM lookup body once for every term and combines the
      # results the way ansible-core's _invoke_lookup does: query() and
      # wantlist=True hand the sequence back as a JSON list, a plain
      # lookup() comma-joins it. Every scalar arm used to read parts[1]
      # only, so `lookup('file', a, b)` silently dropped every term after
      # the first and wantlist=True was not a list at all.
      private def lookup_terms_sequence(parts : Array(String), kwargs : Array(String), query_mode : Bool,
                                        & : String -> String) : String
        return "undefined" if parts.size < 2
        values = [] of String
        parts[1..].each do |term|
          rendered = yield term
          return "undefined" if rendered == "undefined"
          values << rendered
        end
        if query_mode || kwargs.any? { |part| part.strip.downcase.starts_with?("wantlist=true") }
          return values.to_json
        end
        values.join(",")
      end

      # A scalar `lookup(...)`'s list-producing result: ansible-core's
      # _invoke_lookup joins with ",".join and returns the sequence AS-IS
      # when that raises TypeError, so only an all-string result
      # comma-joins - one non-string element (an Int64, or a
      # BIGINT_SENTINEL_PREFIX-marked string, which IS an integer too wide
      # for Int64 - issue #695) keeps the real list. Joining a marked
      # string used to leak the marker into the rendered text. A query()
      # or wantlist=True caller always keeps the list.
      private def lookup_scalar_result(items : Array(JSON::Any), kwargs : Array(String), query_mode : Bool) : String
        list_form = query_mode ||
                    kwargs.any? { |part| part.strip.downcase.starts_with?("wantlist=true") } ||
                    # An EMPTY result is left as the empty sequence (never
                    # joined to ""): 2.19's munging only kicks in for a
                    # truthy result, so `lookup('items', *[])` renders "[]".
                    items.empty? ||
                    lookup_join_list_form?(items)
        # Assigned on BOTH branches: a nested lookup evaluated on this
        # evaluator must never leave a stale true behind a joined str.
        @lookup_list_form = list_form
        if list_form
          # The embedded bare-call renderer (#evaluate_bare_lookup_call)
          # must know this result kept its list - it renders Python repr
          # for list-kept results (and, since issue #698, for an unwrapped
          # single element), never for a joined str (issue #695).
          lookup_single_element_result(items, kwargs, query_mode)
        else
          items.map { |item| item.as_s }.join(",")
        end
      end

      # A plain lookup() whose list result holds EXACTLY ONE non-string
      # element returns the element itself, not a one-element list:
      # ansible-core's _invoke_lookup does ",".join(result) and, on the
      # TypeError that raises, unwraps a length-1 result (issue #698). A
      # BIGINT_SENTINEL_PREFIX-marked string IS that element's integer
      # too. Empty and multi-element results keep the list, as does any
      # query()/wantlist=True call; all-string results are decided by the
      # caller (they still comma-join).
      private def lookup_single_element_result(items : Array(JSON::Any), kwargs : Array(String), query_mode : Bool) : String
        if !query_mode &&
           !kwargs.any? { |part| part.strip.downcase.starts_with?("wantlist=true") } &&
           items.size == 1 && lookup_join_list_form?(items)
          # The embedded bare-call renderer (#evaluate_bare_lookup_call)
          # must repr the unwrapped element the same way it reprs a kept
          # list (it reads #lookup_list_form, never the text's shape).
          @lookup_list_form = true
          return items[0].to_json
        end
        items.to_json
      end

      # Whether a scalar lookup() result must keep its list form instead
      # of comma-joining: ansible-core's _invoke_lookup joins with
      # ",".join and returns the sequence AS-IS when that raises
      # TypeError, so only an all-plain-string result joins - one
      # non-string element (an Int64, or a BIGINT_SENTINEL_PREFIX-marked
      # string, which IS an integer too wide for Int64 - issue #695)
      # keeps the real list (joining a marked string leaked the marker
      # into the rendered text).
      private def lookup_join_list_form?(items : Array(JSON::Any)) : Bool
        items.any? do |item|
          !(raw = item.raw).is_a?(String) || !Krikri.bigint_digits(raw).nil?
        end
      end
    end
  end
end
