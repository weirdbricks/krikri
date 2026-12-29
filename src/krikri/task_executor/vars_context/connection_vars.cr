require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The value the ansible_connection magic var defaults to for THIS
    # (task, host): a literally-delegated task takes the DELEGATE host's
    # connection (Ansible's PlayContext.update_vars seeds it into the
    # task vars - see the injection site in #build_vars_context), with
    # the same never-inherit-the-origin rule every delegate dispatch
    # site applies: the delegate's own inventory ansible_connection
    # when it has one, the localhost spellings mean local, everything
    # else means ssh. A delegate name that resolves to no inventory
    # entry takes the same ssh fallback resolve_delegate_host uses for
    # its unresolvable delegate Host, so a `when:` on a delegated task
    # and the actual dispatch can never disagree about the connection.
    # Everything else keeps the origin default local_connection? has
    # always answered with.
    private def default_connection_for(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : String
      delegate_to = task.delegate_to
      return delegate_connection_from(delegate_to) if delegate_to && !delegate_to_templated?(delegate_to)
      # An explicit SSM alias is reported verbatim in play_context, never
      # flattened to "ssh" (play_context.remote_addr/connection drives
      # controller-side plugins).
      if raw = ConnectionTypes.ssm_name(host, vars_context)
        return raw
      end
      PluginManager.local_connection?(host, vars_context) ? "local" : "ssh"
    end

    # A delegate_to: whose value still carries template tags cannot name
    # a known host here - the name is only known after templating, on
    # the delegate-resolution sites that run per task/item afterwards.
    private def delegate_to_templated?(delegate_to : String) : Bool
      template_marker?(delegate_to)
    end

    private def delegate_connection_from(delegate_name : String) : String
      if (inventory = @inventory) && !(delegate = inventory.get_hosts(delegate_name)).empty?
        if conn = delegate.first.vars["ansible_connection"]?.try(&.as_s?)
          return conn
        end
        # An inventory-RESOLVED delegate without its own
        # ansible_connection is a plain ssh target even when its name is
        # a localhost spelling (issue #677 - real ansible-core treats an
        # inventory-defined localhost as a regular host; only the
        # implicit one is local). Note the implicit localhost carries
        # ansible_connection=local in its vars, so it is answered by the
        # branch above, never by the fallback below.
        return "ssh"
      end
      # Unresolvable delegate name: the same shape resolve_delegate_host
      # gives its fallback Host (implicit localhost is local, everything
      # else ssh), so a `when:` on the task and the dispatch agree.
      delegate_name == "localhost" || delegate_name == "127.0.0.1" ? "local" : "ssh"
    end

    # The inventory entry a LITERAL delegate_to: names, or nil when no
    # entry matches it (real hands those a bare Host, whose own delegated
    # vars carry only their name as the address).
    private def literal_delegate_host(delegate_name : String) : Host?
      inventory = @inventory
      return nil unless inventory
      resolved = inventory.get_hosts(delegate_name)
      return resolved.first unless resolved.empty?
      # Real's implicit localhost answers every C.LOCALHOST alias
      # (localhost, 127.0.0.1, ::1) with the same Host - carrying
      # ansible_connection=local and its own interpreter - so a delegated
      # task to any of them sees those host vars at the lowest variable
      # tier (a task/play ansible_connection var still outranks them).
      if delegate_name == "127.0.0.1" || delegate_name == "::1"
        aliased = inventory.get_hosts("localhost")
        return aliased.first unless aliased.empty?
      end
      nil
    end

    # The delegate's connection details as ansible resolves them for a
    # delegated task: the delegate's own ssh/host/port/user/private-key
    # vars (legacy `ansible_ssh_*` spelling first, the order real's
    # MAGIC_VARIABLE_MAPPING checks), the delegate's name when it defines
    # no address, and its source play-context private key when it defines
    # none. port/user stay nil when nothing supplies them (real's
    # DEFAULT_REMOTE_PORT has no default and an absent remote_user stays
    # unset) - see the seeding site in #build_vars_context.
    private def delegated_connection_values(delegate : Host?, delegate_name : String) : NamedTuple(host: String, port: JSON::Any?, user: JSON::Any?, private_key: JSON::Any?)
      addr = delegate_connection_var(delegate, "ansible_ssh_host").try(&.as_s?) ||
             delegate_connection_var(delegate, "ansible_host").try(&.as_s?)
      port = delegate_connection_var(delegate, "ansible_ssh_port") || delegate_connection_var(delegate, "ansible_port")
      user = delegate_connection_var(delegate, "ansible_ssh_user") || delegate_connection_var(delegate, "ansible_user")
      key = delegate_connection_var(delegate, "ansible_ssh_private_key_file") || delegate_connection_var(delegate, "ansible_private_key_file")
      key ||= ConnectionSettings.configured_private_key_file.try { |path| JSON::Any.new(path) }
      {host: addr || delegate_name, port: port, user: user, private_key: key}
    end

    # Play vars outrank a host's inventory vars and apply to the DELEGATE
    # too - real builds the delegated vars with the play in hand
    # (get_vars(play, host=delegate, ...)), so a play-level
    # `vars: {ansible_host: ...}` names the delegate's address.
    private def delegate_connection_var(delegate : Host?, key : String) : JSON::Any?
      @play_vars[key]? || delegate.try(&.vars[key]?)
    end

    # PlayContext.update_vars' seeding for a delegated task - see the call
    # site comment in #build_vars_context. Both spellings of every
    # connection var get the delegate's value, and only where the origin
    # has not defined that exact name already (real's update_vars checks
    # each variable name separately, so a task that pins only the legacy
    # `ansible_ssh_user` keeps it while the canonical spelling still
    # takes the delegate's).
    private def seed_delegated_connection_vars(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      delegate_name = task.delegate_to
      return unless delegate_name && !delegate_name.empty? && !delegate_to_templated?(delegate_name)
      seed_delegated_connection_vars(delegate_name, vars_context) { |key| vars_context.has_key?(key) }
    end

    # The same fill, with the caller deciding what counts as the origin
    # already carrying a name. A templated delegate is resolved after
    # every variable layer merged, where this method's own magic fallbacks
    # (the inventory-name ansible_host, the synthesized legacy aliases,
    # the connection default) are already present in the context but are
    # NOT origin definitions - real's fill only skips a name the origin's
    # own task vars carry (issue #1304).
    private def seed_delegated_connection_vars(delegate_name : String, vars_context : Hash(String, JSON::Any), &origin_defines : String -> Bool) : Nil
      conn = delegated_connection_values(literal_delegate_host(delegate_name), delegate_name)
      {"ansible_ssh_host", "ansible_host"}.each do |key|
        vars_context[key] = JSON::Any.new(conn[:host]) unless origin_defines.call(key)
      end
      if port = conn[:port]
        {"ansible_ssh_port", "ansible_port"}.each do |key|
          vars_context[key] = port unless origin_defines.call(key)
        end
      end
      if user = conn[:user]
        {"ansible_ssh_user", "ansible_user"}.each do |key|
          vars_context[key] = user unless origin_defines.call(key)
        end
      end
      if key = conn[:private_key]
        {"ansible_ssh_private_key_file", "ansible_private_key_file"}.each do |name|
          vars_context[name] = key unless origin_defines.call(name)
        end
      end
      # ansible_connection is seeded by #default_connection_for (the same
      # fill-if-absent rule), and an origin's explicit value outranks the
      # delegate's exactly as update_vars leaves it.
    end

    # Whether the ORIGIN host's own variable layers define *key*. Only
    # those count: ansible's delegated fill (PlayContext.update_vars)
    # skips a name present in the origin's final task vars, while the
    # magic values #build_vars_context injects itself (ansible_host
    # defaulting to the inventory name, the synthesized legacy aliases,
    # the connection fallback) are exactly what a delegated task must see
    # replaced by the delegate's - live-verified vs 2.21.6 (issue #1304:
    # an origin ansible_host survives, its ansible_ssh_host/ansible_user/
    # ansible_port do not). A task `connection:` keyword also counts for
    # ansible_connection: it is that task's own explicit choice.
    private def origin_defines_connection_var?(task : Task, host : Host, key : String) : Bool
      return true if key == "ansible_connection" && task.connection
      var_layer_defines?(task, host, key)
    end

    # Whether a real VARIABLE layer defines *key* on *host* - the same
    # layers ansible's VariableManager.get_vars() merges, and nothing
    # else. A play/task keyword (connection:/remote_user:) and the
    # connection defaults are PlayContext state, not variables, which is
    # why they do not count here: real's `vars` snapshot is finished
    # before PlayContext.update_vars() copies them into the task vars
    # (issue #2290).
    private def var_layer_defines?(task : Task, host : Host, key : String) : Bool
      return true if @play_vars.has_key?(key)
      # -c's value lives in host.vars but is a connection DEFAULT, not a
      # variable (see Host#connection_from_cli).
      unless key == "ansible_connection" && host.connection_from_cli?
        return true if host.vars.has_key?(key)
      end
      return true if @registered_vars[host.name]?.try(&.has_key?(key)) || @facts[host.name]?.try(&.has_key?(key))
      return true if @set_facts[host.name]?.try(&.has_key?(key))
      return true if @included_vars[host.name]?.try(&.has_key?(key))
      return true if @all_role_defaults.has_key?(key) || @all_role_vars.has_key?(key) || @dyn_public_defaults.has_key?(key) || @dyn_public_vars.has_key?(key)
      return true if task.role_defaults.try(&.has_key?(key)) || task.role_vars.try(&.has_key?(key))
      return true if task.vars.has_key?(key) || @extra_vars.has_key?(key)
      return false if @vars_files.empty?
      load_vars_files(host, task).has_key?(key)
    end

    # ansible_delegated_vars plus PlayContext.update_vars' connection
    # magic for *delegate_name*, applied to a task vars context whose
    # delegate has just been named. Shared by the build-time resolution
    # of a templated delegate_to: and the per-item re-resolution of one
    # that templates from the loop variable (issue #1304).
    private def apply_delegated_task_vars(task : Task, host : Host, delegate_name : String, vars_context : Hash(String, JSON::Any)) : Nil
      return if delegate_name.empty?
      delegate = literal_delegate_host(delegate_name)
      vars_context["ansible_delegated_vars"] = JSON::Any.new({
        delegate_name => JSON::Any.new(delegated_vars_for(task, host, delegate, delegate_name)),
      })
      seed_delegated_connection_vars(delegate_name, vars_context) { |key| origin_defines_connection_var?(task, host, key) }
      unless origin_defines_connection_var?(task, host, "ansible_connection")
        vars_context["ansible_connection"] = JSON::Any.new(delegate_connection_from(delegate_name))
      end
    end

    # The connection plugin a delegated task's DISPATCH uses. Real's
    # TaskExecutor._execute_internal picks it from cvars (the delegate's
    # get_vars(play, host=delegate, task)) when that defines
    # ansible_connection, else from the task's inherited `connection:`
    # keyword (task > block > play, whose default is -c), else ssh. The
    # origin host's own inventory ansible_connection is NOT in the
    # delegate's vars and so never applies - while a play/task/extra var
    # or the delegate's own inventory var does (issue #3590).
    private def delegated_dispatch_connection(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any)) : String
      delegate = literal_delegate_host(exec_host.name)
      delegated = delegated_vars_for(task, host, delegate, exec_host.name)
      if raw = delegated["ansible_connection"]?
        if text = raw.as_s?
          unless text.empty?
            return render_delegated_connection_value(text, delegated, host)
          end
        end
      end
      if keyword = delegated_connection_keyword(task, host, vars_context)
        return keyword
      end
      if cli = RunOptions.connection_override
        return cli
      end
      if host.connection_from_cli? && (value = host.vars["ansible_connection"]?.try(&.as_s?))
        return value
      end
      if exec_host.connection_from_cli? && (value = exec_host.vars["ansible_connection"]?.try(&.as_s?))
        return value
      end
      "ssh"
    end

    private def render_delegated_connection_value(text : String, delegated : Hash(String, JSON::Any), host : Host) : String
      return text unless template_marker?(text)
      begin
        VarSubstitutor.new(vars: delegated, host_name: host.name).substitute(text)
      rescue
        text
      end
    end

    # The connection: keyword a delegated task inherits from its own task,
    # enclosing block or play (the CLI default is handled after this by
    # #delegated_dispatch_connection). Real post-validates task.connection
    # against the origin task vars, so a template renders in that context;
    # a keyword that templates to omit falls back to the inherited one.
    private def delegated_connection_keyword(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : String?
      own = task.connection
      if own && !omitted_keyword?(own, vars_context)
        return render_delegated_connection_value(own, vars_context, host)
      end
      return nil unless inherited = task.block_connection || @connection
      source = if template_marker?(inherited) && (own || omitted_keyword?(inherited, vars_context))
                 "{% raw %}#{inherited}{% endraw %}"
               else
                 inherited
               end
      render_delegated_connection_value(source, vars_context, host)
    end

    # A templated delegate_to: names its host only once the task's whole
    # variable set exists, which is why real's _calculate_delegate_to runs
    # against the finalized task vars. Resolving it at the end of
    # build_vars_context lets exactly those vars name it, and hands the
    # delegate's ansible_delegated_vars/connection magic to every later
    # template (args, when:, failed_when:) the way a literal delegate_to:
    # already does (issue #1304).
    private def apply_templated_delegate_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      delegate_to = task.delegate_to
      return unless delegate_to && delegate_to_templated?(delegate_to)
      # A name that cannot be templated yet (a looped delegate_to:
      # referencing the not-yet-bound loop variable) keeps the origin
      # fallbacks; the per-item re-resolution applies the real one. The
      # lenient render answers that "not yet" as the unresolved sentinel
      # "undefined", which must NOT be filled in as if it named a host:
      # ansible never calculates a delegate for a name it cannot template,
      # while filling it here stamped `ansible_ssh_host: undefined` into the
      # task's own context (the origin rarely defines the legacy spelling),
      # and ConnectionSettings.resolve prefers that spelling - so a looped
      # handler delegating to "{{ item }}" dialled the literal host
      # "undefined" (alvistack.podman's "podman | systemctl restart
      # podman.service", issue #2241). A regular looped task escapes it only
      # because its own per-item re-resolution overwrites the value.
      delegate_name = begin
        VarSubstitutor.new(vars: vars_context, host_name: host.name).substitute(delegate_to)
      rescue ex
        raise ex unless render_failure?(ex)
        nil
      end
      return unless delegate_name && !delegate_name.empty? && delegate_name != LENIENT_UNDEFINED_SENTINEL
      apply_delegated_task_vars(task, host, delegate_name, vars_context)
    end

    # VariableManager.get_delegated_vars_and_hostname()'s dict for one
    # delegate: real answers with
    # get_vars(play, host=delegated_host, task, include_hostvars=True) and
    # then stamps the ORIGIN's inventory_hostname over the delegate's own -
    # the dispatched module still runs for the play host (vars/manager.py,
    # live-verified 2.21.6). Building that as "the delegate's own variables
    # plus a couple of magic keys" made every play-level magic var
    # (ansible_play_hosts/ansible_play_name/ansible_run_tags/environment/
    # ansible_version/...) and the play's own vars missing from the set,
    # which is what krikri-playbook-generator's `debug:
    # var=ansible_delegated_vars` probe reported (issue #2660). So the
    # layers are merged here and the magic set then comes from the same
    # apply_host_magic_vars/#apply_vars_snapshot assembly a normal host's
    # scope uses, run for the DELEGATE.
    #
    # PlayContext.set_task_and_variable_override() then mutates this very
    # dict in place with ansible_host/ansible_port/ansible_user (each only
    # where the delegate's own vars define no spelling of it), which is why
    # those three are filled AFTER the `vars` snapshot below: real's
    # snapshot predates the mutation too, so a nested `vars` in the printed
    # set carries no ansible_host for a delegate that never defined one.
    private def delegated_vars_for(task : Task, host : Host, delegate : Host?, delegate_name : String) : Hash(String, JSON::Any)
      # Cached per (origin, delegate, task, generation) like the base
      # contexts (issue #3299): this used to rebuild the delegate's whole
      # variable set - layers, magic assembly, snapshot - for every
      # delegated task on every host. A dup is returned (see the ivar
      # comment): real mutates this dict in place afterwards, and callers
      # embed it under `ansible_delegated_vars`.
      cache_key = "#{host.name}\u0000#{delegate_name}\u0000#{task.object_id}\u0000#{@hv_generation}"
      cache = (@delegated_vars_cache ||= Hash(String, Hash(String, JSON::Any)).new)
      if cached = cache[cache_key]?
        return cached.dup
      end
      assembled = delegated_vars_assemble(task, host, delegate, delegate_name)
      cache.clear
      cache[cache_key] = assembled
      assembled.dup
    end

    private def delegated_vars_assemble(task : Task, host : Host, delegate : Host?, delegate_name : String) : Hash(String, JSON::Any)
      # Not the cached base contexts: those index per-PLAY-host stores with
      # `[]`, and a delegate need not be a host of this play (the
      # cross-group `delegate_to: other_group_host` idiom) - the stores are
      # looked up optionally here. A name the inventory does not know gets
      # the same bare Host real constructs for it (no vars, no groups).
      delegate_host = delegate || Host.new(delegate_name)
      delegated = delegated_base_vars_for(task, delegate_host, delegate)
      apply_host_magic_vars(delegated, task, delegate_host, connection_default: false, task_job_vars: false)
      apply_vars_snapshot(delegated, task, delegate_host)
      # The dump carries the inventory-only hostvars view, exactly like the
      # `vars` snapshot (see #inventory_hostvars_view).
      if (hostvars_value = delegated["hostvars"]?)
        delegated["hostvars"] = inventory_hostvars_view(hostvars_value)
      end
      unless delegate
        # A delegate the inventory does not know: real's bare Host has no
        # groups, so its group_names magic is an empty list - the magic
        # assembly above only fills group_names when an inventory exists.
        delegated["group_names"] ||= JSON::Any.new([] of JSON::Any)
      end
      delegated["inventory_hostname"] = JSON::Any.new(host.name)
      # The same override's address rule: ansible_host falls back to the
      # delegate's NAME only where the delegate defines no address in either
      # spelling, so a legacy ansible_ssh_host alone leaves it undefined -
      # the magic assembly always fills ansible_host for the host it runs for.
      if delegated.has_key?("ansible_ssh_host") && !var_layer_defines?(task, delegate_host, "ansible_host")
        delegated.delete("ansible_host")
      end
      unless delegated.has_key?("ansible_ssh_port") || delegated.has_key?("ansible_port")
        delegated["ansible_port"] = JSON::Any.new(nil)
      end
      unless delegated.has_key?("ansible_ssh_user") || delegated.has_key?("ansible_user")
        user = task.remote_user || @remote_user
        delegated["ansible_user"] = user ? JSON::Any.new(user) : JSON::Any.new(nil)
      end
      delegated
    end

    # The variable LAYERS of real's get_vars(play, host=delegate, task) for
    # one delegate - everything below the magic set, in real's own
    # precedence order (role defaults, the delegate's inventory vars and
    # facts, play vars and vars_files, role vars, task vars, include_vars,
    # set_fact/register, extra vars). Same tiers and same order as
    # build_vars_context merges them for the play host; only where a value
    # comes from is per-host (the delegate's inventory entry, facts,
    # include_vars and registered/set_fact stores).
    private def delegated_base_vars_for(task : Task, delegate_host : Host, delegate : Host?) : Hash(String, JSON::Any)
      delegated = Hash(String, JSON::Any).new(initial_capacity: 128)
      # Role defaults are the lowest tier and fill only - this task's own
      # role ahead of the play-wide layer, the order #build_vars_context
      # uses so another role's default never beats this role's own.
      if defaults = task.role_defaults
        defaults.each { |key, value| delegated[key] ||= value }
      end
      @all_role_defaults.each { |key, value| delegated[key] ||= value } unless @all_role_defaults.empty?
      @dyn_public_defaults.each { |key, value| delegated[key] ||= value } unless @dyn_public_defaults.empty?
      if delegate
        delegate.vars.each do |key, value|
          # -c's value lives in host.vars as a connection DEFAULT, not the
          # host's own variable; real's delegate get_vars() does not carry
          # it (ansible_delegated_vars[delegate] has no ansible_connection
          # under -c local unless the delegate itself defines one).
          next if key == "ansible_connection" && delegate.connection_from_cli?
          delegated[key] = value
        end
        # Identity vars live at host-vars tier (beat inventory vars, lose
        # to facts/play/task/extra merged below).
        apply_host_identity_layer(delegated, delegate_host)
        # Facts overwrite inventory host vars (real merges the fact cache
        # after host vars and before play vars).
        set_fact_keys = @set_facts[delegate.name]?
        @facts[delegate.name]?.try do |facts|
          facts.each do |key, value|
            # ansible's clean_facts -> strip_internal_keys: `_ansible_*`
            # module internals (the gather marker above all) never reach
            # the top-level delegated vars; the nested `ansible_facts`
            # dict keeps them.
            next if key.starts_with?("_ansible_")
            next if set_fact_keys.try(&.has_key?(key))
            delegated[key] = value
          end
        end
      else
        apply_host_identity_layer(delegated, delegate_host)
      end
      @play_vars.each { |key, value| delegated[key] = value }
      unless @vars_files.empty?
        load_vars_files(delegate_host, task).each { |key, value| delegated[key] = value }
      end
      unless @all_role_vars.empty?
        @all_role_vars.each { |key, value| delegated[key] = value }
      end
      unless @dyn_public_vars.empty?
        @dyn_public_vars.each { |key, value| delegated[key] = value }
      end
      if role_vars = task.role_vars
        role_vars.each { |key, value| delegated[key] = value }
      end
      task.vars.each { |key, value| delegated[key] = value }
      if delegate
        # include_vars then set_fact/register (real get_vars order).
        @included_vars[delegate.name]?.try(&.each { |key, value| delegated[key] = value })
        @registered_vars[delegate.name]?.try(&.each { |key, value| delegated[key] = value })
        @set_facts[delegate.name]?.try(&.each { |key, value| delegated[key] = value })
      end
      task.role_params.try(&.each { |key, value| delegated[key] = value })
      task.include_params.try(&.each { |key, value| delegated[key] = value })
      task.statement_vars.try(&.each { |key, value| delegated[key] = value })
      @extra_vars.each { |key, value| delegated[key] = value }
      delegated
    end

    # Names whose current value came from EXECUTION (register:, set_fact:,
    # gathered facts) for *host* - see VarSubstitutor.set_resolved_var_names.
    # A fact name the author overrides with a different value in
    # *vars_context* is author data again and stays re-renderable.
    private def resolved_var_names_for(host : Host, registered : Hash(String, JSON::Any), vars_context : Hash(String, JSON::Any)) : Set(String)
      resolved_names = Set(String).new(registered.keys)
      @set_facts[host.name]?.try(&.each_key { |key| resolved_names.add(key) })
      set_fact_keys = @set_facts[host.name]?
      @facts[host.name].each do |key, value|
        next if set_fact_keys.try(&.has_key?(key))
        next if registered.has_key?(key)
        next if (ctx_val = vars_context[key]?) && ctx_val != value
        resolved_names.add(key)
      end
      resolved_names.add("ansible_facts") unless @facts[host.name].empty?
      resolved_names
    end

    # The template expression *source* is a direct data reference if it is
    # either exactly one `{{ ... }}` span with no author literal text
    # around it, or contains no template markers at all and is an
    # identifier-led expression. Anything else - a literal list element
    # like `"{{ ansible_os_family }}.yml"` (literal `.yml` around the span),
    # a multi-span string, a `{%`-block form - carries AUTHOR template text
    # and is never a taint source. Returns the expression text to scan for
    # referenced identifiers, or nil.
    private def direct_reference_expression(source : String) : String?
      stripped = source.strip
      return nil unless VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
      return nil if stripped.includes?("{%") || stripped.includes?("{#")
      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.empty? || inner.includes?("{{") || inner.includes?("}}")
      inner
    end

    # Ansible's variable manager treats `ansible_ssh_user`/
    # `ansible_ssh_host`/`ansible_ssh_port` as deprecated-but-still-
    # honored aliases of `ansible_user`/`ansible_host`/`ansible_port` -
    # but only in the FINAL task-argument templating context. Loop-source
    # resolution (and the loop items it recursively renders) sees an
    # earlier vars snapshot where the synthesis never happened, so
    # `loop: ["{{ ansible_ssh_user }}"]` - or a role default like
    # f500.bashrc's own `bashrc_users: ["{{ ansible_ssh_user }}"]`
    # (round900321) later fed to `with_items:` - hard-fails with
    # "'ansible_ssh_user' is undefined" on ansible-playbook, while
    # the same reference in a plain task arg (or a `when:`, or a role
    # default reached through task-arg templating - round168's
    # geerlingguy.phergie `phergie_user: "{{ ansible_ssh_user }}"`
    # default feeding `file: {owner: "{{ phergie_user }}"}`) resolves
    # fine. Live-verified all four shapes against ansible-playbook
    # this session. This engine used to synthesize the aliases inside the
    # cached baseA layer, making them visible to EVERYTHING - which
    # resolved f500.bashrc's defaults the way phergie's resolve, where
    # Ansible fails them. Synthesized with `||=` in both directions,
    # so an inventory line that already sets the legacy spelling
    # explicitly still wins and stays a REAL variable - visible in loop
    # sources too, exactly as Ansible treats an explicitly-set var.
    private def synthesize_legacy_ssh_aliases(vars_context : Hash(String, JSON::Any)) : Nil
      if user = vars_context["ansible_user"]?
        vars_context["ansible_ssh_user"] ||= user
      elsif ssh_user = vars_context["ansible_ssh_user"]?
        vars_context["ansible_user"] ||= ssh_user
      end
      if host_val = vars_context["ansible_host"]?
        vars_context["ansible_ssh_host"] ||= host_val
      elsif ssh_host = vars_context["ansible_ssh_host"]?
        vars_context["ansible_host"] ||= ssh_host
      end
      if port = vars_context["ansible_port"]?
        vars_context["ansible_ssh_port"] ||= port
      elsif ssh_port = vars_context["ansible_ssh_port"]?
        vars_context["ansible_port"] ||= ssh_port
      end
    end
  end
end
