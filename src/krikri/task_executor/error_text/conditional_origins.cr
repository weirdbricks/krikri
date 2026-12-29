require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # ansible-core 2.19 tracks each templated value's source origin
    # ("data lineage") and labels a non-boolean conditional error with
    # where the tested value was DEFINED:
    #   "Conditional result (True) was derived from value of type 'str'
    #   at '/path/playbook.yml:5:12'. Conditionals must have a boolean
    #   result."
    # With a host in scope the position comes from var_origin_for - the
    # same layer-resolution the template-error warning block already
    # uses, so a role defaults/vars definition (round 5210000,
    # ktechmidas.openvpn's `when:` on a role default) is labeled just
    # like a play-var one, and a value whose winning layer has no file
    # origin (registered result, fact, set_fact, CLI -e, inventory line)
    # stays undecorated rather than mislabeled with a file position real
    # wouldn't print. The host-less fallback keeps the original narrow
    # shape (the playbook file's own play vars, via YamlSourceMap).
    # Full lineage (deeper chains) is still not tracked; when the
    # variable isn't found the message is returned unchanged, never
    # guessed at. A compound when: expression has no single defining
    # var, so real's lineage there labels the when: token itself -
    # handled below for the one captured shape ('int', issue #21).
    # `clause_key`/`clause_raw` name the conditional clause whose strict
    # result is being decorated ("when" by default): the RUNTIME-sourced
    # and compound-expression branches below locate the ORIGINATING
    # clause's value token, so changed_when:/failed_when: and until:
    # callers pass their own clause key and raw text, not the when: shape.
    private def decorate_conditional_value_origin(*args, **options) : String
      # A value from a JSON file is named by path alone.
      positioned_conditional_value_origin(*args, **options).gsub(/ at '([^'\n]+?)(?::\d+){1,2}'/) do |match|
        ErrorBlock.positionless_source?($1) ? " at '#{$1}'" : match
      end
    end

    private def positioned_conditional_value_origin(task : Task, msg : String, host : Host? = nil, operand : String? = nil, clause_key : String = "when", clause_raw : String? = nil, loop_item : JSON::Any? = nil, loop_index : Int32? = nil, vars : Hash(String, JSON::Any)? = nil) : String
      return msg unless msg.includes?("Conditionals must have a boolean result")
      return msg if msg.includes?(" at '") || msg.includes?(" at \"")
      # A YAML null's strict check reports no origin: real 2.19 has no
      # datatag on a NoneType value, so `vars: {nullvar: }` behind
      # `when: nullvar` (or a compound `users_group is defined and
      # users_group` with a null `users_group:`) is labeled
      # `at '<unknown>'` - no file position, unlike every other tested
      # type (issue #342, originally live-verified 2.19).
      if msg.includes?("was derived from value of type 'NoneType'")
        return with_origin_clause(msg, "'<unknown>'")
      end
      context : Hash(String, JSON::Any)? = vars
      context_for = ->(h : Host) : Hash(String, JSON::Any) do
        if existing = context
          existing
        else
          built = build_vars_context(task, h)
          context = built
          built
        end
      end
      # A when: LIST (and a merged import_tasks: when:, issue #325) is
      # strict-checked per CLAUSE in evaluate_when_items, so the raised
      # failure belongs to the remembered failing clause and real's
      # lineage labels that clause's tested value's defining site -
      # a bare child `when: packages_accept` behind a truthy import
      # when: is labeled defaults/main.yml:3:18, not the child task's
      # when: token the joined string produced. A compound failing
      # clause has no single defining var and keeps the when-token
      # labeling the compound branch below already gives the joined
      # condition.
      raw = if operand
              operand
            elsif task.when_condition_list
              @last_failed_when_clause || task.when_condition.to_s.strip
            else
              task.when_condition.to_s.strip
            end
      # A looped task's when: reading the item (`when: item.when`) tests the
      # ITEM FIELD's own value, so ansible 2.19's data lineage labels the
      # strict failure with where THAT value was defined: the item's
      # `<key>:` value token inside the task's literal inline loop: list
      # (originally live-verified vs 2.19.11: two failing items report their OWN
      # item's `when:` value token - play.yml:20:17 and 23:17 - not the
      # task's when: token the compound branch below gives). Only a
      # literal inline list has per-item source positions to locate; a
      # templated loop: (or an unlocatable item) keeps the existing
      # fallback rather than guessing.
      if host && loop_index &&
         (m = raw.match(/\A\s*item(?:\.([A-Za-z_][A-Za-z0-9_]*)|\[\s*(?:'([^']+)'|"([^"]+)")\s*\])\s*\z/)) &&
         (key = m[1]? || m[2]? || m[3]?) &&
         (pos = loop_item_value_position(task, key, loop_index))
        return with_origin_clause(msg, "'#{pos[0]}:#{pos[1]}:#{pos[2]}'")
      end
      # A value a runtime YAML parse produced keeps the position of its own
      # node INSIDE the parsed document, and the parse has no path to name
      # (from_yaml parses a string, never a file), so real prints
      # `'<unknown>:<line>:<col>'` for a conditional testing it (issue
      # 2195, live-verified vs 2.21.6).
      if (h = host) && (parsed = parsed_document_origin(h, raw, context_for))
        return with_origin_clause(msg, "'#{parsed}'")
      end
      # Real templates a conditional written as one whole `{{ }}` span
      # before compiling the rendered text as an expression, and a bare
      # name (or a pass-through chain over one) keeps the value's own data
      # lineage through that render: `when: "{{ n }}"` labels the `n: 0`
      # token exactly as `when: n` does. Resolve the inner expression so
      # the same origin branch runs; clause-token fallbacks below still
      # scan for the original wrapper text.
      source_raw = raw
      if (inner = whole_span_template_expression(raw))
        raw = inner
      end
      # Real's data lineage looks through balanced outer parens: a bare
      # variable spelled `when: (x)` still tests x's own value and is
      # labeled with its defining site (live-verified vs 2.21.6, issue
      # 2980 tomhesse.traefik).
      raw = strip_chain_operand(raw)
      unless raw.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        return decorate_compound_conditional_origin(task, msg, host, raw, source_raw, clause_key, clause_raw, context_for)
      end
      if h = host
        origin = template_chain_origin(task, h, raw, context_for.call(h))[:origin]
        case origin
        when FileVarOrigin
          # Inventory host/group vars are stored line-only (no column), and
          # real's lineage for an inventory-defined value also names just the
          # file and line (` at '<inv.ini>:1'`), so a columnless origin is
          # still a usable one - only the column is dropped, not the clause.
          return with_origin_clause(msg, "'#{origin.path}:#{origin.line}'") if origin.column <= 0
          return with_origin_clause(msg, "'#{origin.path}:#{origin.line}:#{origin.column}'")
        when TextVarOrigin
          # Real's CLI-extra-var lineage: `at "<CLI option '-e'>"` -
          # double quotes, no position (originally live-verified 2.19.11).
          return msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
            "was derived from value of type '#{$1}' at \"#{origin.label}\""
          end
        when RuntimeVarOrigin
          # Registered result or gathered fact: real's lineage labels
          # the conditional's own when: token position (originally
          # live-verified 2.19.11). Same failing-clause fallback as the compound branch
          # above: a when: LIST caller passes no clause_raw, and the
          # joined when_condition string matches no list item (issue
          # 547).
          return msg unless (tok = when_token_position(task, clause_key, clause_raw || source_raw))
          return msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
            "was derived from value of type '#{$1}' at '#{tok[0]}:#{tok[1]}:#{tok[2]}'"
          end
        else
          return msg
        end
      end
      path = @playbook_file
      return msg unless path && File.file?(path)
      return msg unless pos = bare_var_definition_pos(path, task, raw)
      msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
        "was derived from value of type '#{$1}' at '#{path}:#{pos[0]}:#{pos[1]}'"
      end
    end

    # decorate_conditional_value_origin's compound-operand branch
    # (issue #3295): extracted verbatim - the pass-through checks
    # keep their exact order (default-filter ident, subscripted
    # default leaf, deciding bare operand, imported when: token,
    # plain dotted/subscripted leaf, then the when:-token fallback).
    private def decorate_compound_conditional_origin(task : Task, msg : String, host : Host?, raw : String, source_raw : String, clause_key : String, clause_raw : String?, context_for : Proc(Host, Hash(String, JSON::Any))) : String
      # ansible's `default` filter is a pass-through for a defined
      # variable, so the conditional's tested value keeps that
      # variable's own lineage: real 2.19 labels its strict-conditional
      # error with the variable's DEFINING position, not the when: token
      # (issue #251, HUIT-AcademicTechnology-Ops.ansible-role-splunk-
      # universal-forwarder: role-defaults `splunk_uf_inputs_conf_
      # template: inputs.conf.j2` behind `var | default(false)` was
      # labeled defaults/main.yml:21:33 by real and tasks/main.yml:54:9
      # by us). An EMPTY-string value keeps that lineage too: real
      # 2.19.11 labeled `gitlab_version: ""` (role default) behind
      # `when: gitlab_version | default(false)` with the default's own
      # value position, not the when: token (issue #877, JonasPammer.
      # gitlab - we printed tasks/main.yml:38:9 where real printed
      # defaults/main.yml:10:17). The ONE-argument spelling passes a
      # defined value through whatever its type, so a tested container
      # keeps its lineage too: `when: ntpd_provider_defaults |
      # default(false)` over an include_vars:-loaded dict is labeled with
      # the dict's own value position in the included file, not the
      # when: token (issue #1600, stafwag.ntpd - live-verified vs
      # 2.21.6). The filter's boolean form (`d(fallback, true)`) only
      # substitutes for a FALSY value, so a tested container's lineage
      # still isn't followed (only a string was, as before). An
      # undefined variable, or a fresh fallback value, has no lineage to
      # follow, and when even a pass-through value's origin can't be
      # found, the compound when:-token labeling below stays in charge
      # rather than guessing. The chain walk below reaches the same
      # helper for a `NAME | d(...)` operand that DECIDES an and/or
      # chain, so both spellings resolve one way only.
      if (h = host) && (ident = default_pass_through_variable(task, h, raw, context_for))
        return decorate_conditional_value_origin(task, msg, h, ident, clause_key, clause_raw, vars: context_for.call(h))
      end
      # The same pass-through rule reaches a subscripted/dotted operand
      # (`repositories['ubuntu'] | default(false)`): the tested value is
      # the subscripted leaf's own, so real labels the leaf's DEFINING
      # site - the sequence start of the `ubuntu:` list
      # (issue #627, arillso.repositories' looped "include subtasks
      # repository"), not the when: token the compound branch below
      # gives. A leaf the context can't resolve (or a non-file base
      # origin) has no definable site and stays with the compound
      # branch rather than guessing.
      if (h = host) && (parts = subscripted_default_operand_parts(raw)) &&
         defined_subscripted_leaf?(task, h, parts, context_for) &&
         (leaf = dotted_leaf_origin(task, h, parts, context_for.call(h))).is_a?(FileVarOrigin) && leaf.column > 0
        return with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
      end
      # An and/or chain returns one operand's own value, so real labels
      # the error with that operand variable's defining origin
      # (`nvm_dir and not nvm_profile` with both "" -> nvm_dir's play-var
      # position, originally live-verified 2.19.11).
      if (h = host) && (deciding = deciding_bare_operand(task, h, raw, context_for))
        return decorate_conditional_value_origin(task, msg, h, deciding, clause_key, clause_raw, vars: context_for.call(h))
      end
      # A block: child a static import inlined needs no own-file scan:
      # the failing compound clause's token lives in the IMPORTING file
      # (the parser stamps every block descendant with the import's
      # clause positions, issue #333, ivansible.lin_rclone's install.yml
      # block child behind main.yml's
      # `when: lin_rclone_mounts |d([],true)` - real prints
      # ` at '<main.yml>:5:9'`). The failing clause text is exactly a
      # recorded import clause's key, so the lookup pins real's
      # importing-file position where the own-file scan below finds
      # nothing (no such text exists in the child's file at all). Only
      # when: callers consult it: the map holds import when: clauses
      # only, and an until:/changed_when:/failed_when: query must not
      # borrow a coincident when: text's position.
      if clause_key == "when" &&
         (clause_origin = task.imported_when_origins.try { |origins| origins[source_raw]? }) &&
         File.file?(clause_origin[0])
        return with_origin_clause(msg, "'#{clause_origin[0]}:#{clause_origin[1]}:#{clause_origin[2]}'")
      end
      # An unfiltered dotted/subscripted operand (`aws_ec2_hostname.
      # tag_based`) tests that LEAF's own stored value, so real's
      # lineage labels where the leaf was written, not the when: token
      # the compound branch below gives: mateothegreat.aws_ec2_hostname's
      # role-default mapping `aws_ec2_hostname: {tag_based: "true"}`
      # behind `when: aws_ec2_hostname.tag_based` is labeled
      # defaults/main.yaml:2:14 by real (issue #1395). A leaf whose base
      # variable has no file origin (registered result, fact, loop item)
      # or whose position can't be located keeps the when-token labeling
      # rather than guessing.
      if (h = host) && (parts = plain_path_operand_parts(raw)) &&
         (leaf = dotted_leaf_origin(task, h, parts, context_for.call(h))).is_a?(FileVarOrigin) && leaf.column > 0
        return with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
      end
      # Any other compound when: (`x is defined and x|length`,
      # `lst | d([], true)`): the tested value is created by the
      # expression itself, and real reports the when: value token's
      # position - the same position as the second Origin: block,
      # whatever the value's type (int, str, list, ... live-verified).
      # A when: LIST caller passes no clause_raw, so the locator must
      # get the remembered FAILING clause's text: the joined
      # when_condition string matches no list item, the locate fails,
      # and the `at '...'` lineage clause silently drops out of the
      # message (issue #547, lean_delivery.gitlab_runner's
      # `gitlab_ci_token | length` clause).
      if (tok = when_token_position(task, clause_key, clause_raw || source_raw))
        return with_origin_clause(msg, "'#{tok[0]}:#{tok[1]}:#{tok[2]}'")
      end
      return msg
    end

    # The inner expression of a conditional written as one whole `{{ }}`
    # template span, or nil for any other operand. Nested template markers
    # mean the delimiters belong to several spans (or a statement), not one
    # whole-span template.
    private def whole_span_template_expression(raw : String) : String?
      text = raw.strip
      return nil unless text.size > 4 && text.starts_with?("{{") && text.ends_with?("}}")
      inner = VarSubstitutor.whole_span_expression(text)
      return nil if inner.empty?
      return nil if inner.includes?("{{") || inner.includes?("}}") ||
                    inner.includes?("{%") || inner.includes?("%}") ||
                    inner.includes?("{#") || inner.includes?("#}")
      inner
    end

    # `msg` with " at <location>" appended to its "was derived from value
    # of type 'T'" clause (location already quoted).
    private def with_origin_clause(msg : String, location : String) : String
      return msg unless (type_match = msg.match(/was derived from value of type '([a-zA-Z]+)'/))
      clause = "was derived from value of type '#{type_match[1]}'"
      msg.sub(clause, "#{clause} at #{location}")
    end

    # The innermost variable a stored single-variable template chain leads
    # to, with that variable's own origin. ansible's data lineage follows a
    # stored value that is itself a single-variable template: with
    # `gitlab_cond: "{{ gitlab_flag }}"` and `when: gitlab_cond`, real
    # labels the error with the INNERMOST source value's defining position
    # (where gitlab_flag's literal was written), not the templated var's
    # own line - originally live-verified vs 2.19.11 (issue #151). The `| default(...)`
    # spelling chains the same way, and a test of a LEAF of such a value
    # (`rsync_server_paths.dirs.log.path` behind a role default
    # `rsync_server_paths: "{{ _rsync_server_paths }}"`, issue #2445) lands
    # on the innermost source's own leaf token too.
    #
    # Every origin reader - the bare `when: name` arm and the dotted
    # `name.leaf` path arm alike - follows the chain through here, so one
    # value is labelled the same site whichever spelling tested it. When
    # the chain cannot be followed further the current name keeps its own
    # origin: an inner var with no defined origin is left in place rather
    # than guessed at.
    private def template_chain_origin(task : Task, host : Host, name : String, vars : Hash(String, JSON::Any)) : NamedTuple(name: String, origin: VarOrigin?)
      origin = var_origin_for(task, host, name, runtime_marker: true)
      TEMPLATE_CHAIN_MAX_DEPTH.times do
        # A set_fact's stored context value is already rendered, so a
        # chain rooted at a set_fact (`repo_url: "{{ __repo_url }}"`)
        # never followed past it through the context value alone -
        # and real 2.19's lineage for such a value still names the
        # INNERMOST source, the line the template finally reads
        # (issue #508: `repo_url | default(false)` behind one set_fact
        # was labeled with the set_fact value token where real points
        # at the vars file's own `__repo_url` line). When the current
        # var's winning origin is its recorded set_fact one, read the
        # value token's own source text instead: a token that is a
        # single-variable template continues the chain, anything else
        # keeps the set_fact origin (an inner var with no origin does
        # the same). Identity comparison, not value equality: only the
        # recorded set_fact entry proves the value really came from
        # the set_fact task, not from a higher-precedence layer
        # shadowing the same name.
        sf_origin = @set_fact_origins[host.name]?.try(&.[name]?)
        set_fact_token : String? = nil
        if sf_origin.is_a?(FileVarOrigin) && sf_origin.column > 0 &&
           origin.is_a?(FileVarOrigin) && origin.same?(sf_origin) &&
           File.file?(sf_origin.path) &&
           (line_text = cached_file_lines(sf_origin.path)[sf_origin.line - 1]?) &&
           sf_origin.column - 1 < line_text.size
          token = line_text[sf_origin.column - 1..].strip
          # a trailing comment is not part of the value token
          token = token.sub(/\s+#.*\z/, "")
          # a quoted scalar keeps its quoting out of the template check
          token = unquote_matching_quotes(token) || token
          set_fact_token = token
        end
        value = set_fact_token || vars[name]?.try(&.raw)
        break unless value.is_a?(String)
        m = value.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:\|\s*default\([^)]*\)\s*)?\}\}\s*\z/)
        break if m.nil?
        inner = var_origin_for(task, host, m[1], runtime_marker: true)
        break if inner.nil?
        name = m[1]
        origin = inner
      end
      {name: name, origin: origin}
    end

    # The origin real reports for a conditional whose tested value came out
    # of a YAML document parsed AT RUNTIME, or nil when this operand is not
    # such a value.
    #
    # ansible-core tags every node a YAML parse builds with its position
    # inside the parsed text, and `from_yaml` parses a string rather than a
    # file, so that tag has no path to name - an Origin that prints as
    # `<unknown>:<line>:<column>`. A conditional testing the node then
    # reports where the node sits in the document (live-verified vs 2.21.6:
    # the `auth_token` value at line 4 column 15 of a teleport config is
    # labelled `at '<unknown>:4:15'`, a mapping at `<unknown>:4:3`, a flow
    # sequence at its own `[`).
    #
    # The tag survives only while the tested value IS that node: a filter
    # that builds a new value drops it, so the caller keeps the when-token
    # labelling for those (see #parsed_document_preserving_filter?).
    private def parsed_document_origin(host : Host, raw : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (operand = document_path_operand(raw))
      parts, filters = operand
      leaf = path_leaf_value(context_for.call(host)[parts[0]]?, parts[1..])
      return nil unless leaf
      return nil unless filters.all? { |filter| parsed_document_preserving_filter?(filter, leaf.as_s?) }
      return nil unless (document = parsed_document_text(host, parts[0], context_for))
      return nil unless (pos = YamlSourceMap.scan(document).at?(parts[1..].join("/")))
      "<unknown>:#{pos[0]}:#{pos[1]}"
    end

    # A conditional operand's base variable, its `.key`/`['key']` access
    # chain and the filters applied to it (`old_conf.teleport.auth_token |
    # string` -> {["old_conf", "teleport", "auth_token"], ["string"]}; a
    # bare `old_conf` -> {["old_conf"], []}), nil for any other shape: a
    # compound expression, an access whose key is itself an expression, or
    # nothing this decoration can follow.
    private def document_path_operand(raw : String) : {Array(String), Array(String)}?
      chain = VariableSubstitutor::FilterEngine.split_chain(raw.strip)
      return nil if chain.empty?
      return nil unless (m = chain[0].match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)*)\z/))
      {path_access_parts(m[1], m[2]), chain[1..]}
    end

    # The value *keys* reach below the container *node*, nil when the path
    # does not resolve in this scope (an undefined name, a missed key).
    private def path_leaf_value(node : JSON::Any?, keys : Array(String)) : JSON::Any?
      keys.each do |key|
        node = node.try(&.as_h?).try(&.[key]?)
        return nil unless node
      end
      node
    end

    # Whether *filter* hands its argument through unchanged, keeping the
    # parse tag on it. `default`/`d` (`default(...)` passes a defined value
    # through) and `mandatory` are pass-throughs whatever the value;
    # `string` re-renders a str as itself but builds a NEW str from
    # anything else, so it preserves the tag only over a string
    # (live-verified vs 2.21.6: `...auth_token | string` over a str keeps
    # `<unknown>:4:15`, `old_conf.teleport | string` over a dict and
    # `...auth_token | trim` print the when token).
    private def parsed_document_preserving_filter?(filter : String, leaf_string : String?) : Bool
      return true if filter == "mandatory" || filter.matches?(/\A(?:default|d)\s*\(.*\)\z/m)
      !leaf_string.nil? && filter == "string"
    end

    # The YAML text whose parse produced *name*'s value, or nil when the
    # value did not come from one. Only a `{{ ... | from_yaml }}` set_fact:
    # write records the text it parsed (a YAML file loaded by
    # include_vars: keeps its own file origin instead, and a literal
    # container never went through a parser at all).
    #
    # The text is recovered by re-READING the filter chain's input half -
    # `old_conf_raw['content'] | b64decode` in the role that raised this -
    # in the same scope a re-render would use. Only a plain variable path
    # feeding argument-free filters is re-read: a call in the chain can run
    # a command or reach outside the variables (`pipe`, `lookup`), and
    # recovering the text must never repeat such a side effect.
    private def parsed_document_text(host : Host, name : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (write = VarSubstitutor.set_fact_value_text(host.name, name))
      stripped = write.strip
      return nil unless stripped.size > 4 && stripped.starts_with?("{{") && stripped.ends_with?("}}")
      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.includes?("{{")
      chain = VariableSubstitutor::FilterEngine.split_chain(inner)
      return nil if chain.size < 2
      return nil unless chain[-1].matches?(/\A(?:ansible\.builtin\.)?from_yaml(?:_all)?\z/)
      return nil unless chain[0].matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)*\z/)
      return nil unless chain[1...-1].all? { |segment| segment.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?\z/) }
      value = begin
        VariableSubstitutor::JinjaRenderer.new(context_for.call(host).dup, decode: true).evaluate_value!(chain[0...-1].join(" | "))
      rescue
        # Best-effort probe: any failure means no recorded document text.
        return
      end
      value.try(&.as_s?)
    end

    # The variable whose own stored value a `default`-pass-through operand
    # tests, or nil when *operand* is not that shape.
    #
    # ansible's `default`/`d` filter hands a DEFINED value back unchanged, so
    # an operand spelled `NAME | d(...)` tests NAME's own value and real
    # labels the strict non-boolean failure with NAME's DEFINING site, exactly
    # as a bare `NAME` would (issue #2418, debops-contrib.etckeeper: the
    # deciding operand of `(vcs == 'git' and vcs_user|d() and vcs_email|d())`
    # is the empty role-default string, which real labels
    # defaults/main.yml:98:22 and we labelled with the when: token). Both the
    # whole-expression spelling and the and/or chain's deciding operand
    # resolve through this one helper, so the two can never disagree.
    #
    # An undefined variable, or the boolean `d(fallback, true)` form over a
    # falsy non-string, yields the FILTER's fresh fallback value - no lineage
    # to follow - so those stay nil.
    private def default_pass_through_variable(task : Task, host : Host, operand : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (m = operand.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s*\|\s*d(?:efault)?\s*\((.*)\)\s*\z/m))
      ident = m[1]
      value = context_for.call(host)[ident]? || return nil
      return nil unless default_arg_count(m[2]) == 1 || value.raw.is_a?(String)
      var_origin_for(task, host, ident, runtime_marker: true) ? ident : nil
    end

    # The number of top-level (quote/bracket aware) arguments in a
    # `default(...)` filter's text - 0 for an empty text, 1 for the plain
    # `default(fallback)` spelling this decoration follows as a pass-through.
    private def default_arg_count(args : String) : Int32
      text = args.strip
      return 0 if text.empty?
      depth = 0
      quote : Char? = nil
      count = 1
      text.each_char do |char|
        if open = quote
          quote = nil if char == open
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '(' || char == '[' || char == '{'
          depth += 1
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1
        elsif char == ',' && depth == 0
          count += 1
        end
      end
      count
    end

    # The path parts of a subscripted/dotted `default`-pass-through operand
    # (`repositories['ubuntu'] | default(false)` -> ["repositories",
    # "ubuntu"], `n.a | d(false)` -> ["n", "a"]), nil for any other shape -
    # only the pass-through spelling this decoration mirrors is matched,
    # so a subscript key that is itself an expression falls through.
    private def subscripted_default_operand_parts(raw : String) : Array(String)?
      return nil unless (m = raw.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)+)\s*\|\s*d(?:efault)?\s*\(.*\)\s*\z/))
      path_access_parts(m[1], m[2])
    end

    # The path parts of an UNFILTERED dotted/subscripted operand
    # (`aws_ec2_hostname.tag_based` -> ["aws_ec2_hostname", "tag_based"],
    # `roles['db'].port` -> ["roles", "db", "port"]), nil for any other
    # shape: a filter chain, a compound expression, or a subscript key
    # that is itself an expression (no single key to look up).
    private def plain_path_operand_parts(raw : String) : Array(String)?
      return nil unless (m = raw.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)+)\s*\z/))
      path_access_parts(m[1], m[2])
    end

    # A base variable name plus its rendered `.key`/`['key']` access
    # chain, as the nested-key path YamlSourceMap keys positions by.
    private def path_access_parts(base : String, access : String) : Array(String)
      parts = [base]
      access.scan(/(?:\[\s*(?:'([^']+)'|"([^"]+)")\s*\])|\.([A-Za-z_][A-Za-z0-9_]*)/) do |access_match|
        # A dot access leaves the bracket alternatives' groups unmatched,
        # so every group must be read optionally.
        key = access_match[1]? || access_match[2]? || access_match[3]?
        parts << key if key
      end
      parts
    end

    # Whether the subscripted leaf actually resolves in the host's context:
    # `default(...)` only passes through a DEFINED value, so an unresolvable
    # path means the tested value was the fallback (no lineage to follow).
    # The base name is resolved through the same single-variable template
    # chain the leaf's origin lookup follows (template_chain_origin), so a
    # `repos: "{{ _repos }}"` indirection over an include_vars:-loaded dict
    # still counts as defined - the caller's origin lookup would otherwise
    # be skipped and the leaf's file position lost (issue #2445).
    private def defined_subscripted_leaf?(task : Task, host : Host, parts : Array(String), context_for : Proc(Host, Hash(String, JSON::Any))) : Bool
      context = context_for.call(host)
      node = context[template_chain_origin(task, host, parts[0], context)[:name]]?
      return false unless node
      parts[1..].each do |key|
        node = node.as_h?.try(&.[key]?)
        return false unless node
      end
      true
    end

    # assert:'s non-bool that: failure carries the same " at '...'"
    # lineage clause real 2.19 labels the fatal msg with for when: - the
    # tested value's defining site - but the action plugin has no route
    # to var_origin_for, so the result carries the failing item's raw
    # text (_ansible_that_raw) and the executor adds the clause here, on
    # the way through apply_changed_failed_when. A bare identifier goes
    # through the same decoration the when: path applies (play var, role
    # default, CLI -e, runtime values); a dotted/subscripted
    # `name.key.more` reference points at the nested key's VALUE token in
    # the file that supplies `name` (dotted_leaf_origin's own rule,
    # reached through the same single-variable template chain the when:
    # path follows); a `x | default(...)`
    # pass-through keeps the operand var's own lineage whatever its
    # type. When nothing can be located reliably, the msg is returned
    # undecorated - never guessed at.
    private def decorate_assert_that_origin(task : Task, result : JSON::Any, host : Host) : JSON::Any
      hash = result.as_h? || return result
      # A whole-template value's cause Origin is the VALUE's defining site,
      # not the `that:` token: `{{ emptyv }}` pins the empty string at
      # emptyv's declaration, and a top-level whole-template LIST
      # replacement's non-string item pins that sequence element's token.
      # This runs here because only the executor's origin pass has the host
      # and the author-defined var layers; the display layer later reads the
      # resolved block off _ansible_that_cause_override.
      override = if expr = hash["_ansible_that_cause_expr"]?.try(&.as_s?)
                   resolve_assert_that_cause_override(task, host, result, expr)
                 end
      out = result
      if (raw = hash["_ansible_that_raw"]?.try(&.as_s?)) &&
         (msg = hash["msg"]?.try(&.as_s?)) &&
         msg.starts_with?("Task failed: Conditional result") &&
         !msg.includes?(" at '") && !msg.includes?(" at \"")
        source_item = raw.strip.gsub(/\A["']|["']\z/, "")
        # A whole-template `that:` item (`{{ intv }}`, `{{ dictv }}`) keeps
        # the lineage of the value its expression resolves, just like a
        # bare `when: "{{ var }}"`: unwrap the single span before the
        # variable-origin branches, while the source token remains the
        # fallback for a compound expression.
        item = whole_span_template_expression(source_item) || source_item
        context : Hash(String, JSON::Any)? = nil
        context_for = ->(h : Host) : Hash(String, JSON::Any) do
          if existing = context
            existing
          else
            built = build_vars_context(task, h)
            context = built
            built
          end
        end
        decorated : String? = nil
        if (parts = plain_path_operand_parts(item)) &&
           (leaf = dotted_leaf_origin(task, host, parts, context_for.call(host))) &&
           leaf.is_a?(FileVarOrigin) && leaf.column > 0
          decorated = with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
        elsif (name = default_pass_through_variable(task, host, item, context_for)) &&
              (origin = var_origin_for(task, host, name, runtime_marker: true)) &&
              (clause_body = assert_that_origin_clause(task, origin, item))
          decorated = with_origin_clause(msg, clause_body)
        elsif (deciding = deciding_bare_operand(task, host, item, context_for)) &&
              (origin = var_origin_for(task, host, deciding, runtime_marker: true)) &&
              (clause_body = assert_that_origin_clause(task, origin, item))
          decorated = with_origin_clause(msg, clause_body)
        elsif item.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
          # A bare identifier (and its single-template lineage chain):
          # decorate_conditional_value_origin's bare branch already renders
          # every origin shape, the runtime fallback included.
          candidate = decorate_conditional_value_origin(task, msg, host,
            operand: item, clause_key: "that", clause_raw: source_item, vars: context_for.call(host))
          decorated = candidate != msg ? candidate : nil
        elsif (tok = when_token_position(task, "that", source_item))
          # Any other compound has no single defining var: real labels the
          # failing that: item's own token (originally live-verified vs 2.19.11:
          # `that: [flag ~ 'suffix']` with play var flag: '' reports the
          # item line, exactly like when:'s own compound rule).
          decorated = with_origin_clause(msg, "'#{tok[0]}:#{tok[1]}:#{tok[2]}'")
        end
        if decorated && decorated != msg
          updated = out.as_h.dup
          updated["msg"] = JSON::Any.new(decorated)
          out = JSON::Any.new(updated)
        end
      end
      if override
        updated = out.as_h.dup
        updated["_ansible_that_cause_override"] = JSON::Any.new(override)
        out = JSON::Any.new(updated)
      end
      out
    end

    # assert:'s that: chain prints the same bare missing-name record a when:
    # clause does when the name was reached through a failing variable VALUE
    # (ConditionalUndefinedCause), pinned at that value's defining site. The
    # display path is a static class with no var layers, so the resolved
    # Origin is rendered here and rides the result (a stripped _ansible_ key
    # the chain builder picks up), resolved through the same
    # conditional_undefined_cause_origin the when: chain uses (issue #2417).
    private def attach_assert_that_cause_origin(task : Task, result : JSON::Any) : JSON::Any
      # A native-null/None conditional has no Origin of its own: real's
      # SourceContext.from_value(None) drops the cause Origin block (the
      # empty-conditional help folds onto the cause line instead), even
      # when the item itself came from a located `that:` token.
      return result if result["_ansible_that_nil"]?.try(&.as_bool?) == true
      index = result["_ansible_that_index"]?.try(&.as_i64?) || return result
      msg = result["msg"]?.try(&.as_s?) || return result
      inner = strip_task_failed_prefix(msg)
      raw = ResultDisplay.assert_that_raw_text(task, index.to_i) || return result
      missing = ConditionalUndefinedCause.missing_name(inner, raw) || return result
      origin = conditional_undefined_cause_origin(task, missing, raw) || return result
      hash = result.as_h.dup
      hash["_ansible_that_cause_origin"] = JSON::Any.new(
        ErrorBlock.origin_context(origin.path, origin.line, origin.column))
      JSON::Any.new(hash)
    end

    # The defining-site Origin block for a whole-template assert that:
    # value carried as _ansible_that_cause_expr (plus an optional sequence
    # index for a top-level whole-template list replacement). Only a plain
    # variable / dotted path with a file origin can be placed; anything
    # else returns nil so the caller keeps the failing item's own token.
    private def resolve_assert_that_cause_override(task : Task, host : Host, result : JSON::Any, expr : String) : String?
      trimmed = expr.strip
      if inner = whole_span_template_expression(trimmed)
        trimmed = inner
      end
      parts = plain_path_operand_parts(trimmed) ||
              (trimmed.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) ? [trimmed] : nil)
      return nil unless parts
      origin = var_origin_for(task, host, parts[0])
      return nil unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
      path_parts = parts[1..].dup
      index = result["_ansible_that_cause_index"]?.try(&.as_i64?)
      if index
        path_parts << index.to_s
      end
      map = cached_yaml_source_map(origin.path)
      pos : YamlSourceMap::Pos? = if path_parts.empty?
        {origin.line, origin.column}
      else
        descend_yaml_source_map(map, origin.line, origin.column, path_parts)
      end
      if pos.nil? && index && path_parts.size == 1
        suffix = "#{parts.join("/")}/#{index}"
        matches = map.all_suffix_at?(suffix)
        pos = matches.first if matches.size == 1
      end
      return nil unless pos
      ErrorBlock.origin_context(origin.path, pos[0], pos[1])
    rescue
      nil
    end

    # The quoted " at ..." clause body for a resolved VarOrigin on the
    # assert that: path - the same shapes decorate_conditional_value_
    # origin's bare branch renders, with a runtime-sourced value (no
    # defining site) falling back to the failing that: item's own token,
    # exactly as the when: path labels its own clause token there.
    private def assert_that_origin_clause(task : Task, origin : VarOrigin, raw : String) : String?
      case origin
      when FileVarOrigin
        origin.column <= 0 ? "'#{origin.path}:#{origin.line}'" : "'#{origin.path}:#{origin.line}:#{origin.column}'"
      when TextVarOrigin
        "\"#{origin.label}\""
      else
        return nil unless (tok = when_token_position(task, "that", raw))
        "'#{tok[0]}:#{tok[1]}:#{tok[2]}'"
      end
    end

    # The variable operand whose own value an `a and b` / `a or b` chain
    # returned (first falsy for `and`, first truthy for `or`), or nil when the
    # chain mixes operators, the deciding operand is a fresh value of its own
    # (a comparison's bool, a filter/call result) or the variable is
    # unresolvable. A `NAME is defined` operand is transparent to the chain's
    # result value (it evaluates to a real boolean that `and`/`or` passes
    # through), so real attributes the non-boolean result to the next deciding
    # operand's own value.
    private def deciding_bare_operand(task : Task, host : Host, expr : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      # A `when:` clause spelled `(a and b and c)` wraps the whole chain, so
      # the outer pair has to come off before the split - otherwise it lands
      # on the first/last operand and hides every operand in between.
      expr = strip_chain_operand(expr)
      # Operands after the deciding one are never evaluated (short-circuit),
      # so they may be comparisons (`nvm_dir and nvm_profile == '.bashrc'`
      # with nvm_dir "" is labeled by nvm_dir).
      chain = ConditionalEvaluator.split_boolean_chain(expr) || return nil
      is_or, operands = chain
      vars = context_for.call(host).dup
      operands.each do |operand|
        operand = strip_chain_operand(operand)
        # `NAME is defined` is a real boolean, which Jinja's `and`/`or`
        # passes through untouched: a passing test is skipped so the chain
        # reaches the bare variable whose own value is returned (and labeled
        # by ansible's lineage). Only a test that itself decides the chain
        # (undefined under `and`, defined under `or`) leaves a bool result.
        if (defined_test = operand.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s+is\s+defined\z/))
          return nil if vars.has_key?(defined_test[1]) == is_or
          next
        end
        # `not NAME` is a real boolean too, but its truthiness still
        # decides whether the walk reaches the operand whose OWN value the
        # chain ends up returning: idealista.php_role's
        # `php_reinstall or not php_is_installed or php_new_version` with
        # php_is_installed = "False" (a genuine str, so truthy) has the
        # `not` operand False under `or`, and real labels the failure with
        # php_new_version's defining site - the third operand - not the
        # when: token (issue #1349). An operand that decides here has a
        # bool value of its own, so there is no variable value to
        # attribute.
        if (negated = operand.match(/\Anot\s+([A-Za-z_][A-Za-z0-9_]*)\z/))
          value = vars[negated[1]]? || (return nil)
          return nil if (!python_truthy_value?(value.raw)) == is_or
          next
        end
        # A bare variable, or a `NAME | d(...)` pass-through operand whose
        # own stored value is exactly what the chain returns: that value is
        # the one real labels, so report the NAME whose origin the caller
        # resolves.
        if (name = operand_variable(task, host, operand, context_for))
          value = vars[name]? || (return nil)
          return name if python_truthy_value?(value.raw) == is_or
          next
        end
        # Any other operand (a comparison, an `is` test, a filter call) has
        # no variable of its own to attribute: judge its truthiness exactly
        # as Jinja would and keep walking while it agrees with the operator.
        # When it DECIDES the chain its own value is the result - a fresh
        # value real labels with the clause token - and when it cannot be
        # judged at all, the caller's clause-token labeling stays in charge.
        truthy = chain_operand_truthy?(operand, vars)
        return nil if truthy.nil?
        # A parenthesized and/or operand returns its own deciding operand's
        # value when it decides the outer chain, so trace the lineage into
        # that variable rather than treating the sub-chain as a fresh
        # value: `(a or b) and c` over empty defaults returns b's value from
        # the inner `or` (issue #2998, steamulo.restic).
        if ConditionalEvaluator.split_boolean_chain(operand)
          return deciding_bare_operand(task, host, operand, context_for) if truthy == is_or
          next
        end
        return nil if truthy == is_or
      end
      # No operand decided the chain, so every operand's truthiness matched
      # the operator: Jinja keeps evaluating and the chain returns the LAST
      # operand's own value (`True and "x"` is "x"), which is exactly the
      # non-boolean result the strict check rejected.
      last = strip_chain_operand(operands.last)
      operand_variable(task, host, last, context_for) || deciding_bare_operand(task, host, last, context_for)
    end

    # The variable whose own stored value *operand* tests: a bare name, or
    # the `NAME | d(...)` spelling whose default filter passes a defined
    # value through untouched. nil for every other shape (a comparison, a
    # filter call, a literal).
    private def operand_variable(task : Task, host : Host, operand : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return operand if operand.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      default_pass_through_variable(task, host, operand, context_for)
    end

    # Python/Jinja truthiness of a chain operand that is neither a bare
    # variable nor a `default(...)` pass-through, judged by the same lenient
    # evaluator the condition itself went through. nil when the shape cannot
    # be evaluated, which keeps the caller's clause-token labeling rather
    # than guessing which operand decided.
    private def chain_operand_truthy?(operand : String, vars : Hash(String, JSON::Any)) : Bool?
      ConditionalEvaluator.evaluate(operand, vars, python_truthiness: true)
    rescue ex
      raise ex unless conditional_failure?(ex)
      nil
    end

    # Real Python/Jinja truthiness of a stored variable value: every
    # non-empty STRING is truthy, the literal text "False" included - a
    # block-tag `set_fact` template's rendered text stays a str in
    # ansible, and its bare truthiness is never a bool (issue #1349).
    private def python_truthy_value?(raw : JSON::Any::Type) : Bool
      case raw
      when Nil     then false
      when Bool    then raw
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      else              !raw.empty?
      end
    end

    # Parenthesized operands are invisible to which variable decided an
    # and/or chain: real 2.19 still traces `(x is defined ) and (x)` to x's
    # own defining site (issue #390), so each operand loses balanced,
    # fully-enclosing outer parens one pair at a time before matching -
    # only when the first '(' matches the very last ')' (a split like
    # `(a) and (b)` keeps its parens and stays non-bare).
    private def strip_chain_operand(operand : String) : String
      s = operand.strip
      while s.size >= 2 && s[0] == '(' && s[-1] == ')'
        depth = 0
        quote : Char? = nil
        escaped = false
        enclosing = false
        s.each_char_with_index do |char, index|
          if quote
            if escaped
              escaped = false
            elsif char == '\\'
              escaped = true
            elsif char == quote
              quote = nil
            end
          else
            case char
            when '\'', '"'
              quote = char
            when '('
              depth += 1
            when ')'
              depth -= 1
              if depth == 0
                enclosing = index == s.size - 1
                break
              end
            end
          end
        end
        # An unterminated quote or unbalanced parens never enclose: the
        # depth walk above only proves enclosure when it closes exactly
        # at the last char with no quote left open.
        break unless enclosing && depth == 0 && quote.nil?
        s = s[1...s.size - 1].strip
      end
      s
    end

    # Locates `name`'s value position in the playbook file: the play
    # whose YAML mapping spans the task's own source line, then that
    # play's `vars:` entry for the name.
    private def bare_var_definition_pos(path : String, task : Task, name : String) : {Int32, Int32}?
      return nil unless task.source_line > 0
      # The play-range lookup below matches on the task's line within the
      # playbook file itself - an include/role-sourced task's line refers
      # to a different file, so its vars can't be located this way.
      return nil unless task.source_file.try { |file| File.expand_path(file) == File.expand_path(path) }
      map = cached_yaml_source_map(path)
      play_starts = map.plays
      play_idx = nil
      play_starts.each_with_index do |(idx, start_line), i|
        next unless start_line <= task.source_line
        next_line = i + 1 < play_starts.size ? play_starts[i + 1][1] : Int32::MAX
        play_idx = idx if task.source_line < next_line
      end
      return nil unless play_idx
      map.at?("#{play_idx}/vars/#{name}")
    end

    # The when: value token's own position in the task's source file -
    # the position real's data lineage reports for a RUNTIME-sourced
    # value (registered result, gathered fact; originally live-verified 2.19.11).
    # Same best-effort name-line location emit_when_error_chain uses.
    # changed_when:/failed_when: reuse this same locator (issue #262):
    # their strict non-boolean errors are lineage-labeled with the
    # clause's own value token too (jgkim.atom's
    # `failed_when: return_value.rc` -> tasks/main.yml:6:16).
    private def when_token_position(task : Task, key : String = "when", raw : String? = nil) : {String, Int32, Int32}?
      clause = raw || task.when_condition.to_s
      if inherited = block_inherited_clause_origin(task, key, clause)
        return inherited
      end
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]
      locate_conditional_origin(task, lines, name_idx, key, clause)
        .try { |(idx, col)| {File.expand_path(path), idx + 1, col} }
    end

    # Where the enclosing `block:`'s own clause `clause` sits, or nil when
    # this task inherited no such clause. Real evaluates a block's when: on
    # each of its children BEFORE the child's own clauses, so a failure
    # there belongs to the BLOCK's value token - which sits above the child
    # in the file, out of reach of a forward scan from the child's own name
    # line, so the child's own `when:` line was reported in its place
    # (issue #2275, usegalaxy_eu.htcondor's block `when: <registered
    # stdout>` in front of a child carrying its own conditional; the
    # compound-clause shape of issue #2198 needs the same position). The
    # block records each handed-down clause's own 1-based line and column,
    # already expanded to an absolute path.
    private def block_inherited_clause_origin(task : Task, key : String, clause : String) : {String, Int32, Int32}?
      return nil unless key == "when"
      task.block_inherited_when.try(&.origins).try(&.[clause]?)
    end

    # The recorded position of a `when:` clause *task* INHERITED rather than
    # wrote itself - from an import_tasks: line, an enclosing `block:`, or a
    # roles:/meta/main.yml entry's `when:` - or nil for a clause of its own.
    # Real labels such a clause at the site that WROTE it, while the task's
    # own file holds no such text, so every locator that falls back to
    # scanning that file pins whichever `when:` the task happens to have
    # (oatakan.rhn's imported children, issue #2236; azavea.scala's
    # dependency clause reported at azavea.java's own task when:, issue
    # 2399) or finds nothing at all.
    #
    # One chain for the rendering site evaluate_when pushes and for the
    # deprecation Origin; the failure chain's caused-by lookup asks the same
    # role_when_origin_for, so all three name the same line.
    private def inherited_clause_position(task : Task, clause : String) : {String, Int32, Int32}?
      task.imported_when_origins.try { |origins| origins[clause]? } ||
        role_when_origin_for(task, clause) ||
        block_inherited_clause_origin(task, "when", clause)
    end

    # The failing loop item's `<key>:` value token position in the task's
    # own literal inline loop: list - the position ansible 2.19's data
    # lineage reports for a `when: item.<key>` strict-conditional failure
    # (the tested value's defining site, originally live-verified vs 2.19.11: the
    # item's `when: sslpath | dirname == ''` VALUE start, e.g. 20:17).
    # Best-effort like the other locators: only a literal inline list
    # (loop_kw.literal_kind set by the parser) with the item entries in
    # block form ("- " lines) can be located; a templated loop:, a flow
    # list or an inline-mapping item returns nil and the caller keeps
    # its fallback labeling rather than guessing. with_items: flattens
    # one level, so its index only aligns while no entry is itself a
    # list - the check below bails out of the flattened shapes instead
    # of mislabeling.
    private def loop_item_value_position(task : Task, key : String, item_index : Int32) : {String, Int32, Int32}?
      return nil unless (loop_items = task.loop_kw.items) && item_index >= 0 && item_index < loop_items.size
      literal_kind = task.loop_kw.literal_kind
      return nil unless literal_kind == "loop" || literal_kind == "with_items"
      if literal_kind == "with_items" && loop_items.any?(&.as_a?)
        return nil
      end
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      loop_idx = nil
      ((name_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if stripped.starts_with?("- ") && (line.size - line.lstrip.size) <= task_key_indent - 2
        next unless stripped.starts_with?("#{literal_kind}:") &&
                    (line.size - line.lstrip.size) == task_key_indent
        loop_idx = idx
        break
      end
      return nil unless loop_idx
      loop_indent = lines[loop_idx].size - lines[loop_idx].lstrip.size
      item_indent = nil
      item_start = nil
      item_seen = 0
      ((loop_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?('#')
        indent = line.size - line.lstrip.size
        break if indent <= loop_indent
        next unless stripped.starts_with?("- ")
        next if item_indent && indent != item_indent
        item_indent ||= indent
        if item_seen == item_index
          item_start = idx
          break
        end
        item_seen += 1
      end
      return nil unless item_start && (dash_indent = item_indent)
      # The item's mapping keys sit one level deeper than its dash (or on
      # the dash line itself for the first key); the item block ends at
      # the next entry's dash or any dedent below the dash indent.
      ((item_start)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        indent = line.size - line.lstrip.size
        if idx > item_start && !stripped.empty? && indent <= dash_indent
          break
        end
        next if stripped.empty? || stripped.starts_with?('#')
        content_start_col = if idx == item_start && stripped.starts_with?("- ")
                              dash = line.index!("- ")
                              value_column(line, dash + 2)
                            else
                              indent + 1
                            end
        content = if idx == item_start && stripped.starts_with?("- ")
                    stripped[2..].lstrip
                  else
                    stripped
                  end
        colon = content.index(':')
        next unless colon
        next unless content[0...colon].strip == key
        value_col = content_start_col - 1 + value_column(content, colon + 1)
        return {File.expand_path(path), idx + 1, value_col}
      end
      nil
    end
  end
end
