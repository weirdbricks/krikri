require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # Merge a task result's `ansible_facts` (if any) into the host's fact
    # store, the same generic mechanism gather_facts_for_all_hosts already
    # uses for the "facts" plugin's result - set_fact (and anything else
    # that returns ansible_facts) rides this without any special-casing.
    # `high_precedence` (true only for set_fact - see the @set_facts
    # ivar comment) additionally mirrors the write into @set_facts, the
    # subset build_vars_context applies at the very top of the ladder;
    # everything else in @facts is filled in at the low "host facts"
    # tier instead, below play vars - matching Ansible's own
    # precedence for the two cases instead of treating every
    # ansible_facts-returning module like set_fact.
    private def resolve_first_found(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      candidates = task.loop_kw.first_found
      return nil unless candidates

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Every candidate renders BEFORE any is looked for on disk, so a
      # deprecated fact in a later candidate still prints its block when an
      # earlier candidate matches (issue #2002).
      rendered = candidates.compact_map do |raw|
        # SCALAR string form (`with_first_found: "{{ undefined_var }}"`)
        # templates strictly; LIST/dict form is lenient (undefined
        # references render empty and never match), matching first_found's
        # own term templating. Only a bare `{{ }}` span raises (see
        # VarSubstitutor#raise_if_strict_undefined).
        candidate = substitutor.substitute(raw, strict: task.loop_kw.first_found_string_form?).strip
        next if candidate.empty?
        # A leftover {{ }} means the fact it depends on is missing;
        # treating that as a filename would only produce a confusing
        # "no such file", so skip the candidate instead.
        next if candidate.includes?("{{")
        candidate
      end

      rendered.each do |candidate|
        if found = resolve_first_found_path(task, candidate, substitutor)
          return [JSON::Any.new(found)]
        end
      end

      # No candidate matched: `skip: true` returns [] so callers skip;
      # otherwise raise LoopLookupError (the with_<lookup>: keyword's own
      # lookup failure - bodyless [ERROR] block with Origin: <unknown>,
      # issue #12 - not the arg-finalization wrapper).
      raise LoopLookupError.new(
        "The lookup plugin 'first_found' failed: No file was found when using first_found."
      ) unless task.loop_kw.first_found_skip?
      [] of JSON::Any
    end

    # with_first_found: resolves relative paths context-aware: real
    # first_found picks its subdir from the task's action name (include_vars
    # -> vars/, others -> files/, then the role root and search-stack
    # entries; see #first_found_context_dirs). The role root is also searched
    # because roles bake the `vars/` prefix into candidates
    # (geerlingguy.mysql).
    private def resolve_first_found_path(task : Task, candidate : String, substitutor : VarSubstitutor) : String?
      # Ansible normpath/unfrackpaths the found path before it becomes the
      # loop item, so `{{ playbook_dir }}/vars/../vars/Debian.yml` is
      # reported (and handed to include_vars:) as `.../vars/Debian.yml`.
      return File.exists?(candidate) ? Path.new(candidate).normalize.to_s : nil if candidate.starts_with?("/")

      # An explicit paths: sub-key names the ONLY directories Ansible
      # searches; a relative entry anchors per task context (below), an
      # absolute one passes through. Each custom path is templated first
      # (`paths: ['{{ role_path }}/vars']` is common).
      if custom_paths = task.loop_kw.first_found_paths
        # A relative custom path anchors against first_found_context_dirs
        # plus the role root; include_tasks: keeps the
        # [including-file-dir, role-root] pair (real resolves its paths:
        # relative to tasks/ there, verified vs 2.19.x).
        including_file_dir = task.include_file_dir || task.role_path.try { |role_dir| File.join(role_dir, "tasks") }

        roots = custom_paths.flat_map do |path|
          rendered = substitutor.substitute(path).strip
          if rendered.starts_with?("/")
            [rendered]
          elsif task.include_tasks?
            [including_file_dir, task.role_path].compact.uniq!.map { |anchor| File.join(anchor, rendered) }
          else
            anchors = first_found_context_dirs(task)
            task.role_path.try { |role_dir| anchors << role_dir }
            anchors.uniq.map { |anchor| File.join(anchor, rendered) }
          end
        end
        return first_existing(roots, candidate)
      end

      roots = [] of String
      if task.include_tasks?
        task.include_file_dir.try { |dir| roots << dir }
        task.role_path.try { |role_dir| roots << File.join(role_dir, "tasks") }
      else
        first_found_context_dirs(task).each { |dir| roots << dir }
      end
      # vars//files//templates/ are NOT searched for an include_tasks:'
      # with_first_found: at all - include_tasks: consumes task-list YAML
      # only, and Ansible (verified live against ansible-core 2.19.x
      # with ccdc.ntp_configuration's "Set up NTP time synchronisation"
      # repro) skips straight past an "Debian.yml" candidate even when
      # vars/Debian.yml exists, resolving instead to tasks/Linux.yml.
      # Searching vars/ here matched the candidate against a vars MAPPING
      # and failed the task with "Included tasks file must be a YAML
      # list" - a vars file can never be a valid include target, so
      # including these subdirs for include_tasks: can only ever find a
      # file Ansible would never pick.
      task.role_path.try { |dir| roots << dir }
      roots << Dir.current

      first_existing(roots, candidate)
    end

    # The context-aware ROLE-relative directory order for with_first_found:
    # candidate resolution - used both by the no-paths: default stack above
    # and as the anchor stack for each relative custom paths: entry.
    #
    # include_vars: tasks search the role's vars/ first, then files/, then
    # tasks/: vars/-first is verified live twice (dochang.lsbrelease,
    # round 5410000, and mircomasa.filebeat round 812001 - both resolve the
    # vars/ copy when tasks/ holds the same basename; in the filebeat shape
    # the tasks/ copy is a task LIST, so picking it merged zero variables
    # and every later default that referenced one of them - fb_home:
    # '{{ default["fb_home"] }}' - failed with "'default[...]' is
    # undefined" even though the include_vars: task itself had reported
    # ok). The tasks/ fallback stays because so5.ssh_hostbased_auth and
    # so5.pbspro (both verified live against ansible-core 2.19.x)
    # include_vars: with_first_found: a "setup-<OS>.yml" idiom whose only
    # matching file lives under tasks/ (never vars/ or files/) - Ansible
    # resolved to tasks/setup-Debian.yml there.
    #
    # Every other context searches files/ first, then tasks/, then vars/
    # (the round-5410000 probe role: files/ won with all four subdirs
    # populated, tasks/ won over vars/ once files/ was removed).
    # templates/ keeps its historical slot between tasks/ and vars/. The
    # include_tasks: carve-out (no role subdirs at all - a vars file can
    # never be a valid include target) does NOT go through this helper.
    #
    # A role reached through another role's meta/main.yml dependencies (or
    # an include_role:) keeps searching its CALLING roles' directories,
    # nearest parent first, right after its own root and before its own
    # tasks/ dir: real's ansible_search_path for such a task is
    # [own role, parent, grandparent, own role/tasks, playbook] (probed
    # live against 2.21.6 with a 3-level dependency chain), and each entry
    # is probed with the same <entry>/<subdir>/<file> then <entry>/<file>
    # pair. sbaerlocher.qemu-guest-agent's arillso.repositories dependency
    # (issue #2068) is what surfaced this: its "add OS specific variables"
    # include_vars: + with_first_found: paths: ['vars'] had no RedHat.yml
    # in the dependency's own vars/, and real resolved the PARENT role's
    # vars/RedHat.yml while krikri fell through to vars/defaults.yml.
    private def first_found_context_dirs(task : Task) : Array(String)
      dirs = [] of String
      if task.include_vars?
        # vars/ > tasks/ ONLY - the delegate's own cascade probe (vars/
        # removed, candidate in both files/ and tasks/) watched real pick
        # tasks/: real's include_vars context never searches files/.
        task.role_vars_dir.try { |dir| dirs << dir }
      else
        task.role_files_dir.try { |dir| dirs << dir }
      end
      task.role_path.try { |role_dir| dirs << role_dir }
      parent_role_context_dirs(task).each { |dir| dirs << dir }
      task.include_file_dir.try { |dir| dirs << dir }
      task.role_path.try { |role_dir| dirs << File.join(role_dir, "tasks") }
      unless task.include_vars?
        task.role_templates_dir.try { |dir| dirs << dir }
        task.role_vars_dir.try { |dir| dirs << dir }
      end
      dirs.uniq
    end

    # The calling roles' own candidate directories, nearest parent first -
    # each contributing its context subdir (vars/ for an include_vars:,
    # files/ for every other action, the subdir real's first_found picks
    # from the task's action name) and its role root. Ancestors are
    # root-first in role_parent_paths, so they walk in reverse.
    private def parent_role_context_dirs(task : Task) : Array(String)
      parents = task.role_parent_paths
      return [] of String unless parents
      subdir = task.include_vars? ? "vars" : "files"
      dirs = [] of String
      parents.reverse_each do |parent|
        dirs << File.join(parent, subdir)
        dirs << parent
      end
      dirs
    end

    private def resolve_fileglob(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil) : Array(JSON::Any)?
      patterns = task.loop_kw.fileglob
      return nil unless patterns

      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      matches = [] of String

      patterns.each do |pattern|
        # strict: true - round174 matrix scenario 5a: `with_fileglob:
        # "{{ undefined_var }}"` must fail the task ("'undefined_var' is
        # undefined"), not silently glob nothing and skip. Only a BARE/
        # dotted `{{ }}` span raises (see VarSubstitutor#
        # raise_if_strict_undefined) - a literal pattern (no templating,
        # the common case) or a filter-chain pattern is unaffected.
        substituted = substitutor.substitute(pattern, strict: true)

        # `with_fileglob: "{{ some_list_var }}"` (a single templated
        # value that evaluates to a LIST of patterns, Ansible's own
        # idiom for e.g. cloudalchemy.prometheus's own
        # `prometheus_alert_rules_files: [prometheus/rules/*.rules]`) -
        # substitute has no notion of the underlying value being a real
        # array, so it rendered the whole thing as the JSON-array TEXT
        # (`["prometheus/rules/*.rules"]`, literal brackets and quotes
        # included) and handed that straight to Dir.glob as one pattern -
        # its own bracket syntax means "character class", so an
        # unbalanced/malformed one (as this always was) raised
        # Regex::Error ("unterminated character set") instead of
        # matching real files. A real single-file glob pattern never
        # starts with "[" this way (that would mean "match one char from
        # this set" as the pattern's very first token, not a realistic
        # glob), so parsing it back as JSON here is safe.
        if substituted.starts_with?('[')
          parsed = begin
            JSON.parse(substituted).as_a?
          rescue JSON::ParseException | ArgumentError
            nil
          end
          if parsed
            parsed.each { |item| matches.concat(fileglob_matches(task, item.to_s)) }
            next
          end
        end

        matches.concat(fileglob_matches(task, substituted))
      end

      # Ansible does not sort fileglob results - glob.glob() hands back
      # readdir order, which differs per filesystem (reverse-alphabetical
      # on tmpfs, hash order on ext4), so krikri must not sort either or
      # item order diverges from real ansible-playbook output.
      matches.map { |path| JSON::Any.new(path) }
    end

    # Ansible's fileglob lookup plugin (2.19.11), per term:
    # - a pattern carrying a directory part dwims that dirname through
    #   find_file_in_search_path(variables, 'files', dirname) - the first
    #   EXISTING candidate from the task's search stack in
    #   path_dwim_relative_stack's candidate order (NeedleLookup's, whose
    #   message list was live-verified against 2.19.11) - and globs the
    #   basename under that one dir. clouddrove.ansible_role_docker_nginx
    #   (round 5210000) is the shape this covers: `with_fileglob:
    #   ../templates/config/site.d/*.*` inside the role's tasks/ dir
    #   matched the role's own templates as `<tasks>/../templates/...`
    #   in real, while krikri left the pattern cwd-relative, globbed
    #   nothing and skipped every config-transfer task - so nginx ran
    #   without its config and the role's wait_for timed out at 305s
    #   where real had already failed the role on an undefined var.
    # - a bare pattern (no "/" in it) tries `<p>/files` then `<p>` for
    #   each search-stack path p, and the FIRST path whose glob yields an
    #   isfile match wins (the plugin breaks out of its found_paths loop
    #   on the first hit) - the role's files/ dir still wins what it has,
    #   but a role without one now falls through to the role root and
    #   the task file's own dir like real, not to the process cwd.
    # An absolute pattern keeps passing through untouched. Non-file glob
    # results are filtered (the plugin's os.path.isfile check).
    private def fileglob_matches(task : Task, pattern : String) : Array(String)
      if pattern.starts_with?('/')
        # find_file_in_search_path warns for a missing dirname even
        # when the term is absolute (criecm.openldap, #349).
        warn_fileglob_dir_missing(File.dirname(pattern)) unless Dir.exists?(File.dirname(pattern))
        return Dir.glob(pattern).select { |path| File.file?(path) }
      end

      term_file = File.basename(pattern)
      found_paths = [] of String
      dirname = File.dirname(pattern)
      if dirname != "."
        stack = Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task))
        basedir = if source_file = task.source_file
                    File.dirname(File.expand_path(source_file))
                  else
                    Dir.current
                  end
        candidates = Krikri::NeedleLookup.candidates(stack, basedir, "files", dirname)
        # find_file_in_search_path returns the first existing candidate,
        # or nil (with only a stderr warning) when none exists - the
        # loop then yields no items, exactly like real's `if dwimmed_path`
        # guard.
        if found = candidates.find { |candidate| Dir.exists?(candidate) }
          found_paths << found
        else
          warn_fileglob_dir_missing(dirname)
        end
      else
        Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task)).each do |path|
          found_paths << File.join(path, "files")
          found_paths << path
        end
      end

      found_paths.each do |dir|
        matches = Dir.glob(File.join(dir, term_file)).select { |path| File.file?(path) }
        return matches unless matches.empty?
      end
      [] of String
    end

    private def warn_fileglob_dir_missing(dirname : String) : Nil
      ResultDisplay.emit_display_warning(
        "Unable to find '#{dirname}' in expected paths (use -vvvvv to see paths)"
      )
    end

    # Resolve a bare `{{ var }}` / `{{ var.field }}` template against
    # *vars_context* directly, preserving the stored value's native type.
    # Returns nil when *template* is not exactly one bare reference (the
    # caller then evaluates it as an expression); raises
    # UndefinedVariableError when the name (or a dotted segment) is
    # absent. A stored value that is itself unrendered template text is
    # re-rendered (see the re-render below), except an `!unsafe`-tagged
    # or verbatim value, which stays literal.
    private def resolve_template_value(template : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      match = template.strip.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\s*\}\}\z/)
      return nil unless match

      parts = match[1].split(".")
      current = vars_context[parts[0]]?
      # ansible renders a loop source's own value through the templar, so a
      # bare `{{ play_hosts }}` source is a READ of the deprecated magic
      # variable and deprecates at the source element (live-verified vs
      # 2.21.6: `with_items: - "{{ play_hosts }}"` reports the list item's
      # scalar before the task's output). Every other templated value
      # reaches the variable resolver that emits this; this fast path reads
      # the vars hash itself.
      if current && parts[0] == "play_hosts"
        ResultDisplay.emit_play_hosts_deprecation(VarSubstitutor.play_hosts_read_origin)
      elsif current && VarSubstitutor.top_level_fact_name?(parts[0], vars_context)
        # Resolving this loop-source template IS ansible's template read of
        # the name, so a top-level fact named here warns at the loop source's
        # own token (the list element for `loop: ["{{ ansible_user_id }}"]`,
        # the keyword's value for `loop: "{{ ansible_interfaces }}"`) - the
        # read used to go straight to the variable context, printing nothing
        # (issue #1221).
        VarSubstitutor.emit_fact_deprecation(VarSubstitutor.fact_read_origin(parts[0]))
      end
      # A STORED value keeps the deprecation tag ansible put on the object a
      # fact read produced (`register:`'s echoed loop items - issue #2296,
      # diodonfrost.p10k's `loop: "{{ p10k_users_register.results }}"` - and
      # `set_fact:`'s stored value), and a loop source reading that value
      # renders it, so real warns - at the keyword's value token for `loop:`
      # and through the positionless lookup invocation for a
      # `with_<lookup>:` source, whose block loses that Origin (issue #2376:
      # galaxyproject.pulsar's `with_items: "{{ __pulsar_passwd_result
      # .results }}"`; issue #2451's pure_ftpd `with_dict: "{{ ... }}"`,
      # both live-verified vs 2.21.6). The shape is decided by the shared
      # emitter, see VarSubstitutor#emit_stored_tagged_value_read_deprecation.
      if current && (site = VarSubstitutor.current_loop_source_site)
        case site.key
        when "loop", "with_list"
          VarSubstitutor.emit_stored_tagged_value_read_deprecation(parts[0], vars_context, parts[1..])
        when .starts_with?("with_")
          VarSubstitutor.emit_stored_tagged_value_read_deprecation(parts[0], vars_context, parts[1..], lookup_invocation: true)
        end
      end
      parts[1..].each do |part|
        break unless current
        current = current.as_h?.try(&.[part]?)
      end

      # A stored value that is itself unrendered template text is
      # re-rendered structurally below, so a loop source naming it
      # resolves to the value's own result, not its literal text.
      if current && (raw = current.raw).is_a?(String) && (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
         !VarSubstitutor.unsafe_root?(vars_context, template) && !VarSubstitutor.verbatim_value?(vars_context, template, raw)
        # real tags every stored value with its DEFINING position and
        # templating that value is what reads the fact, so this re-render
        # of the referenced value's own text makes the fact read deprecate
        # at the value's declaration (azmodude.pycharm's
        # defaults/main.yml:4:31, issue #1391) - the loop keyword's element
        # names only the variable, which leaves the read unplaceable and
        # its block missing. Only a plain name is registered: a
        # dotted/indexed reference renders a nested LEAF, whose own
        # declaration this record cannot name (the same registration
        # issue #1219's loop-item render needed).
        ref = parts.size == 1 ? parts[0] : nil
        begin
          VarSubstitutor.push_preparing_var(VarSubstitutor.host_from_vars(vars_context), ref, raw, current) if ref
          current = retemplated_loop_source_value(raw, vars_context)
        ensure
          VarSubstitutor.pop_preparing_var if ref
        end
      end

      # ansible renders a dotted reference segment by segment, each step
      # templated when it is READ, so a reference into a var whose own value
      # is still-unrendered template text (`time_backend: "{{
      # time_backends[time_backend_name] }}"`, gwerlas.system's own
      # vars/main.yml) walked to nil above - and the re-render just above
      # only ever sees it for a plain single-name source. Read it the way
      # ansible does instead, as the loop keyword's own template expression,
      # rather than reporting it undefined: that false undefined made
      # resolve_loop_items_or_raise's when:-False leniency print one bare
      # `skipping:` where real iterates the item and prints its
      # `skipping: [host] => (item=...)` line (issue #2333). The flat path
      # above stays first - it preserves the source's NATIVE types.
      if current.nil?
        resolved = structured_loop_source_value(match[1], vars_context)
        current = resolved unless resolved.nil? || resolved.raw.nil?
      end

      # current can be `nil` two ways: the top-level var (parts[0]) is
      # missing from vars_context entirely, OR it IS present but a later
      # dotted segment (`some_dict.missing_key`) isn't. Both are
      # "undefined" for strictness purposes. An explicitly-set `null`
      # (`vars_context[parts[0]]?` returns a JSON::Any wrapping Nil) does
      # NOT hit this branch - see the list-type check in
      # resolve_loop_template (executor_loops.cr) for what Ansible does
      # with a defined-but-null loop source instead.
      raise Krikri.strict_undefined_error(match[1], vars_context) if current.nil?

      current
    end

    # The re-render of a loop source whose bare `{{ name }}` reference
    # resolved to *raw* - that value's OWN still-unrendered template text
    # (see #resolve_template_value).
    private def retemplated_loop_source_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      # ansible compiles the variable's value when the loop source reads
      # it, and a `{% do %}` tag there is a hard syntax error (issue #322).
      if (do_error = Krikri::TemplateDoTagScanner.do_tag_error(raw))
        raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(do_error))
      end
      # A raw value that's a PURE block-tag expression (`{%- if ... -%}
      # ruby {%- else -%} ruby2.0 {%- endif -%}`, no `{{` at all) needs
      # the full Jinja engine renderer, same as every other "{{ OR {% OR {#"
      # re-render check in this codebase (see retemplated_lookup_
      # value's identical branch) - the plain ExpressionEvaluator only
      # understands `{{ }}` expressions. Found via diodonfrost.
      # amazon_codedeploy's own `package_requirements: '{%- if ... -%}
      # ruby {%- else -%} ruby2.0 {%- endif -%}'` fed to `with_items:
      # "{{ package_requirements }}"` - the old `raw.includes?("{{")`
      # check was false (no literal "{{" anywhere in the block-tag
      # text), so this whole re-render branch was skipped and the RAW
      # unrendered block-tag string was returned as the loop source,
      # failing downstream with "The `loop` value must resolve to a
      # 'list', not 'str'" instead of the single-item list
      # Ansible produces from with_items:'s own scalar-wrapping.
      if raw.includes?("{%") || raw.includes?("{#")
        retemplated_loop_block_tag_value(raw, vars_context)
      else
        evaluate_bare_mustache_preserving_type(raw, vars_context) || retemplated_loop_single_span_value(raw, vars_context)
      end
    end

    # retemplated_loop_source_value's pure block-tag branch (issue
    # 3295 leftover): extracted verbatim; the renderer construction,
    # whole-template render and single-chunk typed-value scan are
    # unchanged, only relocated.
    private def retemplated_loop_block_tag_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any
      # Ansible's native templating types a rendered template by
      # RUNTIME output chunks, not by static AST: when the taken
      # branch contributes exactly ONE `{{ }}` expression chunk and
      # no text of its own, that chunk keeps its native type (a
      # `{% if %}{{ a_real_list }}{% else %}['dummy']{% endif %}`
      # over a present fact iterates as a list - HanXHX.debian_
      # bootstrap's warm phase); literal text - including the
      # `['dummy']` else-branch of that same template - finalizes
      # as a plain STRING however list-looking it reads (the cold
      # phase then hard-fails "The `loop` value must resolve to a
      # 'list', not 'str'."; live-verified vs 2.19.11, issue #379).
      # Re-parsing the rendered text unconditionally (the old
      # behavior) silently iterated the cold case.
      renderer = VariableSubstitutor::JinjaRenderer.new(vars_context)
      rendered = renderer.render(raw)
      value = VariableSubstitutor::Rerender.rendered_value(raw, rendered)
      raw.scan(/\{\{(.*?)\}\}/m) do |span_match|
        span = span_match[1].strip
        next if span.empty?
        # The span's alone-rendered display equals the whole
        # template's render iff that expression was the only output
        # chunk the taken path emitted (literal text or untrimmed
        # whitespace around it would make the two differ - exactly
        # ansible's multi-chunk finalization staying a string).
        next unless renderer.render("{{ #{span} }}") == rendered
        typed = begin
          VariableSubstitutor::JinjaRenderer.evaluate_structured(span, vars_context)
        rescue ex
          raise ex unless structured_evaluate_failure?(ex)
          nil
        end
        if typed
          value = typed
          break
        end
      end
      value
    end

    # retemplated_loop_source_value's non-block-tag fallback (issue
    # 3295 leftover): extracted verbatim; the bare-mustache probe has
    # already returned nil at the sole call site, so the strict
    # whole-span / mixed-text substitute below runs exactly as before.
    private def retemplated_loop_single_span_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      inner = raw.strip
      if VariableSubstitutor::Rerender.whole_span_top_level?(inner)
        # Strict, like ansible's own loop-source templating: an undefined
        # name inside the expression (`[user_name] + extra_list`) fails the
        # task with "'user_name' is undefined" - the lenient evaluator
        # turned it into a None item and the task ran (issue #210).
        rendered = VarSubstitutor.new(vars: vars_context).substitute(raw.strip, strict: true)
        Krikri.parse_json_or_python_literal(rendered)
      else
        retemplated_loop_mixed_value(inner, vars_context)
      end
    end

    # retemplated_loop_source_value's mixed literal-plus-expression
    # branch (issue 3295 leftover): extracted verbatim; renders
    # through the full substitute path so literal text is kept. The
    # long rationale comment lives in the body below.
    private def retemplated_loop_mixed_value(inner : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      # MIXED literal-plus-expression text (`mixed: "a-{{
      # lookup('env', 'HOME') }}-b"`, relayed via
      # `with_items: "{{ mixed }}"`): stripping the outer braces
      # of such a value's FIRST and LAST span and evaluating the
      # leftovers as ONE expression turned "a-{{ x }}-b" into the
      # garbage fragment "a- x -b" (live-verified against
      # ansible-playbook 2.19.11, which iterates the RENDERED
      # string `a-/home/labros-b` as the single item - this
      # engine produced the literal "undefined" sentinel instead)
      # - a two-span value like "a-{{ x }}-b-{{ y }}" mangles the
      # same way even though a single {{ }} wrapper "protects" a
      # one-span value. Render through the full substitute path
      # (the same templating task params get) so literal text is
      # kept and every embedded span evaluates.
      rendered = VarSubstitutor.new(vars: vars_context).substitute(inner, strict: true)
      Krikri.parse_json_or_python_literal(rendered)
    end
  end
end
