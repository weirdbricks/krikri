#!/usr/bin/env crystal

# krikri-playbook - Fast Ansible-compatible automation tool
# Main CLI entry point

# Broken-pipe stdio behavior on Crystal 1.22+ (see the file for why):
require "./src/krikri/stdio_pipe_guard"
# ETXTBSY fork/exec race retry for every Process spawn (see the file).
require "./src/krikri/process_spawn_retry"
# Ansible's command children start with SIGPIPE/SIGXFSZ at their defaults (see the file).
require "./src/krikri/child_signal_defaults"
# Keep Boehm GC's harmless finalization-cycle warning out of stderr (see the
# file for why).
require "./src/krikri/gc_warning_guard"

# Must be required first: redefines top-level puts/print to route
# through Krikri::OutputRouting, which --forks's per-host fan-out
# uses to buffer output per fiber. Everything else in the program still
# writes straight to the real STDOUT (a fiber with no redirect
# registered falls through unchanged) - this only matters once a
# --forks > 1 run is actually in flight.
require "./src/krikri/output_banner"
require "./src/krikri/profile_tasks"
require "./src/krikri/oneline_output"
require "./src/krikri/playbook_deadline"
require "./src/krikri/strategy_retry_fallback"
require "./src/krikri/run_options"
require "./src/krikri/task_executor/output_routing"

require "option_parser"
require "colorize"
require "json"
require "./src/krikri/version"
require "./src/krikri/yaml_bigint"
require "./src/krikri/unsafe_values"
require "./src/krikri/timing_profile"
require "./src/krikri/playbook_parser"
require "./src/krikri/callback_plugin_loader"
require "./src/krikri/collection_index"
require "./src/krikri/tag_filter"
require "./src/krikri/extra_vars_parser"
require "./src/krikri/task_lister"
require "./src/krikri/start_at_filter"
require "./src/krikri/cli_options"
require "./src/krikri/serial_batches"
require "./src/krikri/vars_prompt"
require "./src/krikri/inventory_parser"
require "./src/krikri/host_pattern_match"
require "./src/krikri/task_executor"
require "./src/krikri/ssm_rsync_rsh"
require "./src/krikri/vault"
require "./src/krikri/vault_cli"
require "./src/krikri/ansible_config"
require "./src/krikri/adhoc_cli"

# `setsid(2)` is missing from Crystal's LibC bindings. A top-level
# re-opened `lib LibC` only adds to the namespace already in play (the
# same pattern facts_gatherer.cr uses for the plugin binary).
lib LibC
  fun setsid : Int32
end

