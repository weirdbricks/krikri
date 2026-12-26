require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Public entry point for the executor's runtime re-parse of a
    # templated action:/local_action: free-form string (see
    # Task#templated_action / TaskExecutor#resolve_templated_action):
    # the module name is only known after substitution, so the rest of
    # the string can't be shaped into params at parse time.
    def self.parse_free_form_params(s : String, module_name : String) : Hash(String, String)
      parse_module_params(YAML::Any.new(s), module_name)
    end

    # The wire encoding of a resolved templated `args:` mapping. Its values
    # are already evaluated template output, never re-templated again, so
    # they get the parser's literal-argument wire shapes (native typed
    # scalars/containers, module-specific encodings) without the executor's
    # per-param substitution pass.
    def self.parse_templated_args_params(value : JSON::Any, module_name : String) : Hash(String, String)
      parse_module_params(YAML.parse(value.to_json), module_name)
    end

    # Ansible's is_possibly_all_template, narrowed to the variable
    # delimiters: true when the string STARTS with `{{` and ENDS with
    # `}}` (a folded `>` scalar keeps its trailing newline and so is not
    # one). Ansible also accepts the `{% %}`/`{# #}` pairs, but krikri's
    # `_templated_args` sentinel only ever drove `{{ }}` whole-args
    # resolution, so widening it here would change how those values
    # resolve, not just whether a warning prints. Whether the sentinel
    # warns is decided by the `_argsplat_warn` marker beside it (ansible
    # only warns when its parse_kv split leaves free-form text).
    private def self.possibly_all_template?(s : String) : Bool
      s.starts_with?("{{") && s.ends_with?("}}")
    end

    # Ansible's TemplateOverrides._starts_and_ends_with_jinja_delimiters
    # Observed behavior: true when the string
    # starts with ANY of the variable/block/comment start markers AND ends
    # with ANY of the three end markers - the two lists are checked
    # independently, so a mixed pair (`{{ x %}`) counts too. Used for the
    # `{% ... %}`/`{# ... #}` string-args marker in parse_module_params
    # (module_params.cr); the `{{ }}`-only
    # possibly_all_template? stays the sentinel's own (resolution-driving)
    # condition.
    private def self.starts_and_ends_with_jinja_delimiters?(s : String) : Bool
      {"{{", "{%", "{#"}.any? { |marker| s.starts_with?(marker) } &&
        {"}}", "%}", "#}"}.any? { |marker| s.ends_with?(marker) }
    end

    # Returns the key=value params plus, as a second tuple element, the
    # leftover free-form text (tokens with no "=" - Ansible's
    # parse_kv raw_params list, joined back with single spaces) or nil
    # when every token was a key=value pair.
    def self.parse_inline_kv_params_public(s : String) : {Hash(String, String), String?}
      parse_inline_kv_params(s)
    end

    private def self.parse_inline_kv_params(s : String) : {Hash(String, String), String?}
      parse_inline_kv_params_tokens(split_shell_like(strip_line_continuation_tokens(s)))
    end

    # parse_inline_kv_params over tokens the caller already produced (one
    # strip+tokenize for both the `{%` probe and the k=v split, issue
    # #3287). Token texts are the undecoded split_shell_like tokens.
    private def self.parse_inline_kv_params_tokens(tokens : Array({String, Int32})) : {Hash(String, String), String?}
      params = Hash(String, String).new
      raw_tokens = [] of String
      # Ansible's parse_kv runs split_args on EVERY module's
      # free-form string, not just command:/shell: - the standalone-`\`
      # line-continuation drop (see strip_line_continuation_tokens) is
      # part of that shared tokenization, so non-command modules get the
      # same treatment on their k=v / _raw_params split.
      tokens.each do |token, _end_offset|
        # Ansible's parse_kv runs _decode_escapes over EVERY token (key and
        # value alike) BEFORE the '=' split - observed vs 2.19.11:
        # free-form `debug: msg="{{ s.split('\n') }}"` reaches the template
        # with a REAL newline inside the '\n' (so split works), while the
        # YAML dict form is decoded by YAML and the JinjaRenderer's
        # verbatim expression strings are untouched. The leftover
        # raw-params text keeps the ORIGINAL undecoded tokens, matching
        # parse_kv's raw_params.append(orig_x) - that is what keeps
        # command:/shell: free-form text un-decoded.
        decoded = decode_kv_escapes(token)
        eq = find_unescaped_kv_separator(decoded)
        if eq.nil?
          # parse_kv only rewrites `\=` to `=` when a token had no
          # unescaped separator at all (its escaped-equals fallback);
          # a plain no-'=' token keeps its original text.
          raw_tokens << (decoded.includes?("\\=") ? decoded.gsub("\\=", "=") : token)
        else
          params[decoded[0, eq].strip] = unquote_inline_value(decoded[(eq + 1)..].strip)
        end
      end
      {params, raw_tokens.empty? ? nil : raw_tokens.join(" ")}
    end

    # Mirrors ansible.parsing.splitter._decode_escapes: decodes the
    # single-character escapes (\\ \' \" \a \b \f \n \r \t \v) and the
    # fixed-width hex escapes (\xHH, \uHHHH, \UHHHHHHHH) exactly like
    # Python's codecs unicode-escape does; an escape with too few hex
    # digits or an unrecognized escaped character (including `\=`) is
    # left verbatim, same as the upstream regex that simply fails to
    # match it. Unknown escapes must stay untouched so `path=C:\Users`
    # survives and `\=` keeps blocking the key/value split.
    private def self.decode_kv_escapes(s : String) : String
      return s unless s.includes?("\\")
      chars = s.chars
      size = chars.size
      String.build do |b|
        i = 0
        while i < size
          c = chars[i]
          if c != '\\' || i + 1 >= size
            b << c
            i += 1
            next
          end
          n = chars[i + 1]
          case n
          when 'a'
            b << "\a"
            i += 2
          when 'b'
            b << "\b"
            i += 2
          when 'f'
            b << "\f"
            i += 2
          when 'n'
            b << "\n"
            i += 2
          when 'r'
            b << "\r"
            i += 2
          when 't'
            b << "\t"
            i += 2
          when 'v'
            b << "\v"
            i += 2
          when '\\', '\'', '"'
            b << n
            i += 2
          when 'x', 'u', 'U'
            width = n == 'x' ? 2 : (n == 'u' ? 4 : 8)
            if i + 2 + width <= size && (cp = chars[i + 2, width].join.to_i?(16)) && cp <= 0x10FFFF && !(0xD800 <= cp <= 0xDFFF)
              b << cp.chr
              i += 2 + width
            else
              b << c
              i += 1
            end
          else
            b << c
            i += 1
          end
        end
      end
    end

    # parse_kv scans for the key/value '=' starting at index 1 (a leading
    # '=' is never a separator) and skips any '=' preceded by a backslash
    # - the escaped-equals form Ansible reserves for literal '=' values.
    private def self.find_unescaped_kv_separator(decoded : String) : Int32?
      chars = decoded.chars
      i = 1
      while i < chars.size
        return i if chars[i] == '=' && chars[i - 1] != '\\'
        i += 1
      end
      nil
    end

    # Tokenizes on whitespace outside quotes (values may contain spaces or
    # {{ }}), splits each token on its first `=`, strips one quote layer.
    # Tokens without `=` are skipped (callers fall back to `_raw_params`).
    # Returns token + END offset so callers can slice the original string.
    private def self.split_shell_like(s : String) : Array({String, Int32})
      tokens = [] of {String, Int32}
      current = String::Builder.new
      quote : Char? = nil
      brace_depth = 0
      chars = s.chars
      i = 0

      while i < chars.size
        char = chars[i]
        next_char = i + 1 < chars.size ? chars[i + 1] : nil

        if q = quote
          current << char
          quote = nil if char == q
        elsif brace_depth > 0
          if (char == '{' && (next_char == '{' || next_char == '%')) ||
             (char == '}' && next_char == '}') || (char == '%' && next_char == '}')
            current << char << (next_char || raise "BUG: next_char missing")
            brace_depth += 1 if char == '{'
            brace_depth -= 1 if char == '}' || char == '%'
            i += 1
          else
            current << char
          end
        elsif char == '{' && (next_char == '{' || next_char == '%')
          current << char << (next_char || raise "BUG: next_char missing")
          brace_depth += 1
          i += 1
        elsif char == '\'' || char == '"'
          quote = char
          current << char
        elsif char.whitespace?
          if current.bytesize > 0
            tokens << {current.to_s, i}
            current = String::Builder.new
          end
        else
          current << char
        end
        i += 1
      end
      tokens << {current.to_s, chars.size} if current.bytesize > 0
      tokens
    end

    private def self.unquote_inline_value(s : String) : String
      if (s.starts_with?('"') && s.ends_with?('"') && s.size >= 2) ||
         (s.starts_with?('\'') && s.ends_with?('\'') && s.size >= 2)
        s[1..-2]
      else
        s
      end
    end

    # Each COMPLETE top-level {% %} construct (opening through matching end*),
    # paired only: self-contained tags cannot contribute output, nested ones are
    # consumed by the outer render (the executor's _jinja_block_args needs
    # whole-construct renders; a lone {% if %} is a syntax error).
    OPENING_BLOCK_TAGS = {"if", "for", "block", "filter", "macro", "call", "with", "raw"}

    def self.jinja_block_constructs(s : String) : Array(String)
      constructs = [] of String
      stack = [] of String
      start = 0
      i = 0
      while (open = s.index("{%", i)) && (close = s.index("%}", open + 2))
        tag = s[(open + 2)...close].strip
        # `{%+`/`{%-` whitespace-control markers sit between the delimiter
        # and the tag keyword.
        word = tag.split[0]?.to_s.lchop('+').lchop('-')
        if OPENING_BLOCK_TAGS.includes?(word)
          stack << word
          start = open if stack.size == 1
        elsif word.starts_with?("end") && !stack.empty?
          stack.pop
          if stack.empty?
            constructs << s[start...(close + 2)]
          end
        end
        i = close + 2
      end
      constructs
    end

    # parse_kv's own whitelist: a free-form command:/shell: token whose
    # key is one of these becomes a module option instead of command
    # text (ansible.parsing.splitter.parse_kv with check_raw=True - the
    # exact set mod_args.py's parsing hands to the module).
    SPECIAL_COMMAND_PARAM_RE = /\A(creates|removes|chdir|executable|warn|stdin|stdin_add_newline|strip_empty_ends)=(.*)\z/m

    # The same whitelist spelled out for the legacy k=v merge deprecation:
    # parse_kv's check_raw=True branch tests the token's key text against
    # this list BEFORE stripping (see warn_legacy_kv_args_deprecation).
    PARSE_KV_COMMAND_SPECIALS = %w[creates removes chdir executable warn stdin stdin_add_newline strip_empty_ends]

    # Strips command:/shell: special `key=value` tokens (SPECIAL_COMMAND_PARAM_RE,
    # any position, as Ansible's parse_kv) off *raw*, returning (text, params).
    # Uses #split_shell_like so template-block boundaries cannot mis-tokenize.
    # Public: the executor re-runs this post-render on the rendered command.
    def self.extract_command_special_params(raw : String) : {String, Hash(String, String)}
      special = Hash(String, String).new
      tokens = split_shell_like(raw)

      # Classify every token: one of command:/shell:'s own recognized
      # special params (ANY position - Ansible's parse_kv examines each
      # whitespace-delimited token, leading, middle or trailing) or part
      # of the command itself. The full whitelist is parse_kv's own
      # (creates/removes/chdir/executable/warn/stdin/stdin_add_newline/
      # strip_empty_ends); `env VAR=1 somecommand` keeps VAR=1 because
      # VAR is not on it, exactly like real.
      kept_flags = tokens.map do |(token, _end_offset)|
        if (match = token.match(SPECIAL_COMMAND_PARAM_RE))
          # parse_kv's dict assignment - a duplicated key keeps its LAST
          # occurrence, not the first.
          special[match[1]] = unquote_inline_value(match[2])
          false
        else
          true
        end
      end

      return {raw, special} if kept_flags.all?
      return {"", special} if kept_flags.none?

      first_idx = -1
      last_idx = -1
      kept_flags.each_with_index do |kept, idx|
        next unless kept
        first_idx = idx if first_idx < 0
        last_idx = idx
      end
      return {raw, special} if first_idx < 0
      first_start = tokens[first_idx][1] - tokens[first_idx][0].size
      last_end = tokens[last_idx][1]

      # Whitespace between the last kept token and a TRAILING stripped
      # special: its newlines stay (split_args attached a line's "\n" to
      # the last param of that line, so `echo a\nchdir=/tmp` leaves
      # `_raw_params` "echo a\n"), its spaces do not (they collapsed
      # into the empty-token/join machinery around the stripped param).
      suffix = ""
      if last_idx + 1 < tokens.size
        gap_end = tokens[last_idx + 1][1] - tokens[last_idx + 1][0].size
        suffix = raw[last_end...gap_end].rstrip(' ')
      end

      # Copy the original bytes verbatim first-kept to last-kept token (leading
      # stripped specials vanish, internal newlines preserved - buluma.consul_ca),
      # minus each internal stripped special and its FOLLOWING whitespace run
      # (split_args+join_args's rule).
      result = String::Builder.new
      prev_end = first_start
      dropping_ws = false
      (first_idx..last_idx).each do |idx|
        token, end_offset = tokens[idx]
        start = end_offset - token.size
        unless dropping_ws
          result << raw[prev_end...start]
        end
        if kept_flags[idx]
          result << token
          dropping_ws = false
        else
          dropping_ws = true
        end
        prev_end = end_offset
      end
      result << suffix
      {result.to_s, special}
    end

    # Strips standalone line-continuation `\` tokens from free-form
    # command:/shell: strings, as Ansible's split_args does before templating:
    # drops lone-`\` tokens outside quotes (with {{ }}/{% %} depth tracking)
    # and suppresses the rejoined newline. Glued/quoted backslashes survive.
    # Parse-time raw text only; lossless when no standalone token exists.
    def self.strip_line_continuation_tokens(raw : String) : String
      return raw unless raw.includes?('\\')

      params = [] of String
      items = raw.split('\n')
      quote_char : Char? = nil
      inside_quotes = false
      print_depth = 0
      block_depth = 0
      comment_depth = 0

      items.each_with_index do |item, itemidx|
        tokens = item.split(' ')
        line_continuation = false

        tokens.each_with_index do |token, idx|
          if token.empty? && idx != 0
            # Consecutive spaces become empty tokens; real split_args
            # holds onto them so join_args can rebuild the original
            # spacing instead of collapsing runs to single spaces.
            params << "" if params.empty?
            params[-1] += " "
            next
          end

          if token == "\\" && !inside_quotes
            line_continuation = true
            next
          end

          was_inside_quotes = inside_quotes
          quote_char = toggle_quote_state(token, quote_char)
          inside_quotes = !quote_char.nil?
          appended = false

          if inside_quotes && !was_inside_quotes && print_depth == 0 && block_depth == 0 && comment_depth == 0
            params << token
            appended = true
          elsif print_depth != 0 || block_depth != 0 || comment_depth != 0 || inside_quotes || was_inside_quotes
            params << "" if params.empty?
            if idx == 0 && was_inside_quotes
              params[-1] = params[-1] + token
            else
              params[-1] = params[-1] + (idx > 0 ? " " : "") + token
            end
            appended = true
          end

          prev_print_depth = print_depth
          print_depth = count_jinja2_blocks(token, print_depth, "{{", "}}")
          if print_depth != prev_print_depth && !appended
            params << token
            appended = true
          end

          prev_block_depth = block_depth
          block_depth = count_jinja2_blocks(token, block_depth, "{%", "%}")
          if block_depth != prev_block_depth && !appended
            params << token
            appended = true
          end

          prev_comment_depth = comment_depth
          comment_depth = count_jinja2_blocks(token, comment_depth, "{#", "#}")
          if comment_depth != prev_comment_depth && !appended
            params << token
            appended = true
          end

          if print_depth == 0 && block_depth == 0 && comment_depth == 0 && !inside_quotes && !appended && !token.empty?
            params << token
          end
        end

        if items.size > 1 && itemidx != items.size - 1 && !line_continuation
          params << "" if params.empty?
          params[-1] += "\n"
        end
      end

      # join_args: entries rejoin with single spaces, except after an
      # entry that itself ends with a restored newline (real newlines
      # between statements survive verbatim).
      result = String::Builder.new
      ends_with_newline = false
      params.each_with_index do |entry, entry_idx|
        if entry_idx == 0 || ends_with_newline
          result << entry
        else
          result << ' ' << entry
        end
        ends_with_newline = entry.ends_with?('\n') unless entry.empty?
      end
      result.to_s
    end

    private def self.toggle_quote_state(token : String, quote_char : Char?) : Char?
      prev_char : Char? = nil
      state = quote_char
      token.each_char_with_index do |cur_char, idx|
        prev_char = idx > 0 ? token[idx - 1] : nil
        if (cur_char == '"' || cur_char == '\'') && prev_char != '\\'
          if state
            state = nil if cur_char == state
          else
            state = cur_char
          end
        end
      end
      state
    end

    private def self.count_jinja2_blocks(token : String, cur_depth : Int32, open_token : String, close_token : String) : Int32
      depth = cur_depth
      num_open = count_non_overlapping(token, open_token)
      num_close = count_non_overlapping(token, close_token)
      if num_open != num_close
        depth += num_open - num_close
        depth = 0 if depth < 0
      end
      depth
    end

    private def self.count_non_overlapping(token : String, needle : String) : Int32
      count = 0
      idx = 0
      while (pos = token.index(needle, idx))
        count += 1
        idx = pos + needle.size
      end
      count
    end
  end
end
