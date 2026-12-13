require "../minitest_helper"
require "../../src/krikri/plugin_helpers/user_state"

private alias UserState = Krikri::PluginHelpers::UserState

private SAMPLE_LINE   = "alice:x:1001:1001:Alice Example:/home/alice:/bin/bash"
private SAMPLE_USER   = UserState.parse(SAMPLE_LINE).as(UserState::User)
private SHADOW_SAMPLE = "root:!:19900:0:99999:7:::\nalice:$6$abc$hash:19900:0:99999:7:::\n"

describe UserState do
  describe ".parse" do
    it "parses a getent passwd line" do
      user = SAMPLE_USER
      user.name.must_equal("alice")
      user.uid.must_equal("1001")
      user.gid.must_equal("1001")
      user.comment.must_equal("Alice Example")
      user.home.must_equal("/home/alice")
      user.shell.must_equal("/bin/bash")
    end

    it "returns nil for a malformed line" do
      UserState.parse("too:few:fields").must_be_nil
    end
  end

  describe ".useradd_args" do
    it "includes only the flags that were specified" do
      args = UserState.useradd_args("bob", "1002", nil, nil, "/bin/zsh", nil, nil, false, true)
      args.must_equal(["-u '1002'", "-s '/bin/zsh'", "-m", "'bob'"])
    end

    it "uses -M when create_home is false" do
      args = UserState.useradd_args("bob", nil, nil, nil, nil, nil, nil, false, false)
      args.must_equal(["-M", "'bob'"])
    end

    it "includes -r for a system account (after the create_home branch, like real)" do
      args = UserState.useradd_args("svc", nil, nil, nil, nil, nil, nil, true, false)
      args.must_equal(["-M", "-r", "'svc'"])
    end

    it "includes supplementary groups and a quoted comment" do
      args = UserState.useradd_args("bob", nil, nil, "sudo,docker", nil, nil, "Bob Q", false, true)
      args.must_equal(["-G 'sudo,docker'", "-c 'Bob Q'", "-m", "'bob'"])
    end

    it "omits a flag whose value is an empty string, not just nil" do
      # Real bug found benchmarking ansible-community.ansible-vault:
      # `groups: "{{ vault_groups }}"` where vault_groups: null renders
      # to the empty string "" (Ansible's own format_value for
      # Nil), not nil - the old `if groups` check treated "" as truthy
      # (Crystal only treats nil/false as falsy), adding a value-less
      # "-G " flag. Joined into one shell command string with the
      # following flags, that shifted every subsequent token left by
      # one - the *next* flag's own name ("-c") got consumed as if it
      # were "-G"'s value, producing useradd's own confusing "group
      # '-c' does not exist".
      args = UserState.useradd_args("vault", nil, "bin", "", nil, nil, "Vault user", true, false)
      args.must_equal(["-g 'bin'", "-c 'Vault user'", "-M", "-r", "'vault'"])
    end

    it "omits -G when groups renders to the empty-list text \"[]\"" do
      # Real bug found benchmarking andrewrothstein.gitlab_runner (round
      # 185): `groups: "{{ addl_groups | default([]) }}"` where
      # addl_groups is undefined renders through this codebase's own
      # non-native `{{ }}` substitution to the literal text "[]" (same
      # as Python's `str([])`), which `groups.presence` alone treats as
      # a real (single, malformed) group name - `useradd: group '[]'
      # does not exist`. Ansible's `groups:` argspec is `type:
      # list`, and `check_type_list` parses a `[...]`-shaped string back
      # into a real list via `ast.literal_eval` before ever reaching
      # useradd, so it passes no `-G` at all for an empty list.
      args = UserState.useradd_args("runner", nil, nil, "[]", nil, nil, nil, false, true)
      args.must_equal(["-m", "'runner'"])
    end

    it "comma-joins a multi-item JSON-array groups: value instead of passing the bracket text raw to -G" do
      # Real bug found benchmarking kostiantyn-nemchenko.mongodb_exporter's
      # own `groups: "{{ mongodb_exporter_system_groups }}"` (a full-value
      # substitution of a real 2-item list) - the templated-list wire
      # format is the double-quoted JSON text
      # substitute_task_params's whole-single-span comment documents,
      # and passing the raw bracketed string straight to `-G` made
      # useradd itself split on the comma INSIDE the quotes, producing
      # two bogus group names ("['mongodb_exporter'" and " 'ssl-cert']")
      # and failing "group ... does not exist" for both.
      args = UserState.useradd_args("mongodb_exporter", nil, nil, %(["mongodb_exporter", "ssl-cert"]), nil, nil, nil, false, true)
      args.must_equal(["-G 'mongodb_exporter,ssl-cert'", "-m", "'mongodb_exporter'"])
    end

    it "passes a Python-repr-looking groups: string through raw (never re-parsed into a list)" do
      # ansible-core's native typing requires a template's whole
      # parsed AST to be exactly one output node wrapping one
      # expression, so a value that merely LOOKS like a container - a
      # literal `groups: "['a', 'b']"` string, or a `{% if %}...{% else
      # %}['a']{% endif %}` block's rendered output - is a plain STRING
      # (live-verified vs ansible-playbook 2.19.11 for the same bug
      # class on apt's name:). The single-quote "repair" this spec used
      # to assert turned that string into a real group list
      # Ansible never had; passing the raw text to `-G` now fails with
      # useradd's own "group ... does not exist" exactly like
      # Ansible's comma-split garbage does.
      args = UserState.useradd_args("mongodb_exporter", nil, nil, "['mongodb_exporter', 'ssl-cert']", nil, nil, nil, false, true)
      args.must_equal(["-G '['\\''mongodb_exporter'\\'', '\\''ssl-cert'\\'']'", "-m", "'mongodb_exporter'"])
    end

    it "emits -o alongside the uid when non_unique is set (live-verified: `useradd -u 60000 -o ...`)" do
      args = UserState.useradd_args("dup", "60000", nil, nil, nil, nil, nil, false, true, non_unique: true)
      args.must_equal(["-u '60000'", "-o", "-m", "'dup'"])
    end

    it "never emits -o without a uid (Ansible nests it inside its own uid branch)" do
      args = UserState.useradd_args("dup", nil, nil, nil, nil, nil, nil, false, true, non_unique: true)
      args.must_equal(["-m", "'dup'"])
    end

    it "passes skeleton/umask as -k/-K UMASK inside the create_home branch and -f for password_expire_account_disable" do
      # Live-verified against ansible-core 2.21.6's create_user_useradd
      # via an echoing useradd stub: `useradd -u 60000 -o -d /home/sk
      # -f 30 -m -k /etc/skel.custom -K UMASK=027 <name>`.
      args = UserState.useradd_args("sk", "60000", nil, nil, nil, "/home/sk", nil, false, true,
        non_unique: true, skeleton: "/etc/skel.custom", umask: "027", inactive: "30")
      args.must_equal(["-u '60000'", "-o", "-d '/home/sk'", "-f '30'", "-m", "-k '/etc/skel.custom'", "-K 'UMASK=027'", "'sk'"])
    end

    it "silently drops skeleton/umask when create_home is off (Ansible ignores them there too)" do
      args = UserState.useradd_args("sk", nil, nil, nil, nil, "/home/sk", nil, false, false,
        skeleton: "/etc/skel.custom", umask: "027")
      args.must_equal(["-d '/home/sk'", "-M", "'sk'"])
    end

    it "keeps -k/-K/-f but drops -m and -G on the local (luseradd) path" do
      # Live-verified: `luseradd -f 30 -k /etc/skel.custom <name>` - no
      # -m, no -G (libuser has neither; groups/expiry go through the
      # lgroupmod/lchage tail instead).
      args = UserState.useradd_args("loc", nil, nil, "adm", nil, "/home/loc", nil, false, true,
        skeleton: "/etc/skel.custom", inactive: "30", local: true)
      args.must_equal(["-d '/home/loc'", "-f '30'", "-k '/etc/skel.custom'", "'loc'"])
    end

    it "passes an empty-string shell/home/comment through as a real flag value (Ansible's `is not None`)" do
      # Ansible's create_user_useradd appends `-s ''`/`-d ''`/`-c ''` for
      # a param given as the empty string - a template rendering to ""
      # is a requested value there, not an absent one (issue #2412's
      # sibling case on the create path).
      args = UserState.useradd_args("blank", nil, nil, nil, "", "", "", false, false)
      args.must_equal(["-c ''", "-d ''", "-s ''", "-M", "'blank'"])
    end
  end

  # Live-verified against ansible-core 2.21.6's generic
  # User.create_user_useradd via an echoing useradd stub: a create with
  # password: + expires: + password_expire_account_disable: runs
  # `useradd -e 2030-01-01 -f 30 -p <hash> -m <name>`. The previous
  # builder appended -p AFTER the name and re-inserted -e by popping the
  # last argument, so the two together emitted
  # `useradd ... <name> -p -e 2030-01-01 <hash>` - useradd read "-e" as
  # the password and the date as a second operand (issue #2579).
  describe ".useradd_args flag order" do
    it "places expires/inactive/password before the create_home branch, like real" do
      args = UserState.useradd_args("pw", nil, nil, nil, nil, nil, nil, false, true,
        password: "$6$salt$hash", password_locked: nil, expires: 1893456000_i64,
        inactive: "30")
      args.must_equal(["-e", "'2030-01-01'", "-f '30'", "-p", "'$6$salt$hash'", "-m", "'pw'"])
    end

    it "prefixes a locked password with ! like real's password_lock branch" do
      args = UserState.useradd_args("pw", nil, nil, nil, nil, nil, nil, false, true,
        password: "$6$salt$hash", password_locked: true)
      args.must_equal(["-p", "'!$6$salt$hash'", "-m", "'pw'"])
    end

    it "appends uid_min/uid_max as -K after -r, str(int)-formatted" do
      args = UserState.useradd_args("svc", nil, nil, nil, nil, nil, nil, true, false,
        uid_min: " 1000 ", uid_max: "2000")
      args.must_equal(["-M", "-r", "-K 'UID_MIN=1000'", "-K 'UID_MAX=2000'", "'svc'"])
    end

    it "uses libuser's -n for no_user_group on the local path" do
      args = UserState.useradd_args("loc", nil, nil, nil, nil, nil, nil, false, true,
        local: true, no_user_group: true)
      args.must_equal(["-n", "'loc'"])
    end

    it "places -N where real's group branch would, before -G" do
      args = UserState.useradd_args("grp", nil, nil, "adm", nil, nil, nil, false, true,
        no_user_group: true)
      args.must_equal(["-N", "-G 'adm'", "-m", "'grp'"])
    end
  end

  describe ".home_mode" do
    # real's create_homedir reads /etc/login.defs: HOME_MODE wins over
    # UMASK, and 0755 is the fallback when neither is set.
    it "returns HOME_MODE when present" do
      UserState.home_mode("HOME_MODE\t0755\nUMASK 027\n").must_equal(0o755)
    end

    it "falls back to 0777 & ~UMASK" do
      UserState.home_mode("UMASK 027\n").must_equal(0o750)
    end

    it "defaults to 0755 when neither is set" do
      UserState.home_mode("SYS_UID_MIN 101\n").must_equal(0o755)
    end
  end

  describe ".split_groups" do
    # real: set(x.strip() for x in groups.split(',') if x) - a piece is
    # dropped only when it is empty BEFORE the strip, so a spaces-only
    # entry becomes the empty group name (and fails group_exists).
    it "splits, strips, and keeps a spaces-only entry as the empty name" do
      UserState.split_groups("adm, sudo").must_equal(["adm", "sudo"])
      UserState.split_groups("root,").must_equal(["root"])
      UserState.split_groups(" ").must_equal([""])
      UserState.split_groups("").must_equal([] of String)
    end

    it "normalizes the bracketed JSON list text first" do
      UserState.split_groups(%(["a", "b"])).must_equal(["a", "b"])
      UserState.split_groups("[]").must_equal([] of String)
    end
  end

  describe ".chage_flags" do
    # libc fills a missing /etc/shadow min/max/warn field with -1, and
    # real compares the int param against that: -1 is already converged.
    it "treats a negative value as converged against an empty shadow field" do
      current = UserState::ShadowAgeing.new(nil, nil, nil)
      UserState.chage_flags(current, "-1", nil, nil).must_equal([] of String)
      UserState.chage_flags(current, "0", nil, nil).must_equal(["-m '0'"])
    end
  end

  describe ".usermod_flags" do
    it "is empty when the desired state already matches" do
      current = SAMPLE_USER
      UserState.usermod_flags(current, "1001", "1001", "/bin/bash", "/home/alice", "Alice Example").must_equal([] of String)
    end

    it "is empty when nothing was requested" do
      current = SAMPLE_USER
      UserState.usermod_flags(current, nil, nil, nil, nil, nil).must_equal([] of String)
    end

    it "flags only the attributes that differ" do
      current = SAMPLE_USER
      flags = UserState.usermod_flags(current, "1001", "1001", "/bin/zsh", "/home/alice", "Alice Example")
      flags.must_equal(["-s '/bin/zsh'"])
    end

    it "flags multiple differing attributes" do
      current = SAMPLE_USER
      flags = UserState.usermod_flags(current, "2002", "1001", "/bin/bash", "/home/alice2", "Alice Example")
      flags.must_equal(["-u '2002'", "-d '/home/alice2'"])
    end

    it "flags an empty-string shell/home/comment as a real change (Ansible compares `is not None`)" do
      # Issue #2412: vaulttec.zsh's `shell: "{{ zsh_path.stdout }}"`
      # renders to "" in check mode (a check-mode `command:` task is
      # skipped but still registers stdout: ""), and Ansible's own
      # modify_user_usermod compares `self.shell is not None and info[6]
      # != self.shell` - so it emits `usermod -s ''` and reports changed.
      # Live-verified vs ansible-playbook 2.21.6 for all three params.
      current = SAMPLE_USER
      UserState.usermod_flags(current, nil, nil, "", nil, nil).must_equal(["-s ''"])
      UserState.usermod_flags(current, nil, nil, nil, "", nil).must_equal(["-d ''"])
      UserState.usermod_flags(current, nil, nil, nil, nil, "").must_equal(["-c ''"])
    end

    it "still ignores empty-string uid/gid (type='int', so Ansible fails them at argspec before the module runs)" do
      UserState.usermod_flags(SAMPLE_USER, "", "", nil, nil, nil).must_equal([] of String)
    end

    it "emits -o after a changing uid when non_unique is set (live-verified: `usermod -u 60001 -o ...`)" do
      flags = UserState.usermod_flags(SAMPLE_USER, "60001", nil, nil, nil, nil, non_unique: true)
      flags.must_equal(["-u '60001'", "-o"])
    end

    it "emits -m right after -d when move_home is set and the home is changing" do
      flags = UserState.usermod_flags(SAMPLE_USER, nil, nil, nil, "/home/alice2", nil, move_home: true)
      flags.must_equal(["-d '/home/alice2'", "-m"])
    end

    it "never emits -m when the home is not changing, even with move_home set" do
      UserState.usermod_flags(SAMPLE_USER, nil, nil, nil, "/home/alice", nil, move_home: true).must_equal([] of String)
    end

    it "emits -f for password_expire_account_disable even when everything else already matches (Ansible has no idempotency check for it)" do
      flags = UserState.usermod_flags(SAMPLE_USER, nil, nil, nil, nil, nil, inactive: "30")
      flags.must_equal(["-f '30'"])
    end
  end

  describe ".userdel_args" do
    it "adds -r when the home directory should be removed too" do
      UserState.userdel_args("alice", true).must_equal(["-r", "'alice'"])
    end

    it "is just the username otherwise" do
      UserState.userdel_args("alice", false).must_equal(["'alice'"])
    end

    # user.py's remove_user_userdel appends -f BEFORE -r when force: is set
    # and the module is not local (`if self.force and not self.local`).
    it "adds -f before -r when force: is set" do
      UserState.userdel_args("alice", true, force: true).must_equal(["-f", "-r", "'alice'"])
    end

    it "adds -f only, without -r, when the home is kept" do
      UserState.userdel_args("alice", false, force: true).must_equal(["-f", "'alice'"])
    end

    # luserdel has no -f option, so real never passes it for local: true.
    it "omits -f for a local removal even with force: set" do
      UserState.userdel_args("alice", true, force: true, local: true).must_equal(["-r", "'alice'"])
    end
  end

  describe ".shadow_password" do
    it "extracts the hash field for a matching entry" do
      UserState.shadow_password(SHADOW_SAMPLE, "alice").must_equal("$6$abc$hash")
    end

    it "extracts a locked ('!'-prefixed) entry verbatim" do
      UserState.shadow_password(SHADOW_SAMPLE, "root").must_equal("!")
    end

    it "returns nil for an account with no shadow entry" do
      UserState.shadow_password(SHADOW_SAMPLE, "nobody").must_be_nil
    end
  end

  describe ".password_matches?" do
    it "matches identical hashes" do
      UserState.password_matches?("$6$abc$hash", "$6$abc$hash").must_equal(true)
    end

    it "ignores a leading ! lock-marker on either side" do
      UserState.password_matches?("!$6$abc$hash", "$6$abc$hash").must_equal(true)
      UserState.password_matches?("$6$abc$hash", "!$6$abc$hash").must_equal(true)
    end

    it "does not match a genuinely different hash" do
      UserState.password_matches?("$6$abc$hash", "$6$xyz$other").must_equal(false)
    end
  end

  describe ".password_update_flags" do
    it "is empty when the desired hash already matches and no lock change is requested" do
      UserState.password_update_flags("$6$abc$hash", "$6$abc$hash", "always", nil).must_equal([] of String)
    end

    it "updates the password when it differs and update_password: always (the default)" do
      UserState.password_update_flags("$6$old$hash", "$6$new$hash", "always", nil).must_equal(["-p", "$6$new$hash"])
    end

    it "never touches an existing account's password when update_password: on_create" do
      UserState.password_update_flags("$6$old$hash", "$6$new$hash", "on_create", nil).must_equal([] of String)
    end

    it "folds the lock marker into -p instead of emitting a separate -L when both are requested together" do
      UserState.password_update_flags("$6$old$hash", "$6$new$hash", "always", true).must_equal(["-p", "!$6$new$hash"])
    end

    it "locks an already-correct, currently-unlocked password with -L" do
      UserState.password_update_flags("$6$abc$hash", nil, "always", true).must_equal(["-L"])
    end

    it "unlocks a locked account with -U" do
      UserState.password_update_flags("!$6$abc$hash", nil, "always", false).must_equal(["-U"])
    end

    it "does not re-lock an already-locked account" do
      UserState.password_update_flags("!$6$abc$hash", nil, "always", true).must_equal([] of String)
    end

    it "does not re-unlock an already-unlocked account" do
      UserState.password_update_flags("$6$abc$hash", nil, "always", false).must_equal([] of String)
    end
  end

  describe ".expires_date" do
    # Real bug found via a proactive scope-cut audit: expires: was
    # entirely unimplemented. Verified against real python's own
    # `time.strftime('%Y-%m-%d', time.gmtime(timestamp))` output
    # directly for the same inputs, not assumed.
    it "matches Python's own time.gmtime + strftime output exactly" do
      UserState.expires_date(1422403387_i64).must_equal("2015-01-28")
      UserState.expires_date(0_i64).must_equal("1970-01-01")
    end

    it "returns an empty string for a negative timestamp (Ansible's own '-1 to remove' convention)" do
      UserState.expires_date(-1_i64).must_equal("")
    end
  end

  describe ".expires_timestamp" do
    # ansible-core's expires: is type='int', so check_type_int runs first:
    # a native YAML float truncates toward zero and a decimal string goes
    # through int(Decimal(...)). Issue #2126: reading only the demoted text
    # with to_i64? dropped a fractional literal's whole -e branch.
    it "truncates a native YAML float toward zero, like the int-typed param" do
      UserState.expires_timestamp(JSON::Any.new(97.90182453979152), "97.90182453979152").must_equal(97_i64)
      UserState.expires_timestamp(JSON::Any.new(1.9), "1.9").must_equal(1_i64)
      UserState.expires_timestamp(JSON::Any.new(-1.9), "-1.9").must_equal(-1_i64)
    end

    it "keeps a native int and mirrors Python's int(True)/int(False)" do
      UserState.expires_timestamp(JSON::Any.new(1893456000_i64), "1893456000").must_equal(1893456000_i64)
      UserState.expires_timestamp(JSON::Any.new(true), "True").must_equal(1_i64)
      UserState.expires_timestamp(JSON::Any.new(false), "False").must_equal(0_i64)
    end

    it "reads a plain integer or decimal string the way int()/Decimal() would" do
      UserState.expires_timestamp(nil, "1893456000").must_equal(1893456000_i64)
      UserState.expires_timestamp(nil, "97.90182453979152").must_equal(97_i64)
      UserState.expires_timestamp(nil, "-1").must_equal(-1_i64)
    end

    it "is nil when the param is absent or not a number" do
      UserState.expires_timestamp(nil, nil).must_be_nil
      UserState.expires_timestamp(nil, "").must_be_nil
      UserState.expires_timestamp(nil, "soon").must_be_nil
    end
  end

  describe ".expires_changed?" do
    it "is false when the requested timestamp maps to the same calendar day already set" do
      # 2015-01-28 00:00:00 UTC and 2015-01-28 23:59:59 UTC are the same
      # day-since-epoch (16463) - Ansible's own usermod-path
      # comparison is day-level, not full-timestamp.
      UserState.expires_changed?(1422403387_i64, 16463).must_equal(false)
    end

    it "is true when the requested day differs from what's currently set" do
      UserState.expires_changed?(1422403387_i64, 16000).must_equal(true)
    end

    it "is true when nothing is currently set" do
      UserState.expires_changed?(1422403387_i64, nil).must_equal(true)
    end

    it "treats a negative (remove) timestamp as unchanged only when nothing is currently set" do
      UserState.expires_changed?(-1_i64, nil).must_equal(false)
      UserState.expires_changed?(-1_i64, 16463).must_equal(true)
    end
  end

  describe ".local_expiry_days" do
    # Live-verified against the Ansible module's local branch: expires:
    # 1893456000 emits `lchage -E 21915` (whole days since epoch,
    # unlike the normal path's `-e YYYY-MM-DD`).
    it "converts a timestamp to whole days since epoch" do
      UserState.local_expiry_days(1893456000_i64).must_equal(21915)
    end

    it "maps a negative (remove) timestamp to lchage's own -1 clear value" do
      UserState.local_expiry_days(-1_i64).must_equal(-1)
    end
  end
end
