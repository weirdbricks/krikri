require "yaml"
require "./keyword_message"
require "./needle_lookup"
require "./unsafe_values"
require "./python_yaml_time"
require "./tag_value"
require "./yaml_source_map"
require "./deprecation_hint"
require "./var_origin"
require "./module_registry"
require "./python_set_order"
require "./loop_resolver"
require "./python_module_runner"
require "./role_loader"
require "./argspec_validator"
require "./role_bool_keywords"
require "./port_keyword"
require "./play_keywords"
require "./throttle_value"
require "./strategy_retry_fallback"
require "./task_executor/error_block"
require "./vault"
require "./variable_substitutor"
require "./run_options"

require "./action_groups"
require "./collection_index"
require "./runtime_plugin_registry"
require "./yaml_user_data"

module Krikri
  # Parser for Ansible YAML playbooks
  class PlaybookParser
    # default_become/-user are the CLI -b/--become BASE defaults every play/block/
    # task inherits (cliargs_deferred_get) - parse inputs because become resolves
    # while parsing (issue #1479). import_chain: true cycles refused; diamonds reload.
    def self.parse(path : String, default_become : Bool = false, default_become_user : String? = nil,
                   import_chain : Array(String) = [] of String,
                   default_collection : CollectionDefaultScope? = nil) : Playbook
      collecting_reserved_warnings do
        unless File.exists?(path)
          raise ImportedPlaybookFileNotFoundError.new(path)
        end
        expanded_path = File.expand_path(path)
        raise ImportPlaybookRecursionError.new if import_chain.includes?(expanded_path)

        # Only the top-level load pre-scans: real's
        # AnsibleCollectionConfig.default_collection is set while a
        # collection playbook loads and never restored afterwards, so a play
        # that loaded BEFORE such an import is still post-validated at RUN
        # time against whatever the LAST collection import left behind (see
        # CollectionDefaultScope#final).
        default_collection ||= begin
          entry_dir = File.dirname(expanded_path)
          CollectionDefaultScope.new(entry_dir, scan_final_default_collection(expanded_path, entry_dir))
        end

        # Every one of these is real's own DataLoader refusal for a file a
        # playbook load reaches: a vault blob with no secret prints the
        # [ERROR] + Origin block at rc=1, an unreadable file (a directory)
        # the read-error line at rc=4.
        content = begin
          Vault.maybe_decrypt(File.read(path))
        rescue Vault::NoSecretsError
          raise VaultFileError.new(path, "Attempting to decrypt but no vault secrets found.")
        rescue Vault::Error
          raise VaultFileError.new(path, "Decryption failed (no vault secrets were found that could decrypt).")
        rescue ex : IO::Error
          raise ImportedPlaybookUnreadableError.new(path, ex)
        end
        parse_string(content, path, default_become, default_become_user,
          import_chain + [expanded_path], default_collection)
      end
    end

    # The task-level source position lookup path for a task at `index`
    # under a section prefix ("0/tasks" for a play's tasks:, "" for a
    # bare task-file list).
    private def self.task_source_prefix(source_prefix : String, index : Int32) : String
      source_prefix.empty? ? index.to_s : "#{source_prefix}/#{index}"
    end

    # Stamps a parsed task with its source file and the YAML position of
    # its own mapping (see YamlSourceMap). Best-effort: without a map or
    # a matching path the task keeps line/col 0 and origin-labeled error
    # output is suppressed for it.
    private def self.stamp_task_source(task : Task, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      task.source_file = source_file
      return unless source_map

      if pos = source_map.at?(task_source_prefix(source_prefix, index))
        task.source_line, task.source_col = pos
      end
      # ansible's load_list_of_tasks get_vars's an include_tasks:/
      # import_role: statement while loading it, so its vars warn before
      # the play starts even if the statement is never reached (issue
      # #1594). Only include_role: waits for execution.
      load_time_warning = task.include_tasks? || (task.include_role? && task.is_static_import?)
      warn_reserved_vars(task.vars.keys, task.source_file, task.source_line,
        load_time_warning ? nil : task, immediate: load_time_warning)
      warn_reserved_register(task.register, task.source_file, task.source_line, task)

      # The task's own `vars:` entries' defining positions - real points a
      # name-template error inside one at its `vars:` value (live-verified
      # 2.19.11: a role task's `vars: {tv: "{{ undef_tv }}"}` reports the
      # tv value's own line/column in the task's file).
      unless task.vars.empty?
        task.vars.each_key do |key|
          next unless source_file
          next unless (pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/vars/#{key}"))
          task.vars_origins[key] = FileVarOrigin.new(File.expand_path(source_file), pos[0], pos[1])
        end
      end
    end

    def self.parse_string(content : String, path : String = "playbook.yml", default_become : Bool = false, default_become_user : String? = nil,
                          import_chain : Array(String) = [] of String,
                          default_collection : CollectionDefaultScope? = nil) : Playbook
      collecting_reserved_warnings do
        # A string parse has no file to pre-scan, so a caller that does not
        # thread a scope in gets one with no final collection: real's
        # pending-play leak only exists for a playbook actually loaded from
        # disk.
        default_collection ||= CollectionDefaultScope.new(File.dirname(File.expand_path(path)))
        parse_string_uncollected(content, path, default_become, default_become_user, import_chain, default_collection)
      end
    end

    private def self.parse_string_uncollected(content : String, path : String = "playbook.yml", default_become : Bool = false, default_become_user : String? = nil,
                                              import_chain : Array(String) = [] of String,
                                              default_collection : CollectionDefaultScope? = nil) : Playbook
      playbook = Playbook.new(path)
      yaml = load_playbook_yaml(content, path)
      validate_playbook_document(yaml, content, path)

      playbook_dir = File.dirname(path)

      # ansible-core 2.19 (constructor.py construct_mapping) warns on
      # duplicate mapping keys at LOAD time, before any play output, and
      # DataLoader caches the parse, so each file is warned on exactly
      # once per load - the scan here is hoisted out of the per-play loop
      # below so a multi-play playbook can't re-warn per play.
      source_map = YamlSourceMap.scan(content)
      warn_duplicate_map_keys(path, source_map)

      yaml.as_a.each_with_index do |play_yaml, index|
        parse_playbook_entry(playbook, play_yaml, index, path, playbook_dir, source_map, default_become, default_become_user, import_chain, default_collection)
      end

      if playbook.plays.empty?
        raise "No valid plays found in playbook"
      end

      playbook
    end

    private def self.load_playbook_yaml(content : String, path : String) : YAML::Any
      begin
        UnsafeValues.mark_yaml_text(content, path)
        expanded = File.expand_path(path)
        if (memo = parse_memo) && (cached = memo.parsed_playbooks[expanded]?) && cached[0] == content
          cached[1]
        else
          parsed = Krikri::YamlUserData.parse(content)
          memo.parsed_playbooks[expanded] = {content, parsed} if memo
          parsed
        end
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, content, ex)
      end
    end

    private def self.validate_playbook_document(yaml : YAML::Any, content : String, path : String) : Nil
      # real's loader returns None for an empty (or comment-only) file and
      # Playbook._load_playbook_data refuses that as "Empty playbook,
      # nothing to do: <path>" (rc=4) - not the non-list NoneType message
      # (live-verified vs 2.21.6, top-level and imported alike).
      raise EmptyPlaybookError.new(path) if yaml.raw.nil?

      # libyaml accepts what Ansible refuses: a file whose unquoted
      # template parses as a collection used as a mapping key. The check
      # sits AFTER the parse so a genuine syntax error keeps its own
      # libyaml-derived report.
      check_template_quoting(path, content)

      # Playbook is an array of plays. A non-list document (a bare
      # string, a mapping) is Ansible's own playbook-load refusal -
      # "[ERROR]: A playbook must be a list of plays, got a <class '...'>
      # instead: <path>" with the document's Origin at 1:1, rc=4
      # (live-verified vs 2.19.11: a mapping document renders
      # _AnsibleTaggedDict and shows the file's first source line).
      unless yaml.as_a?
        type_name = datatag_type_name(yaml.raw)
        message = "A playbook must be a list of plays, got a <class '#{type_name}'> instead: #{path}"
        render = String.build do |io|
          io << "[ERROR]: " << message << "\n"
          if ErrorBlock.positionless_source?(path)
            io << "Origin: " << File.expand_path(path) << "\n\n"
          elsif File.file?(path)
            io << "Origin: " << File.expand_path(path) << ":1:1\n"
            io << "\n"
            first_line = source_lines(path).try(&.first?).try(&.chomp)
            if first_line && !first_line.empty?
              io << "1 " << first_line << "\n"
              io << "  ^ column 1\n"
            end
            io << "\n"
          end
        end
        raise PlaybookNotListError.new(message, render)
      end
    end

    private def self.parse_playbook_entry(playbook : Playbook, play_yaml : YAML::Any, index : Int32, path : String, playbook_dir : String, source_map : YamlSourceMap, default_become : Bool, default_become_user : String?, import_chain : Array(String), default_collection : CollectionDefaultScope?) : Nil
      if import_spelling = import_playbook_spelling(play_yaml)
        import_entry = play_yaml.as_h || raise "BUG: import entry is not a mapping"
        # Real builds the entry as a PlaybookInclude before touching the
        # imported file: _validate_attributes refuses a key the class
        # does not declare (`hosts:` on an import line), then the vars:
        # field load refuses a non-mapping, then validate/post_validate
        # refuse a list/null/undefined value. The order matters - a bad
        # key wins over a bad value, and both win over opening the file.
        validate_import_playbook_attributes(import_entry, File.expand_path(path), source_map, index)
        # PlaybookInclude's own `vars:` field load refuses a non-mapping
        # value on the import_playbook: line itself at load time (rc=4,
        # live-verified vs 2.19.11: "Vars in a PlaybookInclude must be
        # specified as a dictionary.") - checked before the imported
        # file even parses, matching real's load order (issue #815).
        if (imp_pb_vars_raw = play_yaml["vars"]?) && !imp_pb_vars_raw.raw.nil? && imp_pb_vars_raw.as_h?.nil?
          raise_non_dict_vars("PlaybookInclude", File.expand_path(path), source_map, index.to_s)
        end
        import_path = render_import_playbook_target(import_entry, import_spelling, path, playbook_dir, source_map, index)
        # PlaybookInclude carries its own vars:/tags:/when: onto every
        # play the imported file contributes - see
        # apply_import_playbook_entry's own comment.
        entry_vars = yaml_vars_hash(play_yaml["vars"]?)
        entry_tags = play_yaml["tags"]?.try { |tags_yaml| load_tag_list(tags_yaml, path, source_map, "#{index}/tags") } || [] of Tag
        unless entry_tags.empty?
          warn_reserved_tagnames(play_yaml["tags"], path, source_map, "#{index}/tags")
        end
        entry_when = play_yaml["when"]?.try { |v| optional_condition_to_string(v) }
        entry_when_list = play_yaml["when"]?.try { |v| condition_to_list(v) }
        begin
          resolved_import_path = resolve_import_playbook_path(import_path, playbook_dir, default_collection.try(&.entry_dir))
          # PlaybookInclude sets AnsibleCollectionConfig.default_collection
          # when the file it loaded is a collection playbook (by FQCN, or
          # by living inside a collection tree real's loader sees), and
          # never restores it - every play parsed from here on, in ANY
          # file of this load, resolves its bare module names against that
          # collection first (issue #2816).
          if default_collection
            if collection = import_playbook_collection_name(import_path, resolved_import_path,
                 playbook_dir, default_collection.entry_dir)
              default_collection.name = collection
            end
          end
          imported = parse(resolved_import_path, default_become, default_become_user, import_chain, default_collection)
          apply_import_playbook_entry(imported, entry_vars, entry_tags, entry_when, entry_when_list,
            path, source_map, index)
          playbook.plays.concat(imported.plays)
        rescue ex : TypedRefusal
          raise ex
        rescue ex : TypeCastError
          raise ex
        rescue ex
          puts "Warning: Failed to import playbook '#{import_path}': #{ex.message}".colorize(:yellow)
        end
        return
      end

      begin
        play = parse_play(play_yaml, index, playbook_dir, File.expand_path(path), source_map, default_become, default_become_user, default_collection)
        playbook.plays << play
      rescue ex : TypedRefusal
        raise ex
      rescue ex : TypeCastError
        raise ex
      rescue ex
        puts "Warning: Failed to parse play #{index + 1}: #{ex.message}".colorize(:yellow)
      end
    end

    def self.validate(playbook : Playbook) : Array(String)
      warnings = [] of String

      playbook.plays.each_with_index do |play, play_index|
        if play.tasks.empty? && play.handlers.empty?
          warnings << "Play #{play_index + 1} '#{play.name}' has no tasks"
        end

        # Check for unimplemented plugins (recursing into block/rescue/always)
        flatten_tasks(play.tasks).each do |task|
          # A templated action:/local_action: module name only resolves at
          # run time (Task#templated_action) - the raw `{{ }}` text here is
          # expected, not an unimplemented plugin.
          next if task.templated_action
          # An unavailable_module task resolved to nothing - a
          # library/<name>.py source (runs via PythonModuleRunner) or a
          # plain unimplemented module (graceful runtime skip); skip it here.
          next if task.unavailable_module
          # An external module plugin (issue #1755) is a supported module
          # too; the registry is consulted exactly like AVAILABLE_PLUGINS.
          next if RuntimePluginRegistry.registered?(task.module_name)
          unless AVAILABLE_PLUGINS.includes?(task.module_name)
            warnings << "Task '#{task.name}' uses unimplemented plugin: #{task.module_name}"
          end
        end
      end

      warnings
    end

    def self.stats(playbook : Playbook) : Hash(String, Int32)
      stats = {
        "plays"        => playbook.plays.size,
        "tasks"        => 0,
        "handlers"     => 0,
        "modules_used" => 0,
      }

      modules = Set(String).new

      playbook.plays.each do |play|
        flat_tasks = flatten_tasks(play.tasks)
        flat_handlers = flatten_tasks(play.handlers)

        stats["tasks"] += flat_tasks.size
        stats["handlers"] += flat_handlers.size

        flat_tasks.each { |task| modules.add(task.module_name) }
        flat_handlers.each { |handler| modules.add(handler.module_name) }
      end

      stats["modules_used"] = modules.size
      stats
    end

    # Expands block: tasks into their nested tasks recursively, dropping
    # the "_block" pseudo-task entries. Ansible resolves modules only for
    # tasks actually reached (see TaskExecutor#reachable_unavailable_modules).

    private def self.flatten_tasks(tasks : Array(Task)) : Array(Task)
      tasks.flat_map do |task|
        if task.block?
          flatten_tasks(task.block_tasks || [] of Task) +
            flatten_tasks(task.rescue_tasks || [] of Task) +
            flatten_tasks(task.always_tasks || [] of Task)
        elsif task.include_tasks? || task.include_role?
          # Dynamic: the included content (and even the file path/role
          # name, which may be templated) isn't known until this task
          # actually runs, so there's nothing to flatten into and nothing
          # to warn about as an "unimplemented plugin" here.
          [] of Task
        elsif task.include_vars? || task.meta? || task.validate_argument_spec?
          # Controller-side pseudo-modules (see their own Task field
          # comments) - never a real plugin binary, so never checked
          # against AVAILABLE_PLUGINS.
          [] of Task
        else
          [task]
        end
      end
    end
  end
end

require "./playbook_parser/errors"
require "./playbook_parser/parse_records"
require "./playbook_parser/task"
require "./playbook_parser/play"
require "./playbook_parser/warnings"
require "./playbook_parser/module_resolution"
require "./playbook_parser/import_playbook"
require "./playbook_parser/play_parsing"
require "./playbook_parser/task_parsing"
require "./playbook_parser/task_keywords"
require "./playbook_parser/loops"
require "./playbook_parser/blocks"
require "./playbook_parser/import_tasks"
require "./playbook_parser/include_tasks"
require "./playbook_parser/include_role"
require "./playbook_parser/pseudo_tasks"
require "./playbook_parser/refusal_renders"
require "./playbook_parser/module_params"
require "./playbook_parser/free_form_params"
