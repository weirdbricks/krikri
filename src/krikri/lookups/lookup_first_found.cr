require "json"
require "../lookup_plugins"

module Krikri
  module VariableSubstitutor
    # Mutable option state for one first_found _process_terms walk: a
    # mapping term calls set_options(direct=term), resetting files/paths/
    # skip to that mapping's values, while a following string/list term
    # keeps the current paths/skip options.
    class FirstFoundOptionState
      property paths : Array(String)
      property? skip : Bool

      def initialize(@paths : Array(String) = [] of String, @skip : Bool = false)
      end
    end

    # The `first_found` lookup: param parsing, search-path resolution and
    # evaluation - extracted verbatim from expression_evaluator.cr
    # (lookup-dispatch split).
    class ExpressionEvaluator
      # first_found's params term as real ansible hands it to the plugin:
      # templated recursively, so a candidate carrying `{{ env_type }}`
      # with `env_type` set nowhere fails the task's own templating before
      # first_found runs. Without that the still-raw candidate simply
      # missed, and the caller's `errors='ignore'`/`skip: true` turned the
      # miss into an empty result real never produced (see
      # LookupTerms#deep_render).
      private def first_found_params(part : String) : JSON::Any
        # The params variable's own leaves carry their declarations into this
        # render too: a fact read by a candidate now happens HERE rather than
        # inside evaluate_first_found_terms' per-entry render, and ansible's
        # INJECT_FACTS_AS_VARS deprecation must keep pointing at the leaf's
        # own position in the role's vars (see
        # #with_lookup_params_container, l3d.ntp's ntp__vars case).
        VarSubstitutor.with_lookup_params_container(part.strip, @vars) do
          render_lookup_term_leaves(first_found_params_value(part), literal: LookupTerms.templated_leaf?(part))
        end
      end

      # first_found's dict/list params value must reach evaluate_first_found
      # RAW (nested {{ }} intact): resolve_plus_operand's generic
      # re-templating renders nested templates LENIENTLY, which would turn
      # an unresolvable candidate like '{{ ansible_facts.os_family }}.yml'
      # into the literal "undefined.yml" before the strict per-entry
      # rendering in evaluate_first_found ever sees it. A scalar/string
      # params (itself a template) keeps the generic path.
      private def first_found_params_value(part : String) : JSON::Any
        expr = part.strip
        # A params argument written as a quoted literal carrying its own
        # `{{ }}` span (`q('first_found', 'tasks/{{ ansible_os_family
        # }}.yml', errors='ignore')`, issue #339) renders through the
        # per-entry substitution below WITHOUT passing evaluate_lookup's
        # own double-templated-literal rerender - query()/'q()' split the
        # parts themselves, and the scalar `lookup()` form's rerender
        # already rendered this exact literal before this method was
        # reached (deduped there by Origin). ansible-core 2.19 warns once
        # for the re-rendered constant either way: the same warning this
        # route must not stay silent on.
        if literal = sole_quoted_literal?(expr)
          warn_jinja_const_embedded_template if literal.includes?("{{") && literal.includes?("}}")
        end
        raw_resolved = @lookup.resolve(expr)
        if raw_resolved && (raw_resolved.raw.is_a?(Array) || raw_resolved.raw.is_a?(Hash))
          return raw_resolved
        end
        # An INLINE dict literal (`lookup('first_found', {'files': var_files,
        # 'paths': ['vars']})`, AerisCloud.vault's own idiom) is neither a
        # plain variable reference (resolve above misses) nor anything
        # resolve_plus_operand understands (its literal branch only knows
        # `[...]` arrays) - it used to resolve to a nil JSON::Any, which
        # evaluate_first_found then collapsed to the literal text
        # "undefined" ("include_vars: file not found: undefined") no matter
        # what candidate files actually existed. Parse it ourselves,
        # resolving each VALUE through the same machinery a `params`
        # variable's own dict would get - which keeps nested `{{ }}`
        # candidate templates RAW for first_found_params' strict
        # per-entry rendering (see its own comment) instead of letting
        # them render leniently to "undefined.yml" here.
        if expr.starts_with?('{') && expr.ends_with?('}') &&
           (dict = first_found_dict_literal(expr))
          return dict
        end
        resolve_plus_operand(expr)
      end

      # Parses a first_found params DICT LITERAL (`{'files': ...,
      # 'paths': ...}`) from expression text, resolving every value
      # recursively. A value can be a nested dict/list literal, a quoted
      # string (kept RAW - a candidate like '{{ ansible_distribution
      # }}.yml' must survive unrendered for the strict per-entry rendering
      # before the plugin), or any plain reference/expression, which
      # resolves through #first_found_params itself (so a task-local
      # `var_files` list variable comes in as the real, still-templated
      # array). nil when the text isn't a parseable dict literal - the
      # caller then keeps its old fallback path.
      private def first_found_dict_literal(expr : String) : JSON::Any?
        inner = expr[1..-2].strip
        return nil if inner.empty?

        hash = Hash(String, JSON::Any).new
        split_top_level_commas(inner).each do |entry|
          split = split_first_top_level_colon(entry.strip)
          return nil unless split
          key, value = split

          key = quoted_string_literal(key).try(&.as_s?) || key
          hash[key] = first_found_params(value)
        end
        JSON::Any.new(hash)
      rescue
        nil
      end

      # Splits a dict literal's `key: value` entry on the FIRST top-level
      # colon - one outside quotes/brackets, so a value containing a colon
      # (a templated string, a slice) or a bracketed key never mis-splits.
      private def split_first_top_level_colon(entry : String) : {String, String}?
        depth = 0
        quote : Char? = nil
        entry.each_char_with_index do |char, i|
          if q = quote
            quote = nil if char == q
            next
          end
          case char
          when '\'', '"'     then quote = char
          when '(', '[', '{' then depth += 1
          when ')', ']', '}' then depth -= 1
          when ':'
            return {entry[0...i].strip, entry[(i + 1)..].strip} if depth == 0
          end
        end
        nil
      end

      # Ansible's first_found: the first `files:` entry that exists
      # under any `paths:` entry (both lists, in order - outer loop over
      # files, inner over paths, matching Ansible's own search
      # order), each entry independently rendered since it commonly still
      # carries its own `{{ }}` markers (linux-system-roles/timesync's
      # `"{{ ansible_facts['distribution'] }}_{{ ansible_facts
      # ['distribution_version'] }}.yml"`) - unlike a bare expression,
      # these came from a task's own `vars:` dict and were never passed
      # through VarSubstitutor#substitute's mustache-span extraction, only
      # this evaluator's bare-expression path, so re-rendering here is the
      # first point either ever sees `{{ }}` syntax.
      #
      # Two real, related bugs found benchmarking geerlingguy.docker/
      # mysql/postgresql/php, which all share this exact idiom
      # (`lookup('first_found', params)` with a task `vars: params:
      # {files: [...], paths: [...]}`), fixed together since both are
      # "a relative paths: entry means role-relative, not cwd-relative":
      #   1. `paths:` omitted entirely used to default unconditionally to
      #      "." (plain cwd) - Ansible's own default for a role-scoped
      #      first_found is the role's files/templates/vars dirs.
      #   2. `paths: ['vars']` (this idiom's actual common spelling - the
      #      docker/mysql/postgresql roles all give an explicit relative
      #      "vars") was joined straight against cwd too - "vars/Ubuntu.yml"
      #      against the *process's* cwd, essentially never the role dir a
      #      `ansible-playbook` run resolves it against.
      # Both now go through resolve_first_found_root, which prepends
      # `role_path` (already sitting in @vars as a magic var - see
      # TaskExecutor#build_vars_context) to any relative entry, absolute
      # entries and non-role usage passing through unchanged. Resolves
      # entirely against the controller's own filesystem - Ansible's
      # first_found always does (it's how role vars files that live on the
      # controller, not the managed host, get found).
      # spelled_name carries the lookup name exactly as the role spelled it
      # ('ansible.builtin.first_found' vs bare 'first_found'): ansible-core's
      # Templar wraps the plugin's own raise with the name the CALLER wrote
      # in the lookup term ("The lookup plugin '<as spelled>' failed: ...",
      # live-verified vs 2.19.x - marvhh.proxmox_upgrade spells the FQCN and
      # real prints it), so the message must not hardcode the bare form.
      private def first_found_skip_option(kwargs : Array(String)) : Bool
        lookup_option_bool(kwargs, "skip", false)
      end

      # Ansible's first_found _process_terms over EVERY positional term in
      # order: a mapping resets options (files/paths/skip), a string names
      # a file (split on , ;) using the current paths/skip, and a nested
      # sequence recurses. Candidates accumulate path-outer/file-inner and
      # the first existing one wins; skip is the final option state.
      private def evaluate_first_found_terms(terms : Array(JSON::Any), spelled_name : String? = nil,
                                             default_skip : Bool = false) : String
        renderer = VarSubstitutor.new(vars: @vars)
        state = FirstFoundOptionState.new([] of String, default_skip)
        candidates = [] of {String, Array(String)}
        skip_errors = default_skip
        begin
          terms.each do |term|
            collect_first_found_term(term, renderer, state, candidates)
          end
        rescue ex : UndefinedVariableError
          skip_errors ||= state.skip?
          raise ex unless skip_errors
        end

        candidates.each do |(file, roots)|
          first_found_candidates(file, roots).each do |candidate|
            next unless File.exists?(candidate)
            # Ansible normpath/unfrackpaths the found path, so the lookup
            # result is the collapsed one, ../ and all; a relative join is
            # left alone (normalising could change leading ../ semantics).
            return candidate.starts_with?("/") ? Path.new(candidate).normalize.to_s : candidate
          end
        end

        return "[]" if state.skip?
        raise FirstFoundLookupError.new(
          "The lookup plugin '#{spelled_name || "first_found"}' failed: No file was found when using first_found.")
      end

      private def collect_first_found_term(term : JSON::Any, renderer : VarSubstitutor,
                                           state : FirstFoundOptionState,
                                           candidates : Array({String, Array(String)})) : Nil
        case raw = term.raw
        when Hash
          hash = raw
          state.skip = first_found_bool_value(hash["skip"]?)
          files_value = render_first_found_param(hash["files"]?, renderer)
          paths_value = render_first_found_param(hash["paths"]?, renderer)
          filelist = first_found_split_elements(files_value, ",;", renderer)
          pathlist = first_found_split_elements(paths_value, ",:;", renderer)
          state.paths = pathlist
          first_found_add_candidates(filelist, pathlist, candidates)
        when String
          rendered = renderer.substitute(raw, strict: true)
          filelist = first_found_split_rendered(rendered, ",;")
          first_found_add_candidates(filelist, state.paths, candidates)
        when Array
          raw.each { |item| collect_first_found_term(item, renderer, state, candidates) }
        else
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'first_found' failed: Invalid term supplied. A string, dict or list is required, not '#{lookup_native_type_name(term)}')."
          )
        end
      end

      private def first_found_bool_value(value : JSON::Any?) : Bool
        return false unless value
        case raw = value.raw
        when Bool   then raw
        when String then LookupPlugins.parse_bool(raw) || false
        when Int64  then raw != 0
        else             false
        end
      end

      private def first_found_split_elements(value : JSON::Any?, splitters : String,
                                             renderer : VarSubstitutor) : Array(String)
        return [] of String unless value
        case raw = value.raw
        when Array
          raw.flat_map { |item| first_found_split_elements(item, splitters, renderer) }
        when String
          rendered = renderer.substitute(raw, strict: true)
          first_found_split_rendered(rendered, splitters)
        else
          [] of String
        end
      end

      private def first_found_split_rendered(rendered : String, splitters : String) : Array(String)
        return [] of String if rendered.empty?
        result = [] of String
        current = String::Builder.new
        rendered.each_char do |char|
          if splitters.includes?(char)
            result << current.to_s
            current = String::Builder.new
          else
            current << char
          end
        end
        result << current.to_s
        result
      end

      private def first_found_add_candidates(filelist : Array(String), pathlist : Array(String),
                                             candidates : Array({String, Array(String)})) : Nil
        if pathlist.empty?
          filelist.each do |file|
            next if file.empty?
            candidates << {file, default_first_found_roots}
          end
        else
          # Real _process_terms order: each path, then each file.
          pathlist.each do |path|
            next if path.empty?
            roots = resolve_first_found_roots(path)
            filelist.each do |file|
              next if file.empty?
              candidates << {file, roots}
            end
          end
        end
      end

      # ansible's DataLoader#path_dwim_relative_stack tests a candidate that is
      # already absolute directly against the filesystem instead of joining it
      # under any search root. Joining it made every absolute candidate miss:
      # perdu.nagios's own first_found over `{{ role_path }}/vars/...` entries
      # (issue #1847) found nothing while ansible-playbook loaded vars/main.yml,
      # and under errors='ignore' the empty result became include_vars's path,
      # which then resolved to the role's vars/ DIRECTORY ("YAML parsing
      # failed: read <role>/vars: Is a directory"). Relative candidates keep
      # the root-by-root search.
      private def first_found_candidates(rendered_file : String, rendered_paths : Array(String)) : Array(String)
        return [rendered_file] if rendered_file.starts_with?("/")
        rendered_paths.map { |path| File.join(path, rendered_file) }
      end

      # A first_found params dict's own `files:`/`paths:` values can be
      # TEMPLATED SCALARS (`files: "{{ __first_found | map('regex_replace',
      # '$', '.yml') | list }}"`, idiv_biodiversity.systemd_timesyncd's own
      # idiom) rather than literal YAML lists. The dict deliberately reaches
      # #first_found_params RAW (nested {{ }} intact), so such a value arrives
      # here as the unrendered STRING, and a bare `as_a?` silently dropped it
      # as an EMPTY candidate list - first_found "found nothing" no matter what
      # files actually existed, and the include_vars: path got the "undefined"
      # sentinel as its filename ("include_vars: file not found: undefined")
      # where Ansible (verified live against 2.19.4) templates the whole
      # lookup term before the plugin sees it and finds the file. Render a
      # string value STRICTLY (an undefined variable inside it fails the
      # calling task, same as any other candidate) and parse the rendered
      # list back out; a scalar that survives rendering as a plain string
      # wraps as a one-element list, matching real first_found's treatment
      # of a lone filename. Non-strings (real YAML lists) pass through.
      private def render_first_found_param(value : JSON::Any?, renderer : VarSubstitutor) : JSON::Any?
        str = value.try(&.as_s?) || return value
        rendered = Krikri.parse_json_or_python_literal(renderer.substitute(str, strict: true))
        rendered.as_a? ? rendered : JSON::Any.new([rendered])
      end

      # The lookup FORM's (not the with_first_found: keyword form's) own
      # no-`paths:` default search stack, in order. Probed live against
      # ansible-core 2.19.4 (this project's benchmark baseline) with a
      # minimal role - a single `lookup('first_found', findme)` debug
      # task, one candidate name, exactly one existing file per probe:
      #
      #   role ROOT file only          -> FOUND (role root)
      #   role tasks/ file only        -> FOUND (role root/tasks)
      #   role root + tasks/ both      -> role ROOT wins
      #   role vars/ file only         -> NOT FOUND
      #   role files/ file only        -> NOT FOUND
      #   role templates/ file only    -> NOT FOUND
      #   play-dir file only           -> FOUND (play basedir, last resort)
      #
      # i.e. files/, templates/, and vars/ are NOT part of the no-paths:
      # search at all - that per-subdir behavior belongs to the
      # with_first_found: KEYWORD form, which picks its subdir from the
      # task's own action name (the Ansible module's
      # `subdir` selection) and searches via the same
      # DataLoader#path_dwim_relative_stack the keyword form's
      # TaskExecutor#resolve_first_found_path already mirrors. The old
      # ["files", "tasks", "templates", "vars", "."] root list made the
      # lookup form find a same-named vars/ file Ansible never
      # would: Frzk.chrony's own `include_tasks: "{{ lookup('
      # first_found', findme) }}"` (no paths:, files list containing
      # "Debian.yml") picked up the role's vars/Debian.yml - a VARS
      # mapping, not a task list - and died "Included tasks file must be
      # a YAML list" where Ansible included tasks/Linux.yml.
      private def default_first_found_roots : Array(String)
        roots = [] of String
        if role_path = @vars["role_path"]?.try(&.as_s?)
          roots << role_path
          roots << File.join(role_path, "tasks")
        end
        if pb_dir = @vars["playbook_dir"]?.try(&.as_s?)
          pb_dir = File.expand_path(pb_dir)
          roots << pb_dir unless roots.includes?(pb_dir)
        end
        roots << "." if roots.empty?
        roots
      end

      # A relative first_found `paths:` entry can resolve against EITHER
      # of two different real-Ansible bases depending on the idiom a
      # role happens to use, and there's no way to tell which from the
      # path text alone - both are tried, in this order, first match
      # wins:
      #  1. The current role's own ROOT directory (`role_path`, a magic
      #     var - see TaskExecutor#build_vars_context) - correct for
      #     `paths: ['vars']`/`paths: ['files']` (geerlingguy.docker/
      #     mysql/postgresql/php's own style).
      #  2. The directory of the task file that's DOING the lookup -
      #     approximated here as `role_path/tasks` (the overwhelmingly
      #     common location for a role's own tasks/main.yml; a deeper
      #     included tasks file would need the actual including file's
      #     directory, not available to this evaluator - not chased
      #     further without a real repro needing it) - correct for
      #     `paths: ['../vars']` (buluma.confluence's own style,
      #     Ansible resolves this relative to tasks/, one level BELOW
      #     role_path, not relative to role_path itself). Found live
      #     benchmarking buluma.confluence (round 165): `paths: ['../
      #     vars']` against `role_path` alone resolved to role_path's
      #     own PARENT's "vars" dir (one level too far up) - never
      #     found the real per-OS vars file ansible-playbook found
      #     via base 2, so include_vars: always got "undefined".
      # An absolute entry, or any entry when there's no enclosing role,
      # passes through unchanged (base 1 only, base 2 skipped - normalizing
      # `role_path` itself as ".." there would be meaningless without one).
      private def resolve_first_found_roots(path : String) : Array(String)
        LookupPlugins.resolve_first_found_roots(path, @vars["role_path"]?.try(&.as_s?))
      end
    end
  end
end
