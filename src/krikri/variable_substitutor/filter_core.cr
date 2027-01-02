require "json"
require "../yaml_user_data"
require "krikri-jinja/krikri_jinja"
require "../filter_signatures"
require "../python_repr"
require "../attribute_miss_wording"
require "../bigint_json"
require "../param_sentinels"
require "../py_dump"
require "../py_json"
require "../python_re_error"
require "../py_set"
require "uri"
require "../plugin_helpers/crypt_hash"
require "../plugin_helpers/python_codecs"
require "../plugin_helpers/python_pattern"
require "../surrogate_escape"
require "system/user"
require "openssl/digest"
require "uuid"
require "yaml"
require "base64"

module Krikri
  module VariableSubstitutor
    # Shared pure implementations for the string/path/filter family that
    # used to exist as TWO independently-maintained copies - one on
    # KrikriJinja::AnyValue (krikri_jinja_filters.cr, the registrations on
    # the krikri-jinja engine that both `.j2` templates and `{{ }}`
    # renders use) and one on JSON::Any (variable_substitutor/filter_engine.cr,
    # the hand-rolled `{{ }}` evaluator). Same drift class this project has
    # hit repeatedly (rerender_if_templated, shell_single_quote,
    # normalize_path/common_path were already byte-identical twins here).
    #
    # Functions are pure and take plain Crystal types; each evaluator's
    # filter registration converts its own value/argument representation
    # to these and wraps the result. NOT a full merge of the two
    # evaluators (see AGENTS.md's two-evaluators note) - only the
    # filter-logic cores that were already algorithmically identical.
    module FilterCore
      # The process-wide compiled-regex cache lives HERE now (FilterCore
      # is the bottom of the dependency graph - both evaluators require
      # it, so it must not itself depend on FilterEngine);
      # FilterEngine.cached_regex delegates to this.
      # Bounded: patterns can arrive from task data (`regex_replace` on
      # loop-varying text), so the cache can grow without bound over a
      # long run. A compiled Regex is a pure function of the pattern,
      # so a reset is always safe - it only costs recompilation.
      @@compiled_regex_cache = Hash(Tuple(String, Regex::Options), Regex).new
      private REGEX_CACHE_MAX_ENTRIES = 1_000

      # Python's re accepts \uXXXX / \UXXXXXXXX escapes in a str pattern
      # (ansible-core 2.21.6 renders `"\u00e9"` as the literal escape text,
      # which Python re then interprets), while PCRE2 rejects \u. The
      # translation to PCRE2's \x{...} spelling is shared with the engine's
      # lexer/filter helpers (KrikriJinja.python_regex_pattern).
      private def self.pcre_pattern(pattern : String) : String
        KrikriJinja.python_regex_pattern(pattern)
      end

      # A pattern PCRE2 refused to COMPILE. The message stays the Python
      # re.error wording for the pattern this method was handed (issue
      # #2773: a filter failure surfaces that text verbatim, and every
      # existing rescue reads ex.message), but the raise is TYPED: a bare
      # `raise String` leaked a generic Exception the test registrations
      # could not tell apart from any other failure (issue #3854).
      # *source* and *pcre_message* ride along so a caller that wrapped
      # the pattern before handing it over - the engine-registered regex
      # tests compile `\A(?:<pattern>)` for match/fullmatch - can
      # recompute the wording against the pattern the user wrote: Python's
      # offsets are relative to THAT, not to krikri's wrap.
      class RegexCompileError < Exception
        getter source : String
        getter pcre_message : String

        def initialize(@source : String, @pcre_message : String)
          super(Krikri::PythonReError.message(@source, @pcre_message) || @pcre_message)
        end
      end

      def self.cached_regex(pattern : String, options : Regex::Options = Regex::Options::None) : Regex
        key = {pattern, options}
        cached = @@compiled_regex_cache[key]?
        return cached if cached

        regex = begin
          Regex.new(pcre_pattern(pattern), options)
        rescue ex : Regex::Error | ArgumentError
          # Crystal's PCRE wording is what a user sees in a filter failure;
          # real reports Python re.error's own text (issue #2773).
          raw = ex.message || "invalid regular expression"
          raise RegexCompileError.new(pattern, raw)
        end
        @@compiled_regex_cache.clear if @@compiled_regex_cache.size >= REGEX_CACHE_MAX_ENTRIES
        @@compiled_regex_cache[key] = regex
      end

      # regex_replace(pattern, replacement='') - Python re.sub semantics:
      # every match replaced, with *replacement* expanded as Python's own
      # replacement TEMPLATE (see parse_replacement_template): `\1`-style
      # backreferences AND `\g<name>` named ones, both substituted from the
      # matched capture groups (a non-participating group renders as
      # empty). The replacement template is parsed and validated BEFORE
      # substitution, raising Python's own re.error/IndexError wording for
      # unknown escapes, unknown group names, out-of-range group references,
      # a trailing backslash and missing groups.
      # *options* carries the ignorecase/multiline kwargs Ansible's
      # regex_replace accepts (flags |= re.I / re.M). Python re.M only
      # moves ^/$ to line boundaries - NOT dot-matches-newline - so
      # callers must map it to Regex::Options::MULTILINE_ONLY, never
      # MULTILINE (which implies DOTALL, Ruby semantics).
      # *count* caps the substitutions (0 = all, a negative value replaces
      # nothing, both Python re.subn's rules) and *mandatory_count* fails
      # when the number actually replaced differs from it. Ansible prints
      # the count ARGUMENT in that failure, not the substitution total
      # (ansible-core 2.21.6 core.py passes `count` to the message), so the
      # wording below does the same: `'a' should match 2 times, but matches
      # 0 times in 'a'` (issue #2732).
      def self.regex_replace(s : String, pattern : String, replacement : String, options : Regex::Options = Regex::Options::None,
                             count : Int64 = 0, mandatory_count : Int64 = 0) : String
        regex = cached_regex(pattern, options)
        parts = parse_replacement_template(replacement, regex)
        remaining = count
        subs = 0
        output = s.gsub(regex) do |matched, mat|
          if count == 0 || remaining > 0
            remaining -= 1 unless count == 0
            subs += 1
            render_replacement(parts, mat)
          else
            matched
          end
        end
        if mandatory_count != 0 && mandatory_count != subs
          raise "'#{pattern}' should match #{mandatory_count} times, but matches #{count} times in '#{s}'"
        end
        output
      end

      private struct ReplacementPart
        getter kind : Symbol
        getter text : String
        getter number : Int32

        def initialize(@kind : Symbol, @text : String = "", @number : Int32 = 0)
        end
      end

      # CPython's re._parser.Tokenizer + parse_template, shared by
      # regex_replace: control escapes are interpreted, and every group
      # reference is validated against the compiled pattern's captures
      # before any substitution runs.
      private def self.parse_replacement_template(source : String, regex : Regex) : Array(ReplacementPart) # ameba:disable Metrics/CyclomaticComplexity
        chars = source.chars
        size = chars.size
        groups = regex.capture_count
        named_groups = {} of String => Int32
        regex.name_table.each { |ordinal, name| named_groups[name] = ordinal }
        parts = [] of ReplacementPart
        literal = [] of Char
        i = 0
        while i < size
          char = chars[i]
          if char != '\\'
            literal << char
            i += 1
            next
          end
          if i + 1 >= size
            raise "bad escape (end of pattern) at position #{i}"
          end
          escape = chars[i + 1]
          case escape
          when 'g'
            if i + 2 >= size || chars[i + 2] != '<'
              raise "missing < at position #{i + 2}"
            end
            close = i + 3
            while close < size && chars[close] != '>'
              close += 1
            end
            if close >= size
              name_text = chars[(i + 3)...size].join
              if name_text.empty?
                raise "missing group name at position #{size}"
              else
                raise "missing >, unterminated name at position #{i + 3}"
              end
            end
            name = chars[(i + 3)...close].join
            if name.empty?
              raise "missing group name at position #{close}"
            end
            if name.each_char.all?(&.ascii_number?)
              significant = name.lstrip('0')
              value = if significant.empty?
                        0_i64
                      elsif significant.size > 10
                        2_147_483_647_i64
                      else
                        significant.to_i64
                      end
              if value >= 2_147_483_647_i64 || value > groups
                reference = value >= 2_147_483_647_i64 ? significant : value.to_s
                raise "invalid group reference #{reference} at position #{i + 3}"
              end
              unless literal.empty?
                parts << ReplacementPart.new(:literal, literal.join)
                literal.clear
              end
              parts << ReplacementPart.new(:group, "", value.to_i32)
            else
              unless Krikri::PythonPattern.identifier_name?(name)
                raise "bad character in group name '#{name}' at position #{i + 3}"
              end
              ordinal = named_groups[name]?
              raise "unknown group name '#{name}'" unless ordinal
              unless literal.empty?
                parts << ReplacementPart.new(:literal, literal.join)
                literal.clear
              end
              parts << ReplacementPart.new(:group, "", ordinal)
            end
            i = close + 1
          when '0'
            digits = "0"
            j = i + 2
            if j < size && oct_digit?(chars[j])
              digits += chars[j].to_s
              j += 1
              if j < size && oct_digit?(chars[j])
                digits += chars[j].to_s
                j += 1
              end
            end
            literal << (digits.to_i(8) & 0xff).chr
            i = j
          else
            if escape.ascii_number?
              digits = escape.to_s
              j = i + 2
              is_octal = false
              if j < size && chars[j].ascii_number?
                digits += chars[j].to_s
                j += 1
                if oct_digit?(escape) && oct_digit?(digits[1]) && j < size && oct_digit?(chars[j])
                  digits += chars[j].to_s
                  j += 1
                  is_octal = true
                  value = digits.to_i(8)
                  if value > 0o377
                    raise "octal escape value \\#{digits} outside of range 0-0o377 at position #{i}"
                  end
                  literal << value.chr
                end
              end
              unless is_octal
                group = digits.to_i
                if group > groups
                  raise "invalid group reference #{group} at position #{i + 1}"
                end
                unless literal.empty?
                  parts << ReplacementPart.new(:literal, literal.join)
                  literal.clear
                end
                parts << ReplacementPart.new(:group, "", group)
              end
              i = j
            elsif escaped = replacement_escape(escape)
              literal << escaped
              i += 2
            elsif escape.ascii_letter?
              raise "bad escape \\#{escape} at position #{i}"
            else
              literal << '\\' << escape
              i += 2
            end
          end
        end
        unless literal.empty?
          parts << ReplacementPart.new(:literal, literal.join)
        end
        parts
      end

      private def self.oct_digit?(char : Char) : Bool
        char >= '0' && char <= '7'
      end

      private def self.replacement_escape(char : Char) : Char?
        case char
        when 'a'  then '\a'
        when 'b'  then '\b'
        when 'f'  then '\f'
        when 'n'  then '\n'
        when 'r'  then '\r'
        when 't'  then '\t'
        when 'v'  then '\v'
        when '\\' then '\\'
        else           return nil
        end
      end

      private def self.render_replacement(parts : Array(ReplacementPart), mat : Regex::MatchData) : String
        String.build do |io|
          parts.each do |part|
            if part.kind == :literal
              io << part.text
            else
              io << (mat[part.number]? || "")
            end
          end
        end
      end

      # regex_escape(re_type='python') - escapes regex special characters
      # so the value can be embedded literally into a larger pattern.
      # Python 3.13's re.escape escapes exactly this set (unlike Crystal's
      # Regex.escape, which also backslashes other punctuation).
      PYTHON_RE_ESCAPE_CHARS   = "()[]{}?*+-|^$\\.&~# \t\n\r\v\f"
      POSIX_BASIC_ESCAPE_CHARS = "[]*^$\\."

      def self.regex_escape(s : String, re_type : String = "python") : String
        case re_type
        when "python"
          String.build(s.bytesize) do |io|
            s.each_char do |char|
              io << '\\' if PYTHON_RE_ESCAPE_CHARS.includes?(char)
              io << char
            end
          end
        when "posix_basic"
          String.build(s.bytesize) do |io|
            s.each_char do |char|
              io << '\\' if POSIX_BASIC_ESCAPE_CHARS.includes?(char)
              io << char
            end
          end
        when "posix_extended"
          raise "Regex type (#{re_type}) not yet implemented"
        else
          raise "Invalid regex type (#{re_type})"
        end
      end

      # jinja2's escape()/markupsafe: & < > ' " (in that order, so the
      # escape of `&` is never re-escaped) become HTML entities.
      def self.html_escape(s : String) : String
        s.gsub('&', "&amp;").gsub('<', "&lt;").gsub('>', "&gt;")
          .gsub('\'', "&#39;").gsub('"', "&#34;")
      end

      # regex_search(value, pattern, *group_refs) - Python re.search
      # semantics: the first match of *pattern* anywhere in *value*, or nil
      # (Python None / JSON null - Ansible's own no-match return) when
      # nothing matches. EVERY group-ref argument yields one element of the
      # returned LIST - Ansible's own `regex_search(value, regex, *args)`
      # appends one capture per ref arg (ansible-core 2.21's own
      # filter/core.py), live-verified with 2.21.5: `regex_search(re,
      # '\\2', '\\3')` is `["7", "84"]`, not just the first. Only the
      # first ref arg used to be read, so the datadog.dd agent's
      # parse-version.yml (six `\\g<...>` refs on one call) got a
      # one-element list and computed an empty package version from it.
      # The group_ref grammar is Ansible's own: `\1`-style capture-group
      # INDICES (only the first `\d+` run counts, so `'\1\2'` resolves
      # group 1 - live-verified against ansible-core 2.19.11) and
      # `\g<name>`-style named references; anything else raises ("Unknown
      # argument", as Ansible does), and a reference to a group the pattern
      # doesn't have raises too ("no such group"). A group that exists but
      # didn't participate yields nil in the returned list (Python's
      # match.group() -> None), NOT an empty string. No group refs means
      # "no group reference" -> the whole match; an explicitly empty ref is
      # an unknown argument and raises like any other invalid ref. *options*
      # carries the multiline/ignorecase kwargs Ansible's regex_search
      # accepts.
      def self.regex_search(s : String, pattern : String, group_refs : Array(String) = [] of String, options : Regex::Options = Regex::Options::None) : String | Array(String?) | Nil
        match = s.match(cached_regex(pattern, options))
        return nil unless match
        return match[0] if group_refs.empty?
        group_refs.map do |ref|
          if named = ref.match(/^\\g<(\S+)>/).try(&.[1])
            group_capture(match, named, ref)
          elsif index_match = ref.match(/^\\(\d+)/)
            group_capture(match, index_match[1].to_i, ref)
          else
            # ansible's own regex_search raises AnsibleFilterError('Unknown
            # argument') here, with no shape detail (issue #2773).
            raise "Unknown argument"
          end
        end
      end

      # One captured group's text for regex_search's group_ref path: nil
      # when the group exists but didn't participate (Python's
      # match.group() -> None; Crystal's strict access raises "was not
      # matched" for exactly that case, which is swallowed here), a raised
      # error when the pattern has no such group at all (Ansible's
      # match.group() raising IndexError surfaces as "no such group"). The
      # strict `match[...]` access inside the rescue is what distinguishes
      # the two cases - the `?`-form returns nil for both.
      private def self.group_capture(match : Regex::MatchData, index : Int32, _ref : String) : String?
        capture = match[index]?
        unless capture
          begin
            match[index]
          rescue e : IndexError
            # Python's match.group() raises IndexError("no such group"),
            # which ansible reports verbatim (issue #2773).
            raise "no such group" unless e.message.to_s.includes?("was not matched")
          end
        end
        capture
      end

      private def self.group_capture(match : Regex::MatchData, name : String, _ref : String) : String?
        capture = match[name]?
        unless capture
          begin
            match[name]
          rescue e : KeyError
            raise "no such group" unless e.message.to_s.includes?("was not matched")
          end
        end
        capture
      end

      # regex_findall(value, pattern) - Python re.findall semantics: every
      # non-overlapping match. No capture groups -> each match is the whole
      # matched substring; exactly ONE capture group -> each match is that
      # group's text as a bare scalar (Python returns the group, not a
      # one-tuple); two or more -> each match is the list of that match's
      # group strings (Python's tuple, rendered as a list like everywhere
      # else in this codebase). A group that didn't participate renders as
      # "" inside its match, Python's own findall behavior. *options*
      # carries the multiline/ignorecase kwargs.
      def self.regex_findall(s : String, pattern : String, options : Regex::Options = Regex::Options::None) : Array(String | Array(String))
        s.scan(cached_regex(pattern, options)).map do |mat|
          # MatchData#size counts group 0 (the whole match) too, so a
          # pattern with exactly ONE real capture group already has
          # size == 2 - a `mat.size > 1` check here wrongly took the
          # "multiple groups" branch (the double-bug this shared core
          # exists to keep fixed once).
          case mat.size
          when 1 then mat[0]
          when 2 then mat[1]? || ""
          else        (1...mat.size).map { |i| mat[i]? || "" }
          end
        end
      end

      # urldecode() - ansible's urldecode is urllib.parse.unquote_plus, which
      # decodes a `+` as a space (a literal plus is `%2B`).
      def self.urldecode(s : String) : String
        URI.decode(s, plus_to_space: true)
      end

      # normpath() - mirrors Python's os.path.normpath: collapses
      # `.`/`..`/redundant `/` without making the path absolute
      # (relative stays relative). POSIX keeps exactly two leading
      # slashes ("//a/b" stays "//a/b", "//" stays "//"); three or more
      # collapse to one.
      def self.normpath(path : String) : String
        return "." if path.empty?
        absolute = path.starts_with?('/')
        double_slash = path.starts_with?("//") && (path.size == 2 || path[2] != '/')
        prefix = if double_slash
                   "//"
                 elsif absolute
                   "/"
                 else
                   ""
                 end
        parts = path.split('/').reject { |pth| pth.empty? || pth == "." }

        result = [] of String
        parts.each do |part|
          merge_norm_part(result, part, absolute)
        end

        joined = result.join("/")
        joined.empty? ? (absolute ? prefix : ".") : "#{prefix}#{joined}"
      end

      # realpath() - ansible's realpath is os.path.realpath, which is
      # NON-strict: it follows symlinks even when their target does not exist
      # (a dangling link still resolves to its target), and any missing tail
      # is appended lexically. Crystal's File.realpath refuses a missing
      # component, so the whole path is walked component by component.
      def self.realpath(path : String) : String
        return Dir.current if path.empty?
        parts = if path.starts_with?('/')
                  path.split('/').reject(&.empty?)
                else
                  (Dir.current.split('/') + path.split('/')).reject(&.empty?)
                end
        resolved = [] of String
        queue = parts
        links_followed = 0

        until queue.empty?
          part = queue.shift
          case part
          when "."
            next
          when ".."
            resolved.pop unless resolved.empty?
            next
          end

          candidate = "/#{(resolved + [part]).join("/")}"
          if links_followed < 40 && (target = symlink_target(candidate))
            links_followed += 1
            resolved.clear if target.starts_with?('/')
            target.split('/').reverse_each do |target_part|
              queue.unshift(target_part) unless target_part.empty?
            end
            next
          end
          resolved << part
        end

        resolved.empty? ? "/" : "/#{resolved.join("/")}"
      end

      # The link target when *path* is itself a symlink (checked with lstat, so
      # a dangling link is still seen), else nil.
      private def self.symlink_target(path : String) : String?
        return nil unless File.symlink?(path)
        File.readlink(path)
      rescue File::Error
        nil
      end

      # One os.path.normpath step for *part* against the accumulated
      # *result*: a `..` pops one accumulated segment, is KEPT as a
      # leading `..` on a relative path, or is dropped entirely at the
      # root of an absolute path; anything else appends.
      private def self.merge_norm_part(result : Array(String), part : String, absolute : Bool) : Nil
        if part == ".."
          if !result.empty? && result.last != ".."
            result.pop
          elsif !absolute
            result << part
          end
        else
          result << part
        end
      end

      # Python posixpath.basename: everything after the final '/', so a
      # trailing slash yields "" ('a/b/' -> "", '/' -> "", '//' -> "").
      def self.basename(s : String) : String
        index = s.rindex('/')
        index ? s[(index + 1)..] : s
      end

      # Mirrors Python's os.path.dirname, not Crystal's File.dirname: role
      # code uses `(x | default('')) | dirname or omit` guards (issue
      # #664), where Python's "" for a bare or empty path is falsy and
      # drops the key, while Crystal's "." was truthy and kept a real path.
      # A head made only of separators is kept verbatim ("//a" -> "//").
      def self.dirname(s : String) : String
        i = s.rindex('/') || return ""
        head = s[0..i]
        stripped = head.rstrip('/')
        stripped.empty? ? head : stripped
      end

      # ntpath.splitdrive - ansible's win_splitdrive/win_basename/
      # win_dirname run Python's ntpath on the CONTROL node, so their
      # answer must not depend on the OS krikri itself runs on (issue
      # #2769).
      def self.win_splitdrive(path : String) : {String, String}
        drive, root, tail = win_splitroot(path)
        {drive, root + tail}
      end

      def self.win_basename(path : String) : String
        win_split(path)[1]
      end

      def self.win_dirname(path : String) : String
        win_split(path)[0]
      end

      # ntpath.splitroot: a drive letter, a UNC drive (\server\share or
      # \?\UNC\server\share) or a bare rooted path, plus the root
      # separator and the tail. Python 3.13's ntpath applies the UNC rule
      # on every OS, which is the grammar a Windows path is meant to be
      # parsed with here.
      private def self.win_splitroot(path : String) : {String, String, String}
        normp = path.tr("/", "\\")
        if normp.starts_with?('\\')
          if normp.size >= 2 && normp[1] == '\\'
            start = normp.size >= 8 && normp[0, 8].upcase == "\\\\?\\UNC\\" ? 8 : 2
            index = normp.index('\\', start)
            return {path, "", ""} unless index
            index2 = normp.index('\\', index + 1)
            return {path, "", ""} unless index2
            return {path[0, index2], path[index2, 1], path[(index2 + 1)..]}
          end
          return {"", path[0, 1], path[1..]}
        end
        if normp.size >= 2 && normp[1] == ':'
          if normp.size >= 3 && normp[2] == '\\'
            return {path[0, 2], path[2, 1], path[3..]}
          end
          return {path[0, 2], "", path[2..]}
        end
        {"", "", path}
      end

      # ntpath.split: the head keeps everything up to and including the
      # last separator of the tail, with trailing separators stripped
      # unless the head is nothing but separators; the tail is what
      # follows and never contains one.
      private def self.win_split(path : String) : {String, String}
        drive, root, tail = win_splitroot(path)
        i = tail.size
        while i > 0 && tail[i - 1] != '\\' && tail[i - 1] != '/'
          i -= 1
        end
        head = tail[0, i]
        {drive + root + head.rstrip("\\/"), tail[i..]}
      end

      # splitext() - mirrors Python's genericpath._splitext: {root, ext}
      # with ext including the leading '.' (empty string if no extension).
      # Leading dots of the final component are not an extension
      # ('..a' -> ["..a", ""]); a trailing dot is ('foo.' -> ["foo", "."]).
      def self.splitext(s : String) : {String, String}
        sep_index = s.rindex('/') || -1
        dot_index = s.rindex('.')
        if dot_index && dot_index > sep_index
          filename_index = sep_index + 1
          while filename_index < dot_index
            unless s[filename_index] == '.'
              return {s[0...dot_index], s[dot_index..]}
            end
            filename_index += 1
          end
        end
        {s, ""}
      end

      # Python's str.split(sep, maxsplit). A nil separator is the no-arg
      # split: runs of UNICODE whitespace (Char#whitespace?, like Python's
      # str.isspace) delimit fields and leading/trailing whitespace never
      # produces an empty field, and a non-negative maxsplit keeps the
      # remainder - trailing whitespace and all - as the final field. An
      # explicit separator is literal, so empty fields survive; an empty
      # separator raises Python's ValueError text.
      def self.split_string(text : String, separator : String?, maxsplit : Int64 = -1_i64) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
        unless separator
          chars = text.chars
          size = chars.size
          offset = 0
          while offset < size && chars[offset].whitespace?
            offset += 1
          end
          parts = [] of String
          while offset < size
            if maxsplit >= 0 && parts.size.to_i64 >= maxsplit
              parts << chars[offset..].join
              break
            end
            start = offset
            while offset < size && !chars[offset].whitespace?
              offset += 1
            end
            parts << chars[start...offset].join
            while offset < size && chars[offset].whitespace?
              offset += 1
            end
          end
          return parts
        end

        raise ArgumentError.new("empty separator") if separator.empty?
        return text.split(separator, remove_empty: false) if maxsplit < 0

        parts = [] of String
        offset = 0
        splits = 0_i64
        while splits < maxsplit
          index = text.index(separator, offset)
          break unless index
          parts << text[offset...index]
          offset = index + separator.size
          splits += 1
        end
        parts << text[offset..]
        parts
      end

      # urlsplit(value, query='', alias='urlsplit') - Python's
      # urllib.parse.urlsplit through ansible's helpers.object_to_dict:
      # the netloc is the RAW text (userinfo included), the attributes are
      # returned untouched (hostname lowercased with IPv6 brackets
      # stripped, port an int or null, username/password null when absent,
      # path/query/fragment empty strings), and the dict is built in the
      # order dir() returns SplitResult's attributes.
      def self.urlsplit(text : String, component : String? = nil, alias_name : String = "urlsplit") : JSON::Any
        text = preprocess_urlsplit_text(text)
        scheme, rest = split_url_scheme(text)
        netloc, rest = split_url_netloc(rest)
        validate_urlsplit_brackets(netloc)
        path, query, fragment = split_url_query_fragment(rest)
        hostname, port, username, password = parse_urlsplit_netloc(netloc)

        values = {
          "fragment" => JSON::Any.new(fragment),
          "hostname" => hostname ? JSON::Any.new(hostname) : JSON::Any.new(nil),
          "netloc"   => JSON::Any.new(netloc),
          "password" => password ? JSON::Any.new(password) : JSON::Any.new(nil),
          "path"     => JSON::Any.new(path),
          "port"     => port ? JSON::Any.new(port) : JSON::Any.new(nil),
          "query"    => JSON::Any.new(query),
          "scheme"   => JSON::Any.new(scheme),
          "username" => username ? JSON::Any.new(username) : JSON::Any.new(nil),
        }
        return JSON::Any.new(values) if component.nil? || component.empty?

        values[component]? ||
          raise ArgumentError.new("#{alias_name}: unknown URL component: #{component}")
      end

      # CPython's urllib.parse.urlsplit lstrips leading C0 controls and spaces
      # and removes every tab, CR and LF before parsing, so real ansible
      # parses ` http://x/y` and `ht\ttp://x` as scheme "http".
      private def self.preprocess_urlsplit_text(text : String) : String
        first = 0
        text.each_char do |char|
          break if char.ord > 0x20
          first += 1
        end
        stripped = first < text.size ? text[first..] : ""
        stripped.gsub(/[\t\r\n]/, "")
      end

      # urlsplit's "//" netloc: everything after the scheme up to the first
      # '/', '?' or '#'.
      private def self.split_url_netloc(rest : String) : {String, String}
        return {"", rest} unless rest.starts_with?("//")

        after = rest[2..]
        cut = after.size
        after.each_char_with_index do |char, index|
          if char == '/' || char == '?' || char == '#'
            cut = index
            break
          end
        end
        {after[0...cut], after[cut..]}
      end

      # The path/?query/#fragment split, hashed off from the right in that
      # order like urlsplit does.
      private def self.split_url_query_fragment(rest : String) : {String, String, String}
        fragment = ""
        if hash = rest.index('#')
          fragment = rest[(hash + 1)..]
          rest = rest[0...hash]
        end
        query = ""
        if question = rest.index('?')
          query = rest[(question + 1)..]
          rest = rest[0...question]
        end
        {rest, query, fragment}
      end

      # CPython's urllib.parse bracket validation: a '[' or ']' must be
      # paired, no data is allowed before '[' or after ']' other than the
      # ':port' suffix, and the bracketed host itself must be an IPv6 or
      # IPvFuture literal (IPv4 in brackets is rejected). Shared with the
      # `is uri`/`is url`/`is urn` tests, which answer false where this
      # raises.
      def self.validate_urlsplit_brackets(netloc : String) : Nil
        has_open = netloc.includes?('[')
        has_close = netloc.includes?(']')
        if (has_open && !has_close) || (has_close && !has_open)
          raise ArgumentError.new("Invalid IPv6 URL")
        end
        return unless has_open && has_close
        hostname_and_port = netloc.rpartition('@')[2]
        before_bracket, open_sep, bracketed = hostname_and_port.partition('[')
        if open_sep.empty?
          hostname = hostname_and_port.partition(':')[0]
        else
          raise ArgumentError.new("Invalid IPv6 URL") unless before_bracket.empty?
          hostname, _, port = bracketed.partition(']')
          unless port.empty? || port.starts_with?(':')
            raise ArgumentError.new("Invalid IPv6 URL")
          end
        end
        validate_urlsplit_bracketed_host(hostname)
      end

      # CPython's urllib.parse._check_bracketed_host.
      private def self.validate_urlsplit_bracketed_host(hostname : String) : Nil
        if hostname.starts_with?('v')
          unless hostname.matches?(/\Av[a-fA-F0-9]+\..+\z/)
            raise ArgumentError.new("IPvFuture address is invalid")
          end
          return
        end
        if url_host_ipv4?(hostname)
          raise ArgumentError.new("An IPv4 address cannot be in brackets")
        end
        unless url_host_ipv6?(hostname)
          raise ArgumentError.new("#{PythonRepr.string(hostname)} does not appear to be an IPv4 or IPv6 address")
        end
      end

      private def self.url_host_ipv4?(host : String) : Bool
        octets = host.split('.')
        return false unless octets.size == 4
        octets.all? { |octet| url_host_ipv4_octet?(octet) }
      end

      private def self.url_host_ipv4_octet?(octet : String) : Bool
        return false unless octet.matches?(/\A[0-9]{1,3}\z/)
        return false if octet.size > 1 && octet[0] == '0'
        octet.to_i <= 255
      end

      private def self.url_host_ipv6?(host : String) : Bool
        address = ipv6_address_part(host)
        return false unless address
        return false if address.empty? || address.size > 45
        parts = split_colon_preserving_empty(address)
        return false if parts.size < 3
        return false unless expand_ipv4_suffix(parts)
        return false if parts.size > 9
        duplicate, skip_index = find_ipv6_skip_index(parts)
        return false if duplicate
        skip_index ? url_host_ipv6_compressed?(parts, skip_index) : url_host_ipv6_full?(parts)
      end

      private def self.ipv6_address_part(host : String) : String?
        return nil if host.includes?('/')
        if pct = host.index('%')
          scope = host[(pct + 1)..]
          return nil if scope.empty? || scope.includes?('%')
          host[0...pct]
        else
          host
        end
      end

      private def self.expand_ipv4_suffix(parts : Array(String)) : Bool
        return true unless parts.last.includes?('.')
        return false unless url_host_ipv4?(parts.last)
        parts.pop
        parts << "0"
        parts << "0"
        true
      end

      private def self.url_host_ipv6_full?(parts : Array(String)) : Bool
        parts.size == 8 && !parts.first.empty? && !parts.last.empty? &&
          parts.all? { |part| url_host_hextet?(part) }
      end

      private def self.url_host_hextet?(text : String) : Bool
        text.matches?(/\A[0-9a-fA-F]{1,4}\z/)
      end

      private def self.split_colon_preserving_empty(text : String) : Array(String)
        parts = [] of String
        start = 0
        text.each_char_with_index do |char, index|
          if char == ':'
            parts << text[start...index]
            start = index + 1
          end
        end
        parts << text[start..]
        parts
      end

      private def self.find_ipv6_skip_index(parts : Array(String)) : {Bool, Int32?}
        found : Int32? = nil
        (1...(parts.size - 1)).each do |index|
          next unless parts[index].empty?
          return {true, nil} if found
          found = index
        end
        {false, found}
      end

      private def self.url_host_ipv6_compressed?(parts : Array(String), skip : Int32) : Bool
        hi = skip
        lo = parts.size - skip - 1
        if parts[0].empty?
          hi -= 1
          return false if hi > 0
        end
        if parts[-1].empty?
          lo -= 1
          return false if lo > 0
        end
        return false if 8 - (hi + lo) < 1
        tail_ok = lo == 0 || parts[(parts.size - lo)..].all? { |part| url_host_hextet?(part) }
        parts[0, hi].all? { |part| url_host_hextet?(part) } && tail_ok
      end

      # The SplitResult._hostinfo/#username/#password reads over one
      # netloc: userinfo is everything before the LAST '@', the host and port
      # split on the FIRST ':' (or after ']' for a bracketed IPv6 host), and
      # an empty host is None. An IPv6 zone identifier after '%' keeps its
      # case, as CPython's SplitResult.hostname does.
      private def self.parse_urlsplit_netloc(netloc : String) : {String?, Int64?, String?, String?}
        return {nil, nil, nil, nil} if netloc.empty?

        hostport = netloc
        username : String? = nil
        password : String? = nil
        if at = netloc.rindex('@')
          userinfo = netloc[0...at]
          hostport = netloc[(at + 1)..]
          if colon = userinfo.index(':')
            username = userinfo[0...colon]
            password = userinfo[(colon + 1)..]
          else
            username = userinfo
          end
        end

        port : Int64? = nil
        host = if hostport.starts_with?('[')
                 close = hostport.index(']') ||
                         raise ArgumentError.new("Invalid IPv6 URL")
                 tail = hostport[(close + 1)..]
                 if colon = tail.index(':')
                   port = parse_urlsplit_port(tail[(colon + 1)..])
                 end
                 hostport[1...close]
               elsif colon = hostport.index(':')
                 port = parse_urlsplit_port(hostport[(colon + 1)..])
                 hostport[0...colon]
               else
                 hostport
               end
        hostname = if host.empty?
                     nil
                   elsif percent = host.index('%')
                     "#{host[0...percent].downcase}#{host[percent..]}"
                   else
                     host.downcase
                   end
        {hostname, port, username, password}
      end

      private def self.split_url_scheme(text : String) : {String, String}
        if colon = text.index(':')
          candidate = text[0...colon]
          if !candidate.empty? && candidate[0].ascii_letter? &&
             candidate.each_char.all? { |char| char.ascii_alphanumeric? || char == '+' || char == '-' || char == '.' }
            return {candidate.downcase, text[(colon + 1)..]}
          end
        end
        {"", text}
      end

      private def self.parse_urlsplit_port(text : String) : Int64?
        return nil if text.empty?
        # CPython validates isascii()/isdigit() before int(), so a sign or
        # whitespace is a cast failure while only digit strings reach the
        # range check (arbitrary precision, so huge digits are out of range).
        unless text.each_char.all? { |char| char.ascii_number? }
          raise ArgumentError.new("Port could not be cast to integer value as #{PythonRepr.string(text)}")
        end
        significant = text.lstrip('0')
        return 0_i64 if significant.empty?
        if significant.size > 5 || (significant.size == 5 && significant > "65535")
          raise ArgumentError.new("Port out of range 0-65535")
        end
        significant.to_i64
      end

      # commonpath() - mirrors Python's os.path.commonpath: the longest
      # shared leading sequence of path SEGMENTS (not a naive character
      # prefix) across every path in *paths*. Empty input and mixed
      # absolute/relative paths raise Python's ValueError texts.
      def self.commonpath(paths : Array(String)) : String
        raise "commonpath() arg is an empty sequence" if paths.empty?
        absolute = paths.map { |pth| pth.starts_with?('/') }
        if absolute.includes?(true) && absolute.includes?(false)
          raise "Can't mix absolute and relative paths"
        end
        # posixpath.commonpath drops "." segments along with empty ones
        # before comparing, so '/a/./b' and '/a/b' share '/a/b'.
        segments = paths.map { |pth| pth.split('/').reject { |seg| seg.empty? || seg == "." } }
        first = segments.first
        common = first.each_with_index.take_while { |seg, i| segments.all? { |str| str[i]? == seg } }.map(&.[0])
        prefix = paths.first.starts_with?('/') ? "/" : ""
        "#{prefix}#{common.join("/")}"
      end

      # Ansible's commonpath filter validates its operand before calling
      # os.path.commonpath, with Python's own type wording rather than a
      # Crystal cast error (ansible-core core.py's is_sequence check).
      def self.commonpath(value : JSON::Any) : String
        unless value.raw.is_a?(Array)
          raise "|commonpath expects sequence, got <class '#{Krikri.python_type_name(value)}'> instead."
        end
        paths = value.as_a.map do |item|
          if (text = item.as_s?) && !Krikri.bigint_digits(text)
            text
          else
            raise "expected str, bytes or os.PathLike object, not #{Krikri.python_type_name(item)}"
          end
        end
        commonpath(paths)
      end

      # Python signature check shared by the set-operation filters
      # (union/intersect/difference/symmetric_difference): their ansible
      # functions are @pass_environment def f(environment, a, b), so the
      # error names 3 positional parameters total while the piped value is
      # `a` and the caller's explicit arguments start at `b`.
      def self.set_second_arg(filter_name : String, args : Array(JSON::Any),
                              kwargs : Hash(String, JSON::Any)) : JSON::Any
        sig = Krikri::FilterSignatures.operation_signature(filter_name)
        Krikri::FilterSignatures.check!(sig, args.size, kwargs.keys)
        if arg = args[0]?
          arg
        else
          kwargs["b"]? || raise "#{filter_name}() missing 1 required positional argument: 'b'"
        end
      end

      # path_join(list) - joins path components with os.path.join
      # semantics (an absolute component resets the accumulated path
      # rather than appending to it - Crystal's own File.join has no
      # such reset). Empty components are handled Python-style:
      # ['', 'a'] -> "a", [''] -> "", ['a', ''] -> "a/".
      def self.path_join(parts : Array(String)) : String
        raise "join() missing 1 required positional argument: 'a'" if parts.empty?
        parts.reduce("") do |acc, part|
          if part.starts_with?('/')
            part
          elsif acc.empty? || acc.ends_with?('/')
            acc + part
          else
            acc + "/" + part
          end
        end
      end

      def self.path_join(part : String) : String
        part
      end

      # expanduser() - mirrors Python's os.path.expanduser: `~` and
      # `~/x` expand to $HOME (falling back to the passwd home when HOME
      # is unset), `~user` resolves through getpwnam/System::User, and an
      # unknown user is left unchanged.
      def self.expanduser(s : String) : String # ameba:disable Metrics/CyclomaticComplexity
        if s.starts_with?('~') && s.size > 1 && s[1] != '/'
          slash = s.index('/')
          username = if slash
                       s[1...slash]
                     else
                       s[1..]
                     end
          if !username.empty?
            user = begin
              System::User.find_by?(name: username)
            rescue RuntimeError | IO::Error
              nil
            end
            if user
              rest = if slash
                       s[slash..]
                     else
                       ""
                     end
              return user.home_directory + rest
            end
          end
          return s
        end
        home : String = ENV["HOME"]? || begin
          System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory) || ""
        rescue RuntimeError | IO::Error
          ""
        end
        if s == "~"
          home
        elsif s.starts_with?("~/")
          home + s[1..]
        else
          s
        end
      end

      # expandvars() - `$VAR`/`${VAR}` references replaced from the
      # CONTROLLER's own environment (unset -> left as-is, matching
      # Python's own posixpath.expandvars behavior). Braced names allow
      # any characters up to '}'; unbraced names use Python's ASCII
      # [A-Za-z0-9_]+ run.
      def self.expandvars(s : String) : String # ameba:disable Metrics/CyclomaticComplexity
        chars = s.chars
        size = chars.size
        result = String::Builder.new
        i = 0
        while i < size
          if chars[i] != '$'
            result << chars[i]
            i += 1
            next
          end
          if i + 1 >= size
            result << '$'
            break
          end
          if chars[i + 1] == '{'
            close = i + 2
            while close < size && chars[close] != '}'
              close += 1
            end
            unless close < size
              # posixpath's regex `\$\{[^}]*\}?` consumes an unterminated
              # `${...` through end of string and returns it untouched, so a
              # `$NAME` inside it must not be expanded either.
              result << chars[i...size].join
              break
            end
            name = chars[(i + 2)...close].join
            if value = ENV[name]?
              result << value
            else
              result << chars[i..close].join
            end
            i = close + 1
          elsif env_name_char?(chars[i + 1])
            j = i + 1
            while j < size && env_name_char?(chars[j])
              j += 1
            end
            name = chars[(i + 1)...j].join
            if value = ENV[name]?
              result << value
            else
              result << '$' << name
            end
            i = j
          else
            result << '$'
            i += 1
          end
        end
        result.to_s
      end

      private def self.env_name_char?(char : Char) : Bool
        char.ascii_alphanumeric? || char == '_'
      end

      # Names hashlib.new accepts through its Python builtin fallback (or
      # OpenSSL's own underscore aliases that Crystal's EVP_get_digestbyname
      # does not resolve): CPython tries _hashlib.new first and then
      # __get_builtin_constructor for these names (issue #3689).
      private HASH_DIGEST_ALIASES = {
        "blake2b"    => "BLAKE2b512",
        "blake2s"    => "BLAKE2s256",
        "sha3_224"   => "SHA3-224",
        "sha3_256"   => "SHA3-256",
        "sha3_384"   => "SHA3-384",
        "sha3_512"   => "SHA3-512",
        "sha512_224" => "SHA512-224",
        "SHA512_224" => "SHA512-224",
        "sha512_256" => "SHA512-256",
        "SHA512_256" => "SHA512-256",
        "shake_128"  => "SHAKE128",
        "shake_256"  => "SHAKE256",
      }

      # hash(algorithm='sha1') - wraps Python's hashlib.new(). Defaults to
      # sha1. Ansible calls hashlib.new(algorithm) and hexdigest(), so the
      # accepted surface is OpenSSL's digest table plus hashlib's builtin
      # fallbacks, not a short hard-coded list (issue #3689). An unknown
      # algorithm raises hashlib's own ValueError text, which keeps the
      # spelling it was handed (`hash('NOPE')` reports 'NOPE') -
      # live-verified vs 2.21.6 (issue #2771).
      def self.hash(s : String, algorithm : String = "sha1") : String
        name = HASH_DIGEST_ALIASES[algorithm]? || algorithm
        d = begin
          OpenSSL::Digest.new(name)
        rescue OpenSSL::Error
          raise "unsupported hash type #{algorithm}"
        end
        # hashlib.new accepts XOF digests, but Ansible calls hexdigest()
        # with no length argument, which Python's shake objects reject
        # (live-verified vs 2.21.6).
        if shake_algorithm?(algorithm)
          raise "hexdigest() missing required argument 'length' (pos 1)"
        end
        d.update(s)
        d.final.hexstring
      end

      private def self.shake_algorithm?(algorithm : String) : Bool
        name = algorithm.downcase.delete("-_")
        name == "shake128" || name == "shake256"
      end

      # checksum() - always sha1 (Ansible's own hard-coded
      # hashlib.sha1), distinct from the general-purpose hash filter.
      def self.checksum(s : String) : String
        digest(s, "SHA1")
      end

      def self.md5(s : String) : String
        digest(s, "MD5")
      end

      def self.sha1(s : String) : String
        digest(s, "SHA1")
      end

      private def self.digest(s : String, openssl_name : String) : String
        d = OpenSSL::Digest.new(openssl_name)
        d.update(s)
        d.final.hexstring
      end

      # password_hash(hashtype='sha512', salt=None, salt_size=None,
      # rounds=None, ident=None) - a salted crypt(3) hash suitable for
      # /etc/shadow, NOT a plain digest. ansible-core 2.21 replaced the
      # passlib backend with libxcrypt, so this delegates to
      # PluginHelpers::CryptHash: same algorithm table (md5_crypt,
      # bcrypt, sha256_crypt, sha512_crypt, yescrypt), same salt rules,
      # and the controller's own crypt_gensalt()/crypt() doing the work -
      # a user-supplied salt is re-encoded by libxcrypt and the scheme's
      # rounds/cost marker is always written, exactly like real Ansible
      # (live-verified vs 2.21.6: 'sha512' with salt 'saltsalt' yields
      # $6$rounds=656000$n34PoBLM$...).
      #
      # The filter-level name mapping ('md5'/'blowfish'/'sha256'/'sha512')
      # and its passlib-era rejection message live in CryptHash too.
      def self.password_hash(s : String, hashtype : String, salt : String? = nil,
                             salt_size : JSON::Any? = nil, rounds : JSON::Any? = nil) : String
        PluginHelpers::CryptHash.filter_password_hash(s, hashtype, salt, salt_size, rounds)
      end

      ANSIBLE_UUID_NAMESPACE = "361E6D51-FAEC-444A-9079-341386DA8E2E"

      # to_uuid(namespace=ANSIBLE_NAMESPACE) - deterministic UUID5
      # (SHA1-based) using Ansible's own default namespace. Real hands the
      # raw namespace object to uuid.UUID(): None raises that function's
      # TypeError outside the filter's `except (AttributeError, ValueError)`
      # (so the detail stays on the plugin wrapper line), while an int,
      # bool, float or lazy container dies in hex.replace() and is wrapped
      # as "Invalid value '<str>' for 'namespace': '<type>' object has no
      # attribute 'replace'". A malformed string carries its ValueError
      # wording (ansible-core 2.21.6 plugins/filter/core.py to_uuid).
      def self.to_uuid(s : String, namespace : JSON::Any, tagged : Bool = false) : String
        if namespace.raw.nil?
          raise "one of the hex, bytes, bytes_le, fields, or int arguments must be given"
        end
        if (text = namespace.as_s?) && !Krikri.bigint_digits(text)
          begin
            return UUID.v5(s, parse_uuid(text)).to_s
          rescue ex : ArgumentError
            raise "Invalid value '#{text}' for 'namespace': #{ex.message}"
          end
        end
        type = uuid_namespace_type_name(namespace, tagged)
        detail = "Invalid value '#{PythonRepr.str(namespace)}' for 'namespace': " \
                 "'#{type}' object has no attribute 'replace'"
        raise detail
      end

      def self.to_uuid(s : String, namespace : String = ANSIBLE_UUID_NAMESPACE) : String
        to_uuid(s, JSON::Any.new(namespace))
      end

      # Python's type(value).__name__ for a namespace that reaches
      # uuid.UUID()'s hex.replace: ansible wraps variable-sourced scalars
      # in _AnsibleTagged*/_AnsibleLazyTemplate* classes, while a literal
      # int/bool/float keeps its plain name (live-verified vs 2.21.6).
      private def self.uuid_namespace_type_name(namespace : JSON::Any, tagged : Bool) : String
        case raw = namespace.raw
        when Nil     then "NoneType"
        when Bool    then "bool"
        when Int64   then tagged ? "_AnsibleTaggedInt" : "int"
        when Float64 then tagged ? "_AnsibleTaggedFloat" : "float"
        when String
          if Krikri.bigint_digits(raw)
            tagged ? "_AnsibleTaggedInt" : "int"
          else
            tagged ? "_AnsibleTaggedStr" : "str"
          end
        when Array then "_AnsibleLazyTemplateList"
        else            "_AnsibleLazyTemplateDict"
        end
      end

      # Python's uuid.UUID() normalizes its input before parsing: it drops any
      # "urn:"/"uuid:" substrings, surrounding braces and every hyphen, then
      # requires exactly 32 hex digits. Crystal's UUID.new accepts only rigid
      # hyphenated, bare-hex or lowercase-URN spellings, so normalize first.
      private def self.parse_uuid(value : String) : UUID
        hex = value.gsub("urn:", "").gsub("uuid:", "")
        hex = hex.strip("{}").delete('-')
        raise ArgumentError.new("badly formed hexadecimal UUID string") unless hex.size == 32
        begin
          UUID.new(hex)
        rescue ArgumentError
          raise ArgumentError.new("invalid literal for int() with base 16: '#{hex}'")
        end
      end

      # b64encode/b64decode - Ansible's base64 filters, with urlsafe
      # alphabet selection and a Python-codec `encoding` parameter.
      #
      # Ansible's b64decode is `base64.b64decode(validate=False)`: every
      # byte outside the chosen alphabet (whitespace, punctuation, and for
      # standard encoding the url-safe '-'/'_' too) is discarded, and '='
      # does not end the quad it appears in - binascii only consults the
      # trailing run to know whether a short final quad is complete.
      # Crystal's decoder rejects the foreign bytes and decodes a short
      # final quad without padding, so it cannot be used directly. The two
      # failure wordings are binascii's own, raised as-is so the caller's
      # plugin wrapper reads like real's. Decoded bytes are decoded through
      # the requested Python codec (utf-8 by default) with surrogateescape
      # semantics: undecodable bytes become SurrogateEscape's private-use
      # twins, valid UTF-8, which the display layer turns into "?" with
      # Ansible's non-UTF-8 warning instead of crashing on invalid bytes.
      def self.b64encode(s : String, urlsafe : Bool = false, encoding : String = "utf-8") : String
        encoded = Base64.strict_encode(encode_text(s, encoding))
        urlsafe ? encoded.tr("+/", "-_") : encoded
      end

      def self.b64decode(s : String, urlsafe : Bool = false, encoding : String = "utf-8") : String
        values = [] of Int32
        trailing_pads = 0
        s.each_byte do |byte|
          if value = b64decode_value(byte, urlsafe)
            values << value
            trailing_pads = 0
          elsif byte == '='.ord
            trailing_pads += 1
          end
          # Everything else is ignored, exactly like binascii.a2b_base64.
        end

        count = values.size
        case count % 4
        when 1
          raise "Invalid base64-encoded string: number of data characters (#{count}) " \
                "cannot be 1 more than a multiple of 4"
        when 2
          raise "Incorrect padding" if trailing_pads < 2
        when 3
          raise "Incorrect padding" if trailing_pads < 1
        end

        bytes = Bytes.new(count * 3 // 4)
        input = 0
        output = 0
        while input + 4 <= count
          v = (values[input] << 18) | (values[input + 1] << 12) |
              (values[input + 2] << 6) | values[input + 3]
          bytes[output] = ((v >> 16) & 0xff).to_u8
          bytes[output + 1] = ((v >> 8) & 0xff).to_u8
          bytes[output + 2] = (v & 0xff).to_u8
          input += 4
          output += 3
        end
        case count - input
        when 2
          v = (values[input] << 18) | (values[input + 1] << 12)
          bytes[output] = ((v >> 16) & 0xff).to_u8
        when 3
          v = (values[input] << 18) | (values[input + 1] << 12) | (values[input + 2] << 6)
          bytes[output] = ((v >> 16) & 0xff).to_u8
          bytes[output + 1] = ((v >> 8) & 0xff).to_u8
        end
        decode_text(bytes, encoding)
      end

      private def self.b64decode_value(byte : UInt8, urlsafe : Bool) : Int32?
        case byte
        when 'A'.ord.to_u8..'Z'.ord.to_u8 then byte.to_i32 - 'A'.ord
        when 'a'.ord.to_u8..'z'.ord.to_u8 then byte.to_i32 - 'a'.ord + 26
        when '0'.ord.to_u8..'9'.ord.to_u8 then byte.to_i32 - '0'.ord + 52
        when '+'.ord.to_u8                then 62
        when '/'.ord.to_u8                then 63
        when '-'.ord.to_u8                then urlsafe ? 62 : nil
        when '_'.ord.to_u8                then urlsafe ? 63 : nil
        end
      end

      # Python codec lookup for b64encode/b64decode's `encoding` parameter.
      # Common built-in codecs (utf-8, ascii, latin-1, utf-16 family) are
      # handled directly; everything else PythonCodecs knows converts via
      # iconv. Unknown names raise Python's LookupError text.
      private def self.codec_lookup(encoding : String) : {String, String?}
        key = PythonCodecs.normalized(encoding)
        iconv = PythonCodecs::ICONV_NAMES[key]? || PythonCodecs::EXTRA_ICONV_NAMES[key]?
        if key == "utf_8_sig"
          return {key, nil}
        end
        unless iconv || PythonCodecs::UNTRANSLATABLE.includes?(key)
          raise "unknown encoding: #{encoding}"
        end
        {key, iconv}
      end

      private def self.encode_text(s : String, encoding : String) : Bytes
        key, iconv = codec_lookup(encoding)
        lower = (iconv || key).downcase
        case lower
        when "utf-8", "utf8", "utf", "u8", "cp65001"
          s.to_slice
        when "ascii"
          encode_single_byte(s, 0x7F, "ascii", "ordinal not in range(128)")
        when "iso8859-1", "latin1", "l1", "iso-8859-1"
          encode_single_byte(s, 0xFF, "latin-1", "ordinal not in range(256)")
        when "utf-16"
          encode_utf16(s, bom: true, little: native_little_endian?)
        when "utf-16le"
          encode_utf16(s, bom: false, little: true)
        when "utf-16be"
          encode_utf16(s, bom: false, little: false)
        else
          if key == "utf_8_sig"
            buffer = IO::Memory.new
            buffer.write(Bytes[0xEF_u8, 0xBB_u8, 0xBF_u8])
            buffer.write(s.to_slice)
            buffer.to_slice
          else
            iconv_convert(s.to_slice, "UTF-8", iconv || encoding)
          end
        end
      end

      private def self.decode_text(bytes : Bytes, encoding : String) : String # ameba:disable Metrics/CyclomaticComplexity
        key, iconv = codec_lookup(encoding)
        if key == "utf_8_sig"
          if bytes.size >= 3 && bytes[0] == 0xEF_u8 && bytes[1] == 0xBB_u8 && bytes[2] == 0xBF_u8
            return String.new(bytes[3, bytes.size - 3])
          else
            return String.new(bytes)
          end
        end
        lower = (iconv || key).downcase
        case lower
        when "utf-8", "utf8", "utf", "u8", "cp65001"
          String.new(bytes)
        when "ascii"
          decode_ascii(bytes)
        when "iso8859-1", "latin1", "l1", "iso-8859-1"
          String.build(bytes.size) do |io|
            bytes.each { |byte| io << byte.unsafe_chr }
          end
        when "utf-16"
          decode_utf16(bytes, bom: true, little: native_little_endian?)
        when "utf-16le"
          decode_utf16(bytes, bom: false, little: true)
        when "utf-16be"
          decode_utf16(bytes, bom: false, little: false)
        else
          SurrogateEscape.decode(iconv_convert(bytes, iconv || encoding, "UTF-8"))
        end
      end

      private def self.encode_single_byte(s : String, max_ord : Int32, codec : String,
                                          reason : String) : Bytes
        output = IO::Memory.new
        s.each_char_with_index do |char, index|
          codepoint = char.ord
          if codepoint >= SurrogateEscape::TWIN_BASE && codepoint <= SurrogateEscape::TWIN_BASE + 0x7F
            output.write_byte((0x80 + codepoint - SurrogateEscape::TWIN_BASE).to_u8)
          elsif codepoint <= max_ord
            output.write_byte(codepoint.to_u8)
          else
            raise "'#{codec}' codec can't encode character '\\u#{codepoint.to_s(16)}' in position #{index}: #{reason}"
          end
        end
        output.to_slice
      end

      private def self.decode_ascii(bytes : Bytes) : String
        String.build(bytes.size) do |io|
          bytes.each do |byte|
            if byte < 0x80
              io << byte.unsafe_chr
            else
              io << twin_char(byte)
            end
          end
        end
      end

      private def self.twin_char(byte : UInt8) : Char
        (SurrogateEscape::TWIN_BASE + byte - 0x80).chr
      end

      private def self.native_little_endian? : Bool
        IO::ByteFormat::SystemEndian == IO::ByteFormat::LittleEndian
      end

      private def self.encode_utf16(s : String, bom : Bool, little : Bool) : Bytes
        io = IO::Memory.new
        if bom
          write_u16(io, 0xFEFF_u16, little)
        end
        s.each_char do |char|
          codepoint = char.ord
          if codepoint >= 0x10000
            codepoint -= 0x10000
            write_u16(io, (0xD800 + (codepoint >> 10)).to_u16, little)
            write_u16(io, (0xDC00 + (codepoint & 0x3FF)).to_u16, little)
          else
            write_u16(io, codepoint.to_u16, little)
          end
        end
        io.to_slice
      end

      private def self.decode_utf16(bytes : Bytes, bom : Bool, little : Bool) : String # ameba:disable Metrics/CyclomaticComplexity
        offset = 0
        actual_little = little
        if bom
          if bytes.size >= 2
            if bytes[0] == 0xFF_u8 && bytes[1] == 0xFE_u8
              actual_little = true
              offset = 2
            elsif bytes[0] == 0xFE_u8 && bytes[1] == 0xFF_u8
              actual_little = false
              offset = 2
            else
              actual_little = native_little_endian?
            end
          else
            return String.build { |io| bytes.each { |byte| io << twin_char(byte) } }
          end
        end
        input = IO::Memory.new(bytes[offset, bytes.size - offset])
        output = String::Builder.new
        while input.pos + 1 < input.size
          unit = read_u16(input, actual_little)
          if unit >= 0xD800_u16 && unit <= 0xDBFF_u16
            if input.pos + 1 < input.size
              next_unit = read_u16(input, actual_little)
              if next_unit >= 0xDC00_u16 && next_unit <= 0xDFFF_u16
                codepoint = 0x10000 + (((unit - 0xD800_u16).to_i32 << 10) + (next_unit - 0xDC00_u16).to_i32)
                output << codepoint.chr
              else
                output << '?'
                output << next_unit.to_i32.chr unless next_unit >= 0xD800_u16 && next_unit <= 0xDFFF_u16
              end
            else
              output << '?'
            end
          elsif unit >= 0xDC00_u16 && unit <= 0xDFFF_u16
            output << '?'
          else
            output << unit.to_i32.chr
          end
        end
        if input.pos < input.size
          output << twin_char(bytes[offset + input.pos])
        end
        output.to_s
      end

      private def self.write_u16(io : IO, value : UInt16, little : Bool) : Nil
        if little
          io.write_bytes(value, IO::ByteFormat::LittleEndian)
        else
          io.write_bytes(value, IO::ByteFormat::BigEndian)
        end
      end

      private def self.read_u16(io : IO, little : Bool) : UInt16
        if little
          io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        else
          io.read_bytes(UInt16, IO::ByteFormat::BigEndian)
        end
      end

      private def self.iconv_convert(bytes : Bytes, from : String, to : String) : Bytes
        output = IO::Memory.new
        error = IO::Memory.new
        status = begin
          Process.run("iconv", ["-f", from, "-t", to],
            input: IO::Memory.new(bytes), output: output, error: error)
        rescue File::Error
          raise "unknown encoding: #{from}"
        end
        unless status.success?
          message = error.to_s.strip
          raise message.empty? ? "codec conversion failed" : message
        end
        output.to_slice
      end

      # from_json() - parses a JSON string into a real structure;
      # raises on invalid input (Ansible does too). The bigint-aware
      # parse keeps an integer too wide for Int64 a number (sentinel-
      # carried), where plain JSON.parse would raise - Python's
      # json.loads has no such limit. The failure text is the one
      # ansible's from_json filter surfaces for the input (PyJson):
      # json.loads' own wording for a syntax error, else the UTF-8
      # refusal for lone-surrogate escapes Crystal's parser chokes on
      # (issue #3801), because ansible's decoder - not its scanner -
      # is what rejects those. A parse that SUCCEEDS still owes the
      # decoder stage its refusal: raw invalid-UTF-8 bytes and their
      # surrogateescape twins scan through (issue #3853).
      def self.from_json(s : String) : JSON::Any
        parsed = Krikri::BigJson.parse(s)
        if refusal = Krikri::PyJson.from_json_refusal(s)
          raise refusal
        end
        parsed
      rescue JSON::ParseException
        raise Krikri::PyJson.from_json_error(s)
      end

      # from_yaml() - Ansible only calls yaml.safe_load when the
      # input IS a string; any other type returns as-is unchanged (the
      # non-string passthrough here is REAL behavior, verified live -
      # the stringify-then-parse shape used to fail whole templates on
      # already-structured input).
      def self.from_yaml(value : JSON::Any) : JSON::Any
        text = value.raw.as?(String)
        # A marked bigint is a YAML int in krikri's string-carried form, not
        # YAML text, so it returns untouched like any other non-string.
        return value if text.nil? || Krikri.bigint_digits(text)
        Krikri::BigJson.parse(single_yaml_document(text).to_json)
      end

      # yaml.safe_load composes exactly one document: PyYAML raises a
      # ComposerError at the second document-start marker, which ansible
      # surfaces as the from_yaml filter's failure. Crystal's YAML.parse
      # silently keeps the first document, so count the stream and carry
      # PyYAML's two marks through the same wrapper. An empty stream is
      # safe_load's None, not a failure.
      def self.single_yaml_document(text : String) : YAML::Any
        documents = begin
          Krikri::YamlUserData.parse_all(text)
        rescue ex : YAML::Error
          raise pyyaml_error_message(ex)
        end
        if documents.size > 1
          first, second = yaml_document_marks(text)
          raise "expected a single document in the stream\n" \
                "  in \"<unicode string>\", line #{first[0]}, column #{first[1]}\n" \
                "but found another document\n" \
                "  in \"<unicode string>\", line #{second[0]}, column #{second[1]}"
        end
        documents.first? || YAML::Any.new(nil)
      end

      # PyYAML marks the first document at its root NODE (so an explicit
      # leading `---` moves it down a line) and the offending one at its
      # DOCUMENT-START marker. A PullParser carries both positions.
      private def self.yaml_document_marks(text : String) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
        first : {Int32, Int32}? = nil
        second : {Int32, Int32}? = nil
        document = 0
        awaiting_root = false
        pull = YAML::PullParser.new(text)
        begin
          loop do
            event = pull.read_next
            break if event.stream_end?
            if event.document_start?
              document += 1
              if document == 1
                awaiting_root = true
              elsif document == 2
                second = {pull.start_line, pull.start_column}
              end
            elsif awaiting_root &&
                  (event.scalar? || event.alias? || event.sequence_start? || event.mapping_start?)
              first = {pull.start_line, pull.start_column}
              awaiting_root = false
            end
          end
        ensure
          pull.close
        end
        {first || {1, 1}, second || {1, 1}}
      end

      # The wording PyYAML's MarkedYAMLError#__str__ gives ansible: the
      # context line and its mark, then the problem line and its mark, with
      # a mark omitted when context and problem sit at the same position.
      # Crystal carries the same libyaml marks but prints them inline after
      # the problem ("<problem> at line L, column C, <context> at ..."), so
      # they are reordered into PyYAML's shape instead (issue #2773).
      private YAML_ERROR_MARKS = /\A(.*?) at line (\d+), column (\d+)(?:, (.*?) at line (\d+), column (\d+))?\z/m

      private def self.pyyaml_error_message(ex : YAML::Error) : String
        text = ex.message || "YAML parsing failed"
        match = YAML_ERROR_MARKS.match(text)
        return text unless match
        problem, problem_line, problem_column = match[1], match[2], match[3]
        context, context_line, context_column = match[4]?, match[5]?, match[6]?
        lines = [] of String
        if context
          lines << context
          unless problem_line == context_line && problem_column == context_column
            lines << "  in \"<unicode string>\", line #{context_line}, column #{context_column}"
          end
        end
        lines << problem
        lines << "  in \"<unicode string>\", line #{problem_line}, column #{problem_column}"
        lines.join("\n")
      end

      # Encoder profiles ansible-core registers for to_json's profile=
      # parameter (module_utils + controller trees, issue #3881).
      JSON_ENCODER_PROFILES = Set{
        "tagless", "legacy", "inventory_legacy", "cache_persistence",
        "fallback_to_str", "module_legacy_c2m", "module_legacy_m2c",
        "module_modern_c2m", "module_modern_m2c",
      }

      # Python reports a module's own __name__ in AttributeError, and
      # `os.path` resolves to `posixpath` on POSIX. Real ansible imports a
      # dotted profile name as a module and looks up Encoder on it, so such a
      # module without Encoder raises AttributeError with this name (#4018).
      JSON_PROFILE_MODULE_ALIASES = {
        "os.path" => "posixpath",
      }

      # to_json(a, profile=None, vault_to_text=..., preprocess_unsafe=...,
      # **kwargs) consumes these three before json.dumps. In 2.21.6 the
      # two legacy flags are deprecated no-ops once accepted, but a truthy
      # profile is mutually exclusive with either flag, and a profile
      # name is resolved to an encoder class before json.dumps sees the
      # remaining kwargs (live-verified vs 2.21.6, issue #3881).
      def self.validate_json_profile(profile_name : String?, profile_type_name : String?,
                                     has_vault_to_text : Bool, has_preprocess_unsafe : Bool) : Nil
        return unless profile_name || profile_type_name
        if has_vault_to_text
          raise "Only one of `vault_to_text` or `profile` can be specified."
        end
        if has_preprocess_unsafe
          raise "Only one of `preprocess_unsafe` or `profile` can be specified."
        end
        if type_name = profile_type_name
          raise "Name is <class '#{type_name}'> instead of <class 'str'> or <class 'module'>."
        end
        if name = profile_name
          if name.includes?('.')
            module_name = JSON_PROFILE_MODULE_ALIASES[name]? || name
            raise "module '#{module_name}' has no attribute 'Encoder'"
          end
          unless JSON_ENCODER_PROFILES.includes?(name)
            raise "Unknown profile name '#{name}'."
          end
        end
      end

      # to_json(**kwargs) - Python json.dumps() shape: default ", "/
      # ": " item/key separators, not Crystal's compact JSON::Builder.
      # indent/sort_keys/ensure_ascii are json.dumps' own options, which
      # ansible's to_json forwards straight through (issue #2732).
      def self.to_json(value : JSON::Any, indent : Int32? = nil, sort_keys : Bool = false,
                       ensure_ascii : Bool = true) : String
        indent_string = indent ? " " * indent : nil
        to_json_formatted(value, indent_string, sort_keys, ensure_ascii,
          indent_string ? "," : ", ", ": ")
      end

      # The full json.dumps option set the to_json filter can receive:
      # *indent_string* is the already-coerced indent (nil = compact,
      # otherwise Python's repeated string per level), and the two
      # separators are item/key separators (json.dumps' separators=).
      def self.to_json_formatted(value : JSON::Any, indent_string : String?, sort_keys : Bool,
                                 ensure_ascii : Bool, item_separator : String,
                                 key_separator : String) : String
        String.build do |io|
          write_json_formatted(io, value, indent_string, 0, sort_keys, ensure_ascii,
            item_separator, key_separator)
        end
      end

      private def self.write_json_formatted(io : IO, value : JSON::Any, indent_string : String?, # ameba:disable Metrics/CyclomaticComplexity
                                            level : Int32, sort_keys : Bool, ensure_ascii : Bool,
                                            item_separator : String, key_separator : String) : Nil
        case raw = value.raw
        when Nil          then io << "null"
        when Bool         then io << (raw ? "true" : "false")
        when Int64, Int32 then io << raw.to_s
        when Float64      then io << Krikri::PyDump.py_float_repr(raw)
        when String
          if digits = Krikri.bigint_digits(raw)
            io << digits
          else
            # User-marker tokens are restored at emission, after the
            # sentinel checks above: a restored NUL must never be re-read
            # as a KEY_MARKER-marked key, and the escaped form the tree
            # still carries is exactly what keeps the two apart here
            # (issue #3844).
            io << Krikri::PyDump.json(JSON::Any.new(Krikri.unescape_user_markers(raw)), nil, false, ensure_ascii)
          end
        when Array
          if raw.empty?
            io << "[]"
          elsif indent_string
            indent = indent_string
            io << "[\n"
            raw.each_with_index do |item, idx|
              io << indent * (level + 1)
              write_json_formatted(io, item, indent, level + 1, sort_keys, ensure_ascii,
                item_separator, key_separator)
              io << (idx == raw.size - 1 ? "\n" : "#{item_separator}\n")
            end
            io << indent * level << "]"
          else
            io << "["
            raw.each_with_index do |item, idx|
              io << item_separator if idx > 0
              write_json_formatted(io, item, indent_string, level + 1, sort_keys, ensure_ascii,
                item_separator, key_separator)
            end
            io << "]"
          end
        when Hash
          if raw.empty?
            io << "{}"
          else
            pairs = raw.to_a
            pairs = pairs.sort_by { |(k, _)| Krikri.key_marker_str(k) || Krikri.unescape_user_markers(k) } if sort_keys
            if indent_string
              indent = indent_string
              io << "{\n"
              pairs.each_with_index do |(key, item), idx|
                io << indent * (level + 1)
                write_json_key(io, key, ensure_ascii)
                io << key_separator
                write_json_formatted(io, item, indent, level + 1, sort_keys, ensure_ascii,
                  item_separator, key_separator)
                io << (idx == pairs.size - 1 ? "\n" : "#{item_separator}\n")
              end
              io << indent * level << "}"
            else
              io << "{"
              pairs.each_with_index do |(key, item), idx|
                io << item_separator if idx > 0
                write_json_key(io, key, ensure_ascii)
                io << key_separator
                write_json_formatted(io, item, indent_string, level + 1, sort_keys, ensure_ascii,
                  item_separator, key_separator)
              end
              io << "}"
            end
          end
        end
      end

      private def self.write_json_key(io : IO, key : String, ensure_ascii : Bool) : Nil
        text = Krikri.key_marker_str(key) || Krikri.unescape_user_markers(key)
        io << Krikri::PyDump.json(JSON::Any.new(text), nil, false, ensure_ascii)
      end

      # to_nice_json(indent=4, sort_keys=True) - a pretty-printed JSON
      # dump. Crystal's own JSON::Any#to_pretty_json (2-space indent) is
      # used rather than hand-rolling a 4-space emitter - narrower than
      # Ansible's exact byte output but structurally correct. The
      # BIGINT_SENTINEL_PREFIX-marked strings (integers too wide for
      # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) print as bare
      # unquoted digits, the way json.dumps prints a Python int, and a
      # marked non-string dict key prints as its stringified text.
      def self.to_nice_json(value : JSON::Any, sort_keys : Bool = true) : String
        sorted = sort_keys ? sort_json_keys(value) : value
        Krikri.wire_json(sorted.to_pretty_json)
      end

      # to_yaml() - a YAML dump (real PyYAML default: block style, keys
      # sorted). The PyYAML replica writes the tree directly, so a marked
      # int/bool/None/float key keeps its scalar type the way yaml.dump
      # represents the Python key; the leading document marker PyYAML's
      # own output never carries is stripped.
      def self.to_yaml(value : JSON::Any) : String
        Krikri::PyDump.yaml(value, 2, nil).rstrip
      end

      # Recursively sorts dict keys - used by to_nice_json (Ansible's
      # sort_keys=True default). json.dumps sorts the keys AFTER
      # stringifying them, so a marked int key orders by its digits.
      # *display_keys* selects the callback result dump's spelling of a
      # None key ("None" rather than "null"), which it also sorts by.
      def self.sort_json_keys(value : JSON::Any, *, display_keys : Bool = false) : JSON::Any
        case raw = value.raw
        when Hash
          sorted = raw.to_a.sort_by do |(k, _)|
            display_keys ? (Krikri.key_marker_display_str(k) || k) : (Krikri.key_marker_str(k) || k)
          end
          JSON::Any.new(sorted.to_h { |(k, v)| {k, sort_json_keys(v, display_keys: display_keys)} })
        when Array
          JSON::Any.new(raw.map { |v| sort_json_keys(v, display_keys: display_keys) })
        else
          value
        end
      end

      # Carries whether real's Display walks this TypeError as a chained
      # cause: the comprehension/unique fallback raises a fresh exception the
      # plugin wrapper wraps with `from`, while union's `a + b` fails directly
      # inside its `except TypeError` handler when the left operand is None.
      class SetOperandError < Exception
        getter? chained : Bool

        def initialize(message : String, @chained : Bool)
          super(message)
        end
      end

      # A Python set() over a dict iterates its keys (`x in d` checks
      # the keys too), so Ansible's set filters treat a dict operand as
      # its key list - e.g. ansible_facts.packages is a dict keyed by
      # package name, and `['podman'] | difference(ansible_facts.packages)`
      # is empty when the key exists. A string iterates its characters,
      # matching Python's set("abc") -> {"a","b","c"}. A non-iterable
      # scalar raises Python's TypeError wording instead of silently
      # becoming an empty set (which used to make set filters no-ops).
      def self.to_set_items(value : JSON::Any) : Array(JSON::Any)
        if items = iterable_set_items(value)
          return items
        end
        raise "argument of type '#{operand_type_name(value)}' is not iterable"
      end

      # Real's set filters try Python's set() operation first and fall back
      # to a comprehension (`for x in a`). That fallback decides the TypeError
      # wording for a non-iterable operand: iterating the left operand says
      # "'T' object is not iterable", while a non-iterable right operand fails
      # the membership test with "argument of type 'T' is not iterable"
      # (issue #3691). Union's fallback is `unique(a + b)`, so its wording is
      # Python's `+` result for the actual operand pair (see
      # union_operand_items).
      def self.set_operand_items(value : JSON::Any, first : Bool,
                                 tagged : Bool = false) : Array(JSON::Any)
        if items = iterable_set_items(value)
          return items
        end
        type_name = operand_type_name(value, tagged)
        message = if first
                    "'#{type_name}' object is not iterable"
                  else
                    "argument of type '#{type_name}' is not iterable"
                  end
        raise SetOperandError.new(message, true)
      end

      # Union's fallback is `unique(a + b)`, so the TypeError comes from
      # Python's `+` over the two operand types (with templated lists/dicts
      # arriving as Ansible's lazy container subclasses). The message depends
      # on both sides: numeric+numeric raises from unique iterating a number,
      # numeric+lazy-list leaves NotImplemented wrapped by the lazy list's
      # __radd__, str/list concat names the right operand, and the rest use
      # Python's generic unsupported-operand wording (issue #3894). Only
      # NoneType plus a lazy list raises `from None`, hiding the chained cause
      # (issue #3691). An operand that came from a templated variable keeps
      # its ansible_tagged class name in the wording (issue #3895).
      def self.union_operand_items(a : JSON::Any, b : JSON::Any,
                                   a_tagged : Bool = false,
                                   b_tagged : Bool = false) : {Array(JSON::Any), Array(JSON::Any)}
        left = iterable_set_items(a)
        right = iterable_set_items(b)
        return {left, right} if left && right
        raise union_add_error(a, b, a_tagged, b_tagged)
      end

      private def self.union_add_error(a : JSON::Any, b : JSON::Any,
                                       a_tagged : Bool, b_tagged : Bool) : SetOperandError
        lk = union_add_kind(a)
        rk = union_add_kind(b)
        if error = union_numeric_add_error(lk, rk)
          return error
        end
        if error = union_concat_add_error(lk, rk, b_tagged)
          return error
        end
        chained = !(lk == :none && rk == :list)
        SetOperandError.new(
          "unsupported operand type(s) for +: '#{union_add_type_name(lk, a_tagged)}' and '#{union_add_type_name(rk, b_tagged)}'", chained)
      end

      private def self.union_numeric_add_error(lk : Symbol, rk : Symbol) : SetOperandError?
        if numeric_add_kind?(lk) && numeric_add_kind?(rk)
          result = (lk == :float || rk == :float) ? "float" : "int"
          return SetOperandError.new("'#{result}' object is not iterable", true)
        end
        if numeric_add_kind?(lk) && rk == :list
          return SetOperandError.new("'NotImplementedType' object is not iterable", true)
        end
        nil
      end

      private def self.union_concat_add_error(lk : Symbol, rk : Symbol,
                                              rk_tagged : Bool) : SetOperandError?
        rname = union_add_type_name(rk, rk_tagged)
        if lk == :str && (numeric_add_kind?(rk) || rk == :none)
          return SetOperandError.new(
            %(can only concatenate str (not "#{rname}") to str), true)
        end
        if lk == :list && (numeric_add_kind?(rk) || rk == :none)
          return SetOperandError.new(
            %(can only concatenate list (not "#{rname}") to list), true)
        end
        nil
      end

      private def self.numeric_add_kind?(kind : Symbol) : Bool
        kind == :int || kind == :float || kind == :bool
      end

      private def self.union_add_kind(value : JSON::Any) : Symbol
        case raw = value.raw
        when Nil          then :none
        when Bool         then :bool
        when Int64, Int32 then :int
        when Float64      then :float
        when String       then Krikri.bigint_digits(raw) ? :int : :str
        when Array        then :list
        when Hash         then :dict
        else                   :other
        end
      end

      private def self.union_add_type_name(kind : Symbol, tagged : Bool = false) : String
        case kind
        when :none  then "NoneType"
        when :bool  then "bool"
        when :int   then tagged ? "_AnsibleTaggedInt" : "int"
        when :float then tagged ? "_AnsibleTaggedFloat" : "float"
        when :str   then tagged ? "_AnsibleTaggedStr" : "str"
        when :list  then "_AnsibleLazyTemplateList"
        when :dict  then "_AnsibleLazyTemplateDict"
        else             "object"
        end
      end

      private def self.iterable_set_items(value : JSON::Any) : Array(JSON::Any)?
        case raw = value.raw
        when Array
          raw
        when Hash
          dict_key_items(raw)
        when String
          return nil if Krikri.bigint_digits(raw)
          raw.chars.map { |char| JSON::Any.new(char.to_s) }
        end
      end

      private def self.operand_type_name(value : JSON::Any, tagged : Bool = false) : String
        case raw = value.raw
        when Nil          then "NoneType"
        when Bool         then "bool"
        when Int64, Int32 then tagged ? "_AnsibleTaggedInt" : "int"
        when Float64      then tagged ? "_AnsibleTaggedFloat" : "float"
        when String
          if Krikri.bigint_digits(raw)
            tagged ? "_AnsibleTaggedInt" : "int"
          else
            tagged ? "_AnsibleTaggedStr" : "str"
          end
        else raw.class.to_s
        end
      end

      # Python's iteration over a dict yields its keys with their real
      # types, so a marked non-string mapping key is decoded here rather
      # than leaking as marker text (issue #2801).
      private def self.dict_key_items(hash : Hash(String, JSON::Any)) : Array(JSON::Any)
        hash.keys.map { |key| Krikri.key_marker_value(key) || JSON::Any.new(key) }
      end

      # Operand iteration for the subset/superset tests: the same
      # array-elements / string-characters / mapping-keys items Python's
      # set() iterates that the set filters use (iterable_set_items).
      # ansible-core's issubset/issuperset are `set(a) <= set(b)` /
      # `set(a) >= set(b)` (issue #3828), so a string operand compares
      # characters and a mapping operand its keys. A non-iterable operand
      # (int/bool/none/float/bigint) fails Python's own set() with the
      # TypeError wording raised here - real's test plugin wrapper reports
      # it as the test plugin's failure (issue #3829), and each engine's
      # caller wraps this error in that engine's plugin-failure shape.
      # Shared by the krikri-jinja engine registrations and the hand-rolled
      # ConditionalEvaluator so the two cannot drift. Python's set() also
      # hashes every iterated element, so a list/dict element raises
      # "unhashable type: ..." (issue #3831).
      def self.test_operand_items(value : JSON::Any, tagged : Bool = false) : Array(JSON::Any)
        items = if found = iterable_set_items(value)
                  found
                else
                  raise SetOperandError.new("'#{operand_type_name(value, tagged)}' object is not iterable", false)
                end
        items.each do |item|
          case item.raw
          when Array
            raise SetOperandError.new("unhashable type: '_AnsibleLazyTemplateList'", false)
          when Hash
            raise SetOperandError.new("unhashable type: '_AnsibleLazyTemplateDict'", false)
          end
        end
        items
      end

      # Set operations over JSON arrays - Ansible's own filters
      # (`list(set(a) OP set(b))`). CPython's set order is reproduced exactly
      # (see PySet) for lists of plain integers, and for lists of strings when
      # PYTHONHASHSEED=0 pins CPython's hash secret (PyHash); any other
      # element type falls back to set semantics preserving first-seen order
      # and deduplicating within each source list (Ansible's own
      # `_unique_dedupe` approach, not naive concatenation). Equality follows
      # Python's rules (True == 1, 1 == 1.0, containers structurally), not
      # canonical JSON, so bool/int/float spellings of one value collapse.
      def self.union(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        # Real: list(set(a) | set(b)).
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.union(ka, kb).map { |key| JSON::Any.new(key) }
        end
        python_uniq(a + b)
      end

      private def self.python_uniq(items : Array(JSON::Any)) : Array(JSON::Any)
        result = [] of JSON::Any
        items.each do |item|
          result << item unless result.any? { |seen| python_equal?(seen, item) }
        end
        result
      end

      private def self.python_in?(items : Array(JSON::Any), target : JSON::Any) : Bool
        items.any? { |item| python_equal?(item, target) }
      end

      # The PySet members `list` maps to, or nil when its order is not
      # reproducible: an element that is neither an int nor a string (a set
      # member of any other kind keeps first-seen order), or a string while
      # CPython's string hash secret is not pinned - then even two ansible runs
      # disagree on the order, so there is nothing to match.
      private def self.py_set_keys(list : Array(JSON::Any)) : Array(Krikri::PySetKey)?
        string_order_fixed = Krikri::PyHash.fixed_seed?
        keys = Array(Krikri::PySetKey).new(list.size)
        list.each do |item|
          case raw = item.raw
          when Int64
            keys << raw
          when String
            return nil unless string_order_fixed
            keys << raw
          else
            return nil
          end
        end
        keys
      end

      def self.intersect(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.intersect(ka, kb).map { |key| JSON::Any.new(key) }
        end
        python_uniq(a).select { |item| python_in?(b, item) }
      end

      def self.difference(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.difference(ka, kb).map { |key| JSON::Any.new(key) }
        end
        python_uniq(a).reject { |item| python_in?(b, item) }
      end

      def self.symmetric_difference(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.symmetric_difference(ka, kb).map { |key| JSON::Any.new(key) }
        end
        left = python_uniq(a)
        right = python_uniq(b)
        left.reject { |item| python_in?(right, item) } +
          right.reject { |item| python_in?(left, item) }
      end

      # The unit ladder ansible-core's formatters.bytes_to_human and
      # formatters.human_to_bytes both walk. Kept as exponents so the
      # 1024 limits stay exact whether they are read as Float64 or BigInt.
      HUMAN_SIZE_BITS = [
        {"Y", 80}, {"Z", 70}, {"E", 60}, {"P", 50}, {"T", 40},
        {"G", 30}, {"M", 20}, {"K", 10}, {"B", 0},
      ]
      HUMAN_UNIT_PREFIXES = {
        "K" => "kilo", "M" => "mega", "G" => "giga", "T" => "tera",
        "P" => "peta", "E" => "exa", "Z" => "zeta", "Y" => "yotta",
      }
      HUMAN_TO_BYTES_RANGES = HUMAN_SIZE_BITS.to_h

      # human_readable(isbits=False, unit=None) - formatters.bytes_to_human:
      # the largest unit the value reaches, always formatted with two
      # decimals (`100` is "100.00 Bytes", never "100 Bytes"). `isbits`
      # only selects the bit suffix - it does NOT scale the value
      # (live-verified vs ansible-playbook 2.21.6: 1024 with isbits=true is
      # "1.00 Kb", not "8.00 Kb"). `unit` is the plugin's force-unit; the
      # real loop compares the WHOLE unit string against one suffix
      # character, so a two-letter unit never matches and falls through to
      # Bytes.
      def self.format_human_readable(size : Int64 | Float64, isbits : Bool, unit : String? = nil) : String
        value = size.to_f
        base = isbits ? "bits" : "Bytes"
        suffix = "B"
        limit = 1.0
        HUMAN_SIZE_BITS.each do |entry|
          suffix = entry[0]
          limit = 2.0 ** entry[1]
          break if (unit.nil? && value >= limit) || (!unit.nil? && unit.upcase == suffix)
        end
        suffix = limit == 1.0 ? base : suffix + base[0]
        "%.2f %s" % [value / limit, suffix]
      end

      # human_to_bytes(default_unit=None, isbits=False) - the inverse of
      # human_readable, matching formatters.human_to_bytes: the unit is
      # keyed off its FIRST letter (so '1K', '12M', '1.15 GB' all
      # convert), the result is a Python int, and anything PyYAML's
      # regex/suffix validation rejects raises the ValueError text
      # mathstuff.human_to_bytes wraps.
      def self.human_to_bytes(text : String, default_unit : String? = nil, isbits : Bool = false) : JSON::Any
        match = /\A([0-9]*\.?[0-9]+)(?:\s*([A-Za-z]+))?\s*\z/.match(text)
        raise ArgumentError.new("human_to_bytes() can't interpret following string: #{text}") unless match
        number = match[1]
        unit = match[2]? || default_unit
        return round_human_to_bytes(number, 1.0) if unit.nil?

        bits = human_to_bytes_bits(unit, isbits, text)
        round_human_to_bytes(number, 2.0 ** bits)
      end

      # The unit-suffix validation formatters.human_to_bytes performs: the
      # first letter selects the 1024 power, and a multi-character unit must
      # be either the 1/2-letter spelling (`KB`/`Mb`) or the long singular
      # name (`kilobyte`/`megabyte`); everything else raises the same
      # ValueError text.
      private def self.human_to_bytes_bits(unit : String, isbits : Bool, text : String) : Int32
        # Python's unit[0] raises IndexError on an empty default_unit; real's
        # mathstuff wrapper reports it as "can't interpret the input: string
        # index out of range".
        raise ArgumentError.new("string index out of range") if unit.empty?

        range_key = unit[0].upcase.to_s
        bits = HUMAN_TO_BYTES_RANGES[range_key]? ||
               raise ArgumentError.new(
                 "human_to_bytes() failed to convert #{text} (unit = #{unit}). " \
                 "The suffix must be one of Y, Z, E, P, T, G, M, K, B")
        return bits if unit.size == 1

        cluster = isbits ? "bit" : "byte"
        two_letter = "#{range_key}#{isbits ? "b" : "B"}"
        expected = if range_key == "B"
                     "expect #{isbits ? "b" : "B"} or #{cluster}"
                   else
                     "expect #{two_letter} or #{range_key}"
                   end
        long_name = range_key == "B" ? cluster : "#{HUMAN_UNIT_PREFIXES[range_key]}#{cluster}"
        unless unit.downcase == long_name || unit == two_letter
          raise ArgumentError.new(
            "human_to_bytes() failed to convert #{text}. Value is not a valid string (#{expected})")
        end
        bits
      end

      # Real parses the number with Python's float(m.group(1)) and returns
      # int(round(num * limit)), so wide integers lose precision through a
      # binary float (9999999999999999999999 becomes 1e22, rounded to
      # 10000000000000000000000 - issue #3041). Keep the same binary-float
      # product and half-to-even rounding, then emit a bigint sentinel when
      # the result is wider than Int64, which every renderer prints as
      # Ansible's Python int.
      private def self.round_human_to_bytes(number : String, limit : Float64) : JSON::Any
        rounded = sprintf("%.0f", number.to_f64 * limit)
        big = BigInt.new(rounded)
        return JSON::Any.new(big.to_i64) if big <= Int64::MAX.to_big_i

        JSON::Any.new(Krikri.bigint_sentinel(big.to_s))
      end

      # type_debug - Python's type name for the value (matching
      # `type(x).__name__`), used almost exclusively in role assert.yml
      # sanity checks (`my_list | type_debug == "list"`).
      def self.type_debug(value : JSON::Any) : String
        case raw = value.raw
        when Array then "list"
        when Hash  then "dict"
          # A BIGINT_SENTINEL_PREFIX-marked string IS an integer (too wide for
          # Int64) - type_debug reports Python's type name, `int`.
        when String
          # A stored temporal wire marker is a native date/datetime value,
          # not a str (issue #3626).
          if info = Krikri.temporal_wire_info(raw)
            info[:kind]
          else
            Krikri.bigint_digits(raw) ? "int" : "str"
          end
        when Int64   then "int"
        when Float64 then "float"
        when Bool    then "bool"
        when Nil     then "NoneType"
        else              "str"
        end
      end

      # map_format(value, pattern) - the nephelaiio.plugins collection's
      # custom filter (nephelaiio/ansible-collection-plugins,
      # plugins/filter/custom_filter.py, "Applies Python string
      # formatting on an object"), found missing via nephelaiio.
      # packetbeat's own defaults/main.yml:
      # `hosts: "{{ hosts | map('map_format', '%s:' + port) | list }}"`.
      # NOT community.general's (a filter of that name does not exist
      # there) - the real plugin's semantics, mirrored here:
      #   - value and pattern BOTH dicts: recursive per-key formatting,
      #     each value formatted with the pattern dict's same-key entry,
      #     missing keys defaulting to "%s";
      #   - otherwise: every "%s" occurrence in the pattern string is
      #     replaced with the (Python-str) value - the real plugin does
      #     `pattern % tuple([value] * pattern.count("%s"))`, Python's
      #     `%%` escape included;
      #   - a non-string pattern with a scalar value returns the pattern
      #     unchanged (the real plugin's TypeError fallback).
      def self.map_format(value : JSON::Any, pattern : JSON::Any) : JSON::Any
        if value.raw.is_a?(Hash) && pattern.raw.is_a?(Hash)
          result = {} of String => JSON::Any
          value.as_h.each do |key, item|
            item_pattern = pattern.as_h[key]? || JSON::Any.new("%s")
            result[key] = map_format(item, item_pattern)
          end
          JSON::Any.new(result)
        elsif text = pattern.as_s?
          JSON::Any.new(percent_format(text, value))
        else
          pattern
        end
      end

      # Python's `%` string-formatting operator, restricted to the two
      # conversions the real map_format filter can hit with its
      # tuple-of-one-value argument: `%s` (str substitution - the real
      # plugin counts these and passes one copy of the value each) and
      # `%%` (literal percent). Any other conversion character (%d, %r,
      # ...) would raise TypeError in the real plugin and return the
      # pattern unchanged - left in place literally here, same net
      # output for the fallback path the real code takes.
      def self.percent_format(pattern : String, value : JSON::Any) : String
        rendered = py_str(value)
        chars = pattern.chars
        String.build do |str|
          i = 0
          while i < chars.size
            if chars[i] == '%' && i + 1 < chars.size
              case chars[i + 1]
              when 's'
                str << rendered
                i += 2
                next
              when '%'
                str << '%'
                i += 2
                next
              end
            end
            str << chars[i]
            i += 1
          end
        end
      end

      # Python str() rendering of a JSON::Any - map_format's `%s`
      # substitution uses it (and containers render Python's repr, e.g.
      # "{'a': 1}", never this engine's JSON text).
      def self.py_str(value : JSON::Any) : String
        Krikri::PythonRepr.str(value)
      end

      # extract(container, morekeys=None) - Ansible's own filter,
      # arbitrated against ansible-core 2.19.11: the
      # piped value plus the morekeys sequence is a path of getitem
      # accesses into *container* - EVERY level uses the same step
      # semantics (verified live: morekeys can keep indexing into
      # lists and even strings, `0 | extract(clist, [0])` -> "z"), so
      # one step function serves the first access and the walk alike.
      # A miss at any level raises Ansible's uniform wording,
      # "object of type '<type>' has no attribute <key>", where <type>
      # is the Python type name of the node missed on ('dict', 'list',
      # 'str', 'int', 'float', 'bool', 'NoneType') and <key> is quoted
      # iff it was a string (real: getattr's message quotes str attrs,
      # leaves int attrs bare - verified both ways). Both Jinja
      # evaluators call this core: FilterEngine's `extract` case (which
      # also serves map()'s per-item path) directly, and the Jinja engine
      # registration (jinja_filters.cr) after converting its container
      # to JSON::Any. *hostvars_label*, supplied by the caller, is the
      # wrapper type name Ansible reports
      # for nodes under a hostvars container ("HostVarsVars" - verified
      # via `map('extract', hostvars, 'ansible_host')` over a host
      # lacking the attribute); when nil, labels come from the node's
      # own JSON type. Real words a missing HOST (a first-level miss on
      # the hostvars container itself) with the path-naming marker
      # "hostvars['nosuchhost']" instead of a type message - that
      # wording depends on Ansible's marker machinery, so krikri keeps
      # the HostVarsVars label there (logged deviation).
      def self.extract(container : JSON::Any, keys : Array(JSON::Any), hostvars_label : String? = nil) : JSON::Any
        extract_walk(container, keys, hostvars_label)
      end

      # The walk continuation: same semantics, but starting from a node
      # already resolved. The Jinja engine registration hands over here once
      # its native dict-shaped walk leaves dict-land (see its comment
      # for why the first dict levels stay native there).
      def self.extract_walk(node : JSON::Any, keys : Array(JSON::Any), hostvars_label : String? = nil) : JSON::Any
        keys.reduce(node) { |walked, key| extract_step(walked, key, hostvars_label) }
      end

      # One getitem access. Dicts look up by the key's string form (the
      # JSON engine's keys are always strings; an int key coerces -
      # Ansible would miss, since Python dicts don't stringify
      # keys, but krikri cannot represent int YAML keys at all, so the
      # coercion is what keeps `range(n) | map('extract', mapping, ...)`
      # idioms working - kept deviation). Lists and strings index by
      # int, negative indices included (real: Python subscript
      # semantics, `{{ -1 | extract(clist) }}` -> last element,
      # verified); anything else - including an in-range-type key on
      # the wrong container, a string key on a list, an out-of-range
      # index - is a miss with the node's type label.
      private def self.extract_step(node : JSON::Any, key : JSON::Any, hostvars_label : String?) : JSON::Any
        label = hostvars_label || extract_type_label(node)
        if hash = node.as_h?
          key_str = key.as_s? || key.to_s
          return hash[key_str] if hash.has_key?(key_str)
        elsif str = node.as_s?
          if (idx = key.as_i64?) && in_subscript_range?(idx, str.size)
            return JSON::Any.new(str[idx].to_s)
          end
        elsif arr = node.as_a?
          if (idx = key.as_i64?) && in_subscript_range?(idx, arr.size)
            return arr[idx]
          end
        end
        raise extract_miss_message(label, key)
      end

      private def self.in_subscript_range?(idx : Int64, size : Int) : Bool
        idx >= 0 ? idx < size : idx >= -size
      end

      # Ansible's uniform miss wording (verified live against
      # ansible-core 2.19.11 for dict/list/str/int/NoneType/bool nodes,
      # string and int keys, first level and walk alike). The key is
      # shown as Python's repr() of the getitem argument - repr of a
      # string quotes it, and a container key (a dict item missing from
      # the container, issue #2772) prints as `{'a': 1}`, never as
      # Crystal's own `{"a" => JSON::Any(1)}` inspect form. The marker
      # surfaces the text verbatim.
      def self.extract_miss_message(label : String, key : JSON::Any) : String
        AttributeMissWording.attribute_miss_repr_wording(label, ResultDisplay.python_repr(key))
      end

      # Python type name of a JSON node, for the miss wording.
      def self.extract_type_label(node : JSON::Any) : String
        case node.raw
        when Hash   then "dict"
        when Array  then "list"
        when String then "str"
        when Int    then "int"
        when Float  then "float"
        when Bool   then "bool"
        else             "NoneType"
        end
      end

      # --- Ansible collection/dict filters formerly implemented only on
      # KrikriJinja::AnyValue (jinja_filters.cr), ported to JSON::Any so both
      # evaluators share one implementation. ---

      # Real's merge_hash reports a bad operand pair by class name, and the
      # controller's lazy wrappers are what a task-argument value's class
      # actually is (2.21.6: `{'a': 1} | combine([1])` says
      # '_AnsibleLazyTemplateDict' and 'int').
      private def self.combine_type_name(value : JSON::Any) : String
        case value.raw
        when Nil     then "NoneType"
        when Bool    then "bool"
        when Int64   then "int"
        when Float64 then "float"
        when String  then Krikri.bigint_digits(value.as_s?) ? "int" : "str"
        when Array   then "_AnsibleLazyTemplateList"
        else              "_AnsibleLazyTemplateDict"
        end
      end

      VALID_LIST_MERGE = {"replace", "keep", "append", "prepend", "append_rp", "prepend_rp"}

      # merge_hash refuses an unknown list_merge spelling before touching
      # any dictionary.
      private def self.validate_list_merge(list_merge : String) : Nil
        unless VALID_LIST_MERGE.includes?(list_merge)
          raise "merge_hash: 'list_merge' argument can only be equal to 'replace', 'keep', 'append', 'prepend', 'append_rp' or 'prepend_rp'"
        end
      end

      # merge_hash's two guards in its own order: the list_merge spelling
      # first, then every merged pair's mapping types, in the high-to-low
      # priority order combine merges them (ansible-core 2.21.6
      # utils/vars.py). A term list with a single dictionary never reaches
      # merge_hash, so real validates nothing there and neither does this.
      private def self.validate_combine_merge(dictionaries : Array(JSON::Any), list_merge : String) : Nil
        validate_list_merge(list_merge)
        accumulated = dictionaries[-1]
        (dictionaries.size - 2).downto(0) do |index|
          lower = dictionaries[index]
          unless lower.as_h? && accumulated.as_h?
            raise "failed to combine variables, expected dicts but got a '#{combine_type_name(lower)}' and a '#{combine_type_name(accumulated)}'."
          end
          accumulated = lower
        end
      end

      # `combine(*others, recursive=False, list_merge='replace')`.
      #
      # Ansible flattens the WHOLE term list one level before merging
      # (ansible.plugins.filter.core's `combine` is `flatten(terms, levels=1)`
      # then merge_hash), so a list piped in is a list OF dicts to merge, not
      # a value to pass through: philnewm.gnome builds its system-wide dconf
      # defaults with `[per-extension dconf dicts] | combine` and templates
      # `| dictsort` over the result, which only works as a mapping. No dicts
      # at all is `{}`; exactly one is returned untouched.
      def self.combine(terms : Array(JSON::Any), recursive : Bool, list_merge : String) : JSON::Any
        dictionaries = [] of JSON::Any
        terms.each { |term| collect_combine_terms(term, dictionaries) }
        return JSON::Any.new({} of String => JSON::Any) if dictionaries.empty?
        return dictionaries[0] if dictionaries.size == 1

        validate_combine_merge(dictionaries, list_merge)
        merged = dictionaries[0].as_h.dup
        dictionaries[1..].each do |dictionary|
          merge_into(merged, dictionary.as_h, recursive, list_merge)
        end
        JSON::Any.new(merged)
      end

      # One level of `flatten(..., levels=1)`, shared by every term: a
      # sequence contributes its elements (a Mapping is not a Sequence to
      # Python's is_sequence, so a dict stays whole) and flatten() drops the
      # null spellings on the way down.
      private def self.collect_combine_terms(term : JSON::Any, into : Array(JSON::Any)) : Nil
        case raw = term.raw
        when Array
          raw.each { |element| into << element unless combine_null_term?(element) }
        else
          into << term unless combine_null_term?(term)
        end
      end

      private def self.combine_null_term?(term : JSON::Any) : Bool
        term.raw.nil? || term.as_s? == "None" || term.as_s? == "null"
      end

      private def self.merge_into(merged : Hash(String, JSON::Any), other : Hash(String, JSON::Any),
                                  recursive : Bool, list_merge : String) : Nil
        other.each do |key, value|
          existing = merged[key]?
          if recursive && existing && existing.as_h? && value.as_h?
            merged[key] = combine_merge(existing, value, list_merge)
          elsif list_merge != "replace" && existing && existing.as_a? && value.as_a?
            merged[key] = list_merge_values(existing, value, list_merge)
          else
            merged[key] = value
          end
        end
      end

      # The recursive half of combine: nested dicts always merge.
      def self.combine_merge(base : JSON::Any, other : JSON::Any, list_merge : String) : JSON::Any
        base_hash = base.as_h?
        other_hash = other.as_h?
        return other unless base_hash && other_hash
        merged = base_hash.dup
        merge_into(merged, other_hash, true, list_merge)
        JSON::Any.new(merged)
      end

      def self.list_merge_values(existing : JSON::Any, new : JSON::Any, mode : String) : JSON::Any
        base_list = existing.as_a
        other_list = new.as_a
        case mode
        when "keep"       then existing
        when "append"     then JSON::Any.new(base_list + other_list)
        when "prepend"    then JSON::Any.new(other_list + base_list)
        when "append_rp"  then JSON::Any.new(base_list.reject { |item| other_list.any? { |other| python_equal?(item, other) } } + other_list)
        when "prepend_rp" then JSON::Any.new(other_list + base_list.reject { |item| other_list.any? { |other| python_equal?(item, other) } })
        else                   new
        end
      end

      # Python's `==` on JSON-model values (used by set filters and
      # list_merge's append_rp/prepend_rp `item in other`): bools are ints
      # (True == 1), ints compare numerically with floats (1 == 1.0), and
      # lists/dicts compare structurally.
      private def self.python_equal?(a : JSON::Any, b : JSON::Any) : Bool # ameba:disable Metrics/CyclomaticComplexity
        case raw_a = a.raw
        when Nil
          b.raw.nil?
        when Bool
          case raw_b = b.raw
          when Bool    then raw_a == raw_b
          when Int64   then (raw_a ? 1_i64 : 0_i64) == raw_b
          when Float64 then (raw_a ? 1.0 : 0.0) == raw_b
          else              false
          end
        when Int64
          case raw_b = b.raw
          when Bool    then raw_a == (raw_b ? 1_i64 : 0_i64)
          when Int64   then raw_a == raw_b
          when Float64 then raw_a.to_f == raw_b
          else              false
          end
        when Float64
          case raw_b = b.raw
          when Bool    then raw_a == (raw_b ? 1.0 : 0.0)
          when Int64   then raw_a == raw_b.to_f
          when Float64 then raw_a == raw_b
          else              false
          end
        when String
          raw_b_str = b.as_s?
          raw_b_str.nil? ? false : raw_a == raw_b_str
        when Array
          raw_b_arr = b.as_a?
          return false if raw_b_arr.nil? || raw_a.size != raw_b_arr.size
          raw_a.each_with_index.all? { |item, index| python_equal?(item, raw_b_arr[index]) }
        when Hash
          raw_b_hash = b.as_h?
          return false if raw_b_hash.nil? || raw_a.size != raw_b_hash.size
          raw_a.all? do |key, item|
            other = raw_b_hash[key]?
            other.nil? ? false : python_equal?(item, other)
          end
        else
          a == b
        end
      end

      # merges dict items sharing the same `merge_key` value, first-seen order.
      #
      # Flattens one level exactly like community.general's own
      # lists_mergeby (its `for l in lists: extend(list) else append`):
      # the piped value with NO further list argument is itself a list OF
      # LISTS (claranet.mariadb's
      # `[mariadb_users, _mariadb_hosts_patch | d([])] |
      # community.general.lists_mergeby('name', ...)` - the single-term
      # branch takes terms[0] whole), while each element of a multi-list
      # call is normally already a dict item. A bare dict element (the
      # flat `list_of_dicts | lists_mergeby('k')` form) appends as one
      # item either way.
      def self.lists_mergeby(lists : Array(JSON::Any), merge_key_value : JSON::Any, recursive : Bool, list_merge : String) : JSON::Any
        list_count = lists_mergeby_list_count(lists)
        merge_key = lists_mergeby_merge_key(merge_key_value, list_count)
        validate_list_merge_pending = list_count > 1
        index = {} of String => JSON::Any
        key_values = {} of String => JSON::Any
        lists.each do |list|
          items = list.as_a? || next
          items.each do |item|
            if sublist = item.as_a?
              entries = sublist
            else
              entries = [item]
            end
            entries.each do |entry|
              hash = entry.as_h? || raise "Elements of list arguments for lists_mergeby must be dictionaries. #{PythonRepr.str(entry)} is <class '#{combine_type_name(entry)}'>"
              # community.general's list_mergeby merges only items carrying
              # the merge key; a keyless mapping is skipped.
              item_key = hash[merge_key]?
              next unless item_key
              # merge_hash validates list_merge on every keyed item, but the
              # single-list shortcut returns before list_mergeby ever runs.
              if validate_list_merge_pending
                validate_list_merge(list_merge)
                validate_list_merge_pending = false
              end
              key = item_key.to_json
              key_values[key] = item_key unless key_values.has_key?(key)
              if existing = index[key]?
                merged = existing.as_h.dup
                merge_into(merged, hash, recursive, list_merge)
                index[key] = JSON::Any.new(merged)
              else
                index[key] = entry
              end
            end
          end
        end
        JSON::Any.new(sort_mergeby_items(index, key_values))
      end

      # upstream checks the merge key is a str after flattening and after its
      # empty/single-list early returns, so those shapes never reach the check.
      private def self.lists_mergeby_merge_key(value : JSON::Any, list_count : Int32) : String
        if list_count > 1
          # A marked bigint string is the Python int it represents, so
          # upstream's isinstance(index, str) check rejects it.
          if (text = value.as_s?) && !Krikri.bigint_digits(text)
            return text
          end
          raise "First argument after the lists for community.general.lists_mergeby must be string. #{PythonRepr.str(value)} is <class '#{combine_type_name(value)}'>"
        end
        value.as_s? || py_str(value)
      end

      # Python's Sequence check for pre-index arguments: lists (and strings)
      # are Sequences; an int/bool/float/None/mapping is not, and a marked
      # bigint string is the integer it represents.
      private def self.lists_mergeby_sequence?(value : JSON::Any) : Bool
        return true if value.as_a?
        if text = value.as_s?
          return !Krikri.bigint_digits(text)
        end
        false
      end

      # Mirrors upstream's flatten (before its single-list shortcut): reject
      # a non-Sequence term with its exact wording, then count how many lists
      # the call will actually merge.
      private def self.lists_mergeby_list_count(terms : Array(JSON::Any)) : Int32
        count = 0
        terms.each do |sublist|
          unless lists_mergeby_sequence?(sublist)
            raise "All arguments before the argument index for community.general.lists_mergeby must be lists. #{PythonRepr.str(sublist)} is <class '#{combine_type_name(sublist)}'>"
          end
          if items = sublist.as_a?
            next if items.empty?
            if items.all? { |item| lists_mergeby_sequence?(item) }
              count += items.size
            else
              count += 1
            end
          elsif text = sublist.as_s?
            count += text.size unless Krikri.bigint_digits(text)
          end
        end
        count
      end

      # community.general's lists_mergeby ends with
      # `sorted(d.values(), key=itemgetter(index))`, so the merged items come
      # back ordered by merge-key value (strings byte-wise, numbers
      # numerically), not first-seen order. Python's sorted() is stable, so
      # equal keys keep first-seen order - the position tiebreak reproduces
      # that. Values that cannot be compared (other types, or a string/number
      # mix, which would be a TypeError upstream) leave first-seen order
      # unchanged rather than failing the whole task.
      private def self.sort_mergeby_items(index : Hash(String, JSON::Any), key_values : Hash(String, JSON::Any)) : Array(JSON::Any)
        ranked = key_values.map_with_index { |(key, value), position| {key, value, position} }
        raws = ranked.map(&.[1].raw)
        if raws.all?(String)
          ranked.sort_by! { |(_, value, position)| {value.as_s, position} }
        elsif raws.all? { |raw| raw.is_a?(Int64) || raw.is_a?(Float64) }
          ranked.sort_by! { |(_, value, position)| {number_of(value), position} }
        end
        ranked.map(&.[0]).map { |key| index[key] }
      end

      # `zip(*others)` / `zip_longest(*others, fillvalue=None)`.
      def self.zip(lists : Array(JSON::Any), longest : Bool, fillvalue : JSON::Any = JSON::Any.new(nil)) : JSON::Any
        arrays = lists.map { |list| iterable(list) }
        sizes = arrays.map(&.size)
        size = (longest ? sizes.max? : sizes.min?) || 0
        JSON::Any.new((0...size).map { |i| JSON::Any.new(arrays.map { |array| array[i]? || fillvalue }) })
      end

      # Python iteration of a filter argument: a list's items, a string's
      # characters, a dict's keys. A non-iterable scalar raises Python's
      # TypeError text ("'int' object is not iterable").
      def self.iterable(value : JSON::Any) : Array(JSON::Any)
        case raw = value.raw
        when Array then raw
        when String
          if Krikri.bigint_digits(raw)
            raise "'int' object is not iterable"
          end
          raw.chars.map { |char| JSON::Any.new(char.to_s) }
        when Hash         then dict_key_items(raw)
        when Nil          then raise "'NoneType' object is not iterable"
        when Bool         then raise "'bool' object is not iterable"
        when Int64, Int32 then raise "'int' object is not iterable"
        when Float64      then raise "'float' object is not iterable"
        else                   raise "'#{raw.class}' object is not iterable"
        end
      end

      # `product(*others, repeat=N)`: itertools.product, each row a list.
      # repeat repeats the entire pool; repeat=0 still yields one empty row.
      def self.product(lists : Array(JSON::Any), repeat : Int64 = 1_i64) : JSON::Any
        raise "repeat argument cannot be negative" if repeat < 0
        expanded = Array(JSON::Any).new
        repeat.times { lists.each { |list| expanded << list } }
        rows = expanded.reduce([[] of JSON::Any]) do |acc, list|
          items = iterable(list)
          acc.flat_map { |row| items.map { |item| row + [item] } }
        end
        JSON::Any.new(rows.map { |row| JSON::Any.new(row) })
      end

      # relpath(path, start='.') mirrors Python's os.path.relpath, which
      # rejects an empty path outright and resolves either side against the
      # cwd before comparing, so a relative path can climb out of an absolute
      # start (Crystal's Path#relative_to just returns self for mixed forms).
      def self.relpath(path : String, start : String = ".") : String
        raise "no path specified" if path.empty?
        path_parts = absolute_path_parts(path)
        start_parts = absolute_path_parts(start)
        shared = 0
        limit = Math.min(path_parts.size, start_parts.size)
        while shared < limit && path_parts[shared] == start_parts[shared]
          shared += 1
        end
        parts = Array(String).new(start_parts.size - shared, "..")
        path_parts.skip(shared).each { |part| parts << part }
        parts.empty? ? "." : parts.join("/")
      end

      private def self.absolute_path_parts(path : String) : Array(String)
        absolute = path.starts_with?('/') ? path : File.join(Dir.current, path)
        normpath(absolute).split('/').reject(&.empty?)
      end

      def self.log(value : JSON::Any, base : JSON::Any? = nil) : Float64
        if base && log_base_is_ten(base)
          return log_value(value, "log", base_ten: true)
        end
        value_log = log_value(value, "log")
        unless base
          return value_log
        end
        base_log = log_value(base, "log")
        raise "float division by zero" if base_log == 0.0
        value_log / base_log
      end

      private def self.log_base_is_ten(base : JSON::Any) : Bool
        case raw = base.raw
        when Int64   then raw == 10_i64
        when Float64 then raw == 10.0
        when String  then Krikri.bigint_digits(raw) == "10"
        else              false
        end
      end

      private def self.log_value(value : JSON::Any, function : String, base_ten : Bool = false) : Float64
        if digits = Krikri.bigint_digits(value)
          big = digits.to_big_i
          raise "math domain error" unless big > 0
          return bigint_log(big, base_ten)
        end
        num = real_number(value, function)
        # CPython's loghelper rejects only x <= 0; NaN passes both comparisons
        # and propagates through log/log10 (real 2.21.6: 'NaN' | from_json |
        # log -> NaN).
        raise "math domain error" unless num > 0.0 || num.nan?
        base_ten ? Math.log10(num) : Math.log(num)
      end

      # CPython's math.log/log10 accept ints too wide for a double through
      # loghelper's _PyLong_Frexp path (mantissa in [0.5, 1) and exponent),
      # while float(int) raises OverflowError past the rounding midpoint of
      # DBL_MAX (real 2.21.6: (10 ** 400) | log -> 921.0340371976182,
      # (10 ** 400) | log(10) -> 400.0).
      private def self.bigint_log(big : BigInt, base_ten : Bool) : Float64
        if float_overflow_bigint?(big)
          mantissa, exponent = bigint_frexp(big)
          if base_ten
            Math.log10(mantissa) + exponent.to_f * Math.log10(2.0)
          else
            Math.log(mantissa) + exponent.to_f * Math.log(2.0)
          end
        else
          float = big.to_f
          base_ten ? Math.log10(float) : Math.log(float)
        end
      end

      # _PyLong_Frexp rounds the top 53 bits to nearest with ties to even, so
      # the log result matches CPython's 1-ulp rounding rather than truncating.
      private def self.bigint_frexp(big : BigInt) : {Float64, Int32}
        bits = big.bit_length
        shift = bits - 53
        quotient = big >> shift
        remainder = big & ((BigInt.new(1) << shift) - 1)
        half = BigInt.new(1) << (shift - 1)
        if remainder > half || (remainder == half && quotient.odd?)
          quotient += 1
        end
        if quotient == (BigInt.new(1) << 53)
          return {0.5, bits + 1}
        end
        {quotient.to_f / (1_u64 << 53).to_f, bits}
      end

      private def self.float_overflow_bigint?(big : BigInt) : Bool
        limit = (BigInt.new(1) << 1024) - (BigInt.new(1) << 970) - 1
        big > limit || big < -limit
      end

      def self.pow(value : JSON::Any, exponent : JSON::Any) : Float64
        num = real_number(value, "pow")
        exp = real_number(exponent, "pow")
        return pow_non_finite(num, exp) unless num.finite? && exp.finite?

        result = num ** exp
        # CPython's math_pow only applies the libm range/domain checks to
        # finite**finite; non-finite operands return IEEE specials directly
        # (real 2.21.6: 2.0 | pow(inf) -> Infinity, -2.0 | pow(-inf) -> 0.0).
        if result.nan?
          raise "math domain error"
        elsif result.infinite?
          raise(num == 0.0 ? "math domain error" : "math range error")
        end
        result
      end

      private def self.pow_non_finite(num : Float64, exp : Float64) : Float64
        return exp == 0.0 ? 1.0 : num if num.nan?
        return num == 1.0 ? 1.0 : exp if exp.nan?
        num.infinite? ? pow_infinite_base(num, exp) : pow_infinite_exponent(num, exp)
      end

      private def self.pow_infinite_base(num : Float64, exp : Float64) : Float64
        if exp > 0.0
          odd_exponent?(exp) ? num : num.abs
        elsif exp == 0.0
          1.0
        else
          odd_exponent?(exp) ? Math.copysign(0.0, num) : 0.0
        end
      end

      private def self.pow_infinite_exponent(num : Float64, exp : Float64) : Float64
        if num.abs == 1.0
          1.0
        elsif exp > 0.0 && num.abs > 1.0
          exp
        elsif exp < 0.0 && num.abs < 1.0
          -exp
        else
          0.0
        end
      end

      private def self.odd_exponent?(exp : Float64) : Bool
        exp.finite? && exp.abs % 2.0 == 1.0
      end

      # Numeric coercion for list_mergeby's sorting key (numbers stay
      # numeric; other values fall back to the default).
      private def self.number_of(value : JSON::Any, default : Float64 = 0.0) : Float64
        case raw = value.raw
        when Int64, Float64 then raw.to_f
        when String         then raw.to_f? || default
        else                     default
        end
      end

      private def self.real_number(value : JSON::Any, function : String) : Float64
        case raw = value.raw
        when Int64   then raw.to_f
        when Float64 then raw
        when Bool    then raw ? 1.0 : 0.0
        when String
          if digits = Krikri.bigint_digits(raw)
            big = digits.to_big_i
            raise "int too large to convert to float" if float_overflow_bigint?(big)
            big.to_f
          else
            raise "#{function}() can only be used on numbers: must be real number, not str"
          end
        when Nil
          raise "#{function}() can only be used on numbers: must be real number, not NoneType"
        when Array
          raise "#{function}() can only be used on numbers: must be real number, not _AnsibleLazyTemplateList"
        when Hash
          raise "#{function}() can only be used on numbers: must be real number, not _AnsibleLazyTemplateDict"
        else
          raise "#{function}() can only be used on numbers: must be real number, not #{raw.class}"
        end
      end

      # `combinations(n)` / `permutations(n=len)`: itertools order.
      def self.combinations(items : Array(JSON::Any), n : Int32) : Array(Array(JSON::Any))
        raise "r must be non-negative" if n < 0
        return [[] of JSON::Any] if n == 0
        return [] of Array(JSON::Any) if n > items.size || items.empty?
        head = items.first
        tail = items[1..]
        combinations(tail, n - 1).map { |combo| [head] + combo } + combinations(tail, n)
      end

      def self.permutations(items : Array(JSON::Any), n : Int32) : Array(Array(JSON::Any))
        raise "r must be non-negative" if n < 0
        return [[] of JSON::Any] if n == 0
        return [] of Array(JSON::Any) if n > items.size || items.empty?
        result = [] of Array(JSON::Any)
        items.each_with_index do |item, i|
          rest = items[0...i] + items[(i + 1)..]
          permutations(rest, n - 1).each { |perm| result << ([item] + perm) }
        end
        result
      end

      # `rekey_on_member(member, duplicates='error')`: list of dicts (or a
      # dict, whose VALUES are iterated) to a dict keyed by each item's
      # `member` value. Real builds a Python dict, so a non-string member
      # keeps its native key type (int 1 stays 1, distinct from "1"); the
      # string-keyed JSON model carries that type in the engine's marked-key
      # encoding, which its key decode/format paths undo. A list/dict member
      # is unhashable: Python's dict assignment raises TypeError naming the
      # lazy template container (verified vs 2.21.6, issue #3696). Validation
      # and error wording match ansible-core's mathstuff.rekey_on_member.
      # A rekey_on_member failure. Only a missing member key carries the
      # offending item (ansible raises it with `obj=item`, so Display chains an
      # Origin <unknown> record holding that item's str()); the other failures
      # stay inline on the plugin wrapper line (issue #3606).
      class RekeyOnMemberError < Exception
        getter detail : String
        getter offending_item : JSON::Any?

        def initialize(@detail : String, @offending_item : JSON::Any? = nil)
          super(@detail)
        end
      end

      def self.rekey_on_member(value : JSON::Any, member : String, duplicates : String = "error") : JSON::Any
        unless duplicates == "error" || duplicates == "overwrite"
          raise RekeyOnMemberError.new("duplicates parameter to rekey_on_member has unknown value #{PythonRepr.string(duplicates)}")
        end
        items = if hash = value.as_h?
                  hash.values
                elsif list = value.as_a?
                  list
                else
                  raise RekeyOnMemberError.new("Type is not a valid list, set, or dict")
                end
        result = {} of String => JSON::Any
        seen = {} of String => String
        items.each do |item|
          hash = item.as_h? || raise RekeyOnMemberError.new("List item is not a valid dict")
          unless hash.has_key?(member)
            raise RekeyOnMemberError.new("Key #{PythonRepr.string(member)} was not found.", item)
          end
          key = hash[member]
          key_text = json_native_key(key)
          equality = python_key_equality_token(key)
          if stored = seen[equality]?
            if duplicates == "error"
              raise RekeyOnMemberError.new("Key #{python_repr_value(key)} is not unique, cannot convert to dict.")
            end
            # Python dict assignment onto an equal key updates the value but
            # keeps the first key object.
            result[stored] = item
          else
            seen[equality] = key_text
            result[key_text] = item
          end
        end
        JSON::Any.new(result)
      end

      # Python repr() of a scalar key for rekey_on_member's duplicate error.
      private def self.python_repr_value(value : JSON::Any) : String
        case raw = value.raw
        when String
          if info = Krikri.temporal_wire_info(raw)
            info[:py_repr]
          else
            PythonRepr.string(raw)
          end
        when Nil         then "None"
        when Bool        then raw ? "True" : "False"
        when Int64       then raw.to_s
        when Float64     then raw.to_s
        when Array, Hash then value.to_json
        else                  raw.to_s
        end
      end

      # CPython dict equality for a member key: bool, int and integral float
      # keys collide numerically (True == 1 == 1.0, False == 0 == 0.0), so
      # rekey_on_member must see them as one key even though the marked-key
      # encoding keeps their native types distinct on output.
      private def self.python_key_equality_token(key : JSON::Any) : String
        case raw = key.raw
        when Bool
          "#{Krikri::KEY_MARKER}#{raw ? 1 : 0}"
        when Int64
          "#{Krikri::KEY_MARKER}#{raw}"
        when Float64
          if raw == raw.trunc && raw.abs <= Int64::MAX.to_f
            "#{Krikri::KEY_MARKER}#{raw.trunc.to_i64}"
          else
            "#{Krikri::KEY_MARKER}f:#{raw}"
          end
        else
          "s:#{json_native_key(key)}"
        end
      end

      # The marked-key encoding (KrikriJinja::KEY_MARKER) for a JSON key
      # value, so the last write above keeps the key's Python type. Mirrors
      # KrikriJinja.dict_key, which lives in the shard this file does not
      # link.
      private def self.json_native_key(key : JSON::Any) : String
        case raw = key.raw
        when String then raw
        when Int64  then "#{Krikri::KEY_MARKER}i:#{raw}"
        when Bool   then "#{Krikri::KEY_MARKER}b:#{raw}"
        when Nil    then "#{Krikri::KEY_MARKER}n"
        when Float64
          if raw == raw.trunc && raw.abs <= Int64::MAX.to_f
            "#{Krikri::KEY_MARKER}i:#{raw.trunc.to_i64}"
          else
            "#{Krikri::KEY_MARKER}f:#{raw}"
          end
        when Array
          raise RekeyOnMemberError.new("unhashable type: '_AnsibleLazyTemplateList'")
        when Hash
          raise RekeyOnMemberError.new("unhashable type: '_AnsibleLazyTemplateDict'")
        else raw.to_json
        end
      end

      # `from_yaml_all`: every document of a multi-document YAML string.
      # yaml.safe_load_all is a real stream parse, so an explicit empty
      # document (`---`) is a None entry and `...` document ends do not
      # strand their marker; splitting on `---` lost both. A
      # BIGINT_SENTINEL_PREFIX-marked bigint is an int, not YAML text:
      # ansible returns it untouched (see the krikri-jinja registration).
      def self.from_yaml_all(value : JSON::Any) : JSON::Any
        text = value.raw.as?(String)
        return value if text.nil? || Krikri.bigint_digits(text)
        documents = begin
          Krikri::YamlUserData.parse_all(text)
        rescue ex : YAML::Error
          raise pyyaml_error_message(ex)
        end
        JSON::Any.new(documents.map { |doc| Krikri::BigJson.parse(doc.to_json) })
      end

      # Raised by the version-comparison cores below for everything
      # ansible-core wraps as `Version comparison failed: <inner>` - the
      # message carries the INNER text only; each caller prefixes it and
      # wraps it in its own error type (TestPluginError on the `when:`
      # side, KrikriJinja::TemplateError on the template-file side).
      class VersionCompareError < Exception; end

      # distutils LooseVersion.parse splits with re.split(r'(\d+ | [a-z]+ |
      # \.)', vstring, flags=re.VERBOSE) and keeps every non-empty piece
      # except literal dots, so an unmatched span - whitespace, newline,
      # uppercase, punctuation, control characters - is a string component
      # too. Keeping it matters: real ansible raises the str/int TypeError as
      # soon as such a component meets an int, instead of dropping it and
      # evaluating the comparison anyway (issue #3556).
      def self.loose_version_components(s : String) : Array(Int64 | String)
        s.split(/(\d+|[a-z]+|\.)/)
          .reject { |part| part.empty? || part == "." }
          .map { |part| part.to_i64? || part }
      end

      # distutils LooseVersion comparison: prefix-exhausted list is less,
      # first int-vs-str mismatch is Python's TypeError text (always '<' -
      # list ordering bottoms out in __lt__ regardless of the operator).
      def self.loose_version_cmp(a : String, b : String) : Int32
        compare_version_component_lists(loose_version_components(a), loose_version_components(b))
      end

      # The ordering of two LooseVersion component lists - used by both
      # loose_version_cmp and version_sort (whose sorted(value,
      # key=LooseVersion, reverse=reverse) parses components the same way,
      # issue #3012): prefix-exhausted list is less, first int-vs-str
      # mismatch is Python's TypeError text (always '<' - list ordering
      # bottoms out in __lt__ regardless of the operator).
      private def self.compare_version_component_lists(a : Array(Int64 | String), b : Array(Int64 | String)) : Int32
        [a.size, b.size].max.times do |i|
          x = a[i]?
          y = b[i]?
          return -1 if x.nil?
          return 1 if y.nil?
          x_int = x.is_a?(Int64)
          y_int = y.is_a?(Int64)
          cmp = if x_int == y_int
                  x_int ? (x.as(Int64) <=> y.as(Int64)) : (x.as(String) <=> y.as(String))
                else
                  raise VersionCompareError.new(
                    "'<' not supported between instances of '#{x_int ? "int" : "str"}' and '#{y_int ? "int" : "str"}'")
                end
          return cmp unless cmp == 0
        end
        0
      end

      private def self.sorted_operand_type_name(value : JSON::Any) : String
        case value.raw
        when Nil     then "NoneType"
        when Bool    then "bool"
        when Int64   then "int"
        when Float64 then "float"
        when Array   then "list"
        when Hash    then "dict"
        else              "str"
        end
      end

      def self.version_sort(value : JSON::Any, reverse : Bool = false) : JSON::Any
        items = case raw = value.raw
                when Array  then raw
                when String then raw.chars.map { |char| JSON::Any.new(char.to_s) }
                when Hash   then raw.keys.map { |key| JSON::Any.new(key) }
                else
                  raise "'#{sorted_operand_type_name(value)}' object is not iterable"
                end
        keyed = items.map_with_index do |item, index|
          text = item.as_s?
          raise "expected string or bytes-like object, got '#{sorted_operand_type_name(item)}'" unless text
          {item, loose_version_components(text), index}
        end
        keyed.sort! do |left, right|
          comparison = compare_version_component_lists(left[1], right[1])
          comparison = -comparison if reverse
          comparison == 0 ? left[2] <=> right[2] : comparison
        end
        JSON::Any.new(keyed.map(&.[0]))
      end

      # distutils StrictVersion (ansible's `strict=True` /
      # `version_type='strict'`): two or three numeric components, patch
      # defaulting to 0 ('0.4' == '0.4.0' - the difference from Loose,
      # which compares a shorter prefix as LESS), plus an optional
      # pre-release tag of 'a'/'b' + number that sorts BEFORE the same
      # version without one ('1.0b1' < '1.0'). Only lowercase a/b are
      # legal tags ('1.0rc1' is invalid), and anything not matching the
      # shape fails the task with real's ValueError text. Python's `$`
      # accepts a single trailing newline, so `'1.0\n'` parses in real.
      STRICT_VERSION_RE = /\A(\d+)\.(\d+)(?:\.(\d+))?(?:([ab])(\d+))?$/

      def self.strict_version_cmp(a : String, b : String) : Int32 # ameba:disable Metrics/CyclomaticComplexity
        parse_strict = ->(s : String) do
          m = s.match(STRICT_VERSION_RE)
          raise VersionCompareError.new("invalid version number '#{s}'") unless m
          nums = {m[1].to_i64, m[2].to_i64, m[3]?.try(&.to_i64) || 0i64}
          pre = m[4]? ? ({m[4], m[5]?.try(&.to_i64) || 0i64}) : nil
          {nums, pre}
        end
        a_nums, a_pre = parse_strict.call(a)
        b_nums, b_pre = parse_strict.call(b)
        return a_nums <=> b_nums if a_nums != b_nums
        return 0 if a_pre.nil? && b_pre.nil?
        return -1 if a_pre && !b_pre
        return 1 if !a_pre && b_pre
        return 0 if a_pre == b_pre
        if apre = a_pre
          if bpre = b_pre
            return apre <=> bpre
          end
        end
        0
      end

      # ansible.utils.version.SemanticVersion (version_type='semver' /
      # 'semantic'): semver.org's grammar - exactly three numeric
      # components, optional dot-separated pre-release identifiers after
      # '-' (numeric identifiers sort BEFORE alphanumeric ones, numbers
      # by value, letters lexicographically, a shorter identifier list is
      # LESS), optional '+' build metadata that comparison ignores.
      # '1.2' is invalid under semver (real: "invalid semantic version
      # '1.2'").
      # Note: Crystal interpolates a Regex literal into another as
      # (?-imsx:...) - NON-capturing - so the three core components get
      # explicit capture groups here rather than relying on interpolation
      # numbering (the interpolated variant silently renumbered every
      # group, making m[1] the prerelease text). As with StrictVersion above,
      # Python's `$` lets one trailing newline through (`'1.2.3\n'` parses).
      SEMVER_RE = /\A((?:0|[1-9]\d*))\.((?:0|[1-9]\d*))\.((?:0|[1-9]\d*))(?:-((?:(?:0|[1-9]\d*)|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:(?:0|[1-9]\d*)|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$/

      def self.semver_cmp(a : String, b : String) : Int32 # ameba:disable Metrics/CyclomaticComplexity
        parse_semver = ->(s : String) do
          m = s.match(SEMVER_RE)
          raise VersionCompareError.new("invalid semantic version '#{s}'") unless m
          core = {m[1].to_i64, m[2].to_i64, m[3].to_i64}
          pre = m[4]?.try do |pre_text|
            pre_text.split('.').map do |ident|
              ident.matches?(/\A\d+\z/) ? (ident.to_i64.as(Int64 | String)) : ident
            end
          end
          {core, pre}
        end
        a_core, a_pre = parse_semver.call(a)
        b_core, b_pre = parse_semver.call(b)
        return a_core <=> b_core if a_core != b_core
        return 0 if !a_pre && !b_pre
        return -1 if a_pre && !b_pre
        return 1 if !a_pre && b_pre
        apre = a_pre.as(Array(Int64 | String))
        bpre = b_pre.as(Array(Int64 | String))
        [apre.size, bpre.size].max.times do |i|
          x = apre[i]?
          y = bpre[i]?
          return -1 if x.nil?
          return 1 if y.nil?
          x_num = x.is_a?(Int64)
          y_num = y.is_a?(Int64)
          # _Numeric < _Alpha (semver's "numeric identifiers always have
          # lower precedence than non-numeric identifiers"); same-kind
          # pairs compare naturally.
          cmp = if x_num && y_num
                  x.as(Int64) <=> y.as(Int64)
                elsif !x_num && !y_num
                  x.as(String) <=> y.as(String)
                else
                  x_num ? -1 : 1
                end
          return cmp unless cmp == 0
        end
        0
      end

      # PEP-440 normalized comparison - `version_type='pep440'` (packaging's
      # Version class). Grammar is packaging's VERSION_PATTERN, compiled
      # as one regex: optional `v` prefix, optional epoch (`N!`),
      # dot-separated numeric release, optional pre tag (spellings
      # alpha/a, beta/b, c/pre/preview/rc all normalize to the ranks
      # a/b/rc below), optional post tag (post/rev/r - and a bare
      # numeric suffix `1.0-1` counts as `1.0.post1`), optional dev tag,
      # and an optional `+local` body. Surrounding whitespace is accepted
      # by the pattern itself (case-insensitive, so `1.0RC1` works);
      # leading/trailing dots are invalid, as in packaging.Version.
      # Ordering is
      # packaging's _cmpkey, which is NOT the loose prefix-exhaustion
      # scan: release segments pad with zeros (1.0 == 1 == 1.0.0.0), and
      # every tag slot carries a sentinel - a dev-only release sits in
      # the pre slot's NegativeInfinity (1.0.dev1 < 1.0rc1 < 1.0, with
      # 1.0 a release WITHOUT a pre in the slot's Infinity), a missing
      # post sits below every post number, a missing dev above every
      # dev number, missing local below any local body, and within a
      # local an alpha identifier sorts below a numeric one (packaging
      # encodes numeric ids as (n, "") and alpha ids as (-inf, text)).
      # Tags take part in equality: 2.0.post1 is NOT == 2.0. Invalid
      # input raises `Invalid version: '<operand>'` through the shared
      # VersionCompareError channel, so both evaluator copies' existing
      # "Version comparison failed:" framing wraps it unchanged.
      PEP440_PRE_RANK = {"alpha" => 0, "a" => 0, "beta" => 1, "b" => 1,
                         "c" => 2, "rc" => 2, "pre" => 2, "preview" => 2}

      PEP440_VERSION_RE = /\A\s*v?(?:(?:(?<epoch>[0-9]+)!)?(?<release>[0-9]+(?:\.[0-9]+)*)(?<pre>[-_.]?(?<pre_l>alpha|a|beta|b|preview|pre|c|rc)[-_.]?(?<pre_n>[0-9]+)?)?(?<post>(?:-(?<post_n1>[0-9]+))|(?:[-_.]?(?<post_l>post|rev|r)[-_.]?(?<post_n2>[0-9]+)?))?(?<dev>[-_.]?(?<dev_l>dev)[-_.]?(?<dev_n>[0-9]+)?)?)?(?:\+(?<local>[a-z0-9]+(?:[-_.][a-z0-9]+)*))?\s*\z/i

      private struct Pep440Parsed
        getter epoch : Int64
        getter release : Array(Int64)
        getter pre : {Int32, Int64}?
        getter post : Int64?
        getter dev : Int64?
        getter local : Array({Int64, String})?

        def initialize(@epoch : Int64, @release : Array(Int64), @pre : {Int32, Int64}?,
                       @post : Int64?, @dev : Int64?, @local : Array({Int64, String})?)
        end
      end

      private def self.pep440_num(text : String?) : Int64
        text.try(&.to_i64?) || 0i64
      end

      def self.pep440_cmp(a : String, b : String) : Int32
        pep440_key_cmp(pep440_parse(a), pep440_parse(b))
      end

      private def self.pep440_parse(s : String) : Pep440Parsed
        parsed = PEP440_VERSION_RE.match(s)
        raise VersionCompareError.new("Invalid version: '#{s}'") unless parsed
        pre = nil
        if letter = parsed["pre_l"]?
          pre = {PEP440_PRE_RANK[letter.downcase], pep440_num(parsed["pre_n"]?)}
        end
        post = nil
        if n1 = parsed["post_n1"]?
          post = pep440_num(n1)
        elsif parsed["post_l"]?
          post = pep440_num(parsed["post_n2"]?)
        end
        dev = parsed["dev_l"]? ? pep440_num(parsed["dev_n"]?) : nil
        local = nil
        if loc = parsed["local"]?
          # Numeric ids encode as (n, ""), alpha ids as (-1, text) - the
          # -1 head makes every alpha id order below every numeric one,
          # mirroring packaging's (n, "") / (-inf, text) cmpkey encoding.
          local = loc.downcase.split(/[-_.]/).map { |seg| seg.matches?(/\A\d+\z/) ? {pep440_num(seg), ""} : {-1i64, seg} }
        end
        release = parsed["release"].split('.').map { |seg| pep440_num(seg) }
        Pep440Parsed.new(pep440_num(parsed["epoch"]?), release, pre, post, dev, local)
      end

      # Sentinel-tag slot compare: tag 0 = the slot's NegativeInfinity
      # (lowest), tag 1 = a real value carried in the two nums, tag 2 =
      # the slot's Infinity (highest). Sentinel tags never consult nums.
      private def self.pep440_slot_cmp(a_tag : Int64, a_num : Int64, a_num2 : Int64,
                                       b_tag : Int64, b_num : Int64, b_num2 : Int64) : Int32
        cmp = a_tag <=> b_tag
        return cmp unless cmp == 0
        return 0 unless a_tag == 1
        cmp = a_num <=> b_num
        return cmp unless cmp == 0
        a_num2 <=> b_num2
      end

      private def self.pep440_key_cmp(x : Pep440Parsed, y : Pep440Parsed) : Int32 # ameba:disable Metrics/CyclomaticComplexity
        cmp = x.epoch <=> y.epoch
        return cmp unless cmp == 0

        # Release: pad the shorter segment list with zeros; a longer
        # non-zero tail wins, all-zero tails were padding and lose.
        [x.release.size, y.release.size].max.times do |i|
          x_seg = i < x.release.size ? x.release[i] : 0i64
          y_seg = i < y.release.size ? y.release[i] : 0i64
          cmp = x_seg <=> y_seg
          return cmp unless cmp == 0
        end

        # Pre slot: a release whose only tag is dev (no pre, no post) is
        # the slot's NegativeInfinity; any other release without a pre
        # is the slot's Infinity.
        x_pre = x.pre
        y_pre = y.pre
        x_pre_slot = if x_pre
                       {1i64, x_pre[0].to_i64, x_pre[1]}
                     elsif x.post.nil? && x.dev
                       {0i64, 0i64, 0i64}
                     else
                       {2i64, 0i64, 0i64}
                     end
        y_pre_slot = if y_pre
                       {1i64, y_pre[0].to_i64, y_pre[1]}
                     elsif y.post.nil? && y.dev
                       {0i64, 0i64, 0i64}
                     else
                       {2i64, 0i64, 0i64}
                     end
        cmp = pep440_slot_cmp(x_pre_slot[0], x_pre_slot[1], x_pre_slot[2],
          y_pre_slot[0], y_pre_slot[1], y_pre_slot[2])
        return cmp unless cmp == 0

        # Post slot: a missing post is below every post number.
        cmp = pep440_slot_cmp(
          x.post.nil? ? 0i64 : 1i64, x.post || 0i64, 0i64,
          y.post.nil? ? 0i64 : 1i64, y.post || 0i64, 0i64)
        return cmp unless cmp == 0

        # Dev slot: a missing dev is above every dev number.
        cmp = pep440_slot_cmp(
          x.dev.nil? ? 2i64 : 1i64, x.dev || 0i64, 0i64,
          y.dev.nil? ? 2i64 : 1i64, y.dev || 0i64, 0i64)
        return cmp unless cmp == 0

        # Local slot: a missing local is below any local body; otherwise
        # ids compare pairwise (the (-1, text) alpha encoding already
        # orders alpha below numeric), with a shorter list as the prefix
        # on ties.
        cmp = (x.local.nil? ? 0i64 : 1i64) <=> (y.local.nil? ? 0i64 : 1i64)
        return cmp unless cmp == 0
        x_local = x.local
        y_local = y.local
        return 0 unless x_local && y_local
        [x_local.size, y_local.size].max.times do |i|
          x_id = x_local[i]?
          y_id = y_local[i]?
          return -1 if x_id.nil?
          return 1 if y_id.nil?
          cmp = x_id <=> y_id
          return cmp unless cmp == 0
        end
        0
      end
    end
  end
end
