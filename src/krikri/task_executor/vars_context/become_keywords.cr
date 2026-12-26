require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # Runtime resolution of a task's effective become: value. Mirrors
    # ansible-core's TaskExecutor._set_become_plugin: an `ansible_become`
    # var present in the task's vars context (inventory host vars
    # included) decides become OUTRIGHT - the keyword ladder is only the
    # fallback when the var is absent, so inventory
    # `ansible_become: true` escalates a `file:` task even without any
    # become: keyword (issue #3: the touched file came out owned by the
    # login user instead of root). The var's value goes through the same
    # boolean coercion ansible's boolean() applies; a value it can't
    # interpret falls back to the keyword path instead of erroring (the
    # lenient-degradation rule this codebase already applies to templated
    # connection vars).
    private def resolve_task_become(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      become = resolve_task_become_flag(task, host, vars_context, substitutor)
      check_task_become_method(vars_context, host, substitutor) if become
      become
    end

    # PlayContext templates the remote_user: keyword as its own templating
    # operation, ahead of become:/become_user: - so its block leads theirs
    # for a task naming a fact in both, and a top-level fact read inside it
    # prints Origin'd at that keyword's value token (live-verified vs
    # 2.21.6, issue #2376). Every place that resolves a become keyword
    # resolves this one first, because the keyword ladder starts with it;
    # krikri instead copied the raw text into the connection vars and
    # rendered it there with no templating site at all, which left the read
    # with no placeable Origin and dropped the block (galaxyproject.pulsar's
    # block-level `remote_user: "{{ pulsar_remote_users.root | default(
    # __pulsar_remote_user) }}"`, whose default() argument is a
    # set_fact-copied fact value - real warns there even though the value
    # was already rendered once at the write). The repeated render per
    # keyword resolution is harmless: ansible's own de-duplication keys on
    # the Origin, so a second read of the same keyword prints nothing. The
    # render itself stays lenient - only its deprecation side effect is
    # observable here, the value reaches the connection through the
    # `ansible_user` variable exactly as before.
    #
    # *late* is the OTHER position real renders this keyword in, for a host
    # whose connection user comes from a magic variable: PlayContext's
    # magic-variable pass then sets remote_user to that variable's value,
    # overwriting the keyword's raw template, so the template is only
    # rendered by the task's own post-validate - after become:/become_user:
    # (PlayContext's pass) and immediately before the args (issue #2376,
    # live-verified vs 2.21.6: with `ansible_user` in the inventory,
    # galaxyproject.pulsar's block-level keyword printed its block after
    # become_user:'s and directly ahead of the getent key's, while the same
    # playbook under `-i localhost,` prints it ahead of become_user:'s).
    private def render_task_remote_user(task : Task, host : Host, substitutor : VarSubstitutor, late : Bool = false) : Nil
      raw = task.remote_user
      return unless raw
      return unless template_marker?(raw)
      return if late != remote_user_from_connection_var?(host)
      result = render_keyword_template(task, "remote_user", raw, substitutor.vars,
        site: true, substitutor: substitutor)
      if ex = result.error
        raise ex unless render_failure?(ex)
      end
    end

    # Whether the host's own VARIABLES - ansible's MAGIC_VARIABLE_MAPPING
    # source for remote_user - supply the connection user, which is what
    # moves the keyword's own template from PlayContext's pass to the task
    # post-validate (see #render_task_remote_user's late paragraph). The
    # task's rendered context cannot answer this: build_vars_context
    # surfaces the keyword itself (and the config/env setting) under
    # `ansible_user` so `{{ ansible_user }}` renders inside the task, and
    # that seed would read as a variable real never had. So the layers are
    # read directly - the host's (inventory, group_vars/host_vars, add_host)
    # plus the play's and extra-vars'.
    private def remote_user_from_connection_var?(host : Host) : Bool
      CONNECTION_USER_VAR_KEYS.any? do |key|
        host.vars.has_key?(key) || @play_vars.has_key?(key) || @extra_vars.has_key?(key)
      end
    end

    # ansible's MAGIC_VARIABLE_MAPPING entry for remote_user, in its own
    # order (the deprecated alias first).
    CONNECTION_USER_VAR_KEYS = ["ansible_ssh_user", "ansible_user"]

    # Real resolves the become PLUGIN for every task whose become is on
    # (TaskExecutor._set_become_plugin), reading `ansible_become_method`
    # out of the task's vars - and a role's vars/main.yml is EXPORTED to
    # every task in the play at very high precedence (VariableManager's
    # "exported vars from all roles" layer), so a role var like
    # `ansible_become_method: '{{ check.something if check is defined else
    # None }}'` is visible (and truthy raw) on tasks that run before the
    # register it references exists - the play's implicit Gathering Facts
    # task included. Templating it there yields None, and
    # become_loader.get(None) raises ValueError("A non-empty plugin name
    # is required.") which the task books as a fatal before any module
    # runs (adarnimrod.openbsd-bootstrap on ubuntu, issue #395: ansible's
    # Gathering Facts fatal vs krikri's ok). Krikri escalates through sudo
    # only, so a method that renders to a real name changes nothing here;
    # only the None/empty result needs reproducing. The raw-truthiness
    # gate mirrors ansible's `if cvars.get('ansible_become_method')`: a
    # null/false/empty/zero raw var skips the check and keeps the sudo
    # default.
    private def check_task_become_method(vars_context : Hash(String, JSON::Any), host : Host, substitutor : VarSubstitutor) : Nil
      raw = vars_context["ansible_become_method"]?
      return unless ansible_var_truthy?(raw)
      return unless (method_raw = raw)

      rendered = render_task_var_value(method_raw, vars_context, host.name)
      value = rendered.raw
      return unless value.nil? || (value.is_a?(String) && value.empty?)

      raise BecomeMethodError.new("Task failed: #{PluginManager::BECOME_METHOD_EMPTY}")
    end

    # `ansible_password`'s spellings, in ansible's own resolution order: the
    # `password` entry of MAGIC_VARIABLE_MAPPING, which keeps the first name
    # PRESENT in the task vars (even when the other spelling has a better
    # value). The ssh plugin's extra `ansible_ssh_password` option is
    # deliberately NOT here - PlayContext never reads it, so a broken
    # template there fails no task (live-verified vs 2.21.6).
    CONNECTION_PASSWORD_VAR_KEYS = ["ansible_ssh_pass", "ansible_password"]

    # ansible post-validates PlayContext for every task that gets past its
    # `when:` - the implicit Gathering Facts task included - strictly
    # templating the magic connection keywords. A connection password
    # whose own value is Jinja referencing a missing variable therefore
    # fails that task with "Error processing keyword 'password': '<var>'
    # is undefined" instead of connecting (issue #1419,
    # jedimt.authorized_keys' `ansible_password: "{{ vault_ansible_password }}"`
    # exported from vars/main.yml): krikri read the var raw and connected,
    # then died on the role's own later `with_items: "{{ vault_pubkeys }}"`.
    # The chain's inner Origin is the variable's defining site, which is
    # what var_origin_for resolves (play vars, role vars, -e, inventory).
    # Only `password` is checked here: it is the keyword the role
    # surfaced, and each further PlayContext keyword needs its own magic
    # var mapping and error name (see CONNECTION_PASSWORD_VAR_KEYS).
    private def check_task_connection_password(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Nil
      # ansible DELIBERATELY swallows a PlayContext undefined-variable
      # failure for a delegated task (TaskExecutor._execute_internal's
      # `context_validation_error` delegate_to carve-out: the delegate's
      # own cvars decide the connection later, so the origin host's
      # connection vars are irrelevant) - live-verified vs 2.21.6, a
      # delegated task with a broken ansible_password runs ok.
      return if task.delegate_to
      key = connection_password_var_key(vars_context)
      return unless key
      text = vars_context[key]?.try(&.as_s?)
      return unless text && connection_password_template?(text)
      begin
        substitutor.substitute(text, strict: true)
      rescue e : UndefinedVariableError
        raise ConnectionKeywordError.new("password", e.message || "", var_origin_error_context(var_origin_for(task, host, key)), e.blamed_name)
      end
    end

    private def connection_password_var_key(vars_context : Hash(String, JSON::Any)) : String?
      CONNECTION_PASSWORD_VAR_KEYS.each do |key|
        return key if vars_context.has_key?(key)
      end
      nil
    end

    # ansible's templar treats a value as a template only when it carries
    # a Jinja delimiter; a literal password must never be rendered (or
    # echoed) through the evaluator.
    private def connection_password_template?(text : String) : Bool
      template_marker?(text)
    end

    # The `Origin:` block for a variable's defining site, in the shape an
    # ErrorBlock source_context wants (no trailing newline). A layer with
    # no file position (an inventory line without a column, a runtime
    # value) yields nil rather than a mislabeled origin.
    private def var_origin_error_context(origin : VarOrigin?) : String?
      return nil unless origin.is_a?(FileVarOrigin)
      return nil unless File.file?(origin.path)
      # A column-0 origin is an inventory line, which real labels
      # line-only (`Origin: <file>:<line>`) with a full-line caret run.
      return line_origin_block(origin.path, origin.line).chomp if origin.column <= 0
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    # Python truthiness over a raw JSON var value - the gate ansible's
    # `if cvars.get(...)` applies before templating a connection/become
    # var: None, false, "", 0 and empty containers all skip the check.
    private def ansible_var_truthy?(raw : JSON::Any?) : Bool
      return false unless raw
      case value = raw.raw
      when Bool   then value
      when String then !value.empty?
      when Int    then value != 0
      when Float  then value != 0.0
      when Array  then !value.empty?
      when Hash   then !value.empty?
      else             true
      end
    end

    private def resolve_task_become_flag(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      render_task_remote_user(task, host, substitutor)
      if raw = substitutor.vars["ansible_become"]?
        decided = ansible_become_var_boolean(raw, substitutor)
        return decided unless decided.nil?
      end

      expr = task.become_kw.expr
      return task.become_kw.value? unless expr

      # Ansible converts the rendered keyword with the same strict boolean()
      # it applies to any bool keyword, so a templated name such as
      # `become: "{{ ansible_user_id }}"` fails the task instead of being
      # read as a condition (issue #143). The TEMPLATE itself is strict
      # too: ansible-core 2.19 fails the task on an undefined reference
      # inside a keyword before any boolean conversion happens ("Task
      # failed: Error processing keyword 'become': 'ansible_user_id' is
      # undefined", with gather_facts: false the var never becomes a
      # gathered fact) - the lenient render used to produce the
      # "undefined" sentinel and fail later with the wrong
      # could-not-convert wording (issue #159). The keyword template also
      # renders against the alias-free snapshot (see
      # become_keyword_vars_context): ansible fails
      # `become: "{{ ansible_ssh_user }}"` as undefined even with
      # ansible_user set (issue #420's matrix probe, live-verified vs
      # 2.19.11), while the old full-context render converted 'labros'
      # and reported the wrong could-not-convert wording.
      #
      # The render is registered as the fiber's templated param so a
      # top-level fact read inside an INLINE expression prints its
      # INJECT_FACTS_AS_VARS block Origin'd at that value token - real tags
      # the keyword's scalar and audits every read of its template, which
      # geerlingguy.homebrew's block-level
      # `become: "{{ (homebrew_user != ansible_user_id) | bool }}"` relies
      # on (issue #1845). Without the registration the read has no
      # placeable Origin here and the block vanishes.
      rendered = begin
        result = render_keyword_template(task, "become", expr, vars_context,
          site: true, alias_free: true, host: host, substitutor: substitutor)
        if ex = result.error
          raise TaskKeywordError.new("become", ex.message, blamed_name: ex.blamed_name) if ex.is_a?(UndefinedVariableError)
          raise ex
        end
        result.value
      end
      return resolve_inherited_become_flag(task, host, vars_context, substitutor) if rendered == Krikri::OMIT_SENTINEL
      decided = ansible_become_string_boolean(rendered)
      return decided unless decided.nil?
      # KeywordBooleanError (not a plain message) so the failure result
      # can render Ansible's own three-link chain with each link Origin'd
      # at its own source position - see become_conversion_failure_json.
      raise KeywordBooleanError.new("become", rendered)
    end

    # Real resets a become: template that resolved to omit back to the
    # inherited play/block/role value or the false default.
    private def resolve_inherited_become_flag(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      if expr = task.become_kw.inherited_expr
        result = render_keyword_template(task, "become", expr, vars_context,
          site: false, alias_free: true, host: host, substitutor: substitutor)
        if ex = result.error
          raise ex unless render_failure?(ex)
        elsif rendered = result.rendered
          if rendered != Krikri::OMIT_SENTINEL
            decided = ansible_become_string_boolean(rendered)
            return decided unless decided.nil?
          end
        end
      end
      task.become_kw.inherited_value?
    end

    # The effective become_user, with the same var-over-keyword origin
    # order the become plugin's options resolve under (ansible's config
    # manager: direct > vars > keyword): an `ansible_become_user` var in
    # the task's vars context outranks a task-level `become_user:`
    # keyword, which falls back to nil (the caller defaults to "root").
    private def resolve_task_become_user(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      render_task_remote_user(task, host, substitutor)
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_user", "ansible_become_user", task.become_kw.user, task.become_kw.inherited_user, site: true)
    end

    # The effective become_flags, with the same var-over-keyword origin
    # order resolve_task_become_user applies: an `ansible_become_flags`
    # var outranks a `become_flags:` keyword, nil when neither is set.
    # Ansible hands the resolved flags to the become plugin verbatim
    # (the sudo plugin appends them to its fixed `-H -S -n` set), so
    # only the resolution precedence is mirrored here - the flags text
    # is interpreted by the sudo wrappers that build the command.
    private def resolve_task_become_flags(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_flags", "ansible_become_flags", task.become_kw.flags, task.become_kw.inherited_flags, site: false)
    end

    # The effective become_method, with the same var-over-keyword origin
    # order resolve_task_become_flags applies: an `ansible_become_method`
    # var outranks a `become_method:` keyword, nil when neither is set
    # (ansible then uses its own `sudo` default). The name picks the
    # become PLUGIN whose command line krikri builds, so a role that asks
    # for `su` must not be escalated with sudo's flag grammar (issue
    # 2509: aalaesar.backup_nextcloud's `become_flags: -s /bin/sh`, valid
    # for su only, ran as `sudo -s /bin/sh -u www-data -- ...`).
    private def resolve_task_become_method(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_method", "ansible_become_method", task.become_kw.method, task.become_kw.inherited_method, site: false)
    end

    # The become_user/flags/method var-over-keyword ladder: the magic var
    # wins when it renders non-empty, otherwise the keyword is templated
    # strictly against the alias-free become context and an omit resets to
    # the inherited play/block/role value.
    private def resolve_become_string_keyword(task : Task, host : Host, vars_context : Hash(String, JSON::Any),
                                              substitutor : VarSubstitutor, keyword : String, var_name : String,
                                              raw : String?, inherited : String?, site : Bool) : String?
      if var_raw = vars_context[var_name]?
        if value = ansible_become_var_string(var_raw, substitutor)
          return value
        end
      end
      return nil unless raw
      # The become_user KEYWORD strict-fails on an undefined variable like
      # any other templated task keyword in ansible-core 2.19 ("Task
      # failed: Error processing keyword 'become_user': 'x' is undefined") - the
      # lenient substitution here used to render "undefined" and run
      # `sudo -u undefined` instead of failing the task (issue #31). The
      # ansible_become_user var path above stays lenient: that is a plain
      # variable, not keyword templating. The keyword template itself
      # renders against the alias-free snapshot (see
      # become_keyword_vars_context) - ansible-core 2.19 does not see the
      # `ansible_ssh_user` legacy alias here, direct or routed through a
      # role default (issue #420).
      result = render_keyword_template(task, keyword, raw, vars_context,
        site: site, alias_free: true, host: host, substitutor: substitutor)
      if ex = result.error
        raise TaskKeywordError.new(keyword, ex.message, blamed_name: ex.blamed_name) if ex.is_a?(UndefinedVariableError)
        raise ex
      end
      rendered = result.value
      rendered == Krikri::OMIT_SENTINEL ? render_inherited_become_string(task, host, vars_context, substitutor, keyword, inherited) : rendered
    end

    private def render_inherited_become_string(task : Task, host : Host, vars_context : Hash(String, JSON::Any),
                                               substitutor : VarSubstitutor, keyword : String, fallback : String?) : String?
      return nil unless fallback
      result = render_keyword_template(task, keyword, fallback, vars_context,
        site: false, alias_free: true, host: host, substitutor: substitutor)
      if ex = result.error
        raise ex unless render_failure?(ex)
        return fallback
      end
      rendered = result.value
      rendered == Krikri::OMIT_SENTINEL ? nil : rendered
    end

    # ansible boolean()'s accepted forms (convert_bool.BOOLEANS_TRUE /
    # BOOLEANS_FALSE), case-insensitive; nil for anything else so the
    # caller falls back to the keyword ladder instead of guessing.
    private def ansible_become_var_boolean(raw : JSON::Any, substitutor : VarSubstitutor) : Bool?
      value = raw.raw
      value = substitutor.substitute(value) if value.is_a?(String) && template_marker?(value)
      return value if value.is_a?(Bool)
      return value != 0 if value.is_a?(Int)
      return nil unless value.is_a?(String)
      ansible_become_string_boolean(value)
    end

    # The string forms of ansible's boolean() (case-insensitive, surrounding
    # whitespace ignored); nil for anything else, which callers turn into
    # their own failure rather than a guessed value.
    private def ansible_become_string_boolean(value : String) : Bool?
      case value.strip.downcase
      when "y", "yes", "on", "1", "true"  then true
      when "n", "no", "off", "0", "false" then false
      end
    end

    private def ansible_become_var_string(raw : JSON::Any, substitutor : VarSubstitutor) : String?
      value = raw.raw
      return nil unless value.is_a?(String)
      return nil if value.empty?
      rendered = substitutor.substitute(value)
      return nil if rendered.empty?
      rendered
    end
  end
end
