require "../executor_vars_context"

module Krikri
  class TaskExecutor
    alias ParamKeyScan = NamedTuple(
      first_nonblank_idx: Int32?,
      fold_indices: Array(Int32),
      block_positions: Hash(String, {Int32, Int32}))

    @file_text_cache = Hash(String, {Time, Int64, String}).new
    @file_lines_cache = Hash(String, {Time, Int64, Array(String)}).new
    @yaml_source_map_cache = Hash(String, {Time, Int64, YamlSourceMap}).new
    @whole_identifier_regex_cache = Hash(String, Regex).new
    @finalization_module_name_cache = Hash(Task, String).new
    @free_form_raw_cache = Hash(Task, Bool).new
    @free_form_include_vars_cache = Hash(Task, Bool).new
    @free_form_directive_cache = Hash(Task, Bool).new
    @free_form_value_cache = Hash({Task, String}, Bool).new
    @param_key_scan_cache = Hash({UInt64, Int32}, {Array(String), ParamKeyScan}).new

    private def source_file_stamp(path : String) : {Time, Int64}
      info = File.info(path)
      {info.modification_time, info.size}
    end

    private def cached_file_text(path : String) : String
      stamp = source_file_stamp(path)
      if cached = @file_text_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      text = File.read(path)
      @file_text_cache[path] = {stamp[0], stamp[1], text}
      text
    end

    private def cached_file_lines(path : String) : Array(String)
      stamp = source_file_stamp(path)
      if cached = @file_lines_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      lines = File.read_lines(path)
      @file_lines_cache[path] = {stamp[0], stamp[1], lines}
      lines
    end

    private def cached_yaml_source_map(path : String) : YamlSourceMap
      stamp = source_file_stamp(path)
      if cached = @yaml_source_map_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      map = YamlSourceMap.scan(cached_file_text(path))
      @yaml_source_map_cache[path] = {stamp[0], stamp[1], map}
      map
    end

    private def descend_yaml_source_map(map : YamlSourceMap, line : Int32, column : Int32, components : Array(String)) : YamlSourceMap::Pos?
      current = map.path_at?(line, column) || return nil
      components.each do |component|
        next_path = "#{current}/#{component}"
        return nil unless map.at?(next_path)
        current = next_path
      end
      map.at?(current)
    end

    # The task's stamped source line and column (`source_col` or the line's
    # indentation + 1), nil when the task has no in-range source line.
    private def source_line_position(lines : Array(String), task : Task) : {Int32, Int32}?
      return nil unless task.source_line > 0 && task.source_line <= lines.size
      idx = task.source_line - 1
      col = task.source_col > 0 ? task.source_col : (lines[idx].size - lines[idx].lstrip.size + 1)
      {idx, col}
    end

    # The task's `- name:` key position, or the nameless fallback's source
    # line position (see source_line_position). The Bool says whether the
    # name key was located.
    private def task_origin_line(lines : Array(String), task : Task) : {Int32, Int32, Bool}?
      if located = locate_name_line(lines, task)
        return {located[0], located[1], true}
      end
      fallback = source_line_position(lines, task)
      fallback.try { |(idx, col)| {idx, col, false} }
    end

    # The task's mapping and its module key as the YAML parser saw them.
    # The line scanners only find a key that opens its line, so a flow task
    # (`- {name: x, debug: {...}}`) or one whose `name`/module key is not
    # written first resolved to the wrong level. nil for shapes with no
    # module key of their own (`local_action:`, merge keys).
    private def mapped_module_key(task : Task, module_name : String) : {YamlSourceMap, String, String, YamlSourceMap::Pos}?
      path = task.source_file || @playbook_file
      return nil unless path && task.source_line > 0 && task.source_col > 0
      map = cached_yaml_source_map(path)
      task_path = map.path_at?(task.source_line, task.source_col) || return nil
      # include_tasks carries an engine-internal module_name and no
      # action_name, so the reported name's short form is tried too.
      {task.action_name, task.module_name, module_name, module_name.split(".").last}.each do |name|
        next unless name
        module_path = "#{task_path}/#{name}"
        if pos = map.key_at?(module_path)
          return {map, task_path, module_path, pos}
        end
      end
      nil
    end

    # mapped_module_key only for a module key sharing its line with earlier
    # text, which the line scanners cannot read.
    private def mid_line_module_key(lines : Array(String), task : Task, module_name : String) : {YamlSourceMap, String, String, YamlSourceMap::Pos}?
      mapped = mapped_module_key(task, module_name) || return nil
      line, col = mapped[3]
      lines[line - 1][0, col - 1].strip.in?("", "-") ? nil : mapped
    end

    # A task keyword the line scanners cannot read - one sharing its line
    # with earlier text (`- {name: x, when: y}`) or anywhere in a flow task,
    # where indentation says nothing: {map, value path}. `that` is looked up
    # under the assert module key. nil for block style, which stays with the
    # scanners.
    private def mid_line_keyword(task : Task, key : String) : {YamlSourceMap, String}?
      path = task.source_file || @playbook_file
      return nil unless path && task.source_line > 0 && task.source_col > 0 && File.file?(path)
      map = cached_yaml_source_map(path)
      parent = if key == "that"
                 mapped_module_key(task, "ansible.builtin.assert").try(&.[2])
               else
                 map.path_at?(task.source_line, task.source_col)
               end
      return nil unless parent
      value_path = "#{parent}/#{key}"
      pos = map.key_at?(value_path) || return nil
      lines = cached_file_lines(path)
      opens_line = lines[pos[0] - 1][0, pos[1] - 1].strip.in?("", "-")
      opens_line && lines[task.source_line - 1][task.source_col - 1]? != '{' ? nil : {map, value_path}
    end

    # The {line index, column} of a mid-line keyword's value - for a list,
    # of the item whose text is *clause*.
    private def mid_line_keyword_value(task : Task, key : String, clause : String? = nil) : {Int32, Int32}?
      map, value_path = mid_line_keyword(task, key) || return nil
      found = nil
      if clause
        index = 0
        while item = map.at?("#{value_path}/#{index}")
          if map.text_at?("#{value_path}/#{index}").try(&.strip) == clause.strip
            found = item
            break
          end
          index += 1
        end
      end
      found ||= map.at?(value_path)
      found.try { |(line, col)| {line - 1, col} }
    end

    # The failing value's position for a mid-line module key. A k=v or
    # free-form string has no key of its own, so it falls back to the
    # module's value.
    private def inline_module_value_position(lines : Array(String), task : Task, module_name : String, err_key : String?) : {Int32, Int32}?
      map, task_path, module_path, _ = mid_line_module_key(lines, task, module_name) || return nil
      found = nil
      if err_key
        found = map.at?("#{module_path}/#{err_key}") || map.at?("#{task_path}/args/#{err_key}")
        found ||= map.at?("#{module_path}/file") if err_key == "_raw_params"
      end
      found ||= map.at?(module_path)
      found.try { |(line, col)| {line - 1, col} }
    end

    # The module key's own line/col, by name (located) or the task's
    # stamped position (nameless tasks).
    private def module_key_position(lines : Array(String), task : Task) : {Int32, Int32}?
      name_line = locate_name_line(lines, task)
      if name_line
        if module_line = locate_module_key_line(lines, name_line[0], task.action_name || task.module_name) ||
                         locate_module_key_line(lines, name_line[0], task.module_name)
          return {module_line[0], module_line[1]}
        end
        return nil
      end
      return nil unless pos = source_line_position(lines, task)
      {pos[0], pos[1]}
    end

    # The 1-based column of the first non-space character at or after
    # *after_key* (a 0-based index just past a YAML key's colon or a
    # `- ` marker) on *line*.
    private def value_column(line : String, after_key : Int32) : Int32
      rest = line[after_key..]
      after_key + (rest.size - rest.lstrip.size) + 1
    end

    # The colon index of a task's module key on one source line (leading
    # indent / list marker and an optional quoted key tolerated), or nil.
    private def module_key_colon_on_line(line : String, module_name : String) : Int32?
      short = module_name.split(".").last
      variants = [module_name, short]
      # Engine-internal pseudo modules (`_include_vars`, `_include_tasks`)
      # are written without the leading underscore in the playbook.
      if short.starts_with?('_')
        bare = short[1..]
        variants << bare
        variants << "ansible.builtin.#{bare}"
        variants << "ansible.legacy.#{bare}"
      end
      names = "(?:#{variants.map { |variant| Regex.escape(variant) }.join('|')})"
      needle = /\A[ \t]*(?:-[ \t]+)?(?:"#{names}"|'#{names}'|#{names})[ \t]*:/
      if match = line.match(needle)
        match.end(0) - 1
      end
    end

    # The value token's position for a free-form module call: on the module
    # key's own line, just past `<module>:` (Ansible's origin for `_raw_params`).
    # When the scalar sits on its own line under the bare module key (nothing
    # follows the colon), Ansible's origin is that value line's first character
    # (issue #3627: `debug:` then `"{{ item }}"` reports column 9).
    private def free_form_value_position(lines : Array(String), module_idx : Int32, module_name : String) : {Int32, Int32}?
      return nil unless module_idx >= 0 && module_idx < lines.size
      line = lines[module_idx]
      colon = module_key_colon_on_line(line, module_name)
      return nil unless colon
      if block_value_only_after_colon?(line[(colon + 1)..])
        key_indent = line.size - line.lstrip.size
        next_idx = ((module_idx + 1)...lines.size).find do |idx|
          !lines[idx].strip.empty? && (lines[idx].size - lines[idx].lstrip.size) > key_indent
        end
        if next_idx
          next_line = lines[next_idx]
          return {next_idx, next_line.size - next_line.lstrip.size + 1}
        end
      end
      {module_idx, value_column(line, colon + 1)}
    end

    # Shared Origin renderer (also used by the task-name template-error
    # warning): `Origin: path:line:col`, a blank line, then 2 leading
    # context lines + the target line (right-aligned line numbers, tabs
    # echoed as spaces, 120-column truncation with a `...` marker) and a
    # caret line under the target column - byte-for-byte
    # ansible-core 2.19 _error_utils.SourceContext.from_origin.
    private def origin_context_block(path : String, lines : Array(String), line_num : Int, column : Int) : String
      return "Origin: #{File.expand_path(path)}\n" if ErrorBlock.positionless_source?(path)

      String.build do |io|
        io << "Origin: " << File.expand_path(path) << ":" << line_num << ":" << column << "\n"
        io << "\n"

        label_width = line_num.to_s.size
        max_src_line_len = 120 - label_width - 1
        start_idx = Math.max(0, (line_num - 1) - 2)
        (start_idx..(line_num - 1)).each do |idx|
          line = lines[idx].chomp.gsub('\t', ' ')
          line = line[0...max_src_line_len - 3] + "..." if line.size > max_src_line_len
          io << (idx + 1).to_s.rjust(label_width) << (line.empty? ? "" : " ") << line << "\n"
        end
        io << " " * label_width << " " << " " * (column - 1) << "^ column " << column << "\n"
      end
    end

    # The `- name:` line whose raw name (quotes stripped) equals the
    # task's own; column is the `name` KEY's start (Ansible's task-level
    # origin points there, e.g. column 7 for `    - name:`). When a file
    # repeats a task name, ansible still Origins each failure at the
    # failing task's OWN mapping (stamped at parse), so prefer the match
    # on task.source_line - a same-named second task's error chain must
    # not pin the first copy's position (ecaepp.ansible_role_nginx
    # installation.yml, issue #338).
    private def locate_name_line(lines : Array(String), task : Task) : {Int32, Int32}?
      # An unnamed task's name is synthesized from its action (parser:
      # `Task.new(name || as_written_module_name, ...)`), so it can equal an
      # explicitly named sibling's text and pin that sibling's line -
      # ansible never Origins an unnamed task at a `name` key it does not
      # have, and the callers' nameless fallbacks take over (issue #2513).
      return nil unless task.has_explicit_name?
      # A flow task's name key is mid-line: the scan below would miss it and
      # settle for another task of the same name.
      return nil if task.source_line > 0 && task.source_col > 0 && lines[task.source_line - 1]?.try(&.[task.source_col - 1]?) == '{'
      first : {Int32, Int32}? = nil
      lines.each_with_index do |line, idx|
        stripped = line.strip
        next unless stripped.starts_with?("- ")
        # YAML lets whitespace sit between a key and its colon, and ansible
        # still Origins the task level at the `name` key's first character
        # (`- name : foo` -> column 3, originally live-captured on 2.19.11 for
        # infOpen.archive-files, issue #1362). Matching only `name:` made
        # such a task look nameless, demoting it to the two-level block.
        # YAML keys may be quoted (`- "name": "x"` - JSON-style playbooks,
        # and ansible Origins the task level at the KEY's own start: the
        # opening quote's column when quoted, the first letter otherwise).
        next unless (name_match = stripped.match(/\A-\s*("name"|'name'|name)[ \t]*:[ \t]*(.+)\z/))
        next unless name_line_matches?(lines, idx, name_match[2].strip, task.name)
        col = line.index(name_match[1])
        return {idx, (col || 0) + 1} if col && idx == task.source_line - 1 && task.source_line > 0
        first = {idx, col + 1} if col && !first
      end
      first
    end

    # The most physical lines one `name:` value can fold over before the
    # locator gives up (a name is display text, never a multi-paragraph
    # scalar; this only bounds the scan's cost on a malformed file).
    private MAX_FOLDED_NAME_LINES = 20

    # Whether the text after a `- name:` key parses to the task's own name.
    # YAML folds a scalar over several physical lines into one value (each
    # line break becomes a single space, the continuation's indentation is
    # dropped), and a multi-line name is ordinary in real roles
    # (RedHatOfficial.rhel7_cis writes every long task name that way).
    # Comparing only the raw text of the `name:` line itself found no line
    # at all for those tasks, so their template-error warning printed with
    # no Origin section (issue #2220). A quoted scalar ends at its closing
    # quote, a plain one at the first line at or left of the key's indent,
    # so the fold can be compared as it grows.
    private def name_line_matches?(lines : Array(String), source_idx : Int32, raw : String, task_name : String) : Bool
      return true if unquote_yaml_scalar_name(raw) == task_name
      return false if raw.empty?
      quote = raw[0]
      quoted = quote == '"' || quote == '\''
      return false if quoted && yaml_quoted_scalar_body(raw, quote)
      folded = raw
      key_indent = lines[source_idx].size - lines[source_idx].lstrip.size
      ((source_idx + 1)...Math.min(lines.size, source_idx + MAX_FOLDED_NAME_LINES)).each do |idx|
        line = lines[idx]
        break if line.strip.empty?
        break if line.size - line.lstrip.size <= key_indent
        folded = "#{folded} #{line.strip}"
        return true if unquote_yaml_scalar_name(folded) == task_name
        # Past a quoted scalar's closing quote the text is no longer part
        # of the name, and a plain scalar that stopped being a prefix of
        # the task's name can never fold back into it.
        if quoted
          break if yaml_quoted_scalar_body(folded, quote)
        else
          break unless task_name.starts_with?(unquote_yaml_scalar_name(folded))
        end
      end
      false
    end

    # The text inside one matching YAML quote pair, or nil when the scalar
    # is not wrapped in matching quotes.
    private def unquote_matching_quotes(text : String) : String?
      return nil unless text.size >= 2
      first = text[0]
      return nil unless first == '"' || first == '\''
      return nil unless text[-1] == first
      text[1..-2]
    end

    # The characters between a quoted YAML scalar's opening and closing quote,
    # or nil when the quote has not closed yet (a folded name continues on
    # the next physical line). A double-quoted scalar may contain an escaped
    # `\"` (and `\\`), which must not be mistaken for the closing quote; a
    # single-quoted one escapes its quote by doubling it (`''`), decoded here.
    private def yaml_quoted_scalar_body(raw : String, quote : Char) : String?
      chars = raw.chars
      body = String::Builder.new
      i = 1
      while i < chars.size
        c = chars[i]
        if quote == '"'
          if c == '\\' && i + 1 < chars.size
            body << c << chars[i + 1]
            i += 2
            next
          end
          return body.to_s if c == '"'
        else
          if c == '\'' && i + 1 < chars.size && chars[i + 1] == '\''
            body << '\''
            i += 2
            next
          end
          return body.to_s if c == '\''
        end
        body << c
        i += 1
      end
      nil
    end

    # YAML double-quoted scalar escapes beyond the backslash/quote pairs that
    # task names usually carry; an unknown escape stays verbatim, as PyYAML
    # rejects only malformed input while ordinary role text keeps `\d` etc.
    private YAML_DOUBLE_QUOTED_ESCAPES = {
      '0'  => "\0",
      'a'  => "\a",
      'b'  => "\b",
      't'  => "\t",
      'n'  => "\n",
      'v'  => "\v",
      'f'  => "\f",
      'r'  => "\r",
      'e'  => "\e",
      ' '  => " ",
      '"'  => "\"",
      '/'  => "/",
      '\\' => "\\",
      'N'  => "\u0085",
      '_'  => "\u00A0",
      'L'  => "\u2028",
      'P'  => "\u2029",
    }

    # Decode a double-quoted YAML scalar so the source text compares equal to
    # the parsed task.name: Yaml parses `\"` in `name: "... \"{{ x }}\" ..."`
    # to a literal quote, and without decoding the locator saw no matching
    # name line, demoting the task-arg failure chain to the nameless shape
    # and dropping the template-error warning's Origin (issue #2982).
    private def unescape_yaml_double_quoted(text : String) : String
      return text unless text.includes?('\\')
      chars = text.chars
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
          if escaped = YAML_DOUBLE_QUOTED_ESCAPES[n]?
            b << escaped
            i += 2
          elsif n == 'x' || n == 'u' || n == 'U'
            width = n == 'x' ? 2 : (n == 'u' ? 4 : 8)
            if ch = yaml_hex_escape_char(chars, i + 2, width)
              b << ch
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

    private def yaml_hex_escape_char(chars : Array(Char), start : Int32, width : Int32) : Char?
      return nil if start + width > chars.size
      hex = chars[start, width].join
      return nil unless hex.matches?(/\A[0-9a-fA-F]{#{width}}\z/)
      (cp = hex.to_i?(16)) && cp <= 0x10FFFF && !(0xD800 <= cp <= 0xDFFF) ? cp.chr : nil
    end

    # The parsed scalar value hiding in a `- name:` line's raw text: quote
    # unwrapping plus trailing-comment removal. YAML ends the scalar
    # before a ` # ...` comment, so the parsed task.name never carries the
    # comment the source line still shows: pgvillage.linux's
    # `- name: Add repository # noqa: args[module]` (issue #308) stopped
    # matching its own `- name:` line here and silently demoted its
    # argsplat-warning Origin from the module args line to the task-start
    # fallback, where real ansible reports the module line.
    # Only a `#` preceded by whitespace opens a comment on the raw text
    # (`foo#bar` stays one name), and one inside a quoted scalar is name
    # content too. A scalar only STARTS being quoted from a leading quote
    # char (quotes are otherwise ordinary, hence issue #244's plain name
    # ending in 'image_commit' keeps its quote); for a quoted scalar
    # everything after the closing quote is a comment.
    private def unquote_yaml_scalar_name(raw_name : String) : String
      first = raw_name[0]?
      if first && (first == '"' || first == '\'') && (body = yaml_quoted_scalar_body(raw_name, first))
        return first == '"' ? unescape_yaml_double_quoted(body) : body
      end
      raw_name.sub(/\s+#.*\z/, "")
    end

    # Whether *line* opens the NEXT task. A `- ` line nested deeper than the
    # task's own list marker is data (a `with_items:` entry, a list-valued
    # param) and ansible's origin scan runs through it - the [ERROR] chain
    # for a looped task whose loop list precedes the module key (issue #263)
    # was dropped by stopping at the first such line.
    private def next_task_marker?(lines : Array(String), from_idx : Int32, line : String) : Bool
      return false unless line.lstrip.starts_with?("- ")
      anchor = lines[from_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      indent = line.size - line.lstrip.size
      anchor.lstrip.starts_with?("- ") ? indent <= anchor_indent : indent < anchor_indent
    end

    # The task's module key line (first non-`- ` line after the name
    # whose stripped text starts with the invoked or FQCN-stripped module
    # name); column is the key's first character. Whitespace before the
    # colon is YAML-legal and keeps the key the module key (`cron :` ->
    # Origin at the key, originally live-captured on 2.19.11, issue #1362).
    private def locate_module_key_line(lines : Array(String), from_idx : Int32, module_name : String) : {Int32, Int32}?
      short = module_name.split(".").last
      names = "(?:#{Regex.escape(module_name)}|#{Regex.escape(short)})"
      # A quoted key (`"ansible.builtin.debug":` - JSON-style playbooks)
      # is the same module key; the Origin column stays the key's first
      # character, which is the opening quote in that spelling.
      module_needle = /\A(?:"#{names}"|'#{names}'|#{names})[ \t]*:/
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if next_task_marker?(lines, from_idx, line)
        if module_needle.matches?(stripped)
          return {idx, line.size - line.lstrip.size + 1}
        end
      end
      nil
    end

    # A mapping-form `action:`/`local_action:` directive names its module on
    # a `module:` key, so no task line starts with the module name and
    # locate_module_key_line finds nothing (cans.ssh-authorize's
    # `local_action:` / `    module: stat`) - which used to drop the whole
    # [ERROR] chain. Real 2.19.11 printed the chain for this shape and
    # points the middle Origin at the `module:` value's first token
    # (tasks/main.yml:4:13, live-captured) - the value-token position
    # locate_param_key_position already returns for a block-style param.
    # Only a directive key standing alone is the mapping form; a free-form
    # value names the module inline, where Ansible's own finalization never
    # reads a `module:` key out of the string - those fall through to
    # directive_free_form_module_position instead.
    private def directive_mapping_module_position(lines : Array(String), from_idx : Int32) : {Int32, Int32}?
      directive_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:/
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if next_task_marker?(lines, from_idx, line)
        next unless (m = directive_needle.match(stripped))
        return nil unless stripped[m.end(0)..].strip.empty?
        return locate_param_key_position(lines, idx, "module")
      end
      nil
    end

    # A free-form `action:`/`local_action: <module> <args>` directive has no
    # module-key line of its own: the module name opens the directive's
    # value. Ansible's chain still prints for this shape and points BOTH
    # the middle and the innermost Origin at that module token (deveth0.pct's
    # `local_action: shell ssh ...`, tasks/main.yml:4:17, originally
    # live-captured on 2.19.11, issue #814). A nameless task carries its
    # `- ` sequence marker on the same line (`- local_action: git ...`),
    # which the value position
    # starts past (issue #1792, live-verified vs 2.21.6).
    private def directive_free_form_module_position(lines : Array(String), from_idx : Int32, short : String) : {Int32, Int32}?
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if pos = directive_module_token_position(line, idx, short)
          return pos
        end
      end
      nil
    end

    # The module token opening a free-form directive value on ONE line, e.g.
    # `  local_action: git accept_hostkey=yes ...` -> the `git` column. The
    # nameless shape carries its `- ` sequence marker on the same line.
    private def directive_module_token_position(line : String, idx : Int32, short : String) : {Int32, Int32}?
      directive_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:[ \t]*/
      module_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?#{Regex.escape(short)}(?:\s|\z)/
      stripped = line.lstrip
      stripped = stripped.lchop("- ")
      return nil unless (dm = directive_needle.match(stripped))
      value = stripped[dm.end(0)..]
      return nil unless (mm = module_needle.match(value))
      {idx, (line.size - stripped.size) + dm.end(0) + mm.begin(0) + 1}
    end

    # The failing param's line - located by parsing the wrapped message's
    # "Error while resolving value for '<key>': ..." prefix; column is the
    # value token's start (quote included). Returns nil when the message
    # carries no key context or the key isn't found before the next task.
    private def locate_param_value_line(lines : Array(String), from_idx : Int32, msg : String) : {Int32, Int32}?
      return nil unless (m = msg.match(/\AError while resolving value for '([^']+)':/m))
      locate_param_key_position(lines, from_idx, m[1]) || merge_key_anchor_position(lines, from_idx, m[1])
    end

    # A param that arrives through a YAML merge key (`<<: *name`) is not
    # written in the task itself, so locate_param_key_position finds
    # nothing and the chain used to fall back to the module key line.
    # ansible's observed behaviour (issue #376,
    # CiscoUcs.ucs/admin/timezone, live-captured vs 2.19): the innermost
    # Origin points at the value token on the ANCHOR DEFINITION's line
    # (tasks/main.yml:7:17, caret under the opening quote of
    # `hostname: "{{ ucs_hostname }}"`, context showing the two anchor
    # lines above it), even though the anchor lives under the task's
    # `vars:` ABOVE the module key while the `<<:` line is below it.
    # The merge key is looked up inside the task's own span; the anchor
    # definition is searched across the whole file (its `&name` may sit
    # anywhere). Only entries at the anchored mapping's own level count -
    # a deeper nesting level is a different mapping, not what the merge
    # pulls in.
    private def merge_key_anchor_position(lines : Array(String), from_idx : Int32, key : String) : {Int32, Int32}?
      merge_needle = /\A<<[ \t]*:[ \t]*\*([A-Za-z0-9_]+)/
      anchor_name : String? = nil
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (mm = merge_needle.match(line.strip))
          anchor_name = mm[1]
          break
        end
      end
      return nil unless anchor_name

      anchor_idx = lines.index { |line| line =~ /&#{Regex.escape(anchor_name)}\b/ }
      return nil unless anchor_idx
      anchor_line = lines[anchor_idx]
      anchor_indent = anchor_line.size - anchor_line.lstrip.size
      # Same quoted-key tolerance locate_param_key_position applies - an
      # anchor's entries may quote their keys the same way the task body
      # does, and the Origin convention does not change with the quoting.
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      mapping_indent : Int32? = nil
      ((anchor_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        next if line.strip.empty?
        indent = line.size - line.lstrip.size
        break if indent <= anchor_indent
        mapping_indent ||= indent
        next unless indent == mapping_indent
        if (km = key_needle.match(line)) && (key_idx = km.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          return {idx, value_column(line, km.end(0))}
        end
      end
      nil
    end

    private def locate_param_key_position(lines : Array(String), from_idx : Int32, key : String) : {Int32, Int32}?
      # Flow style (`- debug: msg="..."`) / free-form k=v: every key inside
      # the string args layer carries the STRING's origin (the first
      # non-space char after the module key's colon - issue #237); a flow
      # map entry `{msg: "{{ x }}"}` points at the entry's VALUE token
      # (issue #3108). Block-style keys may pad before the colon (issue
      # 241) and may be quoted (`"{{ item }}": value`), with the key
      # required to stand alone (start/whitespace) so `client_id` does not
      # match `xclient_id:`; a `<key>:` inside a value's quoted text must
      # not hijack the Origin.
      module_line = lines[from_idx]
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      if pos = locate_param_key_module_line(lines, from_idx, key, key_needle)
        return pos
      end
      # k=v args folded onto the line(s) after an EMPTY module value
      # (`user:\n    name={{ delete_user }}`): YAML folds everything after
      # the colon into ONE plain scalar, so ansible's string-args layer
      # sees a single string and - like the same-line k=v case above (issue
      # 237) - every key inside it carries the STRING's origin: the first
      # non-space char of the first following non-blank line (issue #311,
      # s2ansible.deluser: with `delete_user` undefined, ansible-core
      # 2.19.11 put the innermost Origin at 4:5 with the caret under
      # `name=`, not at the module key's 3:3). A `key:` first line opens a
      # block-style mapping, which is a different shape: that scan below
      # must keep winning and pointing at the mapping's own value.
      scan = param_key_scan(lines, from_idx)
      if (folded_colon = module_line.index(':')) && module_line[(folded_colon + 1)..].strip.empty?
        module_indent = module_line.size - module_line.lstrip.size
        if (first_idx = scan[:first_nonblank_idx]) && (line = lines[first_idx])
          block_here = (bm = key_needle.match(line)) && (bk = bm.begin(0)) &&
                       (bk == 0 || line[bk - 1].whitespace?) &&
                       (line.size - line.lstrip.size) > module_indent
          if !block_here && index_key_equals(line, key)
            return {first_idx, line.size - line.lstrip.size + 1}
          end
        end
      end
      # k=v args that START on the module line and fold onto deeper lines
      # beneath it (`get_url: url=http://h/x.tgz` / `               dest=` /
      # `               sha256sum={{ ruby_checksum }}`): YAML folds those
      # lines into the same ONE plain scalar, so the string-args layer sees
      # a single string anchored on the module line and, exactly like the
      # same-line k=v case above (issue #237) and the empty-module-value
      # fold above (issue #311), the string carries the Origin: real 2.19
      # names the innermost Origin at the string's start ON the module line
      # even for a key that lives two lines lower (issue #336,
      # live-captured: sha256sum undefined reports the column just after
      # `get_url: `, not the module key's column, not the `sha256sum=` line).
      # The scan ends where the fold can end: a task marker, a blank line,
      # or a line at or above the module key's own column (dash list
      # markers included, which is YAML's own plain-scalar fold boundary).
      # A value opening a flow map (`{`) is a dict shape the `key=` string
      # never folds onto, so those stay with the block-style scans below.
      unless scan[:fold_indices].empty?
        if (fold_colon = module_line.index(':'))
          value_col = value_column(module_line, fold_colon + 1)
          scan[:fold_indices].each do |fold_idx|
            line = lines[fold_idx]
            if index_key_equals(line, key)
              return {from_idx, value_col}
            end
          end
        end
      end
      scan[:block_positions][key]?
    end

    private def param_key_scan(lines : Array(String), from_idx : Int32) : ParamKeyScan
      cache_key = {lines.object_id, from_idx}
      if cached = @param_key_scan_cache[cache_key]?
        return cached[1]
      end
      scan = build_param_key_scan(lines, from_idx)
      @param_key_scan_cache[cache_key] = {lines, scan}
      scan
    end

    private def build_param_key_scan(lines : Array(String), from_idx : Int32) : ParamKeyScan
      module_line = lines[from_idx]
      first_nonblank_idx : Int32? = nil
      fold_indices = [] of Int32
      fold_active = false
      module_key_indent = 0
      if (fold_colon = module_line.index(':'))
        rest = module_line[(fold_colon + 1)..]
        if !rest.strip.empty? && !rest.lstrip.starts_with?('{')
          fold_active = true
          module_key_indent = module_line.index(/[^- \t]/) || 0
        end
      end

      block_positions = {} of String => {Int32, Int32}
      j = from_idx + 1
      while j < lines.size
        line = lines[j]
        break if next_task_marker?(lines, from_idx, line)
        if first_nonblank_idx.nil? && !line.strip.empty?
          first_nonblank_idx = j
        end
        if fold_active
          if line.strip.empty? || (line.size - line.lstrip.size) <= module_key_indent
            fold_active = false
          else
            fold_indices << j
          end
        end
        blocked = Set(String).new
        colon_key_hits(line).each do |(key_text, start_idx, match_end)|
          next if block_positions.has_key?(key_text) || blocked.includes?(key_text)
          if earlier_key_needle_match?(line, key_text, start_idx)
            blocked.add(key_text)
            next
          end
          rest = line[match_end..]
          column = value_column(line, match_end)
          stripped = rest.strip
          pos = {j, column}
          if stripped.empty? || stripped.starts_with?('#')
            key_indent = line.size - line.lstrip.size
            nidx = j + 1
            while nidx < lines.size
              nline = lines[nidx]
              break if next_task_marker?(lines, from_idx, nline)
              if nline.strip.empty? || nline.lstrip.starts_with?('#')
                nidx += 1
                next
              end
              break unless (nline.size - nline.lstrip.size) > key_indent
              pos = {nidx, (nline.size - nline.lstrip.size) + 1}
              break
            end
          end
          block_positions[key_text] = pos
        end
        j += 1
      end

      {first_nonblank_idx: first_nonblank_idx, fold_indices: fold_indices, block_positions: block_positions}
    end

    private def colon_key_hits(line : String) : Array({String, Int32, Int32})
      hits = [] of {String, Int32, Int32}
      search_from = 0
      while (colon = line.index(':', search_from))
        search_from = colon + 1
        p = colon
        while p > 0 && (line[p - 1] == ' ' || line[p - 1] == '\t')
          p -= 1
        end
        if p >= 2 && (line[p - 1] == '"' || line[p - 1] == '\'')
          open = p - 2
          while open >= 0 && line[open] != '"' && line[open] != '\''
            open -= 1
          end
          if open >= 0 && (open == 0 || line[open - 1].whitespace?)
            hits << {line[(open + 1)...(p - 1)], open, colon + 1}
          end
        end
        if p > 0
          start = p
          while start > 0 && !line[start - 1].whitespace?
            start -= 1
          end
          if start < p
            hits << {line[start...p], start, colon + 1}
          end
        end
      end
      hits.sort_by! { |hit| hit[1] }
      hits
    end

    private def earlier_key_needle_match?(line : String, key : String, before : Int32) : Bool
      klen = key.size
      return false if klen == 0 || before <= 0
      i = 0
      while i < before
        if i + klen <= line.size && line[i, klen] == key
          j = i + klen
          while j < line.size && (line[j] == ' ' || line[j] == '\t')
            j += 1
          end
          return true if j < line.size && line[j] == ':'
        end
        ch = line[i]
        if (ch == '"' || ch == '\'') && i + klen + 1 < line.size && line[i + 1, klen] == key
          close = i + 1 + klen
          cq = line[close]
          if cq == '"' || cq == '\''
            j = close + 1
            while j < line.size && (line[j] == ' ' || line[j] == '\t')
              j += 1
            end
            return true if j < line.size && line[j] == ':'
          end
        end
        i += 1
      end
      false
    end

    # One of locate_param_key_position's stacked scans (issue #3295):
    # the module-line strategies, tried in order. Extracted verbatim;
    # the scan ORDER is behavior (see the caller's comments).
    private def locate_param_key_module_line(lines : Array(String), from_idx : Int32, key : String, key_needle : Regex) : {Int32, Int32}?
      module_line = lines[from_idx]
      # A param key that is the module's own name (`ovirt_auth:` under
      # `ovirt_auth:`, issue #599) matches this needle ON the module line
      # itself, but ansible-core 2.19.11 pointed the innermost Origin
      # at that param's VALUE token on its own line there - so a same-line
      # hit only counts after the module key's colon, i.e. only for real
      # flow-style args on the module line, not the module key echoing its
      # own name. A same-line `key:` hit is a flow-map entry (`- debug:
      # {msg: "{{ x }}"}`), and real points the innermost Origin at the
      # entry's VALUE token - its first character, quote included (issue
      # 3108, live-verified vs 2.21.6: `- debug: {msg: "{{ novar1 }}"}`
      # -> column 20, the value's quote; `- debug: {verbosity: 0, msg:
      # "{{ novar2 }}"}` -> column 34, the second entry's OWN value; `-
      # copy: {src: ..., dest: ..., force: "{{ x }}"}` -> column 71, the
      # third entry's value - never the key's column and never the module
      # key). The entry boundary is `{`, `,` or whitespace before the key,
      # so `xclient_id:` is not matched as `client_id` and a free-form
      # string's own `key: x` text keeps the older key-start rule.
      if (m = module_line.match(key_needle)) && (colon_idx = module_line.index(':')) &&
         (key_idx = m.begin(0)) > colon_idx &&
         (boundary = module_line[key_idx - 1]) && (boundary.whitespace? || boundary == '{' || boundary == ',')
        return {from_idx, value_column(module_line, m.end(0))}
      end
      if (key_idx = index_key_equals(module_line, key)) && key_idx > 0 && (colon_idx = module_line.index(':'))
        return {from_idx, value_column(module_line, colon_idx + 1)}
      end
      # k=v args that START on the module line and fold onto deeper lines
      # beneath it (`get_url: url=http://h/x.tgz` / `               dest=` /
      # `               sha256sum={{ ruby_checksum }}`): YAML folds those
      # lines into the same ONE plain scalar, so the string-args layer sees
      # a single string anchored on the module line and, exactly like the
      # same-line k=v case above (issue #237) and the empty-module-value
      # fold above (issue #311), the string carries the Origin: real names
      # the innermost Origin at the string's start ON the module line even
      # for a key that lives two lines lower (issue #336, live-captured:
      # sha256sum undefined reports the column just after `get_url: `, not
      # the module key's column, not the `sha256sum=` line). This strategy
      # runs before the empty-module-value fold above (load-bearing order).
      # The scan ends where the fold can end: a task marker, a blank line,
      # or a line at or above the module key's own column (dash list
      # markers included, which is YAML's own plain-scalar fold boundary).
      # A value opening a flow map (`{`) is a dict shape the `key=` string
      # never folds onto, so those stay with the block-style scans below.
      if fold_colon = module_line.index(':')
        rest = module_line[(fold_colon + 1)..]
        if !rest.strip.empty? && !rest.lstrip.starts_with?('{')
          module_key_indent = module_line.index(/[^- \t]/) || 0
          ((from_idx + 1)...lines.size).each do |idx|
            line = lines[idx]
            break if next_task_marker?(lines, from_idx, line)
            break if line.strip.empty?
            break if (line.size - line.lstrip.size) <= module_key_indent
            if index_key_equals(line, key)
              return {from_idx, value_column(module_line, fold_colon + 1)}
            end
          end
        end
      end
      nil
    end
  end
end
