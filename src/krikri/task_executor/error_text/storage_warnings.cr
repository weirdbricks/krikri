require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # ansible-core warns whenever a groupby result (a
    # GroupTuple namedtuple) lands in variable storage - task-arg
    # finalization and set_fact values both count (originally live-verified
    # vs 2.19.11); the
    # warning is "[WARNING]: Type 'GroupTuple' is unsupported in variable
    # storage, converting to 'list'." with an Origin block at the param
    # KEY's own position, deduplicated like Ansible's Display dedup.
    @@groupby_storage_warnings = Set(String).new

    private def warn_groupby_storage(task : Task) : Nil
      warn_storage_conversion(task,
        "[WARNING]: Type 'GroupTuple' is unsupported in variable storage, converting to 'list'.",
        @@groupby_storage_warnings) { |value| groupby_reaches_storage?(value) }
    end

    private def warn_storage_conversion(task : Task, text : String, seen : Set(String), &reaches : String -> Bool) : Nil
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)
      lines : Array(String)? = nil
      module_position : {Int32, Int32}? = nil
      module_position_computed = false
      task.params.each do |key, value|
        next unless reaches.call(value)
        lines = begin
          cached_file_lines(path)
        rescue File::Error | ArgumentError
          next
        end
        file_lines = lines || return
        unless module_position_computed
          module_position = module_key_position(file_lines, task)
          module_position_computed = true
        end
        found_module_idx, module_col = module_position || next
        param_idx, param_col = locate_param_key_position(file_lines, found_module_idx, key) ||
                               {found_module_idx, module_col}
        dedup_key = "#{path}:#{param_idx + 1}:#{param_col}"
        next unless seen.add?(dedup_key)
        STDERR.puts text
        STDERR.puts origin_context_block(path, file_lines, param_idx + 1, param_col)
        STDERR.puts
      end
    end

    # Dedup set for the Markup storage warning (see #warn_markup_storage).
    @@markup_storage_warnings = Set(String).new

    # ansible-core warns when task-arg finalization stores a value
    # still tagged as a jinja2 Markup (a str subclass; originally
    # live-verified vs 2.19.11):
    # "[WARNING]: Type 'Markup' is unsupported in variable storage,
    # converting to 'str'." with an Origin at the param's value token,
    # deduped per loop. The producing vs soft_str-preserving filters live in
    # MARKUP_PRODUCING_FILTERS / MARKUP_STORAGE_PRESERVING_FILTERS below;
    # any other filter rebuilds a plain str, and text around a lone
    # expression never yields a whole-value Markup.
    private def warn_markup_storage(task : Task) : Nil
      warn_storage_conversion(task,
        "[WARNING]: Type 'Markup' is unsupported in variable storage, converting to 'str'.",
        @@markup_storage_warnings) { |value| markup_reaches_storage?(value) }
    end

    MARKUP_PRODUCING_FILTERS          = %w[safe escape e forceescape tojson]
    MARKUP_STORAGE_PRESERVING_FILTERS = %w[trim string default d lower upper capitalize title]

    # True when the whole param (stripped) is one `{{ ... }}` expression
    # whose chain ends on a Markup: walk the filters after the base
    # expression, a Markup-producing filter turns the state on, a
    # soft_str-preserving filter keeps whatever state it had, and any
    # other filter rebuilds a plain str (turn it off).
    private def markup_reaches_storage?(value : String) : Bool
      stripped = value.strip
      return false unless stripped.size > 4 &&
                          stripped.starts_with?("{{") && stripped.ends_with?("}}") &&
                          !stripped[2...-2].includes?("{{")
      segments = markup_filter_segments(VarSubstitutor.whole_span_expression(stripped))
      markup = false
      segments.each_with_index do |segment, idx|
        next if idx == 0
        name = markup_filter_name(segment)
        if name.in?(MARKUP_PRODUCING_FILTERS)
          markup = true
        elsif !name.in?(MARKUP_STORAGE_PRESERVING_FILTERS)
          markup = false
        end
      end
      markup
    end

    # A filter chain's `|`-separated segments split only at the chain's
    # top level: parentheses, brackets and string literals keep their
    # content together, so an argument like default('a|b') stays one
    # segment instead of ending the passthrough check early.
    private def markup_filter_segments(inner : String) : Array(String)
      segments = [] of String
      start = 0
      depth = 0
      quote = nil
      inner.each_char_with_index do |char, idx|
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"'
            quote = char
          when '(', '[', '{'
            depth += 1
          when ')', ']', '}'
            depth -= 1
          when '|'
            if depth.zero?
              segments << inner[start...idx].strip
              start = idx + 1
            end
          end
        end
      end
      segments << inner[start..].strip
      segments
    end

    # A chain segment's filter name: the leading identifier it is spelled
    # with ("default" in default('q')); "" when the segment doesn't spell
    # a filter name.
    private def markup_filter_name(segment : String) : String
      (match = segment.match(/\A[A-Za-z_][A-Za-z0-9_]*/)) ? match[0] : ""
    end

    # The shape a groupby chain hands to storage. do_groupby yields a LIST
    # of GroupTuple pairs; indexing (or first/last) reaches ONE pair, and
    # any further element access - `[0][0]`, `.0`, `.grouper`, `.list`,
    # `first | first` - leaves the pair behind. Ansible's storage warning
    # fires exactly when a pair is still there, so a value extracted from
    # one does not warn (live-verified vs 2.21.6, issue #2805).
    private enum GroupbyShape
      Pairs
      Pair
      Other
    end

    # Whether a groupby result survives to the value's storage: walk the
    # chain after each `groupby(...)` call and warn when it still yields a
    # pair. A tail this walker cannot parse keeps the earlier text-level
    # approximation: only a chain segment that clearly rebuilds the value
    # (map and the scalar extractors) suppresses the warning.
    private def groupby_reaches_storage?(value : String) : Bool
      offset = 0
      while (rel = value.index("groupby(", offset))
        offset = rel + "groupby(".size
        tail = groupby_chain_tail(value, rel) || next
        case groupby_chain_shape(tail)
        when GroupbyShape::Pairs, GroupbyShape::Pair then return true
        when GroupbyShape::Other                     then next
        else
          return true unless tail.matches?(/\|\s*(map|length|count|sum|join|first|last|min|max)\b/)
        end
      end
      false
    end

    # The text a groupby call's chain continues with, up to the end of the
    # enclosing `{{ }}` expression, or nil when the call is unterminated.
    private def groupby_chain_tail(value : String, call_start : Int32) : String?
      rest = value[(call_start + "groupby(".size)..]
      depth = 1
      close = nil
      rest.each_char_with_index do |char, idx|
        depth += 1 if char == '('
        if char == ')' && (depth -= 1) == 0
          close = idx
          break
        end
      end
      return nil unless close
      rest[(close + 1)..].split("}}").first
    end

    # The shape the tail leaves, or nil when it uses syntax the walker does
    # not model (the caller then falls back to the old approximation).
    private def groupby_chain_shape(tail : String) : GroupbyShape?
      shape = GroupbyShape::Pairs
      index = 0
      while index < tail.size
        case tail[index]
        when ' ', '\t', ')'
          index += 1
        when '|'
          index += 1
          while index < tail.size && tail[index].whitespace?
            index += 1
          end
          name = tail[index..].match(/\A[A-Za-z_][A-Za-z0-9_.]*/).try(&.[0]) || return nil
          index += name.size
          index = groupby_skip_parens(tail, index) if index < tail.size && tail[index] == '('
          shape = groupby_filter_shape(name, shape)
        when '.'
          index += 1
          name = tail[index..].match(/\A[A-Za-z0-9_]+/).try(&.[0]) || return nil
          index += name.size
          shape = GroupbyShape::Other
        when '['
          close = groupby_bracket_close(tail, index) || return nil
          content = tail[(index + 1)...close].strip
          shape = groupby_index_shape(content, shape)
          index = close + 1
        else
          return nil
        end
      end
      shape
    end

    # A filter segment's effect: only a sequence filter keeps the pairs;
    # first/last reach one pair, and anything else (map, a scalar extractor,
    # attr) rebuilds the value. default only returns its input, so it keeps
    # whatever shape it was given.
    private def groupby_filter_shape(name : String, shape : GroupbyShape) : GroupbyShape
      case shape
      when GroupbyShape::Pairs
        case name
        when "first", "last"
          GroupbyShape::Pair
        when "default", "d", "list", "reverse", "sort", "unique", "groupby", "batch"
          GroupbyShape::Pairs
        else
          name.starts_with?("select") || name.starts_with?("reject") ? GroupbyShape::Pairs : GroupbyShape::Other
        end
      when GroupbyShape::Pair
        name == "default" || name == "d" ? GroupbyShape::Pair : GroupbyShape::Other
      else
        GroupbyShape::Other
      end
    end

    # Indexing a pair sequence gives one pair, unless the subscript is a
    # slice; indexing a pair's element leaves the pair.
    private def groupby_index_shape(content : String, shape : GroupbyShape) : GroupbyShape
      return GroupbyShape::Other unless shape.pairs?
      content.includes?(':') ? GroupbyShape::Pairs : GroupbyShape::Pair
    end

    # The `]` matching the `[` at *open*, honoring nesting and quotes.
    private def groupby_bracket_close(text : String, open : Int32) : Int32?
      depth = 0
      quote = nil
      (open...text.size).each do |index|
        char = text[index]
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"' then quote = char
          when '['       then depth += 1
          when ']'
            depth -= 1
            return index if depth.zero?
          end
        end
      end
      nil
    end

    # The index just past the parenthesized argument list starting at *open*.
    private def groupby_skip_parens(text : String, open : Int32) : Int32
      depth = 0
      quote = nil
      index = open
      while index < text.size
        char = text[index]
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"' then quote = char
          when '('       then depth += 1
          when ')'
            depth -= 1
            return index + 1 if depth.zero?
          end
        end
        index += 1
      end
      index
    end
  end
end
