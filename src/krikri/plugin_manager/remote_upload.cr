require "../plugin_manager"
require "../rsync_upload"
require "../plugin_helpers/script_remote_staging"

module Krikri
  class PluginManager
    # Whether any task of *play* (play-level inheritance already folded
    # into each Task) carries a `port:` keyword. See the skip site in
    # batch_upload_plugins_for_playbook.
    private def self.play_uses_port_keyword?(play : Play) : Bool
      port_keyword_in_tasks?(play.tasks)
    end

    private def self.port_keyword_in_tasks?(tasks : Array(Task)) : Bool
      tasks.any? do |task|
        !task.port_kw.value.nil? || !task.port_kw.expr.nil? || !task.port_kw.invalid.nil? ||
          port_keyword_in_tasks?(task.block_tasks || [] of Task) ||
          port_keyword_in_tasks?(task.rescue_tasks || [] of Task) ||
          port_keyword_in_tasks?(task.always_tasks || [] of Task)
      end
    end

    # Pre-upload all plugins needed for a playbook to all remote hosts
    # This is called once before task execution begins
    # Much more efficient than uploading plugins one at a time during execution
    #
    # Returns host name -> the SSH transport's own error detail for every
    # host the pass could not reach. It deliberately does NOT print the
    # UNREACHABLE! fatal line itself: ansible-playbook reports an
    # unreachable host only at the task that fails (the implicit Gathering
    # Facts task, or the play's first task when the play doesn't gather),
    # under that task's banner - a fatal printed here came out BEFORE the
    # `PLAY [` banner and a second time at the task (live-verified vs
    # ansible-core 2.19.11). The task-level reporting paths consume the
    # returned details via TaskExecutor's `unreachable_ssh_errors` so the
    # fatal line carries the real ssh error instead of a bare connection
    # host.
    def self.batch_upload_plugins_for_playbook(
      playbook : Playbook,
      inventory : Inventory,
      forks : Int32 = 5,
      limit : String? = nil,
    ) : Hash(String, String)
      # One module-name set PER PLAY, not one for the whole playbook: a
      # host only ever runs the tasks of the plays that include it, so
      # staging another play's modules on it was wasted work at best. At
      # worst - an external plugin with no binary for that host's platform
      # - it reported a `fatal:` FAILED for a host that never ran the
      # plugin at all (issue #1756).
      play_plugins = playbook.plays.map do |play|
        plugins = Set(String).new
        collect_required_plugins(play.tasks, plugins)

        # Handlers are deliberately NOT collected here, unlike tasks:.
        # They run at the end of the play (or at a `meta: flush_handlers`),
        # and every remote dispatch uploads its own binary lazily through
        # ensure_uploaded, so eager collection buys at most one round trip
        # per module that ONLY a handler uses. What it costs is a real
        # divergence: a handler using a remote-only module (ping:) made
        # this pass ssh to a play host whose every task delegates away,
        # book that host UNREACHABLE before any task ran, and swallow the
        # delegated task ansible-playbook runs happily - ansible only
        # dials the host at the handler, and fails the handler there
        # (issue #1687). The handler's own dispatch now does exactly
        # that: an unreachable host fails the handler, with the handler's
        # banner and the handler's Origin block. It also keeps a handler's
        # pseudo-modules (`include_tasks:`, `block:`, ...) out of
        # get_local_plugin_path entirely - walking them is what crashed
        # outright for geerlingguy.jenkins's own include_tasks: handler.

        # Facts are gathered at the start of THIS play, so only its hosts
        # need the facts plugin.
        plugins.add("facts") if play.gather_facts?
        plugins
      end

      return {} of String => String if play_plugins.all?(&.empty?)

      # Collect one upload target per EFFECTIVE CONNECTION SPEC, not per
      # host: a play's own vars: can move the connection away from the
      # inventory's settings (ansible_user/ansible_port/... - play vars
      # outrank inventory host vars, live-verified), and the staging dir
      # is per-user, so plugins must be staged where the tasks will
      # actually execute and under the user they will run as.
      remote_hosts = [] of {host: Host, conn: ConnectionSettings, vars: Hash(String, JSON::Any)}
      host_keys_seen = Set(String).new
      # Per-spec: the settings to upload under, and every (host, play)
      # that contributed it - with whether THAT play contains any task
      # carrying its own connection vars. A failed eager upload marks a
      # host unreachable only when no contributing play could route
      # around it through a task-level override; the per-task dispatch
      # then reports the real failure shape itself.
      spec_conns = Hash(String, ConnectionSettings).new
      spec_contributions = Hash(String, Array({String, Bool})).new
      # The module names each spec will actually be asked to run: the union
      # of the plugin sets of the plays that contributed it.
      spec_plugins = Hash(String, Set(String)).new

      # --limit restricts every play's hosts to the intersection with the
      # subset (ansible-playbook only ever connects to the limited hosts),
      # so this eager pass must not reach past it either: uploading to an
      # out-of-limit host contacted it, stalled the run on a blackhole
      # address and pre-marked it unreachable so the recap listed it
      # (live-verified vs ansible-core 2.21.6, issue #1411).
      limit_names = limit.try { |pattern| inventory.get_hosts(pattern).map(&.name).to_set }

      # The playbook-adjacent `connection_plugins/` Ansible's loader
      # registers for the run's basedir - the same magic var the
      # per-task connection decisions carry.
      playbook_dir = File.dirname(File.expand_path(playbook.path))

      playbook.plays.each_with_index do |play, play_index|
        hosts = inventory.get_hosts(play.hosts.to_s)
        if names = limit_names
          hosts = hosts.select { |host| names.includes?(host.name) }
        end

        # A `port:` keyword (play/block/task scope) makes the play's
        # connection per-TASK: real's connection plugin resolves the port
        # from each task's own inherited field, and its transfer of the
        # module happens over that same connection. This pass stages the
        # whole play's modules over ONE connection before any task runs, so
        # it would dial the inventory/default port and pre-mark a reachable
        # host unreachable - the exact mismatch the per-task dispatch avoids
        # through ConnectionSettings::KEYWORD_PORT_VAR. Skip the eager pass
        # for such a play and let every task's lazy upload carry the port.
        next if play_uses_port_keyword?(play)

        play_has_connection_override = play_tasks_have_connection_override?(play.tasks) ||
                                       play_tasks_have_connection_override?(play.handlers)
        hosts.each do |host|
          role_default_conn = play.all_role_defaults["ansible_connection"]?.try(&.as_s?)
          # Skip localhost. Checked against the HOST's own inventory
          # vars only, not any individual task's connection: override -
          # this pass runs once per play, before any task is even
          # looked at, aggregating every module the whole play might
          # need against every host. A play whose ONLY use of some
          # module is via a task-level `connection: local` override
          # (see Task#connection / TaskExecutor#build_vars_context)
          # still eagerly uploads that module to the real remote host
          # here, unnecessarily - harmless when the host is actually
          # reachable (the per-task dispatch still correctly runs
          # locally once execution reaches that task), but means a
          # genuinely unreachable host can hang HERE, before ever
          # reaching the task that would've run locally instead. Real-
          # world impact is low (a play targeting an unreachable host
          # generally has other, non-overridden tasks that would fail
          # identically anyway) - documented rather than fixed, since
          # correctly scoping this pass to "does EVERY use of this
          # module for this host happen under a local override" needs
          # a full pass over every play's tasks up front, not just
          # their hosts:.
          # The PLAY's effective connection spec, including -e extra vars
          # (resolve_play reads RunOptions.extra_vars). Resolved before the
          # local/not-found skips so `-e ansible_connection=local` and
          # `-e ansible_connection=amazon.aws.aws_ssm` take effect here,
          # where no TaskExecutor vars context exists yet.
          conn = ConnectionSettings.resolve_play(host, play.vars, playbook_dir)
          next if conn.connection_type.try { |name| ConnectionTypes.local?(name) }
          next if local_connection?(host, host.vars, playbook_dir)
          # The play's own `connection: local` keyword routes every task
          # (and the fact gather) through the controller, so an eager SSH
          # upload here would try to reach a host the play never needs to
          # reach - an ssh-unreachable target hung the whole play here,
          # before the local task that would have succeeded. Only fills
          # where no ansible_connection var does: inventory/play vars
          # outrank the play keyword in Ansible's vars-vs-keyword rule.
          # A custom connection plugin whose class derives from Ansible's
          # local connection counts here too (issue #1457).
          next if play.connection.try { |conn_type| connection_plugin_transport(conn_type, playbook_dir) == "local" } &&
                  !host.vars.has_key?("ansible_connection") &&
                  !play.vars.has_key?("ansible_connection")

          # Role defaults are visible play-wide in Ansible (compiled
          # before any task runs) and sit below the host's own inventory
          # vars, so a leaked `ansible_connection: local` routes the
          # whole play - the implicit gather included - through the
          # controller exactly like the play keyword above. Without this
          # the eager upload still ssh'd out for such a host and could
          # pre-mark it unreachable before the (local) gather ever ran -
          # found as the resolvable twin of issue #811's network_cli
          # case while testing that fix.
          next if !host.vars.has_key?("ansible_connection") &&
                  role_default_conn.try { |conn_type| connection_plugin_transport(conn_type, playbook_dir) == "local" }

          # A host whose ansible_connection resolves to no connection
          # plugin (Ansible would fail every task with "the
          # connection plugin 'X' was not found") must NOT enter this
          # pre-upload pass: attempting the eager SSH upload reported a
          # bogus pre-run UNREACHABLE ("Failed to upload ... ssh:
          # connect refused") that marked the host unreachable before a
          # single task ran, swallowing the per-task connection failure
          # entirely. Skipped here, so execution reaches the per-task
          # check (execute_task_once) and fails tasks the way
          # Ansible does.
          #
          # Role defaults are visible play-wide in Ansible (compiled
          # before any task runs, the implicit gather included) and sit
          # below the host's own inventory vars but above the play's
          # `connection:` keyword - the same layered effective
          # connection the implicit gather resolves (see
          # TaskExecutor#gather_facts_for_host_measured). Without the
          # middle layer here, vinealvees.general_configs (issue #811,
          # defaults set ansible_connection: network_cli) had its eager
          # upload ssh out as the controller's own user (no askpass
          # helper) and pre-mark the host unreachable before the gather
          # could fail with the connection-resolution error. A plugin this
          # engine CANNOT execute (a Python connection plugin, see
          # connection_plugin_unsupported?) takes the same skip: the eager
          # upload would reach the host over SSH - the transport the
          # failing task must not use - and could pre-mark it UNREACHABLE
          # before the per-task check reported the real failure.
          #
          # `conn.connection_type` is the PLAY's effective value (extra
          # vars > play vars > inventory host vars), so a connection name
          # set in the play's own `vars:` - a play-var ansible_connection
          # is the ordinary way to pin a Windows play to winrm - takes
          # the skip too. Without it that name was not in this list, the
          # eager upload dialled ssh anyway and pre-marked the host
          # UNREACHABLE before the gather could report the refusal
          # (issue #2881).
          next if [conn.connection_type,
                   host.vars["ansible_connection"]?.try(&.as_s?),
                   role_default_conn,
                   play.connection,
                   RunOptions.extra_vars["ansible_connection"]?.try(&.as_s?)].compact.any? { |conn_type| connection_plugin_not_found?(conn_type, playbook_dir) || connection_plugin_unsupported?(conn_type, playbook_dir) }

          # Deduplicate by connection details - the PLAY's effective
          # spec (extra vars > play vars > inventory host vars for the
          # connection keys, matching the executor's own precedence), so
          # a play-level `vars: {ansible_port: ...}` stages the plugins
          # where its tasks will really connect.
          host_key = conn.spec_key

          unless host_keys_seen.includes?(host_key)
            remote_hosts << {host: host, conn: conn, vars: play.vars}
            host_keys_seen.add(host_key)
            spec_conns[host_key] = conn
            spec_contributions[host_key] = [] of {String, Bool}
          end
          spec_contributions[host_key] << {host.name, play_has_connection_override}
          (spec_plugins[host_key] ||= Set(String).new).concat(play_plugins[play_index])
        end
      end

      return {} of String => String if remote_hosts.empty?

      puts "Preparing plugins for remote execution...".colorize(:cyan) if @@verbose

      # Every spec's own set, unioned: used only to pre-warm the local
      # digest cache below.
      all_plugins = Set(String).new
      spec_plugins.each_value { |plugins| all_plugins.concat(plugins) }

      # Pre-seed every host's uploaded-plugin set and the local digest
      # cache *before* spawning anything, so each fiber below only reads
      # shared structures or writes its own disjoint key - the same
      # pre-seeding TaskExecutor#initialize does for @results/@facts.
      # Nothing here can race under cooperative scheduling anyway, but
      # pre-seeding removes the question entirely.
      spec_conns.each_value do |conn|
        @@uploaded_plugins[conn.spec_key] ||= Set(String).new
        # The pre-pass runs before any per-task dispatch, so nothing has
        # registered this spec's connection password yet - without it the
        # upload's ssh would hit a password prompt with no askpass helper
        # configured and die with "exec(/usr/bin/ssh-askpass)". The same
        # registration ensure_uploaded performs per task.
        if conn_password = conn.password
          SSHManager.register_connection_password(conn.conn_host, conn.user, conn.port, conn_password)
        end
      end
      all_plugins.each do |plugin_name|
        # An external plugin (issue #1755) may exist ONLY as a per-platform
        # build (plugins-<key>/), and which binary this is cannot be known
        # until each host's own upload probes its platform. Resolving one
        # here without that platform would raise a false not-found for a
        # perfectly good arch-specific plugin; upload_plugins_to_host
        # resolves and digests it per host instead.
        next if runtime_plugin?(plugin_name)
        cached_md5(get_local_plugin_path(plugin_name))
      end
      # Each host's uploads are entirely disjoint and order-independent,
      # so they run concurrently through the same bounded-fiber Channel
      # gate gather_facts_for_all_hosts and the --forks per-task fan-out
      # use. This loop runs before both of them and is the first thing a
      # user waits on: serially it cost one SSH round trip per host even
      # on a fully warm run.
      max_parallel = Math.min(remote_hosts.size, forks)
      max_parallel = 1 if max_parallel < 1
      gate = Channel(Nil).new(max_parallel)
      max_parallel.times { gate.send(nil) }
      done = Channel(Nil).new
      buffers = Hash(String, IO::Memory).new
      failures = Hash(String, Exception).new

      remote_hosts.each do |entry|
        spawn do
          gate.receive
          buffer = IO::Memory.new
          OutputRouting.redirect_current_fiber_to(buffer)
          begin
            upload_plugins_to_host(entry[:host], spec_plugins[entry[:conn].spec_key].to_a, entry[:conn], entry[:vars])
          rescue ex
            # Captured rather than left to propagate: an exception
            # escaping a spawned fiber takes the whole process down with
            # an "Unhandled exception in spawn" trace, and *which* host
            # reported first would depend on scheduling. Failures are
            # collected per-spec and mapped to unreachable hosts below.
            failures[entry[:conn].spec_key] = ex
          ensure
            OutputRouting.clear_current_fiber_redirect
          end
          buffers[entry[:conn].spec_key] = buffer
        ensure
          gate.send(nil)
          done.send(nil)
        end
      end

      remote_hosts.size.times { done.receive }

      # Flushed in remote_hosts order only after every fiber has finished,
      # so concurrent hosts' progress lines never interleave.
      remote_hosts.each do |entry|
        if buffer = buffers[entry[:conn].spec_key]?
          print buffer.to_s
        end
      end

      # An upload failure means the host could not be reached at all
      # ON THAT SPEC. Previously this re-raised, and nothing up the call
      # chain caught it - so ONE unreachable host in an inventory killed
      # the whole process with a raw Crystal stack trace, no recap at
      # all, and the results of every reachable host were lost.
      # ansible-playbook reports the host UNREACHABLE!, keeps going for
      # the others, and exits 4. Returning the names lets the caller do
      # the same.
      #
      # The UNREACHABLE! fatal line itself is NOT printed here: it used
      # to come out before the first `PLAY [` banner (this pass runs
      # before any play executes) and then again from the task-level
      # unreachable report - ansible-playbook prints it exactly once,
      # under the failing task's banner, with the ssh transport's own
      # error text in the msg. The extracted detail (the `ssh: ...`
      # portion of the upload error; the raw message leads with this
      # pass's own "Failed to upload <local> to <remote>: " prefix) is
      # returned per host so the task-level paths can embed it.
      #
      # One spec backs every host that resolved to it, so a failed
      # upload is fanned out over the spec's contributing hosts -
      # EXCEPT for hosts contributed by a play whose tasks carry their
      # own connection vars: the override task may connect through a
      # completely different spec, so pre-marking the host unreachable
      # here would swallow a task real ansible-playbook runs
      # successfully (a task-level ansible_port to a reachable port
      # while the inventory port is dead). Those hosts stay in and let
      # the per-task dispatch produce the real failure shape.
      unreachable = {} of String => String
      remote_hosts.each do |entry|
        next unless ex = failures[entry[:conn].spec_key]?
        spec_contributions[entry[:conn].spec_key].each do |(host_name, has_override)|
          next if has_override
          if ex.is_a?(PluginUnavailableError)
            # NOT a reachability problem - the host answered, the controller
            # just has no binaries it can run on it. Booking it as
            # UNREACHABLE would send someone debugging ssh AND mask the real
            # reason on every later task (the facts pass reports excluded
            # hosts with a generic "Failed to connect" line). It is not
            # printed either: ansible has no eager pass, so a host that
            # never runs the plugin (a different play, a skipped task, a
            # deferred when:) printed nothing - this pass used to emit a
            # task-style `fatal:` line before the first PLAY banner for
            # that host while the recap still said failed=0 (issue #1756).
            # The host stays IN the play, and the dispatch that really needs
            # the binary fails its own task with the same message via the
            # typed rescues on every dispatch path - the only case ansible
            # itself reports.
            next
          end
          if ex.is_a?(SSHControllerError)
            # Controller-side error (password+strict host key, bad
            # ControlPersist, broken pipe): ansible FAILS the task with
            # that message, never marks the host UNREACHABLE. Leave the
            # host in and let the per-task dispatch report it.
            next
          end
          if ex.is_a?(SshCommandNotExecutableError)
            # Same leave-the-host-in model: the ssh command line cannot be
            # executed on the controller, which ansible books a per-task
            # FAILED (exit 2), not an UNREACHABLE (issue #1683) - skipping
            # the unreachable booking lets the first task's dispatch hit
            # the same upload failure and produce that shape.
            next
          end
          if ex.is_a?(SSHManager::TransferFailureError) && !ex.connection_failure?
            # A transfer that ran and failed (disk full, scp error): ansible
            # fails the TASK, not the host, so leave the host in the play
            # and let the first task's dispatch report the transfer error
            # (issue #3595). Only exit 255 is UNREACHABLE.
            next
          end
          next if unreachable.has_key?(host_name)
          message = ex.message.to_s
          # The FULL transport error, not its first line: ansible's
          # unreachable msg embeds the ssh client's whole stderr block
          # (issue #1683) - the report layer's ssh_transport_detail strips
          # this pass's own "Failed to upload <local> to <remote>: "
          # framing and the scp session-close tail from it.
          detail = message.strip
          unreachable[host_name] = detail
        end
      end

      puts "" if @@verbose
      unreachable
    end

    # Walks *tasks* and reports whether any carries its own SSH
    # connection variables in task.vars? Block vars are merged into
    # member tasks' task.vars by the parser, so a block-level
    # `vars: {ansible_user: ...}` reads as a task-level one here too.
    private def self.play_tasks_have_connection_override?(tasks : Array(Task)) : Bool
      tasks.each do |task|
        # A connection: keyword can keep the task off this host altogether.
        return true if task.connection || task.block_connection
        return true if ConnectionSettings::CONNECTION_VAR_KEYS.any? { |key| task.vars.has_key?(key) }
        return true if (bt = task.block_tasks) && play_tasks_have_connection_override?(bt)
        return true if (rt = task.rescue_tasks) && play_tasks_have_connection_override?(rt)
        return true if (at = task.always_tasks) && play_tasks_have_connection_override?(at)
      end
      false
    end

    # Returns true once *tasks* (in document order) reaches a task that
    # waits for the connection, so the caller must stop collecting for
    # the rest of that play.
    #
    # Ansible transfers each module lazily, at the task that runs it, so
    # a `wait_for_connection:` (the "just booted a fresh server" idiom)
    # gets to retry an unreachable host. This eager pass runs before ANY
    # task, so collecting a module that appears AFTER the wait uploaded
    # it up front and connected to the not-yet-reachable host, booking it
    # UNREACHABLE before the wait could run - krikri failed in 0s where
    # ansible-core 2.21.6 waited out `timeout:` and failed with "timed
    # out waiting for ping module test" (issue #2794). Skip everything
    # after the barrier (nested blocks and later tasks alike); those
    # modules upload lazily on first dispatch (ensure_uploaded), exactly
    # as ansible does. `reboot:` is the same barrier: it deliberately
    # takes the connection down for the tasks that follow.
    private def self.collect_required_plugins(tasks : Array(Task), required : Set(String)) : Bool
      tasks.each do |task|
        if task.block?
          return true if collect_required_plugins(task.block_tasks || [] of Task, required)
          return true if (rt = task.rescue_tasks) && collect_required_plugins(rt, required)
          return true if (at = task.always_tasks) && collect_required_plugins(at, required)
          next
        end

        return true if connection_wait_barrier?(task)

        # meta: (task.meta?) is another pseudo-module ("_meta", no
        # corresponding plugin binary) alongside the others already
        # excluded here - found via robertdebock's own roles over a genuine
        # remote SSH host: every prior use of `meta: clear_facts` in this
        # engine's own specs
        # ran against `localhost`, which skips this whole pre-upload
        # path entirely (remote_hosts stays empty), so "_meta" being
        # added to required_plugins here never actually got looked up
        # as a real plugin binary until a real remote host exercised it -
        # `get_local_plugin_path("_meta")` then raised outright, crashing
        # the whole run before a single task executed.
        next if task.include_tasks? || task.include_role? || task.include_vars? || task.validate_argument_spec? || task.meta?

        # raw: runs over the connection itself (TaskExecutor's
        # execute_raw_direct), so it needs no plugin binary on the target
        # - and uploading one is exactly what breaks its purpose: a host
        # that cannot run modules yet must still accept
        # `raw: apt-get install -y python3` (issue #2795). The alias
        # resolution would otherwise collect the shell binary here and
        # fail the whole pre-upload pass before any task ran.
        next if PlaybookParser::RAW_ACTION_MODULES.includes?(task.action_name || task.module_name)

        # unavailable_module (see Task's own doc) has no plugin binary by
        # definition - it's unconditionally skipped at run time via
        # when_passes?, so pre-uploading it would crash the same way the
        # pseudo-modules above used to: get_local_plugin_path would raise
        # "Plugin binary not found" for a module this engine never built
        # (found via robertdebock.php's apache2_ module right after
        # unavailable_module started keeping these tasks instead of
        # dropping them at parse time).
        next if task.unavailable_module

        # templated_action (Task's own doc; set when a dict-form
        # `action: {module: "{{ ansible_pkg_mgr }}"}` - or an equivalent
        # bare-string form - templates the MODULE NAME itself, not just
        # its params) has no real name to look up a plugin binary for
        # until TaskExecutor#resolve_templated_action renders it against
        # a specific host's own gathered facts at run time - task.
        # module_name here is still the literal unrendered "{{ ... }}"
        # text. Same crash shape as unavailable_module above:
        # get_local_plugin_path("{{ ansible_pkg_mgr }}") raised outright
        # ("Plugin binary not found: {{ ansible_pkg_mgr }}"), crashing
        # the whole run before a single task executed - found via
        # cchurch.admin-users, whose "ensure sudo package
        # is installed" task dispatches to whichever of apt:/dnf:/yum:
        # ansible_pkg_mgr resolves to per host.
        next if task.templated_action

        # group_by:/set_stats: have no plugin binary at all - both are
        # handled entirely controller-side (group_by: mutates the shared
        # Inventory, set_stats: writes the final-recap accumulator). Same
        # crash shape if left in
        # required_plugins: get_local_plugin_path would raise "Plugin
        # binary not found" the first time a non-local host used either.
        next if task.module_name == "ansible.builtin.group_by" ||
                task.module_name == "ansible.builtin.set_stats"

        # debug:/assert:/fail:/set_fact:/pause:/synchronize: - now controller-side
        # action plugins that always produce the whole result themselves
        # (see ActionPluginManager::CONTROLLER_ONLY_MODULES) - no module
        # ever runs, local or remote, so pre-uploading their binaries to
        # a remote host was pure waste. Their binaries stay built for
        # `--async`/manual invocation, just never added to a remote
        # host's required-plugins set.
        next if ActionPluginManager.skips_module_dispatch?(task.module_name)

        # A controller-only plugin (fetch, wait_for_connection - see
        # CONTROLLER_ONLY_PLUGINS' own comment) never runs on the
        # remote host at all, so pre-uploading its binary there was
        # pure waste for fetch and actively WRONG for
        # wait_for_connection specifically: this whole batch-upload
        # pass runs once, up front, before any task executes - forcing
        # an SSH connection+upload attempt against a host
        # wait_for_connection: exists specifically to handle being
        # temporarily UNREACHABLE (the "just triggered a reboot" idiom)
        # defeats its entire purpose, failing the play outright with
        # "Failed to upload ... Connection reset by peer" the instant
        # the connection is actually down, before the task that would
        # have waited for it patiently ever got a chance to run.
        next if controller_only?(task.module_name)

        # delegate_to: - a delegated task's module never dispatches through
        # the ORIGIN host's connection (Ansible transfers a module to
        # wherever it actually executes, lazily, and a delegate never
        # borrows the origin's connection plugin), so pre-uploading its
        # binary to the origin was not just waste: an origin that is
        # unreachable got marked UNREACHABLE here before any task ran,
        # and every task then reported unreachable WITHOUT its own
        # `when:` ever being evaluated - where Ansible happily skips the
        # when:-false delegated tasks and runs the when:-true ones on the
        # delegate (guidugli.firewall's detect_sshd_port prologue, issue
        # #352: `wait_for ... delegate_to: localhost` guarded by
        # `when: ansible_connection | default('ssh') in [...]` on a play
        # whose origin host is down, which is exactly the situation that
        # prologue exists to detect). A remote delegate's own upload
        # happens lazily at its first dispatch (ensure_uploaded), where a
        # transport failure fails that one task the way Ansible does
        # instead of poisoning the whole host up front.
        next if task.delegate_to

        required.add(simple_plugin_name(task.module_name))
      end
      false
    end

    # The modules that deliberately break the current connection (see
    # collect_required_plugins' own comment): everything after one must
    # upload lazily at its task, as ansible does.
    private def self.connection_wait_barrier?(task : Task) : Bool
      task.module_name.in?("wait_for_connection", "ansible.builtin.wait_for_connection",
        "reboot", "ansible.builtin.reboot")
    end

    # Exit code the round-trip-1 script in upload_plugins_to_host
    # uses for a foreign-owned or symlinked staging tree (75, distinct
    # from ssh's 255 and from any `mkdir` failure).
    STAGING_UNSAFE_EXIT_CODE = 75
    # A staging command failed on the target; its own text is on stderr.
    STAGING_FAILED_EXIT_CODE = 71

    # Upload a set of plugins to a specific host.
    #
    # Collapsed to 3 SSH round trips total (was 2N+1): one to mkdir +
    # dump every existing remote .md5 in one pass, one rsync/scp transfer
    # for whatever needs uploading, one to write all the new .md5 files.
    private def self.upload_plugins_to_host(host : Host, plugin_names : Array(String), conn : ConnectionSettings? = nil, vars : Hash(String, JSON::Any)? = nil) : Nil
      # Connection settings default to the HOST's own inventory-level
      # view (the pre-upload pass has no per-task vars); a per-task
      # caller (ensure_uploaded/recover_*) hands in the task's effective
      # settings so an upload for a task-level ansible_user/port lands
      # on that connection and is cached under ITS spec key.
      conn ||= ConnectionSettings.resolve(host, host.vars)
      connection_host = conn.conn_host
      host_key = conn.spec_key
      user = conn.user
      staging_user = conn.staging_user
      identity_file = conn.identity_file
      extra_args = conn.ssh_extra_options

      # Initialize plugin cache for this host
      @@uploaded_plugins[host_key] ||= Set(String).new

      staging_dir = remote_plugin_dir(staging_user)

      candidates = plugin_names.reject { |name| @@uploaded_plugins[host_key].includes?(name) }
      return if candidates.empty?

      # A previous run already verified these exact binaries on
      # this host, so skip the listing round trip entirely. If that
      # belief turns out to be wrong, #recover_missing_plugin! catches
      # it at dispatch time and re-uploads - which is what makes this an
      # optimization rather than a correctness bug.
      if host_state_satisfies?(host_key, candidates)
        candidates.each { |name| @@uploaded_plugins[host_key].add(name) }
        return
      end

      # Round trip 1: create the staging hierarchy and dump every existing
      # remote .md5 in one pass, so we don't need one `cat` per plugin to
      # check it. The creation is HARDENED, not a bare mkdir: /var/tmp is
      # sticky-world, so a pre-existing foreign-owned or symlinked
      # component means a local user planted (or could plant) binaries
      # here - fail the run loudly rather than execute anything from it.
      # On a clean host the checks are two stat calls; mode 0711 keeps the
      # dir traversable for a `become_user:` exec but never listable or
      # writable by anyone but the connecting user.
      staging_base = File.dirname(staging_dir)
      q_dir = Shell.single_quote(staging_dir)
      q_base = Shell.single_quote(staging_base)
      list_script = <<-SCRIPT
        #{RemoteStaging.staging_check_functions}
        for D in #{q_base} #{q_dir}; do
          if krikri_staging_unsafe "$D"; then
            echo "KRIKRI-STAGING-UNSAFE: #{q_base} is foreign-owned (owner uid $(krikri_owner_uid "$D" 2>/dev/null), connecting user uid $(id -u)) or a symlink on this host" >&2
            exit #{STAGING_UNSAFE_EXIT_CODE}
          fi
        done
        mkdir -p #{q_dir} || exit #{STAGING_FAILED_EXIT_CODE}
        for D in #{q_base} #{q_dir}; do
          if [ -L "$D" ] || [ "$(krikri_owner_uid "$D")" != "$(id -u)" ]; then
            echo "KRIKRI-STAGING-UNSAFE: #{q_base} changed owner mid-setup (now owner uid $(krikri_owner_uid "$D" 2>/dev/null), connecting user uid $(id -u))" >&2
            exit #{STAGING_UNSAFE_EXIT_CODE}
          fi
          chmod 711 "$D"
        done
        for f in #{q_dir}/*.md5; do
          [ -f "$f" ] && [ -x "${f%.md5}" ] && echo "$(basename "$f" .md5) $(cat "$f")"
        done
        # Issue #1 (arch awareness): probe the target's CPU architecture
        # on the SSH channel this round trip already opened - the marker
        # prefix can't collide with a "<plugin> <md5>" line above.
        echo "KRIKRI-ARCH $(uname -m 2>/dev/null)"
        echo "KRIKRI-OS $(uname -s 2>/dev/null)"
        true
        SCRIPT
      remote_md5s = Hash(String, String).new
      list_result = SSHManager.exec_script(connection_host, user, list_script, conn.port, identity_file: identity_file, extra_args: extra_args, ssh_executable: conn.ssh_executable, connection: conn)
      if list_result[:exit_code] == STAGING_UNSAFE_EXIT_CODE
        # Ownership alone cannot tell a planted tree from a benign
        # leftover: a krikri run under ANOTHER local user (a sudo'd
        # benchmark or test suite leaves its own root-tagged tree behind)
        # creates exactly the same shape. Both are refused - that is
        # CVE-2014-3498's pre-creation attack and the check must not be
        # weakened - so the message has to carry enough (who owns it,
        # what to do) for an operator to clear a stale tree themselves
        # (issue #2849: a foreign `.krikri-playbook-root-<hash>` wedged
        # every test connecting as root).
        reason = list_result[:stderr].strip
        reason = reason.sub("KRIKRI-STAGING-UNSAFE: ", "")
        reason = "a foreign-owned or symlinked staging dir" if reason.empty?
        raise PluginStagingRefusalError.new("Refusing to use plugin staging dir #{staging_base} on #{connection_host}: " \
                                            "#{reason}. #{staging_refusal_remedy(staging_base)}")
      end
      # This listing is the task's FIRST remote operation (Ansible's
      # equivalent is the tmpdir creation exec), so a transport failure
      # here is the connection error Ansible reports - its unreachable
      # msg embeds this dial's own stderr (issue #1697). Carrying on to
      # rsync/scp instead lost it: those dials race the dead master's
      # control socket and answer "Shared connection ... closed.".
      if SSHManager.connection_level_failure?(list_result[:exit_code], list_result[:stderr], list_result[:stdout])
        # No local placeholder when both streams are empty: ansible's
        # unreachable msg carries only what ssh itself printed, so a
        # silent death leaves the "... over ssh:" tail empty (issue
        # #2106).
        detail = {list_result[:stderr], list_result[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
        raise SSHManager::SshTransportFailureError.new(detail)
      end
      if list_result[:exit_code] == STAGING_FAILED_EXIT_CODE
        # No staging dir (a full disk, a read-only filesystem): ansible's
        # failed tmpdir creation is unreachable too (issue #3595).
        probed_tmpdir = ansible_tmpdir_probe(conn, host, vars)
        SSHManager.exec_script(
          connection_host,
          user,
          RemoteStaging.tmpdir_sweep_command(probed_tmpdir),
          conn.port,
          identity_file: identity_file,
          extra_args: extra_args,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
        detail = {list_result[:stderr], list_result[:stdout]}.map(&.strip).find { |text| !text.empty? } || "staging command failed"
        raise SSHManager::RemoteStagingFailureError.new(detail)
      end
      target_arch : String? = nil
      target_os = ""
      list_result[:stdout]
        .each_line do |line|
          if line.starts_with?("KRIKRI-ARCH ")
            probed = normalize_arch(line.byte_slice("KRIKRI-ARCH ".size))
            target_arch = probed unless probed.empty?
          elsif line.starts_with?("KRIKRI-OS ")
            target_os = line.byte_slice("KRIKRI-OS ".size).strip
          else
            name, _, md5 = line.strip.partition(' ')
            remote_md5s[name] = md5 unless name.empty?
          end
        end
      # A target on another OS than the controller gets an "<os>-<arch>" key.
      if arch = target_arch
        target_arch = platform_key(arch, target_os)
      end
      # Remember the probe for every later call this process makes for
      # this host (and let record_host_state persist it for warm runs).
      @@host_arch[host_key] = target_arch if target_arch

      # Local digest computed exactly once per plugin *per run* (streamed,
      # not loaded fully into memory), memoized in @@local_md5_cache so a
      # second host reuses it, and reused for both the compare and the
      # eventual .md5 write.
      local_paths = Hash(String, String).new
      local_md5s = Hash(String, String).new
      candidates.each do |plugin_name|
        # The arch probed above decides WHICH local binaries get
        # compared and uploaded - a different-arch target needs the
        # plugins-<arch>/ build (or fails here with the actionable
        # PluginArchUnsupportedError, before any multi-MB upload of a
        # binary the target could never execute).
        path = get_local_plugin_path(plugin_name, target_arch)
        local_paths[plugin_name] = path
        local_md5s[plugin_name] = cached_md5(path)
      end

      plugins_to_upload = candidates.select do |plugin_name|
        remote_md5s[plugin_name]? != local_md5s[plugin_name]
      end
      already_present = candidates - plugins_to_upload
      already_present.each { |name| @@uploaded_plugins[host_key].add(name) }

      # Everything we just confirmed present is worth remembering for
      # the next run, whether or not anything needed uploading.
      verified = Hash(String, String).new
      already_present.each { |name| verified[name] = local_md5s[name] }
      record_host_state(host_key, verified, target_arch) unless verified.empty?

      return if plugins_to_upload.empty?

      # Most of plugins_to_upload are typically hardlinks to the same
      # local fat-plugin binary (build.sh's build_fat_plugin - see
      # get_local_plugin_path, which returns whatever real path is on
      # disk for that name, hardlink or not) and therefore share an
      # identical md5. Uploading "N module names" used to mean "N
      # transfers of that same multi-MB payload" - group by md5 first so
      # only one representative name per unique md5 actually crosses the
      # wire; every other name sharing that md5 is materialized on the
      # remote side afterward (round trip 3) via a cheap same-filesystem
      # `ln`, not a second transfer.
      #
      # That alone isn't enough for a role using include_tasks:/
      # import_role: (their contents - and therefore the modules inside
      # them - are only discovered at runtime, so PluginManager.
      # ensure_uploaded gets called separately, once per newly-discovered
      # name, each its own upload_plugins_to_host call with a single-name
      # candidate list). A grouping that only looks at THIS call's own
      # candidates never learns that an earlier, separate call already
      # uploaded byte-identical content under a different name - real bug
      # found live-benchmarking willshersystems.sshd (round-independent
      # of a correctness round, found chasing a perf number): 5 separate
      # ensure_uploaded calls for one play, each re-transferring the same
      # ~9 MB fat binary under its own new name, 8 physically distinct
      # remote copies of identical content confirmed via `ls -i` (same
      # size, different inodes) - worse than the pre-fat-binary baseline
      # for exactly this role shape. Fixed by checking round trip 1's
      # FULL remote `.md5` listing (already dumps every existing name,
      # not just this call's candidates) for a content match first - a
      # name whose md5 already exists remotely under ANY name needs no
      # transfer at all, this call or any prior one.
      remote_name_by_md5 = Hash(String, String).new
      remote_md5s.each { |name, md5| remote_name_by_md5[md5] ||= name }

      by_md5 = Hash(String, Array(String)).new { |hash, key| hash[key] = [] of String }
      plugins_to_upload.each { |name| by_md5[local_md5s[name]] << name }

      # Groups whose content has no remote match anywhere yet - these are
      # the only ones that need a real transfer; their first name becomes
      # the source every other name (in this group, or a same-md5 group
      # with no remote match) links from.
      needs_transfer = by_md5.reject { |md5, _| remote_name_by_md5.has_key?(md5) }
      representatives = needs_transfer.map { |_, names| names.first }

      if representatives.empty?
        puts "   → All #{plugins_to_upload.size} module name(s) already present remotely under a different name - linking only, no transfer".colorize(:cyan) if @@verbose
        rsync_ok = true
      else
        # Round trip 2: transfer only the representatives that genuinely
        # need it.
        puts "   → Uploading #{representatives.size} distinct plugin binar#{representatives.size == 1 ? "y" : "ies"} (#{plugins_to_upload.size} names) to #{connection_host} via rsync".colorize(:cyan) if @@verbose

        local_plugin_paths = representatives.map { |name| local_paths[name] }
        rsync_ok = SSHManager.rsync_upload_batch(
          connection_host,
          user,
          local_plugin_paths,
          staging_dir,
          conn.port,
          mode: 0o755,
          identity_file: identity_file,
          extra_args: extra_args,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )

        unless rsync_ok
          puts "   → Rsync unavailable, using scp for #{representatives.size} plugin binaries".colorize(:yellow) if @@verbose
          representatives.each do |plugin_name|
            # mode: nil - the per-file `chmod 755` this used to do was a
            # whole extra SSH round trip *per plugin* (88 of them for a
            # 44-plugin cold upload). One `chmod` for the batch is folded
            # into round trip 3 below instead.
            SSHManager.upload(
              connection_host,
              user,
              local_paths[plugin_name],
              "#{staging_dir}/#{plugin_name}",
              conn.port,
              mode: nil,
              identity_file: identity_file,
              extra_args: extra_args,
              ssh_executable: conn.ssh_executable,
              connection: conn
            )
          end
        end
      end

      # Round trip 3: materialize every non-source name from its group's
      # source - either a pre-existing remote name found above (no
      # transfer needed at all) or the freshly-uploaded representative
      # (`ln` first, since the staging dir is one directory so a
      # hardlink always applies; `cp -p` only as a fallback for whatever
      # non-POSIX-hardlink edge case might exist on an unusual remote
      # filesystem) - write every name's own .md5 (so a later run's
      # remote_md5s lookup - round trip 1 above - still matches per name,
      # not just per source), plus, on the scp path, the single chmod
      # that covers everything scp just wrote (rsync already applied
      # mode 0o755 during the transfer).
      write_script = String.build do |str|
        if !rsync_ok && !representatives.empty?
          representatives.each do |plugin_name|
            str << "chmod 755 " << Shell.single_quote("#{staging_dir}/#{plugin_name}") << " || exit #{STAGING_FAILED_EXIT_CODE}\n"
          end
        end
        by_md5.each do |md5, names|
          source = remote_name_by_md5[md5]? || names.first
          names.each do |name|
            next if name == source
            str << "ln -f " << Shell.single_quote("#{staging_dir}/#{source}") << " " << Shell.single_quote("#{staging_dir}/#{name}") << " 2>/dev/null || cp -p " << Shell.single_quote("#{staging_dir}/#{source}") << " " << Shell.single_quote("#{staging_dir}/#{name}") << "\n"
          end
        end
        plugins_to_upload.each do |plugin_name|
          str << "echo " << Shell.single_quote(local_md5s[plugin_name].to_s) << " > " << Shell.single_quote("#{staging_dir}/#{plugin_name}.md5") << "\n"
        end
      end
      finish = SSHManager.exec_script(connection_host, user, write_script, conn.port, identity_file: identity_file, extra_args: extra_args, ssh_executable: conn.ssh_executable, connection: conn)
      # A connection lost here leaves a plugin that is not executable. It must
      # not be recorded as uploaded, or every later run would fail on it.
      unless finish[:exit_code] == 0
        detail = {finish[:stderr], finish[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
        raise SSHManager::SshTransportFailureError.new(detail) if SSHManager.connection_level_failure?(finish[:exit_code], finish[:stderr], finish[:stdout])
        raise SSHManager::RemoteStagingFailureError.new(detail)
      end

      plugins_to_upload.each { |name| @@uploaded_plugins[host_key].add(name) }

      # Freshly uploaded binaries are verified-by-construction,
      # so record them too - otherwise the run after a version bump
      # would still pay the listing round trip.
      just_uploaded = Hash(String, String).new
      plugins_to_upload.each { |name| just_uploaded[name] = local_md5s[name] }
      record_host_state(host_key, just_uploaded, target_arch)

      verb = rsync_ok ? "Successfully uploaded" : "Uploaded"
      via = rsync_ok ? "" : " via scp"
      puts "   ✓ #{verb} #{representatives.size} plugin binar#{representatives.size == 1 ? "y" : "ies"} covering #{plugins_to_upload.size} module names#{via}".colorize(:green) if @@verbose
    end

    private def self.ansible_tmpdir_probe(conn : ConnectionSettings, host : Host, vars : Hash(String, JSON::Any)?) : String
      basetmpdir = expand_remote_tmp_base(conn, host, vars)
      basefile = PluginHelpers::ScriptRemoteStaging.tmp_dir_name
      command = RemoteStaging.make_tmp_path_command(basetmpdir, basefile)
      result = SSHManager.exec_script(
        conn.conn_host,
        conn.user,
        command,
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
      unless result[:exit_code] == 0
        # ansible's ssh plugin books a transport-level death (a 255 with no
        # NOT_SSH_ERROR signature, or a connect-failure stderr) before
        # _make_tmp_path ever sees the result; connection_level_failure? is
        # the same rule (#1697).
        if SSHManager.connection_level_failure?(result[:exit_code], result[:stderr], result[:stdout])
          detail = {result[:stderr], result[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
          raise SSHManager::SshTransportFailureError.new(detail)
        end
        # Otherwise book ansible-core 2.21.6 ActionBase._make_tmp_path's own
        # error handling for the failed command, verbatim: the rc==5
        # ("Authentication failure."), rc==255-over-ssh ("SSH encountered an
        # unknown error...") and ENOSPC (the remote stderr verbatim)
        # branches, the default tmpdir-creation wording, and the
        # stdout/stderr appends (issue #3856). The transport gate mirrors
        # ansible's `transport in ('ssh',)`; the verbosity is the -v count.
        raise SSHManager::RemoteStagingFailureError.ansible_tmpdir_failure(
          command,
          result[:exit_code],
          result[:stdout],
          result[:stderr],
          !conn.ssm?,
          RunOptions.verbosity,
        )
      end
      "#{basetmpdir}/#{basefile}"
    end

    private def self.remote_tmp_base(host : Host, vars : Hash(String, JSON::Any)?) : String
      sources = [] of Hash(String, JSON::Any)
      sources << RunOptions.extra_vars
      sources << vars if vars
      sources << host.vars
      sources.each do |source|
        configured = source["ansible_remote_tmp"]?.try(&.as_s?)
        next if configured.nil? || configured.empty? || configured == Krikri::NONE_SENTINEL
        return configured
      end
      setting = AnsibleConfig.remote_tmp_setting
      setting && !setting.empty? ? setting : "~/.ansible/tmp"
    end

    private def self.expand_remote_tmp_base(conn : ConnectionSettings, host : Host, vars : Hash(String, JSON::Any)?) : String
      base = remote_tmp_base(host, vars)
      return base unless base.starts_with?('~')
      head, tail = base.split('/', 2)
      expand_path = head == "~" ? "~#{conn.user}" : head
      result = SSHManager.exec_script(
        conn.conn_host,
        conn.user,
        RemoteStaging.expand_user_command(expand_path),
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
      if result[:exit_code] != 0 &&
         SSHManager.connection_level_failure?(result[:exit_code], result[:stderr], result[:stdout])
        detail = {result[:stderr], result[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
        raise SSHManager::SshTransportFailureError.new(detail)
      end
      stripped = result[:stdout].strip
      fragment = stripped.empty? ? nil : stripped.lines.last?
      if fragment.nil? || fragment.empty?
        pwd = SSHManager.exec_script(
          conn.conn_host,
          conn.user,
          RemoteStaging.pwd_command,
          conn.port,
          identity_file: conn.identity_file,
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )[:stdout].strip
        fragment = pwd.empty? ? base : pwd
      end
      return fragment if tail.nil? || tail.empty?
      fragment.ends_with?('/') ? "#{fragment}#{tail}" : "#{fragment}/#{tail}"
    end
  end
end
