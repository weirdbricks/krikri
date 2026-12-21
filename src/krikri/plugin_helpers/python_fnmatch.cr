module Krikri
  module PluginHelpers
    # Python fnmatch.fnmatchcase, which find's pfilter uses for shell
    # patterns. Crystal's File.match? implements POSIX fnmatch without
    # Python's [!seq] negation (a glob like "[!s]*" matched nothing), and
    # its bracket/escape handling differs in other corners. This is a
    # direct port of CPython 3.13's fnmatch._translate/_join_translated_parts
    # matching rules (including reversed/empty range fixups) without
    # compiling a regex, so it behaves identically on every regex engine.
    module PythonFnmatch
      extend self

      private record ClassSpec, negated : Bool, body : String

      def matches?(name : String, pattern : String) : Bool
        name_chars = name.chars
        pat_chars = pattern.chars
        memo = {} of Tuple(Int32, Int32) => Bool
        match_at(name_chars, pat_chars, 0, 0, memo)
      end

      private def match_at(name : Array(Char), pat : Array(Char), si : Int32, pi : Int32, memo : Hash(Tuple(Int32, Int32), Bool)) : Bool # ameba:disable Metrics/CyclomaticComplexity
        return si == name.size if pi == pat.size
        key = {si, pi}
        if cached = memo[key]?
          return cached
        end

        result = case c = pat[pi]
                 when '*'
                   j = pi + 1
                   while j < pat.size && pat[j] == '*'
                     j += 1
                   end
                   if j == pat.size
                     true
                   else
                     found = false
                     k = si
                     while k <= name.size
                       if match_at(name, pat, k, j, memo)
                         found = true
                         break
                       end
                       k += 1
                     end
                     found
                   end
                 when '?'
                   si < name.size && match_at(name, pat, si + 1, pi + 1, memo)
                 when '['
                   close = class_close(pat, pi + 1)
                   if close.nil?
                     si < name.size && name[si] == '[' && match_at(name, pat, si + 1, pi + 1, memo)
                   else
                     spec = class_spec(pat, pi + 1, close)
                     si < name.size && class_matches?(name[si], spec) && match_at(name, pat, si + 1, close + 1, memo)
                   end
                 else
                   si < name.size && name[si] == c && match_at(name, pat, si + 1, pi + 1, memo)
                 end
        memo[key] = result
        result
      end

      # Index of the ']' closing a class starting at *start* (the character
      # after '['), or nil when Python would treat '[' as a literal.
      private def class_close(pat : Array(Char), start : Int32) : Int32?
        j = start
        j += 1 if j < pat.size && pat[j] == '!'
        j += 1 if j < pat.size && pat[j] == ']'
        while j < pat.size && pat[j] != ']'
          j += 1
        end
        j < pat.size ? j : nil
      end

      # CPython's _translate class handling: split ranges at '-', remove
      # empty/reversed ranges, and carry the escaped class body.
      private def class_spec(pat : Array(Char), start_i : Int32, j : Int32) : ClassSpec
        stuff = translate_class(pat, start_i, j)
        if stuff.starts_with?('!')
          ClassSpec.new(true, stuff[1..])
        elsif stuff.starts_with?('^') || stuff.starts_with?('[')
          ClassSpec.new(false, "\\" + stuff)
        else
          ClassSpec.new(false, stuff)
        end
      end

      private def translate_class(chars : Array(Char), start_i : Int32, j : Int32) : String
        stuff = chars[start_i...j].join
        return stuff.gsub("\\", "\\\\") unless stuff.includes?('-')

        chunks = [] of String
        pos_i = start_i
        k = chars[start_i] == '!' ? start_i + 2 : start_i + 1
        loop do
          found = nil
          pos = k
          while pos < j
            if chars[pos] == '-'
              found = pos
              break
            end
            pos += 1
          end
          break unless found
          chunks << chars[pos_i...found].join
          pos_i = found + 1
          k = found + 3
        end
        chunk = chars[pos_i...j].join
        if chunk.empty?
          chunks[-1] = chunks[-1] + "-" unless chunks.empty?
        else
          chunks << chunk
        end
        k2 = chunks.size - 1
        while k2 >= 1
          prev = chunks[k2 - 1]
          curr = chunks[k2]
          if !prev.empty? && !curr.empty? && prev[-1].ord > curr[0].ord
            chunks[k2 - 1] = prev[0...-1] + curr[1..]
            chunks.delete_at(k2)
          end
          k2 -= 1
        end
        chunks.map { |part| part.gsub("\\", "\\\\").gsub("-", "\\-") }.join("-")
      end

      private def class_matches?(char : Char, spec : ClassSpec) : Bool
        matched = false
        body = spec.body
        i = 0
        while i < body.size
          left = read_class_char(body, i)
          break unless left
          c, i = left
          if i < body.size && body[i] == '-'
            right = read_class_char(body, i + 1)
            if right
              hi, next_i = right
              matched ||= c <= char && char <= hi
              i = next_i
              next
            end
          end
          matched ||= c == char
        end
        spec.negated ? !matched : matched
      end

      private def read_class_char(body : String, i : Int32) : {Char, Int32}?
        return nil if i >= body.size
        if body[i] == '\\' && i + 1 < body.size
          {body[i + 1], i + 2}
        else
          {body[i], i + 1}
        end
      end
    end
  end
end
