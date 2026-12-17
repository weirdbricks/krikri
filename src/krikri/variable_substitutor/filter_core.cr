require "json"
require "../attribute_miss_wording"
require "../bigint_json"
require "../param_sentinels"
require "../py_dump"
require "../py_json"
require "../python_re_error"
require "../py_set"
require "uri"
require "../plugin_helpers/crypt_hash"
require "openssl/digest"
require "uuid"
require "yaml"
require "base64"

module Krikri
  module VariableSubstitutor
    # Shared pure implementations for the string/path/filter family that
    # used to exist as TWO independently-maintained copies - one on
    # Crinja::Value (jinja_filters.cr, the `{%`/`{#` block-tag evaluator)
    # and one on JSON::Any (variable_substitutor/filter_engine.cr, the
    # hand-rolled `{{ }}` evaluator). Same drift class this project has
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

      def self.cached_regex(pattern : String, options : Regex::Options = Regex::Options::None) : Regex
        key = {pattern, options}
        cached = @@compiled_regex_cache[key]?
        return cached if cached

        regex = begin
          Regex.new(pattern, options)
        rescue ex : Regex::Error | ArgumentError
          # Crystal's PCRE wording is what a user sees in a filter failure;
          # real reports Python re.error's own text (issue #2773).
          raw = ex.message || "invalid regular expression"
          raise Krikri::PythonReError.message(pattern, raw) || raw
        end
        @@compiled_regex_cache.clear if @@compiled_regex_cache.size >= REGEX_CACHE_MAX_ENTRIES
        @@compiled_regex_cache[key] = regex
      end

      # regex_replace(pattern, replacement='') - Python re.sub semantics:
      # every match replaced, with *replacement* expanded as Python's own
      # replacement TEMPLATE (see expand_replacement_escape): `\1`-style
      # backreferences AND `\g<name>` named ones, both substituted from the
      # matched capture groups (a non-participating group renders as
      # empty). This is the hand-rolled evaluator's implementation - the
      # Crinja copy used Crystal's native gsub(pattern, replacement)
      # backref expansion, which differs in corner cases (missing-group and
      # multi-digit handling); one implementation now, so both evaluators
      # answer identically.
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
        remaining = count
        subs = 0
        output = s.gsub(cached_regex(pattern, options)) do |matched, mat|
          if count == 0 || remaining > 0
            remaining -= 1 unless count == 0
            subs += 1
            expand_replacement(replacement, mat)
          else
            matched
          end
        end
        if mandatory_count != 0 && mandatory_count != subs
          raise "'#{pattern}' should match #{mandatory_count} times, but matches #{count} times in '#{s}'"
        end
        output
      end

      # Python's re.sub replacement template, which is what Ansible hands to
      # re.sub: `\g<name>`/`\g<number>` references, `\1`-`\99` indices (two
      # digits read greedily, so `\20` is group 20, never group 2 then a
      # literal '0'), and `\\` for a literal backslash. rhel9_stig parses
      # /etc/passwd by mapping 'regex_replace' over every line with a
      # `uid: \g<uid>` template and then 'from_yaml' - with the named refs
      # left unexpanded every field stayed the literal `\g<uid>` text, so its
      # `item.uid < min_int_uid | int` guard compared a string with an int
      # and failed the play (round29939660).
      private def self.expand_replacement(replacement : String, mat : Regex::MatchData) : String
        result = String::Builder.new
        chars = replacement.chars
        index = 0
        while index < chars.size
          if chars[index] != '\\' || index + 1 >= chars.size
            result << chars[index]
            index += 1
          else
            index += expand_replacement_escape(result, chars, index, mat)
          end
        end
        result.to_s
      end

      # One escape of a re.sub replacement template, whose backslash sits at
      # *index*: appends what it stands for and returns what it consumed.
      # Anything that is not a group reference or `\\` keeps its backslash
      # as literal text.
      private def self.expand_replacement_escape(result : String::Builder, chars : Array(Char), index : Int32, mat : Regex::MatchData) : Int32
        escape = chars[index + 1]
        if escape == '\\'
          result << '\\'
          return 2
        end
        if escape == 'g' && (close = closing_angle(chars, index + 2))
          name = chars[(index + 3)...close].join
          result << group_text(mat, name) unless name.empty?
          return close + 1 - index
        end
        if escape.ascii_number?
          digits = escape.to_s
          if (second = chars[index + 2]?).try(&.ascii_number?)
            digits += second.to_s
          end
          result << group_text(mat, digits)
          return 1 + digits.size
        end
        result << '\\' << escape
        2
      end

      # The index of the '>' closing a `\g<name>` whose '<' sits at *open*,
      # or nil when this is not one.
      private def self.closing_angle(chars : Array(Char), open : Int32) : Int32?
        return nil unless chars[open]? == '<'
        cursor = open + 1
        while cursor < chars.size
          return cursor if chars[cursor] == '>'
          cursor += 1
        end
        nil
      end

      # A re.sub group reference's text: a number (negative counts from the
      # last group, as Python allows) or a group name, with a group the
      # pattern lacks - or that did not participate - rendering as empty.
      private def self.group_text(mat : Regex::MatchData, ref : String) : String
        unless ref.matches?(/\A-?\d+\z/)
          return mat[ref]? || ""
        end
        group = ref.to_i
        group += mat.size if group.negative?
        mat[group]? || ""
      end

      # regex_escape(re_type='python') - escapes regex special characters
      # so the value can be embedded literally into a larger pattern.
      def self.regex_escape(s : String) : String
        Regex.escape(s)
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
      # match.group() -> None), NOT an empty string. No group refs (or the
      # tolerated single empty one) means "no group reference" -> the whole
      # match. *options* carries the multiline/ignorecase kwargs
      # Ansible's regex_search accepts.
      def self.regex_search(s : String, pattern : String, group_refs : Array(String) = [] of String, options : Regex::Options = Regex::Options::None) : String | Array(String?) | Nil
        match = s.match(cached_regex(pattern, options))
        return nil unless match
        return match[0] if group_refs.empty? || (group_refs.size == 1 && group_refs.first.empty?)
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
      # (relative stays relative).
      def self.normpath(path : String) : String
        return "." if path.empty?
        absolute = path.starts_with?('/')
        parts = path.split('/').reject { |pth| pth.empty? || pth == "." }

        result = [] of String
        parts.each do |part|
          merge_norm_part(result, part, absolute)
        end

        joined = result.join("/")
        absolute ? "/#{joined}" : (joined.empty? ? "." : joined)
      end

      # realpath() - ansible's realpath is os.path.realpath, which is
      # NON-strict: only the part of the path that exists is resolved (and
      # its symlinks followed), while a missing tail is appended lexically.
      # Crystal's File.realpath refuses a missing final component, so the
      # existing prefix is resolved here and the rest walked normpath-style.
      def self.realpath(path : String) : String
        return Dir.current if path.empty?
        absolute = path.starts_with?('/') ? path : File.join(Dir.current, path)
        parts = absolute.split('/').reject(&.empty?)
        residual = [] of String

        until parts.empty?
          candidate = "/#{parts.join("/")}"
          if File.exists?(candidate)
            resolved = File.realpath(candidate)
            residual.each { |part| resolved = realpath_step(resolved, part) }
            return resolved
          end
          residual.unshift(parts.pop)
        end

        resolved = "/"
        residual.each { |part| resolved = realpath_step(resolved, part) }
        resolved
      end

      # One lexical step for a path component that does not exist yet (the
      # non-strict realpath tail): `.` stays put, `..` climbs, anything else
      # appends.
      private def self.realpath_step(resolved : String, part : String) : String
        case part
        when "."  then resolved
        when ".." then File.dirname(resolved)
        else           File.join(resolved, part)
        end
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

      def self.basename(s : String) : String
        File.basename(s)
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

      # splitext() - mirrors Python's os.path.splitext: {root, ext} with
      # ext including the leading '.' (empty string if no extension).
      def self.splitext(s : String) : {String, String}
        ext = File.extname(s)
        root = ext.empty? ? s : s[0, s.size - ext.size]
        {root, ext}
      end

      # Python's str.split(sep, maxsplit). A nil separator is the no-arg
      # split: runs of whitespace delimit fields and leading/trailing
      # whitespace never produces an empty field. An explicit separator is
      # literal, so empty fields survive; an empty separator raises
      # Python's ValueError text, and a non-negative maxsplit keeps the
      # remainder - trailing whitespace and all - as the final field.
      SPLIT_WHITESPACE = /[ \t\n\r\f\v]+/

      def self.split_string(text : String, separator : String?, maxsplit : Int64 = -1_i64) : Array(String)
        unless separator
          parts = [] of String
          offset = 0
          size = text.size
          if leading = SPLIT_WHITESPACE.match(text)
            offset = leading.end(0) if leading.begin(0) == 0
          end
          while offset < size
            if maxsplit >= 0 && parts.size.to_i64 >= maxsplit
              parts << text[offset..]
              break
            end
            if run = SPLIT_WHITESPACE.match(text, offset)
              parts << text[offset...run.begin(0)]
              offset = run.end(0)
            else
              parts << text[offset..]
              break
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
      URLSPLIT_KEYS = %w(fragment hostname netloc password path port query scheme username)

      def self.urlsplit(text : String, component : String? = nil, alias_name : String = "urlsplit") : JSON::Any
        scheme, rest = split_url_scheme(text)
        netloc, rest = split_url_netloc(rest)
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

      # The SplitResult._hostinfo/#username/#password reads over one
      # netloc: userinfo is everything before the LAST '@', the host and port
      # split on the FIRST ':' (or after ']' for a bracketed IPv6 host), and
      # an empty host is None.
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
        {host.empty? ? nil : host.downcase, port, username, password}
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

        port = text.to_i64? ||
               raise ArgumentError.new("Port could not be cast to integer value as '#{text}'")
        unless 0_i64 <= port <= 65_535_i64
          raise ArgumentError.new("Port out of range 0-65535")
        end
        port
      end

      # commonpath() - mirrors Python's os.path.commonpath: the longest
      # shared leading sequence of path SEGMENTS (not a naive character
      # prefix) across every path in *paths*.
      def self.commonpath(paths : Array(String)) : String
        return "" if paths.empty?
        segments = paths.map { |pth| pth.split('/').reject(&.empty?) }
        first = segments.first
        common = first.each_with_index.take_while { |seg, i| segments.all? { |str| str[i]? == seg } }.map(&.[0])
        prefix = paths.first.starts_with?('/') ? "/" : ""
        "#{prefix}#{common.join("/")}"
      end

      # path_join(list) - joins path components with os.path.join
      # semantics (an absolute component resets the accumulated path
      # rather than appending to it - Crystal's own File.join has no
      # such reset).
      def self.path_join(parts : Array(String)) : String
        parts.reduce("") { |acc, part| part.starts_with?('/') ? part : File.join(acc, part) }
      end

      # expanduser() - a leading `~` (or `~user`, not supported - only
      # the current-user shorthand) expands to $HOME.
      def self.expanduser(s : String) : String
        home = ENV["HOME"]? || ""
        s.starts_with?("~/") ? File.join(home, s[2..]) : (s == "~" ? home : s)
      end

      # expandvars() - `$VAR`/`${VAR}` references replaced from the
      # CONTROLLER's own environment (unset -> left as-is, matching
      # Python's own behavior).
      def self.expandvars(s : String) : String
        s.gsub(/\$\{(\w+)\}|\$(\w+)/) do |match|
          name = $1? || $2?
          name ? (ENV[name]? || match) : match
        end
      end

      # hash(algorithm='sha1') - wraps Python's hashlib.new(). Defaults to
      # sha1. An unknown algorithm raises hashlib's own ValueError text,
      # which keeps the spelling it was handed (`hash('NOPE')` reports
      # 'NOPE') - live-verified vs 2.21.6 (issue #2771).
      def self.hash(s : String, algorithm : String) : String
        openssl_name = case algorithm.downcase
                       when "md5"    then "MD5"
                       when "sha1"   then "SHA1"
                       when "sha224" then "SHA224"
                       when "sha256" then "SHA256"
                       when "sha384" then "SHA384"
                       when "sha512" then "SHA512"
                       else
                         raise "unsupported hash type #{algorithm}"
                       end
        digest(s, openssl_name)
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

      # to_uuid(namespace=ANSIBLE_NAMESPACE) - deterministic UUID5
      # (SHA1-based) using Ansible's own default namespace. A caller-
      # supplied namespace is parsed like Python's uuid.UUID() (any
      # case, braces stripped) - invalid text is Ansible's own
      # "badly formed hexadecimal UUID string" ValueError.
      def self.to_uuid(s : String, namespace : String = "361E6D51-FAEC-444A-9079-341386DA8E2E") : String
        UUID.v5(s, UUID.new(namespace)).to_s
      rescue ArgumentError
        raise "badly formed hexadecimal UUID string: #{namespace}"
      end

      # b64encode/b64decode - standard base64 (not urlsafe).
      #
      # Ansible's b64decode is `base64.b64decode(validate=False)`: every
      # byte outside the base64 alphabet (whitespace, punctuation, the
      # url-safe '-'/'_' included) is discarded, and '=' does not end the
      # quad it appears in - binascii only consults the trailing run to
      # know whether a short final quad is complete. Crystal's decoder
      # rejects the foreign bytes and decodes a short final quad without
      # padding, so it cannot be used directly. The two failure wordings
      # are binascii's own, raised as-is so the caller's plugin wrapper
      # reads like real's.
      def self.b64encode(s : String) : String
        Base64.strict_encode(s)
      end

      def self.b64decode(s : String) : String
        values = [] of Int32
        trailing_pads = 0
        s.each_byte do |byte|
          if value = b64decode_value(byte)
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
        String.new(bytes)
      end

      private def self.b64decode_value(byte : UInt8) : Int32?
        case byte
        when 'A'.ord.to_u8..'Z'.ord.to_u8 then byte.to_i32 - 'A'.ord
        when 'a'.ord.to_u8..'z'.ord.to_u8 then byte.to_i32 - 'a'.ord + 26
        when '0'.ord.to_u8..'9'.ord.to_u8 then byte.to_i32 - '0'.ord + 52
        when '+'.ord.to_u8                then 62
        when '/'.ord.to_u8                then 63
        end
      end

      # from_json() - parses a JSON string into a real structure;
      # raises on invalid input (Ansible does too). The bigint-aware
      # parse keeps an integer too wide for Int64 a number (sentinel-
      # carried), where plain JSON.parse would raise - Python's
      # json.loads has no such limit. The failure text is json.loads'
      # own (PyJson), because ansible's from_json filter puts that
      # message straight into the task error.
      def self.from_json(s : String) : JSON::Any
        Krikri::BigJson.parse(s)
      rescue
        raise Krikri::PyJson.error_message(s)
      end

      # from_yaml() - Ansible only calls yaml.safe_load when the
      # input IS a string; any other type returns as-is unchanged (the
      # non-string passthrough here is REAL behavior, verified live -
      # the stringify-then-parse shape used to fail whole templates on
      # already-structured input).
      def self.from_yaml(value : JSON::Any) : JSON::Any
        return value unless text = value.raw.as?(String)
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
          YAML.parse_all(text)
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

      # to_json(**kwargs) - Python json.dumps() shape: default ", "/
      # ": " item/key separators, not Crystal's compact JSON::Builder.
      # indent/sort_keys/ensure_ascii are json.dumps' own options, which
      # ansible's to_json forwards straight through (issue #2732).
      def self.to_json(value : JSON::Any, indent : Int32? = nil, sort_keys : Bool = false,
                       ensure_ascii : Bool = true) : String
        Krikri::PyDump.json(value, indent, sort_keys, ensure_ascii)
      end

      def self.python_json_dump(value : JSON::Any, io : IO) : Nil
        case raw = value.raw
        when Nil
          io << "null"
        when Bool
          io << raw
        when String
          if digits = Krikri.bigint_digits(raw)
            io << digits
          else
            raw.to_json(io)
          end
        when Int64, Int32, Float64
          io << raw
        when Array
          io << '['
          raw.each_with_index do |item, index|
            io << ", " if index > 0
            python_json_dump(item, io)
          end
          io << ']'
        when Hash
          io << '{'
          first = true
          raw.each do |key, item|
            io << ", " unless first
            first = false
            key.to_s.to_json(io)
            io << ": "
            python_json_dump(item, io)
          end
          io << '}'
        else
          raw.to_s.to_json(io)
        end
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
      def self.sort_json_keys(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Hash
          sorted = raw.to_a.sort_by { |(k, _)| Krikri.key_marker_str(k) || k }
          JSON::Any.new(sorted.to_h { |(k, v)| {k, sort_json_keys(v)} })
        when Array
          JSON::Any.new(raw.map { |v| sort_json_keys(v) })
        else
          value
        end
      end

      # A Python set() over a dict iterates its keys (`x in d` checks
      # the keys too), so Ansible's set filters treat a dict operand as
      # its key list - e.g. ansible_facts.packages is a dict keyed by
      # package name, and `['podman'] | difference(ansible_facts.packages)`
      # is empty when the key exists. Coercing a non-array operand to an
      # empty list instead makes the subtraction silently do nothing.
      def self.to_set_items(value : JSON::Any) : Array(JSON::Any)
        if hash = value.as_h?
          dict_key_items(hash)
        else
          value.as_a? || [] of JSON::Any
        end
      end

      # Python's iteration over a dict yields its keys with their real
      # types, so a marked non-string mapping key is decoded here rather
      # than leaking as marker text (issue #2801).
      private def self.dict_key_items(hash : Hash(String, JSON::Any)) : Array(JSON::Any)
        hash.keys.map { |key| Krikri.key_marker_value(key) || JSON::Any.new(key) }
      end

      # Set operations over JSON arrays - Ansible's own filters
      # (`list(set(a) OP set(b))`). CPython's set order is reproduced exactly
      # (see PySet) for lists of plain integers, and for lists of strings when
      # PYTHONHASHSEED=0 pins CPython's hash secret (PyHash); any other
      # element type falls back to set semantics preserving first-seen order
      # and deduplicating within each source list (Ansible's own
      # `_unique_dedupe` approach, not naive concatenation). Equality is by
      # canonical JSON form so nested dicts/arrays compare structurally.
      def self.union(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        # Real: list(set(a) | set(b)).
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.union(ka, kb).map { |key| JSON::Any.new(key) }
        end
        (a + b).uniq(&.to_json)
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
        bset = b.to_set
        a.uniq.select { |item| bset.includes?(item) }
      end

      def self.difference(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.difference(ka, kb).map { |key| JSON::Any.new(key) }
        end
        bset = b.to_set
        a.uniq.reject { |item| bset.includes?(item) }
      end

      def self.symmetric_difference(a : Array(JSON::Any), b : Array(JSON::Any)) : Array(JSON::Any)
        if (ka = py_set_keys(a)) && (kb = py_set_keys(b))
          return Krikri::PySet.symmetric_difference(ka, kb).map { |key| JSON::Any.new(key) }
        end
        left = a.uniq(&.to_json)
        right = b.uniq(&.to_json)
        left_json = left.map(&.to_json).to_set
        right_json = right.map(&.to_json).to_set
        (left.reject { |i| right_json.includes?(i.to_json) } +
          right.reject { |i| left_json.includes?(i.to_json) })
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
      HUMAN_TO_BYTES_RANGES = {
        "Y" => 80, "Z" => 70, "E" => 60, "P" => 50, "T" => 40,
        "G" => 30, "M" => 20, "K" => 10, "B" => 0,
      }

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
      # convert), the result is a Python int (banker's-rounded), and
      # anything PyYAML's regex/suffix validation rejects raises the
      # ValueError text mathstuff.human_to_bytes wraps.
      def self.human_to_bytes(text : String, default_unit : String? = nil, isbits : Bool = false) : JSON::Any
        match = /\A([0-9]*\.?[0-9]+)(?:\s*([A-Za-z]+))?\s*\z/.match(text)
        raise ArgumentError.new("human_to_bytes() can't interpret following string: #{text}") unless match
        number = match[1]
        unit = match[2]? || default_unit
        return round_human_to_bytes(number, BigInt.new(1)) if unit.nil?

        bits = human_to_bytes_bits(unit, isbits, text)
        round_human_to_bytes(number, BigInt.new(1) << bits)
      end

      # The unit-suffix validation formatters.human_to_bytes performs: the
      # first letter selects the 1024 power, and a multi-character unit must
      # be either the 1/2-letter spelling (`KB`/`Mb`) or the long singular
      # name (`kilobyte`/`megabyte`); everything else raises the same
      # ValueError text.
      private def self.human_to_bytes_bits(unit : String, isbits : Bool, text : String) : Int32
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

      # Python's round() over num*limit with the numeric text kept exact
      # (half-to-even on the decimal digits), then an int return -
      # including a bigint-sentinel string for a result wider than Int64,
      # which is how every renderer prints Ansible's Python int.
      private def self.round_human_to_bytes(number : String, limit : BigInt) : JSON::Any
        if dot = number.index('.')
          digits = number.gsub(".", "").lstrip("0")
          digits = "0" if digits.empty?
          value = BigInt.new(digits)
          denominator = BigInt.new(10) ** (number.size - dot - 1)
        else
          digits = number.lstrip("0")
          value = BigInt.new(digits.empty? ? "0" : digits)
          denominator = BigInt.new(1)
        end
        total = value * limit
        quotient = total // denominator
        remainder = total % denominator
        doubled = remainder * 2
        quotient += 1 if doubled > denominator || (doubled == denominator && quotient.odd?)
        return JSON::Any.new(quotient.to_i64) if quotient <= Int64::MAX.to_big_i

        JSON::Any.new(Krikri.bigint_sentinel(quotient.to_s))
      end

      # type_debug - Python's type name for the value (matching
      # `type(x).__name__`), used almost exclusively in role assert.yml
      # sanity checks (`my_list | type_debug == "list"`).
      def self.type_debug(value : JSON::Any) : String
        case raw = value.raw
        when Array then "list"
        when Hash  then "dict"
          # A BIGINT_SENTINEL_PREFIX-marked string IS an integer (too wide
          # for Int64) - type_debug reports Python's type name, `int`.
        when String  then Krikri.bigint_digits(raw) ? "int" : "str"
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
      # substitution uses the same conventions as FilterEngine#as_string
      # (capitalized True/False, Python-style dict/list repr via JSON),
      # kept here so the Crinja side shares one implementation.
      def self.py_str(value : JSON::Any) : String
        case raw = value.raw
        when Nil
          ""
        when String
          raw
        when Bool
          raw ? "True" : "False"
        when Int64, Int32
          raw.to_s
        when Float64
          raw.to_s
        when Array, Hash
          value.to_json
        else
          raw.to_s
        end
      end

      # extract(container, morekeys=None) - Ansible's own filter,
      # arbitrated against ansible-core 2.19.11 (Phase-3 slice 4): the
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
      # also serves map()'s per-item path) directly, and the Crinja
      # registration (jinja_filters.cr) after converting its container
      # to JSON::Any. *hostvars_label*, hoisted to the caller per the
      # Phase-3 survey, is the wrapper type name Ansible reports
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
      # already resolved. The Crinja registration hands over here once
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
      # Crinja::Value (jinja_filters.cr), ported to JSON::Any so both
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
        when String  then "str"
        when Array   then "_AnsibleLazyTemplateList"
        else              "_AnsibleLazyTemplateDict"
        end
      end

      VALID_LIST_MERGE = {"replace", "keep", "append", "prepend", "append_rp", "prepend_rp"}

      # merge_hash's two guards in its own order: the list_merge spelling
      # first, then every merged pair's mapping types, in the high-to-low
      # priority order combine merges them (ansible-core 2.21.6
      # utils/vars.py). A term list with a single dictionary never reaches
      # merge_hash, so real validates nothing there and neither does this.
      private def self.validate_combine_merge(dictionaries : Array(JSON::Any), list_merge : String) : Nil
        unless VALID_LIST_MERGE.includes?(list_merge)
          raise "merge_hash: 'list_merge' argument can only be equal to 'replace', 'keep', 'append', 'prepend', 'append_rp' or 'prepend_rp'"
        end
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
        merged = dictionaries[0].as_h?.try(&.dup) || ({} of String => JSON::Any)
        dictionaries[1..].each do |dictionary|
          other_hash = dictionary.as_h? || next
          merge_into(merged, other_hash, recursive, list_merge)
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
        when "append_rp"  then JSON::Any.new((base_list + other_list).uniq(&.to_json))
        when "prepend_rp" then JSON::Any.new((other_list + base_list).uniq(&.to_json))
        else                   new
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
      def self.lists_mergeby(lists : Array(JSON::Any), merge_key : String, recursive : Bool, list_merge : String) : JSON::Any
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
              hash = entry.as_h? || raise "lists_mergeby: list item is not a dict: #{entry.to_json}"
              item_key = hash[merge_key]? || raise "lists_mergeby: merge key '#{merge_key}' not found in list item: #{entry.to_json}"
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
      # characters, a dict's keys.
      def self.iterable(value : JSON::Any) : Array(JSON::Any)
        case raw = value.raw
        when Array  then raw
        when String then raw.chars.map { |char| JSON::Any.new(char.to_s) }
        when Hash   then dict_key_items(raw)
        else             [] of JSON::Any
        end
      end

      # `product(*others)`: itertools.product, each row a list.
      def self.product(lists : Array(JSON::Any)) : JSON::Any
        rows = lists.reduce([[] of JSON::Any]) do |acc, list|
          items = iterable(list)
          acc.flat_map { |row| items.map { |item| row + [item] } }
        end
        JSON::Any.new(rows.map { |row| JSON::Any.new(row) })
      end

      # `to_nice_yaml(sort_keys=True)`, without the document marker.
      def self.to_nice_yaml(value : JSON::Any, sort_keys : Bool = true) : String
        any = json_to_yaml_any(sort_keys ? sort_json_keys(value) : value)
        any.to_yaml.sub(/\A---[ \t]*\n?/, "").rstrip
      end

      private def self.json_to_yaml_any(value : JSON::Any) : YAML::Any
        case raw = value.raw
        when Nil                          then YAML::Any.new(nil)
        when Bool, String, Int64, Float64 then YAML::Any.new(raw)
        when Array                        then YAML::Any.new(raw.map { |item| json_to_yaml_any(item) })
        when Hash                         then YAML::Any.new(raw.to_h { |key, item| {YAML::Any.new(key), json_to_yaml_any(item)} })
        else                                   YAML::Any.new(value.to_json)
        end
      end

      def self.relpath(path : String, start : String = ".") : String
        Path[path].relative_to(Path[start]).to_s
      end

      def self.log(value : JSON::Any, base : JSON::Any? = nil) : Float64
        num = number_of(value)
        base ? Math.log(num, number_of(base, Math::E)) : Math.log(num)
      end

      def self.pow(value : JSON::Any, exponent : JSON::Any) : Float64
        number_of(value) ** number_of(exponent)
      end

      private def self.number_of(value : JSON::Any, default : Float64 = 0.0) : Float64
        case raw = value.raw
        when Int64, Float64 then raw.to_f
        when String         then raw.to_f? || default
        else                     default
        end
      end

      # `combinations(n)` / `permutations(n=len)`: itertools order.
      def self.combinations(items : Array(JSON::Any), n : Int32) : Array(Array(JSON::Any))
        return [[] of JSON::Any] if n == 0
        return [] of Array(JSON::Any) if n > items.size || items.empty?
        head = items.first
        tail = items[1..]
        combinations(tail, n - 1).map { |combo| [head] + combo } + combinations(tail, n)
      end

      def self.permutations(items : Array(JSON::Any), n : Int32) : Array(Array(JSON::Any))
        return [[] of JSON::Any] if n == 0
        return [] of Array(JSON::Any) if n > items.size || items.empty?
        result = [] of Array(JSON::Any)
        items.each_with_index do |item, i|
          rest = items[0...i] + items[(i + 1)..]
          permutations(rest, n - 1).each { |perm| result << ([item] + perm) }
        end
        result
      end

      # `rekey_on_member(member, duplicates='error')`: list of dicts to a dict
      # keyed by each item's `member` value. Real builds a Python dict, so a
      # non-string member keeps its native key type (int 1 stays 1, distinct
      # from "1"); the string-keyed JSON model carries that type in the
      # engine's marked-key encoding, which its key decode/format paths undo.
      def self.rekey_on_member(value : JSON::Any, member : String, duplicates : String = "error") : JSON::Any
        result = {} of String => JSON::Any
        (value.as_a? || [] of JSON::Any).each do |item|
          key = item.as_h?.try(&.[member]?) || next
          key_text = json_native_key(key)
          if duplicates == "error" && result.has_key?(key_text)
            raise "rekey_on_member: duplicate key '#{key.as_s? || key.to_json}'"
          end
          result[key_text] = item
        end
        JSON::Any.new(result)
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
          if raw == raw.trunc && raw.abs <= 9223372036854775807.0
            "#{Krikri::KEY_MARKER}i:#{raw.trunc.to_i64}"
          else
            "#{Krikri::KEY_MARKER}f:#{raw}"
          end
        else raw.to_json
        end
      end

      # `from_yaml_all`: every document of a multi-document YAML string.
      # yaml.safe_load_all is a real stream parse, so an explicit empty
      # document (`---`) is a None entry and `...` document ends do not
      # strand their marker; splitting on `---` lost both.
      def self.from_yaml_all(text : String) : JSON::Any
        documents = begin
          YAML.parse_all(text)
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

      # LooseVersion component parse shared by the two evaluator copies
      # that used to be independently-maintained twins (conditional_
      # evaluator.cr and krikri_jinja_filters.cr): digit runs are ints,
      # [a-z]+ runs are strings, literal dots are components, everything
      # else is dropped.
      def self.loose_version_components(s : String) : Array(Int64 | String)
        parts = [] of Int64 | String
        s.scan(/\d+|[a-z]+|\./).each do |match|
          text = match[0]
          parts << (text.matches?(/\d+/) ? text.to_i64 : text)
        end
        parts
      end

      # distutils LooseVersion comparison: prefix-exhausted list is less,
      # first int-vs-str mismatch is Python's TypeError text (always '<' -
      # list ordering bottoms out in __lt__ regardless of the operator).
      def self.loose_version_cmp(a : String, b : String) : Int32
        a_parts = loose_version_components(a)
        b_parts = loose_version_components(b)
        [a_parts.size, b_parts.size].max.times do |i|
          x = a_parts[i]?
          y = b_parts[i]?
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

      # community.general.version_sort is sorted(value, key=LooseVersion,
      # reverse=reverse). Its LooseVersion build splits on the same
      # digit/lowercase/dot runs as loose_version_components, but unlike that
      # helper it KEEPS non-matching runs (hyphens, uppercase, ...) as string
      # components and drops the dots. Python list ordering also compares
      # int and str components only within a type, refusing a mix with its
      # TypeError (issue #3012).
      def self.loose_version_sort_components(s : String) : Array(Int64 | String)
        tokens = [] of String
        cursor = 0
        s.scan(/\d+|[a-z]+|\./) do |match|
          start = match.byte_begin
          tokens << s.byte_slice(cursor, start - cursor) if start > cursor
          token = match[0]
          tokens << token unless token == "."
          cursor = match.byte_end
        end
        tokens << s.byte_slice(cursor, s.bytesize - cursor) if cursor < s.bytesize
        tokens.map do |token|
          token.matches?(/\A\d+\z/) ? token.to_i64.as(Int64 | String) : token.as(Int64 | String)
        end
      end

      private def self.compare_loose_version_sort_parts(a : Array(Int64 | String), b : Array(Int64 | String)) : Int32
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
          {item, loose_version_sort_components(text), index}
        end
        keyed.sort! do |left, right|
          comparison = compare_loose_version_sort_parts(left[1], right[1])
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
      # shape fails the task with real's ValueError text.
      STRICT_VERSION_RE = /\A(\d+)\.(\d+)(?:\.(\d+))?(?:([ab])(\d+))?\z/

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
        (apre = a_pre) && (bpre = b_pre) ? apre <=> bpre : 0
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
      # group, making m[1] the prerelease text).
      SEMVER_RE = /\A((?:0|[1-9]\d*))\.((?:0|[1-9]\d*))\.((?:0|[1-9]\d*))(?:-((?:(?:0|[1-9]\d*)|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:(?:0|[1-9]\d*)|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?\z/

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
      # and an optional `+local` body. Surrounding whitespace and
      # leading/trailing dots are trimmed before matching (the pattern
      # itself is case-insensitive, so `1.0RC1` works). Ordering is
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
        text = s.lstrip('.').rstrip('.')
        parsed = PEP440_VERSION_RE.match(text)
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
