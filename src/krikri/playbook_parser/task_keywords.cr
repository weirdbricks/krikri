require "../playbook_parser"

module Krikri
  class PlaybookParser
    private def self.apply_task_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play, handler : Bool, is_local_action : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, index)
      # Task's own check_mode: wins; unset falls back to the ambient
      # play/block scope (play.check_mode is temporarily the enclosing
      # block's value while its children parse - see parse_block_task).
      # Ansible's own precedence is task > block > play, and
      # `check_mode:` is a legal keyword at ALL three levels - it was
      # only ever read at task level here, so a play- or block-level
      # `check_mode: true` (simulate) let command/shell/raw/script tasks
      # execute for real where Ansible only simulated, and a play-
      # or block-level `check_mode: false` (force real execution) was
      # skipped under --check where Ansible really ran them
      # (live-verified against ansible-core 2.19.11).
      if (own_check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)).nil? &&
         (own_check_mode_expr = template_expression(task_hash["check_mode"]?)).nil?
        task.check_mode_kw.value = play.check_mode?
        task.check_mode_kw.expr = play.check_mode_expr
      else
        task.check_mode_kw.inherited_value = play.check_mode?
        task.check_mode_kw.inherited_expr = play.check_mode_expr
        task.check_mode_kw.value = own_check_mode
        task.check_mode_kw.expr = own_check_mode_expr
      end
      if (own_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)).nil? &&
         (own_diff_mode_expr = template_expression(task_hash["diff"]?)).nil?
        task.diff_mode_kw.value = play.diff_mode?
        task.diff_mode_kw.expr = play.diff_mode_expr
      else
        task.diff_mode_kw.inherited_value = play.diff_mode?
        task.diff_mode_kw.inherited_expr = play.diff_mode_expr
        task.diff_mode_kw.value = own_diff_mode
        task.diff_mode_kw.expr = own_diff_mode_expr
      end
      task.check_mode_kw.invalid = invalid_bool_keyword_text(task_hash["check_mode"]?)
      task.diff_mode_kw.invalid = invalid_bool_keyword_text(task_hash["diff"]?)
      apply_become_keywords(task, task_hash, play)

      # Parse environment: - Ansible's per-task env-var-setting
      # keyword, used throughout konstruktoid-hardening (PATH overrides
      # around several `command:`/`shell:` tasks, `DEBIAN_FRONTEND:
      # noninteractive` around package installs). Previously not in
      # SPECIAL_KEYS at all, so the parser misread "environment" itself
      # as the *module name* to dispatch on - failing plugin resolution
      # ("Plugin not available: environment") and silently skipping the
      # entire task, not just the env-var setting. Values are kept as
      # raw (unsubstituted) strings here, same as task.params - real
      # {{ }} substitution happens at execution time once the vars
      # context exists.
      own_environment = task_hash["environment"]?
      list_environment = !!own_environment.try(&.as_a?)
      case parsed_env = list_environment ? nil : parse_environment_value(own_environment)
      when Hash(String, String)
        task.environment = parsed_env
      when String
        # String form - a single template that must evaluate to the
        # env-var dict at run time (see Task#environment_raw); a literal
        # non-hash falls through instead of being silently dropped.
        task.environment_raw = parsed_env
      end
      # Whatever the play and any enclosing block set as their own
      # environment: (the ambient layer list) applies to this task too;
      # the executor overlays the task's own env on top of it.
      task.inherited_environment = play.environment_layers
      task.inherited_environment_origins = play.environment_layer_origins
      if list_environment
        task.inherited_environment = play.environment_layers + parse_environment_layers(own_environment)
        task.inherited_environment_origins = play.environment_layer_origins +
                                             environment_layer_origins(own_environment, source_file, source_map, task_source_prefix(source_prefix, index))
      end

      # Parse loop / with_* (checked in this priority order; first match wins,
      # matching how Ansible only honors one loop source per task)
      #
      # Single-element-array template form first: `with_items: ["{{ list | ... }}"]`
      # (or loop:) is how roles write a one-item literal array holding a
      # template that expands to a list - Ansible flattens with_items one
      # level, so it becomes that list. Must be checked before the literal
      # array branch below, which would otherwise treat the array as one
      # literal item equal to the "{{ ... }}" string.
      if template_loop = find_loop_template(task_hash)
        task.loop_kw.template_kind = template_loop[0]
        task.loop_kw.template = template_loop[1]
        task.loop_kw.template_array_wrapped = template_loop[2]
      elsif loop_scalar = task_hash["loop"]?.try(&.as_s?)
        # A BARE (no {{ }}) scalar loop: source - real TEMPLATES it (a
        # bare word renders as itself) and then type-fails: "The `loop`
        # value must resolve to a 'list', not 'str'." (probed vs 2.19.11
        # 2026-10-10). Routing it through the runtime template resolver
        # gives exactly that shape (the resolver's non-list typing).
        task.loop_kw.template_kind = "loop"
        task.loop_kw.template = loop_scalar
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop_kw.items = loop_yaml.map { |item| JSON.parse(item.to_json) }
        # Literal lists need no templating, but ansible still pins an
        # undefined-item failure's Origin under the keyword that carried
        # the list (with_items: vs loop:) - issue #228.
        task.loop_kw.literal_kind = "loop"
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        task.loop_kw.items = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_kw.items_needs_flatten = true
        task.loop_kw.literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        # with_list: IS loop: under its legacy name - see parse_with_list_items.
        task.loop_kw.items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        # A BARE scalar with_items:/with_list: source (no {{ }}) is ONE
        # literal item - real wraps non-lists (`with_items: strongswan` ->
        # item=strongswan; probed vs 2.19.11, round 5410000).
        task.loop_kw.items = [with_items_scalar]
      elsif parse_native_loop_keywords(task, task_hash)
        # Every dedicated legacy lookup keyword (with_dict:, with_nested:,
        # with_together:, with_sequence:, with_indexed_items:,
        # with_first_found:, with_fileglob:, with_file:, with_flattened:,
        # with_subelements:, with_filetree:) - see that method for the
        # per-keyword parse rules.
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        # Any remaining `with_<lookup>:` keyword (with_url:, with_lines:,
        # with_env:, ...): Ansible converts it to
        # `loop: "{{ lookup('<plugin>', <terms>, wantlist=True) }}"` with
        # the terms templated first. Store the plugin name + raw terms for
        # the executor; without this the keyword fell through as an
        # unrecognized task key and the task ran once with the loop
        # variable unbound.
        task.loop_kw.lookup_plugin = generic_lookup[0]
        task.loop_kw.lookup_terms = generic_lookup[1]
        task.loop_kw.lookup_scalar = generic_lookup[2]
      end

      # loop_control.loop_var - exposes the loop item under a custom name
      # (Ansible default "item"). dev-sec os_hardening uses
      # `loop_control: { loop_var: mount }` so an include_tasks/loop drives
      # tasks that read `mount.path`, `mount.owner`, etc. The same helper
      # validates the mapping the way real ansible does at load time.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, index)

      # until: goes through condition_to_string, not safe_yaml_to_string:
      # Ansible accepts a LIST of until: clauses (ANDed together -
      # buluma.moodle's "Download moodle archive" uses exactly that), and
      # safe_yaml_to_string stringifies an Array as its literal Crystal
      # to_s ("[moodle_download is succeeded]"), which the ConditionalEvaluator
      # then parses as var name "[moodle_download]" - never resolvable, so
      # the until: retry loop never saw its exit condition, ran every
      # attempt, and the final (now-idempotent, changed: false) attempt's
      # result silently replaced attempt 1's real changed: true (round
      # 979035, buluma.moodle).
      task.until_condition = task_hash["until"]?.try { |v| optional_condition_to_string(v) }
      # retries:/delay: as Jinja templates (collivier.xtesting's
      # jenkins-wait wrapper does retries: "{{ ((jenkins_wait | int) / 5)
      # | int }}") are stored raw for the executor to render: turning the
      # string into a number here would silently collapse to the implicit
      # default. An int-valued string still parses here, same as a literal.
      retries_raw = task_hash["retries"]?.try { |v| safe_yaml_to_string(v) }
      task.retries = retries_raw.try(&.to_i?) || 3
      task.retries_template = retries_raw unless retries_raw.nil? || retries_raw.to_i?
      task.retries_explicit = !retries_raw.nil?
      delay_raw = task_hash["delay"]?.try { |v| safe_yaml_to_string(v) }
      # Ansible's delay field is a float (isa='float'), so a fractional
      # delay ("delay: 0.1" - the async_status poll idiom) really
      # sleeps that long; an int-only parse collapsed it to the
      # implicit 5s default via the template fallback, which burned
      # every retry in one tick (live-verified vs 2.21.6).
      task.delay = delay_raw.try(&.to_f?) || 5.0
      task.delay_template = delay_raw unless delay_raw.nil? || delay_raw.to_f?

      task.changed_when = task_hash["changed_when"]?.try { |v| optional_condition_to_string(v) }
      task.failed_when = task_hash["failed_when"]?.try { |v| optional_condition_to_string(v) }

      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      task.connection = task_hash["connection"]?.try { |v| safe_yaml_to_string(v) }
      # local_action: forces the task onto the controller (Ansible
      # sets delegate_to: localhost for it), overriding any explicit
      # delegate_to: - running elsewhere defeats the directive's whole
      # point. Rides the existing delegate machinery: resolve_delegate_
      # host maps localhost to a local-connection host, and batching
      # already excludes delegate_to: tasks.
      task.delegate_to = "localhost" if is_local_action
      task.delegate_facts = parse_become_value(task_hash["delegate_facts"]?) || false
      task.run_once = parse_become_value(task_hash["run_once"]?) || false
      task.run_once_explicit = !task_hash["run_once"]?.nil?
      task.run_once_invalid = invalid_bool_keyword_text(task_hash["run_once"]?)
      task.run_once_expr = template_expression(task_hash["run_once"]?) ||
                           (task_hash["run_once"]?.nil? ? play.run_once_expr : nil)
      # any_errors_fatal: is a per-task keyword too (block/task scope
      # overrides the play's inherited value), post-validated the same way.
      task.any_errors_fatal = parse_become_value(task_hash["any_errors_fatal"]?) || false
      task.any_errors_fatal_explicit = !task_hash["any_errors_fatal"]?.nil?
      task.any_errors_fatal_invalid = invalid_bool_keyword_text(task_hash["any_errors_fatal"]?)
      task.any_errors_fatal_expr = template_expression(task_hash["any_errors_fatal"]?) ||
                                   (task_hash["any_errors_fatal"]?.nil? ? play.any_errors_fatal_expr : nil)

      # A literal parses to seconds right away; a template only becomes a
      # number after per-host variable resolution, which the parser can't
      # do - the raw text is kept for the executor to resolve.
      task.async_raw = task_hash["async"]?.try { |v| safe_yaml_to_string(v) }
      task.poll_raw = task_hash["poll"]?.try { |v| safe_yaml_to_string(v) }
      task.async_seconds = task.async_raw.try(&.to_i?)
      task.poll_seconds = task.poll_raw.try(&.to_i?)
    end

    # Propagates a block's ignore_errors: through block:/rescue:/always:
    # children recursively; a child's own explicit ignore_errors: wins.
    private def self.inherit_ignore_errors(block : Task) : Nil
      [block.block_tasks, block.rescue_tasks, block.always_tasks].each do |children|
        children.try &.each do |child|
          # Inherit the block's ACTUAL value and expression (not a
          # hardcoded true) so `ignore_errors: "{{ var|default(False) }}"`
          # and `ignore_errors: false` honor member failures (exphost.
          # create_user, round 5250000). A child's own ignore_errors: wins,
          # so children that wrote one are left alone.
          if child.ignore_errors_kw.explicit?
            if block.ignore_errors_kw.explicit? && !child.ignore_errors_kw.inherited_set?
              child.ignore_errors_kw.inherited_value = block.ignore_errors_kw.value?
              child.ignore_errors_kw.inherited_expr = block.ignore_errors_kw.expr
              child.ignore_errors_kw.inherited_invalid = block.ignore_errors_kw.invalid
              child.ignore_errors_kw.inherited_set = true
            end
          else
            child.ignore_errors_kw.value = block.ignore_errors_kw.value?
            child.ignore_errors_kw.expr = block.ignore_errors_kw.expr
            child.ignore_errors_kw.invalid = block.ignore_errors_kw.invalid
          end
          inherit_ignore_errors(child)
        end
      end
    end

    ROLE_INCLUDE_ACTIONS = {
      "include_role", "ansible.builtin.include_role", "ansible.legacy.include_role",
      "import_role", "ansible.builtin.import_role", "ansible.legacy.import_role",
    }

    # load_list_of_tasks refuses a role include in any handler list before
    # IncludeRole.load validates a single keyword, naming the action as
    # written (also through action:/local_action:). include_tasks: stays
    # legal there, so it is not part of the set.
    private def self.raise_role_include_handler(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      written = ROLE_INCLUDE_ACTIONS.find { |name| task_hash.has_key?(name) }
      written ||= {"action", "local_action"}.compact_map do |key|
        value = task_hash[key]?
        module_name = value.try(&.as_s?).try(&.split.first?) || value.try(&.as_h?).try(&.["module"]?).try(&.as_s?)
        module_name if module_name && ROLE_INCLUDE_ACTIONS.includes?(module_name)
      end.first?
      return unless written

      message = "Using '#{written}' as a handler is not supported."
      raise InvalidTaskAttributeError.new(message, origin_error_render(message, source_file, source_map, prefix))
    end

    # Base._validate_attributes' refusal for a `with_<name>:` key naming no
    # lookup real's loader can resolve: Task.preprocess_data leaves the key
    # in the task data, so the playbook dies at LOAD time (rc=4, Origin at
    # the key, plus the invalid_task_attribute_failed hint) instead of the
    # key reaching the executor as a lookup loop (issue #2800: with_groups:
    # and with_hostvars: are variables, never plugins, and real fails them
    # here before any play banner).
    private def self.validate_loop_keywords(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      task_hash.each_key do |key|
        name = key.as_s?
        next unless name && name.starts_with?("with_")
        raise_loop_lookup_tombstone(name)
        next if registered_loop_lookup?(name)
        message = invalid_attribute_message(name, kind)
        render = include_attribute_render(name, kind, source_file, source_map, task_source_prefix(source_prefix, source_index)) ||
                 origin_error_render_at(message, nil, nil, nil)
        raise InvalidTaskAttributeError.new(message, render)
      end
    end

    # An empty listen: names no topic (real runs such a handler); any other
    # non-str shape was refused by validate_listen_attribute.
    private def self.apply_listen(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      return unless listen_yaml = task_hash["listen"]?
      return if listen_yaml.raw.nil?
      task.listen = listen_yaml.as_a?.try(&.map(&.as_s)) || [listen_yaml.as_s]
    end

    # `listen:` is a Handler-only FieldAttribute (Task.FieldAttributes has no
    # `listen`; Handler adds it), so Base._validate_attributes refuses it
    # on a plain task and on static import_tasks:/import_role: (TaskInclude
    # and IncludeRole carry no `listen` either) at load time with the
    # invalid_task_attribute_failed hint and the Origin at the key
    # (live-verified vs 2.21.6, issue #2924). Handler and HandlerTaskInclude
    # keep the key; Block and the dynamic include family have their own
    # class-named refusals.
    private def self.validate_listen_attribute(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      case kind
      when "Task", "TaskInclude", "IncludeRole"
      else
        validate_str_list_keyword("listen", task_hash, source_file, source_map, task_source_prefix(source_prefix, source_index))
        return
      end
      return unless task_hash.has_key?("listen")
      message = invalid_attribute_message("listen", kind)
      render = include_attribute_render("listen", kind, source_file, source_map, task_source_prefix(source_prefix, source_index)) ||
               origin_error_render_at(message, nil, nil, nil)
      raise InvalidTaskAttributeError.new(message, render)
    end

    private def self.parse_common_task_attributes(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play? = nil, vars_kind : String = "Task", source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0) : Nil
      keyword_prefix = task_source_prefix(source_prefix, source_index)
      validate_loop_keywords(task_hash, vars_kind, source_file, source_map, source_prefix, source_index)
      validate_listen_attribute(task_hash, vars_kind, source_file, source_map, source_prefix, source_index)
      task.when_condition = task_hash["when"]?.try { |v| optional_condition_to_string(v) }
      task.when_condition_list = task_hash["when"]?.try { |v| condition_to_list(v) }
      task.non_string_when_clauses = task_hash["when"]?.try { |v| non_string_condition_clauses(v) }
      task.non_string_when_clause_set = Set(String).new(task.non_string_when_clauses || [] of String)
      # A templated ignore_errors: keeps its parse-time guess in
      # task.ignore_errors (see parse_ignore_errors below) AND its raw
      # expression here, so the executor can re-resolve it at runtime -
      # the guess's default-true-for-templates heuristic is exactly
      # backwards for the idiom's dominant real-world form
      # (`ignore_errors: "{{ ansible_check_mode }}"` = ignore only in
      # check mode): on a normal run it made every failure on such a
      # task silently ignored, the host never halted, and the play
      # kept running on a host Ansible had already stopped
      # (dj-wasabi.telegraf round 76017: the telegraf=1.18.2-1 install
      # correctly FAILED on both engines, krikri just ignored it and
      # only died two tasks later on the missing /etc/telegraf).
      task.ignore_errors_kw.value = parse_ignore_errors(task_hash["ignore_errors"]?)
      task.ignore_errors_kw.explicit = !task_hash["ignore_errors"]?.nil?
      task.ignore_errors_kw.expr = template_expression(task_hash["ignore_errors"]?)
      task.ignore_errors_kw.invalid = invalid_bool_keyword_repr(task_hash["ignore_errors"]?)
      task.no_log = parse_become_value(task_hash["no_log"]?) || false
      task.no_log_expr = template_expression(task_hash["no_log"]?)
      task.no_log_raw_truthy = raw_python_truthy?(task_hash["no_log"]?)
      task.no_log_explicit = !task_hash["no_log"]?.nil?
      # An unconvertible no_log: still masks: real's update_result_no_log
      # falls back to True with its "Invalid no_log value for task, output
      # will be masked" warning while the result is recorded (issue #2922).
      if (no_log_invalid = invalid_bool_keyword_repr(task_hash["no_log"]?))
        task.no_log_invalid = no_log_invalid
        task.no_log = true
      end
      task.no_log_own_scope = written_no_log_scope(task_hash, source_file, source_map, source_prefix, source_index)
      if play
        task.no_log_parent_scope = play.no_log_scope
        task.block_connection = play.block_connection
        if !task.no_log_explicit? && (scope = play.no_log_scope)
          scope.apply(task)
        end
      end
      # `ignore_unreachable:` - the task's OWN keyword first, else the
      # ambient play/block scope (Ansible's precedence is task > block >
      # play; play.ignore_unreachable is temporarily the enclosing
      # block's value while its children parse). Reading only the task's
      # own key made a play-level `ignore_unreachable: true` a no-op:
      # the host still halted the run as unreachable (issue #1480).
      if own_ignore_unreachable = task_hash["ignore_unreachable"]?
        task.ignore_unreachable = parse_become_value(own_ignore_unreachable) || false
      elsif play
        task.ignore_unreachable = play.ignore_unreachable?
      end
      # `throttle:` - the task's OWN keyword first, else the ambient
      # play/block scope, exactly like `timeout:` below (Ansible's
      # precedence is task > block > play; play.throttle_value is
      # temporarily the enclosing block's value while its children parse).
      own_throttle = sourced_throttle_value(task_hash["throttle"]?, source_file, source_map, source_prefix, source_index)
      task.throttle_value =
        if own_throttle.written? || play.nil?
          own_throttle
        else
          play.throttle_value
        end
      # Ansible's precedence is task > block > play; play.remote_user is
      # temporarily the enclosing block's value while its children parse
      # (see parse_block_task).
      task.remote_user = task_hash["remote_user"]?.try { |entry| safe_yaml_to_string(entry).strip } ||
                         play.try(&.remote_user)
      # `port:` - the task's OWN keyword first, else the ambient play/block
      # value parse_block_task left on Play (nearest wins). A Block's own
      # wrapper task is skipped: its children inherit through that ambient
      # value, so the wrapper must not freeze a copy.
      unless vars_kind == "Block"
        own_port = PortKeyword.parse(task_hash["port"]?)
        if own_port.written?
          if play
            task.port_kw.inherited_value = play.port
            task.port_kw.inherited_expr = play.port_expr
            task.port_kw.inherited_invalid = play.port_invalid
          end
          task.port_kw.value = own_port.number
          task.port_kw.expr = own_port.expr
          task.port_kw.invalid = own_port.invalid
          task.port_kw.origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "port")
        elsif play
          task.port_kw.value = play.port
          task.port_kw.expr = play.port_expr
          task.port_kw.invalid = play.port_invalid
          task.port_kw.origin = play.port_origin
        end
      end
      task.debugger = task_hash["debugger"]?.try { |entry| safe_yaml_to_string(entry).strip }
      task.debugger_invalid = invalid_debugger_value(task_hash["debugger"]?)
      task.parent_templated_keywords = play ? play.templated_keywords : task.templated_keywords
      task.templated_keywords = layer_templated_keywords(task.parent_templated_keywords, task_hash)
      if play
        task.inherited_invalid = layer_invalid_keywords(play.invalid_keywords, task_hash) { nil }
        task.no_log = true if task.inherited_invalid["no_log"]?.try(&.value)
      else
        task.inherited_invalid = layer_invalid_keywords(task.inherited_invalid, task_hash) { nil }
      end
      # `timeout:` - the task's OWN keyword first; unset falls back to the
      # ambient play/block scope (play.task_timeout is temporarily the
      # enclosing block's value while its children parse - see
      # parse_block_task). Ansible's own precedence is task > block >
      # play; live-verified vs 2.19.11 at all three levels plus a
      # roles: entry.
      own_timeout, own_timeout_expr = parse_timeout_value(task_hash["timeout"]?)
      own_timeout_invalid = invalid_int_keyword_repr(task_hash["timeout"]?)
      own_timeout_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "timeout")
      if own_timeout.nil? && own_timeout_expr.nil? && own_timeout_invalid.nil? && play
        task.timeout_kw.value = play.task_timeout
        task.timeout_kw.expr = play.task_timeout_expr
        task.timeout_kw.invalid = play.task_timeout_invalid
        task.timeout_kw.origin = play.task_timeout_origin
      else
        if play && (own_timeout_expr || own_timeout_invalid)
          task.timeout_kw.inherited_value = play.task_timeout
          task.timeout_kw.inherited_expr = play.task_timeout_expr
          task.timeout_kw.inherited_invalid = play.task_timeout_invalid
        end
        task.timeout_kw.value = own_timeout
        task.timeout_kw.expr = own_timeout_expr
        task.timeout_kw.invalid = own_timeout_invalid
        task.timeout_kw.origin = own_timeout_origin
      end
      task.module_defaults = parse_module_defaults(task_hash["module_defaults"]?)

      if tags_yaml = task_hash["tags"]?
        task.tags = render_play_tag_list(tags_yaml, play, nil, source_file, source_map, "#{keyword_prefix}/tags")
        # Real warns for a Block's tags BEFORE its children load, so
        # parse_block_task emits that one itself (see there).
        unless vars_kind == "Block"
          warn_reserved_tagnames(tags_yaml, source_file, source_map, "#{keyword_prefix}/tags")
        end
      end

      # A non-mapping `vars:` (a sequence of single-key mappings is the
      # shape real roles ship) is ansible-core's own playbook-load refusal
      # - Base._load_vars, rc=4, before any play banner - never a silently
      # dropped keyword (issue #815, lullis.certbot_nginx's "install
      # vhosts" task). An explicit null `vars:` stays legal.
      if (vars_raw = task_hash["vars"]?) && !vars_raw.raw.nil? && vars_raw.as_h?.nil?
        raise_non_dict_vars(vars_kind, source_file, source_map, keyword_prefix)
      end
      if vars_yaml = task_hash["vars"]?.try(&.as_h?)
        validate_variable_mapping_names(vars_yaml, source_file, source_map, "#{keyword_prefix}/vars")
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
        task.vars = vars
      end

      if notify_yaml = task_hash["notify"]?
        if notify_yaml.as_s?
          task.notify = [notify_yaml.as_s]
        elsif notify_yaml.as_a?
          task.notify = notify_yaml.as_a.map(&.as_s)
        end
      end

      # Parse listen (string or array of topics) - same shape rule as
      # notify: directly above. Lives here rather than in #parse_task's tail
      # because the include family parsers all funnel through this method
      # AFTER their own early-return dispatch (live-verified vs 2.19.11:
      # an UNNAMED include_tasks: handler reached via its listen: topic runs).
      apply_listen(task, task_hash)

      # The include family's parsers (include_tasks:/include_role:/
      # include_vars:/validate_argument_spec:) return before #parse_task's
      # own task-keyword tail, so these parse here (live-verified vs 2.21.6,
      # issue #1467). A Block keeps its own ambient-scope handling in
      # #parse_block_task - its children take the play/block value from
      # there, so the block Task itself must not shadow it.
      unless vars_kind == "Block"
        if (own_check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)).nil? &&
           (own_check_mode_expr = template_expression(task_hash["check_mode"]?)).nil?
          task.check_mode_kw.value = play.try(&.check_mode?)
          task.check_mode_kw.expr = play.try(&.check_mode_expr)
        else
          task.check_mode_kw.inherited_value = play.try(&.check_mode?)
          task.check_mode_kw.inherited_expr = play.try(&.check_mode_expr)
          task.check_mode_kw.value = own_check_mode
          task.check_mode_kw.expr = own_check_mode_expr
        end
        if (own_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)).nil? &&
           (own_diff_mode_expr = template_expression(task_hash["diff"]?)).nil?
          task.diff_mode_kw.value = play.try(&.diff_mode?)
          task.diff_mode_kw.expr = play.try(&.diff_mode_expr)
        else
          task.diff_mode_kw.inherited_value = play.try(&.diff_mode?)
          task.diff_mode_kw.inherited_expr = play.try(&.diff_mode_expr)
          task.diff_mode_kw.value = own_diff_mode
          task.diff_mode_kw.expr = own_diff_mode_expr
        end
        task.check_mode_kw.invalid = invalid_bool_keyword_text(task_hash["check_mode"]?)
        task.diff_mode_kw.invalid = invalid_bool_keyword_text(task_hash["diff"]?)
        task.run_once = parse_become_value(task_hash["run_once"]?) || false
        task.run_once_explicit = !task_hash["run_once"]?.nil?
        task.run_once_invalid = invalid_bool_keyword_text(task_hash["run_once"]?)
        task.run_once_expr = template_expression(task_hash["run_once"]?) ||
                             (task_hash["run_once"]?.nil? ? play.try(&.run_once_expr) : nil)
        task.any_errors_fatal = parse_become_value(task_hash["any_errors_fatal"]?) || false
        task.any_errors_fatal_explicit = !task_hash["any_errors_fatal"]?.nil?
        task.any_errors_fatal_invalid = invalid_bool_keyword_text(task_hash["any_errors_fatal"]?)
        task.any_errors_fatal_expr = template_expression(task_hash["any_errors_fatal"]?) ||
                                     (task_hash["any_errors_fatal"]?.nil? ? play.try(&.any_errors_fatal_expr) : nil)
      end
    end

    # CollectionSearch._load_collections (and Task.preprocess_data before it)
    # validates `collections:` with get_validated_value: a scalar is wrapped
    # in a one-item list and every item must be a str, else an
    # AnsibleParserError - "Keyword 'collections' items must be of type
    # 'str', not '<type>'." - refuses the whole run at rc=4. The Origin is
    # Origin.first_tagged_on(item, value, ds): the offending item when the
    # loader tagged it, the list itself for an untagged bool/None item, and
    # the owning mapping for an untagged scalar bool (live-verified vs
    # 2.21.6, issue #2922).
    private def self.validate_collections_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      validate_str_list_keyword("collections", hash, source_file, source_map, prefix)
    end

    # A handler's listen: is the same list-of-str FieldAttribute as
    # collections:, so real words and places its refusal identically.
    private def self.validate_str_list_keyword(key : String, hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless entry = hash[key]?
      value = entry.raw
      return if value.nil?
      list = value.is_a?(Array)
      items = list ? entry.as_a : [entry]
      items.each_with_index do |item, item_index|
        next if item.raw.is_a?(String)
        message = "Keyword '#{key}' items must be of type 'str', not '#{keyword_native_type_name(item)}'."
        pos = str_list_item_origin(key, source_map, prefix, item, list ? item_index : nil)
        raise KeywordValueTypeError.new(origin_error_render_at(message, source_file, source_map, pos))
      end
    end

    private def self.str_list_item_origin(key : String, source_map : YamlSourceMap?, prefix : String, item : YAML::Any, item_index : Int32?) : YamlSourceMap::Pos?
      return nil unless source_map
      raw = item.raw
      if raw.is_a?(Bool) || raw.nil?
        path = item_index.nil? ? prefix : "#{prefix}/#{key}"
        return source_map.at?(path)
      end
      if item_index
        source_map.at?("#{prefix}/#{key}/#{item_index}") || source_map.at?("#{prefix}/#{key}")
      else
        source_map.at?("#{prefix}/#{key}")
      end
    end

    private def self.keyword_native_type_name(item : YAML::Any) : String
      case item.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      when Hash    then "dict"
      when Time    then "date"
      else              "object"
      end
    end

    # ModuleArgsParser resolves the bare module/action key through the task's
    # collection list while the task loads (mod_args._get_action_context).
    # Its loader walks the candidates in list order and records any
    # invalid-reference ValueError into raw_error_list, then prints them all
    # as "Error loading plugin '<action>': <candidate> is not a valid
    # collection reference" warnings even when a later collection resolved
    # the action (live-verified vs 2.21.6, issue #2922). `ansible.legacy` is
    # appended to the scope when neither builtin nor legacy is present,
    # matching CollectionSearch._ensure_default_collection.
    COLLECTION_REF_PATTERN = /\A[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+){2,}\z/

    private def self.warn_invalid_collection_references(action : String, collections : Array(String)?, play : Play, role_path : String?, playbook_dir : String?) : Nil
      return unless collections
      return if action.empty? || action.includes?('.')
      effective = collections.dup
      unless effective.any? { |collection| builtin_or_legacy_collection?(collection) }
        effective << "ansible.legacy"
      end
      effective.each do |collection|
        candidate = "#{collection}.#{action}"
        unless candidate.matches?(COLLECTION_REF_PATTERN)
          ResultDisplay.emit_display_warning("Error loading plugin '#{action}': #{candidate} is not a valid collection reference")
          next
        end
        break if collection_answers_bare_action?(collection, action, play, role_path, playbook_dir)
      end
    end

    private def self.collection_answers_bare_action?(collection : String, action : String, play : Play, role_path : String?, playbook_dir : String?) : Bool
      qualified = "#{collection}.#{action}"
      return true if RuntimePluginRegistry.registered?(qualified) || AVAILABLE_PLUGINS.includes?(qualified)
      if collection == "ansible.builtin"
        return builtin_action_or_module?(action)
      end
      if collection == "ansible.legacy"
        return true if builtin_action_or_module?(action)
        return true if bare_name_with_library_source?(action, role_path, playbook_dir)
        return RuntimePluginRegistry.registered?(action)
      end
      root = play.collection_root_dir || playbook_dir
      collection_ships_module?(collection, action, root) ||
        collection_ships_plugin?(collection, action, root, "action")
    end

    private def self.builtin_action_or_module?(name : String) : Bool
      return true if CollectionIndex.builtin_module?(name) || CollectionIndex.builtin_action_plugin?(name)
      fqcn = "ansible.builtin.#{name}"
      AVAILABLE_PLUGINS.includes?(fqcn) || MODULE_ALIASES.has_key?(name) || MODULE_ALIASES.has_key?(fqcn)
    end

    # Base._load_tags accepts only a list or a single string (`tags: [1]`
    # and `tags: a` are both legal). An int, bool, mapping or explicit null
    # is a plain AnsibleError - "[ERROR]: tags must be specified as a list"
    # on stderr, rc=1 - raised while Base.load walks the attributes, i.e.
    # BEFORE Base.validate's own string check on name:, so an entry with
    # both bad values reports tags (live-verified vs 2.21.6, issue #2922).
    private def self.validate_tags_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless tags = hash["tags"]?
      case tags.raw
      when Array, String
        return
      end
      message = "tags must be specified as a list"
      render = case raw = tags.raw
               when Nil
                 # A None value carries no tag, and SourceContext.from_value
                 # returns None for None: real prints the [ERROR] line alone.
                 "[ERROR]: #{message}\n"
               when Bool
                 # The loader's bool singletons carry no Origin either, so
                 # real prints "Origin: <unknown>" plus the value's repr.
                 "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(message,
                   source_context: unknown_bool_origin(raw)))
               else
                 origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{prefix}/tags")))
               end
      raise KeywordValueTypeError.new(render, 1)
    end

    # Base.validate's only parse-time type check: an isa='string' attribute
    # holding a list or a mapping (a non-string scalar is stringified by
    # to_text, so `name: 1` is legal). name:'s refusal is the parser-error
    # rc=4 shape, its Origin at the value (live-verified vs 2.21.6,
    # issue #2922).
    private def self.validate_name_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless name = hash["name"]?
      return unless name.raw.is_a?(Array) || name.raw.is_a?(Hash)
      message = "The field 'name' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(name.raw)}'>"
      raise KeywordValueTypeError.new(
        origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{prefix}/name"))))
    end

    # LoopControlError's stderr block: the [ERROR] line plus an Origin at
    # `prefix` when the source map has one. Only non-null values reach
    # here - a null `loop_control:` prints the bare line (see
    # parse_loop_control).
    private def self.loop_control_error_render(message : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : String
      origin_error_render_at(message, source_file, source_map, source_map.try(&.at?(prefix)))
    end

    # The [ERROR] block for a key not on the include-family attribute
    # allowlist (TaskInclude/IncludeRole validation): the message, the
    # invalid_task_attribute_failed suppression line, and an Origin at
    # the offending KEY itself (live-verified vs 2.19.11:
    # ovirt.image-template's `static: no` beside an `import_tasks:` ->
    # Origin at the `static:` column, 173:11 - the source map records
    # the VALUE position, so walk back to the key on the same line, the
    # same walk-back parse_task's own static: handling does). Nil when
    # no source position is known - the exception then renders bare.
    private def self.include_attribute_render(key : String, kind : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : String?
      return nil unless source_map
      message = invalid_attribute_message(key, kind)
      pos = source_map.at?("#{prefix}/#{key}")
      return nil unless pos
      pos = key_origin_pos(source_file, pos, key)
      origin_error_render_at(message, source_file, source_map, pos)
    end

    # The Origin block a core deprecation prints (ansible-core 2.19.11's
    # _error_utils.SourceContext layout minus its [ERROR] line): the Origin
    # tag with the excerpt-and-caret block, or nil when there is no usable
    # source position (including JSON flow-style sources, which real gives
    # only the bare file-level Origin tag - no position, no excerpt).
    private def self.deprecation_origin_block(path : String?, source_map : YamlSourceMap?, pos : YamlSourceMap::Pos?) : String?
      return nil unless path && pos && File.file?(path)
      return "Origin: #{File.expand_path(path)}" if json_source_without_positions?(path)
      line, col = pos
      ErrorBlock.origin_context(File.expand_path(path), line, col)
    end

    private def self.origin_error_render(message : String, path : String?, source_map : YamlSourceMap?, prefix : String) : String
      origin_error_render_at(message, path, source_map, source_map.try(&.at?(prefix)))
    end

    # when:/changed_when:/failed_when: may be a *list* (AND-ed by Ansible).
    # Each element is parenthesized before joining so compound elements bind
    # tightly. Public: RoleLoader needs it for roles: entry when:.
    def self.condition_to_string(yaml : YAML::Any) : String
      if list = yaml.as_a?
        clauses = list.map { |item| safe_yaml_to_string(item).strip }.reject(&.empty?)
        return "" if clauses.empty?
        return clauses[0] if clauses.size == 1

        return clauses.map { |clause| "(#{clause})" }.join(" and ")
      end

      safe_yaml_to_string(yaml)
    end

    # Ansible's conditional keywords (`when:`/`until:`/`changed_when:`/
    # `failed_when:`) treat an explicit YAML null - or a list holding no
    # clause at all - as "keyword not given" and keep the field's default,
    # while an empty STRING is a broken expression they refuse ("Empty
    # conditional expressions are not allowed"). krikri routed the null
    # through condition_to_string, whose empty result ConditionalEvaluator
    # then failed on with "'' is undefined": devops_cmp.ansible_nodejs
    # writes a bare `when:` (an editing leftover) on its "Download
    # Node.js" task, which ansible runs and krikri died on in check mode
    # (issue #1204).
    def self.optional_condition_to_string(yaml : YAML::Any) : String?
      return nil if yaml.raw.nil?
      return nil if (list = yaml.as_a?) && list.all? { |item| item.raw.nil? }

      condition_to_string(yaml)
    end

    # when:-list kept per-item for STRICT evaluation (see Task#when_condition_list);
    # nil unless multi-item. Empty-string clauses are KEPT (real rejects them;
    # issue #2171); explicit null is no clause at all (live-verified vs 2.21.6).
    def self.condition_to_list(yaml : YAML::Any) : Array(String)?
      items = condition_list_items(yaml)
      return nil unless items

      clauses = items.map(&.[1])
      return nil if clauses.size <= 1

      clauses
    end

    # Each non-null item of a `when:`-style LIST paired with its original
    # YAML index - the index a source-map Origin lookup needs
    # (`.../when/<index>`), including when null items were skipped. nil
    # when the value is not a list.
    def self.condition_list_items(yaml : YAML::Any) : Array({Int32, String})?
      return nil unless list = yaml.as_a?

      items = [] of {Int32, String}
      list.each_with_index do |item, idx|
        next if item.raw.nil?
        items << {idx, safe_yaml_to_string(item).strip}
      end
      items
    end

    # The clauses of a `when:` whose YAML value is not a conditional real
    # will accept at all - see Task#non_string_when_clauses. The texts are
    # produced by the same helpers as condition_to_string/condition_to_list,
    # so the evaluator can recognise the exact clause it was handed.
    def self.non_string_condition_clauses(yaml : YAML::Any) : Array(String)?
      values = yaml.as_a? || [yaml]
      offending = values.select { |item| !item.raw.nil? && !non_string_condition_value?(item) }
        .map { |item| safe_yaml_to_string(item).strip }
      offending.empty? ? nil : offending
    end

    # A string (a bare or templated expression) and a bare boolean are the
    # two shapes real evaluates as a conditional; an int, float, sequence,
    # mapping or timestamp is refused by TYPE before any compile.
    private def self.non_string_condition_value?(yaml : YAML::Any) : Bool
      raw = yaml.raw
      raw.is_a?(String) || raw.is_a?(Bool)
    end

    # Boolean-or-template keywords (`ignore_errors:`/`check_mode:`/`diff:`):
    # literals parse normally; templates fall back (false for ignore_errors,
    # nil = inherit CLI flag for check_mode/diff - see parse_optional_bool_*).
    # Keeps the raw template text for runtime rendering (template_expression).
    private def self.template_expression(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil unless (raw = yaml.raw).is_a?(String)
      return nil unless raw.includes?("{{") || raw.includes?("{%")
      raw
    end

    # Ansible 2.21.6 boolean() spelling sets (convert_bool.py:
    # BOOLEANS_TRUE/FALSE) - the single set every STRING bool keyword
    # parser here shares, so `become: "on"`, `ignore_errors: "y"` and
    # `diff: "t"` mean what real reads them as. A quoted "1.0"/"0.0" is
    # NOT in these tables (Python boolean("1.0") raises TypeError); only
    # a native YAML float 1.0/0.0 converts through the Float branch below.
    BOOL_TRUE_STRINGS  = %w[y yes on 1 true t]
    BOOL_FALSE_STRINGS = %w[n no off 0 false f]

    # boolean() over a literal YAML scalar: nil for a non-scalar or an
    # unconvertible value (callers keep their own invalid-value handling).
    private def self.ansible_bool_value(yaml : YAML::Any?) : Bool?
      return nil unless yaml
      case raw = yaml.raw
      when Bool  then raw
      when Int   then (raw == 1) ? true : ((raw == 0) ? false : nil)
      when Float then (raw == 1.0) ? true : ((raw == 0.0) ? false : nil)
      when String
        case raw.strip.downcase
        when .in?(BOOL_TRUE_STRINGS)  then true
        when .in?(BOOL_FALSE_STRINGS) then false
        end
      end
    end

    private def self.parse_optional_bool_or_template(yaml : YAML::Any?) : Bool?
      ansible_bool_value(yaml)
    end

    # The one-letter/numeric string forms of ansible's boolean() tables
    # (BOOLEANS_TRUE/BOOLEANS_FALSE), alongside the true/yes/on and
    # false/no/off spellings parse_optional_bool_or_template has always
    # accepted.
    private def self.valid_bool_string?(value : String) : Bool
      case value.strip.downcase
      when .in?(BOOL_TRUE_STRINGS), .in?(BOOL_FALSE_STRINGS)
        true
      else
        false
      end
    end

    # The raw text of a task-level diff:/check_mode: value that is a
    # literal (not a template) but not a boolean() boolean - the value the
    # executor turns into ansible's "could not be converted to 'bool'"
    # keyword failure (issue #735). nil for every valid or templated
    # value; non-scalar YAML (a mapping/list where a bool was expected)
    # stays with the old lenient parse rather than inventing a conversion
    # error ansible reports differently.
    private def self.invalid_bool_keyword_text(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if template_expression(yaml)
      case raw = yaml.raw
      when Bool
        nil
      when Int
        (raw == 1 || raw == 0) ? nil : raw.to_s
      when Float
        (raw == 1.0 || raw == 0.0) ? nil : raw.to_s
      when String
        valid_bool_string?(raw) ? nil : raw
      end
    end

    # ansible's boolean(strict=True) over a LITERAL YAML value: a bool
    # passes, the numeric spellings 1/0 (and 1.0/0.0) convert, and a
    # string is lowercased and stripped before matching the word tables.
    private def self.literal_bool_convertible?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Bool    then true
      when Int64   then raw == 0 || raw == 1
      when Float64 then raw == 0.0 || raw == 1.0
      when String  then valid_bool_string?(raw)
      else              false
      end
    end

    # The Python repr of a LITERAL bool keyword value boolean() refuses, or
    # nil for an absent/null value, a template (real resolves those against
    # live vars at execution time) or a convertible one (issue #2922). The
    # repr, not the raw text, is what Base._get_validated_value's
    # `{value!r}` prints: `ignore_errors: 2` stays bare, a bad string keeps
    # its quotes, and a container prints with Python's spacing.
    private def self.invalid_bool_keyword_repr(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if yaml.raw.nil?
      return nil if template_expression(yaml)
      return nil if literal_bool_convertible?(yaml)
      RoleBoolKeywords.python_repr(yaml)
    end

    # Base._get_validated_value's `int` conversion: an int passes as-is,
    # and anything else goes through decimal.Decimal, whose value must equal
    # its own truncation (`Decimal(2.0) == 2` converts, `Decimal(1.5)`
    # raises the "would be truncated" DecimalException). A string is parsed
    # the same way, so "5" and "5.0" convert while "5.5" and "abc" do not.
    private def self.literal_int_convertible?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Bool then true
      when Int64
        true
      when Float64
        raw.finite? && raw == raw.trunc
      when String
        text = raw.strip
        if text.to_i64?
          true
        elsif number = text.to_f64?
          number.finite? && number == number.trunc
        else
          false
        end
      else
        false
      end
    end

    # The Python repr of a LITERAL int keyword value real's conversion
    # refuses (issue #2922) - same repr rule as invalid_bool_keyword_repr.
    private def self.invalid_int_keyword_repr(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if yaml.raw.nil?
      return nil if template_expression(yaml)
      return nil if literal_int_convertible?(yaml)
      RoleBoolKeywords.python_repr(yaml)
    end

    # _post_validate_debugger refuses a non-empty STRING outside the choice
    # set; a non-string value (`debugger: 1`) passes its `isinstance(value,
    # str)` guard, and a template is rendered against live vars before the
    # check. The enumeration is a Python frozenset, whose iteration order
    # is randomized per real process (two consecutive real runs disagree),
    # so krikri renders one fixed order.
    DEBUGGER_CHOICES      = ["on_unreachable", "always", "never", "on_skipped", "on_failed"]
    DEBUGGER_CHOICES_TEXT = "on_unreachable, always, never, on_skipped, on_failed"

    VALUE_CHECKED_KEYWORDS = {
      "no_log", "check_mode", "diff", "run_once", "ignore_errors",
      "ignore_unreachable", "any_errors_fatal", "debugger",
    }

    private def self.layer_invalid_keywords(outer : Hash(String, InheritedKeyword), hash : Hash(YAML::Any, YAML::Any), & : String -> {String, Int32, Int32}?) : Hash(String, InheritedKeyword)
      layered = outer
      VALUE_CHECKED_KEYWORDS.each do |keyword|
        next unless written = hash[keyword]?
        value = case keyword
                when "debugger"
                  invalid_debugger_value(written)
                when "no_log", "ignore_errors", "ignore_unreachable"
                  invalid_bool_keyword_repr(written)
                else
                  invalid_bool_keyword_text(written)
                end
        layered = layered.dup if layered.same?(outer)
        layered[keyword] = InheritedKeyword.new(value, value ? yield(keyword) : nil)
      end
      layered
    end

    # The keywords real templates for every task it runs, lazily read or not,
    # that are not post-validated by their own probe (become:, timeout:,
    # no_log: and the rest are). run_once: and any_errors_fatal: are
    # templated by the strategy, args: at arg finalization.
    TEMPLATED_KEYWORDS = {
      "delegate_facts", "connection", "port", "remote_user", "ignore_unreachable",
      "check_mode", "diff", "timeout", "debugger", "become_method", "become_flags", "become_exe",
      "delay", "poll", "retries", "run_once", "any_errors_fatal", "args",
    }

    # *outer* overlaid with what *hash* writes: a template replaces the outer
    # one and a literal shadows it.
    def self.layer_templated_keywords(outer : Hash(String, String), hash : Hash(YAML::Any, YAML::Any)) : Hash(String, String)
      layered = outer
      TEMPLATED_KEYWORDS.each do |keyword|
        next unless written = hash[keyword]?
        layered = layered.dup if layered.same?(outer)
        if expr = template_expression(written)
          layered[keyword] = expr
        else
          layered.delete(keyword)
        end
      end
      layered
    end

    private def self.invalid_debugger_value(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if template_expression(yaml)
      raw = yaml.raw
      return nil unless raw.is_a?(String)
      return nil if raw.empty? || DEBUGGER_CHOICES.includes?(raw)
      raw
    end

    # The `no_log:` *hash* writes, or nil when it writes none.
    def self.written_no_log_scope(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : NoLogScope?
      return nil unless written = hash["no_log"]?
      no_log_scope_for(written, keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "no_log"))
    end

    # An unconvertible literal still masks (see the own-keyword parse).
    def self.no_log_scope_for(written : YAML::Any, origin : {String, Int32, Int32}?) : NoLogScope
      invalid = invalid_bool_keyword_repr(written)
      NoLogScope.new(invalid ? true : (parse_become_value(written) || false), template_expression(written),
        raw_python_truthy?(written), invalid, origin)
    end

    private def self.parse_ignore_errors(yaml : YAML::Any?) : Bool
      return false unless yaml
      if (value = ansible_bool_value(yaml))
        return value
      end
      if (str = yaml.raw).is_a?(String) && str.strip.starts_with?("{{")
        # A templated value (`ignore_errors: "{{ ci_github_ignore_error }}"`,
        # levonet.ci_github_rm_branch's own idiom) - same parse-time-boolean
        # constraint and same default-to-true heuristic as parse_become_value
        # just below: a real playbook essentially never writes
        # `ignore_errors: "{{ x }}"` to mean "no, don't ignore" (a literal
        # `ignore_errors: false` is how that's actually expressed), so
        # defaulting true here is right far more often than false - and,
        # critically, never worse than the previous behavior of always
        # hard-failing the task Ansible would have silently ignored.
        true
      else
        false
      end
    end

    # `become:` at parse time: literal booleans normally; a templated string
    # defaults to true (real playbooks do not write `become: "{{ x }}"` to mean
    # false) instead of raising/dropping the whole task. Full deferred
    # evaluation would need a runtime-resolved Task#become.
    private def self.parse_become_value(yaml : YAML::Any?) : Bool?
      return nil unless yaml
      return true if (raw = yaml.raw).is_a?(String) && raw.strip.starts_with?("{{")
      ansible_bool_value(yaml)
    end

    # Python truthiness of a RAW keyword value, before any boolean
    # conversion - ansible's callback export censors a skipped loop item's
    # result on `task.no_log` exactly as written, so `no_log: "false"` (a
    # non-empty string, and equally any `{{ ... }}` template) censors while
    # a literal `no_log: false` or `no_log: 0` does not (issue #1088,
    # live-verified vs 2.21.6).
    private def self.raw_python_truthy?(yaml : YAML::Any?) : Bool
      case raw = yaml.try(&.raw)
      when Nil    then false
      when Bool   then raw
      when Int    then raw != 0
      when Float  then raw != 0.0
      when String then !raw.empty?
      when Array  then !raw.empty?
      when Hash   then !raw.empty?
      else             true
      end
    end

    # A task's own become: wins over the play's -presence, not truthiness: an explicit
    # become: false must opt OUT of a play-level become: true (ansible-vault stat).
    private def self.resolve_become(task_hash : Hash(YAML::Any, YAML::Any), play : Play) : Bool
      given = parse_become_value(task_hash["become"]?)
      given.nil? ? play.become? : given
    end

    # The keywords Ansible resolves task > block > role > play as inherited
    # FieldAttributes, and whose values an import_tasks: line passes down to
    # the tasks it inlines. remote_user: rides that same chain (a
    # block-level one applies to every child task), and PlayContext
    # templates it as an operation of its own, so its value token must be
    # locatable for the deprecation a fact read inside it prints.
    AMBIENT_KEYWORD_ORIGINS = %w[
      become become_user become_flags remote_user delegate_facts connection
      ignore_unreachable check_mode diff debugger become_method become_exe delay
      poll retries run_once any_errors_fatal
    ]

    # Every such keyword a task/block/import mapping WROTE, paired
    # with its value token's position in *source_file*. Used to record the
    # ambient layer a parse window installs and to drop the entries an
    # inner statement shadows with its own value.
    private def self.ambient_keyword_origins(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, {String, Int32, Int32})?
      return nil unless source_file && source_map
      prefix = task_source_prefix(source_prefix, source_index)
      origins = Hash(String, {String, Int32, Int32}).new
      AMBIENT_KEYWORD_ORIGINS.each do |keyword|
        next unless task_hash[keyword]?
        next unless pos = source_map.at?("#{prefix}/#{keyword}")
        origins[keyword] = {File.expand_path(source_file), pos[0], pos[1]}
      end
      origins.empty? ? nil : origins
    end

    # The ambient become-origin layer of an inner parse window: the outer
    # window's entries stay for the keywords the inner statement did not
    # write (an outer import's become_user: still reaches a doubly-inlined
    # task), while the inner statement's own values replace them.
    private def self.merge_keyword_origins(inherited : Hash(String, {String, Int32, Int32})?, written : Hash(String, {String, Int32, Int32})?) : Hash(String, {String, Int32, Int32})?
      return inherited unless written
      return written unless inherited
      inherited.merge(written)
    end

    # Drops the ambient entries a statement's OWN become-family keywords
    # shadow - the task/block wrote its own value, so the chain must point
    # at that value (locatable in its own file) rather than at the line the
    # shadowed ambient value came from.
    private def self.drop_written_keyword_origins(origins : Hash(String, {String, Int32, Int32})?, task_hash : Hash(YAML::Any, YAML::Any)) : Hash(String, {String, Int32, Int32})?
      return nil unless origins
      kept = origins.reject { |keyword, _| task_hash[keyword]? }
      kept.empty? ? nil : kept
    end

    # A task's become-family keyword resolution: its own written value
    # wins, otherwise the enclosing parse window's ambient default applies
    # (play, or a block/import_tasks: statement that set one). The
    # inherited layer's source positions ride along for the keywords the
    # task took from it.
    private def self.apply_become_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play) : Nil
      task.become_kw.inherited_value = play.become?
      task.become_kw.inherited_expr = play.become_expr
      task.become_kw.inherited_user = play.become_user
      task.become_kw.inherited_flags = play.become_flags
      task.become_kw.inherited_method = play.become_method
      task.become_kw.value = resolve_become(task_hash, play)
      # A task that wrote no become: of its own takes the parse window's
      # ambient expression (play, block or import line), so the template is
      # rendered instead of the parse-time guess - see Play#become_expr.
      task.become_kw.expr = task_hash["become"]? ? become_expr(task_hash) : play.become_expr
      task.become_kw.explicit = !task_hash["become"]?.nil?
      task.become_kw.invalid = task.become_kw.explicit? ? invalid_bool_keyword_text(task_hash["become"]?) : play.become_invalid
      task.become_kw.user = task_hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      task.become_kw.flags = task_hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      task.become_kw.method = task_hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # no_log:'s origin was recorded with its value and must survive.
      no_log_origin = task.inherited_keyword_origins.try(&.["no_log"]?)
      task.inherited_keyword_origins = drop_written_keyword_origins(play.inherited_keyword_origins, task_hash)
      if no_log_origin
        task.record_keyword_origin("no_log", no_log_origin)
      end
    end

    # Companion to #resolve_become: the raw `{{ ... }}` text of a
    # task-level `become:`, if it was a templated expression rather than
    # a literal boolean - nil otherwise (including when become: is
    # absent, in which case the play's own literal become: applies with
    # no re-rendering needed). Kept separate from #resolve_become rather
    # than changing its return type, since most call sites only need the
    # Bool and this keeps that path unchanged.
    private def self.become_expr(task_hash : Hash(YAML::Any, YAML::Any)) : String?
      yaml = task_hash["become"]?
      return nil unless yaml
      raw = yaml.raw
      return nil unless raw.is_a?(String)
      raw.strip.starts_with?("{{") ? raw.strip : nil
    end

    # Companion to #resolve_become's family: parses a `timeout:` keyword
    # value - an integer literal (seconds) or a raw `{{ }}` expression
    # (resolved per host at execution time by the executor). Returns
    # {int, expr}: exactly one non-nil when the keyword is present,
    # {nil, nil} when absent. A non-numeric literal keeps {nil, nil}
    # (no limit) - Ansible's own post_validate rejects those, but the
    # executor's 0/absent no-limit path is the gentler degradation.
    # Public so RoleLoader's roles:-entry parser can share it verbatim.
    def self.parse_timeout_value(yaml : YAML::Any?) : {Int64?, String?}
      return {nil, nil} unless yaml
      if expr = template_expression(yaml)
        return {nil, expr}
      end
      {safe_yaml_to_string(yaml).strip.to_i64?, nil}
    end

    # A `throttle:` value plus the source position of the token itself -
    # the Origin real labels its dispatch-time int() abort with. *index* is
    # the entry's index in its containing list (a play in the playbook's
    # top-level list, or a task in its task list); *source_prefix* is the
    # enclosing path segment, "" at play scope.
    private def self.sourced_throttle_value(yaml : YAML::Any?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : ThrottleValue
      value = ThrottleValue.from_yaml(yaml)
      return value unless value.written?
      return value unless source_file && source_map
      return value unless pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/throttle")
      value.with_origin({File.expand_path(source_file), pos[0], pos[1]})
    end

    # The source position of a keyword's VALUE token, as parse-time
    # inheritance must carry it: a task that inherited `port:` from the
    # play or an enclosing block has no such line in its own file, and real
    # labels the conversion failure's chain at the site that wrote it.
    private def self.keyword_value_origin_tuple(source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32, keyword : String) : {String, Int32, Int32}?
      return nil unless source_file && source_map
      return nil unless pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/#{keyword}")
      {File.expand_path(source_file), pos[0], pos[1]}
    end

    # #environment_entry_origins for each layer #parse_environment_layers
    # reads out of the statement, index for index.
    private def self.environment_layer_origins(yaml : YAML::Any?, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Array(Hash(String, {String, Int32}))
      return [environment_entry_origins(yaml, source_file, source_map, "#{prefix}/environment")] unless list = yaml.try(&.as_a?)
      list.each_with_index.compact_map do |element, index|
        environment_entry_origins(element, source_file, source_map, "#{prefix}/environment/#{index}") if parse_environment_value(element)
      end.to_a
    end

    # The value token of every entry in an `environment:` mapping, keyed by
    # env-var name - see Task#inherited_environment_origins. *prefix* is the
    # source-map path of the statement that WROTE the keyword (a play's own
    # index at play scope, a block's prefix+index in a task list), matching
    # how every other sourced keyword locates its token.
    #
    # Best-effort like every other source-map lookup: a host without a map,
    # or a string-form `environment: "{{ proxy_env }}"` (whose entries have
    # no tokens of their own), yields no origins, and reads inside those
    # entries stay silent instead of being pinned to the wrong line.
    private def self.environment_entry_origins(yaml : YAML::Any?, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Hash(String, {String, Int32})
      origins = Hash(String, {String, Int32}).new
      return origins unless source_file && source_map
      return origins unless entries = yaml.try(&.as_h?)
      entries.each_key do |key|
        name = safe_yaml_to_string(key)
        next unless pos = source_map.at?("#{prefix}/#{name}")
        origins[name] = {File.expand_path(source_file), pos[0]}
      end
      origins
    end
  end
end
