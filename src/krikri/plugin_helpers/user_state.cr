require "json"

require "../shell"

module Krikri
  module PluginHelpers
    # UserState - pure logic for parsing `getent passwd` output and
    # deciding what (if anything) needs to change to reconcile a user
    # account with its desired state. No I/O here: the plugin itself calls
    # getent/useradd/etc and hands the results in as plain strings.
    module UserState
      record User, name : String, uid : String, gid : String, comment : String, home : String, shell : String

      # Parses a single `getent passwd <name>` line:
      # "name:password:uid:gid:comment:home:shell"
      def self.parse(line : String) : User?
        fields = line.strip.split(":")
        return nil if fields.size < 7
        User.new(fields[0], fields[2], fields[3], fields[4], fields[5], fields[6])
      end

      # `groups: "{{ list_var }}"` (a full-value bare-variable
      # substitution of a real multi-item list, as opposed to a literal
      # YAML `groups:` list - already comma-joined by the parser before
      # this ever runs) arrives as the double-quoted JSON the wire
      # serialized it to (see substitute_task_params's whole-single-span
      # comment) - parse it back into real elements to comma-join for
      # `useradd -G`. Previously the whole bracketed string went into
      # `useradd -G` as ONE malformed group-list argument and useradd
      # failed "group ... does not exist" for the bracket-stuck pieces.
      # Found via kostiantyn-nemchenko.mongodb_exporter's own
      # `groups: "{{ mongodb_exporter_system_groups }}"` on `user:`'s
      # create (useradd) path.
      #
      # ONLY valid JSON, though - never a Python-repr repair pass: a
      # value that merely LOOKS like a container (a literal
      # `groups: "['a']"` string, or a `{% if %}...{% else %}['a']{%
      # endif %}` block's rendered output) is a plain STRING in
      # ansible-core - native typing requires the template's whole AST
      # to be one output node wrapping one expression, so block-tag
      # output is never re-parsed (live-verified vs ansible-playbook
      # 2.19.11, see apt.cr's parse_package_names). The repr-looking
      # string passes through unchanged and `useradd -G` fails on it
      # exactly like Ansible's comma-split garbage does.
      def self.normalize_groups_value(raw : String) : String
        stripped = raw.strip
        return raw unless stripped.starts_with?('[') && stripped.ends_with?(']')

        list = (Array(String).from_json(stripped) rescue nil)
        list ? list.join(",") : raw
      end

      # useradd argument list for a brand new account, in the exact order
      # ansible-core 2.21.6's generic User.create_user_useradd appends them:
      # uid, group, groups, comment, home, shell, expires, inactive,
      # password, the create_home branch (-m/-M, -k, -K UMASK), -r,
      # uid_min/uid_max, name. The order is not cosmetic - the previous
      # builder appended -p after the name and then re-inserted -e by
      # popping the LAST argument, so a task giving both password: and
      # expires: emitted `useradd ... <name> -p -e 2030-01-01 <hash>`:
      # useradd read "-e" as the password value and the date as a second
      # operand. Live-verified order: `useradd -u 4242 -o -g daemon
      # -c Hello -d /tmp/x -s /bin/zsh -e 2030-01-01 -f 30 -p <hash>
      # -m -k /etc/skel -K UMASK=027 -r <name>`.
      def self.useradd_args(
        name : String,
        uid : String?,
        gid : String?,
        groups : String?,
        shell : String?,
        home : String?,
        comment : String?,
        system : Bool,
        create_home : Bool,
        non_unique : Bool = false,
        skeleton : String? = nil,
        umask : String? = nil,
        inactive : String? = nil,
        local : Bool = false,
        password : String? = nil,
        password_locked : Bool? = nil,
        expires : Int64? = nil,
        no_user_group : Bool = false,
        uid_min : String? = nil,
        uid_max : String? = nil,
      ) : Array(String)
        # A blank (non-nil but empty) value - e.g. `groups: "{{
        # some_var }}"` where some_var is YAML `null`, Ansible's
        # own format_value renders that to "" - used to add a flag with
        # no value at all ("-G " with nothing after it). Joined into one
        # shell command string with the following flags, that shifted
        # every subsequent token left by one: the *next* flag's own name
        # (e.g. "-c") got consumed as if it were THIS flag's value,
        # producing useradd's own "group '-c' does not exist" - a
        # confusing error with no evident tie back to an unrelated blank
        # groups:/uid:/etc param. Found via ansible-community.ansible-
        # vault's own `groups: "{{ vault_groups }}"` (vault_groups:
        # null in defaults/main.yml).
        # `groups: "{{ some_var | default([]) }}"` where some_var is
        # undefined - a very common "optional supplementary groups"
        # idiom (found via andrewrothstein.gitlab_runner's own "Add the
        # gitlab-runner user to other groups" task, round 185) - renders
        # the empty list's own text form "[]" through this codebase's
        # non-native `{{ }}` substitution, same as Python's `str([])`
        # would. Ansible's `groups:` argspec is `type: list`, and
        # `check_type_list` recognizes a string shaped like `[...]` and
        # parses it back into a real (here, empty) list via
        # `ast.literal_eval` BEFORE ever reaching useradd - so
        # Ansible passes no `-G` at all. This codebase has no such
        # generic list-arg parsing, so `groups.presence` alone treats the
        # literal text "[]" as a real (single, malformed) group name,
        # producing `useradd: group '[]' does not exist`. Narrowly
        # special-case the empty-list text here rather than building a
        # general string-to-list arg coercion for a single call site.
        args = [] of String
        # Every value is single-quoted for the /bin/bash -c it will be
        # embedded in: comment:/home:/shell: are task-controlled strings
        # and unquoted interpolation let a `$(...)`/backtick inside one
        # execute as root (String#inspect, previously used for the
        # comment, does NOT escape $ or backticks).
        append_account_args(args, uid, gid, non_unique, no_user_group, local, groups)
        append_detail_args(args, comment, home, shell)
        append_expiry_args(args, expires, inactive, local)
        append_password_args(args, password, password_locked)
        append_home_args(args, create_home, skeleton, umask, local)
        append_tail_args(args, name, system, uid_min, uid_max)
        args
      end

      private def self.append_account_args(args : Array(String), uid : String?, gid : String?,
                                           non_unique : Bool, no_user_group : Bool, local : Bool,
                                           groups : String?) : Nil
        if u = uid.presence
          args << "-u #{Shell.single_quote(u)}"
          # non_unique: -o is only ever meaningful alongside -u (a duplicate
          # uid is the only thing it permits) - Ansible nests it inside
          # its own uid branch, live-verified (the Ansible module emits
          # `useradd -u 60000 -o ...` and `usermod -u 60001 -o ...`, and
          # nothing when the uid isn't (re)set).
          args << "-o" if non_unique
        end
        # `group:` is compared with `is not None` by real, so an empty
        # string is a requested (and nonexistent) group, not "absent" -
        # create()'s own group_exists? gate fails it with "Group  does
        # not exist" before this builder runs.
        if g = gid
          args << "-g #{Shell.single_quote(g)}"
        elsif no_user_group
          # A group with the same name as the account already exists and
          # group: wasn't given: real stops useradd's own private-group
          # creation with -N (libuser's luseradd spells it -n). It sits
          # here, before -G, exactly where real's group branch would.
          args << (local ? "-n" : "-N")
        end
        append_group_args(args, groups.presence, local)
      end

      private def self.append_detail_args(args : Array(String), comment : String?, home : String?, shell : String?) : Nil
        args << "-c #{Shell.single_quote(comment)}" if comment
        args << "-d #{Shell.single_quote(home)}" if home
        # shell/home/comment are compared with `is not None` by Ansible's
        # own create_user_useradd, so a value rendering to the empty string
        # still becomes `-s ''`/`-d ''`/`-c ''` there (issue #2412's
        # create-path sibling: a check-mode `command:` task registers
        # stdout "" and that is a requested value, not an absent one).
        args << "-s #{Shell.single_quote(shell)}" if shell
      end

      # expires/inactive/password land BEFORE the create_home branch in
      # real's argv: `... -e 2030-01-01 -f 30 -p <hash> -m ...`.
      private def self.append_expiry_args(args : Array(String), expires : Int64?, inactive : String?, local : Bool) : Nil
        if exp = expires
          # libuser's luseradd has no -e; the local path routes expiry
          # through a separate `lchage -E <days>` after creation.
          args << "-e" << Shell.single_quote(expires_date(exp)) unless local
        end
        unless (inact = inactive.presence).nil?
          args << "-f #{Shell.single_quote(inact)}"
        end
      end

      # password_lock: true prefixes the hash with usermod's own lock
      # marker (!<hash>), which is how real asks useradd to store a
      # locked hash in one argv.
      private def self.append_password_args(args : Array(String), password : String?, locked : Bool?) : Nil
        if pw = password
          args << "-p" << Shell.single_quote(locked == true ? "!#{pw}" : pw)
        end
      end

      private def self.append_tail_args(args : Array(String), name : String, system : Bool,
                                        uid_min : String?, uid_max : String?) : Nil
        args << "-r" if system
        # uid_min/uid_max are int-typed; real appends str(int) after -r.
        if umin = uid_min.try(&.to_i64?)
          args << "-K #{Shell.single_quote("UID_MIN=#{umin}")}"
        end
        if umax = uid_max.try(&.to_i64?)
          args << "-K #{Shell.single_quote("UID_MAX=#{umax}")}"
        end
        args << Shell.single_quote(name)
      end

      # Supplementary-groups flag for useradd - `local: true` never uses
      # -G: libuser's luseradd has no supplementary-group flag,
      # Ansible adds each group with a separate
      # `lgroupmod -M <name> <group>` call after luseradd instead.
      private def self.append_group_args(args : Array(String), groups_val : String?, local : Bool) : Nil
        return if local || groups_val.nil? || groups_val.empty? || groups_val == "[]"

        args << "-G #{Shell.single_quote(normalize_groups_value(groups_val))}"
      end

      # Home-directory flags for useradd (create_home's -m/-M plus the
      # skeleton/umask pair that Ansible only ever threads through
      # inside the create_home branch). `local: true` never passes -m
      # (libuser's luseradd has no -m; Ansible skips it, the
      # caller's lgroupmod/lchage tail is what remains), but skeleton/
      # umask still go through as -k/-K.
      private def self.append_home_args(args : Array(String), create_home : Bool, skeleton : String?, umask : String?, local : Bool) : Nil
        if create_home
          args << "-m" unless local
          args << "-k #{Shell.single_quote(skeleton)}" if skeleton
          args << "-K #{Shell.single_quote("UMASK=#{umask}")}" if umask
        else
          args << "-M"
        end
      end

      # usermod flags needed to reconcile an existing account with the
      # desired attributes, in 2.21.6's modify_user_usermod order: uid
      # ([-o]), primary gid, supplementary-group flags, comment, home
      # ([-m]), shell, expires, inactive (-f), lock (-L/-U), password
      # (-p). Only attributes that were actually requested (non-nil) and
      # differ from the current value produce a flag.
      #
      # groups_flags/expires_flag/password_flags are woven in by the
      # caller because real builds them from separate lookups (group
      # membership, /etc/shadow, the lock state) but appends each at ITS
      # position in the same argv.
      def self.usermod_flags(
        current : User,
        uid : String?,
        gid : String?,
        shell : String?,
        home : String?,
        comment : String?,
        non_unique : Bool = false,
        move_home : Bool = false,
        inactive : String? = nil,
        groups_flags : Array(String) = [] of String,
        expires_flag : String? = nil,
        password_flags : Array(String) = [] of String,
      ) : Array(String)
        flags = [] of String
        append_usermod_account_flags(flags, current, uid, gid, non_unique)
        flags.concat(groups_flags)
        append_usermod_detail_flags(flags, current, comment, home, shell, move_home)
        flags << expires_flag if expires_flag
        # password_expire_account_disable (usermod's -f INACTIVE) has NO
        # idempotency comparison in Ansible's modify_user_usermod -
        # whenever the param is given it's appended unconditionally, so a
        # run carrying it reports changed even when everything already
        # matches (verified against the Ansible module's source and live
        # run: `usermod -u 60001 -o -d <home> -m -f 30 nobody`).
        unless (inact = inactive.presence).nil?
          flags << "-f #{Shell.single_quote(inact)}"
        end
        flags.concat(password_flags)
        flags
      end

      private def self.append_usermod_account_flags(flags : Array(String), current : User,
                                                    uid : String?, gid : String?, non_unique : Bool) : Nil
        if u = uid.presence
          # real compares int(info[2]) != int(self.uid); comparing the
          # digit text keeps a zero-padded spelling ("007") idempotent.
          if numeric_changed?(u, current.uid)
            flags << "-u #{Shell.single_quote(u)}"
            # -o only ever rides along with a uid that's actually changing -
            # Ansible nests it inside its own diff branch, never on its own.
            flags << "-o" if non_unique
          end
        end
        if g = gid.presence
          flags << "-g #{Shell.single_quote(g)}" if numeric_changed?(g, current.gid)
        end
      end

      private def self.append_usermod_detail_flags(flags : Array(String), current : User,
                                                   comment : String?, home : String?,
                                                   shell : String?, move_home : Bool) : Nil
        flags << "-c #{Shell.single_quote(comment)}" if (com = comment) && com != current.comment
        if (h = home) && h != current.home
          # -m only ever rides along with an actual -d change.
          flags << "-d #{Shell.single_quote(h)}"
          flags << "-m" if move_home
        end
        flags << "-s #{Shell.single_quote(shell)}" if (sh = shell) && sh != current.shell
      end

      # Ansible compares uid/gid as ints (`info[2] != int(self.uid)`), so
      # a zero-padded but numerically equal value is no change. A
      # non-numeric value (argspec already rejects those) falls back to
      # the plain text comparison.
      private def self.numeric_changed?(desired : String, current : String) : Bool
        if wanted = desired.to_i64?
          return wanted != current.to_i64?
        end
        desired != current
      end

      # user.py's remove_user_userdel builds `[userdel] (-f when force and
      # not local) (-r when remove) <name>` in that order - luserdel never
      # takes -f (its `and not self.local` guard).
      def self.userdel_args(name : String, remove_home : Bool, force : Bool = false, local : Bool = false) : Array(String)
        args = [] of String
        args << "-f" if force && !local
        args << "-r" if remove_home
        args << Shell.single_quote(name)
        args
      end

      # `/etc/shadow`'s own password-ageing fields (min/max/warn - the 4th/
      # 5th/6th colon-separated fields), for `password_expire_min:`/`_max:`/
      # `_warn:`'s idempotency check. Ansible's user module sets these
      # via `chage`, a separate call after useradd/usermod - neither
      # supports password-ageing flags directly (usermod's own `-m` means
      # "move home directory", not "min days"). nil for a field the account
      # has no value for at all (a freshly `useradd`'d account with no
      # `-m`/`-M`/`-W`-equivalent given), matching a missing param's own nil.
      record ShadowAgeing, min : String?, max : String?, warn : String?

      def self.shadow_ageing(shadow_content : String, name : String) : ShadowAgeing
        shadow_content.each_line do |line|
          fields = line.split(':')
          next unless fields.size >= 6 && fields[0] == name
          return ShadowAgeing.new(blank_to_nil(fields[3]), blank_to_nil(fields[4]), blank_to_nil(fields[5]))
        end
        ShadowAgeing.new(nil, nil, nil)
      end

      private def self.blank_to_nil(field : String) : String?
        field.empty? ? nil : field
      end

      # `/etc/shadow`'s own account-expiration field (the 8th
      # colon-separated field, days since epoch) - nil if the account
      # has no expiration set or no shadow entry at all.
      def self.shadow_expire_days(shadow_content : String, name : String) : Int32?
        shadow_content.each_line do |line|
          fields = line.split(':')
          next unless fields.size >= 8 && fields[0] == name
          return fields[7].empty? ? nil : fields[7].to_i?
        end
        nil
      end

      # `expires:`'s own value as ansible's user module sees it. The param
      # is type='int', so ansible-core's check_type_int runs before the
      # module body: a native YAML float truncates toward zero (a task
      # asking for `expires: 97.90182453979152` reaches user.py as 97),
      # and a decimal STRING goes through int(Decimal(...))'s own
      # truncation. Every param reaches a plugin as text plus, for a
      # non-string YAML literal, the parser's native view, so reading the
      # demoted text with to_i64? alone made the whole expires: branch
      # silently disappear for a fractional literal - issue #2126: the new
      # account's shadow expire field stayed empty where ansible's
      # `useradd -e 1970-01-01` wrote `0`.
      def self.expires_timestamp(native : JSON::Any?, raw : String?) : Int64?
        if native
          return case value = native.raw
          when Int64   then value
          when Float64 then truncate_float(value)
          when Bool    then value ? 1_i64 : 0_i64
          end
        end
        return nil unless text = raw
        if int = text.to_i64?
          return int
        end
        text.to_f64?.try { |float| truncate_float(float) }
      end

      # Python's int() on a float: truncation toward zero, nil for the
      # non-finite values Decimal/int() reject too.
      private def self.truncate_float(value : Float64) : Int64?
        return nil unless value.finite?
        value.to_i64
      rescue OverflowError
        nil
      end

      # `expires:`'s own Unix-timestamp-to-useradd/usermod-`-e`-value
      # conversion - verified against the Ansible module's own
      # source: `time.gmtime(timestamp)` then `strftime('%Y-%m-%d', ...)`
      # (UTC, matching `time.gmtime`'s own UTC-not-local semantics) for a
      # non-negative timestamp; a NEGATIVE timestamp (Ansible's own
      # documented "-1 to remove" convention) maps to the empty string,
      # `useradd`/`usermod -e ''` being how those commands themselves
      # clear an existing expiration date.
      def self.expires_date(timestamp : Int64) : String
        return "" if timestamp < 0
        Time.unix(timestamp).to_utc.to_s("%Y-%m-%d")
      end

      # Ansible's own usermod-path idempotency check compares
      # `/etc/shadow`'s own expire field (whole days since epoch) against
      # the requested timestamp's own day-since-epoch, NOT a full-
      # precision timestamp comparison - a `expires:` value that maps to
      # the SAME calendar day as what's already set is treated as
      # unchanged, matching `int(math.floor(expires)) // 86400` against
      # `current_expires` (itself already whole days from `/etc/shadow`).
      def self.expires_changed?(timestamp : Int64, current_days : Int32?) : Bool
        wanted_days = timestamp < 0 ? -1 : (timestamp // 86400).to_i32
        current = current_days || -1
        wanted_days != current
      end

      # `local: true`'s expires conversion - unlike the normal path's
      # useradd/usermod `-e YYYY-MM-DD`, libuser's lchage takes whole DAYS
      # since epoch (`-E`), Ansible's own `int(floor(expires)) //
      # 86400` (or -1, lchage's clear-value, for a negative timestamp).
      # Live-verified: the Ansible module emits `lchage -E 21915` for
      # `expires: 1893456000`.
      def self.local_expiry_days(timestamp : Int64) : Int64
        timestamp < 0 ? -1_i64 : timestamp // 86400
      end

      # `chage -m <min> -M <max> -W <warn> <name>` flags needed to
      # reconcile the account's current password-ageing fields with the
      # desired ones - only ever emitted for a param that was actually
      # given (non-nil) and differs from the current value, same
      # changed_flag convention every other *_flags helper here uses.
      def self.chage_flags(current : ShadowAgeing, min : String?, max : String?, warn : String?) : Array(String)
        # libc's sp_min/sp_max/sp_warn are -1 for an empty /etc/shadow
        # field (getspnam fills the missing values with -1), and real
        # compares the int param against them: `password_expire_min: -1`
        # on an account with no min set is therefore already converged,
        # while `0` is a change. Comparing against "" reported every
        # negative value as a change.
        [
          changed_flag("-m", min, current.min || "-1"),
          changed_flag("-M", max, current.max || "-1"),
          changed_flag("-W", warn, current.warn || "-1"),
        ].compact
      end

      # The requested `groups:`/`append:` list, split the way real's
      # get_groups_set does: `set(x.strip() for x in groups.split(',')
      # if x)` - a piece is dropped only when it is EMPTY BEFORE the
      # strip, so `groups: " "` is the single group "" and fails
      # group_exists("") with "Group  does not exist" (live-verified),
      # exactly like a trailing comma after a real name is harmless.
      def self.split_groups(raw : String) : Array(String)
        normalize_groups_value(raw).split(',').reject(&.empty?).map(&.strip)
      end

      # The home-directory mode real's create_homedir derives from
      # /etc/login.defs: HOME_MODE wins over UMASK (its own comment:
      # "HOME_MODE has higher precedence as UMASK"), a bare fallback of
      # 0755 follows useradd's UMASK=022 default, and 0666 is the
      # 0o777 & ~umask starting point. nil when login.defs is absent, in
      # which case real leaves whatever mkdir/copytree produced.
      def self.home_mode(login_defs : String) : Int32
        mode = 0o755
        login_defs.each_line do |line|
          if match = line.match(/^HOME_MODE\s+(\d+)$/)
            return match[1].to_i(8)
          end
          if match = line.match(/^UMASK\s+(\d+)$/)
            mode = 0o777 & ~match[1].to_i(8)
          end
        end
        mode
      end

      # Extracts the `/etc/shadow` password-hash field (the 2nd
      # colon-separated field) for *name* from a real `/etc/shadow`'s
      # full content - verified against Ansible's own
      # `parse_shadow_file` (the fallback it uses when Python's `spwd`
      # module isn't available, which is the only shadow-reading strategy
      # this codebase replicates - no `getspnam`-equivalent libc binding
      # is needed just to read a field this codebase can already get by
      # shelling `cat /etc/shadow`, the same `remote_exec` local/remote
      # split every other plugin already uses). nil if the account has no
      # shadow entry at all (matches Ansible's own empty-string
      # default becoming an empty comparison target).
      def self.shadow_password(shadow_content : String, name : String) : String?
        shadow_content.each_line do |line|
          fields = line.split(':')
          next unless fields.size >= 2 && fields[0] == name
          return fields[1]
        end
        nil
      end

      # Ansible compares password hashes with a leading `!` (its own
      # lock-marker prefix) stripped from both sides before comparing -
      # verified against its own `info[1].lstrip('!') != self.password.lstrip('!')`
      # - so locking/unlocking alone never looks like a password change.
      def self.password_matches?(current_hash : String, desired_password : String) : Bool
        current_hash.lstrip('!') == desired_password.lstrip('!')
      end

      # usermod flags to reconcile an existing account's password/lock
      # state - verified against Ansible's own modify_user_usermod
      # logic (including the real, easy-to-miss detail that a queued `-L`/
      # `-U` gets folded into `-p '!hash'`/`-p hash` instead, rather than
      # coexisting with it, whenever both a password update and a lock
      # state are requested together - `-p` and `-L`/`-U` are mutually
      # exclusive usermod flags).
      #
      # - `update_password: "on_create"` (Ansible's other allowed
      #   value, vs. the default `"always"`) means an existing account's
      #   password is never touched here at all, only at creation time -
      #   this codebase's own mysql_user.cr already documents the same
      #   simplification for MySQL: unlike Ansible, this can't
      #   compare a *candidate cleartext* password to a stored hash (the
      #   caller is always expected to pass an already-hashed value, same
      #   as Ansible itself requires), so "unchanged" here means
      #   "the given hash already matches what's stored," not "the
      #   account's password is already this."
      def self.password_update_flags(current_hash : String?, desired_password : String?, update_password : String, locked : Bool?) : Array(String)
        if desired_password && update_password == "always" && !password_matches?(current_hash || "", desired_password)
          return ["-p", locked ? "!#{desired_password}" : desired_password]
        end

        lock_flag(current_hash, locked)
      end

      # -L/-U only ever apply on their own when #password_update_flags
      # above didn't already fold the lock state into a -p change.
      private def self.lock_flag(current_hash : String?, locked : Bool?) : Array(String)
        currently_locked = (current_hash || "").starts_with?('!')

        if locked == true && !currently_locked
          ["-L"]
        elsif locked == false && currently_locked
          ["-U"]
        else
          [] of String
        end
      end

      private def self.changed_flag(flag : String, desired : String?, current : String) : String?
        return nil if desired.nil? || desired.empty? || desired == current
        "#{flag} #{Shell.single_quote(desired)}"
      end
    end
  end
end
