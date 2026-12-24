#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/user_state"
require "../src/krikri/python_set_order"

module Krikri
  # User plugin - manages a system account via getent/useradd/usermod/userdel
  # Compatible with (a subset of) Ansible's ansible.builtin.user module
  #
  # Parameters:
  #   name (required)
  #   state (optional): present (default) or absent
  #   uid, group (primary gid/group name), groups (supplementary, comma
  #     separated), shell, home, comment (optional)
  #   uid_min, uid_max (optional, create only): the useradd
  #     `-K UID_MIN=<n>` / `-K UID_MAX=<n>` overrides (refused together
  #     with `local`, like real's User.__init__)
  #   system (optional, default no): pass -r to useradd
  #   create_home (optional, default yes)
  #   remove (optional, default no): pass -r to userdel (also remove home dir)
  #   password: an *already-hashed* password (this codebase never hashes
  #     a cleartext value itself, matching Ansible's own requirement
  #     - `mkpasswd --method=sha-512`/`openssl passwd` are the usual way
  #     to produce one). Applied via `useradd -p`/`usermod -p`, matching
  #     Ansible's own command shape exactly (verified against its
  #     actual `create_user_useradd`/`modify_user_usermod` source, not
  #     assumed) - `password_lock: true` prefixes the hash with `!`,
  #     `usermod`'s own lock-account convention.
  #     SECURITY NOTE (deliberate, compatibility-preserving): the hash
  #     rides argv, so it is briefly visible in the target's process
  #     list - Ansible's own module execs useradd/usermod the same
  #     way (argv list, hash included), so this parity is kept rather
  #     than switching to a chpasswd/stdin form that would change the
  #     command shape and result semantics.
  #   update_password (optional, default "always"): "always" reissues
  #     `-p` whenever the given hash doesn't match what's already in
  #     `/etc/shadow` for an *existing* account; "on_create" only ever
  #     applies `password:` at creation time, never touching an existing
  #     account's password - matches Ansible's own two allowed
  #     values and default exactly. Like this codebase's own
  #     `mysql_user.cr`, this can't compare a *candidate cleartext*
  #     password to a stored hash - the caller is always expected to
  #     already have a hash, same as Ansible itself requires, so
  #     "unchanged" means "the given hash already matches what's stored,"
  #     not "the account's password is already this."
  #   password_lock (optional, bool): locks/unlocks the account via
  #     `usermod -L`/`-U` (or folded into `-p '!hash'` instead when
  #     combined with a real password change in the same run, matching
  #     Ansible's own mutual-exclusion between `-p` and `-L`/`-U`)
  #
  #   expires (optional): account expiration, a Unix TIMESTAMP (seconds,
  #     NOT days) - verified against the Ansible module's own
  #     source: converted to a `YYYY-MM-DD` UTC date via `-e` on
  #     useradd/usermod; a negative value (Ansible's own documented
  #     "-1 to remove" convention) clears the expiration (`-e ''`).
  #     Idempotency compares whole days-since-epoch against `/etc/
  #     shadow`'s own expire field (field 8), matching Ansible's
  #     own day-level (not full-timestamp) comparison exactly - a value
  #     that maps to the same calendar day as what's already set is a
  #     no-op.
  #   generate_ssh_key (optional, bool): after create/modify, generate a
  #     private/public keypair for the account via ssh-keygen when it does
  #     not exist yet - ssh_key_type (default rsa), ssh_key_file (default
  #     `.ssh/id_<type>`, relative paths resolved against the account's
  #     home), ssh_key_bits, ssh_key_comment, ssh_key_passphrase, force
  #     (overwrite an existing key). Mirrors ansible-core user.py's
  #     own ssh_key_gen: the .ssh dir is created 0700 and chowned to the
  #     account, an already-existing private OR public key file is a
  #     no-op unless force:, and a relative ssh_key_file against a home
  #     that does not exist fails the task (verified against 2.19.4's
  #     source and live run - abaez.user's own `create a user ssh_key`
  #     task, round 84001: previously the params were never even read, so
  #     the key was never generated and the task always reported ok).
  #
  #   password_expire_account_disable (optional, int): days after a
  #     password expires before the account is permanently disabled -
  #     NOT a chage param despite looking like one: Ansible's own
  #     create_user_useradd/modify_user_usermod pass it as useradd/
  #     usermod's `-f <days>` (live-verified against ansible-core
  #     2.19.4: `useradd -f 30 ...` / `usermod ... -f 30 <name>`),
  #     independent of `expires:`'s `-e`. Ansible has no
  #     idempotency comparison for it, so giving it re-issues `-f` (and
  #     reports changed) on every run - replicated.
  #   skeleton (optional): custom skeleton directory passed as useradd
  #     `-k <dir>` at creation (only when create_home is on -
  #     Ansible ignores it silently otherwise), and used as the copy
  #     source when the modify path has to create a relocated home (Ansible's own create_homedir: skeleton: if given, else
  #     /etc/skel).
  #   move_home (optional, default no): with `home:` changing on an
  #     existing account, pass usermod's `-m` too (move the old home's
  #     contents to the new location) - Ansible only ever emits
  #     `-m` alongside an actual `-d` change, never on its own.
  #   non_unique (optional, default no): allow a duplicate uid -
  #     useradd/usermod `-o`, only ever emitted together with a uid
  #     that is being set (create) or changed (modify), matching
  #     Ansible's own nesting of `-o` inside its uid branch.
  #   local (optional, default no): operate on the local account files
  #     only, bypassing NSS - existence is checked by reading
  #     /etc/passwd directly (never `getent`, which would find a
  #     directory/SSSD/LDAP account), and all work goes through the
  #     libuser tools (luseradd/lusermod/luserdel/lgroupmod/lchage)
  #     instead of shadow-utils, with Ansible's own per-tool
  #     differences (no -m, no -G, `-n` instead of `-N`, expiry via
  #     `lchage -E <days>`). Fails with Ansible's own message when
  #     combined with `umask:` ('umask' can not be used with 'local').
  #   umask (optional): controls the new home directory's permission
  #     mode at creation - passed as useradd `-K UMASK=<umask>` (only
  #     when create_home is on). NOTE: Ansible only threads it
  #     through useradd this way; its own modify-path home creation
  #     derives the mode from /etc/login.defs, not this param.
  #
  # Out of scope (deliberately, this is a Linux-only engine - these are
  # BSD/macOS/SELinux-only options of the Ansible module and are rejected
  # by the platforms krikri targets): login_class, seuser, hidden,
  # authorization, role, profile.
  #
  # Not implemented: any password-strength/format validation or warning
  # (Ansible's own `check_password_encrypted` only ever warns, never
  # fails, on a value that doesn't look hashed - this plugin passes
  # `password:` straight through either way).
  class UserPlugin < BasePlugin
    # Registered-result key order (live-verified vs ansible-core 2.19.11 on
    # Ubuntu 22.04, round 992000 + local container replay of every probe):
    # user.py main() builds result = {name, state} first, then the per-path
    # params (create: system/create_home; modify: append/move_home; both
    # BEFORE the password echo), then changed, then stdout/stderr from the
    # useradd/usermod call, then the resolved user facts (uid, group,
    # comment, home, shell), then groups/ssh-key fields. The *_lines keys
    # are appended by the ACTION plugin after every module key, and the
    # executor backfills failed last. Real success results carry NO msg.
    USER_CREATE_ORDER = ["name", "state", "system", "create_home", "password", "changed",
                         "stdout", "stderr", "uid", "group", "comment", "home", "shell",
                         "groups", "ssh_fingerprint", "ssh_key_file", "ssh_public_key",
                         "stdout_lines", "stderr_lines"]
    USER_MODIFY_ORDER = ["name", "state", "append", "move_home", "password", "changed",
                         "stdout", "stderr", "uid", "group", "comment", "home", "shell",
                         "groups", "ssh_fingerprint", "ssh_key_file", "ssh_public_key",
                         "stdout_lines", "stderr_lines"]
    # state=absent after a real removal: name/state, force/remove (only
    # when an account was actually removed), changed, then the userdel
    # out/err, then the action-plugin *_lines.
    USER_ABSENT_REMOVED_ORDER = ["name", "state", "force", "remove", "changed",
                                 "stdout", "stderr", "stdout_lines", "stderr_lines"]
    USER_ABSENT_ORDER = ["name", "state", "changed"]
    # check-mode early exit_json(changed=True) - nothing else (create of a
    # missing user, removal of an existing one).
    USER_CHECK_ONLY_ORDER = ["changed"]
    # fail_json(name=self.name, msg=err, rc=rc): the kwargs lead in call
    # order, then the fail_json backfill (failed, msg), changed, exception.
    USER_CMD_FAIL_ORDER = ["name", "rc", "failed", "msg", "changed", "exception"]

    # ansible.builtin.user's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.user). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[append create_home force generate_ssh_key hidden local move_home non_unique
        password_lock remove system]
    end

    protected def bool_param_aliases : Hash(String, String)
      {
        "createhome" => "create_home",
      }
    end

    # These default to None in Ansible's argspec, so an explicit null
    # skips type validation there (see BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      # user.py's argspec leaves hidden, password_lock, generate_ssh_key
      # and local without a default, so parameters.py skips type
      # conversion for an explicit null (live-verified: `user:
      # {generate_ssh_key: null}` and `{local: null}` both reach the
      # module body, where None is falsy - only the first two were
      # listed, so a templated `{{ var | default(None) }}` failed the
      # task here and succeeded under ansible-playbook).
      %w[hidden password_lock generate_ssh_key local]
    end

    # user.py's check_password_encrypted() runs in main() before any state
    # handling, so the warning is emitted on every path and precedes the
    # append warning below.
    def self.unhashed_password?(password : String) : Bool
      return false if password.empty? || password.in?("*", "!", "*************")
      invalid = password.each_char.any?(&.in?(':', '*', '!'))
      return true if invalid || !password.includes?('$')
      fields = password.split('$')
      return true if fields.size < 3
      last = fields.last
      return true if last.matches?(/[^a-zA-Z0-9.\/=]/)
      case fields[1]
      when "1"      then last.size != 22
      when "5", "y" then last.size != 43
      when "6"      then last.size != 86
      else               false
      end
    end

    # user.py emits its two module-level warnings only after
    # User(module) returned: check_password_encrypted() and then the
    # seuser warning run in main(), so a task that fails INSIDE
    # User.__init__ (the local/umask/uid_min/uid_max conflicts, the
    # expires time.gmtime conversion) carries no warning at all -
    # live-verified: `expires: 100000000000000000000` beside
    # `password: nothash` fails with only the expires error.
    @suppress_warnings = false

    def execute : PluginResult
      result = execute_inner
      return result if @suppress_warnings

      if (pw = @params["password"]?) && UserPlugin.unhashed_password?(pw.to_s)
        existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
        result.extra["warnings"] = JSON::Any.new([JSON::Any.new("The input password appears not to have been hashed. The 'password' argument must be encrypted for this module to work properly.")] + existing)
      end
      # 2.21: seuser on a non-SELinux host is silently ignored with a
      # warning (2.19 appended -Z unconditionally and let useradd fail);
      # main() warns right after instantiation, so it rides every result
      # including failures. Same grounded SELinux-enabled probe file.cr
      # uses for libselinux's is_selinux_enabled().
      if (seuser = @params["seuser"]?.presence) && !Dir.exists?("/sys/fs/selinux")
        existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
        result.extra["warnings"] = JSON::Any.new(
          existing + [JSON::Any.new("'seuser' is set to '#{seuser}' but SELinux is not enabled on this system. The 'seuser' parameter will be ignored.")])
      end
      # 2.21: the old 'append' without 'groups' deprecation warning is
      # gone - required_if=['append', True, ['groups']] now fails the
      # task at argument-spec validation ("append is True but all of
      # the following are missing: groups", live-verified vs 2.21.6)
      # before the module body ever runs, so nothing to warn about here.
      result
    end

    def execute_inner : PluginResult
      # Ansible.builtin.user's argument_spec declares `name` with
      # alias `user` (`name=dict(type='str', required=True,
      # aliases=['user'])`) - RedHatOfficial.rhel9_pci_dss (round 812000)
      # writes `user: '{{ item }}'` throughout its whole STIG role, which
      # Ansible resolves fine via that alias; this plugin only ever
      # read `name`, failing "Missing required parameter: name" on every
      # such task despite the alias spelling being given. Present alias
      # overwrites canonical, matching Ansible's own _handle_aliases
      # order (same convention plugins/cron.cr's `value`->`job` alias and
      # yum_repository.cr already follow).
      if user_alias = @params["user"]?
        @params["name"] = user_alias
      end

      name = @params["name"]?
      return missing_param("name") unless name

      # Bool-typed params: AnsibleModule type-converts them at module
      # setup, after the required-args/alias-resolution gates above - now
      # via the shared BasePlugin#validate_bool_params! (see its block
      # comment).
      validate_bool_params!

      # Ansible's own User.__init__ checks, exact messages and order
      # (umask, then uid_min, then uid_max - live-verified against
      # 2.21.6). They run after AnsibleModule's argspec validation and
      # before every other module action, and a failure here happens
      # before main()'s check_password_encrypted()/seuser warnings, so
      # no warning may ride the result (see #execute).
      if local?
        {"umask" => "umask", "uid_min" => "uid_min", "uid_max" => "uid_max"}.each do |param, param_name|
          next unless param_given?(param)
          @suppress_warnings = true
          return PluginResult.new(changed: false, failed: true,
            msg: "'#{param_name}' can not be used with 'local'")
        end
      end

      # `expires:` conversion: real does time.gmtime(module.params['expires'])
      # in __init__ and fails "Invalid value for 'expires' %s: %s" with
      # self.expires still None. Without this gate a timestamp outside
      # the platform time_t range was silently dropped (or truncated to
      # a nonsense date) here where ansible stops the task - live-verified
      # 1e20 -> "... None: timestamp out of range for platform time_t",
      # 6.8e16 -> "... None: [Errno 75] Value too large for defined data
      # type".
      if expires_error = expires_conversion_error
        @suppress_warnings = true
        return PluginResult.new(changed: false, failed: true,
          msg: "Invalid value for 'expires' None: #{expires_error}")
      end

      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)
      current = lookup(name)

      if state == "absent"
        ensure_absent(name, current, check_mode)
      else
        ensure_present(name, current, check_mode)
      end
    end

    # `local: true` bypasses NSS for the existence check: Ansible's
    # own user_exists() reads /etc/passwd directly there (its own comment:
    # "pwd ... cannot be used to determine whether or not an account
    # exists locally"), because `getent` would happily report a
    # directory/SSSD/LDAP account that the libuser tools cannot touch.
    private def lookup(name : String) : PluginHelpers::UserState::User?
      if local?
        result = remote_exec("cat /etc/passwd")
        return nil unless result[:exit_code] == 0
        line = result[:stdout].each_line.find(&.starts_with?("#{name}:"))
        return nil unless line
        return PluginHelpers::UserState.parse(line)
      end

      result = remote_exec("getent passwd #{shell_single_quote(name)}")
      return nil unless result[:exit_code] == 0
      PluginHelpers::UserState.parse(result[:stdout])
    end

    private def local? : Bool
      true?(@params["local"]?)
    end

    # The raw value of a param the task really GAVE. @params demotes an
    # explicit YAML null to "", so every `is not None` comparison real
    # makes (shell/home/comment/password/...) needs the null bookkeeping
    # rather than a .presence check: `shell: ""` is a requested value
    # real passes as `-s ''`, while `shell: null` is None and emits no
    # flag at all (live-verified for both spellings on 2.21.6).
    private def given_param(key : String) : String?
      param_given?(key) ? @params[key]? : nil
    end

    private def ensure_absent(name : String, current : PluginHelpers::UserState::User?, check_mode : Bool) : PluginResult
      unless current
        # Ansible echoes name/state (with changed: false) even for
        # an account that doesn't exist - its main() sets both
        # unconditionally before the state branches run.
        absent = PluginResult.new(changed: false, failed: false, key_order: USER_ABSENT_ORDER)
        attach_user_identity(absent, name, "absent")
        return absent
      end

      # Ansible exits with bare exit_json(changed=True) in check mode - before
      # force/remove and any echo: the registered shape is just [changed,
      # failed] (main()'s name/state never make it into the early exit).
      return PluginResult.new(changed: true, failed: false, key_order: USER_CHECK_ONLY_ORDER) if check_mode

      args = PluginHelpers::UserState.userdel_args(name, true?(@params["remove"]?), true?(@params["force"]?), local?)
      result = remote_exec("#{local? ? "luserdel" : "userdel"} #{args.join(" ")}")
      return command_failure(result) unless result[:exit_code] == 0
      invalidate_shadow_cache

      # ansible-core user.py's own state=absent result: name/state
      # echoed always, plus force/remove only when an existing account
      # was actually removed (live-verified result shape: no uid/home/
      # shell after a userdel - the account no longer exists to look up).
      # The userdel out/err ride along when non-empty (real: `if out:` /
      # `if err:`), with the *_lines keys alongside (the executor's
      # central augmentation overwrites them in place, keeping position).
      removed = PluginResult.new(changed: true, failed: false, key_order: USER_ABSENT_REMOVED_ORDER)
      attach_user_identity(removed, name, "absent")
      removed.extra["force"] = JSON::Any.new(true?(@params["force"]?))
      removed.extra["remove"] = JSON::Any.new(true?(@params["remove"]?))
      attach_command_output(removed, result[:stdout], result[:stderr])
      removed
    end

    private def ensure_present(name : String, current : PluginHelpers::UserState::User?, check_mode : Bool) : PluginResult
      state = @params["state"]? || "present"
      # Real user.py's create branch exits with bare exit_json(changed=True)
      # in check mode BEFORE anything else runs - no name/state echo, no
      # facts, no ageing/ssh-key tail (registered shape: [changed, failed]).
      # The modify branch has no such early exit (modify_user is check-mode
      # aware) and registers the full shape below.
      if current.nil? && check_mode
        return PluginResult.new(changed: true, failed: false, key_order: USER_CHECK_ONLY_ORDER)
      end

      base = current ? modify(name, current, check_mode) : create(name, check_mode)
      return base if base.failed?

      ageing = apply_password_ageing(name, check_mode)
      return ageing if ageing && ageing.failed?

      # Ansible's user module ALWAYS returns the resolved user
      # facts (home/uid/group/shell/name) in its register result -
      # whether the user was just created, just modified, or already
      # matched. Re-reads the FINAL state (post create/modify - one
      # cheap extra `getent passwd`, check_mode has no real state to
      # read so it's skipped) rather than reusing the pre-task
      # `current`, which Ansible also does (a create/modify may
      # have changed exactly the field a later task wants to read).
      # Missing entirely before - found via konstruktoid.docker_rootless's
      # own `register: docker_user_info` followed by `{{
      # docker_user_info.home }}`, undefined regardless of whether the
      # user already existed.
      facts = check_mode ? current : lookup(name)

      # Ansible's main() "handle missing homedirs" step: an account left
      # without a home directory (a system account whose home was never
      # created, or a relocated `home:` that useradd/usermod did not
      # produce) gets one built here (mkdir -p, skeleton copy, chown to
      # its uid:gid) and the task reports changed even when nothing else
      # needed doing. Its own -m cannot be relied on for the relocation:
      # GNU usermod's -m needs the OLD home to exist, so an account whose
      # real prior home is elsewhere would move the wrong directory's
      # contents (caddy_ansible.caddy_ansible's www-data -> /home/caddy).
      # It runs before ssh_key_gen, whose own key path needs the home.
      home_created = false
      if facts && (home = missing_home_directory(facts))
        unless check_mode
          # real: create_homedir(user.home) then
          # chown_homedir(info[2], info[3], user.home) - two separate
          # syscalls with their own exit_json(failed=True, msg=...)
          # shapes.
          if home_result = create_homedir(home)
            return home_result
          end
          if chown_result = chown_homedir(facts.uid, facts.gid, home)
            return chown_result
          end
        end
        home_created = true
      end

      # Ansible's main() runs ssh_key_gen after create/modify alike
      # (its own common tail, not inside either branch).
      ssh_key = apply_ssh_key(name, facts, check_mode)
      return ssh_key if ssh_key && ssh_key.failed?

      result = PluginResult.new(
        changed: combine_changed?(base, ageing, ssh_key, home_created),
        failed: false,
        key_order: current ? USER_MODIFY_ORDER : USER_CREATE_ORDER
      )
      attach_user_facts(result, facts) if facts
      attach_command_output(result, base.extra["stdout"]?.try(&.as_s) || "", base.extra["stderr"]?.try(&.as_s) || "")

      # ansible-core's registered user result key set beyond the resolved
      # identity (2.21's main() result assembly and live
      # `ansible localhost -c local -m user` runs):
      # - name/state are ALWAYS echoed (even state=absent)
      # - append/move_home only on the modify-existing-account path
      # - system/create_home only on the create path
      # - groups: the ACTUAL supplementary memberships (2.21), whenever
      #   the account exists and state is present
      # - password: 'NOT_LOGGING_PASSWORD' only when password: was given
      attach_user_identity(result, name, state)
      if current
        result.extra["append"] = JSON::Any.new(true?(@params["append"]?))
        result.extra["move_home"] = JSON::Any.new(true?(@params["move_home"]?))
      else
        result.extra["system"] = JSON::Any.new(true?(@params["system"]?))
        result.extra["create_home"] = JSON::Any.new(wants_create_home?)
      end
      # 2.21 delta (live-verified): `groups` in the result is now the
      # user's ACTUAL supplementary membership - comma-joined /etc/group
      # order, primary group excluded (user_group_membership) - carried
      # whenever the account exists and state is present. 2.19 echoed
      # the requested groups: param value, and only when it was given.
      if facts
        result.extra["groups"] = JSON::Any.new(supplementary_groups(facts.name, facts.gid))
      end
      # real: `if user.password is not None` - an empty-string password is
      # a given value (and `useradd -p ''` still runs), so the
      # NOT_LOGGING_PASSWORD echo appears; an explicit null does not.
      if param_given?("password")
        result.extra["password"] = JSON::Any.new("NOT_LOGGING_PASSWORD")
      end
      # apply_ssh_key's own ssh_key_file/ssh_public_key/ssh_fingerprint
      # fields (Ansible's own returned keys for generate_ssh_key:)
      # live on ITS PluginResult, not the merged one built above - never
      # copied over, so a task registering the result and reading `{{
      # user_result.ssh_public_key }}` always saw it undefined even
      # though the key genuinely generated.
      ssh_key.try(&.extra.each { |k, v| result.extra[k] = v })
      result
    end

    private def combine_changed?(base : PluginResult, ageing : PluginResult?, ssh_key : PluginResult?, home_created : Bool) : Bool
      base.changed? || (ageing.try(&.changed?) || false) || (ssh_key.try(&.changed?) || false) || home_created
    end

    # Real user.py: `if out: result['stdout'] = out` / `if err: result['stderr']
    # = err` - the raw useradd/usermod/userdel output rides the result only
    # when non-empty, with the paired *_lines key alongside (the executor's
    # central command-lines augmentation overwrites the value in place,
    # keeping the position Ansible's action plugin gives it: after every
    # module key, before the executor's failed backfill).
    private def attach_command_output(result : PluginResult, stdout : String, stderr : String) : Nil
      stdout = redact_no_log(stdout)
      stderr = redact_no_log(stderr)
      if !stdout.empty?
        result.extra["stdout"] = JSON::Any.new(stdout)
        result.extra["stdout_lines"] = JSON::Any.new(stdout.lines.to_a.map { |entry| JSON::Any.new(entry) })
      end
      if !stderr.empty?
        result.extra["stderr"] = JSON::Any.new(stderr)
        result.extra["stderr_lines"] = JSON::Any.new(stderr.lines.to_a.map { |entry| JSON::Any.new(entry) })
      end
    end

    # Resolves ssh_key_file: against the account's home when relative -
    # Ansible's own get_ssh_key_path, including its home-must-exist
    # failure (non-check-mode only). Returns {key_path, nil} on success,
    # {nil, failure_result} when the home doesn't exist.
    private def resolve_ssh_key_path(name : String, facts : PluginHelpers::UserState::User?, check_mode : Bool) : {String, Nil} | {Nil, PluginResult}
      key_type = param_given?("ssh_key_type") ? @params["ssh_key_type"]?.to_s : "rsa"
      # real compares `is not None`, so an empty ssh_key_file is the home
      # directory itself, not "use the default".
      param_file = param_given?("ssh_key_file") ? @params["ssh_key_file"]?.to_s : nil
      ssh_file = param_file || ".ssh/id_#{key_type}"
      home = facts.try(&.home) || @params["home"]? || File.join("/home", name)

      # real user.py declares ssh_key_file type='path', so AnsibleModule
      # runs os.path.expanduser on it before the module ever sees it -
      # e.g. fiaasco.borgbackup passes "~root/.ssh/id_borg_rsa" and
      # ansible generates the key at /root/.ssh/..., while treating it
      # as relative had krikri running mkdir on a literal '~root'
      # directory (issue #501). The built-in default stays relative on
      # purpose: AnsibleModule expands only the task's argument, and a
      # relative default joined onto home is what ansible does too.
      ssh_file = expand_tilde(ssh_file) if param_file

      return {ssh_file, nil} if ssh_file.starts_with?('/')

      unless check_mode || remote_path_exists?(home)
        # real user.py's ssh_key_gen turns get_ssh_key_path's raise into
        # (1, '', str(e)) and main() then fails with `fail_json(name=
        # user.name, msg=err, rc=rc)` - so this failure carries the
        # account name and rc=1 like every other user.py command failure,
        # not just the message (live-verified against 2.19.11).
        #
        # get_ssh_key_path gates on os.path.exists(info[5]), not isdir: a
        # home that is a regular file passes, and the task then fails in
        # ssh_key_gen's own mkdir instead (issue #2047).
        return {nil, PluginResult.new(changed: false, failed: true,
          msg: "User #{name} home directory does not exist", name: name, rc: 1, key_order: USER_CMD_FAIL_ORDER)}
      end
      {File.join(home, ssh_file), nil}
    end

    private def build_keygen_command(key_type : String, key_path : String) : String
      String.build do |str|
        str << "ssh-keygen -q -t " << key_type
        if bits = @params["ssh_key_bits"]?.try(&.to_i64?)
          str << " -b " << bits if bits > 0
        end
        # Real user.py: `comment='ansible-generated on %s' %
        # socket.gethostname()` - ssh_key_comment's documented default.
        # krikri used to omit -C entirely when the param was absent, so
        # ssh-keygen's own default (user@host, e.g. root@host) landed in
        # the key instead (found live via modules_systems.yml's key
        # fingerprint byte-diff).
        comment = param_given?("ssh_key_comment") ? @params["ssh_key_comment"]?.to_s : "ansible-generated on #{System.hostname}"
        str << " -C " << shell_single_quote(comment)
        str << " -f " << shell_single_quote(key_path)
        str << " -N " << shell_single_quote(@params["ssh_key_passphrase"]?.presence || "")
      end
    end

    # generate_ssh_key: + friends - ansible-core user.py's own
    # ssh_key_gen (Linux useradd path), called from main()'s common tail
    # AFTER create/modify alike. Generates the account's private/public
    # keypair via ssh-keygen when it does not exist yet:
    #
    # - ssh_key_file (default `.ssh/id_<ssh_key_type>`) is resolved
    #   against the account's home directory when relative; a home that
    #   does not exist is a task failure (Ansible's own
    #   get_ssh_key_path raise, non-check mode only).
    # - The key's parent dir is created 0700 and chowned to the account
    #   when missing (Ansible's own os.mkdir/os.chown).
    # - An existing private OR public key file is a no-op unless force:
    #   overwrites it; in check mode any would-be generation reports
    #   changed without touching anything.
    # - On success the pair is chowned to the account and the register
    #   result carries ssh_key_file/ssh_public_key/ssh_fingerprint,
    #   matching Ansible's own returned fields.
    private def apply_ssh_key(name : String, facts : PluginHelpers::UserState::User?, check_mode : Bool) : PluginResult?
      return nil unless true?(@params["generate_ssh_key"]?)

      key_type = param_given?("ssh_key_type") ? @params["ssh_key_type"]?.to_s : "rsa"
      resolved_path, path_failure = resolve_ssh_key_path(name, facts, check_mode)
      return path_failure if path_failure
      key_path = resolved_path.as(String)

      pub_path = key_path + ".pub"
      key_dir = File.dirname(key_path)

      dir_missing = !remote_path_exists?(key_dir)
      priv_exists = remote_file_exists?(key_path)
      pub_exists = remote_file_exists?(pub_path)
      overwrite = true?(@params["force"]?)

      # real checks the key DIRECTORY first: in check mode a missing
      # directory returns rc 0 right there, before any existing-key
      # warning could fire.
      if dir_missing
        return ssh_key_result(key_path, changed: true) if check_mode

        uid = facts.try(&.uid)
        gid = facts.try(&.gid)
        mkdir = remote_exec("mkdir #{shell_single_quote(key_dir)} && chmod 0700 #{shell_single_quote(key_dir)}")
        return ssh_key_dir_failure(key_dir, mkdir[:stderr]) unless mkdir[:exit_code] == 0
        if uid && gid
          remote_exec("chown #{shell_single_quote("#{uid}:#{gid}")} #{shell_single_quote(key_dir)}")
        end
      end

      # ansible-core's ssh_key_gen warns and skips generation when the
      # existing key files say there's nothing to do - private checked
      # before public, force off, changed stays false, no ssh-keygen
      # (found live via abaez.sudo's re-run, issue #197). The check
      # runs before check mode's own would-generate return, so the
      # warning surfaces in check mode too.
      unless overwrite
        if priv_exists
          return ssh_key_skip_warning(key_path, "private", key_path)
        elsif pub_exists
          return ssh_key_skip_warning(pub_path, "public", key_path)
        end
      end

      # force: real warns per existing file and deletes the public key
      # RIGHT HERE - even in check mode (os.unlink has no check-mode
      # guard), which is why a check-mode force run loses the .pub.
      warnings = [] of String
      if overwrite
        if priv_exists
          warnings << "Overwriting existing ssh key private file \"#{key_path}\""
        end
        if pub_exists
          warnings << "Overwriting existing ssh key public file \"#{pub_path}\""
          remote_exec("rm -f #{shell_single_quote(pub_path)}")
        end
      end

      return ssh_key_result(key_path, changed: true, warnings: warnings) if check_mode

      if overwrite && priv_exists
        remote_exec("rm -f #{shell_single_quote(key_path)} #{shell_single_quote(pub_path)}")
      end

      command = build_keygen_command(key_type, key_path)
      generated = remote_exec(command)
      return command_failure(generated) unless generated[:exit_code] == 0

      if facts
        owner = "#{facts.uid}:#{facts.gid}"
        remote_exec("chown #{shell_single_quote(owner)} #{shell_single_quote(key_path)} #{shell_single_quote(pub_path)}")
      end

      ssh_key_result(key_path, changed: true, warnings: warnings)
    end

    # main()'s ssh-key tail after ssh_key_gen: it ALWAYS sets
    # ssh_fingerprint/ssh_key_file/ssh_public_key (on the
    # already-exists skip and in check mode too), and the fingerprint
    # value is out.strip() on rc 0 else err.strip().
    private def ssh_key_result(key_path : String, changed : Bool, warnings : Array(String) = [] of String) : PluginResult
      result = PluginResult.new(changed: changed, failed: false)
      result.extra["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) }) unless warnings.empty?
      result.extra["ssh_fingerprint"] = JSON::Any.new(ssh_key_fingerprint(key_path))
      result.extra["ssh_key_file"] = JSON::Any.new(key_path)
      result.extra["ssh_public_key"] = ssh_public_key_value(key_path)
      result
    end

    # real's ssh_key_fingerprint: a missing private key short-circuits to
    # (1, "SSH Key file ... does not exist", '') and main() takes
    # err.strip() - the empty STRING, not an omitted key. The command
    # itself runs even in check mode (obey_checkmode=False).
    private def ssh_key_fingerprint(key_path : String) : String
      return "" unless remote_path_exists?(key_path)

      result = remote_exec("ssh-keygen -l -f #{shell_single_quote(key_path)}")
      result[:exit_code] == 0 ? result[:stdout].strip : result[:stderr].strip
    end

    # get_ssh_public_key: the .pub's stripped content, or None when the
    # file cannot be read - real keeps the key with a null value.
    private def ssh_public_key_value(key_path : String) : JSON::Any
      result = remote_exec("cat #{shell_single_quote(key_path + ".pub")}")
      result[:exit_code] == 0 ? JSON::Any.new(result[:stdout].strip) : JSON::Any.new(nil)
    end

    # The no-op branch carries ansible's module warning on the result
    # (module.warn -> result["warnings"]) - changed stays false, and the
    # merged ssh_key_* fields come from the same tail as every other path.
    private def ssh_key_skip_warning(path : String, kind : String, key_path : String) : PluginResult
      ssh_key_result(key_path, changed: false, warnings: [
        "Found existing ssh key #{kind} file \"#{path}\", no force, so skipping ssh-keygen generation",
      ])
    end

    # Python's str(OSError) for the errno real user.py's os.mkdir raised.
    # The text after the errno is glibc's strerror, which is also what the
    # remote mkdir(1) puts at the tail of its own stderr, so a failure the
    # remote shell already described can be reworded byte for byte.
    SSH_KEY_MKDIR_ERRNOS = {
      "No such file or directory" => 2,
      "Permission denied"         => 13,
      "File exists"               => 17,
      "Not a directory"           => 20,
      "No space left on device"   => 28,
      "Read-only file system"     => 30,
    }

    # real user.py's ssh_key_gen wraps its os.mkdir + os.chown in one try and
    # returns 'Failed to create %s: %s' % (ssh_dir, to_native(e)), which
    # main() turns into fail_json(name=, msg=, rc=1). Echoing mkdir(1)'s own
    # stderr instead was a divergence (issue #2047: a home that is a regular
    # FILE passes get_ssh_key_path's exists() check, and os.mkdir then raises
    # NotADirectoryError).
    private def ssh_key_dir_failure(key_dir : String, stderr : String) : PluginResult
      errno, reason = ssh_key_dir_failure_cause(key_dir, stderr)
      PluginResult.new(changed: false, failed: true,
        msg: "Failed to create #{key_dir}: [Errno #{errno}] #{reason}: '#{key_dir}'",
        name: @params["name"]?, rc: 1, key_order: USER_CMD_FAIL_ORDER)
    end

    private def ssh_key_dir_failure_cause(key_dir : String, stderr : String) : {Int32, String}
      stderr.lines.reverse_each do |line|
        _head, separator, tail = line.rpartition(": ")
        next if separator.empty?
        reason = tail.strip
        errno = SSH_KEY_MKDIR_ERRNOS[reason]?
        return {errno, reason} if errno
      end
      # mkdir(1) said something this table does not know: classify from the
      # filesystem the way os.mkdir would have failed. A writable, existing
      # directory parent leaves only the chown half of ansible's try, which
      # fails EPERM for an unprivileged caller.
      parent = File.dirname(key_dir)
      return {2, "No such file or directory"} unless remote_path_exists?(parent)
      return {20, "Not a directory"} unless remote_dir_exists?(parent)
      {1, "Operation not permitted"}
    end

    private def remote_path_exists?(path : String) : Bool
      remote_exec("test -e #{shell_single_quote(path)}")[:exit_code] == 0
    end

    private def attach_user_facts(result : PluginResult, facts : PluginHelpers::UserState::User) : Nil
      result.extra["name"] = JSON::Any.new(facts.name)
      result.extra["uid"] = JSON::Any.new(facts.uid.to_i64? || 0_i64)
      result.extra["group"] = JSON::Any.new(facts.gid.to_i64? || 0_i64)
      result.extra["home"] = JSON::Any.new(facts.home)
      result.extra["shell"] = JSON::Any.new(facts.shell)
      result.extra["comment"] = JSON::Any.new(facts.comment)
    end

    # The user's supplementary group memberships straight from
    # /etc/group (grp.getgrall's own source and order): every group whose
    # member list contains the user's name, skipping the primary group.
    private def supplementary_groups(name : String, primary_gid : String) : String
      memberships = [] of String
      File.each_line("/etc/group") do |line|
        fields = line.split(':')
        next if fields.size < 4
        next unless fields[3].split(',').includes?(name)
        next if fields[2] == primary_gid
        memberships << fields[0]
      end
      memberships.join(',')
    end

    # Ansible's user module echoes `name` and `state` in its result
    # on every path (its main() sets both unconditionally before any
    # branch runs). The per-account resolved facts (uid/group/home/
    # shell/comment) are attached separately by #attach_user_facts.
    private def attach_user_identity(result : PluginResult, name : String, state : String) : Nil
      result.extra["name"] = JSON::Any.new(name)
      result.extra["state"] = JSON::Any.new(state)
    end

    # password_expire_min:/_max:/_warn: - Ansible's user module sets
    # these via a separate `chage` call (neither useradd nor usermod has
    # an equivalent flag), always run after create/modify regardless of
    # whether the account was just created or already existed - dev-sec
    # os_hardening's own password-ageing tasks rely on this to actually
    # take effect (previously silently unhandled: the params were never
    # even read, so the account's real chage fields never changed no
    # matter what was requested, always reporting "already up to date").
    private def apply_password_ageing(name : String, check_mode : Bool) : PluginResult?
      min = given_param("password_expire_min")
      max = given_param("password_expire_max")
      warn = given_param("password_expire_warn")
      return nil unless min || max || warn

      # real's set_password_expire() reads the record through getspnam()
      # and treats a ValueError (no shadow record for the account, e.g. an
      # NSS account the local file doesn't list) as "target state
      # reached" - not as a task failure.
      entry = shadow_entry(name)
      return PluginResult.new(changed: false, failed: false) unless entry

      current = PluginHelpers::UserState.shadow_ageing(entry, name)
      flags = PluginHelpers::UserState.chage_flags(current, min, max, warn)
      return PluginResult.new(changed: false, failed: false, msg: "Password ageing already up to date") if flags.empty?
      return PluginResult.new(changed: true, failed: false, msg: "Would update password ageing (check mode)") if check_mode

      result = remote_exec("chage #{flags.join(" ")} #{shell_single_quote(name)}")
      return command_failure(result) unless result[:exit_code] == 0
      invalidate_shadow_cache

      PluginResult.new(changed: true, failed: false, msg: "Password ageing updated")
    end

    # Real user.py's get_groups_set() runs in BOTH the create and modify
    # paths, before any useradd/usermod/lgroupmod command, and validates
    # every requested groups: member with a PLAIN fail_json - just msg,
    # no name/rc echo (msg "Group docker does not exist"). Letting the
    # command run instead surfaces useradd/usermod's own stderr ("group
    # 'docker' does not exist") with name/rc fields, which is not what
    # Ansible registers. A blank groups: (absent, "" or a rendered empty
    # list) never reaches get_groups_set, so it is skipped here too.
    private def missing_requested_group : String?
      # real: `if self.groups is not None and len(self.groups)` - only the
      # EMPTY join is skipped, which is why a whitespace-only entry
      # (" " -> the single group "") still reaches get_groups_set and
      # fails "Group  does not exist". String#presence would fold it into
      # "absent" (blank? is whitespace-aware).
      groups_val = given_param("groups")
      return nil if groups_val.nil? || groups_val.empty?

      # Real builds the whole membership set first -
      # `set(x.strip() for x in self.groups.split(',') if x)` - and only
      # then walks it calling group_exists, so the name it fails on is
      # CPython's set-slot order of the declared names, not their declared
      # order (issue #2946: [zzone1, zzone2, zzone3, zzone4] reports
      # zzone3 under PYTHONHASHSEED=0). uniq because that set dedupes.
      names = PluginHelpers::UserState.split_groups(groups_val).uniq
      PythonSetOrder.iteration_order(names).each do |group|
        return group unless group_exists?(group)
      end
      nil
    end

    # Python's os.path.dirname, which differs from Crystal's File.dirname
    # for the inputs real's create_homedir gate can see: dirname("") is ""
    # (Crystal says "."), and a single-component path has no directory.
    private def python_dirname(path : String) : String
      return "" unless idx = path.rindex('/')
      return "/" if idx == 0
      path[0...idx]
    end

    private def create(name : String, check_mode : Bool) : PluginResult
      local = local?
      create_home = wants_create_home?

      # Real user.py's create_user checks a given group: BEFORE useradd
      # runs and fails with a PLAIN fail_json(msg=...) - no name/rc echo
      # (live-verified: round 992000's user_fail registers [failed, msg,
      # changed, exception] with msg "Group kop_nosuchgroup does not
      # exist"). The check-mode bare-exit for a missing account already
      # happened in #ensure_present, matching Ansible's main() ordering.
      # `is not None`, so an empty-string group is requested-and-missing
      # (real: "Group  does not exist"), never "absent".
      if group = given_param("group")
        unless group_exists?(group)
          return PluginResult.new(changed: false, failed: true,
            msg: "Group #{group} does not exist")
        end
      end

      if group = missing_requested_group
        return PluginResult.new(changed: false, failed: true,
          msg: "Group #{group} does not exist")
      end

      # Real's create_user_useradd builds a missing home's parent
      # directories itself BEFORE exec'ing useradd ("since useradd cannot
      # create it"), using create_homedir (skeleton copy + login.defs
      # mode); main() then re-chowns that tree to the account once it
      # exists (path_needs_parents). The pre-creation is what makes
      # `home: ""` fail with Python's "[Errno 2] No such file or
      # directory: ''" instead of reaching useradd.
      home_param = param_given?("home") ? @params["home"]? : nil
      path_needs_parents = false
      if home_param && create_home
        unless remote_dir_exists?(python_dirname(home_param))
          # main()'s own flag is `if user.home and user.create_home`, so
          # the empty string does not request the post-create chown.
          path_needs_parents = !home_param.empty?
          if failure = create_homedir(home_param)
            return failure
          end
        end
      end

      locked = given_param("password_lock").try { |v| true?(v) }
      no_user_group = given_param("group").nil? && group_exists?(name)
      args = PluginHelpers::UserState.useradd_args(
        name,
        given_param("uid"),
        given_param("group"),
        given_param("groups"),
        given_param("shell"),
        given_param("home"),
        given_param("comment"),
        true?(@params["system"]?),
        create_home,
        non_unique: true?(@params["non_unique"]?),
        skeleton: given_param("skeleton"),
        umask: given_param("umask"),
        inactive: given_param("password_expire_account_disable"),
        local: local,
        password: given_param("password"),
        password_locked: locked,
        expires: requested_expires,
        no_user_group: no_user_group,
        uid_min: given_param("uid_min"),
        uid_max: given_param("uid_max")
      )

      result = remote_exec("#{local ? "luseradd" : "useradd"} #{args.join(" ")}")
      return command_failure(result) unless result[:exit_code] == 0
      invalidate_shadow_cache
      stdout = result[:stdout]
      stderr = result[:stderr]

      # Ansible's local-path tail (create_user_useradd's post-
      # luseradd block): expiry via a separate lchage (luseradd has no
      # -e), supplementary groups via one lgroupmod -M per group
      # (luseradd has no -G) - order per its observed behavior: lchage
      # first. real ACCUMULATES each call's stdout/stderr into the
      # result's own stdout/stderr (out += _out; err += _err), which a
      # register/ to_json exposes.
      if local
        if expires = requested_expires
          days = PluginHelpers::UserState.local_expiry_days(expires)
          lchage = remote_exec("lchage -E '#{days}' #{shell_single_quote(name)}")
          stdout += lchage[:stdout]
          stderr += lchage[:stderr]
          return command_failure({exit_code: lchage[:exit_code], stdout: stdout, stderr: stderr}) unless lchage[:exit_code] == 0
          invalidate_shadow_cache
        end

        local_group_add_commands(name).each do |cmd|
          lgroupmod = remote_exec(cmd)
          stdout += lgroupmod[:stdout]
          stderr += lgroupmod[:stderr]
          return command_failure({exit_code: lgroupmod[:exit_code], stdout: stdout, stderr: stderr}) unless lgroupmod[:exit_code] == 0
        end
      end

      # main()'s path_needs_parents tail: chown the pre-created home to
      # the account's own uid/gid (real calls chown_homedir(info[2],
      # info[3], user.home)); a chown failure is a plain
      # exit_json(failed=True, msg=<Python OSError>).
      if path_needs_parents && (info = lookup(name)) && (home = home_param)
        if failure = chown_homedir(info.uid, info.gid, home)
          return failure
        end
      end

      created = PluginResult.new(changed: true, failed: false)
      attach_raw_command_output(created, stdout, stderr)
      created
    end

    private def modify(name : String, current : PluginHelpers::UserState::User, check_mode : Bool) : PluginResult
      local = local?
      # Real user.py's modify_user_usermod checks a given group: BEFORE
      # any flag/idempotency logic - a nonexistent group fails the task
      # even when nothing else would change (and in check mode too).
      if group = given_param("group")
        unless group_exists?(group)
          return PluginResult.new(changed: false, failed: true,
            msg: "Group #{group} does not exist")
        end
      end

      if group = missing_requested_group
        return PluginResult.new(changed: false, failed: true,
          msg: "Group #{group} does not exist")
      end

      # The argv is assembled in real's modify_user_usermod order: uid,
      # primary gid, supplementary-group flags, comment, home, shell,
      # expires, inactive, lock, password. The expiry flag only exists on
      # the shadow-utils path (local routes it through lchage below).
      expires_flag = local ? nil : pending_expires_flag(name)
      flags = PluginHelpers::UserState.usermod_flags(
        current,
        given_param("uid"),
        resolve_gid(given_param("group")),
        given_param("shell"),
        given_param("home"),
        given_param("comment"),
        non_unique: true?(@params["non_unique"]?),
        move_home: true?(@params["move_home"]?),
        inactive: given_param("password_expire_account_disable"),
        groups_flags: local ? [] of String : group_membership_flags(name),
        expires_flag: expires_flag,
        password_flags: password_flags(name)
      )

      # `local: true` moves supplementary-group work out of the usermod
      # call into one lgroupmod command per group (libuser has no -G).
      local_group_cmds = local ? local_group_commands(name) : [] of String
      local_expiry_days = local ? pending_local_expiry(name) : nil

      if flags.empty? && local_group_cmds.empty? && local_expiry_days.nil?
        return PluginResult.new(changed: false, failed: false)
      end

      return PluginResult.new(changed: true, failed: false) if check_mode

      modified : PluginResult? = nil
      stdout = ""
      stderr = ""
      unless flags.empty?
        result = remote_exec("#{local ? "lusermod" : "usermod"} #{flags.join(" ")} #{shell_single_quote(name)}")
        return command_failure(result) unless result[:exit_code] == 0
        invalidate_shadow_cache
        modified = PluginResult.new(changed: true, failed: false)
        stdout = result[:stdout]
        stderr = result[:stderr]
      end

      # Ansible's modify_user_usermod local-path tail: expiry via
      # lchage (after lusermod), then one lgroupmod add/del per group.
      # real accumulates every call's stdout/stderr into the one result.
      if days = local_expiry_days
        lchage = remote_exec("lchage -E '#{days}' #{shell_single_quote(name)}")
        stdout += lchage[:stdout]
        stderr += lchage[:stderr]
        return command_failure({exit_code: lchage[:exit_code], stdout: stdout, stderr: stderr}) unless lchage[:exit_code] == 0
        invalidate_shadow_cache
      end

      local_group_cmds.each do |cmd|
        lgroupmod = remote_exec(cmd)
        stdout += lgroupmod[:stdout]
        stderr += lgroupmod[:stderr]
        return command_failure({exit_code: lgroupmod[:exit_code], stdout: stdout, stderr: stderr}) unless lgroupmod[:exit_code] == 0
      end

      result = modified || PluginResult.new(changed: true, failed: false)
      attach_raw_command_output(result, stdout, stderr)
      result
    end

    # `groups:`/`append:` on an EXISTING user - found benchmarking
    # bsmeding.docker's own "Ensure docker users are added to the docker
    # group." (`groups: docker, append: true` against `root`, an
    # already-existing account). #modify's usermod_flags only ever
    # covered uid/group(primary)/shell/home/comment - groups:/append:
    # were read in #create (useradd -G) but never even looked at here,
    # so adding an existing user to a supplementary group silently did
    # nothing and always reported "already up to date" instead of
    # `usermod -G`/`-a -G`, unlike Ansible's own module.
    #
    # Current membership is read via `getent group` and each line's own
    # 4th (member-list) field - mirroring Ansible's own
    # `grp.getgrall()` + `name in g.gr_mem` check - rather than `id -Gn`,
    # which would also fold in the user's PRIMARY group (via passwd's
    # own gid field) and wrongly count that as a "current supplementary
    # group" even when the user isn't listed as an explicit member.
    private def group_membership_flags(name : String) : Array(String)
      # `groups: ""` is Ansible's "clear every supplementary group"
      # spelling - user.py treats a PRESENT-but-empty groups as an empty
      # target list, so with append: false the set-difference removes
      # every current membership (live-verified: Ansible reports changed
      # and the user leaves the groups; getent group shows no members).
      # An explicit null is filtered out by given_param (real: `groups
      # is not None` skips the whole block), and a `.presence` guard here
      # would have folded "" into "param absent" too, making the whole
      # modification a no-op ("User already up to date") - found live via
      # modules_systems.yml's membership-clearing probe.
      return [] of String unless given_param("groups")
      return [] of String if local?
      groups_val = given_param("groups")

      # A full-value `groups: "{{ list_var }}"` substitution renders a
      # real multi-item list as bracketed text (`['a', 'b']`) rather
      # than a real array - naively splitting THAT on comma produces
      # malformed group names ("['a'", " 'b']"). split_groups is
      # bracket-aware itself (it normalizes through
      # PluginHelpers::UserState.normalize_groups_value before
      # splitting).
      #
      # real's get_groups_set(remove_existing=False, names_only=True)
      # replaces every requested entry with the group's own NAME
      # (group_info[0]), so `groups: 27` becomes `-G sudo` - a numeric
      # gid is accepted by group_exists' grp.getgrgid() fast path but
      # usermod wants the name.
      requested = groups_val ? PluginHelpers::UserState.split_groups(groups_val).map { |group| resolve_group_name(group) } : [] of String
      current_groups = current_supplementary_groups(name)
      append = true?(@params["append"]?)

      # real (non-append) issues a usermod when
      # set(current_groups).symmetric_difference(groups) is non-empty;
      # with append: only a requested group the user lacks changes
      # anything (usermod -a -G re-listing already-held groups is
      # harmless but real still skips it).
      missing = !(requested - current_groups).empty?
      changed = missing || (!append && !(current_groups - requested).empty?)
      return [] of String unless changed

      flag = append ? "-a -G" : "-G"
      ["#{flag} #{Shell.single_quote(requested.join(","))}"]
    end

    # `local: true`'s lgroupmod equivalent of group_membership_flags -
    # full commands, not usermod flags (libuser has no -G): one
    # `lgroupmod -M <name> <group>` per added group, plus one
    # `lgroupmod -m <name> <group>` per removed group when not appending
    # (Ansible's own modify_user_usermod local branch, adds before
    # dels). Create path only ever needs the add half.
    private def local_group_commands(name : String) : Array(String)
      # Same present-but-empty clearing semantics as
      # #group_membership_flags above: an explicit null is filtered out
      # by given_param (real: `groups is not None` skips the whole
      # block), only "" clears.
      groups_val = given_param("groups")
      return [] of String if groups_val.nil?

      # real's modify local branch runs the same
      # get_groups_set(names_only=True), so a numeric gid becomes the
      # group's name here too.
      requested = PluginHelpers::UserState.split_groups(groups_val).map { |group| resolve_group_name(group) }
      current_groups = current_supplementary_groups(name)
      adds = (requested - current_groups).map { |group| "lgroupmod -M #{shell_single_quote(name)} #{shell_single_quote(group)}" }
      return adds if true?(@params["append"]?)

      dels = (current_groups - requested).map { |group| "lgroupmod -m #{shell_single_quote(name)} #{shell_single_quote(group)}" }
      adds + dels
    end

    # `local: true` create path: groups can't ride on luseradd (no -G),
    # so Ansible's create_user_useradd tail issues one
    # `lgroupmod -M <name> <group>` per group after it. real's tail walks
    # the same `groups` set create built with get_groups_set()'s DEFAULTS
    # (names_only=False), which returns the RAW entries - only the modify
    # path asks for names_only=True - so a numeric gid passes through
    # verbatim here, unlike every modify path.
    private def local_group_add_commands(name : String) : Array(String)
      groups_val = given_param("groups")
      return [] of String if groups_val.nil? || groups_val.empty?

      PluginHelpers::UserState.split_groups(groups_val).map do |group|
        "lgroupmod -M #{shell_single_quote(name)} #{shell_single_quote(group)}"
      end
    end

    private def current_supplementary_groups(name : String) : Array(String)
      result = remote_exec("getent group")
      return [] of String unless result[:exit_code] == 0

      result[:stdout].each_line.compact_map do |line|
        fields = line.split(':')
        next nil unless fields.size >= 4
        members = fields[3].split(',').map(&.strip)
        members.includes?(name) ? fields[0] : nil
      end.to_a
    end

    # `create_home:` is Ansible's canonical param name; `createhome:`
    # (no underscore) is its documented alias - the more commonly seen
    # spelling in real playbooks (caddy_ansible.caddy_ansible's own
    # `createhome: true`). Neither this codebase's params hash nor the
    # playbook parser normalizes module-arg aliases, so a role using only
    # the alias silently fell through to the default (harmlessly, since
    # the default already matches) - checked here so an explicit
    # `createhome: false` is honored too, not just the default case.
    private def wants_create_home? : Bool
      raw = @params["create_home"]? || @params["createhome"]?
      raw.nil? || true?(raw)
    end

    # Python's time.gmtime(float) rejection detail, or nil when the value
    # converts. `expires` is declared type='float', so every accepted
    # value is a C double; CPython calls libc's gmtime_r and words the
    # failure from errno (EOVERFLOW -> OSError 75, anything else ->
    # OverflowError "timestamp out of range for platform time_t").
    private def expires_conversion_error : String?
      return nil unless param_given?("expires")

      value =
        if native = non_string_param("expires")
          case raw = native.raw
          when Float64 then raw
          when Int64   then raw.to_f64
          when Bool    then raw ? 1.0 : 0.0
          else              return nil
          end
        else
          (@params["expires"]?.try(&.to_f64?)) || return nil
        end

      return "Invalid value NaN (not a number)" if value.nan?
      return "timestamp out of range for platform time_t" unless value.finite?
      # _PyTime_ObjectToTime_t refuses a double that does not fit time_t:
      # 2**63 and above (and below -(2**63)) are OverflowError, while
      # exactly -(2**63) still converts and libc's gmtime_r then fails
      # EOVERFLOW (live-verified).
      if value >= 9223372036854775808.0 || value < -9223372036854775808.0
        return "timestamp out of range for platform time_t"
      end
      seconds = value.to_i64

      tm = LibC::Tm.new
      return nil unless LibC.gmtime_r(pointerof(seconds), pointerof(tm)).null?
      if Errno.value == Errno::EOVERFLOW
        "[Errno #{Errno::EOVERFLOW.value}] Value too large for defined data type"
      else
        "timestamp out of range for platform time_t"
      end
    end

    # `expires:` as the module receives it after ansible-core's own
    # type='float' conversion (see UserState.expires_timestamp) - the raw
    # @params text alone drops a fractional YAML literal silently.
    private def requested_expires : Int64?
      PluginHelpers::UserState.expires_timestamp(non_string_param("expires"), @params["expires"]?)
    end

    # user.py's -p/-L/-U branch, positioned last in the usermod argv.
    # `password is not None` (not .presence): an empty-string password is
    # a requested value real hands to usermod as `-p ''`.
    private def password_flags(name : String) : Array(String)
      password = given_param("password")
      locked = given_param("password_lock").try { |v| true?(v) }
      return [] of String if password.nil? && locked.nil?

      update_password = @params["update_password"]? || "always"
      quote_password_flag(
        PluginHelpers::UserState.password_update_flags(shadow_password(name), password, update_password, locked)
      )
    end

    # The modify path's -e flag, or nil when expires: wasn't given or the
    # requested day already matches /etc/shadow. `local: true` never puts
    # -e on lusermod (libuser's lusermod has no expiry flag; Ansible's
    # own local branch routes expires: through `lchage -E <days>`).
    private def pending_expires_flag(name : String) : String?
      expires = requested_expires
      return nil unless expires
      return nil unless PluginHelpers::UserState.expires_changed?(expires, shadow_expire_days(name))

      "-e #{Shell.single_quote(PluginHelpers::UserState.expires_date(expires))}"
    end

    # `local: true` modify-path expiry: nil when expires: isn't given or
    # the shadow field already matches; the lchage -E day-count otherwise
    # (lusermod has no expiry flag, mirroring Ansible's own local
    # branch). lchage takes whole DAYS since epoch, not a date.
    private def pending_local_expiry(name : String) : Int64?
      expires = requested_expires
      return nil unless expires
      return nil unless PluginHelpers::UserState.expires_changed?(expires, shadow_expire_days(name))

      PluginHelpers::UserState.local_expiry_days(expires)
    end

    # The home: dir that still has to be created, or nil when create_home:
    # is off, the target already exists, or it is one of the placeholder
    # conventions system accounts use (/nonexistent, /dev/null,
    # /var/empty). This is Ansible's own main() tail, "handle missing
    # homedirs": it runs after the create/modify branch for an EXISTING
    # account, takes `home:` when the task gives one and the passwd
    # entry's own field otherwise, and reports changed even when usermod
    # itself had nothing to do. A role's `user:` task on a system account
    # whose home was never created therefore counts as a change under
    # ansible-playbook - RedHatOfficial.rhel9_cis_server_l1's
    # `password_lock` loop reported systemd-journal-remote changed (its
    # /var/log/journal/remote does not exist) where krikri said ok.
    PLACEHOLDER_HOME_DIRS = ["/nonexistent", "/dev/null", "/var/empty"]

    private def missing_home_directory(current : PluginHelpers::UserState::User) : String?
      return nil unless wants_create_home?
      # real: `if user.home is None: user.home = info[5]` - a GIVEN home
      # wins even when it is the empty string (which then fails
      # create_homedir with "[Errno 2] No such file or directory: ''").
      home = if param_given?("home")
               @params["home"]?
             else
               current.home
             end
      return nil unless home
      return nil if PLACEHOLDER_HOME_DIRS.includes?(home)
      return nil if remote_path_exists?(home)

      home
    end

    private def remote_dir_exists?(path : String) : Bool
      remote_exec("test -d #{shell_single_quote(path)}")[:exit_code] == 0
    end

    # /etc/login.defs content, read at most once per invocation - real's
    # create_homedir derives the new home's mode from it.
    @login_defs : String? = nil
    @login_defs_loaded = false

    private def login_defs_content : String?
      unless @login_defs_loaded
        result = remote_exec("cat /etc/login.defs")
        @login_defs = result[:exit_code] == 0 ? result[:stdout] : nil
        @login_defs_loaded = true
      end
      @login_defs
    end

    # Python's str(OSError) for the errno a failed mkdir/copy/chmod/chown
    # exits with: "[Errno N] <strerror>: '<path>'". GNU coreutils name
    # the failing path either inside curly quotes (UTF-8 locale) or
    # straight ones, followed by ": <strerror>", which is the same
    # strerror Python's exception carries - so the remote tool's own
    # stderr can be reworded byte for byte (the same trick
    # ssh_key_dir_failure already uses).
    OSERROR_ERRNOS = {
      "No such file or directory"         => 2,
      "Permission denied"                 => 13,
      "File exists"                       => 17,
      "Not a directory"                   => 20,
      "No space left on device"           => 28,
      "Read-only file system"             => 30,
      "Operation not permitted"           => 1,
      "Too many levels of symbolic links" => 40,
      "Disk quota exceeded"               => 122,
    }

    # real's create_homedir/chown_homedir report a failed syscall with
    # `module.exit_json(failed=True, msg=to_native(e))` - a plain
    # changed/failed/exception/msg result with NO name/rc echo
    # (live-verified: modify root's home to an unwritable path registers
    # {"changed": false, "failed": true, "exception": "(traceback
    # unavailable)", "msg": "[Errno 13] Permission denied: '/root2'"}).
    private def python_oserror_failure(stderr : String) : PluginResult
      path = ""
      reason = ""
      stderr.lines.reverse_each do |line|
        if match = line.match(/[‘']([^‘'’]*)[’']\s*:\s*(.+?)\s*$/)
          path = match[1]
          reason = match[2]
          break
        end
      end
      errno = OSERROR_ERRNOS[reason]? || 1
      PluginResult.new(changed: false, failed: true,
        msg: reason.empty? ? stderr.strip : "[Errno #{errno}] #{reason}: '#{path}'",
        key_order: %w[changed failed exception msg])
    end

    # real's create_homedir: with a usable skeleton directory, copytree
    # it (symlinks kept); otherwise plain os.makedirs. Then chmod the new
    # home to login.defs' HOME_MODE/UMASK-derived mode. Returns nil on
    # success, real's exit_json(failed=True, msg=...) shape on failure.
    private def create_homedir(home : String) : PluginResult?
      return nil if remote_path_exists?(home)

      q_home = shell_single_quote(home)
      skel = param_given?("skeleton") ? @params["skeleton"]?.to_s : "/etc/skel"
      cmd = if skel != "/dev/null" && remote_dir_exists?(skel)
              "mkdir -p #{q_home} && cp -a #{shell_single_quote(skel)}/. #{q_home}/"
            else
              "mkdir -p #{q_home}"
            end
      created = remote_exec(cmd)
      return python_oserror_failure(created[:stderr]) unless created[:exit_code] == 0

      if defs = login_defs_content
        mode = PluginHelpers::UserState.home_mode(defs)
        chmod = remote_exec("chmod 0#{mode.to_s(8)} #{q_home}")
        return python_oserror_failure(chmod[:stderr]) unless chmod[:exit_code] == 0
      end
      nil
    end

    # real's chown_homedir(uid, gid, path): the uid/gid come from the
    # account's own passwd entry (not its name), and a refused chown is
    # the same plain exit_json(failed=True, msg=...) shape.
    private def chown_homedir(uid : String, gid : String, path : String) : PluginResult?
      result = remote_exec("chown -R #{Shell.single_quote("#{uid}:#{gid}")} #{shell_single_quote(path)}")
      return nil if result[:exit_code] == 0

      python_oserror_failure(result[:stderr])
    end

    # `getent passwd`'s own primary-group field is always a raw GID
    # number, but group: is commonly given as a group *name* (the far
    # more common real-playbook usage) - comparing a name against that
    # numeric current GID string-for-string never matches, so every run
    # would emit `usermod -g <name>` again even when the account already
    # has exactly that group, making the whole modify() path silently
    # non-idempotent whenever group: is a name rather than a raw GID.
    # Found via a real playbook run over real SSH reporting changed: true
    # on every single rerun despite nothing actually changing. Resolved
    # to a GID here (via `getent group`) before comparison - already-
    # numeric input is passed through unchanged, and usermod itself
    # accepts a GID just as well as a name, so this resolved value is
    # correct for both the comparison and the eventual usermod call.
    # real's group_exists tries `grp.getgrgid(int(group))` FIRST and only
    # then getgrnam: `groups: 27` is a gid, not a group literally named
    # "27", and an empty name never resolves (real: int('') ValueError,
    # getgrnam('') KeyError -> "Group  does not exist").
    private def group_exists?(group : String) : Bool
      return false if group.empty?
      return true if group.matches?(/\A\d+\z/) && group_name_for_gid(group)

      remote_exec("getent group #{shell_single_quote(group)}")[:exit_code] == 0
    end

    # The group NAME owning *gid*, or nil - real's group_info()[0] for a
    # numeric argument. NSS has no name-from-gid lookup tool, so walk
    # `getent group`'s own output (the same source real's
    # grp.getgrall() reads).
    private def group_name_for_gid(gid : String) : String?
      result = remote_exec("getent group")
      return nil unless result[:exit_code] == 0

      result[:stdout].each_line do |line|
        fields = line.split(':')
        next unless fields.size >= 3 && fields[2] == gid
        return fields[0]
      end
      nil
    end

    # real's get_groups_set(names_only=True) maps each requested groups:
    # entry through group_info()[0], so a numeric gid reaches usermod as
    # the group's name; a name (or an unresolvable numeric text, which
    # real would already have failed) passes through unchanged.
    private def resolve_group_name(group : String) : String
      return group unless group.matches?(/\A\d+\z/)

      group_name_for_gid(group) || group
    end

    private def resolve_gid(group : String?) : String?
      return nil unless group
      return group if group.matches?(/\A\d+\z/)

      result = remote_exec("getent group #{shell_single_quote(group)}")
      return group unless result[:exit_code] == 0

      result[:stdout].strip.split(':')[2]? || group
    end

    # Shadow data comes from `getent shadow <name>` - the same NSS walk
    # CPython's getspnam() makes, which is how ansible-core's user.py
    # reads spwd (libc). `cat /etc/shadow` only ever saw the LOCAL file,
    # so an NSS-backed account (SSSD/LDAP: /etc/shadow has no line) read
    # as "no password/expiry data" here while real read the directory's
    # own record, and on a host whose shadow file is not cat-readable for
    # the module's user, real still resolved it through NSS.
    #
    # One entry per name, cached per invocation (up to three reads used
    # to cost a round trip each); invalidated after every successful
    # account mutation so later reads see the task's own changes.
    @shadow_entries = Hash(String, String?).new

    private def shadow_entry(name : String) : String?
      @shadow_entries.fetch(name) do
        result = remote_exec("getent shadow #{shell_single_quote(name)}")
        entry = if result[:exit_code] == 0
                  result[:stdout].each_line.find { |line| line.starts_with?("#{name}:") }
                end
        @shadow_entries[name] = entry
      end
    end

    private def invalidate_shadow_cache : Nil
      @shadow_entries.clear
    end

    private def shadow_password(name : String) : String?
      entry = shadow_entry(name)
      entry ? PluginHelpers::UserState.shadow_password(entry, name) : nil
    end

    private def shadow_expire_days(name : String) : Int32?
      entry = shadow_entry(name)
      entry ? PluginHelpers::UserState.shadow_expire_days(entry, name) : nil
    end

    # The hash value following a "-p" flag is shell-quoted here (not
    # inside plugin_helpers/user_state.cr, which stays pure logic with no
    # shell-escaping concerns) since a real crypt hash (`$6$salt$hash`)
    # almost always contains `$`, which `remote_exec`'s underlying
    # `/bin/bash -c` would otherwise try to expand as a variable,
    # silently corrupting the password being set.
    private def quote_password_flag(flags : Array(String)) : Array(String)
      flags.map_with_index { |flag, i| i > 0 && flags[i - 1] == "-p" ? shell_single_quote(flag) : flag }
    end

    # AnsibleModule.exit_json runs remove_values over the WHOLE result
    # with every non-empty no_log param value (user.py: password: and
    # ssh_key_passphrase:), so a value equal to the secret becomes
    # VALUE_SPECIFIED_IN_NO_LOG_PARAMETER and every occurrence inside a
    # string becomes eight stars. A useradd/usermod that echoes its argv
    # (or a tool naming the hash in an error) therefore never carries the
    # hash to the controller - live-verified: `useradd -p ********` where
    # the remote command really received the hash.
    NO_LOG_REDACTION = "********"
    NO_LOG_SENTINEL  = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER"

    private def no_log_secrets : Array(String)
      [@params["password"]?, @params["ssh_key_passphrase"]?].compact.reject(&.empty?)
    end

    private def redact_no_log(text : String) : String
      secrets = no_log_secrets
      return text if secrets.empty?
      return NO_LOG_SENTINEL if secrets.includes?(text)

      secrets.each { |secret| text = text.gsub(secret, NO_LOG_REDACTION) }
      text
    end

    # Raw stdout/stderr carrier on the intermediate create/modify result -
    # #ensure_present re-attaches these (with the paired *_lines keys) to
    # the merged result via #attach_command_output.
    private def attach_raw_command_output(result : PluginResult, stdout : String, stderr : String) : Nil
      stdout = redact_no_log(stdout)
      stderr = redact_no_log(stderr)
      result.extra["stdout"] = JSON::Any.new(stdout) unless stdout.empty?
      result.extra["stderr"] = JSON::Any.new(stderr) unless stderr.empty?
    end

    # real user.py: fail_json(name=self.name, msg=err, rc=rc) - the raw
    # stderr as msg (no "Failed to ..." prefix), plus name and rc; the
    # registered key order puts the fail_json kwargs first (name, rc,
    # live-verified vs 2.19.11: useradd UID-0 failure registers [name,
    # rc, failed, msg, changed, exception]).
    private def command_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: redact_no_log(result[:stderr]),
        name: @params["name"]?, rc: result[:exit_code], key_order: USER_CMD_FAIL_ORDER)
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Missing required parameter: #{name}")
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::UserPlugin.new(config)
plugin.run
