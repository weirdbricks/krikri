require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The ansible.cfg real would resolve for this run, as the
    # ansible_config_file magic var reports it, or null when there is none.
    # real's search order (lib/ansible/config/manager.py's
    # find_ini_config_file): $ANSIBLE_CONFIG, ./ansible.cfg,
    # ~/.ansible.cfg, /etc/ansible/ansible.cfg. krikri parses no INI, so
    # this only pins the PATH real would print; a config that exists but
    # whose settings krikri ignores is still what real reports here.
    private def ansible_config_file_magic_var : JSON::Any
      if cached = @ansible_config_file_magic_var
        return cached
      end
      resolved = if configured = ENV["ANSIBLE_CONFIG"]?.presence
                   JSON::Any.new(File.expand_path(configured))
                 else
                   candidates = [File.join(Dir.current, "ansible.cfg")]
                   if home = ENV["HOME"]?.presence
                     candidates << File.join(home, ".ansible.cfg")
                   end
                   candidates << "/etc/ansible/ansible.cfg"
                   if found = candidates.find { |candidate| File.exists?(candidate) }
                     JSON::Any.new(File.expand_path(found))
                   else
                     JSON::Any.new(nil)
                   end
                 end
      @ansible_config_file_magic_var = resolved
    end

    # The play's own `roles:`/import_role: role names, in play order - what
    # real reports as ansible_play_role_names/role_names. A task a dynamic
    # include_role pulled in is NOT one of them (role_invocation_id is set
    # only for those).
    private def play_role_names : Array(String)
      @play_role_names ||= begin
        names = [] of String
        seen = Set(String).new
        collect_play_role_names(@tasks, names, seen)
        collect_play_role_names(@handlers, names, seen)
        names
      end
    end

    # *seen* is the membership set for *names*: the old `names.includes?`
    # made role collection O(n^2) in the number of distinct role names
    # (issue #3299). Order is unchanged - first sighting wins, as before.
    private def collect_play_role_names(tasks : Array(Task), names : Array(String), seen : Set(String)) : Nil
      tasks.each do |task|
        if (role_name = task.role_name) && task.role_invocation_id.nil? &&
           task.role_parent_names.try(&.empty?) != false
          if seen.add?(role_name)
            names << role_name
          end
        end
        task.block_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
        task.rescue_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
        task.always_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
      end
    end

    # Real's role_uuid magic var, formatted exactly like get_unique_id():
    # the node MAC, one random per-process hex pair and a per-role counter.
    # Only the tail can ever match (the random part differs between two real
    # runs too), but the key has to exist in a `vars` dump (issue #2290).
    private def role_uuid_for(role_name : String) : String
      uuids = (@role_uuids ||= {} of String => String)
      if cached = uuids[role_name]?
        return cached
      end
      random = (@role_uuid_random ||= Random::Secure.hex(4))
      mac = node_mac_hex
      value = "#{mac[0, 8]}-#{mac[8, 4]}-#{random[0, 4]}-#{random[4, 4]}-#{uuids.size.to_s(16).rjust(12, '0')}"
      uuids[role_name] = value
      value
    end

    # Python's uuid.getnode(): the first unicast interface MAC as 12 hex
    # characters.
    private def node_mac_hex : String
      @node_mac ||= begin
        macs = begin
          Dir.children("/sys/class/net").sort.compact_map do |iface|
            File.read("/sys/class/net/#{iface}/address").strip
          end
        rescue File::Error | ArgumentError
          [] of String
        end
        first = macs.find { |mac| mac != "00:00:00:00:00:00" } || "000000000000"
        first.delete(':')
      end
    end

    # The directory of the file the task lives in - Ansible's
    # `dirname(task.get_path())`, the last entry of the search stack.
    # Role-file tasks have no source_file stamp (role_loader passes
    # none), so fall back to the including task file's directory and
    # then the role's own tasks/ directory - Ansible's task dir for a
    # role's main.yml tasks.
    private def needle_task_file_dir(task : Task) : String?
      if file = task.source_file
        return File.dirname(file)
      end
      if dir = task.include_file_dir
        return dir
      end
      if role = task.role_path
        return File.join(role, "tasks")
      end
      nil
    end

    # playbook_dir / inventory_dir / inventory_file - Ansible's path
    # magic vars. playbook_dir and a file/directory-backed inventory's two
    # paths are ABSOLUTE regardless of how they were spelled on the
    # command line (verified against ansible-core 2.19.4 with a relative
    # playbook and a relative inventory run from a third directory). A
    # `-i web1,web2,` host-list keeps its string verbatim as
    # inventory_file and has no inventory_dir (live-verified vs 2.21.6).
    # Roles use `playbook_dir` to reach files relative to the playbook
    # rather than the working directory; without it, `{{ playbook_dir }}`
    # failed outright here ("'playbook_dir' is undefined") under strict
    # module-arg templating.
    #
    # With no inventory, `inventory_dir`/`inventory_file` are left
    # UNDEFINED rather than set to empty strings - also verified against
    # Ansible - so a role's `inventory_file is defined` guard reads
    # the same here.
    #
    # Which values a host gets is PER HOST, not per run: real's
    # InventoryData.add_host writes inventory_file/inventory_dir onto the
    # host as ordinary vars when it is first added, from the source being
    # parsed at that moment (inventory/data.py, "set to 'first source' in
    # which host was encountered"). Two hosts from different `-i` sources
    # therefore report their own source (issue #2792). Host#inventory_source
    # carries that declaring source through the parse and merge; the
    # `-i` path is only the fallback for a host that has none (an
    # `add_host:` creation, a synthesized delegate, the ad-hoc CLI's
    # synthetic host). This engine's inventory loader still defaults to
    # `inventory.ini` instead of Ansible's implicit localhost when `-i`
    # is omitted, a separate pre-existing loader gap.
    private def apply_path_magic_vars(vars_context : Hash(String, JSON::Any), host : Host) : Nil
      vars_context["playbook_dir"] = JSON::Any.new(File.expand_path(@playbook_dir))

      # A value an inventory layer defines itself (a host_vars file
      # setting inventory_file, say) wins over the declaring source here
      # exactly as it wins in real, where add_host's value is an ordinary
      # var the later vars-plugin layers overwrite.
      file_set = vars_context.has_key?("inventory_file")
      dir_set = vars_context.has_key?("inventory_dir")

      # The implicit localhost has no inventory source at all - real's
      # inventory_file/inventory_dir are undefined for it, and the run's
      # fallback -i path (including a nonexistent default inventory.ini)
      # must not be stamped onto it.
      return if implicit_localhost?(host)

      if source = host.inventory_source
        vars_context["inventory_file"] = JSON::Any.new(source) unless file_set
        # ansible's basedir(): a directory source is its own dir, a file
        # source yields its parent, and a host-list string has no file to
        # derive one from - to_text(None) turns that into the literal
        # string "None" (live-verified vs 2.21.6).
        inventory_dir = if File.directory?(source)
                          source
                        elsif File.file?(source)
                          File.dirname(source)
                        else
                          "None"
                        end
        vars_context["inventory_dir"] = JSON::Any.new(inventory_dir) unless dir_set
        return
      end

      # No per-host source: fall back to the run's `-i` path. That
      # fallback is host-independent, so its stat/dir answers are
      # computed once per run (issue #3299) instead of re-statting -
      # and, for a directory inventory, re-listing - the path per host
      # per task.
      fallback = @inventory_path_magic ||= begin
        resolved = Hash(String, JSON::Any).new
        if path = @inventory_path
          absolute = File.expand_path(path)
          # Only a source that actually exists is a real inventory source;
          # with no -i krikri's default "inventory.ini" spellings are
          # placeholders and real leaves inventory_file/dir undefined.
          if File.directory?(absolute)
            resolved["inventory_dir"] = JSON::Any.new(absolute)
            sources = Dir.children(absolute).map { |child| File.join(absolute, child) }.select { |child| File.file?(child) }
            resolved["inventory_file"] = JSON::Any.new(sources.first) if sources.size == 1
          elsif File.file?(absolute)
            resolved["inventory_dir"] = JSON::Any.new(File.dirname(absolute))
            resolved["inventory_file"] = JSON::Any.new(absolute)
          end
        end
        resolved
      end
      vars_context["inventory_dir"] = fallback["inventory_dir"] if fallback.has_key?("inventory_dir") && !dir_set
      vars_context["inventory_file"] = fallback["inventory_file"] if fallback.has_key?("inventory_file") && !file_set
    end

    # The run-option-backed magic variables shared by the task scope and a
    # hostvars entry (see #apply_host_magic_vars / #enrich_hostvars_entry).
    private def run_option_magic_vars : Hash(String, JSON::Any)
      run_tags = Krikri::RunOptions.run_tags
      {
        "ansible_version"           => ANSIBLE_VERSION_MAGIC_VAR,
        "ansible_check_mode"        => JSON::Any.new(@check_mode),
        "ansible_diff_mode"         => JSON::Any.new(@diff_mode),
        "ansible_verbosity"         => JSON::Any.new(@verbosity.to_i64),
        "ansible_inventory_sources" => JSON::Any.new(Krikri::RunOptions.inventory_sources.map { |source| JSON::Any.new(source) }),
        "ansible_run_tags"          => JSON::Any.new((run_tags.empty? ? ["all"] : run_tags).map { |tag| JSON::Any.new(tag) }),
        "ansible_skip_tags"         => JSON::Any.new(Krikri::RunOptions.skip_tags.map { |tag| JSON::Any.new(tag) }),
        "ansible_forks"             => JSON::Any.new((Krikri::RunOptions.forks || DEFAULT_FORKS).to_i64),
      }
    end

    # The magic variables of one task's variable scope for *host*: real's
    # VariableManager._get_magic_variables() plus the `environment` /
    # `vars` special cases get_vars() layers on top. One assembly because a
    # delegated task's ansible_delegated_vars is the SAME set built for
    # another host - real calls
    # get_vars(play, host=delegate, task, include_hostvars=True) there
    # (vars/manager.py get_delegated_vars_and_hostname) - so hand-listing a
    # subset of these keys diverged on every play-level magic var and the
    # play's vars (issue #2660).
    #
    # `connection_default` and `task_job_vars` are false only for that
    # delegate assembly, because real contributes neither from get_vars():
    # ansible_search_path is a TaskExecutor job var and
    # ansible_parent_role_names comes from role_include.py, both merged into
    # the ORIGIN's task vars after its delegate's set exists, and
    # ansible_connection's play/`smart` default is PlayContext.update_vars -
    # also later - so a delegate's set carries ansible_connection only where
    # a variable layer defines it.
    private def apply_host_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, connection_default : Bool = true, task_job_vars : Bool = true) : Nil
      # Magic variables belong in vars_context itself, not only in the
      # copy VarSubstitutor makes. Bare conditions - `when:`,
      # `until:`, `changed_when:`, `failed_when:`, and `assert:`'s
      # `that:` (which is evaluated inside the plugin, against the "vars"
      # this context is serialized into) - are evaluated directly against
      # vars_context and never saw them, so `when: inventory_hostname ==
      # "web1"` silently skipped every task while
      # `when: "{{ inventory_hostname }} == web1"` worked.
      #
      # Applied after facts (build_vars_context merges base_context_b_for -
      # included_vars + facts - immediately before calling this), with the
      # same precedence rules VarSubstitutor#ensure_magic_vars! uses. These
      # magic keys stay uncached and are applied directly - see
      # base_context_b_for's own comment for why.
      apply_identity_magic_vars(vars_context, task, host, task_job_vars)

      apply_run_option_magic_vars(vars_context, task, host, connection_default, task_job_vars)

      # The play `connection:` keyword and the smart->ssh default below are
      # PlayContext state, which a delegate's set predates - see this
      # method's own header for connection_default.
      return unless connection_default

      # ansible_connection - Ansible always resolves this magic var
      # (defaults "smart", which itself resolves to "ssh" for a remote
      # host, "local" for the controller) even when nothing sets it
      # explicitly (verified against ansible-playbook: `{{
      # ansible_connection }}` renders "ssh" on a bare inventory entry
      # with no ansible_connection= at all). Previously left entirely
      # undefined unless inventory/task explicitly set it, so a role's
      # own `when: ansible_connection not in [...]` (buluma.selinux's
      # block-level guard against running inside a container) hard-
      # failed with "'ansible_connection' is undefined" instead of
      # evaluating true, on every plain SSH host. `||=` so an explicit
      # inventory-set value (already merged into vars_context via
      # base_context_b_for) or a prior magic-var write is never
      # clobbered; the task's own `connection:` keyword in
      # build_vars_context still overrides unconditionally since that's
      # this ONE task's own explicit override.
      #
      # DELEGATED: a delegated task's TaskExecutor seeds these same
      # connection magic vars from the DELEGATE's connection instead
      # (PlayContext.update_vars, still only-if-absent), so `when:
      # ansible_connection ...` on a delegate_to: localhost task sees
      # "local" where the origin host itself would ssh - guidugli.
      # firewall's import guard `when: ansible_connection | default(
      # 'ssh') in ['ssh','paramiko']` (issue #352) hence SKIPS its
      # wait_for/delegate_to: localhost prologue on every plain SSH
      # host, yet keeps running where the origin's inventory entry
      # explicitly carries ansible_connection=ssh (the explicit value
      # is already in the task vars, so update_vars fills nothing).
      # A templated delegate_to: is answered at the end of
      # build_vars_context instead (#apply_templated_delegate_vars), where
      # the name is finally knowable; the origin fallback here is
      # overwritten there.
      # play-level `connection:` keyword - Ansible's vars-vs-keyword rule
      # puts any ansible_connection var ABOVE the play keyword (live-
      # verified vs 2.19: an inventory ansible_connection=ssh entry keeps
      # ssh'ing - and gathering facts over ssh - under a play
      # `connection: local`), so it only fills where no var already did,
      # yet still beats the smart->ssh fallback below. The task-level
      # keyword keeps its unconditional override - a task's own
      # connection: is that ONE task's explicit choice either way.
      # delegate_to: tasks are skipped: their connection magic vars are
      # seeded from the DELEGATE's connection below/default, and a play
      # keyword must not preempt that resolution (a delegate never
      # inherits the origin's connection).
      if play_connection = @connection
        unless task.delegate_to
          vars_context["ansible_connection"] ||= JSON::Any.new(play_connection)
        end
      end
      vars_context["ansible_connection"] ||= JSON::Any.new(default_connection_for(task, host, vars_context))
    end

    # apply_host_magic_vars' run-option/hostvars/groups tiers (issue
    # 3295 leftover): extracted verbatim; order and fill-only shapes
    # retained relative to the identity tier before and the connection
    # tier after.
    private def apply_run_option_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, connection_default : Bool, task_job_vars : Bool) : Nil
      # `ansible_facts` - the same facts again, under their unprefixed
      # names, as one dict. Ansible exposes every fact both ways
      # (`ansible_os_family` *and* `ansible_facts.os_family`), and the
      # dict form is what modern roles use: dev-sec's os_hardening
      # references `ansible_facts.os_family` 16 times and never uses the
      # flat spelling, so without this every one of its conditions
      # silently evaluated false and the role skipped almost entirely.
      #
      # Derived from the same store rather than gathered separately, so
      # the two spellings can never disagree, and memoized per host
      # (facts_dict_for) rather than rebuilt on every single task - see
      # that method's own comment for the invalidation contract.
      #
      # Always present, even before any fact exists (gather_facts: false):
      # ansible pre-seeds an empty dict, so `ansible_facts is defined` is
      # true and `ansible_facts['os_family']` fails with "no attribute",
      # not "'ansible_facts' is undefined".
      # A play/role/inventory var named ansible_facts shadows the magic
      # dict in Ansible (variable precedence beats the gatherer's magic
      # value - live-verified vs 2.21.6: play vars ansible_facts with
      # gather_facts: true still leaves only the play's keys), so only
      # install the derived dict when the variable merge did not supply
      # one.
      unless vars_context.has_key?("ansible_facts")
        vars_context["ansible_facts"] = JSON::Any.new(facts_dict_for(host.name))
      end

      vars_context["hostvars"] = JSON::Any.new(build_hostvars)
      vars_context["groups"] = JSON::Any.new(build_groups)

      # ansible_play_hosts_all/ansible_play_hosts - Ansible magic vars: the
      # former is every host still active in the CURRENT play (not
      # inventory-wide like groups['all']), the latter the subset not yet
      # run in the current serial: batch (this engine models only the
      # no-serial: case, so both equal the play host list).
      play_host_names = @hosts.map { |hval| JSON::Any.new(hval.name) }
      vars_context["ansible_play_hosts_all"] = JSON::Any.new(play_host_names)
      vars_context["ansible_play_hosts"] = JSON::Any.new(play_host_names)
      # ansible_play_batch - the CURRENT serial: batch's host subset; same
      # as the play host list without serial: (issue #807).
      vars_context["ansible_play_batch"] = JSON::Any.new(play_host_names)
      # play_hosts - deprecated-but-supported alias for ansible_play_hosts
      # (removal slated for ansible-core 2.23).
      vars_context["play_hosts"] = JSON::Any.new(play_host_names)
      magic_vars = run_option_magic_vars
      vars_context["ansible_version"] = magic_vars["ansible_version"]
      # ansible_failed_hosts / ansible_module_compression - Ansible magic
      # vars that were simply never bound, so `| default('UNDEF')` rendered
      # UNDEF and lookup('varnames', ...) could not see them (issue #2864).
      # Real keeps ansible_failed_hosts as an empty list (live-verified vs
      # 2.21.6 both outside and inside a single-host block's rescue: this
      # engine does not track a rescue's failed-host list, and real showed
      # [] for the same play), and ansible_module_compression is the
      # constant PlayContext stores from DEFAULT_MODULE_COMPRESSION.
      #
      # Neither reaches a delegate's ansible_delegated_vars: real adds
      # failed_hosts at the TQM (strategy add_tqm_variables, a task-job var
      # merged after the delegate's set exists) and module_compression in
      # PlayContext.update_vars, so the flags that already keep
      # ansible_search_path and the connection defaults out of that set keep
      # these out too (the #2660 key list is pinned by its own case).
      vars_context["ansible_failed_hosts"] = JSON::Any.new([] of JSON::Any) if task_job_vars
      vars_context["ansible_module_compression"] = JSON::Any.new(MODULE_COMPRESSION_DEFAULT) if connection_default
      # ansible_check_mode - Ansible magic var (true under --check,
      # false on a real run), entirely unimplemented before.
      # ansible-role idioms reference it directly (`when: not ansible_
      # check_mode`, `changed_when: not ansible_check_mode` for a task
      # whose action can't run at all in check mode) - a bare dotted-
      # free lookup, same "undefined" gap class as ansible_version.
      # Found live benchmarking geerlingguy.apache-php-fpm (round 164):
      # `ansible.builtin.file`'s own module-arg handling (via the
      # apache role's "Remove default vhost" task) references it and
      # hard-failed ("'ansible_check_mode' is undefined") under 0.9.517's
      # strict module-arg templating.
      vars_context["ansible_check_mode"] = magic_vars["ansible_check_mode"]
      # ansible_diff_mode - Ansible magic var (true under --diff),
      # the same gap class as ansible_check_mode right above (bound
      # there but not here, so an idiom pairing the two in one
      # conditional half-worked). Found benchmarking
      # linux-system-roles.firewall round 970345: its "Show diffs" task
      # guards with `when: ansible_check_mode or ansible_diff_mode or
      # ...`, which hard-failed ("'ansible_diff_mode' is undefined")
      # where ansible-playbook just skips.
      vars_context["ansible_diff_mode"] = magic_vars["ansible_diff_mode"]
      vars_context["ansible_verbosity"] = magic_vars["ansible_verbosity"]
      vars_context["ansible_play_name"] = JSON::Any.new(Krikri::RunOptions.play_name)
      vars_context["ansible_inventory_sources"] = magic_vars["ansible_inventory_sources"]
      vars_context["ansible_run_tags"] = magic_vars["ansible_run_tags"]
      vars_context["ansible_skip_tags"] = magic_vars["ansible_skip_tags"]
      vars_context["ansible_forks"] = magic_vars["ansible_forks"]
      apply_path_magic_vars(vars_context, host)
      # get_vars's final special case: the task/play/block environment:
      # keyword wins over EVERY variable layer (including a user-defined
      # `environment` var and extra vars), and defaults to [] when nothing
      # sets it. Values are rendered here.
      vars_context["environment"] = environment_magic_value(task, vars_context)
    end

    # The `environment` magic variable's value: the merged list of raw
    # play/block/task environment layers with their keys/values rendered,
    # matching real's Task.environment (a list of dicts, [] when unset).
    private def environment_magic_value(task : Task, vars_context : Hash(String, JSON::Any)) : JSON::Any
      # The keyword's own post-validation renders environment: for real
      # deprecation/warning attribution later; this magic value only needs
      # the rendered data, so suppress eager-scope fact-read warnings here
      # to avoid printing them twice.
      VarSubstitutor.suppress_eager_scope_deprecations do
        substitutor = VarSubstitutor.new(vars: vars_context)
        layers = [] of JSON::Any
        task.inherited_environment.each do |layer|
          if obj = environment_magic_layer(layer, substitutor)
            layers << JSON::Any.new(obj)
          end
        end
        if env = task.environment
          obj = Hash(String, JSON::Any).new(initial_capacity: env.size)
          env.each do |key, value|
            obj[environment_magic_render(key, substitutor)] = JSON::Any.new(environment_magic_render(value, substitutor))
          end
          layers << JSON::Any.new(obj)
        elsif raw = task.environment_raw
          if obj = environment_magic_string_layer(raw, substitutor)
            layers << JSON::Any.new(obj)
          end
        end
        JSON::Any.new(layers)
      end
    end

    private def environment_magic_layer(layer : Hash(String, String) | String, substitutor : VarSubstitutor) : Hash(String, JSON::Any)?
      case layer
      when Hash(String, String)
        obj = Hash(String, JSON::Any).new(initial_capacity: layer.size)
        layer.each do |key, value|
          obj[environment_magic_render(key, substitutor)] = JSON::Any.new(environment_magic_render(value, substitutor))
        end
        obj
      else
        environment_magic_string_layer(layer, substitutor)
      end
    end

    # String-form environment: "{{ proxy_env }}" resolves natively so a
    # dict variable keeps its typed values; anything else is rendered and
    # JSON-parsed. Unparseable/undefined layers are skipped (the keyword's
    # own validation handles failures and warnings later).
    private def environment_magic_string_layer(raw : String, substitutor : VarSubstitutor) : Hash(String, JSON::Any)?
      stripped = raw.strip
      return nil if stripped.empty?
      native = if VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
                 VariableSubstitutor::VariableLookup.new(substitutor.vars).resolve(VarSubstitutor.whole_span_expression(stripped))
               end
      if native
        if obj = native.as_h?
          return obj.dup
        end
      end
      rendered = begin
        native ? native.to_s : substitutor.substitute(raw)
      rescue
        return nil
      end
      return nil if rendered.includes?(OMIT_SENTINEL)
      parsed = begin
        JSON.parse(rendered)
      rescue JSON::ParseException
        return nil
      end
      obj = parsed.as_h? || return nil
      result = Hash(String, JSON::Any).new(initial_capacity: obj.size)
      obj.each { |key, value| result[key] = value }
      result
    rescue
      nil
    end

    private def environment_magic_render(text : String, substitutor : VarSubstitutor) : String
      return text unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      substitutor.substitute(text)
    rescue
      text
    end

    # Whether *host* is ansible's implicit (not inventory-defined)
    # localhost pseudo-host. Its address defaults to 127.0.0.1 rather
    # than its name, and it carries no inventory_file/inventory_dir.
    private def implicit_localhost?(host : Host) : Bool
      return false unless host.name == "localhost"
      inv = @inventory
      inv.nil? || !inv.hosts.has_key?("localhost")
    end

    # The host-vars-tier identity variables (Ansible's
    # Host.get_magic_vars combined over Host.vars): they beat inventory
    # host vars but lose to every later layer (facts, play, vars_files,
    # role/task, include_vars, register/set_fact, role params, extra).
    # Shared by base_context_a_for, the hostvars entries and the delegated
    # vars assembly so all three agree on precedence.
    private def apply_host_identity_layer(vars_context : Hash(String, JSON::Any), host : Host) : Nil
      vars_context["inventory_hostname"] = JSON::Any.new(host.name)
      vars_context["inventory_hostname_short"] = JSON::Any.new(host.name.split('.').first)
      if inv = @inventory
        vars_context["group_names"] = JSON::Any.new(inv.groups_for(host.name).map { |name| JSON::Any.new(name) })
      end
    end

    # apply_host_magic_vars' identity/role magic vars (issue #3295):
    # extracted verbatim - these assignments keep their exact order
    # and fill-only/precedence shapes relative to the facts/hostvars
    # tiers that follow in the caller.
    private def apply_identity_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, task_job_vars : Bool) : Nil
      # Identity vars already live at the host-vars tier (base_context_a_for
      # / apply_host_identity_layer), so the magic re-apply must not clobber
      # a play/task/role/vars_files/extra override - fill only when missing.
      vars_context["inventory_hostname"] ||= JSON::Any.new(host.name)
      # inventory_hostname_short - everything before the first dot. Was
      # entirely missing, so `{{ inventory_hostname_short }}` raised.
      vars_context["inventory_hostname_short"] ||= JSON::Any.new(host.name.split('.').first)
      # group_names - the groups this host belongs to, parents included,
      # sorted. Was missing too (rendered empty).
      if inv = @inventory
        names = inv.groups_for(host.name)
        names = ["ungrouped"] if names.empty? && !implicit_localhost?(host)
        vars_context["group_names"] ||= JSON::Any.new(names.map { |name| JSON::Any.new(name) })
      elsif !vars_context.has_key?("group_names")
        vars_context["group_names"] = JSON::Any.new([] of JSON::Any)
      end
      # ansible_host is inventory-derived (defaults to the inventory name,
      # or 127.0.0.1 for implicit localhost); ansible_hostname is a fact,
      # undefined until real fact-gathering populates it (facts land in
      # this context via base_context_b_for) - fabricating it made
      # `ansible_hostname | default(...)` guards silently wrong before
      # facts were gathered.
      default_host = implicit_localhost?(host) ? "127.0.0.1" : host.name
      vars_context["ansible_host"] ||= JSON::Any.new(default_host)

      if role_name = task.role_name
        vars_context["ansible_role_name"] = JSON::Any.new(role_name)
        # role_name (unprefixed) is Ansible's own magic var - the
        # sibling role_path below has always been set unprefixed, this
        # one was only ever set under its ansible_ alias, so `{{
        # role_name }}` inside a role's own templates/tasks raised
        # "undefined" (akkerman.docker round 90029: `pin docker
        # version`'s template references it directly).
        vars_context["role_name"] = JSON::Any.new(role_name)
      end
      if task_job_vars && (parent_names = task.role_parent_names)
        # real defines this only for a role reached through include_role:
        # role_include.py's setdefault+insert seeds it. A role listed under
        # the play's own `roles:` has no such variable at all, so an empty
        # list there is one more extra line in a `debug: var: vars`
        # transcript (buluma.debug, issue #2290).
        unless parent_names.empty? && task.role_invocation_id.nil?
          vars_context["ansible_parent_role_names"] = JSON::Any.new(parent_names.map { |nval| JSON::Any.new(nval) })
        end
      end
      # ansible_play_role_names / role_names / ansible_role_names - the
      # play's own `roles:` (and import_role:) names. Real builds them from
      # the play's Role objects in _get_magic_variables, so a transcript of a
      # play that lists one role carries all three keys (issue #2290).
      play_roles = play_role_names
      vars_context["ansible_play_role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      vars_context["role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      vars_context["ansible_role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      if (role_name = task.role_name)
        vars_context["role_uuid"] = JSON::Any.new(role_uuid_for(role_name))
      end
      # ansible_playbook_python - real's sys.executable, i.e. the interpreter
      # its own ansible-playbook runs under (issue #2290).
      if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
        vars_context["ansible_playbook_python"] = JSON::Any.new(playbook_python)
      end
      if collection_name = task.ansible_collection_name
        vars_context["ansible_collection_name"] = JSON::Any.new(collection_name)
      elsif task.role_name
        # real defines the var (as null) for EVERY task inside a role that
        # does not come from a collection, and leaves it undefined outside
        # a role (live-verified vs ansible-core 2.21.6: `debug: var=` it
        # inside a plain role prints null, at play level it reports
        # "'ansible_collection_name' is undefined"). buluma.debug's
        # `debug: var=vars` (#2284) showed the null entry.
        vars_context["ansible_collection_name"] = JSON::Any.new(nil)
      end
      # ansible_dependent_role_names - an empty list for every task real
      # runs; it stays empty even through a plain include_role chain
      # (live-verified vs 2.21.6), so nothing here carries the ancestor
      # names that ansible_parent_role_names keeps.
      vars_context["ansible_dependent_role_names"] = JSON::Any.new([] of JSON::Any)
      # ansible_config_file - real defines it on every task, null when no
      # ansible.cfg was found (live-verified vs 2.21.6 at both play and
      # role scope). Same key buluma.debug's `debug: var=vars` printed.
      vars_context["ansible_config_file"] = ansible_config_file_magic_var
      if role_path = task.role_path
        vars_context["role_path"] = JSON::Any.new(role_path)
      end

      if task_job_vars
        # ansible_search_path - Ansible's own job var
        # (task_executor.py sets it to Task#get_search_path() plus the
        # loader basedir when not already present): the role dependency
        # chain, current role first, then the directory of the file the
        # task lives in. The template action plugin's controller-side src
        # lookup and its "Searched in:" list are built from this.
        search_path = Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task))
        basedir = File.expand_path(@playbook_dir)
        search_path << basedir unless search_path.includes?(basedir)
        vars_context["ansible_search_path"] = JSON::Any.new(search_path.map { |path| JSON::Any.new(path) })
      end
    end

    # The `vars` magic variable for one task/host scope - see the comment
    # below for its shape, and #apply_host_magic_vars for why the delegate's
    # set is built through the same code.
    private def apply_vars_snapshot(vars_context : Hash(String, JSON::Any), task : Task, host : Host) : Nil
      # Ansible's `vars` magic variable: a dict of every variable in
      # scope, most often used for a membership test rather than to read
      # a value - `prometheus.prometheus`'s own preflight does
      # `__common_parent_role_short_name ~ '_skip_install' not in vars`,
      # which is what surfaced its absence (round 198: crystal failed
      # that task with "'vars' is undefined" while ansible-playbook
      # completed all 33 tasks, blocking the whole collection).
      #
      # Built LAST so it sees every other magic var. Ansible exposes the
      # dict inside itself exactly one level deep: on ansible-core 2.21.6
      # both `'vars' in vars` and `vars['vars'] is defined` are true while
      # `vars['vars']['vars']` is undefined, and the nested snapshot holds
      # one key fewer than the outer dict (30 vs 31 in a single-role play).
      # That nested copy is a second rendering of the whole scope, which is
      # why buluma.debug's `debug: var=vars` diverged in #2284 as "bytes
      # differ (922629 B ansible, 414238 B krikri)": krikri printed roughly
      # half the transcript. (The note this replaced recorded ansible-core
      # 2.19.4 answering `'vars' not in vars`; 2.21.6, the version this repo
      # pins, nests it one level.)
      #
      # Cheap despite appearances: JSON::Any wraps a reference, so this
      # is a hash of N pointer copies, not a deep copy of the context.
      # The nested snapshot is its own dup rather than self_view itself:
      # pointing it at self_view would make the structure cyclic and the
      # renderer would never terminate, and vars_context is layered on
      # cached base contexts (see base_context_a/b), so an earlier task's
      # `vars` key is genuinely present here and reusing it would nest one
      # snapshot per task.
      self_view = Hash(String, JSON::Any).new(initial_capacity: vars_context.size + 1)
      vars_context.each do |key, value|
        next if key == "vars"
        self_view[key] = value
      end
      # The connection magic vars a keyword or a connection DEFAULT filled
      # (see SNAPSHOT_HIDDEN_TASK_VARS) stay in the task's own scope
      # - they are what `{{ ansible_connection }}` must keep answering -
      # but real's snapshot predates them, so they are left out of this
      # copy unless a variable layer defined that spelling itself.
      SNAPSHOT_HIDDEN_TASK_VARS.each do |key|
        next unless self_view.has_key?(key)
        self_view.delete(key) unless var_layer_defines?(task, host, key)
      end
      # real's hostvars magic lists ONLY inventory hosts: its implicit
      # localhost is resolved lazily, so `hostvars['localhost']` answers
      # while a dump of the dict shows no such entry. krikri's synthesized
      # entry is what those lookups need (issue #1005), so the snapshot -
      # the dump - carries the inventory-only view instead (issue #2290).
      if (hostvars_value = self_view["hostvars"]?)
        self_view["hostvars"] = inventory_hostvars_view(hostvars_value)
      end
      self_view["vars"] = JSON::Any.new(self_view.dup)
      vars_context["vars"] = JSON::Any.new(self_view)
    end
  end
end
