require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Loop source keywords that support a plain literal (array or hash) at
    # parse time, in the same priority order used when picking a loop
    # source in parse_task. Checked here for a scalar "{{ ... }}" template
    # value once none of them matched literally.
    LOOP_TEMPLATE_KEYS = %w[loop with_items with_list with_dict with_nested with_together with_indexed_items]

    # Keywords whose value IS the item list (loop:/with_* list forms): a
    # single-element array holding one bare {{ }} is a whole-list template.
    # with_nested:/with_together: excluded - independent factors/columns.
    LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS = %w[loop with_items with_list with_dict with_indexed_items]

    # Whether a loop source string is a template to resolve at run time - a
    # `!unsafe` one is a literal term like any other string.
    private def self.templated_source?(key : String, text : String) : Bool
      Krikri.templated_text?(text) && !UnsafeValues.unsafe_for?(key, text)
    end

    # The scalar (non-array, non-{{ }}) with_items:/with_list: value as ONE
    # literal loop item - see the parse branch. nil for every other shape.
    private def self.scalar_with_items_value(task_hash : Hash(YAML::Any, YAML::Any)) : JSON::Any?
      ["with_items", "with_list"].each do |key|
        value = task_hash[key]?
        next unless value
        next if value.as_a? || value.as_h?
        if str = value.as_s?
          next if Krikri.templated_text?(str)
          return JSON::Any.new(str)
        elsif i = value.as_i?
          return JSON::Any.new(i.to_i64)
        elsif b = value.as_bool?
          return JSON::Any.new(b)
        end
      end
      nil
    end

    # The scalar (non-array, non-hash) with_dict: value as the ONE literal
    # lookup TERM real hands the dict plugin. Ansible's
    # listify_lookup_plugin_terms runs with convert_bare=False, so a bare
    # `with_dict: ldap_auth_config` is NEVER a variable reference: the text
    # itself is the term and the dict lookup refuses it as a non-Mapping
    # (mickengland.ldap-auth-client's own task, issue #1597). nil for every
    # other shape: the hash/list forms and a `{{ ... }}` template have their
    # own branches, and the value-less form fails real's parse instead.
    private def self.scalar_with_dict_value(task_hash : Hash(YAML::Any, YAML::Any)) : JSON::Any?
      value = task_hash["with_dict"]?
      return nil unless value
      return nil if value.raw.nil? || value.as_a? || value.as_h?
      return nil if (text = value.as_s?) && Krikri.templated_text?(text)
      JSON.parse(value.to_json)
    end

    # The scalar (non-array, non-hash, non-{{ }}) value of the FIRST
    # matching loop-source keyword as ONE literal lookup TERM - see the
    # with_nested:/with_together:/with_indexed_items: parse branches.
    # Ansible's listify_lookup_plugin_terms runs with convert_bare=False,
    # so a bare `with_indexed_items: my_list` is never a variable
    # reference: the text itself is the term. nil for every other shape -
    # the array forms and `{{ ... }}` templates have their own branches.
    private def self.scalar_loop_source_value(task_hash : Hash(YAML::Any, YAML::Any), keys : Array(String)) : JSON::Any?
      keys.each do |key|
        value = task_hash[key]?
        next unless value
        next if value.raw.nil? || value.as_a? || value.as_h?
        next if value.as_s?.try(&.includes?("{{"))
        return JSON.parse(value.to_json)
      end
      nil
    end

    # with_sequence: resolves per host at finalization; non-text terms and
    # config-refused specs are TASK failures in real, never parse errors -
    # deferred to the executor's loop-lookup error (issue #2804). Literals
    # real generates are expanded here.
    private def self.parse_with_sequence(task : Task, with_sequence : YAML::Any)
      case raw = with_sequence.raw
      when String
        if raw.includes?("{{")
          # A templated spec (end="{{ n | int - 1 }}") can only be expanded
          # once the host vars exist. Real strips the scalar FIRST, so the
          # stored text is the stripped one.
          defer_with_sequence(task, [raw.strip])
        else
          begin
            task.loop_kw.items = LoopResolver.with_sequence(raw.strip)
          rescue LookupPlugins::SequenceSpecError
            defer_with_sequence(task, [raw.strip])
          end
        end
        task.loop_kw.sequence_scalar = true
      when Array(YAML::Any)
        # List elements are NOT stripped (real strips only a scalar term):
        # `[" 5 "]` reaches the plugin as " 5 " and is refused.
        terms = [] of String
        typed_error = nil
        raw.each do |element|
          if text = element.as_s?
            terms << text
          else
            typed_error = sequence_typed_term_error(element)
            break
          end
        end
        if typed_error
          task.loop_kw.template_kind = "with_sequence"
          # Keep the text terms BEFORE the refused one: real processes the
          # list in order, so an earlier term's own failure wins.
          task.loop_kw.sequence_terms = terms
          task.loop_kw.sequence_type_error = typed_error
        elsif terms.any?(&.includes?("{{"))
          defer_with_sequence(task, terms)
        else
          begin
            items = [] of JSON::Any
            terms.each { |term| items.concat(LoopResolver.with_sequence(term)) }
            task.loop_kw.items = items
          rescue LookupPlugins::SequenceSpecError
            defer_with_sequence(task, terms)
          end
        end
      else
        # Defensive: a null source is refused earlier by the task
        # preprocess ("you must specify a value when using ...").
        task.loop_kw.template_kind = "with_sequence"
        task.loop_kw.sequence_type_error = sequence_typed_term_error(with_sequence)
      end
    end

    private def self.defer_with_sequence(task : Task, terms : Array(String))
      task.loop_kw.template_kind = "with_sequence"
      task.loop_kw.sequence_terms = terms
    end

    # The plugin's TypeError for a term whose YAML type is not text, worded
    # exactly as real wraps it (issue #2804).
    private def self.sequence_typed_term_error(value : YAML::Any) : String
      json = JSON.parse(value.to_json)
      LoopResolver.with_sequence_typed_term_error(
        LoopResolver.sequence_term_repr(json),
        LoopResolver.sequence_term_type_name(json))
    end

    # If task_hash has one of the loop-source keywords set to a scalar
    # string that looks like a Jinja variable reference (rather than a
    # literal inline list/dict), return {keyword, template string}.
    private def self.find_loop_template(task_hash : Hash(YAML::Any, YAML::Any)) : {String, String, Bool}?
      LOOP_TEMPLATE_KEYS.each do |key|
        value = task_hash[key]?
        next unless value
        # Direct scalar form: `with_items: "{{ some_list | ... }}"`
        if str = value.as_s?
          return {key, str, false} if Krikri.templated_text?(str)
          next
        end
        # Single-element array form: `with_items: ["{{ some_list | ... }}"]`.
        # Ansible flattens with_items one level, so a one-element list
        # holding a template that expands to a list becomes that list.
        # dev-sec os_hardening's yum gpg-check writes it this way, with a
        # `map(attribute='path')` / `difference(...)` filter chain inside.
        # Only for the keywords whose value IS the item list - see
        # LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS for why with_nested:/with_together:
        # are handled by their own branches instead.
        next unless LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS.includes?(key)
        # Only a lone bare {{ }} element is a whole-list template; an element that
        # merely embeds a template is one literal item (rendered as a string).
        if arr = value.as_a?
          if arr.size == 1
            inner = arr.first?.try(&.as_s?)
            # Exactly ONE {{ }} span and nothing beside it (not even a space, #2493):
            # anything else stays one literal item. Rerender.whole_span_exact? is the
            # rule (incl. Jinja's trailing-newline drop). !unsafe elements are literal.
            next if inner && UnsafeValues.unsafe_for?(key, inner)
            return {key, inner, true} if inner && VariableSubstitutor::Rerender.whole_span_exact?(inner)
          end
        end
      end
      nil
    end

    # The loop items of a LITERAL with_list: value, shared by every
    # task-parsing entry point. with_list: is loop: under its legacy name -
    # Ansible rewrites it to the same `loop:` machinery (live-verified
    # against ansible-core 2.19.11), so unlike with_items: its value is
    # already the item list with no flattening, and a scalar literal is a
    # single item.
    private def self.parse_with_list_items(value : YAML::Any) : Array(JSON::Any)
      if arr = value.as_a?
        arr.map { |item| JSON.parse(item.to_json) }
      else
        [JSON.parse(value.to_json)]
      end
    end

    # Dedicated parsers for legacy loop keywords, shared by task and dynamic
    # include parsers (TaskInclude/IncludeRole carry the same loop attributes;
    # live-verified vs 2.21.6, issue #2920). True when matched; the generic
    # fallback chain must not swallow a with_ only it can resolve.
    private def self.parse_native_loop_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Bool
      if with_dict = task_hash["with_dict"]?.try(&.as_h?)
        hash = Hash(String, JSON::Any).new
        with_dict.each { |k, v| hash[k.to_s] = JSON.parse(v.to_json) }
        task.loop_kw.items = LoopResolver.with_dict(hash)
      elsif with_dict_terms = task_hash["with_dict"]?.try(&.as_a?)
        # with_dict: given as a LIST (damianlewis.octobercms's own
        # configure-app.yml): the list goes to the dict LOOKUP plugin as its
        # terms, so each element is one dictionary whose entries each become
        # a {'key','value'} item (live-verified vs ansible-core 2.21.6: a
        # list of single-key dicts iterates one item per element, a
        # multi-key dict one item per entry). The old parse only recognized
        # the hash form, so the list form fell through every branch and the
        # task ran ONCE with `item` unbound ("'item' is undefined" at arg
        # finalization) where real iterates the elements.
        if with_dict_terms.all?(&.as_h?)
          task.loop_kw.items = with_dict_terms.flat_map do |term|
            entries = Hash(String, JSON::Any).new
            term.as_h.each { |k, v| entries[k.to_s] = JSON.parse(v.to_json) }
            LoopResolver.with_dict(entries)
          end
        else
          # A non-dictionary term fails the WHOLE task at the dict lookup's
          # own type refusal - the lookup validates every term before any
          # item is produced, so the task never runs partially, and the
          # error's bodyless Origin: <unknown> block is executor-shaped.
          # Keep the raw terms and defer, like with_nested: below.
          task.loop_kw.dict_terms = JSON.parse(with_dict_terms.to_json)
        end
      elsif with_dict_term = scalar_with_dict_value(task_hash)
        # A BARE scalar with_dict: source is one literal lookup TERM, never
        # a variable name - see scalar_with_dict_value. Deferred to the
        # executor so the dict lookup's own refusal channel prints the
        # bodyless Origin: <unknown> block and bare registered msg; the
        # old parse matched no branch at all, so the task ran ONCE with
        # `item` unbound ("'item' is undefined" at arg finalization) where
        # real fails the lookup (issue #1597).
        task.loop_kw.dict_terms = JSON::Any.new([with_dict_term])
      elsif with_nested = task_hash["with_nested"]?.try(&.as_a?)
        # A scalar entry containing {{ }} is a templated SOURCE (usually a
        # whole-list variable reference), not a literal one-item list - its
        # real size is only knowable once the variable context exists, so
        # defer the whole cartesian product to the executor
        # (resolve_loop_nested). Only a fully-literal array resolves at
        # parse time below; an embedded-template literal defers too, and
        # its substituted string is iterated per character by the
        # executor, exactly like the literal string terms handled here.
        if with_nested.any? { |entry| (str = entry.as_s?) && templated_source?("with_nested", str) }
          task.loop_kw.nested_sources = with_nested.map do |entry|
            if entry.as_a?
              JSON.parse(entry.to_json).to_json
            else
              safe_yaml_to_string(entry)
            end
          end
        else
          lists = with_nested.map do |entry|
            if sub = entry.as_a?
              sub.map { |item| JSON.parse(item.to_json) }
            else
              # A literal STRING term is itself the sequence Ansible
              # iterates - one element per CHARACTER (`with_nested: [cd,
              # [1]]` yields [c,1] then [d,1], live-verified against
              # ansible-core 2.19.11), not the whole string as one element.
              LoopResolver.source_term_elements(JSON.parse(entry.to_json))
            end
          end
          task.loop_kw.items = LoopResolver.with_nested(lists)
        end
      elsif with_nested_scalar = scalar_loop_source_value(task_hash, ["with_nested"])
        # A BARE scalar with_nested: source is ONE literal lookup term and
        # the nested lookup iterates a term as a sequence, so a string
        # contributes one character per product: `with_nested: cd` yields
        # item=['c'] then ['d'] (live-verified against ansible-core
        # 2.21.6). The old parse matched no branch at all, so the task ran
        # ONCE with `item` unbound.
        task.loop_kw.items = LoopResolver.with_nested([LoopResolver.source_term_elements(with_nested_scalar)])
      elsif with_together = task_hash["with_together"]?.try(&.as_a?)
        # Same templated-source test as with_nested above: a `{{ var }}`
        # scalar entry is a whole-list SOURCE whose real size (including
        # zero - manala.accounts defaults its lists to []) is only knowable
        # once the variable context exists, so defer the whole elementwise
        # zip to the executor (resolve_loop_together); a fully-literal
        # array resolves at parse time.
        if with_together.any? { |entry| (str = entry.as_s?) && templated_source?("with_together", str) }
          task.loop_kw.together_sources = with_together.map do |entry|
            if entry.as_a?
              JSON.parse(entry.to_json).to_json
            else
              safe_yaml_to_string(entry)
            end
          end
        else
          lists = with_together.map do |entry|
            if sub = entry.as_a?
              sub.map { |item| JSON.parse(item.to_json) }
            else
              # Same per-CHARACTER string-term iteration as with_nested
              # above (`with_together: [cd, [1]]` yields [c,1] then
              # [d,None], live-verified against ansible-core 2.19.11).
              LoopResolver.source_term_elements(JSON.parse(entry.to_json))
            end
          end
          task.loop_kw.items = LoopResolver.with_together(lists)
        end
      elsif with_together_scalar = scalar_loop_source_value(task_hash, ["with_together"])
        # Same single-literal-term handling as the with_nested: scalar
        # branch above: `with_together: cd` zips one character per row,
        # yielding item=['c'] then ['d'] (live-verified against
        # ansible-core 2.21.6).
        task.loop_kw.items = LoopResolver.with_together([LoopResolver.source_term_elements(with_together_scalar)])
      elsif with_sequence = task_hash["with_sequence"]?
        parse_with_sequence(task, with_sequence)
      elsif with_indexed_items = task_hash["with_indexed_items"]?.try(&.as_a?)
        items = with_indexed_items.map { |item| JSON.parse(item.to_json) }
        task.loop_kw.items = LoopResolver.with_indexed_items(items)
      elsif with_indexed_scalar = scalar_loop_source_value(task_hash, ["with_indexed_items"])
        # A BARE scalar with_indexed_items: source is ONE lookup term, so
        # the indexed_items lookup enumerates that single term and yields
        # [0, "my_list"] (live-verified against ansible-core 2.21.6) - one
        # item, not one pair per character. The old parse matched no
        # branch, so the task ran ONCE with `item` unbound.
        task.loop_kw.items = LoopResolver.with_indexed_items([with_indexed_scalar])
      elsif with_first_found = task_hash["with_first_found"]?
        task.loop_kw.first_found = parse_first_found(with_first_found)
        task.loop_kw.first_found_skip = first_found_skip?(with_first_found)
        task.loop_kw.first_found_string_form = first_found_string_form?(with_first_found)
        task.loop_kw.first_found_paths = parse_first_found_paths(with_first_found)
      elsif with_fileglob = task_hash["with_fileglob"]?
        task.loop_kw.fileglob = if with_fileglob.as_a?
                                  with_fileglob.as_a.map(&.as_s)
                                else
                                  [with_fileglob.as_s]
                                end
      elsif with_file = task_hash["with_file"]?
        task.loop_kw.file = if with_file.as_a?
                              with_file.as_a.map(&.as_s)
                            else
                              [with_file.as_s]
                            end
      elsif with_flattened = (task_hash["with_flattened"]? || task_hash["with_community.general.flattened"]?)
        # with_flattened: (short alias) sources are stored verbatim in parsed YAML
        # shape for TaskExecutor#resolve_loop_flattened at run time; a scalar
        # single template source wraps as a one-element array.
        task.loop_kw.flattened = if arr = with_flattened.as_a?
                                   arr.map { |item| JSON.parse(item.to_json) }
                                 else
                                   [JSON.parse(with_flattened.to_json)]
                                 end
      elsif with_subelements = task_hash["with_subelements"]?
        parse_subelements_source(task, with_subelements)
      elsif with_filetree = task_hash["with_community.general.filetree"]? || task_hash["with_filetree"]?
        # Both spellings of the filetree loop keyword: collection-qualified
        # and bare legacy (Ansible resolves bare `with_filetree:` to
        # community.general's filetree lookup, issue #1137). The directories
        # to walk - an array of sources, or one scalar source - kept as raw
        # strings and resolved at execution time; see
        # TaskExecutor#resolve_loop_filetree.
        task.loop_kw.filetree = if arr = with_filetree.as_a?
                                  arr.map { |item| safe_yaml_to_string(item) }
                                else
                                  [safe_yaml_to_string(with_filetree)]
                                end
      else
        return false
      end
      true
    end

    # Loop keywords consumed by their own dedicated parser branches above
    # (plus loop: itself) - a with_-prefixed key on this list never reaches
    # the generic lookup-loop fallback below.
    GENERIC_LOOKUP_LOOP_SKIP = %w[
      loop with_items with_dict with_nested with_together with_indexed_items
      with_sequence with_first_found with_fileglob with_file with_subelements
      with_flattened with_community.general.flattened with_community.general.filetree
      with_filetree
    ]

    # Finds the FIRST `with_<lookup>:` task key that no dedicated branch
    # handles (with_url:, with_lines:, with_env:, with_pipe:, ...) and
    # returns {plugin_name, terms}. Ansible's ModuleArgsParser/Task
    # machinery treats ANY with_-prefixed key as a legacy loop keyword, so
    # an unknown-looking one is still a loop over that lookup plugin's
    # result, not a module param. A scalar value is one lookup term; a
    # YAML sequence is one term PER ELEMENT, and an element that resolves to
    # a list stays that one term (Task._get_loop_items). The third member of
    # the result marks the scalar form.
    private def self.find_generic_lookup_loop(task_hash : Hash(YAML::Any, YAML::Any)) : {String, Array(JSON::Any), Bool}?
      task_hash.each do |key, value|
        key_str = key.to_s
        next unless key_str.starts_with?("with_")
        next if GENERIC_LOOKUP_LOOP_SKIP.includes?(key_str)
        next if LOOP_TEMPLATE_KEYS.includes?(key_str)
        plugin = key_str.sub(/^with_/, "")
          .sub(/^ansible\.builtin\./, "")
          .sub(/^ansible\.legacy\./, "")
          .sub(/^community\.general\./, "")
        if arr = value.as_a?
          return {plugin, arr.map { |item| JSON.parse(item.to_json) }, false}
        end
        return {plugin, [JSON.parse(value.to_json)], true}
      end
      nil
    end

    # import_tasks:/include_tasks:/include_role:/include_vars:/meta: are
    # Ansible *modules*, so a playbook may spell them either bare or
    # fully qualified (`ansible.builtin.import_tasks:`, `ansible.legacy.*`).
    # block:/rescue:/always: are deliberately absent: those are playbook
    # *keywords*, not modules, and Ansible does not accept an
    # `ansible.builtin.` prefix on them either.
    private def self.directive(task_hash : Hash(YAML::Any, YAML::Any), name : String) : YAML::Any?
      task_hash[name]? || task_hash["ansible.builtin.#{name}"]? || task_hash["ansible.legacy.#{name}"]?
    end

    # with_first_found: bare list, dict terms (files: concatenated in order,
    # bare strings are candidates), or a bare unwrapped mapping as one term
    # (live-verified vs 2.21.6). Reading only the first term loses files.
    private def self.parse_first_found(yaml : YAML::Any) : Array(String)
      if list = yaml.as_a?
        return list.flat_map do |entry|
          first_found_term_candidates(entry)
        end
      end
      return first_found_term_candidates(yaml) if yaml.as_h?

      [yaml.as_s]
    end

    # One with_first_found: term's candidate files: a dict term contributes
    # its `files:` list (a paths:-only term nothing at all), anything else
    # is a candidate of its own (see #first_found_candidates).
    private def self.first_found_term_candidates(entry : YAML::Any) : Array(String)
      if hash = entry.as_h?
        files = hash["files"]? || return [] of String
        return files.as_a?.try { |a| first_found_candidates(a) } || [files.as_s]
      end
      first_found_candidates([entry])
    end

    # A non-string entry (criecm.common's `- skip: True` written inside the
    # files: list) never names a file in ansible: it matches nothing, so
    # the lookup ends in "No file was found" instead of a parse failure.
    private def self.first_found_candidates(items : Array(YAML::Any)) : Array(String)
      items.compact_map(&.as_s?)
    end

    private def self.first_found_skip?(yaml : YAML::Any) : Bool
      # The wrapper-less dict form carries its skip: like a dict term does.
      if hash = yaml.as_h?
        return hash["skip"]?.try(&.as_bool?) || false
      end
      return false unless list = yaml.as_a?
      list.any? do |entry|
        entry.as_h?.try(&.["skip"]?.try(&.as_bool?)) || false
      end
    end

    # Whether with_first_found: was given its scalar string form
    # (`with_first_found: "{{ var }}"`) rather than a list or the
    # wrapper-less dict form: only that form's single candidate renders
    # strictly (see resolve_first_found_path), so the dict spelling must
    # not inherit it.
    private def self.first_found_string_form?(yaml : YAML::Any) : Bool
      yaml.as_a?.nil? && yaml.as_h?.nil?
    end

    # A dict term's paths: applies only to that term's own files:; nil for the
    # bare-list form and for paths:-only terms (they name no files).
    private def self.parse_first_found_paths(yaml : YAML::Any) : Array(String)?
      # The wrapper-less dict form is one dict term of its own (see
      # #parse_first_found).
      if bare_term = yaml.as_h?
        return first_found_term_paths(bare_term)
      end
      return nil unless list = yaml.as_a?
      list.each do |entry|
        next unless hash = entry.as_h?
        next unless hash["files"]?
        return first_found_term_paths(hash)
      end
      nil
    end

    # The wrapper-less dict form's own paths:, under the same rule the list
    # walk above applies to its first files:-naming term: a term that names
    # no files: decides nothing, and one that names files: but no paths:
    # keeps the default search roots.
    private def self.first_found_term_paths(hash : Hash(YAML::Any, YAML::Any)) : Array(String)?
      return nil unless hash["files"]?
      paths = hash["paths"]?
      return nil unless paths
      paths.as_a?.try(&.map(&.as_s)) || [paths.as_s]
    end

    # LoopControl's own attribute names. `extended_allitems` and
    # `break_when` are accepted but not acted on (krikri implements
    # neither keyword yet) - real ansible accepts them, so refusing them
    # here would be a divergence of its own.
    LOOP_CONTROL_KEYWORDS = {
      "loop_var", "index_var", "label", "pause", "extended",
      "extended_allitems", "break_when",
    }

    # Validates a task's `loop_control:` mapping the way ansible-core does
    # at task-LOAD time, then assigns the attributes krikri honours. Every
    # refusal here aborts the WHOLE run before the first play banner
    # (rc=4; issue #1768). See LoopControlError for the three messages.
    private def self.parse_loop_control(task : Task, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      return unless task_hash.has_key?("loop_control")

      yaml = task_hash["loop_control"]
      prefix = "#{task_source_prefix(source_prefix, source_index)}/loop_control"
      loop_control = yaml.as_h?
      unless loop_control
        message = "the `loop_control` value must be specified as a dictionary and cannot be a variable itself (though it can contain variables)"
        # A null value carries no tag in real ansible, so its refusal has
        # no Origin even though the source map records a position for the
        # empty node (live-verified vs 2.21.6).
        raise LoopControlError.new(yaml.raw.nil? ? "[ERROR]: #{message}\n\n" : loop_control_error_render(message, source_file, source_map, prefix))
      end

      # Base._validate_attributes runs before any attribute is loaded, so
      # an unknown key wins over a bad value on a known one. The Origin
      # points at the offending KEY, while the source map records the
      # value's start, hence the walk-back on the same line.
      loop_control.each_key do |key|
        key_str = key.to_s
        next if LOOP_CONTROL_KEYWORDS.includes?(key_str)
        pos = key_origin_pos(source_file, source_map.try(&.at?("#{prefix}/#{key_str}")), key_str)
        raise LoopControlError.new(origin_error_render_at(
          "'#{key_str}' is not a valid attribute for a LoopControl",
          source_file, source_map, pos))
      end

      # Base.validate's only parse-time type check: an isa='string'
      # attribute holding a list or a dict. LoopControl declares loop_var,
      # index_var and label that way, in this order, so several bad ones
      # report the first declared. The Python class name is part of
      # ansible's message, hence the two fixed spellings.
      {"loop_var", "index_var", "label"}.each do |attr|
        value = loop_control[attr]?
        next unless value
        next unless value.as_a? || value.as_h?
        raise LoopControlError.new(origin_error_render_at(
          "The field '#{attr}' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(value.raw)}'>",
          source_file, source_map, source_map.try(&.at?("#{prefix}/#{attr}"))))
      end

      task.loop_kw.var = loop_control["loop_var"]?.try(&.as_s?)
      task.index_var = loop_control["index_var"]?.try(&.as_s?)
      task.loop_kw.label = loop_control["label"]?.try(&.as_s?)
      task.loop_kw.extended = parse_become_value(loop_control["extended"]?) || false
      {"loop_var", "index_var", "pause", "extended"}.each do |attr|
        if expr = template_expression(loop_control[attr]?)
          (task.loop_control_templates ||= Hash(String, String).new)[attr] = expr
        elsif attr == "pause" && (pause_yaml = loop_control[attr]?)
          task.loop_kw.pause_raw = JSON.parse(pause_yaml.to_json)
        end
      end
    end
  end
end
