require "../playbook_parser"

module Krikri
  class PlaybookParser
    # import_playbook: only at playbook top level, FQCN spellings included (verified
    # vs 2.21.6). Key PRESENCE decides (null value is still an import entry).
    private def self.import_playbook_spelling(yaml : YAML::Any) : String?
      hash = yaml.as_h? || return nil
      present = [] of String
      hash.each_key do |key|
        key_str = key.to_s
        present << key_str if Task::IMPORT_PLAYBOOK_SPELLINGS.includes?(key_str)
      end
      return nil if present.empty?
      if present.size > 1
        # PlaybookInclude.preprocess_data's `len(keys) != 1` refusal is a
        # plain AnsibleError (rc=1, no Origin) whose message joins the
        # spellings SORTED, so the FQCNs always read before the bare one
        # whatever order the entry wrote them in.
        message = "Found conflicting import_playbook actions: #{present.sort.join(", ")}"
        raise ImportPlaybookEntryError.new(message, "[ERROR]: #{message}\n", 1)
      end
      present.first
    end

    # PlaybookInclude's FieldAttribute set (real's Base + Conditional +
    # Taggable plus the field itself). Base._validate_attributes walks the
    # entry in source order and refuses the first key that is not here
    # with "'<key>' is not a valid attribute for a PlaybookInclude",
    # parser-error rc=4 and the Origin at the KEY - so `hosts:` beside an
    # import line is refused exactly like a bad key on a Play (issue
    # #2778, live-verified vs 2.21.6). The import spelling itself is
    # skipped rather than listed: preprocess_data renames whichever
    # spelling was present to the bare field before validation runs, so
    # real never sees the FQCN key here.
    PLAYBOOK_INCLUDE_ATTRIBUTES = Set{
      "any_errors_fatal", "become", "become_exe", "become_flags",
      "become_method", "become_user", "check_mode", "connection",
      "debugger", "diff", "environment", "ignore_errors",
      "ignore_unreachable", "import_playbook", "module_defaults", "name",
      "no_log", "port", "remote_user", "run_once", "tags", "throttle",
      "timeout", "vars", "when",
    }

    private def self.validate_import_playbook_attributes(entry : Hash(YAML::Any, YAML::Any),
                                                         source_file : String?,
                                                         source_map : YamlSourceMap?,
                                                         index : Int32) : Nil
      entry.each_key do |key|
        key_str = key.to_s
        next if Task::IMPORT_PLAYBOOK_SPELLINGS.includes?(key_str)
        next if PLAYBOOK_INCLUDE_ATTRIBUTES.includes?(key_str)
        message = "'#{key_str}' is not a valid attribute for a PlaybookInclude"
        render = origin_error_render_at(message, source_file, source_map,
          import_playbook_key_origin(source_file, source_map, index, key_str))
        raise ImportPlaybookEntryError.new(message, render)
      end
    end

    # The Origin of a PlaybookInclude key refusal points at the key itself
    # (`hosts:` at 2:3), not at its value - the same walk-back from the
    # value node the play-level attribute validation does.

    # The KEY token's position for a source-map position that records the
    # value's start: walk back on the same source line to `key:`.
    private def self.key_origin_pos(source_file : String?, pos : YamlSourceMap::Pos?, key : String) : YamlSourceMap::Pos?
      return pos unless pos && source_file && File.file?(source_file)
      line = pos[0]
      return pos unless line > 0
      src_line = source_line_at(source_file, line)
      key_idx = src_line.try(&.index("#{key}:"))
      (key_idx && key_idx > 0) ? {line, key_idx + 1} : pos
    end

    private def self.import_playbook_key_origin(source_file : String?, source_map : YamlSourceMap?,
                                                index : Int32, key : String) : YamlSourceMap::Pos?
      return nil unless source_map
      pos = source_map.at?("#{task_source_prefix("", index)}/#{key}") || return nil
      key_origin_pos(source_file, pos, key)
    end

    # The import_playbook: target after real's two load steps: templated with entry
    # vars + extra vars + playbook_dir (undefined refuses rc=4 at the value), then
    # isa='string' coerces scalars (import_playbook: 42 opens <dir>/42).
    private def self.render_import_playbook_target(entry : Hash(YAML::Any, YAML::Any), spelling : String,
                                                   source_file : String, playbook_dir : String,
                                                   source_map : YamlSourceMap?, index : Int32) : String
      raw = entry[spelling]
      value_pos = source_map.try(&.at?("#{task_source_prefix("", index)}/#{spelling}"))
      if raw.raw.nil?
        message = "The field 'import_playbook' is required but was not set."
        render = origin_error_render_at(message, source_file, source_map,
          source_map.try(&.at?(task_source_prefix("", index))))
        raise ImportPlaybookEntryError.new(message, render)
      end
      if raw.as_a? || raw.as_h?
        message = "The field 'import_playbook' is supposed to be a string type, however the " \
                  "incoming data structure is a <class '#{datatag_type_name(raw.raw)}'>"
        raise ImportPlaybookEntryError.new(message,
          origin_error_render_at(message, source_file, source_map, value_pos))
      end
      text = raw.as_s? || return python_text(raw)
      # PlaybookInclude's own vars sit at the LOWEST precedence of the
      # context real templates with (`all_vars = self.vars.copy(); all_vars
      # |= variable_manager.get_vars()`), so playbook_dir overwrites an
      # entry var of that name and -e overwrites either.
      vars = yaml_vars_hash(entry["vars"]?)
      vars["playbook_dir"] = JSON::Any.new(File.expand_path(playbook_dir))
      RunOptions.extra_vars.each { |key, value| vars[key] = value }
      begin
        VarSubstitutor.new(vars: vars).substitute(text, strict: true)
      rescue ex : UndefinedVariableError
        message = KeywordMessage.bare("import_playbook", ex.message)
        raise ImportPlaybookEntryError.new(message,
          origin_error_render_at(message, source_file, source_map, value_pos))
      end
    end

    # to_text of a non-string YAML scalar, the conversion real's isa
    # 'string' validation applies to an import_playbook value.
    private def self.python_text(raw : YAML::Any) : String
      case value = raw.raw
      when Bool then python_bool_text(value)
      when Nil  then ""
      else           value.to_s
      end
    end

    # AnsibleCollectionConfig.default_collection for one load (issue #2816): real
    # sets it on collection imports and never restores it - `name` is the latest,
    # `final` (the load's LAST collection) is pre-scanned for run-time post-validation.
    # Python's str() spelling of a bool ("True"/"False"), shared by every
    # parser site that renders a YAML bool as Python text.
    private def self.python_bool_text(value : Bool) : String
      value ? "True" : "False"
    end

    # SourceContext.from_value for a value that carries no Origin tag:
    # real prints "Origin: <unknown>" plus the value's repr.
    private def self.unknown_origin_excerpt(text : String) : String
      "Origin: <unknown>\n\n#{text}"
    end

    # SourceContext.from_value for an untagged bool: the loader's bool
    # singletons carry no Origin tag, so real prints "Origin: <unknown>"
    # plus the value's Python repr.
    private def self.unknown_bool_origin(value : Bool) : String
      unknown_origin_excerpt(python_bool_text(value))
    end

    class CollectionDefaultScope
      property name : String?
      getter final : String?
      # The entry playbook's directory: its `collections/ansible_collections`
      # tree is the one real's loader treats as play-adjacent input.
      getter entry_dir : String

      def initialize(@entry_dir : String, @final : String? = nil)
        @name = nil
      end
    end

    # The final default_collection after the whole load rooted at *path* (import
    # structure only; best-effort - unreadable/templated targets stop the scan).
    # when:false imports still count (real forwards, never evaluates, them).
    private def self.scan_final_default_collection(path : String, entry_dir : String,
                                                   seen : Set(String) = Set(String).new) : String?
      expanded = File.expand_path(path)
      return nil if seen.includes?(expanded) || seen.size > 128
      seen << expanded
      content = begin
        File.read(path)
      rescue
        return nil
      end
      yaml = if (memo = parse_memo) && (cached = memo.parsed_playbooks[expanded]?) && cached[0] == content
               cached[1]
             else
               parsed = begin
                 Krikri::YamlUserData.parse(content)
               rescue
                 return nil
               end
               memo.parsed_playbooks[expanded] = {content, parsed} if memo
               parsed
             end
      entries = yaml.as_a? || return nil
      playbook_dir = File.dirname(expanded)
      current = nil
      entries.each do |entry|
        spelling = begin
          import_playbook_spelling(entry)
        rescue
          nil
        end
        next unless spelling
        target = entry.as_h?.try(&.[spelling]?).try(&.as_s?)
        next unless target
        next if target.includes?("{{") || target.empty?
        resolved = resolve_import_playbook_path(target, playbook_dir, entry_dir)
        if collection = import_playbook_collection_name(target, resolved, playbook_dir, entry_dir)
          current = collection
        end
        if nested = scan_final_default_collection(resolved, entry_dir, seen)
          current = nested
        end
      end
      current
    end

    # The `namespace.collection` an import_playbook: target loads a play
    # from, or nil for a plain playbook. Two shapes set real's
    # default_collection:
    #  * the FQCN form _get_collection_playbook_path resolved into the
    #    playbook-adjacent tree,
    #  * any resolved path that lives inside the ENTRY playbook's
    #    `collections/ansible_collections` tree - real's
    #    _get_collection_name_from_path accepts both a relative import
    #    pointing there and the FQCN form, verified against 2.21.6.
    private def self.import_playbook_collection_name(target : String, resolved_path : String,
                                                     playbook_dir : String, entry_dir : String) : String?
      if collection_path = import_playbook_collection_path(target, playbook_dir)
        if File.expand_path(collection_path) == File.expand_path(resolved_path)
          segments = target.split('.')
          package = if segments.size >= 4 && (target.ends_with?(".yml") || target.ends_with?(".yaml"))
                      segments[0...-2]
                    else
                      segments[0...-1]
                    end
          return "#{package[0]}.#{package[1]}" if package.size >= 2
        end
      end
      collection_name_under_entry_tree(resolved_path, entry_dir)
    end

    # `ns.coll` for a file below `<entry playbook dir>/collections/
    # ansible_collections/<ns>/<coll>/`, nil anywhere else.
    private def self.collection_name_under_entry_tree(path : String, entry_dir : String) : String?
      root = collections_tree_root(File.expand_path(entry_dir))
      expanded = File.expand_path(path)
      return nil unless expanded.starts_with?("#{root}#{File::SEPARATOR}")
      segments = expanded[(root.size + 1)..].split(File::SEPARATOR)
      return nil if segments.size < 3
      "#{segments[0]}.#{segments[1]}"
    end

    # The file real resolves an import_playbook: target to: collection FQCN FIRST
    # (entry playbook's adjacent tree), then relative to the importing file
    # (verified vs 2.21.6).
    private def self.resolve_import_playbook_path(target : String, playbook_dir : String,
                                                  collection_root : String? = nil) : String
      if collection_root && !collection_root.empty? && collection_root != playbook_dir
        if collection_path = import_playbook_collection_path(target, collection_root)
          return collection_path
        end
      end
      if collection_path = import_playbook_collection_path(target, playbook_dir)
        return collection_path
      end
      File.expand_path(target, playbook_dir)
    end

    # _get_collection_playbook_path for the PLAYBOOK-ADJACENT collection
    # tree: `<collection>/playbooks/[<subdirs>/]<resource>[.yml|.yaml]`.
    # Deliberately only that tree - it is play INPUT that travels with the
    # playbook (see CollectionIndex's own note), while the controller's
    # installed collections are not name-resolution input for this engine
    # (KNOWN_MISSING.md). An FQCN reference is `ns.coll.resource` with any
    # further segments treated as subdirectories, and a trailing .yml/
    # .yaml belongs to the resource (AnsibleCollectionRef.from_fqcr's
    # playbook split). An unresolvable reference returns nil and the caller
    # falls back to the literal path, as real does.
    private def self.import_playbook_collection_path(name : String, playbook_dir : String) : String?
      return nil unless name.matches?(/\A\w+(\.\w+){2,}\z/)
      segments = name.split('.')
      return nil unless segments[0].matches?(/\A[\p{L}_][\p{L}\p{N}_]*\z/) &&
                        segments[1].matches?(/\A[\p{L}_][\p{L}\p{N}_]*\z/)
      if segments.size >= 4 && (name.ends_with?(".yml") || name.ends_with?(".yaml"))
        resource = "#{segments[-2]}.#{segments[-1]}"
        package = segments[0...-2]
      else
        resource = segments[-1]
        package = segments[0...-1]
      end
      base = File.join(collections_tree_root(playbook_dir),
        package[0], package[1], "playbooks")
      base = File.join([base] + package[2..]) unless package.size == 2
      direct = File.join(base, resource)
      return File.expand_path(direct) if File.exists?(direct)
      unless resource.ends_with?(".yml") || resource.ends_with?(".yaml")
        {".yml", ".yaml"}.each do |extension|
          candidate = "#{direct}#{extension}"
          return File.expand_path(candidate) if File.exists?(candidate)
        end
      end
      nil
    end

    # PlaybookInclude applies the import line's vars:, tags: and when: to
    # every play the imported file contributes (playbook_include.py's
    # load_data loop). Verified against ansible-core 2.21.6:
    #  * vars:  `entry.vars | new_obj.vars` - the import line's values WIN
    #    over the child play's own same-named vars: (and are visible while
    #    the child's templated `hosts:` is resolved);
    #  * tags:  unioned onto the play, which real's extend=True tag chain
    #    then inherits onto every task in it;
    #  * when:  PREPENDED to every imported top-level block and onto the
    #    implicit Gathering Facts task (Task#included_play_when).
    private def self.apply_import_playbook_entry(imported : Playbook,
                                                 entry_vars : Hash(String, JSON::Any),
                                                 entry_tags : Array(Tag),
                                                 entry_when : String?,
                                                 entry_when_list : Array(String)?,
                                                 importing_file : String,
                                                 source_map : YamlSourceMap,
                                                 entry_index : Int32) : Nil
      var_origins = Hash(String, {Int32, Int32}).new
      entry_vars.each_key do |key|
        next unless pos = source_map.at?("#{entry_index}/vars/#{key}")
        var_origins[key] = pos
      end
      parent_items = entry_when ? (entry_when_list || [entry_when]) : nil
      expanded_importer = File.expand_path(importing_file)
      imported.plays.each do |play|
        entry_vars.each do |key, value|
          play.vars[key] = value
          if pos = var_origins[key]?
            play.var_origins[key] = FileVarOrigin.new(expanded_importer, pos[0], pos[1])
          end
        end
        play.tags = (play.tags + entry_tags).uniq unless entry_tags.empty?
        if validation = play.tasks.find { |task| task.validate_argument_spec_kw.c_play? }
          validation.tags = play.tags.empty? ? [Tag.new("always")] : [] of Tag
        end
        render_imported_play_hosts(play, imported.path)
        next unless parent_items
        play.tasks.each do |task|
          own_when = task.when_condition
          own_items = task.when_condition_list || (own_when ? [own_when] : [] of String)
          task.when_condition = own_when ? "(#{entry_when}) and (#{own_when})" : entry_when
          task.when_condition_list = parent_items + own_items
          task.included_play_when = parent_items
        end
        # real does NOT prepend the import's when: to handlers (only
        # pre_tasks/roles/tasks/post_tasks), so the marker is recorded but
        # no condition is merged: it only lets the gather path see the
        # play's conditional when the play itself has no tasks.
        play.handlers.each { |handler| handler.included_play_when = parent_items }
      end
    end

    # real's Play.post_validate templates a play's `hosts:` before the
    # pattern is matched, so an imported play may name its target through
    # the import line's vars: (`hosts: "{{ target_hosts }}"` with
    # `vars: {target_hosts: web}` on the import_playbook: entry - verified
    # vs 2.21.6). krikri resolves hosts without templating, so do the one
    # case the import machinery is responsible for: render with the vars
    # the entry just contributed (plus play vars, vars_files and
    # extra-vars). A value still holding `{{ }}` is left for the old
    # unmatched-pattern path rather than guessed at.
    private def self.render_imported_play_hosts(play : Play, imported_path : String) : Nil
      vars = parse_time_vars(play, File.dirname(imported_path))
      RunOptions.extra_vars.each { |key, value| vars[key] = value }
      substitutor = VarSubstitutor.new(vars: vars)
      case hosts = play.hosts
      when String
        return unless hosts.includes?("{{")
        rendered = begin
          substitutor.substitute(hosts)
        rescue
          return
        end
        return if rendered.includes?("{{")
        play.hosts = rendered
        play.name = rendered if play.name == hosts
      when Array(String)
        rendered_items = hosts.map do |host|
          next host unless host.includes?("{{")
          begin
            rendered = substitutor.substitute(host)
            rendered.includes?("{{") ? host : rendered
          rescue
            host
          end
        end
        return if rendered_items == hosts
        play.hosts = rendered_items
        play.name = rendered_items.join(",") if play.name == hosts.join(",")
      end
    end

    # Parses a `module_defaults:` mapping into {module name => {arg =>
    # value}}. Keys are normalized to the bare module name, because
    # Ansible matches a short key against an FQCN task and vice versa -
    # verified against ansible-core 2.19.4: a `debug:` key supplies
    # defaults to an `ansible.builtin.debug:` task, and an
    # `ansible.builtin.debug:` key to a `debug:` task.
    #
    # An action-group key (`group/aws`) is expanded to its member
    # modules via ActionGroups, which reads the installed collections'
    # meta/runtime.yml exactly as Ansible does.
    def self.parse_module_defaults(yaml : YAML::Any?) : Hash(String, Hash(String, String))
      result = Hash(String, Hash(String, String)).new
      return result unless hash = yaml.try(&.as_h?)

      hash.each do |raw_key, raw_value|
        key = raw_key.to_s
        next unless args = raw_value.as_h?

        # An ACTION GROUP key stands for every module in that group.
        # Membership comes from the installed collections' own
        # meta/runtime.yml, the same source Ansible reads - see
        # ActionGroups. A group no installed collection defines resolves
        # to nothing, which is the honest outcome: there are no modules
        # for it to apply to.
        targets =
          if key.starts_with?("group/")
            members = ActionGroups.modules_for(key)
            # Ansible REFUSES the playbook for a group nothing
            # defines - "could not resolve the module_defaults group
            # <fq name>", exit 4 - rather than ignoring the key.
            unless members
              raise "Error loading module_defaults: could not resolve the module_defaults group #{ActionGroups.qualified_name(key)}"
            end
            members.map { |name| normalize_module_key(name) }
          else
            [normalize_module_key(key)]
          end

        targets.each do |target|
          entry = result[target] ||= Hash(String, String).new
          args.each { |arg, value| entry[arg.to_s] = safe_yaml_to_string(value) }
        end
      end
      result
    end

    def self.normalize_module_key(name : String) : String
      name.includes?('.') ? name.rpartition('.')[2] : name
    end

    # Fills missing args from in-scope module_defaults (nearest scope wins, task's
    # own args win). A nearer entry WHOLLY replaces the outer (real dict.update
    # semantics; live-verified vs 2.21.6, issue #2692) - never merged per key.
    def self.apply_module_defaults(tasks : Array(Task), inherited : Hash(String, Hash(String, String))) : Nil
      tasks.each do |task|
        effective = inherited
        unless task.module_defaults.empty?
          effective = inherited.dup
          task.module_defaults.each do |module_name, args|
            effective[module_name] = args
          end
        end
        task.effective_module_defaults = effective

        if task.block?
          apply_module_defaults(task.block_tasks || [] of Task, effective)
          apply_module_defaults(task.rescue_tasks || [] of Task, effective)
          apply_module_defaults(task.always_tasks || [] of Task, effective)
          next
        end

        next unless defaults = effective[normalize_module_key(task.module_name)]?
        defaults.each do |arg, value|
          task.params[arg] = value unless task.params.has_key?(arg)
        end
      end
    end
  end
end
