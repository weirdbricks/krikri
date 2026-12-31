require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The param-level wrapper for a substitution failure, carrying the
    # failing span when (and only when) ansible's own finalization chain
    # descends an extra level for it: a failure with a template origin
    # (undefined name, attribute miss, unknown filter/test, template
    # syntax, operator/rendering TypeError - issues #265/#323/#803). A
    # lookup or filter-plugin RUNTIME failure keeps the three-stanza
    # block in real 2.19.11 (live-captured), and FilterFailureError
    # subclasses UnknownFilterError despite that, so it is excluded here;
    # the span record is what a block container's fourth stanza points
    # its Origin at.
    private def resolving_value_error(key : String, detail : String, cause : Exception) : UndefinedVariableError
      message = "Error while resolving value for '#{key}': #{detail}"
      # A filter plugin whose own exception carried the offending value as
      # its `obj` chains one record deeper than every other plugin failure -
      # see FilterPluginCauseError and finalization_error_block_text.
      err = if cause.is_a?(Krikri::FilterPluginError) && (record = cause.cause_record)
              FilterPluginCauseError.new(message, record)
            elsif (test = cause.as?(Krikri::TestPluginError)) && (record = test.cause_record)
              TestPluginCauseError.new(message, record)
            elsif (lookup = cause.as?(Krikri::PythonLookupRunner::LookupError)) && (record = lookup.cause_record)
              # An ini `type` rejection chains the option error; see
              # LookupPluginCauseError.
              LookupPluginCauseError.new(message, record)
            elsif (lookup = cause.as?(Krikri::LookupPluginError)) && (record = lookup.cause_record)
              # merge_variables' invalid `override` choice is the same
              # config-manager rejection on the hand-rolled engine path.
              LookupPluginCauseError.new(message, record)
            else
              UndefinedVariableError.new(message)
            end
      blamed = case cause
               when ConditionalEvaluator::UndefinedVariableError then cause.blamed_name
               when Krikri::UndefinedVariableError               then cause.blamed_name
               end
      err.blamed_name = blamed || Krikri.undefined_message_blamed_name(detail) if err.blamed_name.nil?
      err.value_resolution_wrapped = true
      split = !cause.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError) &&
              (cause.is_a?(TemplatedOriginSpan) || cause.is_a?(KrikriJinja::TemplateError))
      if split
        err.span = (cause.is_a?(TemplatedOriginSpan) ? cause.span : nil) || VarSubstitutor.failing_span
      end
      # A lookup('template') miss belongs to the template FILE, which the
      # innermost stanza Origins at (see finalization_error_block_text).
      if cause.is_a?(TemplateRenderUndefinedError)
        err.template_origin = cause.template_path
      elsif (unknown_test = cause.as?(VariableSubstitutor::UnknownTestError)) &&
            (path = unknown_test.template_origin)
        # The same for an unknown test INSIDE a lookup('template') render
        # (issue #3796): the lookup layer attached the file and the
        # renderer the engine error's line, so the innermost stanza
        # Origins at the file's line+caret, not the calling task param.
        err.template_origin = path
        err.template_origin_line = unknown_test.template_origin_line
      end
      if (recursion = cause.as?(VariableSubstitutor::TemplateRecursionError)) && (origin = recursion.origin)
        err.recursion_origin = origin
      end
      # The variable-storage refusal's repr rides the wrapper so the
      # chain's innermost record can print it (issues #2806 and #2815).
      if (storage = cause.as?(UndefinedVariableError)) && (repr = storage.storage_refusal_repr)
        err.storage_refusal_repr = repr
      end
      err
    end

    # The parse-time member texts of a flat scalar list argument (see
    # LiteralParam#members), or nil when this param is not one - a string
    # argument carrying the same comma-joined text included. The wire
    # comparison rejects a param the executor replaced after parsing
    # (module_defaults), exactly like the typed-plugin copy's own guard.
    private def literal_list_members(task : Task?, key : String,
                                     params : Hash(String, String)) : Array(String)?
      return nil unless task
      literal = task.literal_params.try(&.[key]?)
      return nil unless literal && literal.wire == params[key]?
      literal.members
    end

    private def substitute_task_params(
      params : Hash(String, String),
      substitutor : VarSubstitutor,
      native_containers : Bool = false,
      module_name : String? = nil,
      task : Task? = nil,
    ) : Hash(String, String)
      result = Hash(String, String).new

      # ansible-core finalizes task args in alphabetical key order, so with
      # several undefined args the one named in the error is the first by
      # name (live-verified: get_url `checksum` before `url`, copy `dest`
      # before `src`). `result` is reordered to the original order below.
      # The free string of a command:/shell:-style task lives in Ansible's
      # args dict under `_raw_params` (ModuleArgsParser stores it there),
      # so its alphabetical position is the `_` prefix, BEFORE named args
      # like `chdir` (issue #409, amritsingh.eye, live-captured 2.19.11:
      # with both the free string and `chdir:` undefined, Ansible reports
      # `_raw_params` first). krikri stores that string under `cmd`, which
      # sorts after `chdir` and flipped the reported key; sort it under
      # Ansible's own name without touching the storage key the plugins
      # read.
      raw_command_module = module_name.is_a?(String) &&
                           PlaybookParser::RAW_COMMAND_MODULES.includes?(PlaybookParser.resolve_module_name(module_name) || module_name)
      # uri receives `body:` as the native Python object the playbook
      # wrote, and uri.py's json.dumps owns body_format: json's wire bytes
      # - a mapping/list must stay distinguishable from a user-authored
      # JSON STRING, which is the same text on this strings-only wire
      # (issue #1489; see parse_module_params' uri branch and
      # plugins/uri.cr's json serialization).
      uri_body_module = module_name.try(&.split('.').last) == "uri"
      # copy's `content:` gets the same treatment: copy.py json.dumps'es a
      # dict/list content before it writes the file, so the container has
      # to stay distinguishable from a user-authored JSON STRING while
      # its templated leaves are rendered (issue #1959; see
      # parse_module_params' copy branch and plugins/copy.cr's
      # serialization).
      copy_content_module = module_name.try(&.split('.').last) == "copy"
      # The sort key rename is hoisted into a Schwartzian transform
      # (issue #3299): a comparator recomputed it on every comparison.
      # Keys that are not "cmd" sort as themselves, so the renamed key
      # list is just `cmd` mapped once; a short-circuit for the common
      # no-cmd shape keeps the sort itself untouched.
      sorted_keys = if raw_command_module && params.has_key?("cmd")
                      entries = params.keys.map { |k| {k == "cmd" ? "_raw_params" : k, k} }
                      entries.sort! { |x, y| x[0] <=> y[0] }
                      entries.map { |entry| entry[1] }
                    else
                      params.keys.sort!
                    end
      sorted_keys.each do |key|
        value = params[key]
        if pair = substitute_one_task_param(key, value, substitutor, native_containers, module_name, task, params, uri_body_module, copy_content_module)
          result[pair[0]] = pair[1]
        end
      end

      # Ansible parses a command:/shell:'s trailing `creates=`/
      # `removes=`/`chdir=`/`executable=` specials from the module args
      # AFTER templating, not before - this engine's parse-time pass
      # (PlaybookParser.extract_command_special_params) runs on the RAW
      # text, so it silently missed the shape where the whole command is
      # a `{% if %}...{% endif %}` block (found live via kamaln7.
      # swapfile): the raw text's last token there is the literal
      # `{% endif %}` tag, the `creates=...` sits inside one branch, and
      # the strip never fired - so `creates=...` reached `fallocate` as
      # a literal positional argument ("unexpected number of arguments").
      # Ansible renders the whole block FIRST (resolving to one
      # flat command line where `creates=` genuinely IS last) and only
      # then parses trailing specials - this post-render pass replicates
      # that ordering. Idempotent with the parse-time pass: for a plain
      # command the specials were already stripped and moved into named
      # params at parse time, so there's nothing trailing left here to
      # find a second time.
      if module_name
        resolved = PlaybookParser.resolve_module_name(module_name) || module_name
        if PlaybookParser::RAW_COMMAND_MODULES.includes?(resolved)
          cmd_key = result.has_key?("cmd") ? "cmd" : result.has_key?("_raw_params") ? "_raw_params" : nil
          if cmd_key && (raw_cmd = result[cmd_key]?)
            cmd, special = PlaybookParser.extract_command_special_params(raw_cmd)
            result[cmd_key] = cmd
            special.each do |special_key, special_value|
              result[special_key] = special_value unless result.has_key?(special_key)
            end
          end
        end
      end

      ordered = Hash(String, String).new
      params.each_key do |key|
        if (value = result[key]?)
          ordered[key] = value
        end
      end
      result.each { |key, value| ordered[key] = value unless ordered.has_key?(key) }
      # The copy/template/assemble diff builders need the task's no_log to mask
      # registered diff before/after exactly as ActionBase._get_diff_data does.
      # Task args carry no such key, so inject an engine-internal marker the
      # BasePlugin side consumes and removes before any module arg inspection.
      if task && diff_building_module?(module_name) && resolve_task_no_log(task, substitutor.vars)
        ordered["_krikri_no_log"] = "1"
      end
      # add_host's raw free-form string token (`add_host: foo`) rides
      # `_raw_params`; the executor's add_host_literal_type_failure hook runs
      # before the action plugin and would short-circuit on the absent name
      # with its "name, host or hostname needs to be provided" result instead
      # of letting AddHostActionPlugin raise real's invalid-raw-parameters
      # failure. A placeholder name keeps that hook out of the way; the
      # action plugin checks `_raw_params` first and fails with the real
      # message before reading any name.
      if task && add_host_module?(module_name) && (raw = ordered["_raw_params"]?) && !raw.empty?
        unless ordered.has_key?("name") || ordered.has_key?("hostname") || ordered.has_key?("host")
          ordered["name"] = raw
        end
      end
      ordered
    end

    private def add_host_module?(module_name : String?) : Bool
      return false unless module_name
      {"add_host"}.includes?(module_name.split('.').last)
    end

    # Whether *module_name* is one of the modules whose native plugin builds
    # an action-plugin diff through BasePlugin#action_plugin_diff_entry.
    private def diff_building_module?(module_name : String?) : Bool
      return false unless module_name
      {"copy", "template", "assemble"}.includes?(module_name.split('.').last)
    end

    # Whether a param KEY carries template syntax. set_fact keys are templated
    # inside the action plugin (like real set_fact.py's templar.template(k)),
    # not by task-arg finalization, so strict undefined-key failures and the
    # invalid-key cause Origin are produced there.
    private def key_has_template_marker?(key : String) : Bool
      key.includes?("{{") || key.includes?("{%") || key.includes?("{#")
    end

    # substitute_task_params' per-(module, key) finalizer (issue
    # 3295): ONE loop iteration extracted verbatim - the dozen
    # module-specific special cases keep their exact inline order
    # (the `_jinja_block_args` pass-through, assert `that:`, the
    # mysql_query JSON-wire leaves, then the generic substitution
    # with its fail/msg, uri-body, copy-content, set_stats, ini_file/
    # sudoers, `mode:` and free-form shapes). Returns
    # {rendered_key, substituted_value}; the caller stores it in
    # `result`. The sort order upstream is unchanged.
    private def substitute_one_task_param(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, task : Task?, params : Hash(String, String), uri_body_module : Bool, copy_content_module : Bool) : {String, String}?
      # Per-(module, key) finalizer dispatch (issue #3295 leftover):
      # the `_jinja_block_args` pass-through, assert `that:` raw, and
      # the mysql_query JSON-wire leaves. Returns a pair when one of
      # them fired; nil falls through to the generic substitution.
      if pair = task_param_special_case(key, value, substitutor, module_name)
        return pair
      end
      # Dynamic variable names - `set_fact: "{{ item.key }}": "{{ item.value }}"`
      # - carry a template in the *key*, not just the value. Ansible
      # (and dev-sec os_hardening's "Set OS dependent variables", which
      # builds os_* vars exactly this way) substitutes the key too, so a
      # role can name facts from a loop item's fields. Substituting only
      # the value used to register the fact under the literal key
      # `{{ item.key }}`, making `{{ auditd_package }}` resolve undefined
      # in the next task.
      # strict: true - Ansible's module-arg templating is
      # strict-undefined by default and raises when a `{{ }}` span
      # references a genuinely undefined variable, failing the task
      # ("Finalization of task args ... failed"). See
      # UndefinedVariableError's own comment for the narrow, bare-
      # reference-only scope of what actually raises here.
      # output: a module argument is final text (see
      # VarSubstitutor#substitute), so a container inside MIXED text
      # renders the way Ansible renders one (Python repr,
      # live-verified: `msg: "pre {{ list }} post"` prints
      # "pre ['a', 'b'] post"). EXCEPT for a param whose ENTIRE value
      # is one bare `{{ }}` span: Ansible's native typing keeps
      # the referenced value's native type there (live-verified vs
      # ansible-playbook 2.19.11: `apt: name: "{{ pkg_list }}"` with a
      # real list var looks up the clean ELEMENTS - "No package
      # matching 'probe-pkg-one'" - never the repr text), so the
      # plugin wire carries the double-quoted JSON form this codebase
      # uses for containers everywhere else (set_fact's own
      # native_containers path, stringify_json_scalar). Rendering
      # whole-span containers as repr text instead forced every
      # list-param plugin to "repair" single-quoted repr back into a
      # real list - a repair that also swallowed values that merely
      # LOOK like a repr (a literal `name: "['a', 'b']"` string, or a
      # `{% if %}...{% else %}['a']{% endif %}` block's output - both
      # plain strings in Ansible, live-verified - the latter via
      # HanXHX.debian_bootstrap) into containers Ansible never
      # had.
      # set_fact (native_containers) keeps output:false for ALL its
      # params: Ansible keeps a set_fact: value NATIVELY typed -
      # a container expression stays a real dict/list, not display
      # text. Formatting it as output text here produced a
      # Python-repr STRING fact (buluma.ara_api's own
      # `ara_api_configuration: "{{ {ara_api_env: reconciled_configuration} }}"`
      # became the literal `{'default': {...}}` text, which its own
      # to_nice_yaml then quoted as a scalar and the app failed to
      # parse, round 190).
      stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param =
        task_param_families(key, value, module_name, uri_body_module, copy_content_module)
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, key, value, free_form: task.free_form_param?(key)) if task
      pair_final, substituted_value, native_typed, block_tag_has_output = task_param_substitute_wrapped(key, value, substitutor, native_containers, module_name, task, stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param)
      return {key, substituted_value} if pair_final

      substituted_value = task_param_apply_sentinel_marks(value, substitutor, stripped_value, whole_single_span, substituted_value, block_tag_has_output)
      substituted_value = task_param_apply_mode_rescue(key, value, substitutor, module_name, substituted_value)

      substituted_value = task_param_apply_omit_and_fact_marks(key, value, native_containers, task, params, whole_single_span, native_typed, substituted_value)
      return nil unless substituted_value

      # Ansible templates a task arg KEY only inside the set_fact action
      # plugin; every other module/action rejects the raw `{{ ... }}` key
      # (Unsupported parameters ...), so keys stay verbatim there.
      rendered_key = native_containers ? task_param_rendered_key(key, substitutor, native_containers) : key
      task_param_record_fact_tags(value, substitutor, rendered_key, native_containers)
      # set_fact keys containing templates stay raw for SetFactActionPlugin to
      # render strictly (see key_has_template_marker?); every other key keeps
      # its wire spelling.
      param_key = if native_containers && !key.starts_with?(Krikri::VARNAME_KEY_TYPE_PREFIX) && key_has_template_marker?(key)
                    key
                  else
                    rendered_key
                  end
      {param_key, substituted_value}
    end

    # substitute_one_task_param's per-(module, key) dispatch table
    # (issue #3295 leftover): the early special cases, in their
    # exact inline order - the `_jinja_block_args` pass-through,
    # assert `that:` raw, then the mysql_query JSON-wire leaves.
    # Returns the {key, value} pair when a case fires, else nil.
    private def task_param_special_case(key : String, value : String, substitutor : VarSubstitutor, module_name : String?) : {String, String}?
      # The `_jinja_block_args` raw string (see parse_module_params's
      # marker comment) must reach expand_templated_args UNRENDERED:
      # substituting it here would inline-render its `{% %}` blocks and
      # erase exactly the block-contribution shape the executor's
      # finalization failure needs to inspect.
      if key == "_jinja_block_args"
        return {key, value}
      end
      # The whole-args template string must also reach expand_templated_args
      # UNRENDERED: that method renders it once through the native
      # structured evaluator so the resolved value's type, not an
      # incidental JSON-looking rendering, decides whether it is a dict
      # (issue #3627).
      if key == "_templated_args"
        return {key, value}
      end
      # assert's `that:` is the one module argument Ansible does NOT
      # pre-render: its action plugin compiles each item as a raw
      # EXPRESSION (that's why `that: [a.b >= {{ x }}]` reaches
      # Ansible's "Template delimiters are not supported in
      # expressions" error instead of being rendered away first -
      # chriswayg.mailcow / rockandska.rabbitmq, rounds 1500413/
      # 1500208). Leaving it raw lets AssertActionPlugin run its own
      # delimiter rejection (ConditionalEvaluator.
      # template_delimiter_error) on text where the delimiters still
      # exist, then substitute per-item exactly as before - a bare
      # reference (no `{{ }}`) is untouched by this branch either way,
      # so the verified "Error while evaluating conditional: 'x' is
      # undefined" shape is unaffected.
      if module_name == "ansible.builtin.assert" && key == "that"
        return {key, value}
      end
      # mysql_query's positional_args:/named_args: JSON wire (see
      # parse_module_params) carries template LEAVES, and rendering the
      # container as flat output text would paste a bound value's own
      # quotes/commas/backslashes into the JSON unescaped and corrupt
      # the list (claranet.mariadb's looped DELETE with
      # `item.Host`-style bindings, issue #455). Decode, render
      # leaf-by-leaf the way Ansible templates each list element
      # individually, and re-encode - msg_leaf_rendered keeps a
      # whole-span leaf's native type, which pymysql binding wants too
      # (a YAML-int binding stays an unquoted SQL literal).
      if (module_name == "ansible.mysql.mysql_query" || module_name == "community.mysql.mysql_query") &&
         (key == "positional_args" || key == "named_args") &&
         (bound_container = json_container_value(value.strip))
        return {key, render_json_container_leaves(substitutor, bound_container).to_json}
      end
    end

    # substitute_one_task_param's whole-value container cases (issue
    # 3295 leftover): the fail/msg, uri-body and copy-content early
    # returns, in their exact inline order. Returns the wire pair when
    # one of them fired, nil to fall through to the generic path.
    private def task_param_container_wire(key : String, substitutor : VarSubstitutor, module_name : String?, stripped_value : String, uri_body_param : Bool, copy_content_param : Bool) : {String, String}?
      # fail's `msg:` keeps a literal list/dict so the action can put it
      # into result['msg'] verbatim (see parse_module_params's fail
      # branch), and Ansible templates such a container ELEMENT BY
      # ELEMENT: a whole-span `{{ expr }}` item keeps its native type
      # (`msg: ["x", "{{ 1 + 1 }}", "{{ false }}"]` fails with
      # {'msg': ['x', 2, False]}), a block-tag-only item becomes None,
      # mixed text its rendered string. The generic substitution below
      # renders the whole marked JSON as one template, which collapsed
      # every leaf to its TEXT ("['x', '2', 'False']"). Render the
      # leaves here and put the marker back for FailActionPlugin.
      if key == "msg" && module_name == "ansible.builtin.fail" &&
         (fail_msg_container = marked_json_container(stripped_value))
        return {key, Krikri::NON_STRING_PARAM_PREFIX + render_json_container_leaves(substitutor, fail_msg_container).to_json}
      end
      # A literal mapping/list uri body: Ansible templates each
      # mapping value natively before json.dumps, so a whole-span int
      # leaf stays an unquoted JSON number. Rendering the container
      # leaf-by-leaf preserves that, and the container marker lets
      # plugins/uri.cr apply json.dumps' own spacing/ensure_ascii
      # escaping; every other body_format still sees the previous
      # plain JSON text (BasePlugin demotes the marker) - issue #1489.
      if uri_body_param && (body_wire = json_container_param_wire(substitutor, stripped_value))
        return {key, body_wire}
      end
      # A literal mapping/list copy content takes the same per-leaf
      # rendering: ansible templates each mapping value before
      # copy.py's json.dumps, so `{{ n }}` stays an unquoted JSON
      # number (issue #1959).
      if copy_content_param && (content_wire = json_container_param_wire(substitutor, stripped_value))
        return {key, content_wire}
      end
    end

    # substitute_one_task_param's native-typed chain (issue #3295
    # leftover): the debug/assert msg container, the whole-span native
    # evaluation for the native-typed param families, and the
    # set_stats/uri/copy container re-wires, in their exact order.
    private def task_param_native_typed(substitutor : VarSubstitutor, native_containers : Bool, stripped_value : String, whole_single_span : Bool, native_msg_param : Bool, set_stats_data_param : Bool, uri_body_param : Bool, copy_content_param : Bool) : String?
      # inside the begin: native_typed_value's strict-undefined check must
      # get the same "Error while resolving value for '<key>'" wrapper
      native_typed = if native_msg_param && (msg_container = native_typed_msg_container(stripped_value))
                       # A parse-time literal list/dict msg (NATIVE_TYPED_PREFIX JSON
                       # from parse_module_params's debug/assert branches) renders its leaves
                       # HERE, per-leaf: Ansible templates each list item as its own
                       # string, so mixed-text items ("The OS is {{ os_arch }}") keep
                       # their surrounding literal text instead of being flattened
                       # into the comma-joined string the generic substitution below
                       # would produce (issue #7, zhan9san.java). Non-string leaves
                       # keep their native type; a failing leaf raises through the
                       # same rescue chain as every other msg shape.
                       render_debug_msg_container(substitutor, msg_container)
                     else
                       if (native_containers || native_msg_param || set_stats_data_param || uri_body_param || copy_content_param) && whole_single_span
                         # Only set_fact's native_containers path keeps a
                         # templated date/datetime's native type across the
                         # wire (issue #3626); debug/assert/uri/copy keep
                         # their existing string/JSON behavior.
                         copy_content_param ? native_typed_str_value(substitutor, stripped_value) : native_typed_value(substitutor, stripped_value, tag_datetime: native_containers)
                       end
                     end
      unless native_typed
        # A set_fact param whose parse-time wire is a JSON container
        # with template leaves (a dict-valued set_fact: stringify_value
        # encoded the Hash to JSON at parse time, leaves intact) keeps
        # its leaf TYPES the way ansible-core templates each mapping
        # value natively - `is_mariadb: "{{ item | regex_search('X')
        # is not none }}"` is a real bool in the fact, not the
        # "True"/"False" text the flat string substitution produces
        # (xolyu.mariadb round-1300026 "Define mariadb_version.").
        # Only whole-single-span leaves are natively typed here; any
        # other templated leaf (mixed text, block tags) falls back to
        # the flat substitution, which owns those shapes.
        native_typed = native_containers ? native_typed_container_value(substitutor, stripped_value, tag_datetime: true) : nil
      end
      # set_stats' parse-time literal mapping rides the same
      # NATIVE_TYPED_PREFIX marker, so its templated leaves get the
      # per-leaf native typing too while the marker tells
      # execute_set_stats the argument really was a dict.
      if !native_typed && set_stats_data_param && stripped_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        native_typed = native_typed_marked_container_value(substitutor, stripped_value)
      end
      # A whole-span uri body keeps its container (per-leaf native
      # typing included), re-marked as a NON-STRING container so
      # BasePlugin still demotes it to the same plain JSON text for
      # every body_format except json. A whole-span STRING body stays
      # a str in Ansible (uri.py takes it verbatim), so it drops here
      # and takes the ordinary substitution.
      if uri_body_param && native_typed
        native_typed = json_container_param_wire(substitutor, native_typed)
      end
      # Same for a whole-span copy content: only a CONTAINER keeps the
      # marker. A str/None/bool result drops out here (nil) and takes
      # the ordinary substitution, so copy.py's str verbatim rule and
      # the explicit-null NONE_SENTINEL flow stay exactly as they were
      # (issue #1959).
      if copy_content_param && native_typed && native_typed.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        native_typed = json_container_param_wire(substitutor, native_typed)
      end
      native_typed
    end

    # substitute_one_task_param's generic substitution tail (issue
    # 3295 leftover): flat/container/block-tag rendering, the
    # block-tag boolean re-mark and the ini_file/sudoers scalar mark.
    # Runs inside the caller's begin/rescue so its failures keep the
    # same finalization wrapping.
    private def task_param_generic_substitution(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, stripped_value : String, whole_single_span : Bool, native_typed : String?, native_msg_param : Bool, set_stats_data_param : Bool, ini_values_param : Bool) : {String, Bool}
      # A MIXED value (literal text around the span) under
      # native_containers still renders to TEXT in real ansible-core -
      # native typing requires the whole value to be one span - so it
      # needs output:true's Python-repr container rendering
      # (`{{ p0 + [foo2] }}'` stores `['...']'`, not the JSON-compact
      # `["..."]'`; round 5250000, opsta.graylog's accumulated
      # graylog_search_config_paths set_fact). A whole-single-span
      # value keeps output:false in every module: its structured/
      # native handling owns the shape, and flipping it to text broke
      # the dict-shaped argsplat params (`args:` loops) that consume
      # the rendered span as structured data.
      #
      # ANSIBLE TYPES EVERY TASK PARAM THIS WAY, not just the families
      # above: a whole-span `{{ expr }}` keeps the expression's own
      # type wherever it appears, so an int/list/dict result reaches
      # the action plugin and the module as that value (live-verified
      # vs 2.21.6): `add_host: name: "{{ 42 }}"` dies in AddHost's
      # `host_name: str` field validation, `ping: data: "{{ ['a',
      # 'b'] }}"` reaches ping as a list its own argspec str()s to
      # "['a', 'b']", and `add_host: ansible_port: "{{ 2200 }}"` makes
      # the new host's var the int 2200. The text-only wire cannot
      # express any of that, so #whole_span_native_param_wire supplies
      # the wire form - but only for a render that could BE a
      # non-string's text: every other (overwhelmingly common) shape is
      # a str either way, and re-evaluating its expression here would
      # only cost a second templating pass.
      #
      # The same native typing applies to a block-tag template's SINGLE
      # output node (issue #2815, live-verified vs 2.21.6: `{% set l =
      # ['a', 'b'] %}{{ l }}` reaches debug as the list), so a value
      # carrying block tags asks for the chunk-typed wire and
      # block_tag_native_param_wire converts it into this param
      # family's wire form below.
      block_tag_value = value.includes?("{%") || value.includes?("{#")
      block_tag_has_output = false
      substituted_value = native_typed || substitutor.substitute(value, strict: true, output: !whole_single_span, native: native_containers || block_tag_value)
      if block_tag_value && !native_containers && !native_typed && (block_native = Krikri.native_typed_scalar(substituted_value))
        block_tag_has_output = true
        substituted_value = block_tag_native_param_wire(
          block_native, substituted_value, module_name, key,
          keep_marker: native_msg_param || set_stats_data_param)
      end
      if !native_typed && whole_single_span && !native_containers &&
         !ENGINE_WIRE_PARAM_KEYS.includes?(key) && !key.starts_with?('_') &&
         native_text_render?(substituted_value) &&
         !Krikri.probe_has_side_effecting_call?(value, substitutor.vars)
        if wire = whole_span_native_param_wire(substitutor, stripped_value, module_name, key)
          substituted_value = wire
        end
      end
      # A set_fact value rendered from a `{% %}` block tag can land on
      # exactly a boolean spelling ("yes", "True", "false", ...). Real
      # ansible 2.19 keeps the templated result a STR (type_debug ->
      # str) - its native typing only preserves the type of `{{ expr }}`
      # results, never block-tag output - so a later `when: that_fact`
      # fails with "Conditional result (True) was derived from value of
      # type 'str'. Conditionals must have a boolean result." (live-
      # verified). The legacy string-shape coercion in set_fact's coerce
      # would turn it into a real bool here and wrongly run the task;
      # re-marking it with NATIVE_TYPED_PREFIX + a JSON STRING makes
      # coerce's prefix decode keep it the string Ansible keeps.
      if native_containers && !native_typed && value.includes?("{%")
        stripped = substituted_value.strip
        if stripped.in?("true", "false", "True", "False", "yes", "no")
          substituted_value = Krikri::NATIVE_TYPED_PREFIX + substituted_value.to_json
        end
      end
      if ini_values_param && !substituted_value.starts_with?(Krikri::NON_STRING_PARAM_PREFIX) &&
         !substituted_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX) &&
         (value.includes?("{{") || value.includes?("{%") || value.includes?("{#"))
        substituted_value = Krikri::NON_STRING_PARAM_PREFIX + substituted_value.to_json
      end
      {substituted_value, block_tag_has_output}
    end

    # substitute_one_task_param's post-render sentinel repairs (issue
    # 3295 leftover): the empty block-tag/None/`"[]"` wire marks.
    private def task_param_apply_sentinel_marks(value : String, substitutor : VarSubstitutor, stripped_value : String, whole_single_span : Bool, substituted_value : String, block_tag_has_output : Bool = false) : String
      # A block-tag template (`{%`/`{#`) that renders to a literally
      # EMPTY string is an explicit NULL, not an empty-string value:
      # ansible-core's Jinja native-environment concat returns None
      # when the render produced no output parts at all, so such an
      # argument arrives at its action plugin as a genuine None (live-
      # verified against 2.21.6, where a debug msg read back as
      # `NoneType=None` from an empty for-loop, from a false if-block
      # and from a comment-only template alike). That is NOT the same
      # as an absent argument, which is why debug's `msg` default
      # never applies to one: debug over an empty loop prints
      # `ok: [host] => {}` on real - the result carries no msg key at
      # all - while this engine used to drop the argument and print
      # debug's "Hello world!" default (issue #1006).
      # copy's own restic-shaped `content:` (a `{% for %}` loop over an
      # empty list, hbjydev.restic) still fails its "src (or content)
      # is required" check because copy reads an explicit null content
      # as unset (see copy.cr#explicit_null_param?). A BARE
      # `{{ some_empty_string_var }}`, mixed text (`"prefix{{ e }}"`),
      # a literal `content: ""`, and even a bare `{{ '' }}` expression
      # all render to real empty strings and must keep behaving
      # exactly as before (verified live, all four shapes, same
      # ansible-core version) - so this rule is specific to block-tag
      # rendering, not "any empty value". Only the WHOLE-VALUE case is
      # treated this way, matching the OMIT_SENTINEL split immediately
      # below - a block tag that's only PART of a larger value and
      # happens to contribute nothing keeps the surrounding literal
      # text.
      # A block tag that DID emit an output node rendering the empty string
      # (`{% if true %}{{ e }}{% endif %}`) is a real empty-string value, not
      # the zero-output None; block_tag_has_output records that the chunk
      # capture saw an output node.
      if !block_tag_has_output && VariableSubstitutor::Rerender.zero_output_blank?(value, substituted_value)
        substituted_value = Krikri::NONE_SENTINEL
      end

      # A whole-span template whose rendered result is empty text is
      # ambiguous at this string layer: a real empty string and a real
      # Python None both render as "", yet Ansible keeps the two
      # natively apart and its own module argspecs treat them
      # differently - an explicit None fails every `type: list` param
      # with the generic NoneType-conversion message while an empty
      # string (and an omitted param) coerce to an empty list just fine
      # (live-verified against ansible-core 2.19.11 for all four of
      # yum/dnf's `type: list` params). Found via round 900905
      # officel.httpd: every loop item's `enablerepo: ~` default made
      # ansible-playbook fail the task while this engine installed
      # the packages anyway. The hand-rolled FilterEngine's
      # nil-as-undefined collapse hides the None behind
      # `item.enablerepo | default('')` (Jinja2's default filter
      # never triggers on a DEFINED None - live-verified), but the engine's
      # is Jinja2-faithful, so the structural re-resolution here sees
      # through it; evaluate_structured returns nil for a genuinely
      # undefined expression, which must NOT mark the param (only
      # strict-mode bare refs already raise for those, above). The
      # None-ness rides the string-only wire as NONE_SENTINEL, which
      # BasePlugin demotes back to "" for every plugin that never
      # consults explicit_null_param? - same pattern as OMIT_SENTINEL
      # directly above.
      if whole_single_span && substituted_value.empty?
        structured = whole_span_probe_structured(substitutor, stripped_value)
        substituted_value = Krikri::NONE_SENTINEL if structured && structured.raw.nil?
      end

      # The same strings-only-wire collapse one shape over: a whole-span
      # `{{ }}` that renders to the TEXT "[]" is either a real empty LIST
      # (`{{ empty_list_var }}` with the var `[]` - which the package
      # family no-ops, round 83246) or a STRING whose own content is
      # literally "[]" (`name: "{{ item }}"` over a with_items entry like
      # "{% if x %}apt-transport-https{% else %}[]{% endif %}",
      # wangsha.ansible_role_lynis round 29880205) - both arrive here as
      # the same wire text, and the JSON-bracket decode any list arg does
      # would read BOTH as an empty list. ansible-core keeps the two
      # apart natively: the str "[]" reaches the dnf backend whole and
      # fails the install with its own per-spec shape (msg "Failed to
      # install some of the specified packages", failures ["No package
      # [] available."], rc 1). Re-derive the span's STRUCTURED type
      # exactly like the None case above and mark a String result with
      # NON_STRING_PARAM_PREFIX, so BasePlugin hands it back to the
      # plugins that consult #non_string_param while every other consumer
      # (argspec validation, all plugins that never ask) sees the same
      # demoted plain "[]" text it always did.
      if whole_single_span && substituted_value == "[]"
        structured = whole_span_probe_structured(substitutor, stripped_value)
        substituted_value = Krikri::NON_STRING_PARAM_PREFIX + "[]".to_json if structured && structured.raw.is_a?(String)
      end

      substituted_value
    end

    # substitute_one_task_param's `mode:` octal rescue (issue #3295
    # leftover): a whole-span int mode re-formats to octal digits.
    private def task_param_apply_mode_rescue(key : String, value : String, substitutor : VarSubstitutor, module_name : String?, substituted_value : String) : String
      # `mode:` piped through a variable (`mode: "{{ redis_conf_mode
      # }}"`, geerlingguy.redis's own style) loses its octal-ness the
      # same way a *direct* unquoted `mode: 0770` literal does (see
      # PlaybookParser.mode_octal_rescue_applies?'s own comment)
      # - Crystal's YAML parser already decimal-converted the variable's
      # defining `redis_conf_mode: 0640` at vars-file parse time,
      # so #substitute above just stringifies that decimal (Int64 416)
      # as "416" verbatim. Ansible's own file module hits the
      # exact same decimal-rendered string internally, but recovers the
      # original octal digits because its `mode:` argspec is `type:
      # raw` - a *bare* single `{{ }}` template preserves the
      # variable's native Python int type instead of stringifying, and
      # the module's own `set_fs_attributes_if_different` explicitly
      # reformats an int mode via `'%04o' % mode` before ever comparing
      # or applying it. Re-derive the same octal digit text here,
      # narrowly scoped to key == "mode" (matching the parse-time fix's
      # own scope) rather than generally preserving native types for
      # every param, since only mode: has this real-Ansible-specific
      # int -> octal-string reinterpretation. rjust(4, '0') mirrors
      # `'%04o'`'s own minimum-width padding exactly ("640" from
      # 0640's decimal 416, "2770" from 02770's decimal 1528).
      #
      # This used to keep the int's plain decimal digits when they
      # already LOOKED like a valid octal mode (`\A[0-7]{3,4}\z`), to
      # protect set_fact-decimal-coerced mode strings ("1777" -> int
      # 1777 -> reformatted to "3361") - but that heuristic misfires on
      # exactly the most common YAML-octal modes, whose decimal values
      # coincidentally have octal-only digits: 0640 -> 416, 0644 ->
      # 420, 0777 -> 511. geerlingguy.redis's own `mode: "{{
      # redis_conf_mode }}"` (0640) applied as octal 416 instead, then
      # never converged against redis-server's own postinst chmod 640 -
      # changed: true on every warm run. The escape is gone because its
      # other side is now fixed at the root: set_fact's coerce no
      # longer decimal-coerces octal-mode-shaped strings into ints at
      # all (see plugins/set_fact.cr - Ansible's native typing
      # keeps a string-sourced fact a string), so every Int64 arriving
      # here is a genuine YAML-octal-derived int and to_s(8) always
      # round-trips the original octal digits.
      # Same argspec gate as the parse-time rescue: only a raw-typed
      # (permission-style) `mode:` option gets the octal reformat -
      # async_status's str-typed choices `mode` keeps the int's decimal
      # text, matching real ansible's invalid-choice message
      # ("got: 36", issue #759). A task with no resolvable module name
      # (or a module the argspec table doesn't know) keeps the old
      # always-convert behavior.
      if key == "mode" && templated_mode_octal_rescue_applies?(module_name)
        stripped = value.strip
        if VariableSubstitutor::Rerender.whole_span_exact?(stripped)
          # The structured whole-span evaluation first: with native typing,
          # a vars entry like `m_int: "{{ 420 }}"` resolves to the INT 420
          # (ansible-core keeps the expression's type), and the int -> octal
          # reformat below needs that int - live-verified vs 2.19.11 that
          # `mode: "{{ 420 }}"` applies 0644, while the pre-native-typing
          # string "420" was applied as octal digits (mode 0o420). The raw
          # lookup stays as the fallback for anything the structured path
          # doesn't cover (a var whose stored value is already a YAML int).
          # Re-evaluating must not run a side-effecting lookup/filter a
          # second time (the substitution already evaluated the span once).
          expr = VarSubstitutor.whole_span_expression(stripped)
          unless probe_re_evaluation_unsafe?(stripped, expr, substitutor.vars)
            native = VariableSubstitutor::Rerender.whole_span_structured(substitutor.vars, stripped) ||
                     VariableSubstitutor::VariableLookup.new(substitutor.vars).resolve(expr)
            if native && (raw = native.raw).is_a?(Int64)
              substituted_value = raw.to_s(8).rjust(4, '0')
            end
          end
        end
      end
      substituted_value
    end

    # substitute_one_task_param's omit handling and set_fact text
    # re-mark (issue #3295 leftover). Returns nil when the whole value
    # is the omit sentinel (the param drops out).
    private def task_param_apply_omit_and_fact_marks(key : String, value : String, native_containers : Bool, task : Task?, params : Hash(String, String), whole_single_span : Bool, native_typed : String?, substituted_value : String) : String?
      # A whole member of a flat scalar LIST argument drops out of the
      # list the same way as a parameter whose whole value is omit
      # (ansible's _finalize_list skips an Omit entry), so the
      # comma-joined wire must lose the member too: leaving the
      # separator behind hands a module whose option is `type: list`
      # Python's own empty split member - a member real never had (the
      # `find: paths: [/tmp, "{{ omit }}"]` warning in issue #2906).
      # Only a literal list takes this - the parse-time member record
      # is what tells it apart from a STRING argument carrying the
      # identical comma-joined text, which keeps real's empty split
      # member. A one-member list is the shape that MUST be handled
      # before the whole-value drop below: its wire is that member's
      # own template, so the substitution can equal the omit sentinel
      # while the argument itself is a present empty LIST. A list whose
      # every member went is the empty list, the same wire a literal
      # `[]` uses.
      if substituted_value.includes?(OMIT_SENTINEL) && literal_list_members(task, key, params)
        parts = substituted_value.split(',', remove_empty: false)
        kept = parts.reject { |part| part == OMIT_SENTINEL }
        if kept.size < parts.size
          substituted_value = kept.empty? ? "[]" : kept.join(",")
        end
      end

      # `{{ ... | default(omit) }}` (Ansible's magic variable for
      # dropping a parameter entirely rather than giving it any real
      # value - see OMIT_SENTINEL) - skip the key altogether instead of
      # sending the plugin a literal sentinel string as the param value.
      return nil if substituted_value == OMIT_SENTINEL

      # An omit that is only PART of a larger value cannot drop the
      # parameter - Ansible renders it as nothing and keeps the
      # rest (verified against ansible-core 2.19.4: with `v_omit: "{{
      # never_set | default(omit) }}"`, `msg: "[{{ v_omit }}]"` prints
      # "[]"). This engine used to emit its own raw sentinel text
      # there, so `__crystal_ansible_omit__` reached the module - and
      # a user's log, config file or command line - as if it were
      # real content.
      #
      # Deliberately AFTER the whole-value check above: mapping the
      # sentinel to "" first would turn "the whole param is omit" into
      # "the param is the empty string", which is the opposite of what
      # omit exists to do.
      substituted_value = strip_omit_sentinel(substituted_value)

      # A set_fact value that is a MULTI-node `{{ }}` template - two or
      # more spans (`"{{ 1 }}{{ 2 }}"`), literal text beside a span
      # (`"pre {{ 1 }}"`) or whitespace around one (`" {{ 12 }} "`) -
      # renders TEXT, and ansible's native typing keeps that text a str:
      # AnsibleEnvironment.concat joins every 2+-node render into a
      # plain str (`_internal/_templating/_jinja_bits.py`). set_fact's
      # legacy string-shape coercion re-inferred a type from the joined
      # text instead, so `"{{ 1 }}{{ 2 }}"` stored the int 12 where real
      # stores the str "12", `"{{ '{' }}{{ '}' }}"` a dict,
      # `"{{ 1.5 }}{{ 2 }}"` the float 1.52 and `" {{ 12 }} "` the int
      # 12 (issue #2648, live-verified vs 2.21.6; the same class #1686
      # fixed for block-tag output). Re-marking the rendered text as a
      # JSON STRING under the NATIVE_TYPED_PREFIX the whole-span path
      # already uses makes coerce's prefix decode keep the string
      # Ansible keeps. Values carrying `{%`/`{#` never reach here
      # unmarked (see native_typed_block_tag_value, which already typed
      # them), the empty-render NONE_SENTINEL case above owns its own
      # None flow, and a whole-single-span value's shape is
      # native_typed's to decide.
      #
      # Known corner: concat DROPS a None node, so `"{{ none }}{{ 5 }}"`
      # is the int 5 on real (one node left, no literal text to join it
      # with). A `{{ }}`-only value is never node-captured here (it takes
      # the span-by-span path, not the renderer's), so that shape keeps
      # the joined text's str - never a value a playbook builds on
      # purpose, and the alternative (re-rendering the text to count its
      # nodes) would run a side-effecting lookup twice.
      # The free-form args sentinels are not fact values: their text is
      # parsed into key=value params afterwards (parse_kv), so marking it
      # would put the prefix in a KEY (`set_fact: "{{ k }}={{ 'v' }}"`
      # became fact name `native:"k`).
      if native_containers && !native_typed && !whole_single_span &&
         !ENGINE_WIRE_PARAM_KEYS.includes?(key) &&
         value.includes?("{{") && substituted_value != Krikri::NONE_SENTINEL &&
         !substituted_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        substituted_value = Krikri::NATIVE_TYPED_PREFIX + substituted_value.to_json
      end
      substituted_value
    end

    # substitute_one_task_param's rendered-key computation (issue
    # 3295 leftover): the varname-key native re-mark shapes.
    # Returns the rendered key.
    private def task_param_rendered_key(key : String, substitutor : VarSubstitutor, native_containers : Bool) : String
      # A set_fact key templated to a non-string (`"{{ 1 }}"` /
      # `"{{ true }}"` / `"{{ none }}"`) re-marks HERE, after rendering:
      # substitute() returns the flat text ("1"/"True"/""), which is
      # indistinguishable from a string key of the same spelling, so
      # the whole-span structured value's native type rides the
      # substituted result as a VARNAME_KEY_TYPE_PREFIX key - the same
      # marker the parser puts on a literal non-string YAML key - and
      # SetFactActionPlugin's validate_variable_name refusal can name
      # the type real names (issue #2673; a mixed text key stays a
      # string, exactly as real's native typing keeps it). A literal
      # marked key has no template, so its marker passes through.
      rendered_key = if (native_key = Krikri.varname_key_native(key))
                       substituted_key = substitutor.substitute(key)
                       Krikri.varname_key_marked(Krikri.varname_key_text(substituted_key), native_key)
                     elsif native_containers && VariableSubstitutor::Rerender.whole_span_exact?(key)
                       structured_key = VariableSubstitutor::Rerender.whole_span_structured(substitutor.vars, key)
                       if structured_key && !structured_key.raw.is_a?(String)
                         text = substitutor.substitute(key)
                         Krikri.varname_key_marked(Krikri.varname_key_text(text), structured_key, key)
                       else
                         substitutor.substitute(key)
                       end
                     else
                       substitutor.substitute(key)
                     end
      rendered_key
    end

    # substitute_one_task_param's set_fact tagged-name records (issue
    # 3295 leftover): the vars-dict/default-fact/tagged-paths writes
    # for the rendered key.
    private def task_param_record_fact_tags(value : String, substitutor : VarSubstitutor, rendered_key : String, native_containers : Bool) : Nil
      # set_fact stores the VALUE a `vars`-dict read produced, and that
      # object still carries ansible-core's _DEPRECATE_VARS tag - so a
      # later template read of the stored fact warns again. Record (or
      # clear) it on the name this param names (see
      # VarSubstitutor#set_vars_dict_tagged_name).
      if native_containers
        VarSubstitutor.set_vars_dict_tagged_name(substitutor.host_name, rendered_key,
          VarSubstitutor.vars_dict_tagged_value?(value, substitutor))
        # The write's own scope decides whether a `base | default(<fact>)`
        # took its fallback - see
        # VarSubstitutor#set_fact_default_fact_tagged_value?.
        VarSubstitutor.set_set_fact_default_fact_tagged(substitutor.host_name, rendered_key,
          VarSubstitutor.set_fact_default_fact_tagged_value?(value, substitutor.vars))
        # set_fact stores the OBJECT a deprecated fact read produced, so
        # where such a value sits inside the stored one decides every later
        # read that reaches it (VarSubstitutor#set_fact_tagged_paths).
        VarSubstitutor.record_set_fact_tagged_paths(substitutor.host_name, rendered_key,
          VarSubstitutor.set_fact_tagged_paths(value, substitutor.vars))
      end
    end

    # substitute_one_task_param's param-family classification (issue
    # #3295 leftover): stripped value, whole-span verdict and the
    # native-msg/set_stats/uri/copy/ini param predicates, verbatim.
    # The fiber current-param registration stays in the caller,
    # whose ensure pops it (see the comment there).
    private def task_param_families(key : String, value : String, module_name : String?, uri_body_module : Bool, copy_content_module : Bool) : {String, Bool, Bool, Bool, Bool, Bool, Bool}
      stripped_value = value.strip
      # Rerender.whole_span_top_level? owns both halves of the verdict: the
      # quote-aware span count (a nested `'{{ var }}'` string literal is
      # one span, the double-templated lookup idiom of rhaamo.snmpd round
      # 5460199 - treating that param as mixed text cost it the
      # native-typed container on the plugin wire, apt getting the
      # Python-repr text where ansible-core passes the real list) and
      # Jinja's single trailing-newline strip. Whitespace around the span
      # is literal TEXT to Ansible - a second TemplateData node, which
      # keeps the value a str (see Rerender.whole_span_exact?) - so the
      # decision reads the param's value with that whitespace still on it:
      # buluma.victoriametrics' `victoriametrics_version2: "{{ ... }} "`
      # keeps its trailing space in ansible's debug output and lost it
      # here (issue #2272). A trailing NEWLINE is not such text - Jinja's
      # lexer drops it - which is what a `|` block-scalar fact's
      # multi-line template ends with (issue #2317).
      whole_single_span = VariableSubstitutor::Rerender.whole_span_top_level?(value)
      # set_fact whole-single-span values are evaluated STRUCTURALLY, once,
      # to keep the expression's native type (see NATIVE_TYPED_PREFIX's
      # comment below). Evaluating first and skipping the string
      # substitution when it succeeds keeps side-effecting expressions
      # (`lookup('pipe', ...)`, now(), random) to exactly ONE run, like
      # Ansible - evaluating twice ran a pipe lookup twice and
      # stored the second run's output. Undefined/None/omit results fall
      # back to the plain substitution, which owns the strict-undefined
      # error and the NONE/OMIT sentinel flows.
      # While finalizing THIS param, register its (task, key) on the
      # current fiber so the evaluator can originate the "Jinja
      # constant strings should not contain embedded templates"
      # warning at the param's value position (issue #259) - ansible
      # inherits the templated value's Origin onto its embedded
      # lookup-arg constants, and the evaluator has no task context of
      # its own. Popping in the begin's ensure keeps the stack
      # consistent through the strict-undefined rescues too.
      # debug's msg and assert's fail_msg/msg/success_msg ride Ansible's
      # action into result['msg'] VERBATIM, so their container/native
      # values must keep their type across this strings-only wire - the
      # same whole-span structural typing set_fact (native_containers)
      # gets, and the same per-leaf container rendering the parse-time
      # literal marking (parse_module_params's debug/assert branches)
      # asks for.
      native_msg_param = (key == "msg" && module_name == DEBUG_MODULE_FQCN) ||
                         (module_name == "ansible.builtin.assert" && key.in?({"fail_msg", "msg", "success_msg"}))
      # set_stats' `data` is the one module-looking argument Ansible
      # templates natively before its ACTION plugin inspects the type:
      # `data: "{{ a_dict }}"` stays a dict, `data: "{{ a_string }}"`
      # stays a string its own dict-shape check rejects, and a literal
      # mapping keeps its dict-ness (the parser marks it
      # NATIVE_TYPED_PREFIX - see parse_module_params) even though a
      # string that merely looks like JSON reaches the same wire
      # (issue #1242).
      set_stats_data_param = key == "data" && module_name.try(&.ends_with?("set_stats")) == true
      # uri's `body:` is the same shape: Ansible's templating keeps a
      # whole-span container native, and uri.py's json.dumps (not the
      # param wire's compact text) decides the bytes for body_format:
      # json - see #json_container_param_wire (issue #1489).
      uri_body_param = uri_body_module && key == "body"
      # copy.py's own `isinstance(content, dict) or isinstance(content,
      # list)` branch serializes a whole-span container content the same
      # way (issue #1959).
      copy_content_param = copy_content_module && key == "content"
      # community.general.ini_file's values: is type=list: a templated
      # whole-span expression that renders a STRING goes through
      # check_type_list's comma split (a string '["a"]' is ONE value),
      # while an expression that yields a list must stay an array. The
      # list-result path already rides a NON_STRING marker; mark the
      # string-result path as a scalar so the plugin can tell the two
      # apart instead of JSON-parsing a rendered string.
      ini_values_param = ((module_name == "community.general.ini_file" || module_name == "ini_file") && key == "values") ||
                         ((module_name == "community.general.sudoers" || module_name == "sudoers") && key == "commands")
      {stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param}
    end

    # substitute_one_task_param's wrapped substitution (issue #3295
    # leftover): the container-wire early returns, native-typed
    # chain, generic substitution and the full finalization rescue
    # ladder, verbatim. The caller registers the current-param fiber
    # context before calling; the ensure here pops it.
    private def task_param_substitute_wrapped(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, task : Task?, stripped_value : String, whole_single_span : Bool, native_msg_param : Bool, set_stats_data_param : Bool, uri_body_param : Bool, copy_content_param : Bool, ini_values_param : Bool) : {Bool, String, String?, Bool}
      begin
        if pair = task_param_container_wire(key, substitutor, module_name, stripped_value, uri_body_param, copy_content_param)
          return {true, pair[1], nil, false}
        end
        # inside the begin: native_typed_value's strict-undefined check must
        # get the same "Error while resolving value for '<key>'" wrapper
        native_typed = task_param_native_typed(substitutor, native_containers, stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param)
        # A literal mapping/list arg the parser marked as a CONTAINER
        # (NON_STRING_PARAM_PREFIX + JSON - see parse_module_params'
        # Hash and dict-member-list branches) still carries UNRENDERED
        # template leaves, and ansible-core templates such an argument
        # value by value: each leaf is its own template, and a
        # whole-span leaf keeps the expression's native type. Running
        # the JSON text through one flat substitution instead pastes a
        # leaf's rendered quotes or newlines into the JSON unescaped,
        # so the plugin receives an undecodable str and reports
        # "argument '<key>' is of type str and we were unable to convert
        # to dict" (ageres210784.ansible_gitlab's compose definition
        # with a multi-line GITLAB_OMNIBUS_CONFIG, issue #2882). Render
        # the leaves and re-encode under the same marker; a container
        # with no template span keeps its original wire text untouched.
        if !native_typed && (container = Krikri.non_string_scalar(stripped_value)) &&
           (container.raw.is_a?(Hash) || container.raw.is_a?(Array)) &&
           (stripped_value.includes?("{{") || stripped_value.includes?("{%") || stripped_value.includes?("{#"))
          return {true, Krikri::NON_STRING_PARAM_PREFIX + render_json_container_leaves(substitutor, container).to_json, native_typed, false}
        end
        # A literal flat list now rides LIST_PARAM_PREFIX as a JSON array
        # (issue #3623). Ansible templates such a list element by element:
        # a whole-span member keeps its native type, a comma-containing
        # string member stays one element, and an omit member drops out.
        # Rendering the JSON text as one template would paste values into
        # the JSON unescaped and lose list structure; render leaves and
        # re-encode under the same marker.
        if !native_typed && (list = Krikri.list_param_members(stripped_value)) &&
           (stripped_value.includes?("{{") || stripped_value.includes?("{%") || stripped_value.includes?("{#"))
          rendered = render_json_container_leaves(substitutor, JSON::Any.new(list))
          wire = if rendered.as_a?.try(&.empty?)
                   "[]"
                 else
                   Krikri::LIST_PARAM_PREFIX + Krikri.encode_native_wire_json(rendered)
                 end
          VarSubstitutor.raise_undecryptable_vault! if wire.includes?("$ANSIBLE_VAULT")
          return {true, wire, native_typed, false}
        end
        generic, block_tag_has_output = task_param_generic_substitution(key, value, substitutor, native_containers, module_name, stripped_value, whole_single_span, native_typed, native_msg_param, set_stats_data_param, ini_values_param)
        {false, generic, native_typed, block_tag_has_output}
      rescue e : UndefinedVariableError
        # ansible-core 2.19 wraps every undefined module-arg
        # reference with the param it failed on: the task's fatal msg
        # reads "Task failed: Finalization of task args for 'MOD'
        # failed: Error while resolving value for 'KEY': 'var' is
        # undefined" (live-verified). The KEY context is added here, at
        # the only place that knows it; the caller's
        # finalize_args_failure_message adds the Finalization wrapper.
        raise e if e.value_resolution_wrapped?
        # Real ansible-core 2.19.11 wraps an operator TypeError as
        # "Error rendering template: ..." inside the finalization chain
        # but leaves an undefined name bare - the exception type carries
        # the distinction, not the call path.
        detail = e.is_a?(PlusMinusOperandError) ? e.template_text : e.message.to_s
        raise resolving_value_error(key, detail, e)
      rescue e : ConditionalEvaluator::UndefinedVariableError
        # A test (`{{ l is eq [...] }}`) answered by the conditional
        # evaluator: the same failure under that class's own type.
        message = e.message.to_s
        raise resolving_value_error(key, message, UndefinedVariableError.new(message, e.blamed_name))
      rescue e : RenderExpressionError
        raise resolving_value_error(key, "Error rendering template: #{e.message}", e)
      rescue e : VariableSubstitutor::FilterEngine::FilterFailureError
        # The filter was FOUND and dispatched - ansible-core 2.19 only
        # words the failure "Syntax error in template: No filter named
        # 'x'." when it cannot RESOLVE the name; a filter that raised
        # mid-run fails the task with its own error and no syntax-error
        # prefix ("Error while resolving value for 'xrt_package_path':
        # The filter plugin 'xrt_latest' failed: No XRT version found
        # for this OS", live-verified vs 2.19, Accelize.aws_fpga).
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
        raise resolving_value_error(key, TemplateSyntaxErrorText.wrap(e.message.to_s), e)
      rescue e : VariableSubstitutor::UnknownTestError
        raise resolving_value_error(key, TemplateSyntaxErrorText.wrap(e.message.to_s), e)
      rescue e : VariableSubstitutor::TemplateSyntaxError
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | FilterPluginError | TestPluginError | VariableSubstitutor::TemplateRecursionError
        # Lookup/filter/test-plugin failures and a mutual-template
        # recursion that reaches arg finalization ride the same
        # finalization chain - Ansible 2.19.11 fails the task with "Task
        # failed: Finalization of task args for 'MOD' failed: Error while
        # resolving value for 'KEY': <error>" (live-verified for each
        # shape), never the bare "Action failed" chain a non-wrapped
        # raise fell into.
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : VarSubstitutor::UndecryptableVaultError
        # An undecryptable vault reference fails the same finalization
        # chain, and real 2.19 wraps the failed template itself as
        # "Error rendering template:" regardless of whether the arg is
        # a scalar or a container (live-verified 2.19.11, both shapes).
        raise resolving_value_error(key, "Error rendering template: #{e.message}", e)
      rescue e : KrikriJinja::TemplateError
        if e.is_a?(Krikri::FilterPluginTemplateError)
          if detail = PluginFailure.executed_filter_detail(e.raw_message)
            raise resolving_value_error(key, detail, PluginFailure.filter_plugin_error(e, detail))
          end
        end
        # A `+`/`-` TypeError or a `/`/`//`/`%` ZeroDivisionError that
        # fell through to krikri-jinja's own evaluator fails the same
        # finalization chain - ansible-core words both through "Error
        # rendering template: <msg>" (live-verified vs 2.21.6, OT-012),
        # so wrap the recognized arithmetic shapes, else keep the
        # engine's own text.
        if PlusMinusOperandError.zero_division_message?(e.raw_message)
          raise resolving_value_error(key, "Error rendering template: #{e.raw_message}", e)
        end
        if py = PlusMinusOperandError.from_engine_message(e.raw_message)
          raise resolving_value_error(key, py.template_text, e)
        end
        # A `{% %}` block-tag value that reached a failing TEST plugin
        # (`{% if x is version(y, 'lt') %}true{% endif %}`) arrives here
        # with the engine's own wrapper. Real ansible fails the task
        # through the arg-finalization chain, four stanzas, the last
        # being the cause alone with no Origin - identical to a `{{ }}`
        # test failure (issue #2439, hampusstrom.headscale, live-
        # verified vs 2.21.6). Raising the typed error (not the
        # TemplateError) keeps resolving_value_error from attaching a
        # span, so the block stays four stanzas instead of gaining a
        # container split.
        if detail = TestPluginError.executed_detail(e.raw_message)
          raise resolving_value_error(key, detail, TestPluginError.new(detail))
        end
        # Any other engine failure belongs to the same chain: re-raised as
        # is, it printed the engine's "line N: " framing. Block-tag text
        # carrying a lookup skips the strict probe, so an undefined term
        # arrives here, worded bare like every other undefined name.
        undefined = e.kind == KrikriJinja::ErrorKind::Undefined
        detail = if undefined
                   Krikri.jinja_attribute_miss_wording(e)
                 else
                   Krikri.template_type_error_wording(e) || "Error rendering template: #{e.raw_message}"
                 end
        raise resolving_value_error(key, detail, e)
      rescue e : ConditionalEvaluator::OrderingTypeError | VariableSubstitutor::ComparisonTypeError
        # An ordering comparison (`<`, `<=`, `>`, `>=`) between a string
        # and a number is Python's TypeError, and real ansible-core
        # 2.19.11 wraps every such render failure as "Error rendering
        # template: <msg>" inside the arg-finalization chain - e.g.
        # PeterMosmans.ansible-role-letsencrypt's
        # `ansible_distribution_version|int >= '14.04'`:
        #
        #   Task failed: Finalization of task args for
        #   'ansible.builtin.set_fact' failed: Error while resolving
        #   value for 'virtual_env': Error rendering template: '>=' not
        #   supported between instances of 'int' and 'str'
        #
        # (live-verified 2.19.11, both operand orders). These classes
        # are not UndefinedVariableErrors, so without this clause they
        # escaped the finalization ladder entirely and the task failed
        # with the bare TypeError text alone.
        raise resolving_value_error(key, "Error rendering template: #{e.message}", e)
      rescue e : Krikri::LookupPluginError
        # Typed lookup failures ("The lookup plugin 'file' failed: ...",
        # issue #3301A): route by exception type, not by message text, so
        # a wording change in a lookup plugin cannot silently change
        # which failure shape the task gets. Pipe/first_found/python
        # lookup errors are already handled by the clause above.
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : Exception
        raise e
      ensure
        VarSubstitutor.pop_current_task_param if task
      end
    end

    # The msg Ansible produces when a task-arg templating failure
    # (strict-undefined during module-arg finalization) fails the task -
    # NOT the bare inner error text. Real wraps every
    # AnsibleUndefinedVariable with "The task includes an option with an
    # undefined variable. The error was: <text>. <text>" (the doubled
    # copy is Ansible's own message+orig_exc concatenation), then appends
    # its AnsibleError-obj context: the offending task's source location
    # from the playbook YAML and the surrounding lines with a caret.
    # Live-captured from ansible-core 2.14 (podman-diff
    # set_fact_edge_cases S1):
    #
    #   "The task includes an option with an undefined variable. The
    #   error was: 'undefined_source_var' is undefined.
    #   'undefined_source_var' is undefined\n\nThe error appears to be
    #   in '/work/case.yml': line 10, column 7, but may\nbe elsewhere in
    #   the file depending on the exact syntax problem.\n\nThe offending
    #   line appears to be:\n\n  tasks:\n    - name: \"S1 ...\"\n      ^ here\n"
    #
    # The location block is best-effort: the parser doesn't track
    # per-task source positions, so the task is located by scanning the
    # Expands a `_templated_args` param (see playbook_parser/module_params.cr's
    # whole-args-template branch, calvinbui.ansible_apt's
    # `apt: "{{ item }}"`): the value has already been substituted
    # (native whole-span rendering carries the double-quoted JSON form),
    # so a dict render becomes the module's real params and anything
    # else falls back to free-form k=v parsing - Ansible's own
    # post-template dispatch for a string args value. The sentinel key
    # never reaches the plugin (every plugin's validation now ignores
    # `_`-prefixed keys anyway).
    private def expand_templated_args(params : Hash(String, String), substitutor : VarSubstitutor, task : Task? = nil) : Hash(String, String)
      raw = params.delete("_templated_args")
      templated_warns = params.delete("_argsplat_warn")
      # The `{% ... %}`/`{# ... #}` string-args marker (see
      # parse_module_params's marker comment) warns through the SAME
      # once-per-task-occurrence argsplat machinery as the `{{ }}`
      # sentinel, while leaving the value's own resolution untouched -
      # Ansible's TaskArgsFinalizer warns for both delimiter families
      # (is_possibly_all_template) before anything about the rendered
      # value is known.
      block_marker = params.delete("_argsplat_block_marker")
      jinja_block_args = params.delete("_jinja_block_args")
      # The `{{ }}` sentinel warns when the parser's `_argsplat_warn` marker
      # says parse_kv left free-form text on the UNRENDERED string (a
      # key=value-only string parses to a plain dict and never warns); the
      # `{% %}`/`{# #}` markers warn unconditionally. See the
      # emit_argsplat_warning doc below for the real trigger.
      emit_argsplat_warning(task) if task && ((raw && templated_warns) || block_marker || jinja_block_args)
      # An unquoted `{%`-starting token made Ansible finalize the WHOLE
      # free-form string as one Jinja template (see parse_module_params's
      # `_jinja_block_args` marker comment). The rendered text is not a
      # dict, so Ansible's finalizer fails the task before the module runs -
      # including in check mode - per host and per loop item, exactly where
      # this method runs. The type name is observed Ansible behaviour
      # (2.19.11): 'NoneType' when no `{% %}` block contributed any output
      # (all blocks false or empty - the rendered args resolve to nothing),
      # 'str' when at least one block produced text. The whole string is
      # rendered first like Ansible's single-template render (surfacing the
      # k=v text's own `{{ }}` spans and any block syntax error), then the
      # top-level block constructs decide the contribution - reusing the
      # same substitutor every other task param renders through, so a true
      # block's undefined reference fails with the same strict-undefined
      # finalization error.
      if jinja_block_args
        substitutor.substitute(jinja_block_args, strict: true)
        contributed = PlaybookParser.jinja_block_constructs(jinja_block_args).any? do |construct|
          rendered = substitutor.substitute(construct, strict: true)
          !(rendered.strip.empty? || rendered == OMIT_SENTINEL)
        end
        raise UndefinedVariableError.new("Task args must resolve to a 'dict' not '#{contributed ? "str" : "NoneType"}'.")
      end
      return params unless raw
      text = raw.strip
      expanded = params.dup
      # Ansible's TaskArgsFinalizer resolves the whole-template string
      # layer to its native container before requiring a dict; the
      # resolved VALUE's type decides, so a string that merely looks like
      # JSON/int/bool is still a str and a string dict literal is not a
      # dict (issue #3627).
      resolved = if single_template_span?(text)
                   inner = VarSubstitutor.whole_span_expression(text)
                   node = VariableSubstitutor::JinjaRenderer.parse_verbatim_expression(inner)
                   if dict = node.as?(KrikriJinja::Nodes::DictExprNode)
                     VariableSubstitutor::JinjaRenderer.evaluate_dict_expression_node(dict, inner, substitutor.vars)
                   else
                     substitutor.evaluate_structured_strict(inner)
                   end
                 else
                   VariableSubstitutor::JinjaRenderer.evaluate_template_native(text, substitutor.vars, strict: true)
                 end
      return params if resolved.try(&.as_s?) == Krikri::OMIT_SENTINEL
      hash = resolved.try(&.as_h?)
      unless hash
        type_name = resolved ? Krikri.python_type_name(resolved) : "NoneType"
        raise UndefinedVariableError.new("Task args must resolve to a 'dict' not '#{type_name}'.")
      end
      hash.each do |key, value|
        expanded[key] = value.as_s? ? value.as_s : value.to_json
      end
      expanded
    end

    # ansible-core 2.19.11's warning for a task whose module args are
    # a single all-template string (`copy: "{{ some_dict }}"`, live-
    # verified against 2.19.11):
    #
    #   [WARNING]: Using a template for task args is unsafe in some
    #   situations (see https://docs.ansible.com/ansible/devel/reference_appendices/faq.html#argsplat-unsafe).
    #   Origin: <file>:<line>:<col>
    #
    # Its trigger (ansible-core's post_validate + ansible-core's
    # TaskArgsFinalizer) is NOT "the value
    # renders to a dict": ansible only puts a bare STRING layer into
    # the finalizer when its parse_kv split of the string args leaves
    # free-form text (an `_raw_params` value - tokens with no `=`);
    # a key=value-only string parses to a plain dict and prints no
    # warning (live-verified vs 2.19.11: `set_fact: "{{ x }}={{ 'v' }}"`
    # is silent while `debug: "{{ d }}"` warns). Modules that DO take
    # free-form params (`command:`/`shell:`/`script:`/`raw:`, see
    # module_registry.cr's RAW_COMMAND_MODULES) never reach that
    # string layer at all. krikri's `{{ }}` sentinel warns only when the
    # parser's `_argsplat_warn` marker (the parse_kv leftover of the
    # unrendered string) is set, since the executor only ever sees the
    # rendered value. Gated on INJECT_FACTS_AS_VARS upstream; that is
    # true by default and krikri does not model the knob.
    #
    # Live-verified print counts: ONE per task occurrence however many
    # hosts it runs on and however many loop items it has (real dedups by
    # the task's own finalization, which is cached per host and the
    # warning is keyed off the same object) - so the rendered text, which
    # carries the Origin position, is the dedup key. It is NOT printed
    # for a when:-skipped task (finalization never runs) and NOT
    # suppressed by `no_log:` (which only censors the task's result).
    @@argsplat_warning_seen = Set(String).new

    # A templated `args:` mapping is evaluated ONCE here: the same value is
    # validated and converted into the extra module params merged after the
    # task's own arg substitution, so a lookup inside the template runs once.
    # Module-own args outrank `args:` (ansible's ChainTemplar layers), and
    # the resolved values are data - never templated a second time.
    private def resolve_templated_args(task : Task, substitutor : VarSubstitutor) : {JSON::Any?, Hash(String, String)?}
      return {nil, nil} unless expr = task.templated_keywords["args"]?
      origin = keyword_value_origin(task, "args")
      text = "[WARNING]: Using a template for task args is unsafe in some situations " \
             "(see https://docs.ansible.com/ansible/devel/reference_appendices/faq.html#argsplat-unsafe).\n#{origin}\n\n"
      STDERR.print text if @@argsplat_warning_seen.add?(text)
      begin
        stripped_expr = expr.strip
        value = if single_template_span?(stripped_expr)
                  inner = VarSubstitutor.whole_span_expression(stripped_expr)
                  node = VariableSubstitutor::JinjaRenderer.parse_verbatim_expression(inner)
                  if dict = node.as?(KrikriJinja::Nodes::DictExprNode)
                    VariableSubstitutor::JinjaRenderer.evaluate_dict_expression_node(dict, inner, substitutor.vars)
                  else
                    substitutor.evaluate_structured_strict(inner)
                  end
                else
                  VariableSubstitutor::JinjaRenderer.evaluate_template_native(expr, substitutor.vars, strict: true)
                end
        return {nil, nil} if value.try(&.as_s?) == Krikri::OMIT_SENTINEL
        hash = value.try(&.as_h?)
        unless hash
          type_name = value ? Krikri.python_type_name(value) : "NoneType"
          raise UndefinedVariableError.new("Task args must resolve to a 'dict' not '#{type_name}'.")
        end
        cleaned = strip_omit_from_args_value(JSON::Any.new(hash))
        extra = PlaybookParser.parse_templated_args_params(cleaned, finalization_module_name(task))
        extra.reject! { |key, _| task.params.has_key?(key) }
        {nil, extra}
      rescue ex
        if ex.is_a?(KrikriJinja::TemplateError) && ex.kind.syntax?
          begin
            substitutor.substitute(expr, strict: true)
          rescue error
            ex = error
          end
        end
        raise ex unless keyword_render_failure?(ex) || render_failure?(ex)
        message = args_template_failure_message(ex)
        wrapped = "Finalization of task args for '#{finalization_module_name(task)}' failed"
        failed = finalization_failure_json(UndefinedVariableError.new(message), task)
        TaskExecutor.stash_finalization_error_block(failed,
          "[ERROR]: Task failed: #{wrapped}: #{message}\n\n#{args_failure_links(task, wrapped)}" \
          "\n\n<<< caused by >>>\n\n#{message}\n#{origin}\n\n")
        {failed.as(JSON::Any), nil}
      end
    end

    # True when *text* is exactly one `{{ ... }}` tag (nested literal braces
    # inside quoted strings ignored), so its inner expression can be evaluated
    # structurally; a multi-span/literal-text template renders as a string.
    private def single_template_span?(text : String) : Bool
      return false unless text.starts_with?("{{") && text.ends_with?("}}")
      i = 2
      quote : Char? = nil
      depth = 0
      while i < text.size
        ch = text[i]
        if q = quote
          if ch == '\\' && i + 1 < text.size
            i += 2
            next
          end
          quote = nil if ch == q
        elsif ch == '\'' || ch == '"'
          quote = ch
        elsif ch == '{'
          depth += 1
        elsif ch == '}'
          if depth > 0
            depth -= 1
          elsif i + 1 < text.size && text[i + 1] == '}'
            return i + 2 == text.size
          end
        end
        i += 1
      end
      false
    end

    private def args_template_failure_message(ex : Exception) : String
      message = ex.is_a?(KrikriJinja::TemplateError) ? ex.raw_message : ex.message.to_s
      compile_failure = case ex
                        when KrikriJinja::TemplateError then ex.kind.syntax?
                        else
                          ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError) ||
                            message.starts_with?("No filter named") || message.starts_with?("No test named")
                        end
      return message if !compile_failure || TemplateSyntaxErrorText.prefixed?(message)
      TemplateSyntaxErrorText.wrap(message)
    end

    private def strip_omit_from_args_value(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Hash
        cleaned = Hash(String, JSON::Any).new
        raw.each do |key, entry|
          next if entry.as_s? == Krikri::OMIT_SENTINEL
          cleaned[key] = strip_omit_from_args_value(entry)
        end
        JSON::Any.new(cleaned)
      when Array
        JSON::Any.new(raw.compact_map do |entry|
          next nil if entry.as_s? == Krikri::OMIT_SENTINEL
          strip_omit_from_args_value(entry)
        end)
      else
        value
      end
    end

    private def merge_templated_args_params(task : Task, params : Hash(String, String), extra : Hash(String, String)?) : Hash(String, String)
      return params unless extra && !extra.empty?
      merged = params.dup
      extra.each do |key, value|
        next if task.params.has_key?(key)
        merged[key] = value
      end
      merged
    end

    # Real blames the task and then its module key; the two collapse into one
    # link when they share a position (`- debug:` as the task's first key).
    private def args_failure_links(task : Task, wrapped : String) : String
      task_link = ResultDisplay.error_origin_context(task)
      collapsed = "Task failed: #{wrapped}.\n#{task_link}"
      path = task.source_file
      return collapsed unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      mod_idx, mod_col = module_key_position(lines, task) || return collapsed
      return collapsed if mod_idx + 1 == task.source_line
      "Task failed.\n#{task_link}\n\n<<< caused by >>>\n\n#{wrapped}.\n" \
      "#{ErrorBlock.origin_context(path, mod_idx + 1, mod_col)}"
    end

    private def emit_argsplat_warning(task : Task) : Nil
      text = argsplat_warning_text(task)
      return if text.empty?
      return unless @@argsplat_warning_seen.add?(text)
      STDERR.puts text
    end

    # Best-effort Origin for the argsplat warning: the position ansible
    # gives the whole-string args scalar itself - its first character, so
    # the opening quote for a quoted value (`      ansible.builtin.copy:
    # "{{ d }}"`, 6 spaces, reports column 29, the quote's column, for
    # both double and single quotes). When the scalar sits on a line of
    # its own after the module key (nothing follows the colon), ansible's
    # caret moves to that value line instead - live-verified against
    # 2.19.11 with `  htpasswd:` + `    "{{ item }}"` reporting Origin
    # 5:5 (issue #292's real calvinbui.ansible_htpasswd role task). A
    # folded value (`module: >`) never triggers the warning at all (its
    # trailing newline keeps the string from both starting AND ending
    # with the delimiters; the stripped `>-` variant errors upstream as
    # "does not support raw params" before finalization runs).
    private def argsplat_warning_text(task : Task) : String
      path = task.source_file
      return "" unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      mod_idx, mod_col = module_key_position(lines, task) || return ""
      _, column = free_form_value_position(lines, mod_idx, task.action_name || task.module_name) || {mod_idx, mod_col}
      line_num = mod_idx
      line = lines[mod_idx]
      colon = module_key_colon_on_line(line, task.action_name || task.module_name) || return ""
      rest = line[(colon + 1)..]
      if block_value_only_after_colon?(rest)
        next_idx = (mod_idx + 1...lines.size).find { |idx| !lines[idx].strip.empty? }
        if next_idx
          line_num = next_idx
          next_line = lines[next_idx]
          column = next_line.size - next_line.lstrip.size + 1
        end
      end

      String.build do |io|
        io << "[WARNING]: Using a template for task args is unsafe in some situations (see https://docs.ansible.com/ansible/devel/reference_appendices/faq.html#argsplat-unsafe).\n"
        io << origin_context_block(path, lines, line_num + 1, column)
        io << "\n"
      end
    end

    # A block-style scalar value: the module key's line ends at the colon
    # or at a trailing YAML comment (a `#` only opens a comment after
    # whitespace), so the string args start on the next content line
    # instead of inline after `<module>:`.
    private def block_value_only_after_colon?(after_colon : String) : Bool
      stripped = after_colon.lstrip
      stripped.empty? || (stripped.size < after_colon.size && stripped.starts_with?("#"))
    end
  end
end
