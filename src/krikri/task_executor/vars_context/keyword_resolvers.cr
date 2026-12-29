require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The outcome of one keyword-template render. Strict rendering is the
    # primary form so a value is evaluated once even when both a lenient
    # resolver and a strict undefined probe consult the same keyword;
    # #lenient_value restores substitute()'s old lenient sentinel for the
    # strict-undefined shape.
    private struct KeywordRenderResult
      getter rendered : String?
      getter error : Exception?

      def initialize(@rendered : String? = nil, @error : Exception? = nil)
      end

      def value : String
        @rendered || raise "keyword render produced neither a value nor an error"
      end

      def lenient_value : String
        if failure = @error
          # A plugin that raised reads like an undefined name here: the
          # lenient resolvers fall back to their parse-time value, and the
          # strict keyword probes are what fail the task.
          if failure.is_a?(UndefinedVariableError) || failure.is_a?(ExpressionFailure) ||
             failure.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError)
            return LENIENT_UNDEFINED_SENTINEL
          end
          raise failure
        end
        value
      end
    end

    private record KeywordRenderKey,
      task : Task,
      keyword : String,
      expr : String,
      generation : UInt64,
      host_name : String?,
      alias_free : Bool,
      site : Bool,
      origin_override : {String, Int32, Int32}?,
      loop_fingerprint : String

    private struct KeywordRenderEntry
      getter result : KeywordRenderResult
      getter vars_context : Hash(String, JSON::Any)

      def initialize(@result : KeywordRenderResult, @vars_context : Hash(String, JSON::Any))
      end
    end

    @keyword_render_cache = Hash(KeywordRenderKey, KeywordRenderEntry).new

    # The port: keyword's typed render outcome (issue #3296 leftover).
    # `port:` needs the TYPED value of a whole `{{ ... }}` (a number
    # prints unquoted in real's conversion error), so it cannot ride
    # KeywordRenderResult's string; it gets its own memo keyed by the
    # same shape, and the entry pins the vars-context object the render
    # read, exactly as KeywordRenderEntry does.
    private struct KeywordPortRenderEntry
      getter typed : JSON::Any?
      getter error : Exception?
      getter vars_context : Hash(String, JSON::Any)

      def initialize(@typed : JSON::Any?, @error : Exception?, @vars_context : Hash(String, JSON::Any))
      end
    end

    @keyword_port_memo = Hash(KeywordRenderKey, KeywordPortRenderEntry).new

    # Resolves a task's effective check_mode: a templated check_mode:
    # expression renders with real's strict bool conversion (issue #735),
    # falling back to the inherited/default value or @check_mode.
    private def resolve_task_check_mode(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      resolve_task_bool_mode(task, "check_mode", task.check_mode_kw.expr, task.check_mode_kw.value?, @check_mode, vars_context) do |vars|
        resolve_inherited_bool_mode(task, "check_mode", task.check_mode_kw.inherited_expr, task.check_mode_kw.inherited_value, @check_mode, vars)
      end
    end

    # The deferred-evaluation shape check_mode:/diff: share: a templated
    # keyword resolves against live vars, a rendered omit resets to the
    # inherited value, and a strict boolean() conversion decides (issue
    # 735). A render failure or unconvertible value degrades to the CLI
    # flag.
    private def resolve_task_bool_mode(task : Task, keyword : String, expr : String?, literal : Bool?,
                                       default : Bool, vars_context : Hash(String, JSON::Any)?,
                                       &inherited : Hash(String, JSON::Any) -> Bool) : Bool
      if expr && (vars = vars_context)
        rendered = begin
          render_keyword_template(task, keyword, expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          return default
        end
        return inherited.call(vars) if rendered == Krikri::OMIT_SENTINEL
        decided = ansible_become_string_boolean(rendered)
        return decided unless decided.nil?
        return default
      end

      literal.nil? ? default : literal
    end

    # A templated check_mode:/diff: that resolved to omit resets to its
    # inherited value/default (Base.post_validate_attribute's
    # AnsibleValueOmittedError path, issue #3292).
    private def resolve_inherited_bool_mode(task : Task, keyword : String, expr : String?, literal : Bool?,
                                            default : Bool, vars : Hash(String, JSON::Any)) : Bool
      if expr
        rendered = begin
          render_keyword_template(task, keyword, expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
        if rendered && rendered != Krikri::OMIT_SENTINEL
          decided = ansible_become_string_boolean(rendered)
          return decided unless decided.nil?
        end
      end
      literal.nil? ? default : literal
    end

    # Runtime resolution of a task's effective diff mode, the same
    # deferred-evaluation shape resolve_task_check_mode uses: a templated
    # `diff:` keyword (`diff: "{{ haproxy_show_template_diffs }}"`,
    # martin-micimo.haproxy) re-renders against live vars instead of
    # falling back to the CLI --diff flag, which the parse-time nil
    # otherwise kept - and ansible prints the task's diff block with the
    # flag off. A render that fails falls back to the CLI flag, the same
    # neutral degradation resolve_task_check_mode applies.
    #
    # A render resolving to omit resets to the inherited value/default
    # exactly like check_mode: ansible's Base.post_validate_attribute
    # catches AnsibleValueOmittedError and calls set_to_context, which
    # walks the parent chain (block/play) for diff just as it does for
    # check_mode (live-verified vs 2.21.6, issue #3292).
    private def resolve_task_diff_mode(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      resolve_task_bool_mode(task, "diff", task.diff_mode_kw.expr, task.diff_mode_kw.value?, @diff_mode, vars_context) do |vars|
        resolve_inherited_diff_mode(task, vars)
      end
    end

    # Real's Base.post_validate_attribute resets a diff: attribute whose
    # template resolved to omit back to its inherited/default value, the
    # same path check_mode:'s inherited fallback takes.
    private def resolve_inherited_diff_mode(task : Task, vars : Hash(String, JSON::Any)) : Bool
      resolve_inherited_bool_mode(task, "diff", task.diff_mode_kw.inherited_expr, task.diff_mode_kw.inherited_value, @diff_mode, vars)
    end

    # Issue #735: ansible post-validates the diff:/check_mode: keywords
    # with the same strict boolean() every bool keyword goes through, so
    # a task whose keyword value is not a boolean - a literal
    # (`diff: banana`, `diff: 2`, recorded at parse time in
    # Task#diff_mode_kw.invalid/Task#check_mode_kw.invalid) or a template that
    # RENDERS to a non-bool (`diff: "{{ x }}"` with x=banana) - fails the
    # task with its own "Error processing keyword 'diff'" conversion
    # error instead of running. nil when both keywords are valid; a
    # template whose render itself fails keeps the lenient CLI-flag
    # fallback the deferred resolvers above apply, rather than turning an
    # evaluator limitation into a conversion error real reports
    # differently.
    private def pre_environment_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      # A task with several unconvertible keywords reports the FIRST one
      # real validates: check_mode:/diff: run in PlayContext.post_validate
      # (check_mode before diff - its fattribute order), ahead of the
      # task's own post_validate, where run_once: sits before both
      # (live-verified vs 2.21.6: `check_mode: banana` plus
      # `run_once: kpg-maybe` reports check_mode, and `check_mode` beats
      # `diff` for literal and templated values alike, issue #1467).
      #
      # no_log: is the first Base attribute with a populated PlayContext
      # value (`update_result_no_log` also masks and warns for it), so an
      # unconvertible literal there beats check_mode/diff/become/port and
      # every Task attribute (live-verified vs 2.21.6, issue #2922).
      inherited = task.inherited_invalid
      if raw = task.no_log_invalid || inherited["no_log"]?.try(&.value)
        return NoLogKeywordError.new(raw)
      end
      if raw = task.check_mode_kw.invalid || inherited["check_mode"]?.try(&.value)
        return KeywordBooleanError.new("check_mode", raw)
      end
      if raw = task.diff_mode_kw.invalid || inherited["diff"]?.try(&.value)
        return KeywordBooleanError.new("diff", raw)
      end
      # Templated check_mode:/diff: failures are PlayContext post-validation
      # too, so they keep that slot ahead of the Task attributes below.
      if (expr = task.check_mode_kw.expr) && (error = templated_bool_keyword_error(task, "check_mode", expr, vars_context))
        return error
      end
      if (expr = task.diff_mode_kw.expr) && (error = templated_bool_keyword_error(task, "diff", expr, vars_context))
        return error
      end
      # become: is post-validated on the PlayContext, which real finalizes
      # before the task's own post_validate: it therefore loses to
      # check_mode:/diff: but beats run_once:/any_errors_fatal:
      # (live-verified vs 2.21.6). Whether the task wrote the value or
      # inherited it from the play, an enclosing block or an import line
      # (issue #1497), an unconvertible one fails the task it reaches.
      if raw = task.become_kw.invalid
        return KeywordBooleanError.new("become", raw)
      end
      # port: is a Base FieldAttribute, so the task's own post_validate
      # converts it after PlayContext's become: and before run_once:/
      # any_errors_fatal: (live-verified vs 2.21.6: port loses to
      # check_mode/diff/become, beats run_once/any_errors_fatal). The
      # value can come from the task, an enclosing block or the play.
      # The ansible_port/ansible_timeout VARIABLES land in the same
      # PlayContext attributes, so they are validated in the same slot -
      # before the port: keyword the variables then override (issue
      # 2877).
      if error = connection_play_context_invalid_error(task, host, vars_context)
        return error
      end
      # tags: is a Task FieldAttribute validated after PlayContext's
      # become/connection values and before port:/run_once:/ignore_errors:
      # (live-verified vs 2.21.6, issue #3625).
      if error = tags_keyword_invalid_error(task)
        return error
      end
      if error = port_keyword_invalid_error(task, host, vars_context)
        return error
      end
      nil
    end

    # Real's Taggable.tags is listof=(str, int), so a float/date/datetime
    # item fails the task during post_validate (while when: false still
    # skips it, and ignore_errors still applies). The effective tag list is
    # the task's own tags plus every inherited play/block/role/import tag;
    # Tag carries the YAML position each item came from.
    private def tags_keyword_invalid_error(task : Task) : TagsKeywordError?
      effective = (task.tags + task.inherited_tags).uniq
      effective.each do |tag|
        if tag_type = TagValues.invalid_type_name(tag)
          origin = tag.origin.try { |tag_origin| ErrorBlock.origin_context(tag_origin[0], tag_origin[1], tag_origin[2]) }
          return TagsKeywordError.new(tag_type, TagValues.python_repr(effective), origin)
        end
      end
      nil
    end

    # Task keywords real post-validates AFTER environment: - Task's
    # fattributes put environment ahead of no_log, run_once, ignore_errors,
    # ignore_unreachable, check_mode, diff, any_errors_fatal, throttle,
    # timeout and debugger. The PlayContext/early probes stay in
    # pre_environment_keyword_invalid_error so the executor validates
    # environment: between the two, matching ansible's precedence
    # (live-verified vs 2.21.6: an undefined environment beats an undefined
    # ignore_errors:/timeout:/run_once: and an undefined module arg).
    private def post_environment_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      inherited = task.inherited_invalid
      # The rest ride Task's OWN fattributes, which post_validate walks in
      # declaration order after the PlayContext ones above: run_once,
      # ignore_errors, any_errors_fatal, throttle, timeout, debugger
      # (issue #2922).
      # run_once: is post-validated the same way, whether the task wrote
      # the value or inherited it from the play (issue #1444).
      if raw = task.run_once_invalid || inherited["run_once"]?.try(&.value)
        return KeywordBooleanError.new("run_once", raw)
      end
      if raw = task.ignore_errors_kw.invalid || inherited["ignore_errors"]?.try(&.value)
        return KeywordBoolReprError.new("ignore_errors", raw)
      end
      if raw = inherited["ignore_unreachable"]?.try(&.value)
        return KeywordBoolReprError.new("ignore_unreachable", raw)
      end
      # any_errors_fatal: too - play-level values reach every task AND
      # handler, and each one fails as it runs (issue #1465). It sits after
      # run_once: in real's fattribute order (live-verified vs 2.21.6:
      # `any_errors_fatal: kpg-maybe` beside an inherited invalid
      # `run_once:` reports run_once).
      if raw = task.any_errors_fatal_invalid || inherited["any_errors_fatal"]?.try(&.value)
        return KeywordBooleanError.new("any_errors_fatal", raw)
      end
      # timeout: is an int() conversion (issue #2922) and debugger: a
      # fixed choice list (its innermost chain link points at the task,
      # not the value - see KeywordChoicesError).
      if raw = task.timeout_kw.invalid
        return KeywordIntReprError.new("timeout", raw)
      end
      if raw = task.debugger_invalid || inherited["debugger"]?.try(&.value)
        return KeywordChoicesError.new("debugger", raw, PlaybookParser::DEBUGGER_CHOICES_TEXT)
      end
      # Everything above rides PlayContext/Task post_validate, which real
      # runs before it loads the connection and become plugins. These two
      # settings are only read when those plugins load, so they lose to
      # every keyword conversion and to a connection plugin that does not
      # resolve at all (issues #2877, #2878).
      templated_keyword_failure(task, host, vars_context) ||
        connection_plugin_option_invalid_error(task, host, vars_context)
    end

    private def connection_keyword_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return nil unless expr = task.templated_keywords["connection"]?
      result = render_keyword_template(task, "connection", expr, vars_context, host: host)
      return nil unless (ex = result.error) && keyword_render_failure?(ex)
      keyword_failure_json(task_keyword_error("connection", ex), task)
    end

    # Real post-validates every keyword of a task that passed its when:,
    # whether or not the task reads the value (retries: without until:,
    # delay: without retries:, become_method: without become:), so one that
    # raises fails the task. The resolvers that consume these fall back to a
    # default instead, and run_once:/any_errors_fatal:/args: fail elsewhere.
    private def templated_keyword_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      PlaybookParser::TEMPLATED_KEYWORDS.each do |keyword|
        next if keyword.in?("run_once", "any_errors_fatal", "args")
        next unless expr = task.templated_keywords[keyword]?
        # port: was already rendered for its value; re-render only a failure
        # that resolver read as an evaluator gap (a raising filter).
        next if keyword == "port" && (port = task.port_kw.expr) &&
                !render_keyword_port_expr(task, host, port, vars_context).error
        result = render_keyword_template(task, keyword, expr, vars_context, host: host)
        if (ex = result.error) && keyword_render_failure?(ex)
          return task_keyword_error(keyword, ex)
        end
      end
      nil
    end

    # The pre/post pair above for callers whose task has no environment:
    # keyword (a synthetic validate_argument_spec task).
    private def boolean_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      if error = pre_environment_keyword_invalid_error(task, host, vars_context)
        return error
      end
      post_environment_keyword_invalid_error(task, host, vars_context)
    end

    # The ansible_port/ansible_ssh_port and ansible_timeout/ansible_ssh_timeout
    # MAGIC variables land in PlayContext's `port`/`timeout` attributes
    # (MAGIC_VARIABLE_MAPPING: the legacy spelling is the first entry the walk
    # tries, so it wins when both are set), and post_validate converts them
    # to int through Base._get_validated_value - BEFORE the module runs and
    # whatever the connection type is, `connection: local` included
    # (live-verified vs 2.21.6, issue #2877). The conversion message and the
    # chain's two lower links point at the variable's own definition site,
    # which ConnectionKeywordError already renders as real's two-link chain
    # (the same shape issue #1419's password gate uses).
    private def connection_play_context_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      {"port"    => {"ansible_ssh_port", "ansible_port"},
       "timeout" => {"ansible_ssh_timeout", "ansible_timeout"}}.each do |keyword, names|
        key = names.find { |name| vars_context.has_key?(name) }
        next unless key
        next if vars_context[key].raw.nil?
        # A template this engine could not render stays literal here; real
        # would report the render failure itself, so never turn it into a
        # conversion error it does not print.
        next if templated_setting?(vars_context[key])
        _number, invalid = PortKeyword.from_json(vars_context[key])
        next unless invalid
        # The winning key may be the alias #synthesize_legacy_ssh_aliases
        # filled from the canonical one; real reports the ORIGINAL variable's
        # definition site (its tagged origin survives the alias fill), so
        # fall back to the synonym carrying the same value.
        origin_key = names.find do |name|
          vars_context[name]? == vars_context[key] && !var_origin_for(task, host, name).nil?
        end || key
        return ConnectionKeywordError.new(keyword,
          "The value #{invalid} could not be converted to 'int'.",
          var_origin_error_context(var_origin_for(task, host, origin_key)))
      end
      nil
    end

    # The ssh plugin's transfer_method `choices` check and the become
    # plugin loader's own lookup. Both run only when the respective plugin
    # loads: the ssh one after the connection resolved (a name that resolves
    # nowhere fails first, and a local/SSM connection never reads it), the
    # become one only when become is enabled (live-verified vs 2.21.6,
    # issue #2877).
    private def connection_plugin_option_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      conn_type = vars_context["ansible_connection"]?.try(&.as_s?)
      playbook_dir = PluginManager.playbook_dir_from(vars_context)
      if conn_type && (PluginManager.connection_plugin_not_found?(conn_type, playbook_dir) ||
         PluginManager.connection_plugin_unsupported?(conn_type, playbook_dir))
        return nil
      end
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      if ansible_become_enabled?(task, vars_context, substitutor)
        if (method = become_method_setting(task, vars_context, substitutor)) &&
           !valid_become_method?(method)
          return ConnectionPluginOptionError.new(
            "Invalid become method specified, could not find matching plugin: '#{method}'. " \
            "Use `ansible-doc -t become -l` to list available plugins.")
        end
      end
      transport = conn_type ? ConnectionTypes.transport(conn_type, playbook_dir) : (PluginManager.local_connection?(host, vars_context) ? "local" : "ssh")
      if transport == "ssh" && (raw = vars_context["ansible_ssh_transfer_method"]?)
        if (method = raw.as_s?) && !templated_setting?(raw) && !SSH_TRANSFER_METHODS.includes?(method)
          return ConnectionPluginOptionError.new(
            "Invalid value '#{method}' for config 'ssh_transfer_method' for 'ssh' connection plugin.",
            "Valid values are: #{SSH_TRANSFER_METHODS.join(", ")}")
        end
      end
      nil
    end

    # ssh.py's transfer_method choices, in the plugin option's own order -
    # the help_text real appends under the caused-by segment.
    SSH_TRANSFER_METHODS = %w[sftp scp piped smart]

    # ansible-core 2.21's ansible.builtin become plugins. A dotted name is
    # taken as a collection plugin: this engine has no become-plugin loader
    # to prove the collection exists, so refusing one could fail a task real
    # runs (a missing collection is its own error path).
    BECOME_METHOD_NAMES = %w[sudo su runas doas dzdo ksu machinectl pfexec pmrun sesu]

    private def valid_become_method?(method : String) : Bool
      method.includes?('.') || BECOME_METHOD_NAMES.includes?(method)
    end

    # TaskExecutor._set_become_plugin's gate: the ansible_become VARIABLE
    # when it is set, otherwise the task's (play/block-inherited) become:
    # keyword. A templated become: that cannot render here is not this
    # check's failure - its own keyword gate reports it.
    private def ansible_become_enabled?(task : Task, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      if raw = vars_context["ansible_become"]?
        decided = ansible_become_var_boolean(raw, substitutor)
        return decided unless decided.nil?
      end
      task.become_kw.value?
    end

    # One predicate for "does this text carry Jinja delimiters": a value a
    # render loop could leave raw because it could not render. Every
    # keyword/setting gate below shares it so `{#`-only values are
    # templates everywhere instead of literals in some paths.
    private def template_marker?(text : String) : Bool
      text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
    end

    # A setting still carrying template markers could not be rendered here
    # (the render loop leaves a failing template raw): real reports that
    # render failure, so a value this engine cannot read must not be
    # validated as if it were a literal.
    private def templated_setting?(value : JSON::Any) : Bool
      text = value.as_s?
      !text.nil? && template_marker?(text)
    end

    # Loop bindings change per iteration without bumping @hv_generation
    # (no fact/register write need occur), so fold the bound values into
    # the keyword memo key: a keyword that reads `item` re-renders per
    # distinct item instead of reusing an entry rendered for another item.
    private def keyword_loop_fingerprint(task : Task, vars_context : Hash(String, JSON::Any)) : String
      loop_name = vars_context["ansible_loop_var"]?.try(&.as_s?) || task.loop_kw.var || "item"
      parts = [
        "#{loop_name}=#{vars_context[loop_name]?.try(&.to_json) || "-"}",
        "ansible_loop=#{vars_context["ansible_loop"]?.try(&.to_json) || "-"}",
      ]
      if index_name = vars_context["ansible_index_var"]?.try(&.as_s?) || task.index_var
        parts << "#{index_name}=#{vars_context[index_name]?.try(&.to_json) || "-"}"
      end
      parts.join('|')
    end

    # What fails a task from inside a templated keyword: an undefined name,
    # or a lookup/filter/test plugin that raised. Real words both "Error
    # processing keyword 'x': ..."; anything else is left to the caller.
    private def keyword_render_failure?(ex : Exception) : Bool
      ex.is_a?(UndefinedVariableError) || ex.is_a?(ExpressionFailure) ||
        ex.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError)
    end

    private def task_keyword_error(keyword : String, ex : Exception, origin : String? = nil) : TaskKeywordError
      error = TaskKeywordError.new(keyword, ex.message, origin, ex.as?(UndefinedVariableError).try(&.blamed_name))
      error.plugin_failure = !ex.is_a?(UndefinedVariableError)
      error
    end

    # The one keyword-template renderer every deferred keyword resolver
    # below goes through. Renders strictly once per (task, keyword,
    # expression, host vars generation, host, loop binding) and memoizes
    # the outcome, so the several consumers of one keyword in a task -
    # lenient resolver, strict undefined probe, warning path, inherited
    # fallback - no longer run a side-effecting template again and again.
    # The key deliberately uses @hv_generation rather than the vars
    # hash's object_id: build_vars_context fabricates a fresh hash per
    # call, so an object_id key misses exactly where duplicate renders
    # happen (the handler display's fresh context after execution's own).
    # Strict rendering is the superset: on success it produces the
    # lenient path's same text, and an UndefinedVariableError maps back
    # to lenient substitute()'s "undefined" sentinel through
    # #lenient_value.
    private def render_keyword_template(task : Task, keyword : String, expr : String,
                                        vars_context : Hash(String, JSON::Any),
                                        site : Bool = true,
                                        origin_override : {String, Int32, Int32}? = nil,
                                        alias_free : Bool = false,
                                        host : Host? = nil,
                                        substitutor : VarSubstitutor? = nil) : KeywordRenderResult
      host_name = substitutor.try(&.host_name) || host.try(&.name) ||
                  vars_context["inventory_hostname"]?.try(&.as_s?)
      key = KeywordRenderKey.new(task, keyword, expr, @hv_generation.to_u64,
        host_name, alias_free, site, origin_override,
        keyword_loop_fingerprint(task, vars_context))
      if cached = @keyword_render_cache[key]?
        return cached.result
      end
      sub = if alias_free && (h = host)
              become_keyword_substitutor(task, h, vars_context,
                substitutor || VarSubstitutor.new(vars: vars_context, host_name: h.name))
            elsif provided = substitutor
              provided
            else
              VarSubstitutor.new(vars: vars_context)
            end
      result = begin
        rendered = if site
                     with_keyword_template_site(task, keyword, expr, origin_override) do
                       sub.substitute(expr, strict: true)
                     end
                   else
                     sub.substitute(expr, strict: true)
                   end
        KeywordRenderResult.new(rendered: rendered)
      rescue ex
        KeywordRenderResult.new(error: ex)
      end
      @keyword_render_cache.clear if @keyword_render_cache.size >= 256
      @keyword_render_cache[key] = KeywordRenderEntry.new(result, vars_context)
      result
    end

    # The method _set_become_plugin would load: the ansible_become_method
    # variable first, then the become_method: keyword. A templated value is
    # left to the keyword-templating gate (see templated_setting?).
    private def become_method_setting(task : Task, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      if raw = vars_context["ansible_become_method"]?
        return nil if templated_setting?(raw)
        return ansible_become_var_string(raw, substitutor)
      end
      if written = task.become_kw.method
        return nil if template_marker?(written)
        return substitutor.substitute(written)
      end
      nil
    end

    # The task's effective `port:` as an integer, rendered per host/loop
    # item when the value is templated. nil when unset, when the template
    # cannot be evaluated (the post-validation error path decides), or
    # when ansible's int conversion refuses it (that same path fails the
    # task before dispatch).
    private def keyword_port_value(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Int32?
      resolve_keyword_port(task, host, vars_context)[:number]
    end

    # Real's port post-validation: the inherited FieldAttribute value is
    # templated, then Base._get_validated_value's int conversion runs. A
    # value it refuses fails the task with its Python repr; an undefined
    # reference in the template is the usual keyword-templating failure.
    private def port_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      resolved = resolve_keyword_port(task, host, vars_context)
      return resolved[:error] if resolved[:error]
      if invalid = resolved[:invalid]
        return KeywordIntReprError.new("port", invalid)
      end
      nil
    end

    private def resolve_keyword_port(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : NamedTuple(number: Int32?, invalid: String?, error: TaskKeywordError?)
      # A literal the parser already refused (the value real's int
      # conversion rejects, with its repr).
      if raw = task.port_kw.invalid
        return {number: nil, invalid: raw, error: nil}
      end
      if number = task.port_kw.value
        return {number: number, invalid: nil, error: nil}
      end
      return {number: nil, invalid: nil, error: nil} unless expr = task.port_kw.expr
      outcome = render_keyword_port_expr(task, host, expr, vars_context)
      if failure = outcome.error
        return {number: nil, invalid: nil, error: task_keyword_error("port", failure)} if keyword_render_failure?(failure)
        raise failure unless render_failure?(failure)
        # An evaluator gap (unknown filter, syntax) degrades to "unset"
        # rather than inventing a conversion error real words differently.
        return {number: nil, invalid: nil, error: nil}
      end
      typed = outcome.typed
      return resolve_inherited_keyword_port(task, host, vars_context) if typed.try(&.as_s?) == Krikri::OMIT_SENTINEL
      number, invalid = PortKeyword.from_json(typed)
      {number: number, invalid: invalid, error: nil}
    end

    # A templated port: resolving to omit resets the FieldAttribute to its
    # inherited/default value instead of failing int conversion.
    private def resolve_inherited_keyword_port(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : NamedTuple(number: Int32?, invalid: String?, error: TaskKeywordError?)
      if expr = task.port_kw.inherited_expr
        outcome = render_keyword_port_expr(task, host, expr, vars_context)
        if (failure = outcome.error) && !render_failure?(failure)
          raise failure
        end
        typed = outcome.error ? nil : outcome.typed
        if typed && typed.as_s? != Krikri::OMIT_SENTINEL
          number, invalid = PortKeyword.from_json(typed)
          return {number: number, invalid: invalid, error: nil}
        end
      end
      if raw = task.port_kw.inherited_invalid
        return {number: nil, invalid: raw, error: nil}
      end
      {number: task.port_kw.inherited_value, invalid: nil, error: nil}
    end

    # A whole `{{ ... }}` expression is evaluated for its TYPED value so a
    # rendered number prints unquoted in the conversion error, exactly
    # like real; mixed text (`port: "2{{ x }}"`) is a string by then.
    # Memoized per (task, keyword, expression, host vars generation,
    # host, loop binding) like every other deferred keyword (issue #3296):
    # build_vars_context asks for the value and the post-validation probe
    # asks for the error, and a side-effecting template must run once,
    # not once per consumer. The key uses @hv_generation instead of the
    # vars hash's object_id because build_vars_context fabricates a fresh
    # hash per call (the probe build and the execute build are different
    # objects with identical contents), so an object_id key misses
    # exactly where the duplicate renders happen. @hv_generation is the
    # executor's host-vars generation - it bumps on every fact/register/
    # set_fact/add_host write - so a cached entry is reused only while
    # the host's vars are unchanged, and a loop item or a later task that
    # writes a var this template reads re-renders under the new
    # generation. The implicit Gathering Facts task passes its host the
    # same way (its context is the per-host gather layer from
    # gather_connection_var_layers).
    private def render_keyword_port_expr(task : Task, host : Host?, expr : String, vars_context : Hash(String, JSON::Any)) : KeywordPortRenderEntry
      cache_key = KeywordRenderKey.new(task, "port", expr,
        @hv_generation.to_u64,
        host.try(&.name) || vars_context["inventory_hostname"]?.try(&.as_s?),
        false, false, nil, keyword_loop_fingerprint(task, vars_context))
      if cached = @keyword_port_memo[cache_key]?
        return cached
      end
      entry = begin
        typed = if whole = PortKeyword::WHOLE_EXPRESSION.match(expr)
                  VarSubstitutor.new(vars: vars_context).evaluate_structured_strict(whole[1])
                else
                  JSON::Any.new(VarSubstitutor.new(vars: vars_context).substitute(expr, strict: true))
                end
        KeywordPortRenderEntry.new(typed, nil, vars_context)
      rescue ex
        KeywordPortRenderEntry.new(nil, ex, vars_context)
      end
      @keyword_port_memo.clear if @keyword_port_memo.size >= 256
      @keyword_port_memo[cache_key] = entry
      entry
    end

    private def templated_bool_keyword_error(task : Task, keyword : String, expr : String, vars_context : Hash(String, JSON::Any)) : KeywordBooleanError?
      result = render_keyword_template(task, keyword, expr, vars_context, site: false)
      if ex = result.error
        raise ex unless render_failure?(ex)
        return nil
      end
      rendered = result.value
      # The lenient "undefined" sentinel (a non-bare reference to an
      # unresolvable name) is not a real rendered value - degrading to the
      # CLI flag beats failing on a string the task never actually had.
      return nil if rendered == LENIENT_UNDEFINED_SENTINEL
      return nil if rendered == Krikri::OMIT_SENTINEL
      decided = ansible_become_string_boolean(rendered)
      return nil unless decided.nil?
      KeywordBooleanError.new(keyword, rendered)
    end
  end
end
