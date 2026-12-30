require "big"
require "./ansible_install"
require "./throttle_value"

module Krikri
  # Reader for ansible.cfg (the INI config ansible-playbook loads at
  # startup).
  #
  # WHY: each setting below is one ansible.cfg krikri silently ignored, so
  # a run used different data whenever a project kept it in the file
  # instead of an env var (issue #1478): `[defaults] inventory` was ignored
  # so `hosts: all` matched nothing, `roles_path`/`library` turned installed
  # roles and custom modules into "not found", and `remote_user`/`ssh_args`
  # dialed ssh as the local user over the default transport.
  # `deprecation_warnings` is the one whose absence changed only the
  # output: a project could not silence the deprecation blocks ansible's own
  # "can be disabled" hint names (issue #1660). The rest of the file stays
  # unread (KNOWN_MISSING.md's deliberate limit).
  #
  # Semantics mirror ansible-core 2.21's ConfigManager:
  #   - first readable file wins: $ANSIBLE_CONFIG, ./ansible.cfg,
  #     ~/.ansible.cfg, /etc/ansible/ansible.cfg;
  #   - an env var outranks the ini value, which outranks the default;
  #   - section and key names are case-insensitive;
  #   - a relative path in the ini resolves against the CONFIG FILE's
  #     directory (ensure_type's basedir is the cfile), while an
  #     env-sourced one resolves against the invocation directory;
  #   - `pathspec` settings split on ':' (roles_path, library),
  #     `pathlist` settings on ',' (inventory);
  #   - ONLY ';' starts an inline comment, and only after whitespace
  #     (ConfigManager passes inline_comment_prefixes=(';',)).
  module AnsibleConfig
    @@base_dir : String? = nil
    @@path : String? = nil
    @@path_computed = false
    @@values : Hash(String, String)? = nil

    # The directory ansible-playbook was started from. krikri-playbook
    # chdirs into the playbook's directory before running, but ansible
    # loads config (and resolves its relative paths) at startup, so the
    # caller records this first.
    def self.base_dir : String
      @@base_dir ||= Dir.current
    end

    def self.base_dir=(dir : String) : Nil
      @@base_dir = dir
      @@path_computed = false
      @@path = nil
      @@values = nil
    end

    def self.path : String?
      compute_path unless @@path_computed
      @@path
    end

    private def self.compute_path : Nil
      @@path_computed = true
      candidates = [] of String

      if from_env = ENV["ANSIBLE_CONFIG"]?
        unless from_env.empty?
          candidate = File.expand_path(from_env, base_dir)
          # ansible accepts a DIRECTORY here and reads ansible.cfg inside it.
          candidate = File.join(candidate, "ansible.cfg") if Dir.exists?(candidate)
          candidates << candidate
        end
      end

      candidates << File.join(base_dir, "ansible.cfg")
      if home = ENV["HOME"]?
        candidates << File.expand_path(".ansible.cfg", home)
      end
      candidates << "/etc/ansible/ansible.cfg"

      @@path = candidates.find { |candidate_path| File.file?(candidate_path) && File::Info.readable?(candidate_path) }
    end

    # One INI value, or nil when the section/key is absent.
    def self.get(section : String, key : String) : String?
      values["#{section.downcase}\0#{key.downcase}"]?
    end

    # The directory relative paths in the ini resolve against.
    private def self.ini_base_dir : String
      if file = path
        File.dirname(file)
      else
        base_dir
      end
    end

    # One ini path value unfracked the way every other path setting
    # here is (~ expansion, {{CWD}}, relative against the config
    # file's directory) - for consumers that resolve a shell-option
    # path tier themselves instead of reading it through a getter.
    def self.resolve_ini_path(value : String) : String
      resolve_path(value, ini_base_dir)
    end

    private def self.values : Hash(String, String)
      if cached = @@values
        return cached
      end

      parsed = Hash(String, String).new
      if file = path
        parse_ini(file, parsed)
      end
      @@values = parsed
      parsed
    end

    # Python's configparser, which ansible configures with only ';' as an
    # inline comment prefix (ConfigManager) and default continuation rules.
    private def self.parse_ini(file : String, parsed : Hash(String, String)) : Nil
      section = ""
      last_key : String? = nil
      File.each_line(file) do |raw|
        line = raw.chomp
        stripped = line.strip

        # configparser continues an indented line onto the value above it.
        if !line.empty? && line[0].whitespace? && last_key
          parsed[last_key] += "\n#{stripped}"
          next
        end

        # Blank lines inside a continuation stay part of the value; at
        # the top level they just separate entries.
        if stripped.empty?
          last_key = nil
          next
        end
        next if comment_line?(stripped)

        if section_header?(stripped)
          section = section_name(stripped)
          last_key = nil
          next
        end

        entry = parse_entry(stripped)
        next unless entry
        key = "#{section}\0#{entry[0]}"
        parsed[key] = entry[1]
        last_key = key
      end
    end

    private def self.comment_line?(line : String) : Bool
      line.starts_with?('#') || line.starts_with?(';')
    end

    private def self.section_header?(line : String) : Bool
      line.starts_with?('[') && line.includes?(']')
    end

    private def self.section_name(line : String) : String
      close = line.index(']') || line.size
      line[1...close].strip.downcase
    end

    # "<key> = <value>" / "<key>: <value>", whichever separator comes
    # first (configparser accepts both), with the inline comment removed.
    private def self.parse_entry(line : String) : {String, String}?
      separator = [line.index('='), line.index(':')].compact.min?
      return nil unless separator

      key = line[0...separator].strip.downcase
      return nil if key.empty?

      value = line[(separator + 1)..].strip
      if comment = inline_comment_at(value)
        value = value[0...comment].strip
      end
      {key, value}
    end

    private def self.inline_comment_at(value : String) : Int32?
      value.each_char_with_index do |char, index|
        next unless char == ';'
        return index if index.zero? || value[index - 1].whitespace?
      end
      nil
    end

    private def self.unquote(value : String) : String
      if value.size >= 2
        first = value[0]
        last = value[-1]
        return value[1...-1] if (first == '"' && last == '"') || (first == '\'' && last == '\'')
      end
      value
    end

    # String settings come out of the ini exactly as written (minus
    # surrounding quotes), while path settings get unfrackpath's
    # treatment: `$VAR` and `~` expansion, `{{CWD}}` substitution and resolution of a
    # relative path against *basedir* (unfrackpath(follow=False)).
    private def self.resolve_path(value : String, basedir : String) : String
      value = value.gsub("{{CWD}}", base_dir)
      # os.path.expandvars, before `~` as unfrackpath does: a reference to an
      # unset variable stays as written.
      value = value.gsub(/\$(?:\{(\w+)\}|(\w+))/) { |ref| ENV[$1? || $2]? || ref }
      # File.expand_path only expands ~ as the whole path, so do
      # os.path.expanduser's job for "~/..." here.
      if value == "~"
        value = ENV["HOME"]? || Path.home.to_s
      elsif value.starts_with?("~/")
        value = File.join(ENV["HOME"]? || Path.home.to_s, value[2..])
      end
      File.expand_path(value, basedir)
    end

    private def self.split_pathspec(value : String, basedir : String) : Array(String)
      value.split(':').map(&.strip).reject(&.empty?).map { |entry| resolve_path(entry, basedir) }
    end

    # ansible-core 2.21.6's INVENTORY_ENABLED default. The ORDER is part
    # of the behavior: inventory/manager.py tries the plugins in this
    # order and the first one whose verify_file accepts a source parses
    # it, which decides both which plugin handles an ambiguous source and
    # what -vvv's "Parsed ... with ... plugin" line says.
    INVENTORY_ENABLED_DEFAULT = %w[host_list script auto yaml ini toml]

    # [inventory] enable_plugins / ANSIBLE_INVENTORY_ENABLED (`list`). An
    # ansible.cfg that drops `ini` must stop krikri from reading INI
    # sources too - real then has no plugin to claim them and warns the
    # source is unparseable (issue #2721).
    def self.inventory_enabled_plugins : Array(String)
      raw = ENV["ANSIBLE_INVENTORY_ENABLED"]?.presence || get("inventory", "enable_plugins").presence
      return INVENTORY_ENABLED_DEFAULT.dup unless raw
      raw.split(',').map(&.strip).reject(&.empty?)
    end

    # [defaults] inventory / ANSIBLE_INVENTORY (`pathlist`). nil means
    # neither source names one, leaving krikri's own default in place.
    def self.inventory_sources : Array(String)?
      if from_env = ENV["ANSIBLE_INVENTORY"]?.presence
        return from_env.split(',').map(&.strip).reject(&.empty?).map { |entry| resolve_path(entry, base_dir) }
      end
      if from_ini = get("defaults", "inventory").presence
        return from_ini.split(',').map(&.strip).reject(&.empty?).map { |entry| resolve_path(entry, ini_base_dir) }
      end
      nil
    end

    # [defaults] roles_path / ANSIBLE_ROLES_PATH (`pathspec`). The env var
    # REPLACES ansible's built-in roles paths rather than extending them,
    # and the ini value does the same - so a non-nil result is exhaustive.
    def self.roles_paths : Array(String)?
      if from_env = ENV["ANSIBLE_ROLES_PATH"]?.presence
        return split_pathspec(from_env, base_dir)
      end
      if from_ini = get("defaults", "roles_path").presence
        return split_pathspec(from_ini, ini_base_dir)
      end
      nil
    end

    # [defaults] callback_plugins / ANSIBLE_CALLBACK_PLUGINS (`pathspec`).
    # Either source replaces the built-in callback search roots.
    def self.callback_plugins_paths : Array(String)?
      if from_env = ENV["ANSIBLE_CALLBACK_PLUGINS"]?.presence
        return split_pathspec(from_env, base_dir)
      end
      if from_ini = get("defaults", "callback_plugins").presence
        return split_pathspec(from_ini, ini_base_dir)
      end
      nil
    end

    # [defaults] callbacks_enabled / ANSIBLE_CALLBACKS_ENABLED (`list`).
    def self.callbacks_enabled : Array(String)
      raw = ENV["ANSIBLE_CALLBACKS_ENABLED"]? || get("defaults", "callbacks_enabled")
      return [] of String unless raw
      raw.split(',').map(&.strip).reject(&.empty?)
    end

    # [defaults] stdout_callback / ANSIBLE_STDOUT_CALLBACK (`string`),
    # returning `{value, origin_env, origin_cfg_path}` when configured.
    def self.stdout_callback_setting : {String, String?, String?}?
      if from_env = ENV["ANSIBLE_STDOUT_CALLBACK"]?
        return {from_env, "ANSIBLE_STDOUT_CALLBACK", nil}
      end
      if from_ini = get("defaults", "stdout_callback")
        return {from_ini, nil, path}
      end
      nil
    end

    # [defaults] collections_path / ANSIBLE_COLLECTIONS_PATH (`pathspec`) -
    # ansible's COLLECTIONS_PATHS, live-verified with `ansible-config dump`
    # against 2.21.6 (issue #2010):
    #   - either source REPLACES the defaults, so `~/.ansible/collections`
    #     and `/usr/share/ansible/collections` are not searched behind it;
    #   - unlike split_pathspec, an empty entry is kept: ansible resolves
    #     it like any relative path, to the base directory itself, and an
    #     env var set to "" is a one-entry list (`/x::/y` and `""` both
    #     put the invocation directory in the list);
    #   - entries are NOT stripped (`/a : /b` is `['/a ', '<base>/ /b']`
    #     in ansible too), so this keeps split_pathspec's strip out;
    #   - the plural ANSIBLE_COLLECTIONS_PATHS / `collections_paths`
    #     spellings are no longer read;
    #   - unset, the defaults are `$ANSIBLE_HOME/collections` (ANSIBLE_HOME
    #     defaulting to `~/.ansible`) and `/usr/share/ansible/collections`.
    # Ansible's `sys.path` ansible_collections scan
    # (COLLECTIONS_SCAN_SYS_PATH) and the playbook-adjacent `collections/`
    # dir are independent of this list; CollectionIndex.roots and
    # RoleLoader.collections_paths add them.
    def self.collections_paths : Array(String)
      if from_env = ENV["ANSIBLE_COLLECTIONS_PATH"]?
        return split_pathspec_keeping_empty(from_env, base_dir)
      end
      if from_ini = get("defaults", "collections_path")
        return split_pathspec_keeping_empty(from_ini, ini_base_dir)
      end
      home = resolve_path(ENV["ANSIBLE_HOME"]? || "~/.ansible", base_dir)
      [File.join(home, "collections"), "/usr/share/ansible/collections"]
    end

    private def self.split_pathspec_keeping_empty(value : String, basedir : String) : Array(String)
      entries = value.empty? ? [""] : value.split(':')
      # unfrackpath normalizes a trailing slash away (`/abs/` -> `/abs`);
      # File.expand_path keeps it.
      entries.map do |entry|
        resolved = resolve_path(entry, basedir)
        resolved.rstrip('/').presence || "/"
      end.uniq!
    end

    # COLLECTIONS_SCAN_SYS_PATH: off, installed python packages' own
    # ansible_collections trees are invisible to ansible's loader, so a
    # lookup that only exists there is "not found" (issue #3562).
    def self.collections_scan_sys_path? : Bool
      if from_env = ENV["ANSIBLE_COLLECTIONS_SCAN_SYS_PATH"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "collections_scan_sys_path")
        return boolean(from_ini)
      end
      true
    end

    # [defaults] library / ANSIBLE_LIBRARY (`pathspec`) - ansible's
    # DEFAULT_MODULE_PATH. Like roles_path this replaces the default list.
    def self.library_paths : Array(String)?
      if from_env = ENV["ANSIBLE_LIBRARY"]?.presence
        return split_pathspec(from_env, base_dir)
      end
      if from_ini = get("defaults", "library").presence
        return split_pathspec(from_ini, ini_base_dir)
      end
      nil
    end

    # [defaults] remote_user / ANSIBLE_REMOTE_USER. Connection variables
    # and -u still outrank this; it replaces krikri's local-uid fallback.
    def self.remote_user : String?
      if from_env = ENV["ANSIBLE_REMOTE_USER"]?.presence
        return from_env
      end
      if from_ini = get("defaults", "remote_user").presence
        return unquote(from_ini)
      end
      nil
    end

    # [ssh_connection] ssh_args / ANSIBLE_SSH_ARGS. A string, split
    # shell-style by the ssh invocation site. nil means unset; SSHManager
    # then emits ansible's default `-C -o ControlMaster=auto -o
    # ControlPersist=60s` (a configured value replaces that default).
    def self.ssh_args : String?
      if from_env = ENV["ANSIBLE_SSH_ARGS"]?.presence
        return from_env
      end
      if from_ini = get("ssh_connection", "ssh_args").presence
        return unquote(from_ini)
      end
      nil
    end

    # ssh.py's `ssh_executable` option: ANSIBLE_SSH_EXECUTABLE env, then
    # [ssh_connection] ssh_executable. The per-host ansible_ssh_executable
    # variable outranks both and is resolved in ConnectionSettings.
    def self.ssh_executable : String?
      if from_env = ENV["ANSIBLE_SSH_EXECUTABLE"]?.presence
        return from_env
      end
      if from_ini = get("ssh_connection", "ssh_executable").presence
        return unquote(from_ini)
      end
      nil
    end

    # The ssh/scp option env and ini layers for the argument lists. The
    # per-task/per-host ansible_ssh_* variables outrank these and are
    # resolved in ConnectionSettings; CLI flags are applied by the argv
    # builders. An empty value is unset, like the other string settings.
    def self.ssh_common_args : String?
      ENV["ANSIBLE_SSH_COMMON_ARGS"]?.presence ||
        get("ssh_connection", "ssh_common_args").presence.try { |value| unquote(value) }
    end

    def self.ssh_extra_args : String?
      ENV["ANSIBLE_SSH_EXTRA_ARGS"]?.presence ||
        get("ssh_connection", "ssh_extra_args").presence.try { |value| unquote(value) }
    end

    def self.scp_extra_args : String?
      ENV["ANSIBLE_SCP_EXTRA_ARGS"]?.presence ||
        get("ssh_connection", "scp_extra_args").presence.try { |value| unquote(value) }
    end

    def self.scp_executable : String?
      ENV["ANSIBLE_SCP_EXECUTABLE"]?.presence ||
        get("ssh_connection", "scp_executable").presence.try { |value| unquote(value) }
    end

    # ssh.py's control_path/control_path_dir option env and ini layers.
    # The ansible_control_path/ansible_control_path_dir variables outrank
    # both and are resolved in ConnectionSettings; SSHManager resolves the
    # directory path (~ and relative-to-invocation-dir expansion) and
    # creates it 0700 like ansible's makedirs_safe.
    def self.control_path : String?
      ENV["ANSIBLE_SSH_CONTROL_PATH"]?.presence ||
        get("ssh_connection", "control_path").presence.try { |value| unquote(value) }
    end

    def self.control_path_dir : String?
      ENV["ANSIBLE_SSH_CONTROL_PATH_DIR"]?.presence ||
        get("ssh_connection", "control_path_dir").presence.try { |value| unquote(value) }
    end

    # ssh.py's `use_tty` option: ANSIBLE_SSH_USETTY, then
    # [ssh_connection] usetty. nil = unset (the option's own True default
    # applies unless the ansible_ssh_use_tty variable says otherwise).
    def self.ssh_use_tty : Bool?
      if from_env = ENV["ANSIBLE_SSH_USETTY"]?
        return boolean(from_env)
      end
      if from_ini = get("ssh_connection", "usetty")
        return boolean(from_ini)
      end
      nil
    end

    # The ssh plugin's `pipelining` option ini layer: [defaults],
    # [connection] and [ssh_connection] are listed in that order and
    # ConfigManager._loop_entries keeps the LAST entry found, so
    # [ssh_connection] outranks [connection], which outranks [defaults].
    # Env and vars layers are resolved by SSHUnreachableMsg.
    def self.pipelining : Bool?
      raw = get("ssh_connection", "pipelining") ||
            get("connection", "pipelining") ||
            get("defaults", "pipelining")
      raw ? boolean(raw) : nil
    end

    # DEFAULT_TIMEOUT: ANSIBLE_TIMEOUT env (an empty value counts as
    # unset) or [defaults] timeout. This is the ssh plugin's effective
    # ConnectTimeout fallback below the ansible_ssh_timeout/ansible_timeout
    # variables and an explicit -T/--timeout. The ssh_connection timeout
    # ini key is ignored by ansible-core 2.21.6 because PlayContext's
    # timeout keyword preempts the plugin's env/ini layers (live-verified),
    # so it is deliberately not read here.
    def self.timeout : Int32?
      if from_env = ENV["ANSIBLE_TIMEOUT"]?
        body = from_env.strip
        return body.to_i? unless body.empty?
      end
      get("defaults", "timeout").try(&.strip).try(&.to_i?)
    end

    # ssh.py's reconnection_retries connection option, env and ini layers:
    # ANSIBLE_SSH_RETRIES, or the `retries` key under [connection] or
    # [ssh_connection] (ConfigManager._loop_entries keeps the LAST listed
    # entry found, so [ssh_connection] outranks [connection]). The per-host
    # `ansible_ssh_retries` variable sits above both and is resolved in
    # ConnectionSettings. nil = unset everywhere, leaving the option's own
    # 0 default - without it the ssh transport dials exactly once where
    # real ansible makes 1 + retries attempts (issue #2880).
    def self.ssh_retries : Int32?
      if from_env = ENV["ANSIBLE_SSH_RETRIES"]?
        body = from_env.strip
        # An empty value is unset, like ssh_args' own env reader - real's
        # `integer` type would refuse it outright, and this reader does not
        # model ansible's config-load refusals.
        return body.to_i? || 0 unless body.empty?
      end
      raw = get("ssh_connection", "retries") || get("connection", "retries")
      raw.try(&.strip).try(&.to_i?)
    end

    # ANSIBLE_NOCOLOR: NO_COLOR / ANSIBLE_NOCOLOR / [defaults] nocolor.
    # NO_COLOR outranks ansible's own name (ConfigManager keeps the last
    # listed env entry), and a set-but-empty variable counts: it is false
    # and hides the ini value.
    def self.nocolor? : Bool
      raw = ENV["NO_COLOR"]? || ENV["ANSIBLE_NOCOLOR"]? || get("defaults", "nocolor")
      raw ? boolean(raw) : false
    end

    # ANSIBLE_FORCE_COLOR: env / [defaults] force_color, same coercion.
    def self.force_color? : Bool
      raw = ENV["ANSIBLE_FORCE_COLOR"]? || get("defaults", "force_color")
      raw ? boolean(raw) : false
    end

    # DEPRECATION_WARNINGS: [defaults] deprecation_warnings /
    # ANSIBLE_DEPRECATION_WARNINGS - the setting ansible-playbook's own
    # "Deprecation warnings can be disabled by setting
    # `deprecation_warnings=False` in ansible.cfg" hint names. krikri
    # printed every deprecation unconditionally, so a project that had
    # turned them off still saw them (issue #1660).
    #
    # The env var is consulted whenever it is PRESENT, empty included: only
    # an unset variable falls through to the ini, and the `boolean` coercion
    # is non-strict, so `ANSIBLE_DEPRECATION_WARNINGS=` and
    # `deprecation_warnings = nope` both disable the warnings instead of
    # erroring (live-verified vs 2.21.6).
    def self.deprecation_warnings_enabled? : Bool
      if from_env = ENV["ANSIBLE_DEPRECATION_WARNINGS"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "deprecation_warnings")
        return boolean(from_ini)
      end
      true
    end

    # LOCALHOST_WARNING: ANSIBLE_LOCALHOST_WARNING /
    # [defaults] localhost_warning - gates the "provided hosts list is
    # empty, only localhost is available" warning when the inventory has
    # no hosts. env outranks ini, default true.
    def self.localhost_warning_enabled? : Bool
      if from_env = ENV["ANSIBLE_LOCALHOST_WARNING"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "localhost_warning")
        return boolean(from_ini)
      end
      true
    end

    # INVENTORY_UNPARSED_WARNING: ANSIBLE_INVENTORY_UNPARSED_WARNING /
    # [inventory] inventory_unparsed_warning - gates "No inventory was
    # parsed, only implicit localhost is available". env outranks ini,
    # default true.
    def self.inventory_unparsed_warning_enabled? : Bool
      if from_env = ENV["ANSIBLE_INVENTORY_UNPARSED_WARNING"]?
        return boolean(from_env)
      end
      if from_ini = get("inventory", "inventory_unparsed_warning")
        return boolean(from_ini)
      end
      true
    end

    # ALLOW_EMBEDDED_TEMPLATES: [defaults] allow_embedded_templates /
    # ANSIBLE_ALLOW_EMBEDDED_TEMPLATES - ansible-core 2.19's temporary
    # opt-out from the embedded-template feature (base.yml). With it off,
    # nothing re-renders a template-looking string CONSTANT (a lookup
    # term, a quoted constant inside a conditional) and nothing warns:
    # the constant reaches the plugin/expression verbatim, so a playbook
    # that depended on the re-render silently changes verdict rather than
    # erroring (live-verified vs 2.21.6, issue #2948). Every embedded-
    # constant re-render route (lookup terms, conditionals) consults this
    # instead of deciding for itself.
    def self.embedded_templates_enabled? : Bool
      if from_env = ENV["ANSIBLE_ALLOW_EMBEDDED_TEMPLATES"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "allow_embedded_templates")
        return boolean(from_ini)
      end
      true
    end

    # SHOW_CUSTOM_STATS: [defaults] show_custom_stats /
    # ANSIBLE_SHOW_CUSTOM_STATS - the default stdout callback prints its
    # `CUSTOM STATS:` block (the set_stats: output) only when this is on
    # (issue #2604). Off unless one of the two switches turns it on; env
    # over ini like every other setting here, through the same non-strict
    # `boolean` coercion as the rest.
    def self.show_custom_stats : Bool
      if from_env = ENV["ANSIBLE_SHOW_CUSTOM_STATS"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "show_custom_stats")
        return boolean(from_ini)
      end
      false
    end

    # INTERPRETER_PYTHON: ANSIBLE_PYTHON_INTERPRETER / [defaults]
    # interpreter_python. The ansible_python_interpreter variable outranks
    # both and is resolved by the interpreter callers before this fallback;
    # nil here means neither source set the option (ansible's default auto
    # then applies). An env var that is PRESENT wins even when empty, and an
    # empty value means discovery rather than the ini's path (as in the
    # ConfigManager sources, issue #3582).
    def self.python_interpreter_setting : String?
      if ENV.has_key?("ANSIBLE_PYTHON_INTERPRETER")
        return ENV["ANSIBLE_PYTHON_INTERPRETER"].strip
      end
      get("defaults", "interpreter_python").try(&.strip)
    end

    # The shell plugin's remote_tmp option, from the controller-side sources
    # the shell plugin's option definition lists: ANSIBLE_REMOTE_TMP or
    # ANSIBLE_REMOTE_TEMP (ConfigManager walks the list in order and keeps
    # the last present name, so ANSIBLE_REMOTE_TMP wins when both are set),
    # then [defaults] remote_tmp. The ansible_remote_tmp var outranks both
    # and is resolved by the task's vars before this fallback; nil here means
    # only the option's ~/.ansible/tmp default applies (left unexpanded so
    # the target-side expansion gets it, issue #3749).
    def self.remote_tmp_setting : String?
      if ENV.has_key?("ANSIBLE_REMOTE_TMP")
        return ENV["ANSIBLE_REMOTE_TMP"]
      end
      if ENV.has_key?("ANSIBLE_REMOTE_TEMP")
        return ENV["ANSIBLE_REMOTE_TEMP"]
      end
      get("defaults", "remote_tmp")
    end

    # The vault settings ansible-core reads from its configuration as well
    # as from the command line (base.yml's DEFAULT_VAULT_*). An env var is
    # consulted whenever it is PRESENT, empty included, and outranks the
    # ini value, as in ConfigManager. A `path` value resolves like the
    # other path settings: env against the invocation directory, ini
    # against the config file's own directory.

    # DEFAULT_VAULT_PASSWORD_FILE: ANSIBLE_VAULT_PASSWORD_FILE /
    # [defaults] vault_password_file. nil when unset or empty.
    def self.vault_password_file : String?
      if from_env = ENV["ANSIBLE_VAULT_PASSWORD_FILE"]?
        return from_env.empty? ? nil : resolve_path(from_env, base_dir)
      end
      if from_ini = get("defaults", "vault_password_file")
        return from_ini.empty? ? nil : resolve_path(from_ini, ini_base_dir)
      end
      nil
    end

    # DEFAULT_VAULT_IDENTITY_LIST: ANSIBLE_VAULT_IDENTITY_LIST /
    # [defaults] vault_identity_list (`list`: ',' separated, items
    # stripped and unquoted).
    def self.vault_identity_list : Array(String)
      raw = ENV["ANSIBLE_VAULT_IDENTITY_LIST"]? || get("defaults", "vault_identity_list")
      return [] of String unless raw
      raw.split(',').map { |item| unquote_list_item(item.strip) }.reject(&.empty?)
    end

    private def self.unquote_list_item(item : String) : String
      return item[1..-2] if item.size >= 2 && (item.starts_with?('"') && item.ends_with?('"') || item.starts_with?('\'') && item.ends_with?('\''))
      item
    end

    # DEFAULT_VAULT_IDENTITY: the label used where none is given.
    # ANSIBLE_VAULT_IDENTITY / [defaults] vault_identity, "default" otherwise.
    def self.vault_identity : String
      ENV["ANSIBLE_VAULT_IDENTITY"]?.presence || get("defaults", "vault_identity").presence || "default"
    end

    # DEFAULT_VAULT_ENCRYPT_IDENTITY: the vault id encrypting uses when
    # several are loaded. nil when neither source names one.
    def self.vault_encrypt_identity : String?
      ENV["ANSIBLE_VAULT_ENCRYPT_IDENTITY"]?.presence || get("defaults", "vault_encrypt_identity").presence
    end

    # DEFAULT_VAULT_ID_MATCH: ANSIBLE_VAULT_ID_MATCH / [defaults]
    # vault_id_match. Off unless set true.
    def self.vault_id_match? : Bool
      if from_env = ENV["ANSIBLE_VAULT_ID_MATCH"]?
        return boolean(from_env)
      end
      if from_ini = get("defaults", "vault_id_match")
        return boolean(from_ini)
      end
      false
    end

    # EDITOR: $EDITOR, then $ANSIBLE_EDITOR (ansible keeps the last env
    # entry it finds, so EDITOR wins), then [defaults] editor, then vi. An
    # empty variable counts as set, as it does for ansible.
    def self.editor : String
      ENV["EDITOR"]? || ENV["ANSIBLE_EDITOR"]? ||
        get("defaults", "editor").try { |value| unquote_list_item(value) } || "vi"
    end

    # DEFAULT_LOCAL_TMP, the controller's temporary directory:
    # ANSIBLE_LOCAL_TEMP / [defaults] local_tmp / ~/.ansible/tmp.
    def self.local_tmp : String
      if from_env = ENV["ANSIBLE_LOCAL_TEMP"]?.presence
        return resolve_path(from_env, base_dir)
      end
      if from_ini = get("defaults", "local_tmp").presence
        return resolve_path(from_ini, ini_base_dir)
      end
      home = ENV["ANSIBLE_HOME"]?.presence.try { |value| resolve_path(value, base_dir) } ||
             resolve_path("~/.ansible", base_dir)
      File.join(home, "tmp")
    end

    # ansible's module_utils.parsing.convert_bool.boolean(strict=False):
    # its true set only, everything else False.
    def self.boolean(raw : String) : Bool
      %w(y yes on 1 true t).includes?(raw.strip.downcase)
    end

    # ssh.py's host_key_checking connection option, ini layer: its two
    # entries are [defaults] and [ssh_connection] `host_key_checking`, and
    # ConfigManager._loop_entries keeps the LAST listed entry found, so an
    # [ssh_connection] value outranks [defaults] when both are present.
    # nil = unset in both - the option's own True default then applies.
    # Consumed by SSHManager's StrictHostKeyChecking resolution, below
    # ANSIBLE_SSH_HOST_KEY_CHECKING/ANSIBLE_HOST_KEY_CHECKING and the
    # per-host variables (issue #1682).
    def self.host_key_checking : Bool?
      raw = get("ssh_connection", "host_key_checking") ||
            get("defaults", "host_key_checking")
      raw ? boolean(raw) : nil
    end

    # DEFAULT_POLL_INTERVAL: ANSIBLE_POLL_INTERVAL (`integer`) or
    # [defaults] poll_interval - how often an async task without its own
    # `poll:` is checked again. ansible-core's built-in value is 15
    # seconds; krikri hardcoded 10, and that difference is user-visible: a
    # job that finished between the two ticks was still running at
    # krikri's first check, so a failed async package install carried one
    # extra "ASYNC POLL" line real never printed (issue #2196,
    # pacifica.ansible_pacifica).
    #
    # An empty env value counts as unset and still outranks the ini, like
    # DEFAULT_FORKS below; an unparsable one keeps the built-in 15, where
    # ansible's own `integer` coercion refuses it while loading the task -
    # a refusal this reader does not model.
    DEFAULT_POLL_INTERVAL = 15

    def self.poll_interval : Int32
      if env_value = ENV["ANSIBLE_POLL_INTERVAL"]?
        body = env_value.strip
        return DEFAULT_POLL_INTERVAL if body.empty?
        return body.to_i? || DEFAULT_POLL_INTERVAL
      end
      get("defaults", "poll_interval").try(&.strip).try(&.to_i?) || DEFAULT_POLL_INTERVAL
    end

    # DEFAULT_FORKS: ANSIBLE_FORKS (`integer`) or [defaults] forks.
    # ansible-core's constants.py resolves this setting while it is being
    # IMPORTED, which makes it the one config value that stops
    # ansible-playbook before it has even parsed its own arguments
    # (`--version` dies on a bad one too, live-verified vs 2.21.6). krikri
    # used to neither read nor check it, so a run under
    # ANSIBLE_FORKS=kpg-many played the whole playbook where real printed
    # nothing and exited 5 (issue #1501, through the generator's
    # play-keyword axis).
    #
    # nil means absent or empty: ansible treats an empty env value as
    # unset and falls back to the built-in 5 (an empty variable still
    # outranks the ini, so the ini is not consulted for it either).
    def self.forks_setting : Int32?
      raw, _origin = forks_setting_source
      raw ? python_integer(raw) : nil
    end

    # The DEFAULT_FORKS text ansible's `integer` coercion refuses together
    # with the origin ansible blames for it - `env: ANSIBLE_FORKS`, or the
    # config file's own path - or nil when there is nothing to complain
    # about. The caller renders ansible's import-time crash from it.
    def self.invalid_forks_setting : {String, String}?
      raw, origin = forks_setting_source
      return nil unless raw
      python_integer(raw) ? nil : {raw, origin}
    end

    private def self.forks_setting_source : {String?, String}
      if env_value = ENV["ANSIBLE_FORKS"]?
        return {nil, "env: ANSIBLE_FORKS"} if env_value.empty?
        return {env_value, "env: ANSIBLE_FORKS"}
      end
      if from_ini = get("defaults", "forks")
        if file = path
          return {from_ini, file}
        end
      end
      {nil, "default"}
    end

    # ensure_type's `integer` branch: ansible parses the value with
    # Python's decimal.Decimal and accepts it only when that equals its
    # own integer part, so `5`, `5.0`, `1e2` and `+3` are fork counts
    # while `3.5` is not - and `0x10` is not either, because Decimal's
    # grammar is not int()'s literal grammar. Decimal allows surrounding
    # whitespace and underscores between digits.
    #
    # The result is clamped: a count this engine could never schedule
    # (or a zero/negative one, which would stall its channel gate) still
    # has to be accepted or refused the way real ansible does, so only
    # the effective fan-out is bounded here.
    private def self.python_integer(raw : String) : Int32?
      body = raw.strip
      return nil if body.empty?
      return nil unless body.matches?(/\A[+-]?(?:\d(?:_?\d)*(?:\.(?:\d(?:_?\d)*)?)?|\.\d(?:_?\d)*)(?:[eE][+-]?\d(?:_?\d)*)?\z/)
      number = BigDecimal.new(body.delete('_'))
      integral = number.to_big_i
      return nil unless number == BigDecimal.new(integral)
      return 1 if integral < 1
      return Int32::MAX if integral > Int32::MAX
      integral.to_i
    rescue InvalidBigDecimalException
      nil
    end

    # The stderr block real ansible-playbook prints for a refused
    # DEFAULT_FORKS: cli/__init__.py imports constants, the settings'
    # import-time integer coercion raises, its catch-all prints
    # "ERROR: <message>" plus traceback.format_exception(ex) - both
    # chained tracebacks, PEP 657 anchors included - on STDERR, and exits
    # 5 with no stdout at all (live-verified vs 2.21.6). The install path
    # and the anchor lines belong to the Python that would run ansible on
    # THIS host (see AnsibleInstall), not to the kpg podman image they
    # were first captured from: the generator's Ubuntu 24.04 microVM
    # reference hosts run Python 3.12, which names python3.12 and still
    # underlines every call frame where 3.13 prints either no anchor or a
    # split one (issue #1620).
    def self.invalid_forks_crash_render(raw : String, origin : String) : String
      pkg = AnsibleInstall.package_path
      event = "Config 'DEFAULT_FORKS' from #{ThrottleValue.python_repr(origin)} has an invalid value: " \
              "Invalid value provided for 'integer': #{ThrottleValue.python_repr(raw)}"
      ensure_type_source = "value = ensure_type(value, defs[config].get('type'), origin=origin, origin_ftype=origin_ftype)"
      ensure_type_call = "ensure_type(value, defs[config].get('type'), origin=origin, origin_ftype=origin_ftype)"
      get_config_value_source = "value, _drop = self.get_config_value_and_origin(config, cfile=cfile, plugin_type=plugin_type, plugin_name=plugin_name,"
      String.build do |io|
        io << "ERROR: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << forks_trace_frame(pkg, "config/manager.py", 697, "get_config_value_and_origin",
          ensure_type_source, ensure_type_call)
        io << forks_trace_frame(pkg, "config/manager.py", 111, "ensure_type",
          "value = _ensure_type(value, value_type, origin)", "_ensure_type(value, value_type, origin)")
        io << forks_trace_frame(pkg, "config/manager.py", 225, "_ensure_type",
          "raise ValueError(f'Invalid value provided for {value_type!r}: {original_value!r}')")
        io << "ValueError: Invalid value provided for 'integer': " << ThrottleValue.python_repr(raw) << "\n\n"
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << forks_trace_frame(pkg, "cli/__init__.py", 93, "<module>", "from ansible import constants as C")
        io << forks_trace_frame(pkg, "constants.py", 186, "<module>",
          "set_constant(setting, config.get_config_value(setting, variables=vars()))",
          "config.get_config_value(setting, variables=vars())", "config.get_config_value")
        io << forks_trace_frame(pkg, "config/manager.py", 559, "get_config_value", get_config_value_source,
          "self.get_config_value_and_origin(config, cfile=cfile, plugin_type=plugin_type, plugin_name=plugin_name,",
          "self.get_config_value_and_origin")
        unless AnsibleInstall.caret_lines?
          # 3.13 prints a multi-line statement whole, with its own anchor
          # line under the continuation.
          io << " " * 52 << "keys=keys, variables=variables, direct=direct, templar=templar)\n"
          io << " " * 52 << "^" * 63 << "\n"
        end
        io << forks_trace_frame(pkg, "config/manager.py", 704, "get_config_value_and_origin",
          "raise AnsibleOptionsError(f'Config {_get_config_label(plugin_type, plugin_name, config)} from {origin!r} has an invalid value.') from ex")
        io << "ansible.errors.AnsibleOptionsError: " << event << "\n\n"
      end
    end

    # One frame of a counterfeited traceback: the `File "..."` line, its
    # source line, and the anchor line the host's Python prints under it.
    # *expression* is the part of *source* the failing instruction covers
    # and *callee* is its leading call target, which 3.13 marks with `~`
    # while 3.11/3.12 underline the whole expression; a frame whose
    # position is its whole statement (a raise, an import) passes neither,
    # because no version marks those.
    private def self.forks_trace_frame(pkg : String, rel : String, line : Int32, fn : String,
                                       source : String, expression : String? = nil,
                                       callee : String? = nil) : String
      frame = "  File \"#{pkg}/#{rel}\", line #{line}, in #{fn}\n    #{source}\n"
      return frame unless expression
      offset = source.index(expression) || return frame
      marks = if AnsibleInstall.caret_lines?
                "^" * expression.size
              elsif callee
                "~" * callee.size + "^" * (expression.size - callee.size)
              else
                return frame
              end
      frame + " " * (4 + offset) + marks + "\n"
    end
  end
end