module Krikri
  # The krikri-playbook CLI itself: option parsing, inventory and playbook
  # load, the per-play execution loop, and the end-of-run recap and exit-code
  # ladder. The entry-point file requires the pieces and calls .run.
  module PlaybookCli
    # ansible-playbook warns once per unmatched host-pattern token in a
    # play's `hosts:` - in execution AND in every listing mode (verified
    # against 2.21.6). Emitted through ResultDisplay, not a raw STDERR.puts,
    # because Ansible's Display dedupes identical warning lines across the
    # whole run: the same token warned by a lookup and by a play's hosts:
    # field prints once.
    def self.warn_unmatched_play_patterns(inventory : Krikri::Inventory, play : Krikri::Play, warned : Set(String)) : Nil
      hosts_field = play.hosts
      pattern = hosts_field.is_a?(Array) ? hosts_field.join(":") : hosts_field
      Krikri::HostPatternMatch.unmatched_terms(inventory, pattern).each do |term|
        message = "Could not match supplied host pattern, ignoring: #{term}"
        next unless warned.add?(message)
        Krikri::ResultDisplay.emit_display_warning(message)
      end
    end

    # Resolves --limit against the whole inventory and returns the host names it
    # selects. Ansible validates the limit before it touches a play: one warning
    # per token that matches nothing, then the fatal "leaves us with no hosts to
    # target" error (rc 1) when the limit as a whole selects no host at all.
    # Verified against ansible-core 2.21.6: a real run and every listing mode
    # (--list-hosts/--list-tasks/--list-tags/--syntax-check) abort the same way,
    # before any play-pattern warning or listing line.
    def self.limit_host_names(inventory : Krikri::Inventory, limit_hosts : String) : Set(String)
      Krikri::HostPatternMatch.unmatched_terms(inventory, limit_hosts).each do |term|
        Krikri::ResultDisplay.emit_display_warning("Could not match supplied host pattern, ignoring: #{term}")
      end

      limited = inventory.get_hosts(limit_hosts)
      if limited.empty?
        STDERR.puts "[ERROR]: Specified inventory, host pattern and/or --limit leaves us with no hosts to target.".colorize(:red)
        exit 1
      end
      limited.map(&.name).to_set
    end

    # A play that wrote an always-post-validated keyword real's boolean()/
    # float() refuses: the same two-link error block ansible-core prints on
    # stderr for a Play.post_validate failure ("Error processing keyword
    # 'X'." chained to "The value ... could not be converted to '<type>'."),
    # each link pointing at the keyword's value, then the parser-error exit
    # code.
    def self.fail_play_keyword(play : Krikri::Play, failure : Krikri::PlayKeywords::Failure) : NoReturn
      source_context = failure.origin.try do |(line, column)|
        path = play.source_file
        path ? Krikri::ErrorBlock.origin_context(path, line, column) : nil
      end
      outer = Krikri::ErrorBlock::Node.new(failure.keyword_message, source_context)
      inner = Krikri::ErrorBlock::Node.new(failure.conversion_message, source_context)
      outer.with_chain(Krikri::ErrorBlock::DIRECT_CAUSE, true, inner)
      Krikri::ErrorBlock.emit_stderr(outer)
      exit 4
    end

    # Real Play.post_validate walks the play's fattributes in declaration
    # order: gather_facts (a PlayKeywords failure) comes before
    # validate_argspec, which comes before force_handlers and
    # max_fail_percentage (the other PlayKeywords failures).
    def self.fail_play_post_validation(play : Krikri::Play) : Nil
      if keyword_failure = play.keyword_failure
        if keyword_failure.keyword == "gather_facts"
          fail_play_keyword(play, keyword_failure)
        end
      end
      if validate_argspec_failure = play.validate_argspec_failure
        Krikri::ErrorBlock.emit_stderr(validate_argspec_failure)
        exit 4
      end
      if keyword_failure = play.keyword_failure
        fail_play_keyword(play, keyword_failure)
      end
    end

    # Print a whole-run load refusal the way ansible does: the [ERROR] block
    # the raise site rendered when it knew the source position, or a bare
    # [ERROR] line built from the message when it did not, then exit with the
    # code real uses for this class of refusal.
    def self.exit_load_refusal(render : String?, message : String?, code : Int32) : NoReturn
      if render
        STDERR.print render
      else
        STDERR.puts "[ERROR]: #{message}".colorize(:red)
      end
      exit code
    end

    # The value ansible records for one `-i`/`--inventory` in
    # ansible_inventory_sources (and names in its per-source warnings): a path
    # is made absolute against the invocation directory, while a host-list
    # string (`-i web1,web2,`) is kept verbatim. A missing path is still
    # absolutized - real's "Unable to parse /abs/path" warning names it that
    # way (live-verified vs 2.21.6). The comma test is the same dispatch
    # InventoryParser.parse_source uses between host_list and a file/dir.
    def self.recorded_inventory_source(inv : String) : String
      inv.includes?(',') ? inv : File.expand_path(inv)
    end

    # Set one CLI-derived connection variable on every inventory host (-u's
    # friends: --private-key, --become-method, --connection-password-file,
    # -k). Call sites needing per-host bookkeeping (the -c default marker,
    # the become-password registry) keep their own loops.
    def self.apply_host_var(inventory : Krikri::Inventory, key : String, value : String) : Nil
      inventory.hosts.each_value { |host| host.vars[key] = JSON::Any.new(value) }
    end

    def self.which_path(cmd : String) : String?
      output = Process.run("which", [cmd],
        output: Process::Redirect::Pipe, error: Process::Redirect::Close) do |proc|
        proc.output.gets_to_end.strip
      end
      output.empty? ? nil : output.split("\n").first
    rescue
      nil
    end

    # The ANSIBLE_CALLBACKS_ENABLED spellings real ansible-core 2.21 resolves to
    # ansible.posix.profile_tasks: the FQCN, the legacy short name, and the
    # ansible.builtin./ansible.legacy. prefixed forms, the last three through
    # ansible_builtin_runtime.yml's redirect entry for `profile_tasks`.
    # Live-verified vs 2.21.6: with the collection present every spelling loads
    # it, and with it absent every spelling prints the same skip warning and no
    # timings.
    def self.profile_tasks_spelling?(name : String) : Bool
      {"profile_tasks", "ansible.posix.profile_tasks", "ansible.builtin.profile_tasks", "ansible.legacy.profile_tasks"}.includes?(name)
    end

    # Whether real's loader would find the plugin behind this spelling. The
    # FQCN and ansible.builtin. resolve only through the collection; the two
    # legacy spellings search the legacy callback paths first (a local
    # callback_plugins/profile_tasks.py wins over the collection, live-verified)
    # and then fall back to the same redirect.
    def self.profile_tasks_loadable?(name : String, playbook_dir : String) : Bool
      legacy_spelling = name == "profile_tasks" || name.starts_with?("ansible.legacy.")
      if legacy_spelling && Krikri::CallbackPluginLoader.find_source(name, playbook_dir)
        return true
      end
      !Krikri::CallbackPluginLoader.find_source("ansible.posix.profile_tasks", playbook_dir).nil?
    end

    # One-shot probe of the system Python for the -vv banner's version lines
    # (python version, jinja version, pyyaml/libyaml). ansible-playbook
    # derives all of these from its own interpreter; the probe reproduces the
    # same values from the same sources instead of hardcoding them. Returns
    # an empty hash when no usable python3 exists.
    def self.python_environment_probe : Hash(String, String)
      probe_script = <<-PY
        import json, os, sys
        out = {"python_version": sys.version.strip(), "python_executable": sys.executable}
        try:
            import ansible
            out["ansible_location"] = os.path.dirname(ansible.__file__)
        except Exception:
            pass
        try:
            import jinja2
            out["jinja_version"] = jinja2.__version__
        except Exception:
            pass
        try:
            import yaml
            s = yaml.__version__
            if getattr(yaml, "__with_libyaml__", False):
                try:
                    s += " (with libyaml v%s)" % yaml._yaml.get_version_string()
                except Exception:
                    s += " (with libyaml)"
            out["pyyaml_version"] = s
        except Exception:
            pass
        print(json.dumps(out))
        PY
      output = Process.run("python3", ["-c", probe_script], output: Process::Redirect::Pipe, error: Process::Redirect::Close) do |proc|
        proc.output.gets_to_end
      end
      result = Hash(String, String).new
      JSON.parse(output.strip).as_h.each do |key, value|
        result[key] = value.as_s? || value.to_s
      end
      result
    rescue
      Hash(String, String).new
    end

    # ansible-playbook's -vv/-vvv startup banner block, mirroring
    # ansible.cli.playbook's own banner: static/derivable parts are computed
    # the same way (config search order, default module/collection paths,
    # probed interpreter and library versions). A line real always prints
    # but the probe cannot derive keeps its static default (the ansible
    # python module location, Debian's dist-packages path) so the banner's
    # shape matches; any other underivable value is simply not printed.
    def self.print_startup_banner(cfg_path : String?) : Nil
      home = ENV["HOME"]? || ""
      puts "ansible-playbook [core #{Krikri::ANSIBLE_TARGET_VERSION}]"
      puts "  config file = #{cfg_path ? cfg_path : "None"}"
      module_paths = Krikri::AnsibleConfig.library_paths ||
                     ["#{home}/.ansible/plugins/modules", "/usr/share/ansible/plugins/modules"]
      puts "  configured module search path = [#{module_paths.map { |path| "'#{path}'" }.join(", ")}]"
      probe = python_environment_probe
      puts "  ansible python module location = #{probe["ansible_location"]? || "/usr/lib/python3/dist-packages/ansible"}"
      collection_paths = [ENV["ANSIBLE_COLLECTIONS_PATH"]?, "#{home}/.ansible/collections", "/usr/share/ansible/collections"].compact.reject(&.empty?)
      puts "  ansible collection location = #{collection_paths.join(":")}"
      exe = which_path("ansible-playbook")
      puts "  executable location = #{exe}" if exe
      python_exe = probe["python_executable"]?
      python_version = probe["python_version"]?
      puts "  python version = #{python_version} (#{python_exe})" if python_version && !python_version.empty? && python_exe
      if jinja_version = probe["jinja_version"]?
        puts "  jinja version = #{jinja_version}"
      end
      if pyyaml_version = probe["pyyaml_version"]?
        puts "  pyyaml version = #{pyyaml_version}"
      end
    end

    def self.run : Nil
      # Multi-call: build.sh hardlinks bin/krikri (the ad-hoc `ansible`
      # counterpart) to this binary, so the engine compiles once per build
      # instead of twice. Exec'd under that name, run the ad-hoc CLI and nothing
      # of the playbook CLI below (krikri.cr still builds the same CLI alone).
      if File.basename(PROGRAM_NAME) == "krikri"
        Krikri::AdhocCli.run
        exit 0
      end

      # ansible loads ansible.cfg, and resolves every relative path in it, from
      # the directory it was started in - before any playbook-relative chdir.
      Krikri::AnsibleConfig.base_dir = Dir.current

      # ansible-core resolves DEFAULT_FORKS (ANSIBLE_FORKS or the ini's
      # [defaults] forks) while importing its own constants module, so a value
      # its `integer` coercion refuses stops ansible-playbook with "ERROR:
      # Config 'DEFAULT_FORKS' ..." plus the import-time traceback on STDERR and
      # rc=5 - before argument parsing, so `--version` dies on one too
      # (live-verified vs 2.21.6, issue #1501). Check it first and print that
      # crash verbatim instead of running the playbook with the setting
      # silently ignored.
      if invalid_forks = Krikri::AnsibleConfig.invalid_forks_setting
        STDERR.print Krikri::AnsibleConfig.invalid_forks_crash_render(invalid_forks[0], invalid_forks[1])
        exit 5
      end

      # `krikri-playbook vault <subcommand> ...` is a completely separate CLI
      # surface from running a playbook - dispatch to it before the main
      # OptionParser even runs.
      if ARGV[0]? == "vault"
        Krikri::VaultCli.run(ARGV[1..])
        exit
      end

      # `krikri-playbook __ssm_rsync_rsh <host> <server args...>` is the rsh rsync
      # spawns for a synchronize: task against an aws_ssm host (see SsmRsyncRsh).
      # Connection settings arrive via the environment the action plugin put on
      # rsync, never on this command line.
      if ARGV[0]? == Krikri::SsmRsyncRsh::ARGV_DISPATCH
        exit Krikri::SsmRsyncRsh.run(ARGV[1..])
      end

      # `krikri-playbook __async_run <module> <config_path> <status_path> <async_seconds>`
      # is an internal-only entry point (not a user-facing subcommand):
      # TaskExecutor's async:/poll: support spawns this as a detached background
      # process to run a single module and write its result to the job's status
      # file, so the job outlives the poll loop (or the whole playbook run)
      # rather than being tied to a Fiber in the parent process. See
      # TaskExecutor#execute_async/AsyncJobs.
      if ARGV[0]? == "__async_run"
        module_name = ARGV[1]
        config_path = ARGV[2]
        status_path = ARGV[3]

        config_json = JSON.parse(File.read(config_path))
        # The connection decision must come from the config's own wire vars:
        # this Host is a bare name reconstruction with NO vars of its own, so
        # with an empty vars hash PluginManager.local_connection? has nothing
        # to read and misclassifies the invocation as remote - SSH-uploading
        # the plugin to "localhost" from a LOCAL async task (issue #677: the
        # old name shortcut masked this by treating any "localhost" as local).
        # The dispatching parent has already decided local here - the
        # controller-side execute_async path spawns __async_run only for local
        # async, and the remote path runs this same entry point ON the target
        # with with_local_connection's ansible_connection=local injected - so
        # the wire vars always carry ansible_connection=local for a __async_run
        # invocation, and the vars hash is also what Passwords.become reads
        # (WIRE_VAR_KEYS carries no password keys, so this stays nil exactly
        # as before for pruned configs).
        child_host = Krikri::Host.new(config_json["host"]?.try(&.["name"]?.try(&.as_s?)) || "localhost")
        child_vars = config_json["vars"]?.try(&.as_h?) || Hash(String, JSON::Any).new

        # ansible-core's async_wrapper enforces async: on the target itself,
        # whether or not anyone polls: it runs the module inside a supervisee
        # process group, SIGKILLs that whole group when the budget expires and
        # leaves its "Timeout exceeded" record in the job file. Without the same
        # timer a fire-and-forget job simply runs to completion - the reboot
        # idiom (`shell: sleep 2 && shutdown -r now` with `async: 1, poll: 0`)
        # really rebooted the host under this engine where real ansible kills
        # the shell before its sleep ends (issue #1899), and any
        # `async: N, poll: 0` command outlived N seconds.
        #
        # The kill targets this process's whole group so a shell module's own
        # children (`sh -c` and everything under it) die with it; setsid makes
        # this job process the leader of a fresh group before the module starts
        # its children, which is what makes that both safe and complete. The
        # controller spawns this process, so it is not a group leader yet and
        # setsid does not fail in practice; the pgid guard below keeps a failed
        # setsid from signalling an unrelated group anyway.
        if (budget = ARGV[4]?.try(&.to_i?)) && budget > 0
          ::LibC.setsid
          spawn do
            sleep budget.seconds
            begin
              # A tmp path of its own, not AsyncJobs.write_status's: the module's
              # writer can be finishing at this same instant, and two writers
              # sharing one tmp file would interleave their bytes.
              File.open("#{status_path}.timeout.tmp", "w") do |io|
                io.chmod(0o600)
                io.write(Krikri::AsyncJobs.timeout_record(Process.pid.to_i64).to_json.to_slice)
              end
              File.rename("#{status_path}.timeout.tmp", status_path)
            rescue
            end
            ::LibC.kill(-Process.pgid, Signal::KILL.value) if Process.pgid == Process.pid
            exit 1
          end
        end

        # async_wrapper gives the module a pipe for its stderr and folds whatever
        # lands there into the job file before ansible_job_id is appended
        # (`if stderr: result['stderr'] = stderr`, its own except branches carry it
        # too). That is the channel real's dnf module leaks its python-dnf
        # interpreter-probe tracebacks through (issue #2122, pacifica.
        # ansible_pacifica), so the job file - written here, the only place holding
        # both the module result and the process's stderr - is where it has to be
        # merged. async_status's own stderr/stderr_lines base keys are overlaid by
        # the wrapped result on the controller side.
        module_stderr = IO::Memory.new
        result = Krikri::PluginManager.execute_plugin(module_name, config_json, child_host, child_vars,
          stderr_capture: module_stderr)

        # as_h.dup, not JSON.parse(result.to_json).as_h: only top-level keys are
        # added below, so a shallow copy is equivalent to the round trip, and
        # the round trip's cost scales with the module's whole output.
        result_hash = result.as_h.dup
        Krikri::AsyncJobs.merge_module_stderr(result_hash, module_stderr.to_s,
          preserve_lines: result_hash.has_key?("stderr_lines"))
        # ansible-core 2.19.11's finished poll read renders as the JSON
        # boolean true, not the integer 1 (live-verified).
        #
        # File layout mirrors Ansible's async_wrapper: the module's own result dict
        # with ansible_job_id APPENDED (async_wrapper.py sets
        # result['ansible_job_id'] = jid after parsing the module output, so it
        # lands after the module's last key), and finished as the final key
        # (real adds it on read-back in async_status's module; here it doubles
        # as AsyncJobs.finished?'s completion marker). The registered poll>0
        # order this feeds - started, finished, stdout, stderr, stdout_lines,
        # stderr_lines, ansible_job_id, results_file, changed, rc, cmd, start,
        # end, delta, msg, failed for a command job - is live-verified and
        # assembled by the poll loop's wrap (executor_display_misc.cr).
        result_hash["ansible_job_id"] = JSON::Any.new(File.basename(status_path))
        result_hash["finished"] = JSON::Any.new(true)

        tmp_path = "#{status_path}.tmp"
        # Same 0600 discipline as AsyncJobs.write_status (status payloads can
        # carry module output, and the path is predictable) - the chmod must
        # happen BEFORE the bytes land, not after, or the secret-bearing tmp
        # file is briefly (here: permanently, this process then exits) 0644.
        File.open(tmp_path, "w") do |io|
          io.chmod(0o600)
          io.write(JSON::Any.new(result_hash).to_json.to_slice)
        end
        File.rename(tmp_path, status_path)
        File.delete(config_path) rescue nil
        exit
      end

      # Parse command line arguments
      playbook_file = ""
      inventory_file = "inventory.ini"
      # Whether -i was actually given. Ansible warns "Unable to parse X as
      # an inventory source" only for a source the USER named; with no -i at
      # all it simply reports that nothing was parsed. A source named by
      # ansible.cfg or ANSIBLE_INVENTORY counts as user-named too, and is
      # filled in after option parsing since -i outranks both (ansible's
      # CLI > env > ini order).
      inventory_explicit = false
      check_mode = false
      diff_mode = false
      batching_enabled = true
      # Persistent remote executor: one long-lived ssh+plugin-daemon session
      # per (host, become_user) instead of forking ssh+exec per task. Default
      # since 0.9.501, after the 10-role real-host benchmark measured ~6.3×
      # mean warm speedup with no regressions. --no-persistent-daemon goes
      # back to the per-task path for parity benchmarking or specific
      # debug/edge-case scenarios where the per-task ssh fork is actually
      # wanted; that path is also the fallback for gather_facts:, batched task
      # groups, remote async and any daemon-connection failure - so dropping
      # the flag never reduces functionality, only throughput. `become:` was
      # on that fallback list until privileged tasks got a daemon of their own.
      persistent_daemon = true
      # ansible-playbook's default is 5, but ANSIBLE_FORKS (DEFAULT_FORKS) is
      # the setting's real default and -f/--forks only overrides it. A "fork"
      # here is a Crystal fiber gated by a channel (see TaskExecutor's per-task
      # host fan-out), doing pure SSH I/O wait, not a forked Python interpreter,
      # so a much larger value (e.g. `--forks 25`) is safe and faster on big
      # inventories; it is opt-in so the default behaves (interleaving under -v,
      # target-side load) like ansible-playbook.
      forks = Krikri::AnsibleConfig.forks_setting || 5
      # ansible_forks is the resolved default when -f is absent, not a bare 5.
      Krikri::RunOptions.forks = forks
      # "implicit" (default, matching ansible-playbook): every play re-gathers
      # facts. "smart": each host is gathered at most once per run, so a
      # multi-play playbook stops paying N_plays x N_hosts fact round trips.
      # Ansible's own config source for this is ANSIBLE_GATHERING (or
      # ansible.cfg's [defaults] gathering, which AnsibleConfig does not read -
      # see ssh_manager.cr's own note on that), not a CLI flag; --gathering
      # below is this project's own pragmatic addition on top of that, and
      # wins if both are given.
      gathering = ENV["ANSIBLE_GATHERING"]?.try { |mode| mode if {"implicit", "explicit", "smart"}.includes?(mode) } || "implicit"

      # Callback-plugin emulation switches (see src/krikri/profile_tasks.cr and
      # src/krikri/oneline_output.cr for the display halves).
      #
      # ANSIBLE_CALLBACKS_ENABLED is a comma-separated list like Ansible's
      # (split on commas, whitespace stripped). Only the profile_tasks spellings
      # are emulated; every other entry is warn-and-skipped, exactly as real
      # ansible treats a callback it cannot load. The entries are resolved once
      # the playbook directory (a loader root) is known, just before the first
      # PLAY banner: that is where real's TaskQueueManager loads them, and it is
      # also where whether ansible.posix is installed can be answered, which
      # decides between the timing display and the skip warning (issue #2829).
      # Failing the whole run over a reporting plugin is worse than the missing
      # lines: the play itself is unaffected (issue #1473).
      profile_tasks_enabled = false
      callback_plugins_enabled = Krikri::AnsibleConfig.callbacks_enabled

      # ANSIBLE_STDOUT_CALLBACK / [defaults] stdout_callback: only oneline (and a
      # no-op default) is implemented. Any other value - including other valid
      # upstream stdout callbacks such as minimal or dense - errors hard rather than
      # silently producing output different from the named callback's shape. The
      # FQCN and ansible.legacy spellings are accepted the same way real 2.21
      # resolves them, and validation is deferred until execution (after --version,
      # --syntax-check, and --list-*).
      oneline_enabled = false
      # The value as configured, exactly as the user spelled it (short name or
      # FQCN): the startup deprecation names it verbatim and attributes it to the
      # variable or ansible.cfg it came from. nil when one of krikri's own flags
      # selected the callback, which has no upstream origin to report.
      oneline_configured_name : String? = nil
      oneline_origin_env : String? = nil
      oneline_origin_cfg : String? = nil
      unsupported_stdout_callback : String? = nil
      if stdout_setting = Krikri::AnsibleConfig.stdout_callback_setting
        stdout_callback, origin_env, origin_cfg = stdout_setting
        case stdout_callback
        when "oneline", "ansible.builtin.oneline", "ansible.legacy.oneline"
          oneline_enabled = true
          oneline_configured_name = stdout_callback
          oneline_origin_env = origin_env
          oneline_origin_cfg = origin_cfg
        when "default", "ansible.builtin.default", "ansible.legacy.default"
          # Matches krikri's hardcoded display exactly; accepted as a no-op.
        else
          unsupported_stdout_callback = stdout_callback
        end
      end
      # ansible-playbook's -v/-vv/-vvv/... stack into a numeric
      # verbosity level, exposed to task-param templating as the
      # ansible_verbosity magic var - found via marcinpraczko.goss-install's
      # own `when: ansible_verbosity is defined` style check, which raised
      # "'ansible_verbosity' is undefined" outright since this magic var
      # didn't exist anywhere in this engine before (Ansible always
      # defines it, defaulting to 0 with no -v at all).
      #
      # Computed here from a raw ARGV scan and then STRIPPED out of the args
      # array below, rather than left for OptionParser to dispatch:
      # Crystal's OptionParser mishandles several flags sharing the "-v"
      # prefix (a bare "-v" broke positional-arg parsing entirely once any
      # "-vv"-shaped flag was also registered). ansible-playbook accumulates
      # repeated bare `-v -v -v` the same as one stacked `-vvv`, so this sums
      # every `-v+`-shaped token's own v-count rather than taking the max.
      verbose_tokens, cli_args = ARGV.partition { |arg| arg =~ /\A-v+\z/ }
      verbosity_level = verbose_tokens.sum { |token| token.size - 1 }
      verbose = verbosity_level > 0
      # krikri's own extra -v output (statistics, host lists, upload progress) is
      # not part of ansible-playbook's output; opt in with KRIKRI_VERBOSE_EXTRAS=1.
      verbose_extras = ENV["KRIKRI_VERBOSE_EXTRAS"]? == "1"
      limit_hosts = ""
      tags = [] of String
      skip_tags = [] of String
      extra_vars_args = [] of String
      syntax_check_only = false
      list_tasks_only = false
      list_hosts_only = false
      list_tags_only = false
      start_at_task = nil.as(String?)
      force_handlers = false
      remote_user = nil.as(String?)
      private_key_file = nil.as(String?)
      connection_override = nil.as(String?)
      become_flag = false
      become_user_override = nil.as(String?)
      become_method_override = nil.as(String?)
      ask_pass = false
      ask_become_pass = false
      connection_password_file = nil.as(String?)
      become_password_file = nil.as(String?)
      flush_cache = false
      module_path_args = [] of String
      plugin_path_args = [] of String
      vault_id_args = [] of String
      vault_password_file = nil
      ask_vault_pass = false

      begin
        OptionParser.parse(cli_args) do |parser|
          parser.banner = "Usage: krikri-playbook [options] playbook.yml"

          parser.on("-i INVENTORY", "--inventory=INVENTORY", "Specify inventory file") do |inv|
            inventory_file = inv
            inventory_explicit = true
            Krikri::RunOptions.inventory_sources << recorded_inventory_source(inv)
          end

          # Ansible's own deprecated long spelling for -i/--inventory
          # (still listed in ansible-core 2.19.4's --help) - a command line
          # copied from a ansible-playbook invocation must parse here too.
          parser.on("--inventory-file=INVENTORY", "Alias for --inventory (Ansible's own deprecated spelling)") do |inv|
            inventory_file = inv
            inventory_explicit = true
            Krikri::RunOptions.inventory_sources << recorded_inventory_source(inv)
          end

          parser.on("--check", "Don't make changes; predict changes instead (dry-run)") do
            check_mode = true
          end

          parser.on("-d", "--diff", "Show file differences when changing files") do
            diff_mode = true
          end

          parser.on("--timing-profile", "Print a wall-clock attribution block after the PLAY RECAP: how much of the run went to playbook/inventory parse, plugin upload, fact gathering, each transport path (ssh fork, daemon pipe, scp/rsync, local exec) and controller-side templating/conditionals/display. Off by default; measurement itself is a bare block yield when off.") do
            Krikri::TimingProfile.enable
          end

          parser.on("--no-plugin-state-cache", "Always re-verify which plugin binaries are present on each target, instead of trusting the controller-side record of a previous run's verification. The record is TTL-bounded and self-heals if a binary turns out to be missing, so this is for debugging and for pinning down a suspected staleness problem rather than something a normal run needs.") do
            Krikri::PluginManager.host_state_cache_enabled = false
          end

          parser.on("--no-batching", "Disable batching consecutive independent tasks into fewer SSH round trips (on by default since 0.9.63)") do
            batching_enabled = false
          end

          parser.on("--persistent-daemon", "On by default since 0.9.501: keep one persistent ssh+plugin-daemon connection per remote host and become_user instead of forking ssh+exec per task, for solo (non-batched) remote tasks. The same switch also covers the local-connection daemon (one resident plugin process for ansible_connection=local tasks instead of one fork per task). Batched task groups and remote fact-gathering always use the existing per-task path regardless of this flag. Equivalent to the default; accepted for backward compatibility with playbooks/aliases that set it explicitly.") do
            persistent_daemon = true
          end

          parser.on("--no-persistent-daemon", "Opt out of the default persistent-daemon mode and use the per-task fork path instead - per-task ssh-fork for remote tasks, one plugin fork per task for local ones. Provided for parity benchmarking against the pre-daemon architecture and for hitting specific edge-case scenarios where the per-task path is actually wanted. The per-task path remains in place as the fallback for gather_facts:, batched task groups, remote async, and any daemon that could not be started, regardless of this flag.") do
            persistent_daemon = false
          end

          parser.on("-f FORKS", "--forks=FORKS", "Run each task against up to FORKS hosts concurrently (default: 5, like ansible-playbook; a \"fork\" here is a cheap fiber, not a forked Python interpreter, so larger values such as --forks 25 are fine on big inventories; --forks 1 restores one-host-at-a-time)") do |fval|
            parsed_forks = fval.to_i? || 5
            forks = parsed_forks
            Krikri::RunOptions.forks = parsed_forks
          end

          parser.on("--gathering=MODE", "Fact gathering policy, matching ansible-playbook: implicit (default, every play re-gathers), explicit (only plays with gather_facts: true), or smart (each host gathered at most once per run; use meta: clear_facts to force a re-gather)") do |mode|
            normalized = mode.strip.downcase
            unless {"implicit", "explicit", "smart"}.includes?(normalized)
              STDERR.puts "Error: --gathering must be 'implicit', 'explicit' or 'smart', got #{mode.inspect}".colorize(:red)
              exit 1
            end
            gathering = normalized
          end

          # Krikri-specific options - krikri-only convenience switches, all
          # `--krikri-` prefixed (see the namespace convention in README.md).
          parser.separator("Krikri-specific options:")

          parser.on("--krikri-profile-tasks", "Enable the ansible.posix.profile_tasks timing display: a wall-clock timestamp line under every TASK/RUNNING HANDLER banner and a TASKS RECAP block after PLAY RECAP ranking tasks by duration (slowest first). Same switch as ANSIBLE_CALLBACKS_ENABLED=ansible.posix.profile_tasks.") do
            profile_tasks_enabled = true
          end

          parser.on("-o", "--one-line", "One-line output: collapse every task result to a single `host | STATE ...` line (the oneline stdout callback's shape; no banners, no PLAY RECAP). Real ansible-playbook rejects -o - the flag is adhoc-only there (verified against 2.19.11) - so accepting it here is compatibility-safe; documented as a krikri extension, not parity. Same switch as ANSIBLE_STDOUT_CALLBACK=oneline.") do
            oneline_enabled = true
          end

          parser.on("--krikri-oneline", "Alias for -o/--one-line (the --krikri- namespace makes the extension discoverable even where upstream has no flag).") do
            oneline_enabled = true
          end

          # --verbose is -v's long spelling and counts one level like real's
          # argparse count action; bare `-v`/`-vv`/... tokens never reach
          # OptionParser (folded into verbosity_level above).
          parser.on("-v", "--verbose", "Verbose output (stacks: -vv, -vvv, ...)") do
            verbosity_level += 1
            verbose = true
          end

          parser.on("-l SUBSET", "--limit=SUBSET", "Limit to specific hosts") do |subset|
            limit_hosts = subset
          end

          parser.on("--syntax-check", "Parse the playbook and report any syntax errors, without running it") do
            syntax_check_only = true
          end
          parser.on("-u USER", "--user=USER", "Connect as this user (sets ansible_user for every host)") do |uval|
            remote_user = uval
          end
          parser.on("--private-key=FILE", "--key-file=FILE", "SSH private key to connect with (sets ansible_ssh_private_key_file)") do |fval|
            private_key_file = fval
          end
          parser.on("-c TYPE", "--connection=TYPE", "Connection type to use (sets ansible_connection): ssh (the default), local, or aws_ssm (also accepted: ansible.builtin.local, amazon.aws.aws_ssm, community.aws.aws_ssm - see README's AWS SSM Session Manager section)") do |itm|
            connection_override = itm
          end
          parser.on("-b", "--become", "Run operations with become") do
            become_flag = true
          end
          parser.on("--become-user=USER", "Become this user (default root)") do |uval|
            become_user_override = uval
          end
          parser.on("--become-method=METHOD", "Privilege escalation method to use") do |mat|
            become_method_override = mat
          end
          parser.on("-T SECONDS", "--timeout=SECONDS", "Connection timeout in seconds (default 10), applied to ssh as ConnectTimeout; aws_ssm connections take their timeout from ansible_aws_ssm_timeout instead") do |tval|
            Krikri::CliOptions.timeout = tval.to_i? || 10
          end
          parser.on("--ssh-common-args=ARGS", "Extra arguments appended to every ssh and scp invocation") do |aval|
            Krikri::CliOptions.ssh_common_args = aval
          end
          parser.on("--ssh-extra-args=ARGS", "Extra arguments appended to every ssh invocation only") do |aval|
            Krikri::CliOptions.ssh_extra_args = aval
          end
          parser.on("--scp-extra-args=ARGS", "Extra arguments appended to every scp invocation, on top of --ssh-common-args") do |aval|
            Krikri::CliOptions.scp_extra_args = aval
          end
          parser.on("--sftp-extra-args=ARGS", "Accepted for compatibility; this engine does not shell out to sftp") do |aval|
            Krikri::CliOptions.sftp_extra_args = aval
          end
          parser.on("-k", "--ask-pass", "Prompt for the connection password") do
            ask_pass = true
          end
          parser.on("-K", "--ask-become-pass", "Prompt for the privilege escalation password") do
            ask_become_pass = true
          end
          parser.on("--step", "Confirm each task before running it") do
            Krikri::CliOptions.step = true
          end
          parser.on("--connection-password-file=FILE", "--conn-pass-file=FILE", "Read the connection password from this file") do |fval|
            connection_password_file = fval
          end
          parser.on("--become-password-file=FILE", "--become-pass-file=FILE", "Read the privilege escalation password from this file") do |fval|
            become_password_file = fval
          end
          parser.on("--flush-cache", "Clear the fact cache before running") do
            flush_cache = true
          end
          parser.on("-M PATH", "--module-path=PATH", "Accepted for compatibility; modules here are compiled binaries, not a search path") do |mat|
            module_path_args << mat
          end
          # Issue #1755 - external module plugins. Deliberately NOT --module-path: that
          # is Ansible's PYTHON module path and stays accepted-and-inert here, while
          # these directories hold compiled binaries/scripts in krikri's own
          # stdin-JSON protocol.
          parser.on("--plugin-path=DIR", "Directory of externally built module plugins (repeatable; also KRIKRI_PLUGIN_PATH)") do |dir|
            plugin_path_args << dir
          end
          parser.on("--vault-id=ID", "Vault identity as label@source (a password file, or @prompt); repeatable") do |v|
            vault_id_args << v
          end
          parser.on("-C", "Don't make changes; predict them instead (short form of --check)") do
            check_mode = true
          end
          parser.on("-D", "Show file differences when changing files (short form of --diff)") do
            diff_mode = true
          end
          parser.on("-J", "--ask-vault-password", "Prompt for the vault password") do
            ask_vault_pass = true
          end
          parser.on("--start-at-task=NAME", "Start the playbook at the task with this name, skipping everything before it") do |nval|
            start_at_task = nval
          end
          parser.on("--force-handlers", "Run handlers even if a task fails, instead of dropping them") do
            force_handlers = true
          end
          parser.on("--list-hosts", "List the hosts each play would target, without running anything") do
            list_hosts_only = true
          end
          parser.on("--list-tags", "List the tags available in the playbook, without running anything") do
            list_tags_only = true
          end
          parser.on("--list-tasks", "List the tasks that would run, without running them") do
            list_tasks_only = true
          end
          parser.on("-e EXTRA_VARS", "--extra-vars=EXTRA_VARS", "Set additional variables as key=value, JSON, or @file (highest precedence; repeatable)") do |e|
            extra_vars_args << e
          end
          parser.on("--skip-tags=TAGS", "Only run tasks whose tags do NOT match these") do |tval|
            skip_tags = tval.split(",").map(&.strip).reject(&.empty?)
            Krikri::RunOptions.skip_tags = skip_tags
          end
          parser.on("-t TAGS", "--tags=TAGS", "Only run tasks with these tags") do |tval|
            tags = tval.split(",").map(&.strip).reject(&.empty?)
            Krikri::RunOptions.run_tags = tags
          end

          parser.on("--vault-password-file=FILE", "Vault password file") do |file|
            vault_password_file = file
          end

          # Ansible's own alias for --vault-password-file (ansible-core
          # 2.19.4's --help lists both spellings together).
          parser.on("--vault-pass-file=FILE", "Alias for --vault-password-file") do |file|
            vault_password_file = file
          end

          parser.on("--ask-vault-pass", "Prompt for the vault password") do
            ask_vault_pass = true
          end

          parser.on("--version", "Show version information") do
            Colorize.enabled = true if ENV["ANSIBLE_FORCE_COLOR"]? == "1"
            puts Krikri.version_info(color: Colorize.enabled?)
            exit
          end

          # The supported-module listing krikri-playbook-generator's scope
          # rotation is sourced from: the registry is the single source of truth,
          # so the generator cannot drift from what this engine actually
          # implements. JSON so a caller can consume it without parsing prose.
          parser.on("--list-modules", "Print krikri's supported module FQCNs as a JSON array and exit") do
            puts Krikri::PlaybookParser::AVAILABLE_PLUGINS.to_a.sort.to_json
            exit
          end

          parser.on("-h", "--help", "Show this help") do
            puts parser
            puts ""
            puts "Examples:"
            puts "  krikri-playbook playbook.yml"
            puts "  krikri-playbook --check --diff playbook.yml"
            puts "  krikri-playbook --no-batching playbook.yml"
            puts "  krikri-playbook --forks 10 playbook.yml"
            puts "  krikri-playbook --gathering smart playbook.yml"
            puts "  krikri-playbook -i inventory.ini playbook.yml"
            puts "  krikri-playbook --tags deploy playbook.yml"
            puts "  krikri-playbook --vault-password-file pass.txt playbook.yml"
            puts ""
            puts "Vault:"
            puts "  krikri-playbook vault encrypt|decrypt|view|encrypt_string|rekey ..."
            exit
          end

          parser.unknown_args do |args|
            if args.size == 1
              playbook_file = args[0]
            else
              puts "Error: Please specify exactly one playbook file"
              puts parser
              exit 1
            end
          end
        end
      rescue ex : OptionParser::InvalidOption
        puts "Error: #{ex.message}".colorize(:red)
        puts ""
        puts "Run 'krikri-playbook --help' for usage information"
        exit 1
      rescue ex : OptionParser::Exception
        # Parser-level failures only; anything else is a real bug and keeps its
        # backtrace instead of masquerading as a CLI error.
        puts "Error: #{ex.message}".colorize(:red)
        exit 1
      end

      # Issue #1755 - external module plugins. Resolve the roots ONCE here, before
      # the playbook is parsed (registration is how a task's module name resolves at
      # all) and before the chdir into the playbook's directory (a relative
      # --plugin-path is relative to the invocation directory, like every other
      # command-line path). Writing the resolved list back into KRIKRI_PLUGIN_PATH is
      # also what forwards it to the local `__async_run` re-invocation, which
      # re-enters this program before CLI parsing and so never sees the flag.
      Krikri::CliOptions.plugin_paths = plugin_path_args
      begin
        plugin_roots = Krikri::RuntimePluginRegistry.discovery_paths
        unless plugin_roots.empty?
          ENV["KRIKRI_PLUGIN_PATH"] = plugin_roots.join(':')
          Krikri::RuntimePluginRegistry.configure(plugin_roots)
        end
      rescue ex : Krikri::RuntimePluginRegistry::ConfigError
        STDERR.puts "[ERROR]: #{ex.message}".colorize(:red)
        exit 1
      end

      # With no -i, ansible.cfg's `[defaults] inventory` (or the env form,
      # ANSIBLE_INVENTORY) decides the inventory; -i having already won above is
      # the CLI half of ansible's CLI > env > ini order. That setting is a
      # pathlist, and real merges every entry of it just like repeated -i, so
      # every configured source becomes one (ansible_inventory_sources lists
      # them all).
      unless inventory_explicit
        if configured_inventory = Krikri::AnsibleConfig.inventory_sources
          configured_inventory.each { |configured_source| Krikri::RunOptions.inventory_sources << configured_source }
          if configured_source = configured_inventory.first?
            inventory_file = configured_source
            inventory_explicit = true
          end
        end
      end

      # One code path, two entry points: either (or both) of the env vars and
      # the krikri-only CLI switches land on the same internal enabled flags.
      Krikri::ProfileTasks.enable if profile_tasks_enabled
      Krikri::Oneline.enable if oneline_enabled
      # Test-suite-only wall-clock bound (KRIKRI_PLAYBOOK_DEADLINE_SECONDS, see
      # the file): off unless the runner sets it.
      Krikri::PlaybookDeadline.install

      extra_vars = {} of String => JSON::Any
      extra_var_origins = {} of String => Krikri::VarOrigin
      unless extra_vars_args.empty?
        begin
          extra_vars, extra_var_origins = Krikri::ExtraVarsParser.parse_with_origins(extra_vars_args)
        rescue ex : Krikri::ExtraVarsParser::Error
          puts "Error: #{ex.message}".colorize(:red)
          exit 1
        end
      end
      # The eager plugin pre-upload pass runs before TaskExecutor builds any
      # vars context; it needs this small view to honor
      # `-e ansible_connection=...` (and the other connection options).
      Krikri::RunOptions.extra_vars = extra_vars

      # Validate args
      if playbook_file.empty?
        puts "Error: Playbook file is required"
        puts "Usage: krikri-playbook [options] playbook.yml"
        puts "Try 'krikri-playbook --help' for more information"
        exit 1
      end

      # ansible-playbook prints its -v config-file line and -vv/-vvv startup
      # banner before it validates or loads anything, so a missing playbook or
      # a load refusal is preceded by them (live-verified vs 2.21.6).
      cfg_path = Krikri::AnsibleConfig.path
      if verbosity_level >= 2
        print_startup_banner(cfg_path)
      end
      if verbose
        puts cfg_path ? "Using #{cfg_path} as config file" : "No config file found; using defaults"
      end

      unless File.exists?(playbook_file)
        # Ansible's own text and stream for a missing playbook (live-verified vs
        # 2.19.11): `[ERROR]: the playbook: <path> could not be found` on
        # STDERR, exit code 1.
        STDERR.puts "[ERROR]: the playbook: #{playbook_file} could not be found".colorize(:red)
        exit 1
      end

      # ansible-playbook runs everything relative to the PLAYBOOK's own
      # directory: it chdirs there at startup (a local-connection module's cwd,
      # a relative copy:/template: dest, a lookup('file', relative) - all
      # resolve against the playbook dir, live-verified vs 2.19.11 with the
      # playbook invoked from a different cwd). Everything relative on the
      # COMMAND LINE (the playbook itself, -i, vault files) was resolved
      # against the invocation cwd before this point - expand those first.
      playbook_display_path = playbook_file
      playbook_file = File.expand_path(playbook_file)
      inventory_file = File.exists?(inventory_file) ? File.expand_path(inventory_file) : inventory_file
      if pf = vault_password_file
        vault_password_file = File.exists?(pf) ? File.expand_path(pf) : pf
      end
      # Relative entries in ANSIBLE_*_PLUGINS resolve against the invocation
      # directory here, not the playbook's, so record it before the chdir.
      Krikri::PythonFilterRunner.invocation_dir = Dir.current
      Dir.cd(File.dirname(playbook_file))

      # --vault-id label@source. The source is a password FILE, or "prompt"
      # to ask. An unlabeled `--vault-id file` is the default identity.
      vault_id_args.each do |spec|
        label, _, source = spec.partition('@')
        if source.empty?
          label, source = "default", label
        end

        secret =
          if source == "prompt"
            Krikri::VaultCli.prompt_vault_password("Vault password (#{label}): ", label)
          else
            Krikri::VaultCli.read_password_file(source, label)
          end

        Krikri::Vault.add_vault_id(label, secret)
      end

      if password_file = vault_password_file
        Krikri::Vault.password = Krikri::VaultCli.read_password_file(password_file)
      elsif ask_vault_pass
        Krikri::Vault.password = Krikri::VaultCli.prompt_vault_password
      end

      # Kept for the listing modes (--syntax-check/--list-tasks/--list-hosts/
      # --list-tags): ansible-playbook emits nothing but the listing
      # itself in those modes, and that output is routinely machine-read in
      # CI, so warnings are suppressed there.
      quiet_listing_mode = syntax_check_only || list_tasks_only || list_hosts_only || list_tags_only

      # Parse inventory
      # An unreadable source is a warning, not a fatal error (see the rescue
      # below): the begin path assigns the merged inventory, the rescue path
      # an empty one, so every later reference is to a real Inventory either
      # way.
      # Every source real would merge into its one inventory: each -i (repeatable),
      # or ansible.cfg's whole pathlist. With neither, the default path is the
      # single implicit source it always was.
      inventory_sources = Krikri::RunOptions.inventory_sources
      inventory_sources = [inventory_file] if inventory_sources.empty?
      begin
        inventory, failed_inventory_sources = Krikri::TimingProfile.measure("parse.inventory") do
          Krikri::InventoryParser.parse_sources(inventory_sources, File.dirname(playbook_file))
        end

        # One warning per source that could not be read; the sources that COULD
        # be parsed are in the merged inventory already, which is what real does
        # (INVENTORY_UNPARSED_IS_FAILED defaults to false). Every plugin that
        # tried and failed first contributes its own block, exactly as
        # inventory/manager.py reports them; the source-level line itself
        # carries no exception text (issue #2722).
        if inventory_explicit
          failed_inventory_sources.each do |failure|
            failure.attempts.each do |attempt|
              next if attempt.plugin.empty?

              STDERR.puts "[WARNING]: Failed to parse inventory with '#{attempt.plugin}' plugin: #{attempt.full_message}"
              STDERR.puts ""
              STDERR.puts "Failed to parse inventory with '#{attempt.plugin}' plugin."
              STDERR.puts ""
              # real's error_as_warning renders every exception in the cause
              # chain as its own "<<< caused by >>>" block; only the wrapper
              # carries an Origin, since that is the only exception manager tags
              # (the constructed plugin's own cause never had one).
              rendered : Krikri::InventoryParser::InventoryPluginFailure? = attempt
              while rendered
                STDERR.puts "<<< caused by >>>"
                STDERR.puts ""
                STDERR.puts rendered.message
                if origin = rendered.origin
                  STDERR.puts "Origin: #{origin}"
                end
                STDERR.puts ""
                rendered = rendered.cause
              end
            end
            STDERR.puts "[WARNING]: Unable to parse #{failure.path} as an inventory source"
          end
        end
        # A directory source reports each failing file AND itself, so "nothing
        # parsed" cannot be read off the failure count; it is the absence of a
        # top-level source with no failure of its own.
        if inventory_sources.all? { |source| failed_inventory_sources.any? { |failure| failure.path == source } }
          STDERR.puts "[WARNING]: No inventory was parsed, only implicit localhost is available"
        end

        if verbose && verbose_extras
          stats = Krikri::InventoryParser.stats(inventory)
          puts "Inventory Statistics:".colorize(:green).bold
          puts "  Hosts: #{stats["hosts"]}".colorize(:white)
          puts "  Groups: #{stats["groups"]}".colorize(:white)
          puts "  Variables: #{stats["vars"]}".colorize(:white)
          puts ""
        end

        # Show inventory warnings (Ansible emits these on stderr as
        # [WARNING]: lines) - in the listing modes too, verified against
        # 2.19.11: --syntax-check/--list-tasks print the same inventory
        # warnings before their listing.
        inv_warnings = Krikri::InventoryParser.validate(inventory)
        if !inv_warnings.empty?
          inv_warnings.each do |warning|
            STDERR.puts "[WARNING]: #{warning}"
          end
        end
      rescue ex
        # Ansible does NOT abort when an inventory source can't be read:
        # INVENTORY_UNPARSED_IS_FAILED defaults to false, so it warns, carries
        # on with an empty inventory, and leaves the implicit localhost as the
        # only reachable host - which is why `ansible-playbook play.yml` with
        # no -i at all works there and used to stop here with "Error loading
        # inventory" (the common CI shape: a `hosts: localhost` playbook and
        # no inventory file in the repo at all).
        #
        # This rescue is now only reached when merging itself fails (a
        # group_vars/host_vars file that cannot be loaded, say) - an individual
        # unreadable source is reported above and skipped.
        #
        # Note what "empty inventory" does and does not match, exactly as in
        # Ansible: `hosts: localhost` runs (Inventory#single_pattern_hosts
        # synthesizes the implicit localhost with a local connection), while
        # `hosts: all` matches nothing and the play is skipped.
        inventory = Krikri::Inventory.new

        if inventory_explicit
          inventory_sources.each do |source|
            STDERR.puts "[WARNING]: Unable to parse #{source} as an inventory source: #{ex.message}"
          end
        end
        STDERR.puts "[WARNING]: No inventory was parsed, only implicit localhost is available"
        STDERR.puts "[WARNING]: provided hosts list is empty, only localhost is available. Note that the implicit localhost does not match 'all'"
      end

      # Real -vvv prints, per inventory source, one "declined parsing" line for
      # every enabled plugin whose verify_file rejected it and then "Parsed
      # <source> inventory source with <plugin> plugin" for the one that took
      # it. The parser recorded those while it ran, so the plugin names are the
      # real dispatch result rather than a guess from the path (issue #2722).
      # Drained in every mode so no stale lines can reach a later parse.
      source_notices = Krikri::InventoryParser.drain_source_notices
      if verbosity_level >= 3
        source_notices.each { |notice| puts notice }
      end

      # --flush-cache clears any persisted fact cache before the run, so a warm
      # jsonfile cache cannot seed the first play's facts. Real does this in
      # CLI._play_prereqs: right after the inventory is built, before the
      # playbook is loaded, and therefore in the listing modes too (verified
      # against 2.21.6 for --list-hosts and --syntax-check). It clears the
      # implicit localhost entry EXPLICITLY first, because a play naming
      # localhost with no inventory host of that name runs against a host
      # inventory.list_hosts() never returns - deleting only the inventory
      # hosts left that entry behind (issue #2838).
      if flush_cache
        Krikri::FactCache.delete("localhost")
        inventory.hosts.each_key { |name| Krikri::FactCache.delete(name) }
      end

      # Parse playbook
      playbook = nil
      begin
        playbook = Krikri::TimingProfile.measure("parse.playbook") { Krikri::PlaybookParser.parse(playbook_file, become_flag, become_user_override) }

        # `meta: end_role` outside a role, or in a handler, is Ansible's own
        # PARSE-time rejection (helpers.py's load_list_of_tasks, from the
        # task's/Handler's own load - role context is known there): nothing
        # runs at all, not even a PLAY banner, and the [ERROR] block goes to
        # STDERR as `Origin: <unknown>` plus the offending object's own repr
        # ("TASK: meta (end_role)" / "HANDLER: <name>"), parser-error rc 4.
        # This engine only attaches a role's name to its tasks/handlers after
        # RoleLoader expands them, so the checks run here on the fully
        # flattened lists - before the first banner, which is what makes the
        # ordering match (issue #2633).
        playbook.plays.each do |play|
          play.handlers.each do |handler|
            next unless handler.meta? && handler.meta_action == "end_role"
            STDERR.puts "[ERROR]: Cannot execute 'end_role' from a handler".colorize(:red)
            STDERR.puts "Origin: <unknown>"
            STDERR.puts ""
            handler_prefix = handler.role_name ? "#{handler.role_name} : " : ""
            STDERR.puts "HANDLER: #{handler_prefix}#{handler.name}"
            STDERR.puts ""
            STDOUT.flush
            STDERR.flush
            exit 4
          end
          play.tasks.each do |task|
            next unless task.meta? && task.meta_action == "end_role" && task.role_name.nil?
            STDERR.puts "[ERROR]: Cannot execute 'end_role' from outside of a role".colorize(:red)
            STDERR.puts "Origin: <unknown>"
            STDERR.puts ""
            STDERR.puts "TASK: meta (end_role)"
            STDERR.puts ""
            STDOUT.flush
            STDERR.flush
            exit 4
          end
        end

        # Reaching here means the playbook parsed. A parse failure was already
        # reported and exited 4 by this block's own rescue - which is exactly
        # what ansible-playbook does for --syntax-check on a broken
        # playbook, so the failure path needs nothing extra here.
        #
        # The listing modes themselves dispatch AFTER the inventory is parsed:
        # ansible-playbook emits its inventory and unmatched-pattern
        # warnings in these modes too (verified against 2.19.11), before the
        # listing, so the dispatch sits below the inventory block.
        if verbose && verbose_extras
          stats = Krikri::PlaybookParser.stats(playbook)
          puts "Playbook Statistics:".colorize(:green).bold
          puts "  Plays: #{stats["plays"]}".colorize(:white)
          puts "  Tasks: #{stats["tasks"]}".colorize(:white)
          puts "  Handlers: #{stats["handlers"]}".colorize(:white)
          puts "  Modules used: #{stats["modules_used"]}".colorize(:white)
          puts ""
        end

        # A module with no plugin binary behind it is skipped rather than
        # aborting the run (KNOWN_MISSING.md's role-private-custom-modules
        # scope cut, so a role leaning on its own library/*.py stays
        # benchmarkable). The `validate` warnings below already NAME it ("uses
        # unimplemented plugin: x"), but the run still ended "Playbook
        # execution complete" with exit 0 - a green light to CI for what
        # ansible-playbook refuses outright with rc=4. Accumulated from each
        # play's own executor (TaskExecutor#reachable_unavailable_module_tasks:
        # a {task name, module name} pair per skipped task) after it runs, NOT a
        # static whole-playbook scan - see that getter's own comment for why: a
        # module referenced only inside a branch that's unreached on every host
        # must not count, matching Ansible's own lazy (only-if-about-to-run)
        # module resolution. Acted on at the end of the run, below.
        unavailable_modules_found = Set(Tuple(String, String)).new

        # Show warnings. Suppressed in the listing modes: ansible-playbook
        # emits only the listing plus its inventory/pattern warnings there, and
        # this output is routinely machine-read in CI.
        warnings = quiet_listing_mode ? [] of String : Krikri::PlaybookParser.validate(playbook)
        if !warnings.empty?
          warnings.each do |warning|
            # ansible-playbook says nothing about a play without tasks
            next if warning.ends_with?(" has no tasks")
            STDERR.puts "[WARNING]: #{warning}"
          end
        end
      rescue ex : Krikri::InvalidStrategyError
        # Ansible reports an unknown strategy and exits 1.
        puts "[ERROR]: #{ex.message}".colorize(:red)
        exit 1
      rescue ex : Krikri::UnexecutableStrategyPluginError
        # No ansible-playbook counterpart to match here: real loads and runs
        # the plugin. Refusing is the only outcome that keeps a play from
        # finishing with results the plugin never produced (issue #1657), so
        # exit 1 rather than the parser-error code.
        STDERR.puts "[ERROR]: #{ex.message}".colorize(:red)
        exit 1
      rescue ex : Krikri::StaticImportRoleUndefinedError
        # Ansible reports an unresolvable import_role: NAME (or *_from:) as a
        # plain undefined-variable error with exit code 1 - not the
        # parser-error 4 it uses for an import_tasks: PATH - carrying the
        # value's own Origin when the parser could locate it.
        if render = ex.render
          STDERR.print render
        else
          puts "[ERROR]: #{ex.message}".colorize(:red)
        end
        exit 1
      rescue ex : Krikri::RoleTasksFromFileError
        # A STATIC import_role: whose *_from: names a file the role does
        # not have is ansible-core's own playbook-load refusal
        # (role/__init__.py, AnsibleError in 2.21.6): a plain [ERROR]: line
        # on STDERR, rc=1, NO Origin block (live-verified vs 2.21.6 for
        # tasks_/vars_/defaults_/handlers_from alike; 2.19.11 exited 4).
        STDERR.puts "[ERROR]: #{ex.message}".colorize(:red)
        exit 1
      rescue ex : Krikri::EndRoleOutsideRoleError
        # meta: end_role outside any role is Ansible's own parse-time
        # rejection - parser-error exit code 4 (helpers.py's
        # load_list_of_tasks, verified against ansible-core 2.19.4).
        puts "[ERROR]: #{ex.message}".colorize(:red)
        exit 4
      rescue ex : Krikri::RemovedModuleError
        # A tombstoned-removed module WITH its own custom removal message
        # ("The 'X' module has been removed. ..."). Real refuses the WHOLE
        # playbook at LOAD time: rc=1 (not the generic couldn't-resolve rc=4),
        # zero tasks run, even behind `when: false`, with the [ERROR] line
        # plus the task's Origin block on STDERR (probed against 2.19.11). The
        # render was built at the parser raise site, where the source map
        # lives.
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::UnresolvedModuleError
        # A module/action name ansible's own loader cannot resolve: a
        # tombstoned-removed module (ec2_remote_facts and friends), or any
        # other name krikri's baked tables prove absent (issue #2895).
        # Ansible refuses the whole playbook at load for those, with the same
        # "[ERROR]: couldn't resolve module/action '...'" message and the
        # task's Origin block, and krikri refuses it at the same point - a
        # play real never starts must not run here. A module krikri simply has
        # not ported does NOT reach this rescue (0.9.1050): it takes the
        # executor's unavailable-module flow. 4 is Ansible's exit status for
        # exactly this error, so it is not shared with the parser-error
        # rescues below by accident. See UnresolvedModuleError's own comment.
        Krikri::WholeRunLoadRefusal.exit_with(ex)
      rescue ex : Krikri::RemovedActionError
        # A removed action plugin (`include:`) is Ansible's own rc=1
        # (verified against ansible-core 2.19.4: same "[ERROR]: The 'ansible.
        # builtin.include' action plugin has been removed" message, exit 1) -
        # NOT the parser-error 4 this engine uses for a genuine YAML/syntax
        # error or an unresolvable import_tasks:/import_role: path. Previously
        # fell through to the generic `rescue ex` below and exited 4. Found via
        # a role still using the legacy bare `include:` directive.
        # Ansible prints this refusal on STDERR with the task's Origin block
        # (live-verified vs 2.19.11), not a bare line on stdout (issue #12).
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::RoleNotFoundError
        # A `roles:` entry (play-level or a role's own meta/main.yml
        # dependency) naming a role not found on disk is Ansible's own
        # "[ERROR]: The role '<name>' was not found in: <search paths>" block
        # at rc=1, on STDERR, with an Origin block when the raise site had a
        # source position (live-verified vs 2.21.6) - not the parser-error 4
        # this engine fell back to when the missing role silently emptied the
        # whole play list ("No valid plays found"). Found via a meta/main.yml
        # dependency on a role no longer published anywhere.
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::RoleDependencyCycleError
        # A meta/main.yml dependency cycle (a role listing itself, or any
        # A->B->A chain) is Ansible's own whole-run refusal at rc=1 - Role.load
        # recurses into dependencies with no cycle check until the recursion
        # limit surfaces as an AnsibleError - on STDERR with an Origin block
        # at the dependency entry that closed the loop (live-verified vs
        # 2.19.11, issue #235). NOT the parser-error 4, and not the executor's
        # per-task include failure shapes.
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::StaticImportMissingFileError
        # import_tasks:' resolved file genuinely missing is Ansible's
        # own DataLoader AnsibleFileNotFound - on STDERR, NO Origin block, and
        # rc=1 rather than the parser-error 4 (live-verified vs 2.21.6; the
        # render is that release's single collapsed line, cause and help text
        # included).
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::StaticImportNonStringFileError
        # A non-string import_tasks: file: value is real's uncaught path_dwim
        # TypeError: the [ERROR] line plus BOTH Python tracebacks on STDERR and
        # rc=250, before any play output (live-verified vs 2.21.6, issue
        # #1122). The crash was counterfeited verbatim at the raise site; print
        # it byte for byte.
        exit_load_refusal(ex.render, ex.message, 250)
      rescue ex : Krikri::VaultFileError
        # A vault-encrypted file a play loads (a role's vars/main.yml, ...)
        # that no supplied vault secret can open is Ansible's DataLoader
        # AnsibleVaultError, NOT a parser error: the [ERROR] + Origin block
        # (path only) on STDERR and rc=1, before any play output (verified
        # vs 2.19.11 with fogartyp.oraswdb-install's own vault-encrypted
        # vars/main.yml, issue #873). The render was built at the raise
        # site; print it verbatim.
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::VarsFilesVaultError
        # A vault-encrypted vars_files entry no supplied secret can open is
        # ansible's vars-manager refusal before any PLAY output: the wrapped
        # two-level "[ERROR]: Invalid vars_files file ..." block on STDERR and
        # rc=1 (live-verified vs 2.21.6, issue #1462). Raised during play
        # finalization for a literal path; the runtime loader raises its
        # deferred shape for a fact-templated one.
        exit_load_refusal(ex.render, ex.message, ex.exit_code)
      rescue ex : Krikri::VarsFilesUnreadableError
        # A vars_files entry the loader FOUND but cannot read as a file (a
        # directory is the reachable case) is ansible's vars-manager refusal
        # before any PLAY output: the plain "[ERROR]: An error occurred while
        # trying to read the file ..." line on STDERR with parser-error rc=4
        # (live-verified vs 2.21.6, issue #1941).
        exit_load_refusal(ex.render, ex.message, 4)
      rescue ex : Krikri::PlaybookNotListError
        # A playbook document that is not a list of plays (a bare string, a
        # mapping) is Ansible's own playbook-load refusal - rendered at
        # the raise site with the document's 1:1 Origin block; on STDERR,
        # parser-error rc=4 (live-verified vs 2.19.11).
        exit_load_refusal(ex.render, ex.message, 4)
      rescue ex : Krikri::DictRoleDefinitionError
        # RoleDefinition._load_role_name's mapping-without-a-name refusal is an
        # AnsibleError (rc=1) with the entry's Origin, not a parser error
        # (issue #2839).
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::InvalidRoleDefinitionError
        # A `roles:` entry that is neither a string nor a mapping is
        # RoleInclude.load's AnsibleParserError (rc=4) - the [ERROR] block plus
        # the offending VALUE's Origin, or the bare line alone for a null entry
        # (issue #2839).
        exit_load_refusal(ex.render, ex.message, 4)
      rescue ex : Krikri::LoopPreprocessError
        exit_load_refusal(ex.render, ex.message, 1)
      rescue ex : Krikri::IncludeDirectiveError
        # Bad arguments on an include/include-role directive (include_role:/
        # import_role:/import_tasks:/include_tasks:) are Ansible's own
        # playbook-load refusal - TaskInclude.check_options / IncludeRole.load
        # run at load time, so the "[ERROR]: ..." block (with the task's
        # Origin block except for the FROM_ARGS "Expected a string" raise,
        # live-verified vs 2.19.11) prints on STDERR with rc=4 before any
        # play banner. The render was built at the raise site; print it
        # verbatim.
        exit_load_refusal(ex.render, ex.message, 4)
      rescue ex : Krikri::InvalidRegisterError
        # A non-identifier register: value (`register: '{{var}}'`) is Ansible's
        # own whole-playbook-load refusal - ansible refuses the run at task-load
        # time with rc=4 and the [ERROR]+Origin+caused-by block on STDERR, the
        # Origin pointing at the register VALUE itself (live-verified vs
        # 2.19.11). The render was built at the raise site (it needs the source
        # map); print it verbatim, falling back to the bare [ERROR] line when
        # no source position was known.
        exit_load_refusal(ex.render, ex.message, 4)
      rescue ex : Krikri::StaticImportUndefinedError
        # A static import's path referencing an undefined variable is Ansible's
        # own playbook-load refusal: the [ERROR] + Origin block on STDERR, rc=4
        # (live-verified vs 2.19.11). The render was built at the raise site (it
        # needs the source map); print it verbatim, falling back to the generic
        # parse-error print when no source position was known.
        if render = ex.render
          STDERR.print render
        else
          puts "Error parsing playbook:".colorize(:red).bold
          puts "  #{ex.message}".colorize(:red)
        end
        exit 4
      rescue ex : Krikri::RenderedError
        # Every rendered refusal carries the block to print and its exit
        # code, independent of the rescue-site class hierarchy.
        exit_load_refusal(ex.render, ex.message, ex.exit_code)
      rescue ex
        # The parse-time half of real's parser-error refusals - a task-key
        # conflict, an invalid attribute, a bad vars:/loop_control:, an
        # unresolvable module, invalid YAML - print their [ERROR]+Origin block
        # and exit 4 through the one list the runtime include-load paths read
        # too (see Krikri::WholeRunLoadRefusal).
        Krikri::WholeRunLoadRefusal.exit_with(ex) if Krikri::WholeRunLoadRefusal.handles?(ex)
        puts "Error parsing playbook:".colorize(:red).bold
        puts "  #{ex.message}".colorize(:red)
        # rc=4 is Ansible's dedicated PARSER-ERROR exit code, distinct
        # from 1 (generic error), 2 (failed hosts) and 3 (unreachable).
        # Verified against ansible-core 2.19.4: both an unparseable playbook
        # and a static import whose path references a fact (0.9.549's
        # StaticImportUndefinedError) exit 4, where this engine exited 1.
        # Note the separate "Playbook file not found" check earlier exits 1,
        # matching Ansible's own 1 for a missing playbook - that case
        # deliberately does NOT come through here.
        exit 4
      end

      # The listing modes dispatch here, after the inventory warnings:
      # ansible-playbook prints the inventory and unmatched-pattern warnings
      # before their listing (verified against 2.19.11). The dedup set is
      # shared with the execution play loop below.
      pattern_warnings = Set(String).new
      if quiet_listing_mode
        # --limit is resolved (and validated) before the listing as well: a limit
        # that selects nothing aborts ahead of any listing output - and ahead of
        # the play-pattern warnings below - exactly as a real run does, so
        # --list-hosts can never show hosts a limited run would not touch.
        limit_names = limit_hosts.empty? ? Set(String).new : limit_host_names(inventory, limit_hosts)
        listing_playbook = playbook || raise "BUG: playbook not parsed"
        listing_playbook.path = playbook_display_path
        playbook.plays.each do |play|
          warn_unmatched_play_patterns(inventory, play, pattern_warnings)
          # Real post-validates each play before it records the listing, so an
          # unconvertible keyword refuses the whole listing (rc=4, not even the
          # "playbook:" line) - the same refusal a real run makes before that
          # play's banner.
          fail_play_post_validation(play)
        end

        if syntax_check_only
          Krikri::TaskLister.syntax_check(listing_playbook)
        elsif list_tasks_only
          Krikri::TaskLister.list_tasks(listing_playbook, tags, skip_tags)
        elsif list_tags_only
          Krikri::TaskLister.list_tags(listing_playbook, tags, skip_tags)
        else
          Krikri::TaskLister.list_hosts(listing_playbook) do |play|
            matched = inventory.get_hosts(play.hosts.to_s)
            matched = matched.select { |host| limit_names.includes?(host.name) } unless limit_hosts.empty?
            matched.map(&.name)
          end
        end
        exit 0
      end

      # Real loads ANSIBLE_CALLBACKS_ENABLED's callbacks in the TaskQueueManager,
      # after the inventory and playbook have loaded and before the first PLAY
      # banner (live-verified vs ansible-core 2.21.5, including the listing
      # modes, which print no callback warning at all and have already exited
      # above). A name no loader path carries gets ansible's own warning; a
      # callback ansible could load is skipped with krikri's own line instead,
      # since this engine's display is hardcoded and cannot run it (issue
      # #1473). Either way the play runs.
      if bad_cb = unsupported_stdout_callback
        STDERR.puts "[ERROR]: Could not load '#{bad_cb}' callback plugin."
        exit 1
      end

      playbook_dir = File.dirname(playbook_file)
      callback_plugins_enabled.each do |callback|
        if profile_tasks_spelling?(callback)
          # ansible.posix ships the callback, so a controller without the
          # collection cannot load it at all: real prints the skip line and no
          # timing blocks, and emulating it there would invent output real never
          # prints (issue #2829).
          if profile_tasks_loadable?(callback, playbook_dir)
            Krikri::ProfileTasks.enable unless Krikri::ProfileTasks.enabled?
          else
            STDERR.puts "[WARNING]: Skipping callback plugin '#{callback}', unable to load"
          end
        elsif Krikri::CallbackPluginLoader.find_source(callback, playbook_dir)
          STDERR.puts "[WARNING]: Callback plugin '#{callback}' cannot be executed by krikri-playbook and is ignored."
        else
          STDERR.puts "[WARNING]: Skipping callback plugin '#{callback}', unable to load"
        end
      end

      # -u is NOT a connection variable in Ansible: it supplies only the DEFAULT
      # of the remote_user keyword, so an inventory/play/task ansible_user wins
      # over it (live-verified vs 2.21.6: `-u cliuser` against an inventory
      # `ansible_user=root` dials root, issue #2876). Writing it into
      # host.vars["ansible_user"] here clobbered that variable; RunOptions carries
      # it to ConnectionSettings (below the variable ladder) and to the executor's
      # alias synthesis instead.
      Krikri::RunOptions.remote_user = remote_user if remote_user
      if key_file = private_key_file
        apply_host_var(inventory, "ansible_ssh_private_key_file", key_file)
      end
      if conn = connection_override
        # -c sets the connection DEFAULT; a host's own ansible_connection variable
        # beats it (TaskExecutor._get_connection reads the variable over
        # play_context.connection, live-verified vs 2.21.6: `-c local` with an
        # inventory host pinned ansible_connection=ssh still dials ssh). The
        # divergence harness always runs its cases with -c local, so clobbering
        # host vars here turned every pinned-ssh delegate into a local dispatch
        # (issue #1688's corpus case is the first inventory that needs the pin to
        # survive).
        inventory.hosts.each_value do |host|
          next if host.vars["ansible_connection"]?
          host.vars["ansible_connection"] = JSON::Any.new(conn)
          # A default, not the host's own variable: real adds it only to the task
          # vars, after the `vars` snapshot exists (issue #2290).
          host.connection_from_cli = true
        end
      end
      # -b/--become and --become-user are deliberately NOT applied as
      # `ansible_become`/`ansible_become_user` host vars: Ansible's -b
      # sets an internal default, and leaves the VARIABLE unset (verified -
      # `{{ ansible_become | default(false) }}` still renders False under -b).
      # Setting the var would be visible to any playbook that reads it. They
      # are handed to the parser instead (see the parse.playbook call above),
      # which is where Ansible puts them too: base.py's become/become_user
      # FieldAttribute default is the CLI value, so a play, block or task that
      # writes its own keyword still overrides them. --become-method has no
      # play field, and ansible_become_method IS a documented Ansible variable,
      # so it stays a host var.
      if become_method_value = become_method_override
        apply_host_var(inventory, "ansible_become_method", become_method_value)
      end

      # The *-password-file flags are the non-interactive form of -k/-K.
      if conn_pw_file = connection_password_file
        apply_host_var(inventory, "ansible_password", File.read(conn_pw_file).strip)
      end
      if become_pw_file = become_password_file
        become_pw = File.read(become_pw_file).strip
        inventory.hosts.each_value { |host| Krikri::Passwords.register_cli_become_password(host.name, become_pw) }
      end

      ssh_password_answer : String? = nil
      if ask_pass
        password = Krikri::VaultCli.prompt_password("SSH password: ")
        ssh_password_answer = password
        apply_host_var(inventory, "ansible_password", password)
      end
      if ask_become_pass
        password = Krikri::VaultCli.prompt_password(Krikri::VaultCli.become_prompt(ask_pass))
        # ansible's ask_passwords prompts "BECOME password[defaults to SSH
        # password]": an empty -K answer falls back to the SSH password when -k
        # also prompted (cli/__init__.py). Either way the value reaches the
        # become layer through the registry, never as a host var - the CLI
        # become password must stay out of the template namespace (issue #1690).
        password = ssh_password_answer if password.empty? && ssh_password_answer
        inventory.hosts.each_value { |host| Krikri::Passwords.register_cli_become_password(host.name, password) }
      end

      # Register every host's connection password with the SSH layer, keyed on
      # the same (host, user, port) triple all of its ssh/scp/rsync calls
      # resolve - this is what turns -k/--connection-password-file (and an
      # inventory ansible_password/ansible_ssh_pass) into real password auth
      # instead of an inert var. Registration never raises: like ansible-core
      # 2.19 (whose default password_mechanism is ssh_askpass), a password
      # without an installed sshpass is not an error - SSHManager delivers it
      # through sshpass when available and through the SSH_ASKPASS fallback
      # when it is not.
      inventory.hosts.each_value do |reg_host|
        conn_pw = Krikri::Passwords.connection(reg_host.vars, reg_host)
        next unless conn_pw
        ssh_user = reg_host.user || Krikri::ConnectionSettings.default_connection_user
        Krikri::SSHManager.register_connection_password(reg_host.connection_host, ssh_user, reg_host.port, conn_pw)
        # get_connection_host falls back to the inventory NAME when the task's
        # vars carry no ansible_host - key both spellings so either resolves.
        Krikri::SSHManager.register_connection_password(reg_host.name, ssh_user, reg_host.port, conn_pw) if reg_host.name != reg_host.connection_host
      end

      start_at_pending = !start_at_task.nil?

      if verbose && verbose_extras
        puts "Available Hosts:".colorize(:cyan).bold
        inventory.hosts.each do |_name, host|
          # An un-set port is not "22" - it's "ssh decides" (~/.ssh/config and
          # /etc/ssh/ssh_config), so print that instead of a misleading colon.
          port_display = host.port ? ":#{host.port}" : " (ssh default port)"
          puts "  - #{host.user}@#{host.connection_host}#{port_display}".colorize(:white)
        end
        puts ""
      end

      # Set verbose mode for plugin manager
      Krikri::PluginManager.verbose = verbose && verbose_extras
      Krikri::RunOptions.verbosity = verbosity_level
      # The startup banner and config-file line already printed before the
      # playbook load; only the lines that describe the load itself remain.
      if verbosity_level >= 2
        # Real -vv prints one "statically imported: <path>" line per
        # import_tasks: file, in load order, after the config-file (and, at
        # -vvv, the Parsed inventory) lines.
        Krikri::PlaybookParser.drain_static_import_notices.each { |notice| puts notice }
        puts "Skipping callback 'minimal', as we already have a stdout callback."
        puts "Skipping callback 'oneline', as we already have a stdout callback."
      end
      Krikri::PluginManager.daemon_enabled = persistent_daemon

      # Batch upload plugins to all remote hosts before execution
      # Ansible warns at startup when a cache plugin requiring a connection
      # is configured without one - not gated on any play gathering facts.
      Krikri::FactCache.warn_missing_connection
      # This is much more efficient than uploading during task execution
      unreachable_hosts = Set(String).new
      # SSH transport error detail per host the pre-upload pass could not
      # reach - consumed by the task-level UNREACHABLE! reports so the fatal
      # line carries the real ssh error (ansible-playbook embeds it too).
      unreachable_ssh_errors = Hash(String, String).new
      if playbook
        # A host that cannot be reached is reported and EXCLUDED, not fatal:
        # ansible-playbook carries on with every other host and exits 4.
        # This used to raise, uncaught, killing the run with a stack trace and
        # discarding the reachable hosts' results entirely.
        Krikri::TimingProfile.measure("upload.plugins") do
          Krikri::PluginManager.batch_upload_plugins_for_playbook(playbook, inventory, forks,
            limit_hosts.empty? ? nil : limit_hosts)
        end.each do |name, detail|
          unreachable_hosts << name
          unreachable_ssh_errors[name] = detail
        end
      end

      # Execute playbook
      all_hosts = [] of Krikri::Host
      combined_results = Hash(String, Hash(String, Int32)).new
      # Run-scoped fact store, shared by every play's TaskExecutor in every
      # gathering mode: Ansible keeps each host's facts in memory for the
      # WHOLE run, so a fact gathered (or set_fact'd) in play 1 is still visible
      # to play 2 - directly AND through hostvars - with no fact cache configured
      # (verified against ansible-core 2.19.11). This used to be nil under the
      # default implicit mode, so every play's executor built its own per-play
      # store and cross-play facts only survived via the fact-cache plugin path.
      # Under implicit gathering each play with gather_facts: true still
      # re-gathers and merges over this store (Ansible's own re-gather
      # merges, it does not discard what earlier plays collected), while
      # --gathering smart uses the same store to skip already-gathered hosts.
      run_fact_store = Hash(String, Hash(String, JSON::Any)).new
      # Run-scoped set_fact store, shared by every play's TaskExecutor in every
      # gathering mode: Ansible ranks set_facts near the top of the
      # precedence ladder and keeps them for the whole run, so a play-2 play
      # var must not shadow a play-1 set_fact (verified against
      # ansible-core 2.19 with a two-play repro). Facts themselves stay
      # per-play under implicit gathering - only set_facts carry across.
      run_set_fact_store = Hash(String, Hash(String, JSON::Any)).new
      # Run-scoped registered-vars store, shared by every play's TaskExecutor:
      # Ansible keeps a `register:` result on the host for the whole run,
      # so play 2 can read play 1's registered var directly and through
      # hostvars[<host>] (verified against ansible-core 2.19.11). Used to be
      # per-play, so exactly those reads came back undefined.
      run_registered_store = Hash(String, Hash(String, JSON::Any)).new
      # Hosts that hard-failed (a task failed without ignore_errors:) in an
      # earlier play this run - excluded from every *remaining* play's host
      # list too, matching Ansible's own behavior (a failure removes a
      # host from the rest of the whole run, not just the play it happened
      # in). TaskExecutor's own halted_hosts is scoped to one play/one
      # instance (krikri-playbook.cr constructs a fresh one per play); this set
      # carries that forward across the per-play loop below.
      permanently_failed_hosts = Set(String).new

      # A --limit that matches nothing in the whole inventory aborts before any
      # play: one warning per unmatched pattern, then the no-hosts error, rc 1
      # (see limit_host_names, shared with the listing modes). Emitted through
      # ResultDisplay for the same reason as warn_unmatched_play_patterns:
      # Ansible's Display dedupe of identical warning lines is process-wide, so a
      # token already warned elsewhere in the run (a lookup, a play's hosts:)
      # prints once.
      limit_names = limit_hosts.empty? ? Set(String).new : limit_host_names(inventory, limit_hosts)

      # The oneline stdout callback's own startup deprecation (2.21-behavior
      # parity, not a krikri deprecation). Real loads the stdout callback when
      # the run starts - after the inventory warnings, and NOT at all for
      # --syntax-check/--list-tasks (live-verified: no deprecation line there) -
      # so it emits here, right before the first play output.
      if oneline_enabled
        Krikri::Oneline.emit_startup_deprecation(oneline_configured_name || "oneline",
          origin_env: oneline_origin_env,
          origin_cfg_path: oneline_origin_cfg)
      end

      # Real -vv prints a "PLAYBOOK: <file>" banner (basename) plus the play
      # count line (full path as given) right before the first play.
      if verbosity_level >= 2
        pb_display_name = File.basename(playbook_file)
        Krikri::OutputBanner.banner("PLAYBOOK: #{pb_display_name}")
        # Real echoes the playbook path AS GIVEN on the command line (a
        # relative one stays relative); playbook_file itself is the expanded
        # path every resolver needs.
        puts "#{playbook.plays.size} plays in #{playbook_display_path}"
      end

      playbook.plays.each do |play|
        warn_unmatched_play_patterns(inventory, play, pattern_warnings)
        # Real post-validates the play's always_post_validate keywords here,
        # before the banner and before the play's hosts are matched, and a
        # value its boolean()/float() refuses aborts the whole run.
        fail_play_post_validation(play)
        Krikri::RunOptions.play_name = play.name

        # Get hosts for this play from inventory, excluding any host that
        # already hard-failed in an earlier play this run.
        # Unreachable hosts stay IN the play: the executor reports each task
        # against them as unreachable, which is what lets a task's own
        # `ignore_unreachable:` tolerate it and carry on.
        matched_hosts = inventory.get_hosts(play.hosts.to_s)

        # --limit further restricts the play's own hosts: pattern to the
        # intersection with whatever it matches - ansible-playbook's
        # `-l`/`--limit`. Previously parsed into `limit_hosts` but never
        # actually applied anywhere, so it silently ran every play against
        # its full hosts: pattern regardless of --limit.
        unless limit_hosts.empty?
          matched_hosts = matched_hosts.select { |host| limit_names.includes?(host.name) }
        end

        hosts = matched_hosts.reject { |host| permanently_failed_hosts.includes?(host.name) }

        # `serial:` tokens are converted the moment real reaches the play: its
        # PlaybookExecutor._get_serialized_batches runs pct_to_int over them
        # BEFORE the PLAY banner is printed, so an unconvertible token takes the
        # whole run down there - rc=250, no banner for this play, earlier plays'
        # output intact - instead of after this play's tasks had run (issue
        # #1446, kpg's `serial: kpg-many`; see SerialValueError). Computing the
        # batches here is what puts that crash at the same point; the run loop
        # further down reuses them.
        batches = begin
          Krikri::SerialBatches.split(Krikri::SerialBatches.order(hosts, play.order), play.serial)
        rescue ex : Krikri::SerialValueError
          STDERR.print ex.render
          exit 250
        end

        Krikri::OutputBanner.banner("PLAY [#{play.name}]")

        if vault_error = hosts.compact_map(&.vault_error).first?
          # ansible loads a host's group_vars/host_vars when the play first
          # touches the host, which is here - after the banner, before any
          # task: one "[ERROR]" line at rc=4, no PLAY RECAP. A host whose
          # encrypted vars belong to an unrelated group never reaches this
          # (live-verified vs 2.21.6, issue #1462).
          STDERR.puts "[ERROR]: #{vault_error}".colorize(:red)
          exit 4
        end

        # hosts is matched_hosts minus any that hard-failed in an earlier play,
        # so one empty check covers both "nothing matched" and "everything
        # already failed".
        if hosts.empty?
          puts "skipping: no hosts matched".colorize(:cyan)
          next
        end

        # Track hosts for recap
        all_hosts.concat(hosts)

        if verbose && verbose_extras
          # Show connection hosts (IPs) if different from inventory names
          host_display = hosts.map { |host| host.vars["ansible_host"]?.try(&.as_s?) || host.name }.join(", ")
          puts "Hosts in play: #{host_display}".colorize(:cyan)
          puts ""
        end

        # Get tasks for this play
        tasks_to_run = play.tasks

        # Tag selection: --tags/--skip-tags plus the special tag names and the
        # magic `always`/`never` task tags. Note this runs even with NEITHER
        # flag passed, because `tags: never` must be honored on an ordinary
        # invocation - see TagFilter's own comment.
        # vars_prompt: is answered once, before the play's tasks run, and the
        # answers become play variables. A prompt does NOT override a value the
        # play already set for the same name.
        unless play.vars_prompt.empty?
          Krikri::VarsPrompt.resolve(play.vars_prompt).each do |name, value|
            play.vars[name] = value
          end
        end

        # keep_static_imports: a static import_role: statement is transparent
        # when running (real Ansible selects its loaded tasks individually) -
        # see TagFilter's own comment.
        tasks_to_run = Krikri::TagFilter.apply(tasks_to_run, tags, skip_tags, play.tags, keep_static_imports: true)

        # --start-at-task: playbook-wide, so the "still looking" state carries
        # across plays and this stops filtering once the match is found.
        if (start_at = start_at_task) && start_at_pending
          tasks_to_run, start_at_found = Krikri::StartAtFilter.apply(tasks_to_run, start_at)
          start_at_pending = false if start_at_found

          # A play with nothing left before the match contributes nothing and
          # prints nothing - ansible-playbook shows its PLAY banner and no
          # tasks; this engine simply moves on.
          next if tasks_to_run.empty?
        end

        # A task-less play still isn't a full no-op in Ansible: fact
        # gathering is a synthetic step ansible-playbook always runs
        # (unless gather_facts: false), independent of the play's own task
        # list - found with two entirely task-less placeholder roles:
        # ansible-playbook's own recap still shows `ok=1` (just "Gathering
        # Facts"). This engine's own early "Skipping play" exit below used to
        # fire regardless of gather_facts:, skipping the TaskExecutor
        # construction entirely and recapping `ok=0` - a real, if narrow,
        # divergence for any play with zero tasks and facts left enabled.
        effective_gather_facts = gathering == "explicit" ? (play.gather_facts_set? && play.gather_facts?) : play.gather_facts?
        # --tags/--skip-tags reach fact gathering too: real builds the implicit
        # "Gathering Facts" as a synthetic task tagged with the play's own tags -
        # or `always` when the play declares none - and filters it exactly like a
        # play task (executor/play_iterator.py:157-159, taggable.py's
        # evaluate_tags). Facts are therefore gathered when every play task was
        # selected out, and skipped when the gather task itself was (issue
        # #2903); a play with nothing left after that prints only its recap.
        effective_gather_facts &&= Krikri::TagFilter.implicit_gather_selected?(play.tags, tags, skip_tags)

        if tasks_to_run.empty? && !effective_gather_facts
          next
        end

        # serial: runs the WHOLE play against one batch of hosts at a time.
        # With no serial: this is a single batch of every host, exactly as
        # before.
        # Ansible aborts the ENTIRE playbook run (all remaining plays, not
        # just this one) once every host in a serial batch has newly failed or
        # gone unreachable - PlaybookExecutor.run's per-batch check
        # (failed_hosts_count == len(batch) -> break_play). A templating error
        # while resolving a play var (e.g. a play-level `vars:` entry whose
        # expression raises when read) fails every host that touches it; an
        # author relying on "a bad template value stops the run" must not see
        # krikri carry on into plays that don't depend on the broken var at all
        # (found against real infra: krikri ran the second play where
        # ansible-playbook 2.19 aborted before its PLAY banner). The rule is
        # cause-agnostic in Ansible - an ordinary module failure across
        # the whole batch aborts the run the same way - so it counts failures
        # and unreachables, not templating errors specifically; per-host
        # failures that leave part of the batch healthy (or none at all) keep
        # the run going exactly as before. end_host/end_play and
        # clear_host_errors hosts don't count as failures (see the concat
        # above), matching Ansible's TQM._failed_hosts bookkeeping.
        abort_entire_run = false
        # A play whose third-party strategy plugin this engine had to ignore
        # runs as linear; the operator's retry fallback (see
        # StrategyRetryFallback) is what keeps a retrying plugin's pass/fail
        # outcome. Read per play so a normal play never consults it.
        strategy_retry_fallback = play.ignored_strategy_plugin? ? Krikri::StrategyRetryFallback.settings : nil
        # Per-play basedirs, computed once per play; the TaskExecutor call
        # below hands the same pair to every serial batch.
        play_basedir = File.dirname(File.expand_path(play.source_file || playbook_file))
        entry_basedir = File.dirname(playbook_file)
        batches.each do |batch_hosts|
          # Per-batch deltas, mirroring PlaybookExecutor's
          # previously_failed/previously_unreachable counters: a host that was
          # already unreachable before this batch must not count toward this
          # batch's failure total.
          previously_unreachable = unreachable_hosts.size

          # Create task executor with handlers and play vars
          executor = Krikri::TaskExecutor.new(
            hosts: batch_hosts,
            # Real's strategy fans a run_once task's pending fact layers out over
            # the WHOLE play's host cache, serial batches included (issue #2841).
            play_hosts: hosts,
            tasks: tasks_to_run,
            handlers: play.handlers,
            check_mode: check_mode,
            diff_mode: diff_mode,
            verbosity: verbosity_level,
            play_vars: play.vars,
            all_role_defaults: play.all_role_defaults,
            all_role_vars: play.all_role_vars,
            play_var_origins: play.var_origins,
            all_role_default_origins: play.all_role_default_origins,
            all_role_var_origins: play.all_role_var_origins,
            # --gathering explicit gathers only for plays that actually wrote
            # `gather_facts: true`; an unset gather_facts (which defaults to true
            # under implicit/smart) means "don't" here.
            gather_facts: effective_gather_facts,
            inventory: inventory,
            inventory_path: inventory_file,
            inventory_sources: inventory_sources,
            batching_enabled: batching_enabled,
            forks: forks,
            smart_gathering: gathering == "smart",
            fact_store: run_fact_store,
            set_fact_store: run_set_fact_store,
            registered_store: run_registered_store,
            extra_vars: extra_vars,
            extra_var_origins: extra_var_origins,
            force_handlers: force_handlers || play.force_handlers?,
            vars_files: play.vars_files,
            # real resolves a play's vars_files against the directory of the file
            # the play was loaded from (VariableManager searches
            # play.get_search_path(), whose entry is the play's Origin
            # directory), so an imported play reads its vars_files beside ITS
            # own file - never the top-level playbook's, and with no fallback to
            # it (issue #2761).
            vars_files_dir: play_basedir,
            # The loader basedir is per PLAY in real too: PlaybookExecutor sets it
            # from the play's own `_included_path` (the file the play was loaded
            # from) before each play, so an imported play's `playbook_dir` - and
            # every lookup/copy src resolved from it - belongs beside its defining
            # file, not beside the entry playbook (issue #2855).
            playbook_dir: play_basedir,
            # ... but module/collection/plugin SOURCE resolution stays anchored at
            # the entry playbook's tree: real finds an imported collection's python
            # module through the collection loader the FQCN import registered, not
            # through the play's basedir.
            entry_playbook_dir: entry_basedir,
            any_errors_fatal: play.any_errors_fatal?,
            max_fail_percentage: play.max_fail_percentage,
            unreachable_hosts: unreachable_hosts,
            unreachable_ssh_errors: unreachable_ssh_errors,
            strategy: play.strategy,
            strategy_retry_fallback: strategy_retry_fallback.try(&.retries) || 0,
            strategy_retry_delay: strategy_retry_fallback.try(&.delay) || Krikri::StrategyRetryFallback::DEFAULT_DELAY,
            gather_subset: play.gather_subset,
            gather_timeout: play.gather_timeout,
            fact_path: play.fact_path,
            remote_user: play.remote_user,
            connection: play.connection,
            play_become: play.become?,
            play_become_invalid: play.become_invalid,
            play_become_origin: play.inherited_become_origins.try(&.["become"]?),
            play_become_user: play.become_user,
            play_become_flags: play.become_flags,
            play_become_method: play.become_method,
            play_become_keyword_origins: play.become_keyword_origins,
            debugger: play.debugger,
            play_invalid_keywords: play.invalid_keywords,
            play_no_log_scope: play.no_log_scope,
            playbook_file: playbook_file,
            play_source_file: play.source_file,
            play_source_line: play.source_line,
            play_throttle_value: play.throttle_value,
            play_ignore_unreachable: play.ignore_unreachable?,
            play_port: play.port,
            play_port_expr: play.port_expr,
            play_port_invalid: play.port_invalid,
            play_port_origin: play.port_origin
          )

          # Run tasks
          begin
            Krikri::TimingProfile.measure("execute", "execute") { executor.run }
          rescue ex : Krikri::TaskExecutor::ThrottleConversionFatalError
            # An unconvertible `throttle:` is real's strategy-level AnsibleError:
            # the [ERROR] block real built at the raise site goes to STDERR and
            # the whole run ends with rc=1 - no fatal: line, no PLAY RECAP
            # (live-verified vs 2.21.6, issue #1454).
            exit_load_refusal(ex.render, ex.message, 1)
          rescue ex : Krikri::TaskExecutor::StrategyOmitFatalError
            # `run_once:`/`any_errors_fatal:` templated by the linear strategy
            # resolving to omit is an uncaught AnsibleValueOmittedError: the
            # [ERROR] block goes to STDERR and the run ends with rc=1, no fatal:
            # line and no PLAY RECAP (live-verified vs 2.21.6).
            exit_load_refusal(ex.render, ex.message, 1)
          rescue ex : Krikri::TaskExecutor::BypassHostLoopFatalError
            # free/host_pinned refuses a pause:/add_host: task as it dequeues it
            # (it bypasses the host loop real's strategy relies on). That is a
            # strategy-level AnsibleError too: the [ERROR] + Origin block goes
            # to STDERR and the run ends with rc=1 - no TASK banner, no fatal:
            # line, no PLAY RECAP, and no way for ignore_errors:/when: to catch
            # it (live-verified vs ansible-core 2.21.6, issue #1810).
            exit_load_refusal(ex.render, ex.message, 1)
          rescue ex : Krikri::TaskExecutor::MetaWhenFatalError
            # A meta: task's `when:` that raised is NOT a task failure in real:
            # its strategy evaluates those conditions itself, so the exception
            # reaches the CLI and takes the run down with the [ERROR] + Origin
            # block on STDERR and rc=1 - no fatal: line, no PLAY RECAP, and no
            # rescue even under ignore_errors: true (live-verified vs
            # ansible-core 2.21.6, issue #1007). See MetaWhenFatalError's own
            # comment.
            Krikri::ErrorBlock.emit_rendered_stderr(ex.render)
            exit 1
          rescue ex : Krikri::VarsFilesVaultError
            # A vars_files path templated against host facts only resolves
            # once the play is running, so ansible's late vars-manager refusal
            # surfaces here rather than before the PLAY banner: the bare
            # reason line at rc=4, not the wrapped play-finalization block
            # (issue #1462).
            exit_load_refusal(ex.render, ex.message, ex.exit_code)
          rescue ex : Krikri::IncludeTasksNonStringFileError
            # A non-string include_tasks: file: value is real's uncaught
            # path_dwim TypeError at include-result processing time: the
            # [ERROR] line plus BOTH Python tracebacks on STDERR and rc=250,
            # after the TASK banner and with no recap (live-verified vs 2.21.6,
            # issue #1125). The crash was counterfeited verbatim at the raise
            # site; print it byte for byte.
            exit_load_refusal(ex.render, ex.message, 250)
          rescue ex : Krikri::HandlerNotFoundError
            # Ansible aborts the whole run at the notifying task, prints
            # this one line, and exits 1 with NO play recap (verified against
            # ansible-core 2.19.4) - see HandlerNotFoundError's own comment.
            # On STDERR, like every other [ERROR] display line (live-verified
            # vs 2.19.11: the not-found handler abort prints on stderr).
            exit_load_refusal(nil, ex.message, 1)
          rescue ex : Krikri::RemovedModuleError
            # Same custom-message tombstone split as the parse-time rescue
            # above: the removal message refuses the whole run, rc=1, with the
            # [ERROR] line + task Origin block on STDERR (probed against
            # 2.19.11). The exception may carry the render built at its raise
            # site; some run-time-raised instances (which no longer exist for
            # module tombstones) rendered message-only.
            exit_load_refusal(ex.render, ex.message, 1)
          rescue ex
            # Whatever a runtime-load chain let through that IS one of real's
            # parser refusals (see Krikri::WholeRunLoadRefusal) ends the run
            # here; anything else keeps propagating to the parse-time rescues
            # above.
            raise ex unless Krikri::WholeRunLoadRefusal.handles?(ex)
            Krikri::WholeRunLoadRefusal.exit_with(ex)
          end
          unavailable_modules_found.concat(executor.reachable_unavailable_module_tasks)

          # Carry any host that hard-failed in this play forward - excluded from
          # every remaining play too, not just the rest of this one. halted_hosts
          # also includes clean meta: end_host/end_play stops (ended_hosts) and
          # failures since cleared via meta: clear_host_errors
          # (cleared_error_hosts) - neither is a real failure, so both are
          # excluded here: Ansible's own documented behavior for
          #   clear_host_errors is explicitly "available for targeting in
          #   subsequent plays", and end_host/end_play's own docs are explicit
          #   that they don't fail the host either.
          failed_hosts = executor.halted_hosts - executor.ended_hosts - executor.cleared_error_hosts
          permanently_failed_hosts.concat(failed_hosts)

          # Merge this play's per-host stats into the running total (a host can
          # appear in more than one play).
          executor.results.each do |host_name, host_stats|
            if existing = combined_results[host_name]?
              host_stats.each { |key, value| existing[key] = (existing[key]? || 0) + value }
            else
              combined_results[host_name] = host_stats.dup
            end
          end

          # Whole-run abort check. Unreachable hosts land in halted_hosts too
          # (report_unreachable), so they are subtracted back out here -
          # Ansible's TQM keeps failed and unreachable in separate dicts and a
          # host newly unreachable must count once, not twice. The delta is
          # clamped at zero because an ignored unreachable now REMOVES its host
          # from the run-scoped set (the host stayed in the play, issue #1680);
          # that must not discount a failure another host booked.
          newly_unreachable = unreachable_hosts.size - previously_unreachable
          newly_unreachable = 0 if newly_unreachable < 0
          batch_failures = (failed_hosts - unreachable_hosts).size + newly_unreachable
          if batch_hosts.size == batch_failures
            abort_entire_run = true
            break
          end

          # any_errors_fatal:/max_fail_percentage: stop the whole play, so the
          # remaining serial: batches must not start either. (When those fire,
          # every batch host is halted, so the batch check above has already
          # aborted the whole run - Ansible's RUN_FAILED_BREAK_PLAY does
          # exactly that too - leaving this as the belt-and-braces path.)
          break if executor.play_aborted?
        end

        # The whole-run abort unwinds the plays loop itself, not just the
        # serial batches - the PLAY RECAP below still prints, which is what
        # ansible-playbook does on its way out with a non-zero rc.
        break if abort_entire_run
      end

      # Summary
      Krikri::OutputBanner.banner("PLAY RECAP")

      # An unreachable host still gets a recap line - `unreachable=1`, all
      # other counters zero - exactly as ansible-playbook reports it.
      unreachable_hosts.each do |name|
        next if combined_results.has_key?(name)
        combined_results[name] = {
          "ok" => 0, "changed" => 0, "unreachable" => 1, "failed" => 0,
          "skipped" => 0, "rescued" => 0, "ignored" => 0,
        }
        if host = inventory.hosts[name]?
          all_hosts << host
        end
      end

      # No task ever ran when --start-at-task matched nothing: real lists no hosts.
      # Under the oneline stdout callback the whole recap block is default-callback
      # output and does not print at all (live-verified: no PLAY RECAP lines).
      unless start_at_task && start_at_pending || Krikri::Oneline.enabled?
        Krikri::ResultDisplay.show_recap(all_hosts.uniq(&.name), combined_results)
        puts ""
      end

      # set_stats: custom stats block - ansible-playbook only prints this
      # when show_custom_stats is enabled (ansible.cfg [defaults] show_custom_stats,
      # or its ANSIBLE_SHOW_CUSTOM_STATS env var override) - off by default.
      # Both switches are read (env over ini), see AnsibleConfig.show_custom_stats.
      #
      # It belongs to the default stdout callback's own v2_playbook_on_stats,
      # which runs before the profile_tasks aggregate callback's TASKS RECAP
      # (both are called from the same stats event, stdout callback first) - so
      # it has to be emitted here, not after print_recap.
      show_custom_stats = Krikri::AnsibleConfig.show_custom_stats
      # The block is default-callback output, so the oneline stdout callback
      # suppresses it along with the rest of the recap surface.
      if show_custom_stats && !Krikri::CustomStats.empty? && !Krikri::Oneline.enabled?
        # Sorted host buckets first, then the `_run` bucket under a RUN: label -
        # real's `for k in sorted(stats.custom.keys())` with `_run` skipped there
        # and printed last. Neither the banner nor the lines take a color.
        Krikri::OutputBanner.banner("CUSTOM STATS:")
        Krikri::CustomStats.per_host_data.keys.sort!.each do |host_name|
          puts "\t#{host_name}: #{Krikri::CustomStats.dump(Krikri::CustomStats.per_host_data[host_name])}"
        end
        unless Krikri::CustomStats.global.empty?
          puts ""
          puts "\tRUN: #{Krikri::CustomStats.dump(Krikri::CustomStats.global)}"
        end
        puts ""
      end

      # The profile_tasks aggregate callback's TASKS RECAP block - after PLAY
      # RECAP and the custom stats block, and STILL printed under the oneline
      # stdout callback (which suppresses PLAY RECAP itself but not this
      # aggregate callback's own banner, live-verified).
      Krikri::ProfileTasks.print_recap unless start_at_task && start_at_pending

      # Deliberately NOT `combined_results.values.any? { failed > 0 }` - the
      # recap's own "failed" stat is a historical count that never decreases
      # (matching Ansible's own display stats), but the exit code follows
      # a SEPARATE, mutable signal Ansible tracks (TaskQueueManager's own
      # `_failed_hosts` set, which `meta: clear_host_errors` literally pops a
      # host out of - see ansible/plugins/strategy/__init__.py's own
      # `_execute_meta`). Verified live: ansible-playbook exits 0 for a
      # run whose recap shows `failed=1` on a host that was later cleared via
      # clear_host_errors. `permanently_failed_hosts` is exactly that same
      # "still failed" signal - it already excludes any host cleared via
      # clear_host_errors or cleanly ended via end_host/end_play, and
      # accumulates across every play the same way Ansible's set does.
      any_failed = !permanently_failed_hosts.empty?

      # Close any persistent daemon connections before the exit paths below -
      # a no-op when no daemon was ever opened (the Hash it iterates is simply
      # empty), so this is safe to call unconditionally.
      Krikri::SSHManager.close_all_daemons

      # The local-connection analogue: same EOF-then-poll shutdown for the
      # resident local plugin daemons (ansible_connection=local). Also a no-op
      # when no local task ever used the daemon path.
      Krikri::LocalPluginDaemon.close_all_daemons

      # Persist which plugin binaries were verified present on which hosts, so
      # the next run can skip the verification round trip. Written once here
      # rather than on every mutation - it is a cache, and losing it only costs
      # one round trip next time.
      Krikri::PluginManager.flush_host_state

      # The --timing-profile block is emitted after the recap and after the
      # daemon connections are torn down (so daemon shutdown cost is outside
      # the numbers), and before every exit path below, so a failed or
      # unreachable run still gets its profile.
      Krikri::TimingProfile.report

      # An unavailable module outranks a failed host: ansible-playbook
      # would have refused the playbook at parse time with rc=4 and never run
      # anything, so 4 is the more fundamental signal. This engine still RUNS
      # the rest of the play (the scope cut's whole point - a role using its
      # own library/*.py stays benchmarkable), so the divergence that remains
      # is "which tasks ran", not the exit status a caller sees.
      # Any unreachable host makes the run exit 4, ahead of a failed host's 2 -
      # ansible-playbook returns 4 whenever a host was unreachable,
      # whether or not other hosts also failed (verified against ansible-core
      # 2.19.4 for all-unreachable, mixed-with-ok, and mixed-with-failed).
      # The run-scoped unreachable_hosts set cannot answer this on its own: the
      # pre-upload pass adds every host it merely could not reach before any
      # task ran, and an ignore_unreachable: task then books that host ok+
      # ignored. With the flag on every task, ansible (which has no pre-upload
      # pass) exits 0, so the recap stats - the counters ansible's own rc is
      # keyed on - decide here instead (issue #1480).
      if combined_results.any? { |_name, host_stats| (host_stats["unreachable"]? || 0) > 0 }
        exit 4
      end

      unless unavailable_modules_found.empty?
        # Same wording as the parse-time check, so tooling that reads the log (the
        # role tester's COMMUNITY_MODULE_MISSING reclassification) sees which
        # TASK was dropped and for which module. The parse-time warning skips
        # these modules, so this line is the only place they show up; naming the
        # task (not just the module) is what lets the reclassification tie the
        # warning to the divergent block it explains. Sorted by module, then
        # task, so one module used by several tasks prints its lines together.
        unavailable_modules_found.to_a.sort_by { |(task_name, module_name)| {module_name, task_name} }.each do |(task_name, module_name)|
          puts "Task '#{task_name}' uses unimplemented plugin: #{module_name}"
        end
        exit 4
      end

      if any_failed
        exit 2
      end

      # --start-at-task that never matched: ansible-playbook reports it
      # after the recap and still exits 0 (verified against ansible-core
      # 2.19.4) - it is a "nothing to do" outcome, not an error code.
      if (start_at = start_at_task) && start_at_pending
        puts %([ERROR]: No matching task "#{start_at}" found. Note: --start-at-task can only follow static includes.).colorize(:red)
        exit 0
      end
    end
  end
end

Krikri::PlaybookCli.run
