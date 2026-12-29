require "json"
require "big"
require "../param_sentinels"
# as_simplerepr_text renders containers through ResultDisplay.python_repr.
require "../task_executor/result_display"

module Krikri
  module VariableSubstitutor
    # Shared value coercion/conversion helpers used by the dispatch and the
    # family helpers (stringification, array/dict coercion, flattening,
    # sorting, numeric coercion, truthiness)
    class FilterEngine
      private def undefined?(value : JSON::Any) : Bool
        case value.raw
        when Nil
          true
        when String
          # Empty string, and also this evaluator's own internal sentinel
          # for "lookup failed" (see VariableLookup#resolve_indexed and
          # many other call sites throughout expression_evaluator.cr) -
          # every one of them renders an unresolved value as the literal
          # text "undefined" rather than a real Undefined type, so a
          # chained dict lookup that misses (`_bootstrap_packages[key] |
          # default(...)`) must treat that literal text the same as a
          # true miss. Found via robertdebock.bootstrap's own
          # `_bootstrap_packages[bootstrap_distribution ~'_'~
          # bootstrap_distribution_major_version] | default(...) |
          # default(...)` (round 18): "Ubuntu_22" isn't a real key, so the
          # first indexing missed and rendered "undefined" - a non-empty
          # string previously - so `default()` never replaced it and the
          # whole chain resolved to the literal package name "undefined",
          # which then failed to install.
          value.as_s.empty? || value.as_s == "undefined"
        else
          false
        end
      end

      private def transform_string(value : JSON::Any, & : String -> String) : JSON::Any
        JSON::Any.new(yield as_string(value))
      end

      # Whether *value* is the hand-rolled engine's undefined marker at
      # filter level: a genuinely missing reference resolves to JSON null
      # before any filter runs (filter_chain_var_head's lenient fallback).
      # The string filters hand such a value straight back instead of
      # stringifying it - Ansible passes an undefined value through string
      # filters unconsumed (verified live against 2.19: an unselected
      # ternary branch never fails) - so a later `default()` in the same
      # chain must still see an undefined input, not the "" as_string(nil)
      # produces. Deliberately narrower than undefined?, whose ""/
      # "undefined" matches also cover defined values a string filter must
      # keep transforming.
      private def undefined_passthrough?(value : JSON::Any) : Bool
        value.raw.nil?
      end

      private def length_of(value : JSON::Any) : Int32
        case value.raw
        when Array
          value.as_a.size
        when Hash
          value.as_h.size
        when String
          value.as_s.size
        when Nil
          # Real Python/Jinja2's len(None) raises TypeError - found via
          # levonet.ci_github_pr_description's `... | length` on a None
          # input, where krikri's own leniency (returning 0) let a task
          # pass that Ansible fails outright with this exact
          # message.
          raise "object of type 'NoneType' has no len()"
        when Int64, Int32, Float64, Bool
          # Same Python-parity class as the NoneType case above, found
          # via srsp.oracle-java (nested dep of wcm_io_devops.aem_cms):
          # `when: java_version > 8 and java_subversion | length == 0`
          # where java_subversion holds a native YAML float (0.1).
          # ansible-core fails the task outright ("object of type
          # '_AnsibleTaggedFloat' has no len()" on 2.19; plain 'float'
          # on <= 2.18), while the `else` coercion below happily took
          # the decimal string repr's length (3) - and because this
          # lenient answer only surfaced through the FALLBACK path (the
          # engine-first evaluation raises, gets rescued, lands here),
          # the task silently skipped/ran instead of failing, leaving
          # krikri to execute ~40 more tasks before dying on a phantom
          # downstream error and diverging the whole recap. len(int/
          # float/bool) has no Python answer but TypeError.
          raise "object of type '#{value.raw.is_a?(Bool) ? "bool" : value.raw.is_a?(Float64) ? "float" : "int"}' has no len()"
        else
          as_string(value).size
        end
      end

      private def as_array(value : JSON::Any) : Array(JSON::Any)
        value.as_a? || [] of JSON::Any
      end

      # Same shape as as_array above - if value is already a JSON Hash,
      # return it; otherwise return an empty Hash.
      #
      # NOTE (round185): this is a coercion for a non-dict value that is
      # nonetheless DEFINED, nothing more. It used to claim it made
      # dict2items "tolerant of undefined ... the way Ansible itself is",
      # which was factually wrong - Ansible hard-fails
      # `{{ x | dict2items }}` for an undefined x, and this leniency was
      # what made a genuinely undefined loop source silently resolve to
      # zero items (buluma.environment). The undefined case is now caught
      # BEFORE any filter runs, by Krikri.undefined_filter_chain_
      # source at the strict-templating and loop-resolution entry points,
      # so nothing downstream of here has to distinguish "missing" from
      # "present but not a dict" - which JSON::Any cannot express anyway.
      private def as_hash(value : JSON::Any) : Hash(String, JSON::Any)
        value.as_h? || {} of String => JSON::Any
      end

      # Ansible's flatten(mylist, levels=None, skip_nulls=True): `levels`
      # is compared with Python's `>= 1` only when a nested sequence is
      # encountered, and decremented with int(levels)-1 (a bool counts as
      # int, a float truncates, a string raises TypeError from the
      # comparison). See core.py's flatten.
      private def flatten_python_array(items : Array(JSON::Any), levels : JSON::Any?, skip_nulls : Bool) : Array(JSON::Any)
        result = [] of JSON::Any
        items.each do |item|
          raw = item.raw
          if skip_nulls && (raw.nil? || raw == "None" || raw == "null")
            next
          end
          if raw.is_a?(Array(JSON::Any))
            if levels.nil? || levels.raw.nil?
              result.concat(flatten_python_array(raw, nil, skip_nulls))
            elsif (level_value = levels) && flatten_levels_at_least_one?(level_value)
              result.concat(flatten_python_array(raw, flatten_levels_decrement(level_value), skip_nulls))
            else
              result << item
            end
          else
            result << item
          end
        end
        result
      end

      private def flatten_levels_at_least_one?(levels : JSON::Any) : Bool
        case raw = levels.raw
        when Bool         then raw
        when Int64, Int32 then raw >= 1_i64
        when Float64      then raw >= 1.0
        when String       then raise "'>=' not supported between instances of 'str' and 'int'"
        else                   raise "'>=' not supported between instances of '#{Krikri.python_type_name(levels)}' and 'int'"
        end
      end

      private def flatten_levels_decrement(levels : JSON::Any) : JSON::Any
        case raw = levels.raw
        when Bool         then JSON::Any.new((raw ? 1_i64 : 0_i64) - 1_i64)
        when Int64, Int32 then JSON::Any.new(raw.to_i64 - 1_i64)
        when Float64      then JSON::Any.new(raw.trunc.to_i64 - 1_i64)
        else                   levels
        end
      end

      # Stringifies a JSON::Any the way Ansible/Jinja2 would when a filter
      # needs to treat it as text (e.g. join's own elements, replace's own
      # input) - booleans render capitalized (`True`/`False`), matching
      # VariableLookup#format_value's own convention for template
      # interpolation, since a filter's own string output ultimately feeds
      # back into the same template text either way.
      private def as_string(value : JSON::Any) : String
        case raw = value.raw
        when String
          # A BIGINT_SENTINEL_PREFIX-marked string is an integer too wide
          # for Int64 - Python str(int) is the bare digits.
          Krikri.bigint_digits(raw) || raw
        when Int64, Int32
          value.as_i64.to_s
        when Float64
          value.as_f.to_s
        when Bool
          value.as_bool ? "True" : "False"
        when Nil
          ""
        when Array, Hash
          value.to_json
        else
          value.to_s
        end
      end

      # Jinja2's do_int(value, default=0, base=10): a native int/float/bool
      # truncates directly (base ignored), a STRING parses in *base* first,
      # and any failure falls back to int(float(value)) and finally
      # *default* - so `'ff' | int(base=16)` is 255, `'0x1f' | int(base=16)`
      # is 31 (Python accepts the radix prefix) and `'x' | int(default=7)`
      # is 7, matching Python's int(). The default is returned VERBATIM (it
      # is any value in Python, `int(default='nope')` renders nope), and an
      # integer too wide for Int64 becomes a BIGINT_SENTINEL_PREFIX-marked
      # string like every other wide int.
      private def do_int(value : JSON::Any, default : JSON::Any, base : Int64) : JSON::Any
        case raw = value.raw
        when Int64, Int32
          JSON::Any.new(raw.as(Int64 | Int32).to_i64)
        when Float64
          do_int_float(raw) || default
        when Bool
          JSON::Any.new(raw ? 1_i64 : 0_i64)
        when String
          do_int_string(raw, base) || do_int_float(KrikriJinja.parse_python_float(raw)) || default
        else
          default
        end
      end

      # Python's int(float): an infinity/nan raises OverflowError there, and
      # jinja's do_int answers the default for it rather than failing.
      private def do_int_float(value : Float64?) : JSON::Any?
        return nil unless value
        return nil if value.nan? || value.infinite?
        JSON::Any.new(value.to_i64)
      end

      # Python's int(str, base): optional sign, a radix prefix only when it
      # matches *base* (or base 0 asks the prefix to decide), underscores
      # allowed between digits (PEP 515), and arbitrary precision.
      private def do_int_string(text : String, base : Int64) : JSON::Any?
        body = text.strip
        return if body.empty?
        if base == 0 || (2..36).includes?(base)
          if spelled = do_int_spelling(body, base)
            return do_int_in_base(spelled[0], spelled[1])
          end
        end
        # An invalid base makes Python's int(str, base) raise ValueError,
        # which Jinja's do_int catches and answers with int(float(value)) -
        # `'10' | int(base=1)` is 10, not the default. PEP 515 underscores
        # are accepted by the float fallback too.
        f = KrikriJinja.parse_python_float(body)
        return unless f
        return if f.nan? || f.infinite?
        JSON::Any.new(f.to_i64)
      end

      # The sign-carrying digits and effective radix Python's int() would
      # parse, or nil when the spelling is not an integer in *base*.
      private def do_int_spelling(body : String, base : Int64) : Tuple(String, Int32)?
        text = body
        negative = false
        if text.starts_with?('-') || text.starts_with?('+')
          negative = text.starts_with?('-')
          text = text[1..]
        end
        return if text.empty?
        radix = base == 0 ? do_int_radix(text) : base.to_i32
        text = do_int_strip_prefix(text, radix)
        return if text.empty?
        return unless text.matches?(/\A[0-9A-Za-z]+(?:_[0-9A-Za-z]+)*\z/)
        text = text.delete('_')
        {negative ? "-#{text}" : text, radix}
      end

      # Drops the radix prefix Python's int() accepts for the matching base.
      private def do_int_strip_prefix(text : String, radix : Int32) : String
        if do_int_prefixed?(text, "0x") && radix == 16 ||
           do_int_prefixed?(text, "0o") && radix == 8 ||
           do_int_prefixed?(text, "0b") && radix == 2
          text[2..]
        else
          text
        end
      end

      # Base 0 means the radix prefix decides; a bare number is decimal.
      private def do_int_radix(text : String) : Int32
        do_int_prefixed?(text, "0x") ? 16 : do_int_prefixed?(text, "0o") ? 8 : do_int_prefixed?(text, "0b") ? 2 : 10
      end

      private def do_int_in_base(digits : String, radix : Int32) : JSON::Any?
        negative = digits.starts_with?('-')
        unsigned = negative ? digits[1..] : digits
        if parsed = unsigned.to_i64?(radix)
          return JSON::Any.new(negative ? -parsed : parsed)
        end
        return unless unsigned.matches?(/\A[0-9A-Za-z]+\z/)
        big = unsigned.to_big_i(radix).to_s
        JSON::Any.new(Krikri.bigint_sentinel(negative ? "-#{big}" : big))
      rescue ArgumentError
        nil
      end

      private def do_int_prefixed?(body : String, prefix : String) : Bool
        body.size > 2 && body.downcase.starts_with?(prefix)
      end

      # The stringification Ansible's regex filters apply to their own input:
      # `to_text(value, errors='surrogate_or_strict', nonstring='simplerepr')`
      # (ansible/plugins/filter/core.py's regex_replace/regex_search/
      # regex_findall/regex_escape), i.e. Python's str() for anything that is
      # not already text - a list becomes "['a', 'b']" (single quotes, ", "
      # separators) and a dict "{'k': v}", never as_string's JSON text.
      # caddy_ansible's own `json_query('[].ref') | regex_replace(...)` hands
      # a list to the filter and debug-prints the result, so the repr is
      # user-visible (issue #2088).
      private def as_simplerepr_text(value : JSON::Any) : String
        case value.raw
        when Array, Hash
          ResultDisplay.python_repr(value)
        when Nil
          "None"
        else
          as_string(value)
        end
      end

      private def numeric(value : JSON::Any) : Float64
        case value.raw
        when Int64, Int32
          value.as_i64.to_f64
        when Float64
          value.as_f
        else
          as_string(value).to_f64? || 0.0
        end
      end

      # Jinja2's min/max compare items natively: numbers by value,
      # strings lexicographically. The old min_by/max_by over numeric()
      # coerced every non-numeric item to 0.0, so `['b','a'] | min`
      # returned 'b'. Python 3 would raise TypeError on a mixed
      # number/string comparison; ordering numbers before strings keeps
      # homogeneous-list behavior identical and gives mixed lists a
      # deterministic order instead of a crash.
      private def jinja_extreme(array : Array(JSON::Any), prefer_less : Bool) : JSON::Any?
        return nil if array.empty?
        best = array.first
        array.each do |item|
          cmp = jinja_native_compare(item, best)
          better = prefer_less ? cmp < 0 : cmp > 0
          best = item if better
        end
        best
      end

      private def jinja_native_compare(a : JSON::Any, b : JSON::Any) : Int32
        a_num = a.raw.is_a?(Int64 | Int32 | Float64)
        b_num = b.raw.is_a?(Int64 | Int32 | Float64)
        if a_num && b_num
          # Float#<=> is nilable (NaN); compare by difference instead.
          diff = numeric(a) - numeric(b)
          diff < 0 ? -1 : diff > 0 ? 1 : 0
        elsif a_num
          -1
        elsif b_num
          1
        else
          as_string(a) <=> as_string(b)
        end
      end

      private def truthy?(value : JSON::Any) : Bool
        case value.raw
        when Nil
          false
        when Bool
          value.as_bool
        when String
          !value.as_s.empty?
        when Int64, Int32
          value.as_i64 != 0
        when Float64
          value.as_f != 0.0
        when Array
          !value.as_a.empty?
        when Hash
          !value.as_h.empty?
        else
          true
        end
      end

      # Jinja2's do_sort / ansible.builtin.sort is Python's sorted() over
      # the list with an optional key: case folding unless case_sensitive
      # is true, an attribute to sort dicts by, and a REVERSE sort that
      # keeps equal keys in their original order (live-verified vs
      # 2.21.6: `['b','A','a'] | sort(true)` is ['b','A','a'], not the
      # ['b','a','A'] a sort-then-reverse gives). Python's ordering also
      # REFUSES a mixed-type list - `[3,'a',1,'B'] | sort` raises "'<'
      # not supported between instances of 'str' and 'int'" - where
      # krikri's old stringify-and-sort silently imposed an order (issue
      # #2729).
      private def sort_json(items : Array(JSON::Any), reverse : Bool = false,
                            case_sensitive : Bool = false,
                            attribute : String? = nil) : Array(JSON::Any)
        keys = items.map do |item|
          key = attribute ? sort_attribute_value(item, attribute) : item
          if !case_sensitive && (text = key.as_s?) && Krikri.bigint_digits(text).nil?
            JSON::Any.new(text.downcase)
          else
            key
          end
        end
        # Python's sort makes its first comparison as `items[1] < items[0]`
        # (Timsort's ascending-run probe), so that is the pair whose
        # operand types its TypeError names.
        compare_sort_keys(keys[1], keys[0]) if keys.size >= 2
        decorated = items.map_with_index { |item, index| {keys[index], item, index} }
        # The index tiebreak keeps equal keys in their original order, and
        # is left ascending even when reversed, which is what makes the
        # reverse sort stable (Python's own reverse=True behavior).
        decorated.sort! do |left, right|
          comparison = compare_sort_keys(left[0], right[0])
          comparison = -comparison if reverse
          comparison == 0 ? left[2] <=> right[2] : comparison
        end
        decorated.map { |pair| pair[1] }
      end

      private def sort_attribute_value(item : JSON::Any, attribute : String) : JSON::Any
        current = item
        attribute.split('.').each do |part|
          hash = current.as_h?
          return JSON::Any.new(nil) unless hash
          current = hash[part]? || JSON::Any.new(nil)
        end
        current
      end

      # Python's `<` for the shapes sort compares, raising its own TypeError
      # with the operand types in comparison order when the two elements
      # cannot be ordered against each other.
      private def compare_sort_keys(left : JSON::Any, right : JSON::Any) : Int32
        if (left_num = sort_numeric(left)) && (right_num = sort_numeric(right))
          return (left_num <=> right_num) || 0
        end
        if (left_text = left.as_s?) && (right_text = right.as_s?)
          return (left_text <=> right_text) || 0
        end
        raise "'<' not supported between instances of '#{sort_type_name(left)}' and '#{sort_type_name(right)}'"
      end

      private def sort_type_name(value : JSON::Any) : String
        if (text = value.as_s?) && Krikri.bigint_digits(text)
          "int"
        else
          python_arg_type_name(value)
        end
      end

      private def sort_numeric(value : JSON::Any) : Float64?
        case raw = value.raw
        when Bool    then raw ? 1.0 : 0.0
        when Int64   then raw.to_f
        when Float64 then raw
        when String  then Krikri.bigint_digits(raw).try(&.to_f)
        end
      end

      # Python str() of a non-string sort attribute for make_attrgetter's per-item miss (issue #3529,
      # live-verified vs 2.21.6): a wide int prints bare digits, never sentinel bytes.
      private def sort_attribute_wording_json(value : JSON::Any) : String
        case raw = value.raw
        when String         then Krikri.bigint_digits(raw) || raw
        when Bool           then raw ? "True" : "False"
        when Nil            then "None"
        when Int64, Float64 then raw.to_s
        when Array          then "[" + raw.map { |item| sort_attribute_wording_json(item) }.join(", ") + "]"
        when Hash           then "{" + raw.map { |k, v| "'#{k}': #{sort_attribute_wording_json(v)}" }.join(", ") + "}"
        else                     raw.to_s
        end
      end

      # split's separator names a marked bigint by real's tagged class where a plain int stays `int`,
      # and containers by real's lazy classes (issue #3529, live-verified vs 2.21.6).
      private def split_separator_type_name(value : JSON::Any) : String
        if (text = value.as_s?) && Krikri.bigint_digits(text)
          "_AnsibleTaggedInt"
        elsif value.raw.is_a?(Array)
          "_AnsibleLazyTemplateList"
        elsif value.raw.is_a?(Hash)
          "_AnsibleLazyTemplateDict"
        else
          python_arg_type_name(value)
        end
      end
    end
  end
end
