require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The vars snapshot loop-SOURCE resolution must see: identical to the
    # task-arg context except that synthesized legacy ssh aliases are
    # absent (Ansible's own scoping - see #build_vars_context's
    # synthesis comment for the verified matrix). Cheap in the common
    # case: a full alias-free rebuild is only needed when a legacy
    # spelling is present at all - if none of the three keys is in the
    # context, neither a synthesized nor an explicit copy exists, so any
    # lookup resolves identically either way and the caller's own context
    # is returned as-is. An EXPLICITLY-set legacy spelling (inventory/
    # play vars/task vars) survives the rebuild - it's a real variable,
    # visible in loop sources exactly as Ansible treats it.
    #
    # The rebuild must stay loop-lenient (round962000, the confirm-phase
    # re-run of stackhpc.luks after the original loop_lenient_vars fix):
    # this context exists to resolve the loop SOURCE itself, so it is
    # built even earlier than the caller's pre-loop render - `item` is
    # doubly unbound here. Without the flag, a looped task's vars:
    # expression hitting a raising filter re-raised as an UNHANDLED
    # FilterFailureError (render_task_vars' UnknownFilterError branch
    # re-raises when not lenient) and crashed the whole process instead
    # of degrading to var-absent. Only this rebuild needs the flag here -
    # the early-return path hands back a context the caller already built
    # leniently.
    private def loop_source_vars_context(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      return vars_context unless {"ansible_ssh_user", "ansible_ssh_host", "ansible_ssh_port"}.any? { |key| vars_context.has_key?(key) }
      # Memoized (issue #3299): this alias-free rebuild used to run again
      # for every caller that asked within one task resolution - the loop
      # source, then each become-keyword render - at the full cost of a
      # build_vars_context each time. Keyed by task identity + host +
      # generation like the base-context caches. A dup is handed out: the
      # snapshot itself must stay pristine for the next reader, and
      # become_keyword_vars_context adds loop bindings to what it gets.
      key = "#{task.object_id}\u0000#{host.name}\u0000#{@hv_generation}"
      if cached = @alias_free_context_cache
        return cached.dup if @alias_free_context_key == key
      end
      rebuilt = build_vars_context(task, host, include_legacy_ssh_aliases: false, loop_lenient_vars: task_has_loop?(task))
      @alias_free_context_cache = rebuilt
      @alias_free_context_key = key
      rebuilt.dup
    end

    # Ansible-core 2.19.11's legacy ssh alias magic (see
    # synthesize_legacy_ssh_aliases for the task-arg half of the matrix)
    # is NOT visible when templating the become:/become_user: keywords:
    # `become_user: "{{ ansible_ssh_user }}"` hard-fails strict with
    # "'ansible_ssh_user' is undefined" even with ansible_user set in the
    # inventory, and so does a role default that merely routes to it
    # (issue #420, ansible-role.nodejs's `role_nodejs_nvm_user:
    # "{{ ansible_ssh_user }}"` feeding `become_user:` - ansible aborts
    # with exit 2 while krikri resolved the alias and RAN the task).
    # Live-verified vs ansible-playbook for both keywords, direct and
    # role-default-routed, while name:/when:/environment:/timeout: and the
    # module args all still resolve the alias on the same engine.
    #
    # So the become keyword templates render against the same alias-free
    # snapshot loop-source resolution uses, with the per-iteration loop
    # bindings carried over from the caller's context - unlike a loop
    # SOURCE, a `become_user: "{{ item }}"` is evaluated with the item
    # bound (real templates it per iteration), and dropping that binding
    # would regress it. An EXPLICITLY-set legacy spelling survives the
    # rebuild (it is a real inventory/task var, visible to become_user in
    # ansible too), exactly like the loop-source snapshot guarantees.
    private def become_keyword_vars_context(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      ctx = loop_source_vars_context(task, host, vars_context)
      return ctx if ctx.same?(vars_context)
      if item = vars_context["item"]?
        ctx["item"] ||= item
      end
      if (loop_var = task.loop_kw.var) && (value = vars_context[loop_var]?)
        ctx[loop_var] ||= value
      end
      if (index_var = task.index_var) && (value = vars_context[index_var]?)
        ctx[index_var] ||= value
      end
      if extended = vars_context["ansible_loop"]?
        ctx["ansible_loop"] ||= extended
      end
      if loop_var_name = vars_context["ansible_loop_var"]?
        ctx["ansible_loop_var"] ||= loop_var_name
      end
      if index_var_name = vars_context["ansible_index_var"]?
        ctx["ansible_index_var"] ||= index_var_name
      end
      ctx
    end

    # The substitutor the become/become_user keyword templates render
    # with: the caller's own unless its context carries a legacy ssh
    # alias (synthesized OR explicit), in which case a fresh one over the
    # alias-free snapshot - see #become_keyword_vars_context.
    private def become_keyword_substitutor(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : VarSubstitutor
      ctx = become_keyword_vars_context(task, host, vars_context)
      return substitutor if ctx.same?(vars_context)
      # Same memo key as the alias-free snapshot #become_keyword_vars_context
      # just built (or dup'd): the become/become_user/become_method renders
      # of one task resolution each allocated a fresh substitutor over an
      # identical context. A loop-carrying caller adds its bindings to the
      # dup before this point, so a ctx that is not a dup of the cached
      # snapshot (carrying item/loop bindings) must not reuse a substitutor
      # built over the bare snapshot - fall through to the fresh allocation
      # there, exactly as before. The cached substitutor is built only over
      # the pristine snapshot itself.
      if (cached_ctx = @alias_free_context_cache) && ctx.size == cached_ctx.size
        identical = true
        ctx.each_key do |k|
          unless cached_ctx.has_key?(k)
            identical = false
            break
          end
        end
        if identical
          key = @alias_free_context_key
          if key && @alias_free_substitutor_key == key && (cached_sub = @alias_free_substitutor_cache)
            return cached_sub
          end
          built = VarSubstitutor.new(vars: cached_ctx, host_name: host.name)
          @alias_free_substitutor_cache = built
          @alias_free_substitutor_key = key
          return built
        end
      end
      VarSubstitutor.new(vars: ctx, host_name: host.name)
    end

    # First of the 2 #build_vars_context base caches - see the
    # @base_context_a_cache ivar's own comment for why there are 2 and
    # what order this preserves. @play_vars is fixed for this
    # TaskExecutor's whole lifetime (assigned once, in #initialize -
    # `grep -n '@play_vars\s*='` finds no other write); host.vars never
    # mutates mid-play either (audited the same way for item #16 above -
    # every `host.vars[...]` site in this file is a READ); leaving
    # @registered_vars[host.name] as this cache's only real input,
    # already covered by @hv_generation's own invalidation contract.
    private def base_context_a_for(host : Host) : Hash(String, JSON::Any)
      if @base_context_a_generation[host.name]? == @hv_generation
        return @base_context_a_cache[host.name]
      end

      result = Hash(String, JSON::Any).new(initial_capacity: 128)
      host.vars.each { |key, value| result[key] = value }
      @play_vars.each { |key, value| result[key] = value }
      # Optional: a delegate need not be a host of this play (see
      # delegated_base_vars_for), so its stores may never have been made.
      @registered_vars[host.name]?.try(&.each { |key, value| result[key] = value })

      # Ordinary gathered facts (setup:/package_facts:/service_facts:/
      # etc, i.e. everything in @facts that ISN'T also in @set_facts)
      # fill in here LAST, via `||=` - Ansible's "host facts" tier
      # sits below play vars/inventory vars/registered vars, so any of
      # those already present in `result` must win. A key present in
      # BOTH @facts and @set_facts (the set_fact case) is skipped here
      # entirely; base_context_b_for applies it unconditionally at the
      # correct high tier instead.
      set_fact_keys = @set_facts[host.name]?
      @facts[host.name]?.try do |host_facts|
        host_facts.each do |key, value|
          next if set_fact_keys.try(&.has_key?(key))
          # `_ansible_*` entries are module-response internals - the gather
          # marker `_ansible_facts_gathered` above all. Ansible keeps them
          # in the fact cache and the `ansible_facts` dict (namespace_facts)
          # but strips them from the top-level fact vars
          # (clean_facts -> strip_internal_keys), so a `{{` `_ansible_...`
          # `}}` read is undefined there even though the nested
          # `ansible_facts` entry is true - verified against ansible-core
          # 2.21.6, and needed now that a shared pickle cache feeds
          # Ansible-written facts into this store.
          next if key.starts_with?("_ansible_")
          result[key] ||= value
        end
      end

      @base_context_a_cache[host.name] = result
      @base_context_a_generation[host.name] = @hv_generation
      result
    end

    # Second of the 2 #build_vars_context base caches - included_vars +
    # facts, applied in that exact relative order so a same-key
    # collision between them resolves identically to the pre-cache code
    # (which merged them in this same sequence). Deliberately does NOT
    # also cache the 3 host-magic keys (inventory_hostname/
    # ansible_hostname/ansible_host) the old code applied right after -
    # unlike included_vars/facts, those 2 `||=`s need to see whatever
    # `host.vars` (baseA, merged into vars_context BEFORE this cache) may
    # already have set for the SAME keys (an inventory line like `web1
    # ansible_host=192.0.2.55` must win). A `||=` evaluated only against
    # THIS method's own small hash - which has no idea what baseA already
    # put in vars_context - would set them unconditionally instead,
    # clobbering the real inventory value; caught by
    # `cli_spec.cr`'s own "does not overwrite an inventory ansible_host
    # with the inventory name" spec. Cheap enough (3 conditional
    # assignments) to just apply directly against the real vars_context
    # in #build_vars_context instead of caching. All real inputs here are
    # covered by @hv_generation's existing invalidation contract -
    # @included_vars gained a bump site at #execute_include_vars (its
    # only writer) as part of this change; @facts was already covered by
    # facts_dict_for above.
    private def base_context_b_for(host : Host) : Hash(String, JSON::Any)
      if @base_context_b_generation[host.name]? == @hv_generation
        return @base_context_b_cache[host.name]
      end

      result = Hash(String, JSON::Any).new(initial_capacity: 128)
      @included_vars[host.name]?.try(&.each { |key, value| result[key] = value })
      @failure_vars[host.name]?.try(&.each { |key, value| result[key] = value })
      # Only the set_fact subset rides at this high tier - see the
      # @set_facts ivar comment. Ordinary gathered facts (setup:/
      # package_facts:/service_facts:/etc) are filled in at the LOW
      # tier instead, inside base_context_a_for.
      @set_facts[host.name]?.try(&.each { |key, value| result[key] = value })

      @base_context_b_cache[host.name] = result
      @base_context_b_generation[host.name] = @hv_generation
      result
    end

    # A set_fact ranks ABOVE a task's own `vars:` on Ansible's precedence
    # ladder, so a name a set_fact already holds for this host can never
    # be read through a same-named task var. The loop paths restore a
    # task's raw vars: text per item to re-render values referencing
    # `item` - that restore must leave such a name alone, or every
    # iteration reads the task var instead of the fact. Found with
    # cowops.debian-php-extensions' `set_fact: php_packages: "{{
    # php_packages + [...] }}"` loop (`vars: php_packages: []`):
    # ansible accumulates across items, krikri re-seeded the empty task
    # var each iteration and ended with only the last package, which
    # then decided which missing package its apt task reported.
    private def set_fact_outranks_task_var?(host_name : String, key : String) : Bool
      @set_facts[host_name]?.try(&.has_key?(key)) || false
    end

    # Memoized "ansible_facts.*" dict for one host - see
    # build_vars_context's own comment for why this dict has to exist
    # separately from the flat `ansible_os_family`-style keys already in
    # @facts[host.name].
    #
    # Invalidation contract: @facts[host.name] has exactly 3 real
    # mutation sites in this file (audited directly, not assumed -
    # `grep -n '@facts\[.*\]\s*=\|@facts\[.*\]\.clear' executor.cr`) -
    # gather_facts's full replace, merge_ansible_facts's per-key write
    # (the path set_fact:/package_facts:/etc all go through), and meta:
    # clear_facts's #clear. Every one of the 3 deletes this host's cache
    # entry (`@facts_dict_cache.delete(host.name)`) in the same
    # statement that mutates @facts, so the next call here always sees a
    # cache miss and rebuilds from the fresh @facts contents - there is
    # no 4th mutation site to miss (unlike the general vars_context
    # caching in item #1 of SUGGESTED_PERFORMANCE_IMPROVEMENTS.md, which
    # this deliberately does NOT attempt: task.vars/role_vars/
    # role_defaults vary per TASK, not just per host, and that item's own
    # writeup flags exactly why a full-context cache needs a much more
    # exhaustive invalidation audit than this narrow one).
    private def facts_dict_for(host_name : String) : Hash(String, JSON::Any)
      @facts_dict_cache[host_name] ||= begin
        facts_dict = Hash(String, JSON::Any).new(initial_capacity: 128)
        # Optional: a delegated host need not be a host of this play, and has
        # no fact cache at all then (real answers an empty dict for it).
        (@facts[host_name]? || {} of String => JSON::Any).each do |key, value|
          # ansible_local is the ONE fact real Ansible keeps its ansible_
          # prefix inside the ansible_facts dict (`ansible_facts
          # ['ansible_local']` is defined and `ansible_facts['local']` is
          # NOT - live-verified against ansible-core 2.19.11, where a
          # key-listing debug over a fully gathered host shows ansible_local
          # as the only ansible_-prefixed survivor). Oefenweb.mydumper's
          # build-skip chain (`ansible_facts['ansible_local'] is not
          # defined or ...`, round 5460204 warm phase) short-circuited true
          # on the first clause here because this dict had stripped the
          # prefix to 'local', re-running the whole source build on hosts
          # where the role's own facts.d file already reported the built
          # version.
          facts_dict[key == "ansible_local" ? "ansible_local" : key.lchop("ansible_")] = value
        end
        facts_dict
      end
    end

    # Ansible's `groups` magic variable - a dict of every inventory
    # group name to the list of host names it contains (`groups['all']`,
    # `groups['webservers']`, ...), the standard way a task broadcasts to
    # or loops over every host in a group without hardcoding names
    # (geerlingguy.kubernetes' own "Set the kubeadm join command
    # globally.": `delegate_to: "{{ item }}", loop: "{{ groups['all'] }}"`
    # to push the join command onto every node). Previously not populated
    # at all, so ANY `groups[...]` access resolved "undefined" - a single-
    # item loop whose one item literally was the string "undefined",
    # which a templated `delegate_to: "{{ item }}"` then tried to SSH to.
    #
    # `groups['all']` is synthesized from the full inventory (not merely
    # `@inventory.groups["all"]?`, which may not even exist as an
    # explicit group) - matches Ansible, where 'all' always means
    # every host regardless of how the inventory file grouped things.
    private def build_groups : Hash(String, JSON::Any)
      if (cache = @groups_cache) && @groups_cache_generation == @hv_generation
        return cache
      end

      result = Hash(String, JSON::Any).new
      if inventory = @inventory
        inventory.groups.each do |name, _group|
          # hosts_in_group, not group.hosts: a parent group's own hosts
          # hash is empty (its members live in its children), so
          # groups['prod'] came back as [] for every such group.
          result[name] = JSON::Any.new(inventory.hosts_in_group(name).map { |host| JSON::Any.new(host.name) })
        end
        # Ansible's groups['all'] ordering once a play has add_host'ed a
        # host: add_dynamic_host adds the new host DIRECTLY to the 'all'
        # group (inventory-parsed hosts live in 'ungrouped'), and the 'all'
        # group's own host enumeration (get_descendants include_self)
        # lists its direct members BEFORE the child groups' hosts - so the
        # magic var reads [added hosts in add order, then the inventory's
        # own hosts] (live-verified vs 2.19.11: two inventory hosts plus
        # two add_host calls read all=[zeta, alpha, zhost, ahost] while
        # ungrouped stayed [zhost, ahost, zeta, alpha]). bloxberg.coro_
        # sync_pacemaker's hosts.yml loops `query('inventory_hostnames',
        # 'all')` after add_host'ing the _authkey_dummy holder, so the
        # plain inventory order here printed the loop's skipping lines in
        # the opposite item order (issue #835). Hosts never added
        # dynamically keep the plain inventory order - the flag is false
        # across the board and the two partitions concatenate to the
        # original keys list.
        added_hosts = [] of String
        static_hosts = [] of String
        inventory.hosts.each_value do |host|
          if host.from_add_host?
            added_hosts << host.name
          else
            static_hosts << host.name
          end
        end
        result["all"] = JSON::Any.new(
          (added_hosts + static_hosts).map { |hostname| JSON::Any.new(hostname) }
        )
        # ungrouped - Ansible's own groups magic var always carries
        # it (every host not in any named group), and lookup('inventory_
        # hostnames', 'ungrouped') matches against it like any other
        # group. Previously missing, so groups['ungrouped'] rendered
        # "undefined".
        # One Set of grouped names, built once (issue #3299): the old
        # form recomputed `hosts_in_group(name)` (and its name list) for
        # every hostname x group pair - O(hosts x groups x group-size).
        grouped = Set(String).new
        inventory.groups.each_key do |name|
          next if name == "all" || name == "ungrouped"
          inventory.hosts_in_group(name).each { |member| grouped.add(member.name) }
        end
        result["ungrouped"] = JSON::Any.new(
          inventory.hosts.keys.reject { |hostname| grouped.includes?(hostname) }.map { |hostname| JSON::Any.new(hostname) }
        )
      else
        result["all"] = JSON::Any.new(@hosts.map { |other_host| JSON::Any.new(other_host.name) })
        result["ungrouped"] = JSON::Any.new(@hosts.map { |other_host| JSON::Any.new(other_host.name) })
      end
      @groups_cache = result
      @groups_cache_generation = @hv_generation
      result
    end

    # The dump-time view of the hostvars magic variable: inventory hosts only,
    # because real resolves its implicit localhost lazily - `hostvars
    # ['localhost']` answers while a dump of the dict shows no such entry when
    # the inventory defines no localhost. krikri synthesizes that entry (issue
    # 1005), so every dump - the `vars` snapshot (issue #2290) and a
    # delegated host's set (#delegated_vars_for) - shows the inventory-only
    # view instead; the live top-level context keeps the synthesized entry so
    # lookups keep working.
    private def inventory_hostvars_view(value : JSON::Any) : JSON::Any
      return value unless (hostvars_map = value.as_h?)
      return value if @inventory.try(&.hosts.has_key?("localhost"))
      view = hostvars_map.dup
      view.delete("localhost")
      JSON::Any.new(view)
    end

    # Ansible's `hostvars[<name>]` magic variable - a dict of every
    # host in the *whole inventory's* own vars (inventory-defined vars
    # like ansible_host, any facts already gathered for it, and any
    # vars it has registered so far), letting a task on one host look
    # up another's connection details or state
    # (`hostvars['node2'].ansible_host`) - the standard hand-written
    # task shape every real multi-node Ansible playbook uses for
    # cross-host orchestration (peer-probing a GlusterFS/etcd/Consul
    # cluster's other members, templating a load balancer config from
    # every backend's own facts, ...). Previously not populated at all,
    # so `hostvars[...]` always resolved "undefined" - found
    # benchmarking a real geerlingguy.glusterfs 3-node cluster: `gluster
    # peer probe {{ hostvars['node2'].ansible_host }}` ran as `gluster
    # peer probe undefined`, silently probing a bogus hostname instead
    # of the real peer's IP.
    #
    # Deliberately sourced from @inventory.hosts (the FULL inventory),
    # not @hosts (only this play's own `hosts:` pattern target list) -
    # real hostvars is available for any inventory host, including ones
    # a given play never targets itself (the glusterfs cluster playbook
    # above: only node1 runs the peer-probe play, but needs node2/
    # node3's hostvars too). Falls back to @hosts when there's no
    # inventory reference at all (the async-job replay path constructs
    # TaskExecutor without one) - covering only the current play's
    # hosts there is still strictly better than not populating hostvars
    # at all.
    #
    # Memoized in @hostvars_cache keyed by @hostvars_cache_generation
    # (invalidated via @hv_generation whenever facts/registered/set_fact
    # stores change), because Ansible's own hostvars reflects a
    # set_fact:/register: made by ANY host earlier in the same play.
    # Deliberately narrower than a full recursive #build_vars_context call
    # per other host (which would also need its own "hostvars" key
    # excluded to avoid infinite recursion) - inventory vars + facts +
    # registered vars + set_facts covers every real-world hostvars[...]
    # use seen so far.
    private def build_hostvars : Hash(String, JSON::Any)
      if (cache = @hostvars_cache) && @hostvars_cache_generation == @hv_generation
        return cache
      end

      result = Hash(String, JSON::Any).new
      all_hosts = @inventory.try(&.hosts.values) || @hosts
      all_hosts.each do |other_host|
        entry = Hash(String, JSON::Any).new
        other_host.vars.each do |key, value|
          # -c's default is not one of the host's own variables - real's
          # hostvars view is get_vars() for that host, which predates
          # PlayContext.update_vars() (issue #2290). See
          # Host#connection_from_cli.
          next if key == "ansible_connection" && other_host.connection_from_cli?
          entry[key] = value
        end
        @facts[other_host.name]?.try do |facts|
          facts.each do |key, value|
            # Same clean_facts -> strip_internal_keys rule as
            # base_context_a_for: a hostvars entry's top level is the
            # cleaned view, so `{{ hostvars[h]['_ansible_...'] }}` is
            # undefined in ansible even though the nested
            # `ansible_facts` dict carries the key (live-verified vs
            # ansible-core 2.21.6 for `_ansible_facts_gathered`).
            next if key.starts_with?("_ansible_")
            entry[key] = value
          end
        end
        @registered_vars[other_host.name]?.try(&.each { |key, value| entry[key] = value })
        # set_facts rank ABOVE both (Ansible's "set_facts / registered
        # vars" tier sits near the very top of the precedence ladder), so
        # they merge last. They also land in @facts via
        # merge_ansible_facts, but the run-scoped store's re-gather merges
        # rather than the entry staying hand-synced with @set_facts - a
        # host whose play-2 re-gather ran while a play-1 set_fact exists
        # must still show the set_fact value here (verified against
        # ansible-core 2.19.11).
        @set_facts[other_host.name]?.try(&.each { |key, value| entry[key] = value })
        # Extra vars are the top tier of every host's get_vars(), so they
        # land on every entry (issue #2680) - ranked below a delegating
        # host's own registered/set_fact same-name write is impossible
        # here because extra vars outrank that tier in real too.
        @extra_vars.each { |key, value| entry[key] = value }
        entry["inventory_hostname"] = JSON::Any.new(other_host.name)
        # Ansible's hostvars view carries the play magic variables on
        # EVERY host's entry (verified live against ansible-core 2.19.11:
        # an add_host-created host's entry holds inventory_hostname_short,
        # group_names, groups, playbook_dir, inventory_dir, inventory_file,
        # ansible_version, ansible_check_mode/diff_mode, ansible_forks,
        # ansible_play_name, ansible_inventory_sources, ansible_run_tags,
        # ansible_skip_tags, ansible_verbosity, ansible_play_hosts_all/
        # ansible_play_hosts/play_hosts/ansible_play_batch alongside its
        # own vars). This
        # engine's entries historically carried only inventory_hostname +
        # the host's own vars - reads through hostvars fell back to the
        # READING host's scope for everything else (HostvarsContext), so a
        # cross-host read of a PER-HOST magic var (group_names most
        # prominently) silently returned the reading host's value. The
        # add_host path diverged hardest (the new host's groups are
        # invisible to every other host's hostvars read) and was enriched
        # first; ordinary inventory hosts kept the fallback - but the
        # fallback only exists for the hand-rolled evaluators. The JINJA
        # template path turns each hostvars entry into a plain dict
        # (prepare_hostvars), so `hostvars[inventory_hostname].
        # group_names[0]` on an ordinary inventory host died with
        # "object of type 'dict' has no attribute 'group_names'"
        # (bilalcaliskan.redis's redis.conf.j2, round 5210000). Every
        # host's entry now carries the full play-magic set, exactly like
        # real's hostvars view.
        enrich_hostvars_entry(entry, other_host)
        # No synthesized ansible_host here: Ansible's hostvars magic
        # view carries ONLY actually-defined vars (inventory + facts +
        # registered), and `{{ ansible_host }}` falls back to the
        # inventory hostname through the CONNECTION-var path
        # (vars_context["ansible_host"] ||= host.name further down), not
        # through hostvars. Verified live against ansible-core 2.19.11:
        # a host whose inventory defines no ansible_host has NO
        # ansible_host key in hostvars[h] (and
        # `map('extract', hostvars, 'ansible_host')` hard-fails with
        # "object of type 'HostVarsVars' has no attribute 'ansible_host'"),
        # while `{{ ansible_host }}` on the current host still renders the
        # hostname. The synthesis used to feed exactly that extract shape
        # a fabricated value, letting a bad-inventory playbook
        # Ansible aborts on task 1 run on with hostname garbage in place
        # of the IP list.
        result[other_host.name] = JSON::Any.new(entry)
      end
      # ansible-core's InventoryManager ALWAYS synthesizes an implicit
      # "localhost" pseudo-host when no inventory defines one, and exposes it
      # via hostvars['localhost'] from ANY play - even one targeting entirely
      # different machines (verified live against ansible-core 2.19.11: the
      # implicit entry carries inventory_hostname/inventory_hostname_short,
      # group_names: [], ansible_host, ansible_connection: local, and no
      # inventory_file). round900712 gzm55.require_implicity_localhost asserts
      # exactly that absence from a play targeting a remote host and failed
      # here with "object of type 'dict' has no attribute 'localhost'" - this
      # is the hostvars-visibility slice of implicit localhost only, not the
      # inventory-loader-level gap noted above apply_path_magic_vars (the
      # loader still defaults to inventory.ini instead of implicit localhost
      # when -i is omitted). An explicitly inventory-defined localhost keeps
      # its real entry untouched, matching Ansible's explicit-over-
      # implicit precedence, and no facts are gathered for the implicit one -
      # nothing runs against it unless a task explicitly targets localhost.
      unless result.has_key?("localhost")
        implicit = Hash(String, JSON::Any).new
        implicit["inventory_hostname"] = JSON::Any.new("localhost")
        implicit["inventory_hostname_short"] = JSON::Any.new("localhost")
        implicit["group_names"] = JSON::Any.new(Array(JSON::Any).new)
        implicit["ansible_host"] = JSON::Any.new("localhost")
        implicit["ansible_connection"] = JSON::Any.new("local")
        implicit["ansible_config_file"] = ansible_config_file_magic_var
        if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
          implicit["ansible_playbook_python"] = JSON::Any.new(playbook_python)
        end
        # Real sets it as a host var on the implicit host, so it shows up
        # in hostvars too (inventory/data.py `_create_implicit_localhost`
        # does `set_variable("ansible_python_interpreter",
        # sys.executable)`) - issue #1005.
        ControllerPython.apply_implicit_localhost_interpreter(implicit)
        # The implicit entry is not one of the loop's inventory hosts, so it
        # missed the facts/registered/set_facts merge those entries get - but
        # `delegate_to: localhost` + `delegate_facts: true` (Ansible's
        # run_once stash idiom, issue #755) writes exactly those stores under
        # "localhost", and real Ansible serves them straight back through
        # hostvars['localhost'] (verified live vs 2.20.1). Same precedence
        # order as the inventory-host entries above: set_facts last.
        @facts["localhost"]?.try do |facts|
          facts.each do |key, value|
            next if key.starts_with?("_ansible_")
            implicit[key] = value
          end
        end
        @registered_vars["localhost"]?.try(&.each { |key, value| implicit[key] = value })
        @set_facts["localhost"]?.try(&.each { |key, value| implicit[key] = value })
        @extra_vars.each { |key, value| implicit[key] = value }
        result["localhost"] = JSON::Any.new(implicit)
      end
      @hostvars_cache = result
      @hostvars_cache_generation = @hv_generation
      result
    end

    # Adds the magic variables to a hostvars entry, mirroring what
    # build_vars_context lays on the CURRENT host (the same sources, so the
    # two can never disagree): the per-host ones from the entry host itself
    # (inventory_hostname_short, group_names) plus the play-INDEPENDENT ones
    # from this executor's state and RunOptions. ansible_facts only ever
    # appears when facts were actually gathered for the host, matching the
    # entry conventions above. ansible_config_file/ansible_playbook_python
    # ride along because real's hostvars entry is that host's own get_vars(),
    # whose magic vars carry them (buluma.debug's transcript had them in the
    # target's entry, issue #2290).
    #
    # The PLAY-scoped half of the magic set (ansible_play_name,
    # ansible_play_hosts_all/ansible_play_hosts/ansible_play_batch,
    # play_hosts, ansible_role_names, ansible_play_role_names,
    # ansible_dependent_role_names, role_names) is deliberately absent:
    # ansible-core 2.21.6's HostVars.raw_get() calls
    # get_vars(host=host, include_hostvars=False) with no play, so
    # _get_magic_variables never enters its `if play:` blocks -
    # buluma.debug's `debug: var: vars` printed real's hostvars entries
    # without any of them while krikri's carried five (issue #2290). They
    # are still in the running host's own scope (build_vars_context).
    private def enrich_hostvars_entry(entry : Hash(String, JSON::Any), host : Host) : Nil
      entry["inventory_hostname_short"] = JSON::Any.new(host.name.split('.').first)
      if inv = @inventory
        # Real's reconcile_inventory puts a host that belongs to no other
        # group in 'ungrouped', so its group_names reads ["ungrouped"] -
        # an add_host-created host included (live-verified vs 2.21.6,
        # issue #2630: a dynamically added host with no groups printed
        # group_names ["ungrouped"], the same as an inventory host).
        group_names = inv.groups_for(host.name)
        group_names = ["ungrouped"] if group_names.empty?
        entry["group_names"] = JSON::Any.new(group_names.map { |name| JSON::Any.new(name) })
      end
      entry["groups"] = JSON::Any.new(build_groups)
      # Ansible's entry carries the ansible_facts dict form too - an empty
      # dict when no facts were ever gathered for the host (live-verified
      # vs 2.19.11), the gathered dict otherwise.
      entry["ansible_facts"] = JSON::Any.new(@facts[host.name]? ? facts_dict_for(host.name) : Hash(String, JSON::Any).new)
      apply_path_magic_vars(entry, host)
      if host.from_add_host?
        # Real's InventoryData.add_host writes inventory_file/inventory_dir
        # as None when there is no current inventory source - which is
        # exactly the case for a host add_host created, so its hostvars
        # entry reads null for both however it was added (live-verified vs
        # 2.21.6, issue #2630). An inventory host that add_host merely
        # re-adds keeps the values its source gave it.
        entry["inventory_dir"] = JSON::Any.new(nil)
        entry["inventory_file"] = JSON::Any.new(nil)
      end
      magic_vars = run_option_magic_vars
      entry["ansible_version"] = magic_vars["ansible_version"]
      entry["ansible_config_file"] = ansible_config_file_magic_var
      if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
        entry["ansible_playbook_python"] = JSON::Any.new(playbook_python)
      end
      entry["ansible_check_mode"] = magic_vars["ansible_check_mode"]
      entry["ansible_diff_mode"] = magic_vars["ansible_diff_mode"]
      entry["ansible_verbosity"] = magic_vars["ansible_verbosity"]
      entry["ansible_inventory_sources"] = magic_vars["ansible_inventory_sources"]
      entry["ansible_run_tags"] = magic_vars["ansible_run_tags"]
      entry["ansible_skip_tags"] = magic_vars["ansible_skip_tags"]
      entry["ansible_forks"] = magic_vars["ansible_forks"]
    end
  end
end
