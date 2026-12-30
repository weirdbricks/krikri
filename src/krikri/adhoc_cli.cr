require "option_parser"
require "colorize"
require "./version"
require "./color_mode"
require "./yaml_bigint"
require "./unsafe_values"
require "./playbook_parser"
require "./inventory_parser"
require "./host_pattern_match"
require "./cli_options"
require "./extra_vars_parser"
require "./fact_cache"
require "./vault"
require "./vault_cli"
require "./vault_secrets"
require "./task_executor"
require "./ansible_install"

# The ad-hoc CLI (`krikri`, the `ansible` counterpart) as a method, so it
# can run from two entry points: krikri.cr (its own binary, still buildable)
# and krikri-playbook.cr, which dispatches here when exec'd under the name
# `krikri`. build.sh hardlinks bin/krikri to bin/krikri-playbook, so the
# engine is compiled once instead of twice per build. The body is krikri.cr's
# former top-level script, unchanged apart from indentation; its requires stay
# in krikri.cr (a subset of krikri-playbook.cr's).
module Krikri::AdhocCli
  # ansible-core's _ACTION_ALL_INCLUDE_ROLE_TASKS: the generated ad-hoc task
  # dict omits async_val/poll for these (cli/adhoc.py _play_ds, issue #3624).
  ADHOC_INCLUDE_ROLE_TASKS = {
    "include_role", "include_tasks",
    "ansible.builtin.include_role", "ansible.builtin.include_tasks",
    "ansible.legacy.include_role", "ansible.legacy.include_tasks",
  }

  def self.run : Nil # ameba:disable Metrics/CyclomaticComplexity
    Krikri::ColorMode.apply

    pattern = ""
    module_name = "command"
    module_args = ""
    inventory_file = "inventory.ini"
    remote_user = nil
    become = false
    become_user = nil
    become_method_override = nil.as(String?)
    private_key_file = nil.as(String?)
    connection_override = nil.as(String?)
    check_mode = false
    diff_mode = false
    forks = 5
    limit_hosts = ""
    verbose = false
    # Stacked -v/-vv/-vvv verbosity, computed the same way krikri-playbook.cr
    # does: stripped out of the args array here because Crystal's OptionParser
    # treats single-dash multi-char flags like long options, and registering
    # several sharing the "-v" prefix hits real ambiguity bugs (see
    # krikri-playbook.cr's own comment on this).
    verbosity_level = ARGV.select { |arg| arg =~ /\A-v+\z/ }.sum(&.size.-(1))
    cli_args = ARGV.reject { |arg| arg =~ /\A-v+\z/ }
    ask_pass = false
    ask_become_pass = false
    ask_vault_pass = false
    connection_password_file = nil.as(String?)
    become_password_file = nil.as(String?)
    vault_id_args = [] of String
    vault_password_files = [] of String
    flush_cache = false
    list_hosts_only = false
    module_path_args = [] of String
    extra_vars_args = [] of String
    playbook_dir_override = nil.as(String?)
    task_timeout = nil.as(Int32?)
    background_seconds = 0
    poll_interval = 0
    one_line = false
    # Every -o/--one-line spelling given, in command-line order: each one
    # deprecates itself in ansible-core 2.21, naming the exact spelling (see
    # the emission right after the parser block).
    one_line_argument_names = ARGV.select { |arg| arg == "-o" || arg == "--one-line" }
    tree_dir = nil.as(String?)

    begin
      OptionParser.parse(cli_args) do |parser|
        parser.banner = "Usage: krikri <pattern> [options]"

        parser.on("-m MODULE", "--module-name=MODULE", "Module name to execute (default: command)") do |mat|
          module_name = mat
        end

        parser.on("-a ARGS", "--args=ARGS", "Module arguments") do |aval|
          module_args = aval
        end

        parser.on("-i INVENTORY", "--inventory=INVENTORY", "Specify inventory file") do |inv|
          inventory_file = inv
        end

        parser.on("-u USER", "--user=USER", "Connect as this remote user") do |uval|
          remote_user = uval
        end

        parser.on("-b", "--become", "Run operations with become (privilege escalation)") do
          become = true
        end

        parser.on("--become-user=USER", "Run operations as this user (default: root)") do |uval|
          become_user = uval
        end

        parser.on("--become-method=METHOD", "Privilege escalation method to use (sets ansible_become_method)") do |mat|
          become_method_override = mat
        end

        parser.on("--private-key=FILE", "--key-file=FILE", "SSH private key to connect with (sets ansible_ssh_private_key_file)") do |fval|
          private_key_file = fval
        end

        parser.on("-k", "--ask-pass", "Ask for the connection password") do
          ask_pass = true
        end

        parser.on("-K", "--ask-become-pass", "Prompt for the privilege escalation password") do
          ask_become_pass = true
        end

        parser.on("--connection-password-file=FILE", "--conn-pass-file=FILE", "Read the connection password from this file") do |fval|
          connection_password_file = fval
        end

        parser.on("--become-password-file=FILE", "--become-pass-file=FILE", "Read the privilege escalation password from this file") do |fval|
          become_password_file = fval
        end

        parser.on("-c TYPE", "--connection=TYPE", "Connection type to use (sets ansible_connection): ssh (the default), local, or aws_ssm (also accepted: ansible.builtin.local, amazon.aws.aws_ssm, community.aws.aws_ssm - see README's AWS SSM Session Manager section)") do |itm|
          connection_override = itm
        end

        parser.on("-T SECONDS", "--timeout=SECONDS", "Connection timeout in seconds (default 10), applied to ssh as ConnectTimeout; aws_ssm connections take their timeout from ansible_aws_ssm_timeout instead") do |tval|
          timeout = tval.to_i? || 10
          Krikri::CliOptions.cli_timeout = timeout
          Krikri::CliOptions.timeout = timeout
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

        parser.on("--sftp-extra-args=ARGS", "Accepted for compatibility; this engine never invokes sftp") do |aval|
          Krikri::CliOptions.sftp_extra_args = aval
        end

        parser.on("-M PATH", "--module-path=PATH", "Accepted for compatibility; modules here are compiled binaries, not a search path") do |mat|
          module_path_args << mat
        end

        parser.on("--vault-id=ID", "Vault identity as label@source (a password file, or @prompt); repeatable") do |v|
          vault_id_args << v
        end

        parser.on("--vault-password-file=FILE", "Vault password file (repeatable)") do |file|
          if ask_vault_pass
            Krikri::VaultSecrets.option_conflict!("krikri", Krikri::VaultSecrets::PASSWORD_FILE_OPTION_NAME, Krikri::VaultSecrets::ASK_OPTION_NAME)
          end
          vault_password_files << file
        end

        # Ansible's own alias for --vault-password-file (ansible-core
        # 2.19.4's --help lists both spellings together).
        parser.on("--vault-pass-file=FILE", "Alias for --vault-password-file") do |file|
          if ask_vault_pass
            Krikri::VaultSecrets.option_conflict!("krikri", Krikri::VaultSecrets::PASSWORD_FILE_OPTION_NAME, Krikri::VaultSecrets::ASK_OPTION_NAME)
          end
          vault_password_files << file
        end

        parser.on("-J", "--ask-vault-password", "Prompt for the vault password") do
          unless vault_password_files.empty?
            Krikri::VaultSecrets.option_conflict!("krikri", Krikri::VaultSecrets::ASK_OPTION_NAME, Krikri::VaultSecrets::PASSWORD_FILE_OPTION_NAME)
          end
          ask_vault_pass = true
        end

        parser.on("--ask-vault-pass", "Prompt for the vault password") do
          unless vault_password_files.empty?
            Krikri::VaultSecrets.option_conflict!("krikri", Krikri::VaultSecrets::ASK_OPTION_NAME, Krikri::VaultSecrets::PASSWORD_FILE_OPTION_NAME)
          end
          ask_vault_pass = true
        end

        parser.on("--flush-cache", "Clear the fact cache before running (this engine keeps facts in memory per run, so there is nothing persisted to clear)") do
          flush_cache = true
        end

        parser.on("--list-hosts", "List the matched hosts, without executing anything") do
          list_hosts_only = true
        end

        parser.on("--playbook-dir=BASEDIR", "Substitute playbook directory; sets the relative path for roles/, group_vars/ etc., since ad-hoc mode has no playbook of its own") do |basedir|
          playbook_dir_override = basedir
        end

        parser.on("--task-timeout=SECONDS", "Set the timeout of the task in seconds (accepted; not yet enforced by this engine)") do |tval|
          task_timeout = tval.to_i?
        end

        parser.on("-B SECONDS", "--background=SECONDS", "Run asynchronously, failing after X seconds (default=N/A)") do |bval|
          background_seconds = bval.to_i? || 0
        end

        parser.on("-P POLL_INTERVAL", "--poll=POLL_INTERVAL", "Set the poll interval if using -B (default 15)") do |pval|
          poll_interval = pval.to_i? || 15
        end

        parser.on("-C", "--check", "Don't make changes; predict changes instead (dry-run)") do
          check_mode = true
        end

        parser.on("-D", "--diff", "Show file differences when changing files") do
          diff_mode = true
        end

        parser.on("-o", "--one-line", "Condense output") do
          one_line = true
        end

        parser.on("-t TREE", "--tree=TREE", "Log output to this directory") do |tval|
          tree_dir = tval
        end

        parser.on("-e EXTRA_VARS", "--extra-vars=EXTRA_VARS", "Set additional variables as key=value, JSON, or @file (highest precedence; repeatable)") do |e|
          extra_vars_args << e
        end

        parser.on("-f FORKS", "--forks=FORKS", "Run against up to FORKS hosts concurrently (default: 5)") do |fval|
          forks = fval.to_i? || 5
        end

        parser.on("-l SUBSET", "--limit=SUBSET", "Limit to specific hosts") do |subset|
          limit_hosts = subset
        end

        parser.on("-v", "--verbose", "Verbose output (stacks: -vv, -vvv, ...)") do
          verbose = true
        end

        parser.on("--version", "Show version information") do
          puts Krikri.version_info(color: Colorize.enabled?)
          exit
        end

        # The self-report build.sh reads back on its next run (see
        # Krikri.build_details_json): what commit and flags this very
        # binary was built with, as JSON.
        parser.on("--build-details", "Print this binary's build provenance (version, commit, build flags) as JSON and exit") do
          puts Krikri.build_details_json
          exit
        end

        parser.on("-h", "--help", "Show this help") do
          puts parser
          puts ""
          puts "Examples:"
          puts "  krikri all -m ping"
          puts "  krikri webservers -a 'uptime'"
          puts "  krikri all -m command -a 'systemctl status nginx'"
          puts "  krikri all -m copy -a 'src=foo.conf dest=/etc/foo.conf' -b"
          puts "  krikri db -i inventory.ini -m service -a 'name=postgresql state=restarted' -b"
          exit
        end

        parser.unknown_args do |args|
          if args.size == 1
            pattern = args[0]
          else
            puts "Error: Please specify exactly one host pattern"
            puts parser
            exit 1
          end
        end
      end
    rescue ex : OptionParser::InvalidOption
      puts "Error: #{ex.message}".colorize(:red)
      puts ""
      puts "Run 'krikri --help' for usage information"
      exit 1
    rescue ex : Exception
      puts "Error: #{ex.message}".colorize(:red)
      exit 1
    end

    # -o/--one-line deprecate themselves in ansible-core 2.21: one warning per
    # occurrence, naming the spelling used and in command-line order
    # (live-verified 2.21.6: `-o --one-line` prints both, in that order, and
    # the warning precedes even the "no pattern" usage error; a combined
    # `-ovv` names '-o' too, though krikri's parser does not accept combined
    # short flags at all). The oneline CALLBACK's own deprecation is separate
    # and prints later, right before the first result.
    one_line_argument_names.each do |name|
      Krikri::ResultDisplay.emit_core_deprecation("The '#{name}' argument is deprecated. This feature will be removed from ansible-core version 2.23. Use callback configuration to enable the oneline callback instead.")
    end

    if pattern.empty?
      puts "Error: A host pattern is required"
      puts "Usage: krikri <pattern> [options]"
      puts "Try 'krikri --help' for more information"
      exit 1
    end

    # --vault-id and --vault-password-file, loaded as ansible's ad-hoc CLI
    # does (krikri-playbook.cr makes the same call).
    Krikri::VaultSecrets.install(vault_id_args.map { |spec| Krikri::VaultSecrets.expand_vault_id(spec) },
      vault_password_files.map { |password_file| Krikri::VaultSecrets.expand_password_file(password_file) }, ask_vault_pass)

    # Resolve module_name to its AVAILABLE_PLUGINS FQCN, same as a playbook
    # task would - the plugin binary is looked up by FQCN, and Ansible
    # accepts a bare module name here too (`ansible all -m ping`).
    resolved_module = Krikri::PlaybookParser.resolve_module_name(module_name)
    unless resolved_module
      puts "Error: Module not found or not supported: #{module_name}".colorize(:red)
      exit 1
    end

    begin
      inventory = Krikri::InventoryParser.parse(inventory_file)
    rescue ex
      puts "Error loading inventory:".colorize(:red).bold
      puts "  #{ex.message}".colorize(:red)
      puts ""
      puts "Please check that your inventory file exists and is properly formatted.".colorize(:yellow)
      puts "Use -i flag to specify a different inventory file.".colorize(:yellow)
      exit 1
    end
    inventory = inventory || raise "BUG: inventory not set"

    # --flush-cache drops every persisted fact cache entry before anything
    # runs. Real's ad-hoc CLI builds its inventory through the same
    # CLI._play_prereqs as ansible-playbook, so the flag flushes there too:
    # the implicit localhost entry explicitly (it is not an inventory
    # host) and then every inventory host's, regardless of the pattern or
    # --limit this run targets (live-verified vs 2.21.6, issue #2838).
    if flush_cache
      Krikri::FactCache.delete("localhost")
      inventory.hosts.each_key { |name| Krikri::FactCache.delete(name) }
    end

    hosts = inventory.get_hosts(pattern)

    unless limit_hosts.empty?
      # Real ad-hoc validates the limit subset the same way ansible-playbook
      # does: one "Could not match supplied host pattern, ignoring: <term>"
      # warning per token that matched nothing (live-verified vs 2.21.6,
      # issue #2463), so a typo'd host name in the limit is visible instead
      # of the host silently dropping out of the run.
      Krikri::HostPatternMatch.unmatched_terms(inventory, limit_hosts).each do |term|
        Krikri::ResultDisplay.emit_display_warning("Could not match supplied host pattern, ignoring: #{term}")
      end

      limit_names = inventory.get_hosts(limit_hosts).map(&.name).to_set
      hosts = hosts.select { |host| limit_names.includes?(host.name) }
    end

    if list_hosts_only
      puts "No hosts matched, nothing to do".colorize(:yellow) if hosts.empty?
      puts "  hosts (#{hosts.size}):"
      hosts.each { |host| puts "    #{host.name}" }
      exit 0
    end

    if hosts.empty?
      puts "Error: No hosts matched: #{pattern}".colorize(:red)
      exit 1
    end

    if user = remote_user
      hosts.each(&.user=(user))
    end

    # The connection/become flags are, in Ansible, exactly "set this
    # connection variable for every host" - the same wiring
    # krikri-playbook.cr uses (applied as host vars on top of whatever the
    # inventory said). The hosts here are the same objects the executor and
    # PluginManager's connection setup read, so these take effect everywhere.
    if conn = connection_override
      hosts.each { |host| host.vars["ansible_connection"] = JSON::Any.new(conn) }
    end
    if key_file = private_key_file
      hosts.each { |host| host.vars["ansible_ssh_private_key_file"] = JSON::Any.new(key_file) }
    end
    # --become-method has no task field, and ansible_become_method IS a
    # documented Ansible variable, so it stays a host var (same reasoning as
    # krikri-playbook.cr's).
    if become_method_value = become_method_override
      hosts.each { |host| host.vars["ansible_become_method"] = JSON::Any.new(become_method_value) }
    end

    # The *-password-file flags are the non-interactive form of -k/-K.
    if conn_pw_file = connection_password_file
      hosts.each { |host| host.vars["ansible_password"] = JSON::Any.new(File.read(conn_pw_file).strip) }
    end
    if become_pw_file = become_password_file
      become_pw = File.read(become_pw_file).strip
      hosts.each { |host| Krikri::Passwords.register_cli_become_password(host.name, become_pw) }
    end

    ssh_password_answer : String? = nil
    if ask_pass
      password = Krikri::VaultCli.prompt_password("SSH password: ")
      ssh_password_answer = password
      hosts.each { |host| host.vars["ansible_password"] = JSON::Any.new(password) }
    end
    if ask_become_pass
      password = Krikri::VaultCli.prompt_password(Krikri::VaultCli.become_prompt(ask_pass))
      # Same wiring as krikri-playbook.cr: an empty -K answer falls back to the
      # SSH password when -k also prompted (ansible's cli/__init__.py
      # ask_passwords), and the CLI become password reaches the become layer
      # through the registry, never as a template-visible host var (issue
      # #1690).
      password = ssh_password_answer if password.empty? && ssh_password_answer
      hosts.each { |host| Krikri::Passwords.register_cli_become_password(host.name, password) }
    end

    # Same connection-password registration as krikri-playbook.cr: hand every
    # host's ansible_password/ansible_ssh_pass to SSHManager (keyed on the
    # (host, user, port) triple its ssh/scp/rsync calls resolve) so password
    # auth actually happens, and fail up front when sshpass is missing.
    hosts.each do |reg_host|
      conn_pw = Krikri::Passwords.connection(reg_host.vars, reg_host)
      next unless conn_pw
      ssh_user = reg_host.user || "root"
      Krikri::SSHManager.register_connection_password(reg_host.connection_host, ssh_user, reg_host.port, conn_pw)
      Krikri::SSHManager.register_connection_password(reg_host.name, ssh_user, reg_host.port, conn_pw) if reg_host.name != reg_host.connection_host
    end

    extra_vars = {} of String => JSON::Any
    unless extra_vars_args.empty?
      begin
        extra_vars = Krikri::ExtraVarsParser.parse(extra_vars_args)
      rescue ex : Krikri::ExtraVarsParser::Error
        puts "Error: #{ex.message}".colorize(:red)
        exit 1
      end
    end

    # --task-timeout: Ansible enforces a per-task wall-clock timeout.
    # This engine has no task-level enforcement point yet, so the flag is
    # accepted (and parses/validates as an integer) but not enforced.
    # Kept for the generated ad-hoc task dict's Origin repr (issue #3624).
    # -P/--poll only matters alongside -B; this engine's async support runs
    # the module detached and polls the job to completion internally (see
    # TaskExecutor's async handling), so the interval itself is not
    # configurable - the flag is accepted for command-line parity.

    Krikri::ResultDisplay.adhoc_oneline = true if one_line
    Krikri::ResultDisplay.adhoc_tree_dir = tree_dir if tree_dir
    # The oneline callback's own deprecation, printed when the callback is
    # loaded for the run - after the inventory warnings and before the first
    # result, the same way the playbook path emits it (live-verified 2.21.6
    # for ad-hoc -o: `Origin: <unknown>` - a CLI flag is not one of Ansible's
    # tracked config sources - followed by the payload line repeating the
    # callback name).
    if one_line
      Krikri::ResultDisplay.emit_deprecation_with_origin(
        Krikri::Oneline.deprecation_text("oneline"), "<unknown>", payload: "oneline")
    end

    task = Krikri::Task.new(name: "ansible ad-hoc command", module_name: resolved_module)
    # The action spelling AS TYPED (`-m debug`, not the FQCN it resolves
    # to): real's generated ad-hoc task carries the -m key verbatim, and
    # messages naming the action (the async refusal, "Invalid options for
    # ...") print it that way (live-verified vs 2.21.6, issue #2790).
    # raw: keys on the same as-written name - the alias moved module_name
    # to ansible.builtin.shell, and both the pre-upload pass and
    # TaskExecutor's direct raw dispatch use it to keep raw off any plugin
    # binary (issue #2795).
    task.action_name = module_name
    # parse_adhoc_params stores a free-form command under `cmd` (the aliased
    # shell shape), while real's ad-hoc raw puts the whole -a string in
    # `_raw_params`. This is the same bare-string shape a playbook task gets
    # (Task#module_args_string_form), so raw's missing-_raw_params crash gate
    # lets it through and execute_raw_direct reads `cmd`.
    raw_action = Krikri::PlaybookParser::RAW_ACTION_MODULES.includes?(module_name)
    task.module_args_string_form = true if raw_action
    begin
      params, literal_params, repr_args = Krikri::PlaybookParser.parse_adhoc_args(resolved_module, module_args)
    rescue ex : Krikri::PlaybookParser::AdhocJsonParseError
      emit_adhoc_json_parse_error(ex.message || "Invalid JSON")
      exit 250
    end
    task.params = params
    task.literal_params = literal_params if literal_params
    task.adhoc_module_spelling = module_name
    task.adhoc_args = repr_args
    task_timeout_value = task_timeout.try(&.to_i64) || 0_i64
    effective_poll = poll_interval > 0 ? poll_interval : 15
    include_async = !ADHOC_INCLUDE_ROLE_TASKS.includes?(module_name) &&
                    (background_seconds != 0 || effective_poll != 0)
    adhoc_task_dict = Hash(String, JSON::Any).new
    adhoc_task_dict["action"] = JSON::Any.new(module_name)
    adhoc_task_dict["args"] = JSON::Any.new(repr_args)
    adhoc_task_dict["timeout"] = JSON::Any.new(task_timeout_value)
    if include_async
      adhoc_task_dict["async_val"] = JSON::Any.new(background_seconds.to_i64)
      adhoc_task_dict["poll"] = JSON::Any.new(effective_poll.to_i64)
    end
    task.adhoc_task_repr = Krikri::ResultDisplay.python_repr(JSON::Any.new(adhoc_task_dict))
    task.become_kw.value = become
    task.become_kw.user = become_user
    # -B/--background: real ad-hoc mode turns this into `async: SECONDS` on
    # the single generated task (verified against ansible-core 2.19.4's
    # cli/adhoc.py _play_ds). The engine already implements task-level async
    # for playbooks, so setting the same field gets genuine async execution
    # (module runs detached, job polled to completion) rather than a
    # half-working ad-hoc-specific reimplementation.
    task.async_seconds = background_seconds if background_seconds > 0

    Krikri::PluginManager.verbose = verbose

    # Build the one throwaway Play/Playbook this ad-hoc task needs, purely to
    # reuse PluginManager's existing batch-upload pass (pre-uploads the one
    # module binary to every matched remote host up front, same as a real
    # playbook run) instead of duplicating its per-host connection-dedup
    # logic here.
    play = Krikri::Play.new(name: "ansible ad-hoc", hosts: pattern)
    play.tasks = [task]
    play.gather_facts = false
    playbook = Krikri::Playbook.new(path: "<ad-hoc>")
    playbook.plays = [play]
    # A host the batch-upload pass cannot reach is reported (PluginManager
    # prints the UNREACHABLE! fatal line itself) and then handed to the
    # executor, which reports each task against it as unreachable without
    # re-attempting SSH - the exact contract krikri-playbook.cr already
    # uses. Discarding this return value used to leave the host in `hosts`,
    # where the per-task lazy-upload path raised an uncaught exception that
    # killed the whole process instead of reporting and skipping.
    # The pass no longer prints the UNREACHABLE! fatal itself (it used to
    # come out before any play/task output); the executor's per-task
    # unreachable report now does, carrying the ssh error detail returned
    # here.
    unreachable_ssh_errors = Krikri::PluginManager.batch_upload_plugins_for_playbook(playbook, inventory, forks,
      limit_hosts.empty? ? nil : limit_hosts)
    unreachable_hosts = unreachable_ssh_errors.keys
    # Same startup cache-configuration warning ansible warns with (see
    # krikri-playbook.cr).
    Krikri::FactCache.warn_missing_connection

    # The override var is captured by the OptionParser closure, so its type
    # isn't narrowed here - copy it into a plain local first.
    playbook_dir_effective = "."
    if basedir = playbook_dir_override
      playbook_dir_effective = basedir
    end

    executor = Krikri::TaskExecutor.new(
      hosts: hosts,
      tasks: [task],
      check_mode: check_mode,
      diff_mode: diff_mode,
      verbosity: verbosity_level,
      gather_facts: false,
      inventory: inventory,
      forks: forks,
      extra_vars: extra_vars,
      # Ansible's playbook_dir magic var for an ad-hoc run defaults to
      # the working directory (TaskExecutor's own default); --playbook-dir
      # substitutes it explicitly.
      playbook_dir: playbook_dir_effective,
      unreachable_hosts: unreachable_hosts.to_set,
      unreachable_ssh_errors: unreachable_ssh_errors,
      adhoc: true
    )

    executor.run

    # Same exit-code convention krikri-playbook.cr uses: unreachable hosts
    # exit 4 (ahead of a failed host's 2), only clean runs exit 0. A host
    # reported unreachable by the batch pass shows up here through the
    # executor's own per-task unreachable booking.
    any_unreachable = executor.results.values.any? { |host_stats| (host_stats["unreachable"]? || 0) > 0 }
    any_failed = executor.results.values.any? { |host_stats| (host_stats["failed"]? || 0) > 0 }
    exit(4) if any_unreachable
    exit(any_failed ? 2 : 0)
  end

  # Real's uncaught json.loads failure in AdHocCLI._play_ds prints this
  # Unexpected Exception traceback on stderr and exits 250 (issue #3624).
  private def self.emit_adhoc_json_parse_error(detail : String) : Nil
    pkg = Krikri::AnsibleInstall.package_path
    stdlib = Krikri::AnsibleInstall.stdlib_path
    event = "Unexpected Exception, this is probably a bug: #{detail}"
    kind = if detail.starts_with?("Extra data")
             :extra
           elsif detail.starts_with?("Expecting value")
             :value
           else
             :scan
           end
    text = String.build do |io|
      io << "[ERROR]: " << event << "\n\n"
      io << "Traceback (most recent call last):\n"
      io << "  File \"#{pkg}/cli/__init__.py\", line 663, in cli_executor\n"
      io << "    exit_code = cli.run()\n"
      io << "  File \"#{pkg}/cli/adhoc.py\", line 157, in run\n"
      io << "    play_ds = self._play_ds(pattern, context.CLIARGS['seconds'], context.CLIARGS['poll_interval'])\n"
      io << "  File \"#{pkg}/cli/adhoc.py\", line 83, in _play_ds\n"
      io << "    module_args = json.loads(module_args_raw, cls=_legacy.Decoder)\n"
      io << "  File \"#{stdlib}/json/__init__.py\", line 359, in loads\n"
      io << "    return cls(**kw).decode(s)\n"
      io << "           ~~~~~~~~~~~~~~~~^^^\n"
      if kind == :extra
        io << "  File \"#{stdlib}/json/decoder.py\", line 348, in decode\n"
        io << "    raise JSONDecodeError(\"Extra data\", s, end)\n"
      else
        io << "  File \"#{stdlib}/json/decoder.py\", line 345, in decode\n"
        io << "    obj, end = self.raw_decode(s, idx=_w(s, 0).end())\n"
        io << "               ~~~~~~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^^^\n"
        io << "  File \"#{pkg}/_internal/_json/_profiles/_legacy.py\", line 189, in raw_decode\n"
        io << "    return super().raw_decode(s, idx)\n"
        io << "           ~~~~~~~~~~~~~~~~~~^^^^^^^^\n"
        io << "  File \"#{pkg}/module_utils/_internal/_json/_profiles/__init__.py\", line 352, in raw_decode\n"
        io << "    obj, end = super().raw_decode(s, idx)\n"
        io << "               ~~~~~~~~~~~~~~~~~~^^^^^^^^\n"
        if kind == :value
          io << "  File \"#{stdlib}/json/decoder.py\", line 363, in raw_decode\n"
          io << "    raise JSONDecodeError(\"Expecting value\", s, err.value) from None\n"
        else
          io << "  File \"#{stdlib}/json/decoder.py\", line 361, in raw_decode\n"
          io << "    obj, end = self.scan_once(s, idx)\n"
          io << "               ~~~~~~~~~~~~~~^^^^^^^^\n"
        end
      end
      io << "json.decoder.JSONDecodeError: " << detail << "\n\n"
      io << "The above exception was the direct cause of the following exception:\n\n"
      io << "Traceback (most recent call last):\n"
      io << "  File \"#{pkg}/cli/__init__.py\", line 672, in cli_executor\n"
      io << "    raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex\n"
      io << "ansible.errors.AnsibleError: " << event << "\n\n"
    end
    STDERR.print text
  end
end
