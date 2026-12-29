require "../executor_vars_context"
require "../../plugin_failure"

module Krikri
  class TaskExecutor
    # The reachability-seed suffix a `lookup('vars', EXPR)`-shaped failing
    # arg contributes: every name EXPR renders to against the task's own
    # vars (the loop item included - real 2.19 evaluates the lookup's term
    # per loop item, so the looked-up var is exactly what its chain
    # follows, issue #505). The whole expansion is best-effort by design:
    # an expression that fails to render (a nested undefined, a lookup
    # that would need a real connection) simply names nothing, never
    # widens the seed and never breaks the error display it runs on.
    private def lookup_vars_seed_suffix(text : String, vars_context : Hash(String, JSON::Any)?) : String
      return "" unless (ctx = vars_context)
      # Hoisted out of the match loop (Refs #3299 perf follow-up): every
      # iteration renders against this same ctx, which nothing here
      # mutates, so one substitutor serves them all.
      substitutor = VarSubstitutor.new(vars: ctx)
      suffix = ""
      pos = 0
      loop do
        m = text.match(/(?:lookup|query)\(\s*(['"])vars\1\s*,/, pos)
        break unless m
        pos = m.end(0)
        begin
          rendered = substitutor
            .substitute("{{ #{balanced_call_arg(text, pos)} }}", strict: false).strip
          if rendered.starts_with?("[") && rendered.ends_with?("]")
            names = JSON.parse(rendered).as_a?.try(&.compact_map(&.as_s?)) || [] of String
          else
            names = [rendered]
          end
          names.each do |name|
            name = name.strip
            suffix += " #{name}" unless name.empty?
          end
        rescue ex
          raise ex unless render_failure?(ex)
          next
        end
      end
      suffix
    end

    # The comma-trailing argument text of a `lookup(`-style call whose
    # open paren's text starts at *from*: everything up to the call's own
    # closing paren, with quoted spans skipped so parens inside string
    # literals never unbalance the count.
    private def balanced_call_arg(text : String, from : Int32) : String
      i = from
      until i >= text.size || !text[i].whitespace?
        i += 1
      end
      depth = 0
      quote = nil
      start = i
      while i < text.size
        char = text[i]
        if quote
          quote = nil if char == quote
        elsif char == '('
          depth += 1
        elsif char == ')'
          break if depth.zero?
          depth -= 1
        elsif char == '\'' || char == '"'
          quote = char
        end
        i += 1
      end
      text[start...i]
    end

    # Stanza 3 and 4's Origins for a template-origin failure under a
    # block-style MAPPING or LIST param: stanza 3's Origin is the block's
    # FIRST entry line, column = indent+1 (a mapping's first key -
    # originally captured on ansible-core 2.19.11 for issue #265's failing
    # docker_container env - or a list's dash itself, captured on
    # issue #323's host_groups at main.yml:11:9), and stanza 4's is the
    # failing value token's first character (quote included - the column
    # formula locate_param_key_position applies, so aligning whitespace
    # before the value is skipped like issue #241's). For a mapping
    # entry the token follows the entry's key+colon; for a plain scalar
    # list item it follows the "- " marker itself (issue #323:
    # `- "{{ var }}"` -> column 11, the quote). Returns nil - and the
    # previous three-stanza block - unless every gate the behaviour
    # depends on matches: the `K:` line carries nothing after its colon
    # (whitespace or a comment only - a flow value keeps the param's own
    # value position), the next non-blank line is deeper than the key, and
    # inside the block (entries until indentation returns to the key's
    # level) some line's value carries the failing `{{ }}` span - named by
    # `var` for the plain-undefined message, or matched from the
    # substitutor's recorded `span` text for every other template-origin
    # failure (issue #803); no such line keeps the param's own position.
    private def mapping_value_failure_origin(lines : Array(String), from_idx : Int32, key : String, var : String?, span : String? = nil, require_unique : Bool = false) : ({ {Int32, Int32}, {Int32, Int32} } | Nil)
      # Same quoted-key tolerance locate_param_key_position applies - a
      # `"{{ item }}":`-style block entry is still a real param entry
      # whose block shape (or lack of one) decides the Origin.
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      key_indent = 0
      key_line_idx = nil
      idx = from_idx + 1
      while idx < lines.size
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (m = key_needle.match(line)) && (key_idx = m.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          remainder = line[m.end(0)..].strip
          if remainder.empty? || remainder.starts_with?('#')
            key_line_idx = idx
            key_indent = line.size - line.lstrip.size
            break
          end
        end
        idx += 1
      end

      first_entry_idx = nil
      if kl = key_line_idx
        eidx = kl + 1
        while eidx < lines.size
          line = lines[eidx]
          if line.strip.empty?
            eidx += 1
            next
          end
          break unless (line.size - line.lstrip.size) > key_indent
          first_entry_idx = eidx
          break
        end
      end
      return nil unless first_entry_idx

      entry_line = lines[first_entry_idx]
      key_origin : {Int32, Int32} = {first_entry_idx, (entry_line.size - entry_line.lstrip.size) + 1}

      unique_match : { {Int32, Int32}, {Int32, Int32} }? = nil
      eidx = first_entry_idx
      while eidx < lines.size
        line = lines[eidx]
        if line.strip.empty? || line.lstrip.starts_with?('#')
          eidx += 1
          next
        end
        # The param's own entries end where indentation returns to the
        # `K:` key's level - anything at or above it belongs to the task
        # (the module's next param, ignore_errors, the next task).
        return nil unless (line.size - line.lstrip.size) > key_indent
        indent = line.size - line.lstrip.size
        dash_item = line.lstrip.starts_with?("- ")
        # A mapping entry's value token follows its key colon; a plain
        # scalar list item's follows the "- " marker itself (issue #323:
        # the quote at main.yml:11:11, aligning whitespace skipped like a
        # mapping entry's). A dash item that is itself a mapping
        # (`- key: "{{ x }}"`) takes its own key's colon, and the same
        # rule applies to entries nested deeper under a mapping key or a
        # list item - exactly where ansible-core 2.19.11 put the
        # fourth-stanza Origin for a nested container (originally live-captured).
        colon = entry_value_colon(line, dash_item ? indent + 1 : 0)
        value_start = colon ? colon + 1 : (dash_item ? indent + 2 : nil)
        if vs = value_start
          value = line[vs..]
          matched = span ? span_text_matches?(value, span) : (var ? template_span_refs_var?(line, var) : false)
          if matched
            found = {key_origin, {eidx, value_column(line, vs)}}
            return found unless require_unique
            # A message-derived name is only a hint: one match is the
            # failing entry, two or more leave it ambiguous and keep the
            # three-stanza block rather than mislabel an Origin.
            return nil if unique_match
            unique_match = found
          end
        end
        eidx += 1
      end
      unique_match
    end

    # The colon that separates a block entry's own key from its value:
    # the first one outside `{{ }}`/`{% %}` spans, quoted strings and
    # flow collections, followed by whitespace or end-of-line the way
    # YAML's own scanner requires. A plain scalar list item
    # (`- "{{ x['a:b'] }}"`) has none, so its value token follows the
    # dash instead.
    private def entry_value_colon(line : String, start : Int32) : Int32?
      depth = 0
      quote = nil
      i = start
      while i < line.size
        char = line[i]
        if q = quote
          if char == '\\'
            i += 2
            next
          elsif char == q
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '{'
          depth += 1
        elsif char == '}'
          depth -= 1 if depth > 0
        elsif char == ':' && depth == 0 && (i + 1 >= line.size || line[i + 1].whitespace?)
          return i
        end
        i += 1
      end
      nil
    end

    # Whether *value* (one block entry's text after its key colon or
    # list dash) carries the failing span the substitutor recorded. The
    # span travels through the container's JSON wire, where a double
    # quote inside the expression is backslash-escaped, and the source
    # may lay the same expression out with different whitespace - both
    # forms are compared, plus a whitespace-insensitive fallback.
    private def span_text_matches?(value : String, span : String) : Bool
      needle = span.strip
      return false if needle.empty?
      return true if value.includes?(needle)
      unescaped = needle.gsub("\\\"", "\"")
      return true if unescaped != needle && value.includes?(unescaped)
      compact = value.gsub(/\s+/, "")
      compact.includes?(needle.gsub(/\s+/, "")) ||
        (unescaped != needle && compact.includes?(unescaped.gsub(/\s+/, "")))
    end

    # The failing member a template-origin message names, when it names
    # one at all: a dict/list attribute miss or a compile-time unknown
    # filter/test. Used only when the substitutor could not record the
    # failing span, always with the unique-match requirement.
    private def failing_name_from_message(inner_msg : String) : String?
      if m = inner_msg.match(/has no attribute '([^']+)'\z/)
        return nil if m[1].empty?
        return m[1]
      end
      if m = inner_msg.match(/No (?:filter|test) named '([^']+)'\.?\z/)
        return m[1]
      end
      nil
    end

    # Stanza 4's Origin for a FLOW-style container param (`K: { ... }` /
    # `K: [ ... ]`, single-line or YAML multi-line): ansible-core
    # 2.19.11 split these into the same four links (originally live-captured;
    # issue #803's block shape is only the common case), with stanza 3
    # keeping the flow value's own first character (the param's own
    # position) and stanza 4 at the failing element's value token - the
    # first non-space character after that element's preceding separator
    # (a key colon, a comma, or the opening bracket). Returns nil when
    # the param isn't a flow container or no line carries the failing
    # span, which keeps the previous three-stanza block.
    private def flow_container_value_failure_origin(lines : Array(String), from_idx : Int32, key : String, span : String?, value_at : {Int32, Int32}? = nil) : {Int32, Int32}?
      return nil unless span
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      key_line_idx = nil
      value_start = nil
      key_indent = 0
      idx = from_idx + 1
      # A mid-line module key's params sit beside it, where this scan of
      # the following lines never looks: the caller knows the value token.
      if value_at && lines[value_at[0]][value_at[1] - 1].in?('{', '[')
        key_line_idx = value_at[0]
        value_start = value_at[1] - 1
        key_indent = lines[key_line_idx].size - lines[key_line_idx].lstrip.size
      end
      while !key_line_idx && idx < lines.size
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (m = key_needle.match(line)) && (key_idx = m.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          rest = line[m.end(0)..]
          stripped = rest.strip
          if stripped.starts_with?('{') || stripped.starts_with?('[')
            key_line_idx = idx
            key_indent = line.size - line.lstrip.size
            value_start = value_column(line, m.end(0)) - 1
            break
          end
        end
        idx += 1
      end
      return nil unless key_line_idx && value_start

      lidx = key_line_idx
      start = value_start
      while lidx < lines.size
        line = lines[lidx]
        if lidx > key_line_idx
          break if line.strip.empty?
          break unless (line.size - line.lstrip.size) > key_indent
        end
        if match_idx = span_match_index(line, span, start)
          return {lidx, flow_element_token_col(line, start, match_idx) + 1}
        end
        lidx += 1
        start = 0
      end
      nil
    end

    # The first index in *line* (at or after *from*) where the failing
    # span's own text occurs. The container's JSON wire backslash-escapes
    # double quotes inside expressions, so the unescaped form is tried
    # too.
    private def span_match_index(line : String, span : String, from : Int32) : Int32?
      needle = span.strip
      return nil if needle.empty?
      search = line[from..]?
      return nil unless search
      if idx = search.index(needle)
        return from + idx
      end
      unescaped = needle.gsub("\\\"", "\"")
      if unescaped != needle && (idx = search.index(unescaped))
        return from + idx
      end
      nil
    end

    # The first non-space character after the separator that opens the
    # failing element: a key's colon, a comma, or the container's own
    # opening bracket. The scan stops at the span's own start so the
    # element's braces/quotes never count as separators.
    private def flow_element_token_col(line : String, start : Int32, match_idx : Int32) : Int32
      last_sep = start - 1
      quote = nil
      i = start
      while i < match_idx && i < line.size
        char = line[i]
        if q = quote
          if char == '\\'
            i += 2
            next
          elsif char == q
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == ':' || char == ',' || char == '[' || char == '{'
          last_sep = i
        end
        i += 1
      end
      tok = last_sep + 1
      while tok < line.size && line[tok].whitespace?
        tok += 1
      end
      tok
    end

    # Whether any `{{ ... }}` expression or `{% ... %}` block tag in
    # *line* names *var* as a whole identifier: substring neighbours
    # must not count (a failing MYSQL_PASSWORD value shapes the Origin, a
    # neighbouring MYSQL_PASSWORDS line must not take its place). Block
    # tags matter for a container entry like `b: "{% if var %}x{% endif
    # %}"`, whose undefined failure ansible also chains one level deeper
    # with the value token's Origin (originally live-captured on 2.19.11).
    private def template_span_refs_var?(line : String, var : String) : Bool
      return false unless line.includes?("{{") || line.includes?("{%")
      word = /\b#{Regex.escape(var)}\b/
      { {"{{", "}}"}, {"{%", "%}"} }.each do |delimiters|
        open, close = delimiters
        pos = 0
        while start = line.index(open, pos)
          stop = line.index(close, start + 2)
          break unless stop
          return true if line[(start + 2)...stop].match(word)
          pos = stop + 2
        end
      end
      false
    end

    # The unique var-layer DEFINITION whose templated own value (a plain
    # `{{ }}` string or a full Jinja template with `{%`/`{#` tags) strictly
    # fails with "'#{missing}' is undefined" - the Origin real
    # 2.19.11 pointed an [ERROR] chain's variable-templating link at when
    # the missing name is reached through such a var (`server_ip: "{{
    # bind_addr }}"` consumed by template:- originally live-captured). Shared with
    # chain_value_failure_stanza (the task-arg finalization chain's
    # fourth stanza): same layer merge, same exactly-one-match
    # protection - ambiguous or lineage-less definitions (extra vars,
    # inventory) yield nil so no origin ever gets mislabeled.
    private def undef_chain_var_origin(task : Task, missing : String, reachable_from : String? = nil, first_leaf : Bool = false, host : Host? = nil) : FileVarOrigin?
      value_failure_var_origin(task, "'#{missing}' is undefined", skip_key: missing, required_text: missing, reachable_from: reachable_from, first_leaf: first_leaf, host: host)
    end

    # The DEFINING site real pins a conditional failure's bare missing-name
    # record at (see ConditionalUndefinedCause): a var-layer definition whose
    # own value fails to render on that name, else the task's own `vars:`
    # entry that reads it. BOTH conditional emitters - the when:/until: chain
    # here and assert's that: chain in ResultDisplay - resolve through this
    # one method, so they agree on the site and on when a third record exists
    # at all (issue #2417).
    private def conditional_undefined_cause_origin(task : Task, missing : String, reachable_from : String?) : FileVarOrigin?
      origin = undef_chain_var_origin(task, missing, reachable_from: reachable_from) ||
               task_var_reference_origin(task, missing, reachable_from: reachable_from)
      return nil unless origin && origin.column > 0 && File.file?(origin.path)
      origin
    end

    # The task's own `vars:` entry whose VALUE reads *missing* as a whole
    # identifier - real labels a chain cause reached through such a value at
    # that value's own source position when no var-layer DEFINITION of the
    # missing name exists to point at (issue #2378:
    # `vars: {json_item: "{{ item | from_json }}"}` under a `when:` reading
    # json_item, with `item` the task's never-bound loop variable, pins the
    # cause at the json_item value - live-verified vs 2.21.6). nil when no
    # single entry matches, so an ambiguous shape keeps the two-record block
    # undef_chain_var_origin's own scan leaves it with.
    private def task_var_reference_origin(task : Task, missing : String, reachable_from : String? = nil) : FileVarOrigin?
      return nil if reachable_from && reachable_from.matches?(/(?<![A-Za-z0-9_])#{Regex.escape(missing)}(?![A-Za-z0-9_])/)
      matches = [] of FileVarOrigin
      task.vars.each do |key, value|
        next if key == missing
        raw = value.raw
        next unless raw.is_a?(String) && whole_identifier_text?(raw, missing)
        origin = task.vars_origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
      end
      matches.size == 1 ? matches[0] : nil
    end

    # The unique var-layer DEFINITION whose templated own value (a plain
    # `{{ }}` string or a full Jinja template with `{%`/`{#` tags)
    # strictly fails with EXACTLY *message* - the general form of the
    # "'x' is undefined" scan above, also reached for failures whose
    # message is the value's own text (`undef(hint=...)`'s hint,
    # deekayen.cert_checker round 5460361's validate-args [ERROR]
    # chain). Same layer merge, same exactly-one-match protection -
    # ambiguous or lineage-less definitions (extra vars, inventory)
    # yield nil so no origin ever gets mislabeled.
    # REACHABLE_FROM: the failing param's raw text, when the caller knows
    # it - real 2.19.11 resolved a chain's Origin through the vars the
    # failing arg actually references, transitively, so sibling vars
    # failing with the SAME message but unreachable from that arg don't
    # make the origin ambiguous (issue #36: a role default
    # `jail_name: '{{ jail_net_ip }}'` plus an unrelated role var also
    # mentioning `jail_net_ip` kept the stanza hidden). nil (callers
    # without the param text) keeps the previous all-layers behaviour.
    private def value_failure_var_origin(task : Task, message : String, skip_key : String? = nil, required_text : String? = nil, reachable_from : String? = nil, first_leaf : Bool = false, host : Host? = nil) : FileVarOrigin?
      # include_vars values sit below -e, so -e is left out here and
      # applied after them.
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      merge_author_var_layers(task, merged, origins, include_extra: false)
      # include_vars: file values are baseB - final words below extra vars -
      # and their per-key origins point at the included file's own value
      # lines, so a chain stanza reached through an included var (issue
      # 415: dotnet_deps loaded from vars/Ubuntu.yml) is only findable
      # with this layer merged; its siblings the failing leaf references
      # (dotnet_libcurl) are included vars too, so without it the leaf's
      # re-render fails "'dotnet_libcurl' is undefined" and never
      # reproduces the dict-miss message the scan must match exactly.
      if h = host
        included = @included_vars[h.name]?
        merge_var_layer(merged, origins, included, included ? @included_var_origins[h.name]? : nil)
      end
      merge_var_layer(merged, origins, @extra_vars, @extra_var_origins)

      # The lazy-dict miss comes from subscripting the `groups` magic var,
      # which no var layer carries - without it the re-render fails on
      # `'groups' is undefined` instead and never reproduces the message.
      # The same applies to the NON-empty subscript miss on the same magic
      # var: `groups` is always defined in real ansible, so
      # injecting it only lets the exactly-one-match scan below see the
      # actual dict-miss failure rather than a spurious undefined.
      # A plain "'x' is undefined" needs it for the same reason: a
      # definition that subscripts `groups` with an unset key fails on that
      # KEY's own variable (`groups[pacemaker_cluster_group]`,
      # skriptfabrik.pacemaker's vars/main.yml, issue #2410), and without
      # `groups` the re-render blames the magic var instead, matching no
      # definition and hiding the chain link real ansible prints.
      if message.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object'") ||
         message.starts_with?("object of type '") ||
         message.matches?(/\A'[A-Za-z_][A-Za-z0-9_]*' is undefined\z/)
        merged["groups"] ||= JSON::Any.new(build_groups)
      end

      # A dict-attribute miss can bottom out in a FACT rather than any
      # var layer (issue #587: `ansible_env.TEMP` on a Linux host) -
      # facts live outside every layer merged above, so without them the
      # re-render of the defining value fails with "'x' is undefined"
      # instead of the dict-miss and the scan never reproduces the
      # message. Facts sit at ansible's lowest precedence, so they never
      # override a var layer's own value here.
      if h = host
        if facts = @facts[h.name]?
          facts.each { |key, value| merged[key] ||= value }
        end
        # The same facts under the `ansible_facts.<name>` spelling
        # (issue #3023: a defining value that subscripts a literal dict
        # with `ansible_facts.os_family` failed its re-render on
        # `'ansible_facts' is undefined` and lost the chain's third
        # record; real's `ansible_facts` dict is the unprefixed fact
        # keys, always present even when empty).
        merged["ansible_facts"] ||= JSON::Any.new(facts_dict_for(h.name))
        # The same gap for a miss that bottoms out in a HOSTVARS entry
        # (`hostvars[inventory_hostname]['ansible_' + iface]` on a host
        # without that interface): real names the per-host HostVarsVars
        # wrapper, and neither `hostvars` nor the `inventory_hostname`
        # that selects the entry is carried by a var layer (issue #1846,
        # mrlesmithjr.ansible_freeipa_server's freeIPA_server_ip_address).
        if message.starts_with?("object of type '")
          merged["hostvars"] ||= JSON::Any.new(build_hostvars)
          merged["inventory_hostname"] ||= JSON::Any.new(h.name)
        end
        # Registered results sit outside every var layer too, and a
        # definition that reads one is the same shape (#2346:
        # buluma.perforce's `_perforce_key_dir: "{{
        # _perforce_rpm_key_dir.path }}"`, whose re-render without the
        # registered dict failed "'_perforce_rpm_key_dir' is undefined"
        # instead of the attribute miss the message names). Only names no
        # layer defines are added, so no candidate's own resolution
        # changes - the registered value is only there for the re-render.
        if message.starts_with?("object of type '")
          @registered_vars[h.name]?.try(&.each { |key, value| merged[key] ||= value })
        end
      end

      reachable = candidate_reachable_keys(merged, reachable_from)

      # One substitutor for the whole scan (Refs #3299 perf follow-up):
      # merged is fully built above and only read below, so the
      # per-candidate `VarSubstitutor.new` needs no fresh instance.
      substitutor = VarSubstitutor.new(vars: merged)
      matches = [] of {String, FileVarOrigin, String?}
      merged.each do |key, value|
        next if skip_key && key == skip_key
        next if reachable && !reachable.includes?(key)
        raw = value.raw
        if raw.is_a?(String)
          # Block-tag values qualify too (issue #418,
          # andrewrothstein.openjdk's openjdk_install_subdir mixes `{{ }}`
          # spans with a `{% if openjdk_app == "jre" %}` tag and bottoms
          # out at 'openjdk_app' is undefined - real 2.19.11 still pointed
          # the chain's inner Origin at that definition). The pre-filter
          # only keeps the strict re-render off non-templated text; the
          # exact-message match below, not this gate, is what keeps a
          # candidate from being mislabeled.
          next unless (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
                      !UnsafeValues.verbatim?(raw)
          next if required_text && !whole_identifier_text?(raw, required_text)
          next if raw.includes?("lookup(") || raw.includes?("query(")
          origin = origins[key]?
          next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
          begin
            substitutor.substitute(raw, strict: true)
          rescue e : UndefinedVariableError
            next unless e.message == message
            matches << {key, origin, raw}
          rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
            # A filter NAME the engine cannot resolve is a Jinja compile
            # failure, which every caller words with the "Syntax error in
            # template: " prefix; a filter that WAS found and raised
            # (FilterFailureError) is a runtime failure no definition scan
            # should claim.
            next if e.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError)
            next unless TemplateSyntaxErrorText.wrap(e.message.to_s) == message
            matches << {key, origin, raw}
          rescue e : VariableSubstitutor::UnknownTestError
            next unless TemplateSyntaxErrorText.wrap(e.message.to_s) == message
            matches << {key, origin, raw}
          rescue ex
            raise ex unless render_failure?(ex)
            # A `{%`-bearing value can fail to render in ways no
            # undefined-name report describes (a template syntax error);
            # the scan only runs on error-display paths, so such a
            # candidate just drops out.
            nil
          end
        else
          # A container-typed definition (a list of lazily-templated
          # items, a dict of templated values): the failing link lives in
          # a LEAF, and real's lineage points the innermost stanza at the
          # LEAF's own source position (issue #218:
          # `docker_users: ["{{ sudoer }}"]` under `when: docker_users`
          # -> Origin at the item, defaults main.yml:31:5 - not the
          # `docker_users:` key line). The same gates as the string scan
          # apply per leaf; the exactly-one-match rule protects against
          # ambiguity the same way.
          origin = origins[key]?
          next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
          next unless leaf_pos = failing_container_leaf_pos(key, value, message, required_text, merged, origin.path, substitutor, first_leaf: first_leaf)
          matches << {key, FileVarOrigin.new(origin.path, leaf_pos[0], leaf_pos[1]), nil}
        end
      end
      matches = innermost_failing_vars(matches, merged) if matches.size > 1
      matches.size == 1 ? matches[0][1] : nil
    end

    # Narrows several definitions whose strict render fails with the SAME
    # message down to the INNERMOST one, which is the definition real
    # ansible's chain stanza names: templating a value that reads another
    # failing definition raises INSIDE that other value, so the failing
    # templating operation is the one whose own declaration sits deepest
    # (live-verified vs 2.21.6: `a: "{{ b }}"` / `b: "{{ d.missing }}"`
    # consumed by `loop: "{{ a }}"` reports b's value token, both for a
    # bare source and for one behind a filter chain, issue #2432). The
    # chain can pass through INTERMEDIATE definitions that do not
    # themselves mention the missing name (issue #2995:
    # `environment_path: "{{ envs_path }}/{{ project_name }}--{{ branch }}"`
    # reaches `project_home: "...{{ project_name }}"` via `envs_path:
    # "{{ project_home }}/envs"`), so reachability is transitive over the
    # merged var values rather than a direct mention check. Only
    # candidates a candidate can reach can be ruled out, so independent
    # definitions failing alike (or mutually referencing ones) stay
    # ambiguous (no origin rather than a mislabeled one), and a container
    # leaf carries no text to inspect and therefore keeps the ambiguity it
    # had.
    private def innermost_failing_vars(matches : Array({String, FileVarOrigin, String?}), merged : Hash(String, JSON::Any)) : Array({String, FileVarOrigin, String?})
      referenced = {} of String => Set(String)
      matches.each do |(key, _, text)|
        next unless text
        referenced[key] = transitively_referenced_var_keys(merged, text)
      end
      matches.reject do |(key, _, text)|
        next false unless text
        reach = referenced[key]?
        next false unless reach
        matches.any? do |(other_key, _, other_text)|
          next false if other_key == key
          next false unless reach.includes?(other_key)
          other_reach = other_text ? referenced[other_key]? : nil
          !(other_reach && other_reach.includes?(key))
        end
      end
    end

    # Keys in *merged* reachable by following variable references through
    # *seed*'s text and the intermediate string values, with Jinja string
    # literals stripped so `select('search', 'rel=.last.')` cannot pass
    # for a reference. The stripping applies only to string literals
    # INSIDE template spans (`{{ }}`/`{% %}`) and to quoted literals in a
    # bare expression seed (a `when:`-style clause): a seed that is
    # itself quoted source text (`"{{ nvm_user }}"`, the raw keyword
    # value line) keeps its identifiers, because those outer quotes are
    # YAML/keyword-value quoting, not Jinja literals (issue #3290's
    # regression: blanking them emptied the reachable set and the
    # defaults definition fell out of the candidate scan).
    private def transitively_referenced_var_keys(merged : Hash(String, JSON::Any), seed : String) : Set(String)
      reachable = Set(String).new
      frontier = [] of String
      scan_var_references(seed, merged, reachable, frontier)
      until frontier.empty?
        raw = merged[frontier.shift].raw
        next unless raw.is_a?(String)
        scan_var_references(raw, merged, reachable, frontier)
      end
      reachable
    end

    # The identifiers *text* references, for the reachability BFS above:
    # one pass that drops Jinja string literals (and `{# #}` comments)
    # and keeps everything else - template-span code, bare-expression
    # code, and the plain text a seed carries outside any span (a
    # `lookup('vars', ...)` seed suffix names vars there). A quote opens
    # a literal only where a Jinja string could start: inside a span, or
    # outside one when the previous character is not part of a word (so
    # an apostrophe in template-file prose cannot swallow a span) - and
    # never outside a span when the quoted region itself holds a template
    # (the keyword-value source line above, or an inline-dict param's
    # `"password": "{{ grid_pass }}"`): that is source quoting, and the
    # template inside it is a real reference. A literal opened OUTSIDE a
    # span also ends at the newline, so prose quotes in a template file
    # cannot swallow the rest of the file either.
    private def scan_var_references(text : String, merged : Hash(String, JSON::Any), reachable : Set(String), frontier : Array(String)) : Nil
      code = String.build do |io|
        size = text.size
        i = 0
        in_template = false
        in_comment = false
        quote : Char? = nil
        triple = false
        quote_in_template = false
        while i < size
          ch = text[i]
          if in_comment
            if ch == '#' && text[i + 1]? == '}'
              in_comment = false
              i += 2
            else
              i += 1
            end
            next
          end
          if q = quote
            if ch == '\n' && !quote_in_template && !triple
              quote = nil
              next
            end
            if triple
              if ch == q && text[i + 1]? == q && text[i + 2]? == q
                quote = nil
                triple = false
                i += 3
              else
                i += 1
              end
            elsif ch == '\\'
              i += 2
            elsif ch == q
              quote = nil
              i += 1
            else
              i += 1
            end
            next
          end
          if !in_template && ch == '{' && (nxt = text[i + 1]?)
            case nxt
            when '{', '%'
              in_template = true
              i += 2
              next
            when '#'
              in_comment = true
              i += 2
              next
            end
          end
          if in_template && ch == '}' && text[i + 1]? == '}'
            in_template = false
            i += 2
            next
          end
          if in_template && ch == '%' && text[i + 1]? == '}'
            in_template = false
            i += 2
            next
          end
          if (ch == '\'' || ch == '"') && (in_template || !word_char?(i > 0 ? text[i - 1] : nil)) &&
             (in_template || !quoted_region_has_template?(text, i))
            quote = ch
            quote_in_template = in_template
            triple = text[i + 1]? == ch && text[i + 2]? == ch
            i += triple ? 3 : 1
            next
          end
          io << ch
          i += 1
        end
      end
      code.scan(/[A-Za-z_][A-Za-z0-9_]*/).each do |match|
        id = match[0]
        frontier << id if merged.has_key?(id) && reachable.add?(id)
      end
    end

    private def word_char?(ch : Char?) : Bool
      return false unless ch
      ch.alphanumeric? || ch == '_'
    end

    # Whether the quoted region starting at *from* (a quote character)
    # contains a template delimiter before its matching close quote -
    # the shape of a seed whose outer quotes are source quoting around
    # a template (`"{{ nvm_user }}"`), as opposed to a Jinja string
    # literal that merely starts the text.
    private def quoted_region_has_template?(text : String, from : Int32) : Bool
      quote = text[from]
      j = from + 1
      while j < text.size
        ch = text[j]
        if ch == '\\'
          j += 2
          next
        end
        return true if ch == '{' && (nxt = text[j + 1]?) && (nxt == '{' || nxt == '%' || nxt == '#')
        break if ch == quote
        j += 1
      end
      false
    end

    # The source position of the unique string leaf inside a container
    # var's value whose strict render fails with EXACTLY *message* - the
    # leaf's own mark in the defining file's YAML source map (an item of
    # a list, a dict value), the position real 2.19.11's lineage pointed
    # the innermost chain stanza at for a failure reached through the
    # container. nil on zero failing leaves - or, without FIRST_LEAF, on
    # multiple ones - or when the file's source map has no unambiguous
    # node for the leaf's path: the exactly-one-match rule every origin
    # scan here follows, so no origin is ever mislabeled. With FIRST_LEAF
    # set, the FIRST failing leaf in document order wins instead: real
    # templates the container's leaves in document order and stops at the
    # first failure, so for a loop source reaching a container with
    # several failing leaves that first one is the Origin it reports
    # (issue #359) - a scan that stopped on ambiguity would mislabel the
    # stanza at an unrelated var instead.
    private def failing_container_leaf_pos(key : String, value : JSON::Any, message : String, required_text : String?, vars : Hash(String, JSON::Any), file_path : String, substitutor : VarSubstitutor, first_leaf : Bool = false) : {Int32, Int32}?
      suffixes = [] of String
      collect_failing_leaf_paths(value, message, required_text, vars, [] of String, suffixes, substitutor)
      # FIRST_LEAF skips the exactly-one requirement: collect walks in
      # document order, so suffixes[0] is real's first failing leaf.
      return nil if suffixes.empty?
      return nil if suffixes.size > 1 && !first_leaf
      map = cached_yaml_source_map(file_path)
      positions = map.all_suffix_at?("#{key}/#{suffixes[0]}")
      return nil unless positions.size == 1
      positions[0]
    end

    # The "<key>/<index>"-style path suffixes of every string leaf inside
    # *value* whose strict render fails with EXACTLY *message*, walked in
    # the container's own shape (list indices, dict keys, nested
    # containers recurse). The same gates as the string scan above apply
    # per leaf; a scan failure of any other kind is skipped, never
    # propagated - this scan only runs on error-display paths.
    private def collect_failing_leaf_paths(value : JSON::Any, message : String, required_text : String?, vars : Hash(String, JSON::Any), path : Array(String), matches : Array(String), substitutor : VarSubstitutor) : Nil
      case raw = value.raw
      when Array
        raw.each_with_index do |item, idx|
          collect_failing_leaf_paths(item, message, required_text, vars, path + [idx.to_s], matches, substitutor)
        end
      when Hash
        raw.each do |key, item|
          collect_failing_leaf_paths(item, message, required_text, vars, path + [key], matches, substitutor)
        end
      when String
        return unless (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
                      !UnsafeValues.verbatim?(raw)
        return if required_text && !whole_identifier_text?(raw, required_text)
        return if raw.includes?("lookup(") || raw.includes?("query(")
        begin
          substitutor.substitute(raw, strict: true)
        rescue e : UndefinedVariableError
          matches << path.join("/") if e.message == message
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
      end
    end

    # Real's chain Origin stays unambiguous when a candidate value only
    # mentions the missing name inside a LONGER identifier: with
    # `acme_certificate_domains: '{{ domains }}'` missing `domains`,
    # `acme_certificate_key_name`'s value (which names
    # `acme_certificate_domains`) is not a second defining site the way
    # a bare substring match would make it (issue #500) - real still
    # reports the fourth chain stanza, so the scan must count the name
    # as a whole identifier only.
    # The index of the next `key=` occurrence in *line* standing as a
    # whole token - at the line start or right after whitespace - or nil.
    # A first hit embedded in a longer identifier (`xkey=1 key=2` for key
    # `key`) is skipped for the next occurrence instead of failing the
    # whole branch the way a single first-occurrence `index` did.
    private def index_key_equals(line : String, key : String, from : Int32 = 0) : Int32?
      needle = "#{key}="
      pos = from
      while (idx = line.index(needle, pos))
        return idx if idx == 0 || line[idx - 1].whitespace?
        pos = idx + 1
      end
      nil
    end

    private def whole_identifier_text?(raw : String, required_text : String?) : Bool
      return true unless required_text
      word = @whole_identifier_regex_cache[required_text] ||=
        Regex.new("(?<![A-Za-z0-9_])#{Regex.escape(required_text)}(?![A-Za-z0-9_])")
      raw.matches?(word)
    end

    # The unique var-layer DEFINITION whose raw value is an encrypted
    # vault blob the supplied secrets cannot open - the Origin real
    # 2.19.11 pointed an arg-finalization [ERROR] chain's undecryptable-
    # variable link at, the `!vault` token of the defining vars file
    # (originally live-captured). Same layer merge and exactly-one-match protection
    # as value_failure_var_origin; each candidate blob is probed through
    # the substitutor so a secret that DOES decrypt it drops out, and an
    # ambiguous or lineage-less definition yields nil so no origin gets
    # mislabeled.
    private def vault_value_failure_origin(task : Task, key : String, host : Host) : FileVarOrigin?
      seed = task.params[key]?
      return nil unless seed.is_a?(String)
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      # A vars_files entry can hold the failing `!vault` value too (issue #196).
      merge_author_var_layers(task, merged, origins,
        vars_files: load_vars_files(host),
        vars_files_origins: @vars_files_origins_cache[vars_files_cache_key(host)]?)

      reachable = candidate_reachable_keys(merged, seed)
      # One substitutor for the whole probe scan (Refs #3299 perf
      # follow-up): merged is fully built above and only read below.
      substitutor = VarSubstitutor.new(vars: merged)
      matches = [] of FileVarOrigin
      merged.each do |name, value|
        next if reachable && !reachable.includes?(name)
        raw = value.raw
        next unless raw.is_a?(String) && raw.includes?("$ANSIBLE_VAULT")
        origin = origins[name]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        begin
          substitutor.substitute(raw, strict: true)
        rescue VarSubstitutor::UndecryptableVaultError
          matches << origin
        rescue ex
          raise ex unless render_failure?(ex)
          next
        end
      end
      matches.size == 1 ? matches[0] : nil
    end

    # Keys of MERGED transitively reachable from a failing param's text:
    # the identifiers named in the seed text itself, then - through each
    # reached var's own string value - the identifiers that var names,
    # until nothing new appears (a visited set, so definition cycles
    # terminate). Anything undefined in MERGED (the missing name itself)
    # drops out here; only existing candidate layers survive.
    private def candidate_reachable_keys(merged : Hash(String, JSON::Any), seed : String?) : Set(String)?
      return nil unless seed
      transitively_referenced_var_keys(merged, seed)
    end

    # The _ansible_undef_chain_origin ResultDisplay asks for: a template
    # action's undefined-variable failure (the crash-shaped one, see
    # ActionResult#crash_failure's *undef_chain*) points its second chain
    # link at the failing VALUE's DEFinition (`server_ip: "{{ bind_addr
    # }}"`) rather than the template file, exactly matching real's chain
    # for the same playbook (originally captured on 2.19.11). nil = leave
    # the crash shape's template-file default in place (no unique origin
    # to show).
    # REACHABLE_FROM: the failing template's own source text when the caller
    # knows it, so the definition scan only considers vars that template can
    # actually reach (see value_failure_var_origin).
    private def undef_chain_origin_block(task : Task, bare_msg : String, template_path : String? = nil, *, reachable_from : String? = nil) : String?
      if bare_msg.starts_with?(DO_TAG_SYNTAX_PREFIX)
        origin = do_tag_var_origin(task, bare_msg, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      if m = TemplateSyntaxErrorText.unknown_filter_name(bare_msg)
        origin = unknown_filter_var_origin(task, m, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      if m = TemplateSyntaxErrorText.unknown_test_name(bare_msg)
        origin = unknown_test_var_origin(task, m, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      m = bare_msg.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
      return nil unless m
      origin = undef_chain_var_origin(task, m[1], reachable_from)
      return nil unless origin
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    DO_TAG_SYNTAX_PREFIX = TemplateSyntaxErrorText.wrap(Krikri::TemplateDoTagScanner::UNKNOWN_TAG_DO)

    # The layered role-var merge used by the var-definition origin scans
    # below (do_tag/unknown-filter/unknown-test): real's author-layer
    # precedence order (see #merge_author_var_layers), returning
    # {merged values, per-name origins}.
    private def merged_role_var_layers(task : Task) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      merge_author_var_layers(task, merged, origins)
      {merged, origins}
    end

    # The unique var-layer definition whose own text holds a `{% do %}` tag
    # failing with EXACTLY *message* - ansible-core compiles the value when
    # the template reads it and points the chain's inner Origin at that
    # definition (live-verified, issue #322: defaults/main.yml's
    # `chainsmith_cert_files: |`). Same exactly-one-match rule as the other
    # origin scans, so an ambiguous definition yields nil.
    # Many role vars can carry the same `{% do %}` failure; ansible names the
    # one the template actually reads, so definitions whose key the template
    # *source* mentions win when exactly one does.
    private def do_tag_var_origin(task : Task, message : String, template_path : String? = nil) : FileVarOrigin?
      merged, origins = merged_role_var_layers(task)
      bare = TemplateSyntaxErrorText.detail(message)
      source = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      matches = [] of FileVarOrigin
      named = [] of FileVarOrigin
      merged.each do |key, value|
        raw = value.raw
        next unless raw.is_a?(String) && Krikri::TemplateDoTagScanner.do_tag_error(raw) == bare
        origin = origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
        named << origin if source && source.matches?(/(?<![A-Za-z0-9_])#{Regex.escape(key)}(?![A-Za-z0-9_])/)
      end
      return named[0] if named.size == 1
      matches.size == 1 ? matches[0] : nil
    end

    # The var-layer definition whose own value uses the unknown filter the
    # supplied *name* failed with: ansible-core compiles the variable when
    # the template reads it, so the same uncaught TemplateAssertionError
    # chain shape as the {% do %} case points its inner Origin at that
    # definition (originally live-verified vs 2.19.11, issue #709 - vars/main.yml's
    # `x | version_compare('9','>=')`, the caret at the value token). Same
    # layered merge and exactly-one-match protection as do_tag_var_origin.
    # Many role vars can carry the same filter name; ansible names the one
    # the template reads FIRST, so among definitions whose key the template
    # source mentions the earliest first-occurrence wins, and only when the
    # template names none of them does a sole match stand.
    private def unknown_filter_var_origin(task : Task, filter_name : String, template_path : String? = nil) : FileVarOrigin?
      unknown_name_var_origin(task, Regex.new("\\|\\s*#{Regex.escape(filter_name)}(?![A-Za-z0-9_.])"), template_path)
    end

    # Same scan for a test NAME (`x is bogus_test`, `x is not bogus_test`):
    # Jinja resolves test names at compile time just like filter names, so
    # the chain real prints has the identical shape (live-verified vs
    # 2.21.6, the caret at the defining value token).
    private def unknown_test_var_origin(task : Task, test_name : String, template_path : String? = nil) : FileVarOrigin?
      unknown_name_var_origin(task, Regex.new("\\bis\\s+(?:not\\s+)?#{Regex.escape(test_name)}(?![A-Za-z0-9_.])"), template_path)
    end

    private def unknown_name_var_origin(task : Task, use_pattern : Regex, template_path : String?) : FileVarOrigin?
      merged, origins = merged_role_var_layers(task)
      source = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      matches = [] of FileVarOrigin
      named = [] of {FileVarOrigin, Int32}
      merged.each do |key, value|
        raw = value.raw
        next unless raw.is_a?(String) && raw.matches?(use_pattern)
        origin = origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
        if source && (m = source.match(/(?<![A-Za-z0-9_])#{Regex.escape(key)}(?![A-Za-z0-9_])/))
          named << {origin, m.begin(0)}
        end
      end
      return named.min_by(&.[1])[0] unless named.empty?
      matches.size == 1 ? matches[0] : nil
    end

    # The executor-side hook the three action-failure result builder sites
    # call (execute_task_once, the batched loop, the handler loop): nil
    # unless the carrying result is an undefined-chain template failure
    # whose var scan resolved.
    private def undef_chain_result_origin(task : Task, action_result : ActionResult, host : Host? = nil) : String?
      return nil unless action_result.undef_chain?
      detail = action_result.error_detail?
      return nil unless detail
      undef_chain_origin_block(task, detail, action_result.error_origin?) ||
        attribute_miss_value_origin(task, detail, action_result.error_origin?, host)
    end

    # debug:'s `var:` expression failures are ACTION-level exceptions (see
    # DEBUG_VAR_EXPRESSION_PREFIX): real 2.21.6 dumps the fatal line msg-only
    # while the REGISTERED result keeps changed: false, and when the failing
    # value is itself an unrendered variable whose DEFINITION reproduces the
    # inner failure (a `{% do %}` tag in its text, an undefined name it
    # reaches) the [ERROR] chain gains one more segment pointing at that
    # definition - live-verified on both shapes, and absent for a failure
    # with no template origin of its own (a missing lookup plugin only fails
    # when rendered, so the chain stops at the `var:` value).
    private def shape_debug_var_expression_failure(task : Task, result : JSON::Any) : Nil
      hash = result.as_h?
      return unless hash
      detail = hash["_ansible_error_detail"]?.try(&.as_s?)
      return unless detail && detail.starts_with?(DEBUG_VAR_EXPRESSION_PREFIX)
      return unless debug_task?(task)
      hash["_ansible_task_error_msg_only"] = JSON::Any.new(true)
      hash["_ansible_register_changed"] = JSON::Any.new(false)
      inner = detail[DEBUG_VAR_EXPRESSION_PREFIX.size..]
      # A trust refusal is raised by evaluate_expression against the argument
      # itself, so its second and third chain records both sit at the var:
      # value token (real's obj is the finalized value carrying that
      # Origin). There is no deeper variable-definition record to look for.
      if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
        origin = hash["_ansible_debug_untrusted_origin"]?.try(&.as_s?)
        if !origin && (raw_var = task.params["var"]?) &&
           (bare = raw_var.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/))
          # A bare reference whose target value is itself a template renders
          # to an untrusted string; real blames that value's declaration.
          origin = ResultDisplay.variable_definition_origin(task.source_file, bare[1])
        end
        origin ||= ResultDisplay.task_param_value_origin(task, "var") ||
                   ResultDisplay.module_defaults_param_value_origin(task, task.module_name || "debug", "var")
        return unless origin
        hash["_ansible_var_chain_inner"] = JSON::Any.new(inner)
        hash["_ansible_var_chain_origin"] = JSON::Any.new(origin)
        return
      end
      if inner.starts_with?("Error rendering template: ")
        detail = inner["Error rendering template: ".size..]
        if origin = value_failure_var_origin(task, detail, reachable_from: task.params["var"]?)
          hash["_ansible_var_chain_inner"] = JSON::Any.new(inner)
          hash["_ansible_var_chain_origin"] = JSON::Any.new(
            ErrorBlock.origin_context(origin.path, origin.line, origin.column))
          return
        end
      end
      # A filter/test plugin that wrapped an underlying Python exception
      # chains one more Origin-less stanza behind the `var:` token's own
      # record, exactly like the task-arg finalization chain splits it
      # (issue #3609: hash's hashlib ValueError, strftime's rejected epoch,
      # reverse's iterable check, json_query's UnknownFunctionError). The
      # split wording is shared through PluginFailure so the two surfaces
      # cannot drift.
      wrapper, plugin_cause = Krikri::PluginFailure.split_chain(inner)
      if plugin_cause
        hash["_ansible_debug_var_plugin_wrapper"] = JSON::Any.new(wrapper)
        hash["_ansible_debug_var_plugin_cause"] = JSON::Any.new(plugin_cause)
        return
      end
      origin = undef_chain_origin_block(task, inner)
      return unless origin
      hash["_ansible_var_chain_inner"] = JSON::Any.new(inner)
      hash["_ansible_var_chain_origin"] = JSON::Any.new(origin)
    end

    # The template action's attribute-miss crash ("object of type 'dict'
    # has no attribute 'iteritems'", issue #451 chris1984.motd): the
    # failing expression lived in a VARIABLE's own template value - the
    # role default read through `{{ motd_content }}` in the template file,
    # so the walk marked the value as a chain-undefined leaf carrying that
    # message and the engine raised it on consumption - and real 2.19.11
    # pointed the chain's "caused by" Origin at that value's DEFINITION
    # (defaults/main.yml:14:15, caret at the value token), not the
    # template file the undefined-chain fallback keeps. The template
    # file's own source seeds the reachability filter, so a miss that
    # happened in the TEMPLATE file itself - real keeps the template-file
    # Origin there, live-verified - finds no var-layer candidate the
    # template never references and keeps the fallback.
    private def attribute_miss_value_origin(task : Task, detail : String, template_path : String?, host : Host?) : String?
      return nil unless detail.matches?(/\Aobject of type '.+?' has no attribute '.+?'\z/)
      seed = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      origin = value_failure_var_origin(task, detail, reachable_from: seed, host: host, first_leaf: true)
      return nil unless origin
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    # The author-written layers every origin scan merges, lowest precedence
    # first, in the order of real VariableManager.get_vars (2.21.6, #3294):
    # play-wide role defaults, this role's defaults, play vars, vars_files,
    # play-wide (exported) role vars, this role's own vars, task vars, -e.
    # Host-scoped layers are the caller's to add.
    private def merge_author_var_layers(task : Task, merged : Hash(String, JSON::Any), origins : Hash(String, VarOrigin), include_extra : Bool = true, vars_files : Hash(String, JSON::Any)? = nil, vars_files_origins : Hash(String, VarOrigin)? = nil) : Nil
      merge_var_layer(merged, origins, @all_role_defaults, @all_role_default_origins)
      merge_var_layer(merged, origins, @dyn_public_defaults, @dyn_public_default_origins)
      merge_var_layer(merged, origins, task.role_defaults, task.role_default_origins)
      merge_var_layer(merged, origins, @play_vars, @play_var_origins)
      merge_var_layer(merged, origins, vars_files, vars_files_origins)
      merge_var_layer(merged, origins, @all_role_vars, @all_role_var_origins)
      merge_var_layer(merged, origins, @dyn_public_vars, @dyn_public_var_origins)
      merge_var_layer(merged, origins, task.role_vars, task.role_var_origins)
      merge_var_layer(merged, origins, task.vars, task.vars_origins)
      merge_var_layer(merged, origins, @extra_vars, @extra_var_origins) if include_extra
    end

    private def merge_var_layer(merged : Hash(String, JSON::Any), origins : Hash(String, VarOrigin), values : Hash(String, JSON::Any)?, layer_origins : Hash(String, VarOrigin)?) : Nil
      return unless values
      values.each do |key, value|
        merged[key] = value
        if (lo = layer_origins) && (o = lo[key]?)
          origins[key] = o
        end
      end
    end
  end
end
