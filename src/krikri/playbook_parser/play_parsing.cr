require "../playbook_parser"
require "../yaml_user_data"

module Krikri
  class PlaybookParser
    private def self.parse_play(yaml : YAML::Any, index : Int32, playbook_dir : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, default_become : Bool = false, default_become_user : String? = nil, default_collection : CollectionDefaultScope? = nil) : Play
      validate_play_document(yaml, source_file, source_map, index)

      play, explicit_name = build_play(yaml, source_file, source_map, index)
      apply_play_connection_settings(play, yaml, index, source_file, source_map, default_become, default_become_user)
      apply_play_strategy_settings(play, yaml, index, source_file, source_map, playbook_dir)
      apply_play_collections_and_vars(play, yaml, index, source_file, source_map, playbook_dir, default_collection)

      name = play.name

      # Execution order pre_tasks, roles:, tasks:, post_tasks: (pre_tasks was
      # entirely unparsed - geerlingguy molecule converge shape). Handler flush
      # timing across sections is not modeled separately; sequencing is exact.
      pre_tasks = [] of Task
      # What a static import_tasks: inside this play may template its file
      # path against: real's VariableManager.get_vars(play=play,
      # task=task) at load time - play vars/vars_files and extra-vars.
      # Built before the first section so pre_tasks: gets it too.
      pre_parse_vars = parse_time_vars(play, playbook_dir)
      if pre_tasks_yaml = yaml["pre_tasks"]?.try(&.as_a?)
        pre_tasks = parse_tasks(pre_tasks_yaml, play, "pre_task in play '#{name}'", play_tasks_context(play, playbook_dir, pre_parse_vars, source_file, source_map, "#{index}/pre_tasks"))
      end

      role_tasks, role_handlers = load_play_roles(play, yaml, index, playbook_dir, source_file, source_map)

      # Parse tasks. Rebuild the load-time var view now that the roles:
      # section has contributed its defaults/exports - real's Play.load_data
      # loads roles before tasks, so their defaults are already in
      # get_vars for these imports.
      parse_vars = parse_time_vars(play, playbook_dir)
      own_tasks = [] of Task
      if tasks_yaml = yaml["tasks"]?.try(&.as_a?)
        own_tasks = parse_tasks(tasks_yaml, play, "task in play '#{name}'", play_tasks_context(play, playbook_dir, parse_vars, source_file, source_map, "#{index}/tasks"))
      end

      post_tasks = [] of Task
      post_parse_vars = parse_time_vars(play, playbook_dir)
      if post_tasks_yaml = yaml["post_tasks"]?.try(&.as_a?)
        post_tasks = parse_tasks(post_tasks_yaml, play, "post_task in play '#{name}'", play_tasks_context(play, playbook_dir, post_parse_vars, source_file, source_map, "#{index}/post_tasks"))
      end

      validation_task = build_play_validate_argspec_task(play, yaml["validate_argspec"]?, explicit_name, source_file, source_map, index, playbook_dir)
      apply_play_templated_keywords(play, yaml, index, source_file, source_map, playbook_dir)
      play.tasks = pre_tasks + role_tasks + own_tasks + post_tasks
      play.tasks.unshift(validation_task) if validation_task
      pre_tasks.each(&.section = Task::Section::PreTasks)
      post_tasks.each(&.section = Task::Section::PostTasks)
      validation_task.try(&.section = Task::Section::PreTasks)
      apply_module_defaults(play.tasks, play.module_defaults)
      apply_module_defaults(play.handlers, play.module_defaults)

      apply_play_run_once_keyword(play, yaml, index, source_file, source_map)

      own_handlers = [] of Task
      if handlers_yaml = yaml["handlers"]?.try(&.as_a?)
        own_handlers = parse_tasks(handlers_yaml, play, "handler", play_tasks_context(play, playbook_dir, parse_time_vars(play, playbook_dir), source_file, source_map, "#{index}/handlers", handler: true))
      end
      # The play's own handlers: section is one handler block of its own,
      # loaded after every role's blocks - see Task#handler_block_id.
      play_handlers_block_id = (role_handlers.max_of?(&.handler_block_id) || 0) + 1
      own_handlers.each { |handler| handler.handler_block_id = play_handlers_block_id }
      play.handlers = role_handlers + own_handlers

      apply_play_task_inheritance(play, yaml, index, source_file, source_map)

      # Every STATIC import_role: this play parsed (pre_tasks:, tasks:,
      # post_tasks:, a role's own files and their nested imports) joins
      # the play-wide defaults layer now, i.e. after the roles: entries
      # already published theirs - see Play#pending_static_role_scope.
      RoleLoader.flush_static_role_scope(play)

      play
    end

    private def self.validate_play_document(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : Nil
      unless yaml.as_h?
        raise "Play must be a YAML mapping (hash)"
      end

      # Real validates the play's keys against Play.FieldAttributes before any
      # field is read, so the first unknown key in playbook order refuses
      # the whole run (issue #2694). Runs before the parse below so a bad
      # key can never be silently dropped.
      validate_play_attributes(yaml, source_file, source_map, index)
      validate_play_validate_argspec_type(yaml, source_file, source_map, index)

      # Same load-time keyword value checks as parse_task's, with the play's
      # own positions: collections first (Task.preprocess_data validates it
      # before any attribute walk), then _load_tags, then Base.validate's
      # isa='string' check (issue #2922).
      validate_collections_keyword(yaml.as_h, source_file, source_map, index.to_s)
      validate_tags_keyword(yaml.as_h, source_file, source_map, index.to_s)
      validate_name_keyword(yaml.as_h, source_file, source_map, index.to_s)
    end

    # Builds the Play object and returns {play, explicit_name} (issue #3282).
    private def self.build_play(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : {Play, String?}
      # `name:` present but empty (nil) must behave like a MISSING name,
      # not raise - YAML::Any#[]? returns a value for a null-valued key,
      # so the plain as_s here raised "Cast from Nil to String failed"
      # (surfaced as a raw "Warning: Skipping task"; role
      # armov.zabbix_agent2_lit_trellis_custom's tasks/main.yml, issue #11).
      # Real (2.19.11) accepts a null name and displays the action.
      explicit_name = yaml["name"]?.try(&.as_s?)

      hosts_yaml = yaml["hosts"]?
      unless hosts_yaml
        # Ansible's required-field refusal, not a per-play parse warning:
        # Play.post_validate raises at load time and the whole run stops
        # with the play mapping's Origin (issue #2781).
        message = "The field 'hosts' is required but was not set."
        raise PlayHostsRequiredError.new(message,
          origin_error_render_at(message, source_file, source_map,
            source_map.try(&.at?(index.to_s))))
      end

      hosts = if hosts_yaml.as_a?
                hosts_yaml.as_a.map(&.as_s)
              else
                hosts_yaml.as_s
              end

      # A nameless play displays as its `hosts:` value in Ansible
      # (`PLAY [all]`, `PLAY [web,db]` for a list) - not a generic
      # "Play N" placeholder, which ansible-playbook never shows.
      name = explicit_name || (hosts.is_a?(Array) ? hosts.join(",") : hosts)

      play = Play.new(name, hosts)
      # Stamp the play's own source position (start of its YAML mapping):
      # feeds the implicit Gathering Facts task's `task path:` line at -vv.
      play.source_file = source_file
      if pos = source_map.try(&.at?(index.to_s))
        play.source_line = pos[0]
        play.source_col = pos[1]
      end
      {play, explicit_name}
    end

    private def self.apply_play_connection_settings(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?, default_become : Bool, default_become_user : String?) : Nil
      # -b/--become and --become-user are Ansible's base defaults for the
      # become-family keywords (base.py: FieldAttribute(default=
      # cliargs_deferred_get('become'))), so a play, block or task that
      # writes its own value still wins - resolve_become's "written
      # value, else play, else command line" ladder. `become: false`
      # written on the play must therefore stay false; only an ABSENT
      # key falls through to the command line (same false-vs-nil trap
      # resolve_become exists to avoid).
      written_become = parse_become_value(yaml["become"]?)
      play.become = written_become.nil? ? default_become : written_become
      # A play-level become: is an inherited FieldAttribute, so real does
      # NOT post-validate it when the play starts: each task it reaches
      # fails the keyword conversion as it runs (issue #1497). Carrying
      # the unconvertible text as the play's ambient default lets every
      # task and handler that lacks its own become: pick it up while the
      # tasks parse, and its value token labels the chain's lower links.
      play.become_invalid = invalid_bool_keyword_text(yaml["become"]?)
      if play_hash = yaml.as_h?
        play.invalid_keywords = layer_invalid_keywords(play.invalid_keywords, play_hash) do |keyword|
          play_keyword_origin(source_file, source_map, index, keyword)
        end
      end
      if play_hash = yaml.as_h?
        play.templated_keywords = layer_templated_keywords(play.templated_keywords, play_hash)
        chained = play.templated_keywords.keys
        {"become_user", "become_flags", "ignore_errors"}.each do |keyword|
          chained << keyword if template_expression(play_hash[keyword]?)
        end
        chained.each do |keyword|
          if origin = play_keyword_origin(source_file, source_map, index, keyword)
            play.record_keyword_origin(keyword, origin)
          end
        end
      end
      play.become_expr = yaml.as_h?.try { |task_hash| become_expr(task_hash) }
      if play.become_invalid || play.become_expr
        if origin = play_keyword_origin(source_file, source_map, index, "become")
          play.record_keyword_origin("become", origin)
        end
      end
      play.become_user = yaml["become_user"]?.try(&.as_s) || default_become_user
      play.become_flags = yaml["become_flags"]?.try(&.as_s)
      play.become_method = yaml["become_method"]?.try(&.as_s)
      {"become_user", "become_flags", "become_method"}.each do |keyword|
        if origin = play_keyword_origin(source_file, source_map, index, keyword)
          play.become_keyword_origins[keyword] = origin
        end
      end
      gather_facts_yaml = yaml["gather_facts"]?
      gather_facts_parsed = parse_become_value(gather_facts_yaml)
      play.gather_facts = gather_facts_parsed.nil? ? true : gather_facts_parsed
      play.gather_facts_set = !gather_facts_yaml.nil?
      play.force_handlers = parse_become_value(yaml["force_handlers"]?) || false
      play.keyword_failure = PlayKeywords.failure(yaml.as_h, source_map, index.to_s)
      play.check_mode = parse_optional_bool_or_template(yaml["check_mode"]?)
      play.check_mode_expr = template_expression(yaml["check_mode"]?)
      play.diff_mode = parse_optional_bool_or_template(yaml["diff"]?)
      play.diff_mode_expr = template_expression(yaml["diff"]?)

      play.order = yaml["order"]?.try { |value| safe_yaml_to_string(value).strip }
      play.remote_user = yaml["remote_user"]?.try { |entry| safe_yaml_to_string(entry).strip }
      parsed_port = PortKeyword.parse(yaml["port"]?)
      play.port = parsed_port.number
      play.port_expr = parsed_port.expr
      play.port_invalid = parsed_port.invalid
      play.port_origin = keyword_value_origin_tuple(source_file, source_map, "", index, "port") if parsed_port.written?
      play.connection = yaml["connection"]?.try { |entry| safe_yaml_to_string(entry).strip }
      play.debugger = yaml["debugger"]?.try { |entry| safe_yaml_to_string(entry).strip }
      # Play-level ignore_unreachable: is inherited by every task and
      # handler that does not write its own, exactly like ignore_errors:
      # (ansible makes both inherited FieldAttributes). Read BEFORE the
      # tasks parse because the ambient value is consumed there.
      play.ignore_unreachable = parse_become_value(yaml["ignore_unreachable"]?) || false
      if written_no_log = yaml["no_log"]?
        play.no_log_scope = no_log_scope_for(written_no_log,
          keyword_value_origin_tuple(source_file, source_map, "", index, "no_log"))
      end
      play.task_timeout, play.task_timeout_expr = parse_timeout_value(yaml["timeout"]?)
      play.task_timeout_invalid = invalid_int_keyword_repr(yaml["timeout"]?)
      play.task_timeout_origin = keyword_value_origin_tuple(source_file, source_map, "", index, "timeout")
      play.throttle_value = sourced_throttle_value(yaml["throttle"]?, source_file, source_map, "", index)

      # environment: at play scope - the env-var dict every task in the
      # play inherits (live-verified vs 2.19.11: a play-level
      # `environment: {PATH: ...}` applies to every task, so a bare
      # `command:` with argv finds its binary on the given PATH). A
      # task's or block's own environment: wins per variable.
      play_env = parse_environment_layers(yaml["environment"]?)
      unless play_env.empty?
        play.environment_layers = play_env
        play.environment_layer_origins = environment_layer_origins(yaml["environment"]?, source_file, source_map, index.to_s)
      end
    end

    private def self.apply_play_strategy_settings(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?, playbook_dir : String) : Nil
      # An unset `strategy:` falls back to ANSIBLE_STRATEGY, ansible-core's
      # DEFAULT_STRATEGY setting; the play keyword always wins over it
      # (verified against ansible-core 2.21.6: `strategy: linear` still
      # runs linearly with ANSIBLE_STRATEGY=free). krikri has no
      # ansible.cfg parser, so the env var is the only source of that
      # default. An empty value stays unset: ansible's own loader dies on
      # one with an internal "non-empty plugin name is required" traceback,
      # which is not behavior worth reproducing.
      play.strategy = yaml["strategy"]?.try { |value| safe_yaml_to_string(value).strip } ||
                      ENV["ANSIBLE_STRATEGY"]?.presence
      if subset_yaml = yaml["gather_subset"]?
        # An empty token is KEPT, not dropped: real forwards the play
        # keyword into the fact module's argument spec unchanged, so
        # `gather_subset: ""` (or [""]) reaches get_collector_names as the
        # empty token and fails the implicit gather with `Bad subset ''`
        # (issue #2897). A literal `[]` stays the empty sequence, which
        # Ansible treats as its "all" default.
        play.gather_subset =
          if list = subset_yaml.as_a?
            list.map { |token| safe_yaml_to_string(token).strip }
          else
            safe_yaml_to_string(subset_yaml).split(',', remove_empty: false).map(&.strip)
          end
      end
      if timeout_yaml = yaml["gather_timeout"]?
        play.gather_timeout = safe_yaml_to_string(timeout_yaml).strip.to_i64?
      end
      if fact_path_yaml = yaml["fact_path"]?
        path = safe_yaml_to_string(fact_path_yaml).strip
        play.fact_path = path unless path.empty?
      end
      # Unresolvable strategy: real REFUSES (rc=1, verified vs 2.19.4) rather than
      # falling back - third-party plugins included (#1439/#1657). StrategyRetryFallback
      # env is the opt-in to the linear stand-in (#1542), printing real's pair verbatim.
      if strategy = play.strategy
        unless strategy.empty? || VALID_STRATEGIES.includes?(strategy)
          if source = strategy_plugin_source(strategy, playbook_dir)
            if Krikri::StrategyRetryFallback.settings
              warn_third_party_strategy_deprecation
              play.ignored_strategy_plugin = true
            else
              raise UnexecutableStrategyPluginError.new(strategy, source)
            end
          else
            # Real prints a PLAY banner to stdout first, then this
            # [ERROR] line with the play's Origin block to stderr (see
            # fail_invalid_strategy in krikri-playbook.cr), so the refusal
            # is deferred to the play's start instead of raised here at
            # load; the block is built here where the source map lives,
            # at the play mapping real wraps (issue #3484).
            message = "Invalid play strategy specified: #{strategy}"
            render = origin_error_render_at(message, source_file, source_map,
              source_map.try(&.at?(index.to_s)))
            play.invalid_strategy_render = render
          end
        end
      end
      play.module_defaults = parse_module_defaults(yaml["module_defaults"]?)
      play.any_errors_fatal = parse_become_value(yaml["any_errors_fatal"]?) || false
      if mfp = yaml["max_fail_percentage"]?
        play.max_fail_percentage = PlayKeywords.percent_value(mfp)
      end
    end

    private def self.apply_play_collections_and_vars(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?, playbook_dir : String, default_collection : CollectionDefaultScope?) : Nil
      # collections: string/list resolved through by this play's bare names.
      # default_collection is prepended to every play (issue #2816); a no-list play
      # loaded before any collection import picks up the load's final one at run time.
      current_default = default_collection.try(&.name)
      if collections_yaml = yaml["collections"]?
        if list = collections_yaml.as_a?
          play.collections = list.compact_map(&.as_s?)
        elsif s = collections_yaml.as_s?
          play.collections = [s]
        end
        if (collection = current_default) && !play.collections.includes?(collection)
          play.collections.unshift(collection)
        end
      elsif collection = current_default || default_collection.try(&.final)
        play.collections = [collection]
      end
      # Task parsing below resolves bare module names against this play's
      # collection list, and needs the entry playbook's adjacent collection
      # tree to find a collection's own module files (a collection
      # playbook's own directory has no `collections/` below it).
      play.collection_root_dir = default_collection.try(&.entry_dir)
      play.default_collection = current_default

      # vars_files: real's Play.get_vars_files wraps a scalar string as one
      # entry and leaves a top-level null as an empty list, while each item
      # of a list/nested list is validated after templating: non-strings
      # refuse the play with the field's native type name (rc=4).
      if vars_files_yaml = yaml["vars_files"]?
        unless vars_files_yaml.raw.nil?
          top_list = vars_files_yaml.as_a?
          entries = top_list || [vars_files_yaml]
          entries.each_with_index do |entry, entry_index|
            if alternatives = entry.as_a?
              alternatives.each_with_index do |alt, alt_index|
                validate_vars_files_entry(alt, source_file, source_map, "#{index}/vars_files/#{entry_index}/#{alt_index}")
              end
              play.vars_files << alternatives.map { |alt| alt.as_s }
            else
              path = top_list ? "#{index}/vars_files/#{entry_index}" : "#{index}/vars_files"
              validate_vars_files_entry(entry, source_file, source_map, path)
              play.vars_files << [entry.as_s]
            end
          end
          # ansible-core loads a play's vars_files while finalizing the play,
          # before any play output - a reserved top-level name in such a file
          # warns (Origin block and all) on stderr BEFORE the PLAY banner. A
          # templated path is only resolvable per host at runtime, so only
          # literal candidates are checked here; the runtime loader in
          # TaskExecutor#load_vars_files covers those too, and the per
          # file+key dedup set turns the overlap into a no-op rather than a
          # double warning.
          play.vars_files.each do |candidates|
            candidates.each do |candidate|
              next if candidate.includes?("{{")
              path = vars_files_candidate_paths(candidate, playbook_dir).find { |candidate_path| File.file?(candidate_path) }
              next unless path
              warn_reserved_toplevel_vars_file(path)
              break
            end
          end
        end
      end

      # serial: accepts a scalar (`serial: 2`, `serial: "50%"`) or a list
      # of them (`serial: [1, 2]`), where each entry sizes one batch and
      # the LAST entry sizes every remaining batch.
      if serial_yaml = yaml["serial"]?
        entries = serial_yaml.as_a? || [serial_yaml]
        play.serial = entries.map { |entry| serial_batch_token(entry) }
        play.serial = play.serial.map(&.strip).reject(&.empty?)
      end

      # A non-mapping play `vars:` is ansible-core's own playbook-load
      # refusal - Base._load_vars with the Play class name, rc=4, before
      # any play banner (issue #815).
      if (play_vars_raw = yaml["vars"]?) && !play_vars_raw.raw.nil? && play_vars_raw.as_h?.nil?
        raise_non_dict_vars("Play", source_file, source_map, index.to_s)
      end
      if vars_yaml = yaml["vars"]?.try(&.as_h?)
        validate_variable_mapping_names(vars_yaml, source_file, source_map, "#{index}/vars")
        vars_yaml.each do |key, value|
          play.vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
          if source_map && source_file && (pos = source_map.at?("#{index}/vars/#{key}"))
            play.var_origins[key.to_s] = FileVarOrigin.new(File.expand_path(source_file), pos[0], pos[1])
          end
        end
        warn_reserved_vars(vars_yaml.keys.map(&.to_s), source_file, play_start_line(source_map, index))
      end

      # Only now that the play's vars have been parsed can a templated
      # vars_files path be resolved (ansible finalizes vars_files with
      # those vars available). A path still holding `{{ }}` here depends
      # on facts, so TaskExecutor's runtime loader has to check it.
      check_play_vars_files(play, playbook_dir)
      apply_play_vars_prompt(play, yaml, index, source_file, source_map, playbook_dir)

      # The map stays on the play: the roles: entries' invocation vars are
      # labeled from it by RoleLoader.load_roles.
      play.source_map = source_map

      # A scalar `tags: never` on the play itself is as valid as the list
      # form (real Ansible treats any task keyword list-or-scalar here).
      if tags_yaml = yaml["tags"]?
        play.tags = render_play_tag_list(tags_yaml, play, playbook_dir, source_file, source_map, "#{index}/tags")
        warn_reserved_tagnames(tags_yaml, source_file, source_map, "#{index}/tags")
      end
    end

    private def self.validate_vars_files_entry(entry : YAML::Any, source_file : String?, source_map : YamlSourceMap?, path : String) : Nil
      return if entry.raw.is_a?(String)
      raw = entry.raw
      type_name = case raw
                  when Nil          then "NoneType"
                  when Bool         then "bool"
                  when Int64, Int32 then "int"
                  when Float64      then "float"
                  when Array        then "list"
                  when Hash         then "dict"
                  when Time         then Krikri.python_yaml_time_text(raw).size > 10 ? "datetime" : "date"
                  else                   "object"
                  end
      message = "Invalid `vars_files` value of type '#{type_name}'."
      help = "A `vars_files` value should either be a string or list of strings."
      node = case raw
             when Nil
               ErrorBlock::Node.new(message, help_text: help)
             when Bool
               ErrorBlock::Node.new(message, source_context: unknown_origin_excerpt(raw ? "True" : "False"), help_text: help)
             else
               pos = source_map.try(&.at?(path))
               if pos && source_file
                 ErrorBlock::Node.new(message,
                   source_context: ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1]),
                   help_text: help)
               else
                 ErrorBlock::Node.new(message, help_text: help)
               end
             end
      raise KeywordValueTypeError.new("[ERROR]: " + ErrorBlock.format_event(node))
    end

    private def self.apply_play_vars_prompt(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?, playbook_dir : String) : Nil
      prompts_yaml = yaml["vars_prompt"]? || return
      return if prompts_yaml.raw.nil?
      ds_pos = source_map.try(&.at?("#{index}/vars_prompt"))
      entries = [] of {YAML::Any, String}
      if list = prompts_yaml.as_a?
        list.each_with_index { |entry, i| entries << {entry, "#{index}/vars_prompt/#{i}"} }
      else
        entries << {prompts_yaml, "#{index}/vars_prompt"}
      end
      template_vars = play_level_template_vars(play, playbook_dir)
      entries.each do |(entry, path)|
        fields = entry.as_h?
        unless fields
          message = "Invalid variable file contents."
          help = "Variable files must contain either a dictionary of variables, or a list of dictionaries."
          pos = source_map.try(&.at?(path)) || ds_pos
          node = if pos && source_file
                   ErrorBlock::Node.new(message,
                     source_context: ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1]),
                     help_text: help)
                 else
                   ErrorBlock::Node.new(message, help_text: help)
                 end
          raise KeywordValueTypeError.new("[ERROR]: " + ErrorBlock.format_event(node))
        end
        unless fields.has_key?(YAML::Any.new("name"))
          message = "Invalid vars_prompt data structure, missing 'name' key"
          raise KeywordValueTypeError.new(origin_error_render_at(message, source_file, source_map, ds_pos))
        end
        fields.each_key do |key|
          key_str = key.to_s
          next if VARS_PROMPT_KEYS.includes?(key_str)
          message = "Invalid vars_prompt data structure, found unsupported key '#{key_str}'"
          raise KeywordValueTypeError.new(origin_error_render_at(message, source_file, source_map, ds_pos))
        end
        rendered_entry = Hash(String, String).new
        fields.each do |key, field_value|
          key_str = key.to_s
          rendered_entry[key_str] = render_vars_prompt_field(field_value, template_vars, source_file, source_map, "#{path}/#{key_str}")
        end
        play.vars_prompt << rendered_entry
      end
    end

    private def self.render_vars_prompt_field(field_value : YAML::Any, vars : Hash(String, JSON::Any), source_file : String?, source_map : YamlSourceMap?, path : String) : String
      if field_value.raw.is_a?(String) && Krikri.templated_text?(field_value.as_s)
        value, error = render_play_template_value(field_value.as_s, vars)
        if error
          render = origin_error_render_at(error.message || "undefined", source_file, source_map, vars_prompt_field_position(source_map, path))
          raise KeywordValueTypeError.new(render, 1)
        end
        if rendered = value
          return python_str_for_template_value(rendered)
        end
      end
      vars_prompt_field_string(field_value)
    end

    private def self.apply_play_templated_keywords(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?, playbook_dir : String) : Nil
      template_vars = play_level_template_vars(play, playbook_dir)
      undefined_node : ErrorBlock::Node? = nil
      {"gather_facts", "gather_subset", "gather_timeout"}.each do |keyword|
        raw = yaml[keyword]?.try(&.as_s?)
        next unless raw && Krikri.templated_text?(raw)
        value, error = render_play_template_value(raw, template_vars)
        if error
          if undefined_node.nil?
            message = KeywordMessage.bare(keyword, error.message || "undefined")
            context = if source_file && (pos = source_map.try(&.at?("#{index}/#{keyword}")))
                        ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
                      end
            undefined_node = ErrorBlock::Node.new(message, source_context: context)
          end
          next
        end
        if val = value
          case keyword
          when "gather_facts"
            unless (converted = play_keyword_bool_value(val)).nil?
              play.gather_facts = converted
            end
          when "gather_subset"
            play.gather_subset = case raw_value = val.raw
                                 when Array
                                   raw_value.map { |item| python_str_for_template_value(item) }
                                 when String
                                   raw_value.split(',', remove_empty: false).map(&.strip)
                                 else
                                   [python_str_for_template_value(val)]
                                 end
          when "gather_timeout"
            timeout : Int64? = nil
            if raw_value = val.raw.as?(Int64)
              timeout = raw_value
            elsif raw_value = val.raw.as?(Float64)
              timeout = raw_value.to_i64
            elsif raw_value = val.raw.as?(String)
              timeout = raw_value.strip.to_i64?
            end
            play.gather_timeout = timeout
          end
        end
      end
      if raw = yaml["fact_path"]?.try(&.as_s?)
        if Krikri.templated_text?(raw)
          value, error = render_play_template_value(raw, template_vars)
          if !error && value && (text = value.as_s?)
            play.fact_path = text.strip unless text.strip.empty?
          end
        end
      end
      if node = undefined_node
        # Play.post_validate walks fattributes in declaration order; the
        # gather_facts/subset/timeout refusals precede validate_argspec, so
        # they reuse the play-start refusal slot already rendered by the CLI
        # (the field carries any pre-banner node, not only argspec ones).
        play.validate_argspec_failure = node
      end
    end

    private def self.play_keyword_bool_value(value : JSON::Any) : Bool?
      raw = value.raw
      if raw.is_a?(Bool)
        raw
      elsif raw.is_a?(Int64)
        raw == 1 ? true : (raw == 0 ? false : nil)
      elsif raw.is_a?(Float64)
        raw == 1.0 ? true : (raw == 0.0 ? false : nil)
      elsif raw.is_a?(String)
        normalized = raw.strip.downcase
        return true if BOOL_TRUE_STRINGS.includes?(normalized)
        return false if BOOL_FALSE_STRINGS.includes?(normalized)
        nil
      end
    end

    private def self.load_play_roles(play : Play, yaml : YAML::Any, index : Int32, playbook_dir : String, source_file : String?, source_map : YamlSourceMap?) : {Array(Task), Array(Task)}
      # Parse roles: - their tasks/handlers run BEFORE the play's own
      # tasks:/handlers:, after any pre_tasks: (matching Ansible).
      role_tasks = [] of Task
      role_handlers = [] of Task
      if roles_yaml = yaml["roles"]?.try(&.as_a?)
        begin
          role_tasks, role_handlers = RoleLoader.load_roles(roles_yaml, play, playbook_dir, source_map, "#{index}/roles")
        rescue ex : RoleNotFoundError
          # Ansible's Origin for this raise points at the offending roles:
          # ENTRY itself (live-verified vs 2.19.11: `- zzznope` reports
          # column 5, the value's own position). The loader raise has no
          # source context, so locate the first entry this play names
          # that really doesn't resolve and attach the block here;
          # without one, the message-only render is used.
          unless ex.render
            entry_index = roles_yaml.index do |entry|
              next false unless entry_name = entry.as_s? || entry.as_h?.try(&.["name"]?.try(&.as_s?))
              !RoleLoader.role_exists?(entry_name, playbook_dir, play.collections, play.default_collection)
            end
            if entry_index
              ex.render = origin_error_render(
                ex.message || "role not found", source_file, source_map, "#{index}/roles/#{entry_index}")
            end
          end
          raise ex
        end
      end
      {role_tasks, role_handlers}
    end

    private def self.apply_play_run_once_keyword(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?) : Nil
      # A play-level run_once: is a field attribute inherited by every task
      # that does not write its own, and ansible post-validates it with
      # boolean() when that task runs: an unconvertible value fails the
      # first task that is not skipped, with the chain's lower links
      # Origin'd at the play's value token (live-verified vs 2.21.6, issue
      # #1444: `run_once: kpg-maybe` at play level fails the play's first
      # task, but a `when: false` first task is skipped and the next one
      # fails instead). A templated value is resolved by real per task;
      # until krikri does the same it keeps the pre-existing lenient parse.
      if run_once_yaml = yaml["run_once"]?
        if expr = template_expression(run_once_yaml)
          play.run_once_expr = expr
          apply_play_strategy_expr(play.tasks, "run_once", expr, play_keyword_origin(source_file, source_map, index, "run_once"))
        else
          apply_play_run_once(play.tasks,
            run_once_boolean_value(run_once_yaml),
            invalid_bool_keyword_text(run_once_yaml),
            play_keyword_origin(source_file, source_map, index, "run_once"))
        end
      end
    end

    private def self.apply_play_task_inheritance(play : Play, yaml : YAML::Any, index : Int32, source_file : String?, source_map : YamlSourceMap?) : Nil
      # A play-level any_errors_fatal: is inherited by every task AND
      # handler that does not write its own, and ansible post-validates it
      # with boolean() when each one runs: an unconvertible value fails
      # each task as it runs (a skipped task still skips first), with the
      # chain's lower links Origin'd at the play's value token
      # (live-verified vs 2.21.6, issue #1465). A templated value is
      # resolved by real per task; until krikri does the same it keeps the
      # pre-existing lenient parse.
      if any_errors_fatal_yaml = yaml["any_errors_fatal"]?
        if expr = template_expression(any_errors_fatal_yaml)
          play.any_errors_fatal_expr = expr
          origin = play_keyword_origin(source_file, source_map, index, "any_errors_fatal")
          apply_play_strategy_expr(play.tasks, "any_errors_fatal", expr, origin)
          apply_play_strategy_expr(play.handlers, "any_errors_fatal", expr, origin)
        else
          invalid = invalid_bool_keyword_text(any_errors_fatal_yaml)
          origin = play_keyword_origin(source_file, source_map, index, "any_errors_fatal")
          apply_play_any_errors_fatal(play.tasks, invalid, origin)
          apply_play_any_errors_fatal(play.handlers, invalid, origin)
        end
      end

      # Play-level ignore_errors: reaches every task and handler (ansible
      # prints `...ignoring` and carries on); a task's or block's own
      # ignore_errors: still wins.
      if play_ignore = yaml["ignore_errors"]?
        apply_play_ignore_errors(play.tasks, parse_ignore_errors(play_ignore), template_expression(play_ignore))
        apply_play_ignore_errors(play.handlers, parse_ignore_errors(play_ignore), template_expression(play_ignore))
      end
    end

    # Builds the ParseContext for one of a play's task sections (issue #3282).
    private def self.play_tasks_context(play : Play, playbook_dir : String, known_vars : Hash(String, JSON::Any)?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, handler : Bool = false) : ParseContext
      ParseContext.new(play: play, file_dir: playbook_dir, known_vars: known_vars, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: source_prefix, handler: handler)
    end

    # The block/rescue/always child lists every play-level apply walker
    # recurses through (issue #3285: four near-identical walkers).
    private def self.each_task_child_list(task : Task, &)
      [task.block_tasks, task.rescue_tasks, task.always_tasks].each do |children|
        children.try { |list| yield list }
      end
    end

    # Proc-typed (not yield) so the recursion is an ordinary call -
    # a yielding block would inline-expand forever.
    private def self.each_task_descendant_list(tasks : Array(Task), &visit : Proc(Task, Nil))
      tasks.each do |task|
        visit.call(task)
        each_task_child_list(task) { |list| each_task_descendant_list(list, &visit) }
      end
    end

    # Records *origin* under *keyword* in task.inherited_keyword_origins
    # (issue #3283: this map is the generic keyword-origin map, not
    # become's alone; in-place, no per-call dup - see
    # Task#record_keyword_origin).
    private def self.inherit_keyword_origin(task : Task, keyword : String, origin : {String, Int32, Int32}?) : Nil
      return unless origin
      task.record_keyword_origin(keyword, origin)
    end

    private def self.apply_play_ignore_errors(tasks : Array(Task), value : Bool, expr : String?) : Nil
      each_task_descendant_list(tasks) do |task|
        if task.ignore_errors_kw.explicit?
          unless task.ignore_errors_kw.inherited_set?
            task.ignore_errors_kw.inherited_value = value
            task.ignore_errors_kw.inherited_expr = expr
            task.ignore_errors_kw.inherited_set = true
          end
          next
        end
        task.ignore_errors_kw.value = value
        task.ignore_errors_kw.expr = expr
      end
    end

    # Hands a play-level run_once: to every task that did not write its
    # own, blocks' children included (the keyword rides the field-attribute
    # chain block -> task). The play's value ORIGIN follows it along so the
    # keyword failure chain's lower links point at the play's value token
    # instead of the task: `keyword_value_origin` reads that map before
    # scanning the task's own file, and a role task's own file holds no
    # such line to find.
    private def self.apply_play_run_once(tasks : Array(Task), value : Bool, invalid : String?, origin : {String, Int32, Int32}?) : Nil
      each_task_descendant_list(tasks) do |task|
        next if task.run_once_explicit?
        task.run_once = value
        task.run_once_invalid = invalid
        inherit_keyword_origin(task, "run_once", origin)
      end
    end

    # Hands a play-level any_errors_fatal: to every task and handler that
    # did not write its own, blocks' children included. The play's value
    # ORIGIN follows it along for the same reason as apply_play_run_once:
    # the keyword failure chain's lower links belong at the play's value
    # token, and a role task's own file holds no such line to find.
    private def self.apply_play_any_errors_fatal(tasks : Array(Task), invalid : String?, origin : {String, Int32, Int32}?) : Nil
      return unless invalid
      each_task_descendant_list(tasks) do |task|
        next if task.any_errors_fatal_explicit?
        task.any_errors_fatal_invalid = invalid
        inherit_keyword_origin(task, "any_errors_fatal", origin)
      end
    end

    private def self.apply_play_strategy_expr(tasks : Array(Task), keyword : String, expr : String, origin : {String, Int32, Int32}?) : Nil
      each_task_descendant_list(tasks) do |task|
        if keyword == "run_once"
          next if task.run_once_explicit?
          task.run_once_expr = expr
        else
          next if task.any_errors_fatal_explicit?
          task.any_errors_fatal_expr = expr
        end
        inherit_keyword_origin(task, keyword, origin)
      end
    end

    # The boolean ansible's boolean() reads an already validated literal
    # run_once: value as (its own TRUE set, so `run_once: on` and
    # `run_once: 1` both mean once).
    private def self.run_once_boolean_value(yaml : YAML::Any) : Bool
      ansible_bool_value(yaml) || false
    end

    # A play-level keyword's VALUE token in the playbook source, as an
    # Origin tuple - what ansible labels the middle/lower links of a
    # keyword failure with when the value came from the play rather than
    # the failing task (see apply_play_run_once).
    private def self.play_keyword_origin(source_file : String?, source_map : YamlSourceMap?, index : Int32, keyword : String) : {String, Int32, Int32}?
      return nil unless source_file && source_map
      return nil unless pos = source_map.at?("#{index}/#{keyword}")
      {File.expand_path(source_file), pos[0], pos[1]}
    end

    # Real's Play.FieldAttributes (ansible-core 2.21.6). Base._validate_attributes
    # walks the play's keys in source order and refuses the first one that
    # is not here with "'<key>' is not a valid attribute for a Play", rc=4
    # (live-verified vs 2.21.6, issues #2694 and #2695). Keys real accepts
    # but this engine does not separately consume (become_exe) stay listed
    # as silent no-ops; diff, no_log and validate_argspec are consumed below
    # - only a key real itself refuses is rejected.
    PLAY_ATTRIBUTES = Set{
      "any_errors_fatal", "become", "become_exe", "become_flags",
      "become_method", "become_user", "check_mode", "collections",
      "connection", "debugger", "diff", "environment", "fact_path",
      "force_handlers", "gather_facts", "gather_subset", "gather_timeout",
      "handlers", "hosts", "ignore_errors", "ignore_unreachable",
      "max_fail_percentage", "module_defaults", "name", "no_log", "order",
      "port", "post_tasks", "pre_tasks", "remote_user", "roles", "run_once",
      "serial", "strategy", "tags", "tasks", "throttle", "timeout",
      "validate_argspec", "vars", "vars_files", "vars_prompt",
    }

    private def self.validate_play_attributes(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : Nil
      hash = yaml.as_h? || return
      hash.each_key do |key|
        key_str = key.to_s
        next if PLAY_ATTRIBUTES.includes?(key_str)
        render = nil
        if source_map && (pos = source_map.at?("#{task_source_prefix("", index)}/#{key_str}"))
          pos = key_origin_pos(source_file, pos, key_str)
          render = origin_error_render_at(
            "'#{key_str}' is not a valid attribute for a Play",
            source_file, source_map, pos)
        end
        raise InvalidPlayAttributeError.new("'#{key_str}' is not a valid attribute for a Play", render)
      end
    end

    # Base.validate's load-time string-type check (called from
    # Play.load_data before any post-validation) refuses a list/dict
    # validate_argspec: with the field's isa type name, before the play
    # ever reaches run time (live-verified vs 2.21.6).
    private def self.validate_play_validate_argspec_type(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : Nil
      value = yaml["validate_argspec"]? || return
      return unless value.raw.is_a?(Array(YAML::Any)) || value.raw.is_a?(Hash(YAML::Any, YAML::Any))
      class_name = datatag_type_name(value.raw)
      message = "The field 'validate_argspec' is supposed to be a string type, however the incoming data structure is a <class '#{class_name}'>"
      render = origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{index}/validate_argspec")))
      raise InvalidPlayAttributeError.new(message, render)
    end

    # Play._post_validate_validate_argspec's work, done at parse time and
    # deferred to the play loop like the other Play.post_validate failures:
    # resolve the boolean/string keyword to an argument-spec name, require
    # a playbook meta file beside the playbook (Play.<playbook>.meta.yml/
    # .yaml/.json/.meta), load the named spec's options, and synthesize
    # the "Validating arguments against arg spec <name>" task PlayIterator
    # prepends to the setup block.
    private def self.build_play_validate_argspec_task(play : Play, value_yaml : YAML::Any?, explicit_name : String?, source_file : String?, source_map : YamlSourceMap?, index : Int32, playbook_dir : String) : Task?
      return nil unless value_yaml
      raw = value_yaml.raw
      return nil if raw.nil?

      argspec_name : String? = nil
      case raw
      when String
        text = raw
        if text.includes?("{{") || text.includes?("{%")
          vars = parse_time_vars(play, playbook_dir)
          text = VarSubstitutor.new(vars: vars).substitute(text)
        end
        return nil if text.empty?
        argspec_name = text
      when Bool
        return nil unless raw
        argspec_name = play.name if explicit_name && !explicit_name.empty?
      else
        type_name = include_arg_type_name(value_yaml)
        set_validate_argspec_failure(play,
          "validate_argspec must be a boolean or string, not <class '#{type_name}'>",
          value_yaml, source_file, source_map, index)
        return nil
      end

      source_path = source_file
      return nil unless source_path
      candidates = play_meta_candidate_paths(source_path)
      metadata_path = candidates.find { |candidate| File.file?(candidate) }
      argspec_err = argspec_name ? "" : "A play name is required when validate_argspec is True. Alternatively, set validate_argspec to the name of an argument spec."
      metadata_err = metadata_path ? "" : "A playbook meta file is required. Considered:\n  - " + candidates.join("\n  - ")
      unless argspec_err.empty? && metadata_err.empty?
        message = "#{argspec_err}#{argspec_err.empty? ? "" : " "}#{metadata_err}"
        set_validate_argspec_failure(play, message, value_yaml, source_file, source_map, index)
        return nil
      end

      meta_path = metadata_path
      return nil unless meta_path
      spec_name = argspec_name
      return nil unless spec_name
      meta_yaml, meta_source_map = read_play_meta_yaml(meta_path)
      options_yaml = nil.as(YAML::Any?)
      metadata_context = play_meta_context(meta_path, meta_source_map, nil)
      if meta_map = meta_yaml.as_h?
        if specs = meta_map["argument_specs"]?
          metadata_context = play_meta_context(meta_path, meta_source_map, "argument_specs")
          if specs_h = specs.as_h?
            if spec = specs_h[spec_name]?
              if spec_h = spec.as_h?
                metadata_context = play_meta_context(meta_path, meta_source_map, "argument_specs/#{spec_name}")
                options_yaml = spec_h["options"]?
              end
            end
          end
        end
      end

      options_hash = options_yaml.try(&.as_h?)
      unless options_hash
        message = "No argument spec named '#{spec_name}' in #{meta_path}. Minimally expected:\nargument_specs:\n  #{spec_name}:\n    options: {}\n"
        set_validate_argspec_failure(play, message, value_yaml, source_file, source_map, index, metadata_context)
        return nil
      end

      options = Hash(String, JSON::Any).new
      options_hash.each { |key, value| options[key.to_s] = Vault.yaml_value_to_json(value) }
      context = {
        "type"               => JSON::Any.new("play"),
        "name"               => JSON::Any.new(spec_name),
        "argument_spec_name" => JSON::Any.new(spec_name),
        "path"               => JSON::Any.new(meta_path),
      } of String => JSON::Any

      task = Task.new("Validating arguments against arg spec #{spec_name}", Task::VALIDATE_ARGUMENT_SPEC_MODULE)
      task.has_explicit_name = true
      task.validate_argument_spec_kw.c_auto_name = true
      task.validate_argument_spec_kw.c_options = options
      task.validate_argument_spec_kw.c_context = context
      task.validate_argument_spec_kw.c_spec_file = meta_path
      task.validate_argument_spec_kw.c_play = true
      # PlayIterator gives the implicit task `always` only when the play
      # itself carries no tags; otherwise its own tags are empty and the
      # play's tags extend onto it (Taggable's extend=True).
      task.tags = play.tags.empty? ? [Tag.new("always")] : [] of Tag
      task
    end

    private def self.play_meta_candidate_paths(source_file : String) : Array(String)
      path = File.expand_path(source_file)
      has_yaml_ext = path.ends_with?(".yml") || path.ends_with?(".yaml") || path.ends_with?(".json")
      base = if has_yaml_ext && (dot = path.rindex('.'))
               path[0...dot]
             else
               path
             end
      [".yml", ".yaml", ".json", ""].map { |ext| "#{base}.meta#{ext}" }
    end

    private def self.read_play_meta_yaml(path : String) : {YAML::Any, YamlSourceMap}
      text = begin
        Vault.maybe_decrypt(File.read(path))
      rescue Vault::NoSecretsError
        raise VaultFileError.new(path, "Attempting to decrypt but no vault secrets found.")
      rescue Vault::Error
        raise VaultFileError.new(path, "Decryption failed (no vault secrets were found that could decrypt).")
      end
      UnsafeValues.mark_yaml_text(text, path)
      begin
        {Krikri::YamlUserData.parse(text), YamlSourceMap.scan(text)}
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, text, ex)
      end
    end

    private def self.play_meta_context(meta_path : String, source_map : YamlSourceMap, key : String?) : String
      pos = key.try { |name| source_map.at?(name) }
      pos ||= source_map.nodes_under("argument_specs").first?.try(&.[1])
      if pos
        ErrorBlock.origin_context(File.expand_path(meta_path), pos[0], pos[1])
      else
        ErrorBlock.origin_context(File.expand_path(meta_path), 1, 1)
      end
    end

    private def self.set_validate_argspec_failure(play : Play, message : String, value_yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32, inner_context : String? = nil) : Nil
      raw = value_yaml.raw
      outer_context = if raw.is_a?(Bool)
                        unknown_bool_origin(raw)
                      elsif source_file && (pos = source_map.try(&.at?("#{index}/validate_argspec")))
                        ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
                      else
                        unknown_origin_excerpt(RoleBoolKeywords.python_repr(value_yaml))
                      end
      inner_context ||= begin
        if source_file && (pos = source_map.try(&.at?(index.to_s)))
          ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
        else
          "Origin: <unknown>"
        end
      end
      outer = ErrorBlock::Node.new(KeywordMessage.middle("validate_argspec"), outer_context)
      inner = ErrorBlock::Node.new(message.strip, inner_context)
      play.validate_argspec_failure = outer.with_chain(ErrorBlock::DIRECT_CAUSE, true, inner)
    end
  end
end
