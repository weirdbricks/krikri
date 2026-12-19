require "../minitest_helper"
require "file_utils"

# Proactive parameter-coverage pass for the user module's remaining
# real-Ansible options: skeleton, move_home, non_unique, local, umask,
# password_expire_account_disable.
#
# Every flag's exact shape below was live-verified against ansible-core
# 2.19.4 by extracting the Ansible module's AnsiballZ payload and running
# it against PATH-shimmed useradd/usermod/luseradd/lgroupmod/lchage (no
# system mutation), e.g.:
#   useradd -u 60000 -o -e 2030-01-01 -f 30 -m -k /etc/skel.custom -K UMASK=027 <name>
#   usermod -u 60001 -o -d <home> -m -f 30 <name>
#   luseradd -f 30 -k /etc/skel.custom <name>
#   lchage -E 21915 <name>
#   lgroupmod -M <name> sudo
# and the umask+local conflict's exact failure message.
#
# The plugin talks to the host only through #remote_exec, so every
# example here runs the REAL plugin binary against shim binaries (fake
# getent/cat/useradd/usermod/l* first on PATH via the plugin's
# `_environment` seam, as the service param-coverage spec does) and
# asserts on the argument lines those shims log - nothing touches the
# real account database, and every command the plugin would issue is
# genuinely constructed and observed, not shape-matched.

private def with_user_shims(passwd : String, shadow : String, group : String, echo : Bool = false, &)
  dir = File.join(Dir.tempdir, "krikri-user-param-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  fake_passwd = File.join(dir, "passwd")
  fake_shadow = File.join(dir, "shadow")
  fake_group = File.join(dir, "group")
  FileUtils.mkdir_p(dir)
  File.write(fake_passwd, passwd)
  File.write(fake_shadow, shadow)
  File.write(fake_group, group)
  FileUtils.mkdir_p(old_home)

  shim = File.join(dir, "shims")
  FileUtils.mkdir_p(shim)

  # chown/cp are shimmed too: the fake account doesn't exist in the real
  # passwd db (so a real chown would always fail as non-root), and the
  # skeleton source is a path only the fake filesystem knows about.
  ["useradd", "usermod", "userdel", "luseradd", "lusermod", "luserdel",
   "lgroupmod", "lchage", "chage", "chown", "cp"].each do |name|
    File.write(File.join(shim, name), <<-'SHIM')
      #!/bin/sh
      echo "$(basename $0) $*" >> "$KRIKRI_USER_LOG"
      if [ -n "$KRIKRI_USER_ECHO" ]; then echo "$(basename $0) $*"; fi
      exit 0
    SHIM
  end

  File.write(File.join(shim, "getent"), <<-'SHIM')
    #!/bin/sh
    db="$1"; key="$2"
    case "$db" in
      passwd)
        if [ -n "$key" ]; then grep "^$key:" "$KRIKRI_FAKE_PASSWD"; else cat "$KRIKRI_FAKE_PASSWD"; fi
        ;;
      group)
        if [ -n "$key" ]; then grep "^$key:" "$KRIKRI_FAKE_GROUP"; else cat "$KRIKRI_FAKE_GROUP"; fi
        ;;
      shadow)
        if [ -n "$key" ]; then grep "^$key:" "$KRIKRI_FAKE_SHADOW"; else cat "$KRIKRI_FAKE_SHADOW"; fi
        ;;
    esac
  SHIM

  File.write(File.join(shim, "cat"), <<-'SHIM')
    #!/bin/sh
    case "$1" in
      /etc/passwd) exec /bin/cat "$KRIKRI_FAKE_PASSWD" ;;
      /etc/shadow) exec /bin/cat "$KRIKRI_FAKE_SHADOW" ;;
      *) exec /bin/cat "$@" ;;
    esac
  SHIM

  %w[useradd usermod userdel luseradd lusermod luserdel lgroupmod lchage chage getent cat chown cp].each do |name|
    File.chmod(File.join(shim, name), 0o755)
  end

  env = {
    "PATH"               => "#{shim}:/usr/bin:/bin",
    "KRIKRI_USER_LOG"    => log,
    "KRIKRI_FAKE_PASSWD" => fake_passwd,
    "KRIKRI_FAKE_SHADOW" => fake_shadow,
    "KRIKRI_FAKE_GROUP"  => fake_group,
  }
  env["KRIKRI_USER_ECHO"] = "1" if echo
  yield env.to_json, log
ensure
  FileUtils.rm_rf(dir) if dir
  # The modify path really mkdir -p's the (fake) relocated home.
  FileUtils.rm_rf(new_home)
  FileUtils.rm_rf(old_home)
  FileUtils.rm_rf(missing_home)
end

private def read_calls(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

# Normalizes the logged argv (quotes are consumed by the shim shell's
# own parsing) for substring assertions.

private def expect_ok(result : JSON::Any) : Nil
  return unless result["failed"]?.try(&.as_bool)
  raise "task failed: #{result["msg"]?}"
end

private def call_for(log : String, command : String) : String
  calls = read_calls(log)
  found = calls.find(&.starts_with?("#{command} "))
  raise "expected a #{command} call in: #{calls.join(" | ")}" unless found
  found
end

private EXISTING_USER = "shim-user"

# Every home below lives in the running test's own PluginSpecHelper tmp
# subtree. As file-scope constants they were shared by every test in this
# file while with_user_shims' teardown rm_rf'd them after each one, so two
# tests in parallel fibers raced create-vs-delete (issue #2845).
private def shim_home(kind : String) : String
  File.join(PluginSpecHelper.tmp_path("user-shim"), kind)
end

# Unique per test - an earlier failing attempt must never poison a later
# one (the modify path really mkdir -p's the new home before chown).
private def new_home : String
  shim_home("new-home")
end

# The fake account's passwd home has to EXIST, or ansible's own
# missing-homedirs tail would have krikri create a real /old/home on
# every one of these runs (it creates the passwd home when it is absent).
private def old_home : String
  shim_home("old-home")
end

# A passwd home that really is absent, for the missing-homedirs cases.
private def missing_home : String
  shim_home("missing-home")
end

private def existing_passwd : String
  "shim-user:x:1001:1001:Shim User:#{old_home}:/bin/bash\n"
end

private EXISTING_SHADOW = "shim-user:!:19900:0:99999:7::19000:\n"
private EXISTING_GROUP  = "adm:x:4:shim-user\nsudo:x:27:shim-user\ndocker:x:999:\n"
private NO_USER         = "root:x:0:0:root:/root:/bin/bash\n"
private NO_SHADOW       = "root:!:19900:0:99999:7:::\n"
private NO_GROUP        = "root:x:0:\n"
# The local path validates requested groups: members against the group db
# (Ansible's get_groups_set), so a task passing groups: needs them present
# here even when the rest of the scenario is an empty account database.
private GROUPS_ADM_SUDO = "root:x:0:\nadm:x:4:\nsudo:x:27:\n"

describe "user plugin - parameter coverage" do
  describe "non_unique" do
    it "passes -o alongside the uid at creation, never without a uid" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "uid" => "60000", "non_unique" => "true",
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "useradd").must_include("-u 60000 -o")

        with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env2, log2|
          result = PluginSpecHelper.run("user", {
            "name" => "shim-new", "non_unique" => "true",
            "_environment" => env2,
          })
          expect_ok(result)
          call_for(log2, "useradd").wont_include("-o")
        end
      end
    end

    it "passes -o on a uid CHANGE for an existing user, and nothing when the uid matches" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "uid" => "60001", "non_unique" => "true",
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "usermod").must_include("-u 60001 -o")

        with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env2, log2|
          result = PluginSpecHelper.run("user", {
            "name" => EXISTING_USER, "uid" => "1001", "non_unique" => "true",
            "_environment" => env2,
          })
          expect_ok(result)
          result.as_h.has_key?("warnings").must_equal(false)
          read_calls(log2).none?(&.starts_with?("usermod")).must_equal(true)
        end
      end
    end
  end

  describe "skeleton and umask" do
    it "passes skeleton as -k and umask as -K UMASK at creation (live-verified shape)" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "home" => new_home,
          "skeleton" => "/etc/skel.custom", "umask" => "027",
          "_environment" => env,
        })
        expect_ok(result)
        line = call_for(log, "useradd")
        line.must_include("-m")
        line.must_include("-k /etc/skel.custom")
        line.must_include("-K UMASK=027")
      end
    end

    it "silently drops skeleton/umask when create_home is off (Ansible ignores them there too)" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "home" => new_home,
          "createhome" => "false", "skeleton" => "/etc/skel.custom",
          "umask" => "027", "_environment" => env,
        })
        expect_ok(result)
        line = call_for(log, "useradd")
        line.must_include("-M")
        line.wont_include("-k")
        line.wont_include("UMASK")
      end
    end

    it "uses the skeleton dir as the copy source when the modify path creates a relocated home" do
      # real's create_homedir only copytree()s a skeleton that really
      # exists (else os.makedirs), so the shim world needs a real dir.
      skel = File.join(Dir.tempdir, "krikri-user-skel-#{Random.rand(1_000_000)}")
      Dir.mkdir(skel)
      begin
        with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
          result = PluginSpecHelper.run("user", {
            "name" => EXISTING_USER, "home" => new_home,
            "skeleton" => skel, "_environment" => env,
          })
          expect_ok(result)
          cp = call_for(log, "cp")
          cp.must_include(skel)
          cp.must_include(new_home)
        end
      ensure
        FileUtils.rm_rf(skel)
      end
    end
  end

  # Ansible's main() tail, "handle missing homedirs": after the modify
  # branch it takes the task's `home:` or else the passwd entry's own
  # field, and when that directory does not exist it builds one and
  # reports changed even though usermod had nothing to do. Found via
  # RedHatOfficial.rhel9_cis_server_l1's `password_lock` loop over
  # /etc/passwd: systemd-journal-remote (/var/log/journal/remote) came
  # back changed under ansible-playbook and ok here.
  describe "missing home directories" do
    it "creates an existing account's absent passwd home and reports changed without touching usermod" do
      passwd = "shim-user:x:1001:1001:Shim User:#{missing_home}:/bin/bash\n"
      with_user_shims(passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "_environment" => env,
        })
        expect_ok(result)
        result["changed"].as_bool.must_equal(true)
        Dir.exists?(missing_home).must_equal(true)
        call_for(log, "chown").must_include(missing_home)
        read_calls(log).none?(&.starts_with?("usermod")).must_equal(true)
      end
    end

    it "never builds a placeholder home (/nonexistent, /dev/null, /var/empty)" do
      passwd = "shim-user:x:1001:1001:Shim User:/nonexistent:/bin/bash\n"
      with_user_shims(passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "_environment" => env,
        })
        expect_ok(result)
        result["changed"].as_bool.must_equal(false)
        read_calls(log).none?(&.starts_with?("chown")).must_equal(true)
      end
    end

    it "leaves an absent passwd home alone when create_home is off" do
      passwd = "shim-user:x:1001:1001:Shim User:#{missing_home}:/bin/bash\n"
      with_user_shims(passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "createhome" => "false", "_environment" => env,
        })
        expect_ok(result)
        result["changed"].as_bool.must_equal(false)
        Dir.exists?(missing_home).must_equal(false)
        read_calls(log).none?(&.starts_with?("chown")).must_equal(true)
      end
    end
  end

  describe "expires" do
    # The parser hands a non-string YAML literal to the plugin under
    # NON_STRING_PARAM_PREFIX, with the native value alongside - the same
    # value ansible-core's own type='int' conversion sees. Issue #2126:
    # `expires: 97.90182453979152` silently dropped the whole -e branch, so
    # the new account's shadow expire field stayed empty where ansible's
    # `useradd -e 1970-01-01` wrote `0`.
    it "passes -e at creation for a fractional native float, truncated like the int param" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name"         => "shim-new",
          "expires"      => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(97.90182453979152).to_json,
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "useradd").must_include("-e 1970-01-01")
      end
    end

    it "reissues -e on the modify path when the float's day differs from shadow's" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name"         => EXISTING_USER,
          "expires"      => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(97.90182453979152).to_json,
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "usermod").must_include("-e 1970-01-01")
      end
    end

    it "leaves a same-day expires: alone even when it arrives as a float" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name"         => EXISTING_USER,
          "expires"      => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(1641643200.75).to_json,
          "_environment" => env,
        })
        expect_ok(result)
        result["changed"].as_bool.must_equal(false)
        read_calls(log).empty?.must_equal(true)
      end
    end
  end

  describe "move_home" do
    it "emits -m alongside -d when the home changes (live-verified shape)" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "home" => new_home, "move_home" => "true",
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "usermod").must_include("-d #{new_home} -m")
      end
    end

    it "never emits -m without move_home (the long-standing default)" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "home" => new_home,
          "_environment" => env,
        })
        expect_ok(result)
        line = call_for(log, "usermod")
        line.must_include("-d #{new_home}")
        # Token-exact, not substring: -m is a standalone usermod FLAG, and a
        # substring search for "-m" also matches any scratch path containing
        # it (a checkout under .../kpg-misc/... puts "-m" inside new_home),
        # failing the assertion on path shape rather than command shape.
        line.split(' ').none? { |token| token == "-m" }.must_equal(true)
      end
    end
  end

  describe "password_expire_account_disable" do
    it "goes through as useradd/usermod -f, not chage (live-verified shape)" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "password_expire_account_disable" => "30",
          "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "useradd").must_include("-f 30")
        read_calls(log).none?(&.starts_with?("chage ")).must_equal(true)
      end
    end

    it "is re-issued on every modify run even when nothing else differs (Ansible has no idempotency check for it)" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "password_expire_account_disable" => "30",
          "_environment" => env,
        })
        expect_ok(result)
        result["changed"].as_bool.must_equal(true)
        call_for(log, "usermod").must_include("-f 30")
      end
    end
  end

  describe "local" do
    it "fails with Ansible's exact message when combined with umask" do
      result = PluginSpecHelper.run("user", {
        "name" => "shim-any", "local" => "true", "umask" => "027",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'umask' can not be used with 'local'")
    end

    it "checks /etc/passwd directly (never getent) and uses luseradd/lchage/lgroupmod instead of shadow-utils" do
      with_user_shims(NO_USER, NO_SHADOW, GROUPS_ADM_SUDO) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "local" => "true", "groups" => "adm,sudo",
          "expires" => "1893456000", "skeleton" => "/etc/skel.custom",
          "password_expire_account_disable" => "30", "_environment" => env,
        })
        expect_ok(result)

        # Existence probe bypasses NSS: cat /etc/passwd, never
        # `getent passwd` (which would find a directory/SSSD account).
        read_calls(log).none?(&.starts_with?("getent passwd")).must_equal(true)

        # Live-verified shape: no -m, no -G, -k/-f still threaded through.
        line = call_for(log, "luseradd")
        line.must_include("-k /etc/skel.custom")
        line.must_include("-f 30")
        line.wont_include("-m")
        line.wont_include("-G")

        # Expiry via lchage in whole DAYS (1893456000 // 86400 = 21915),
        # groups via one lgroupmod -M per group, lchage first.
        calls = read_calls(log)
        lchage_idx = calls.index { |entry| entry =~ /\blchage -E 21915 shim-new\b/ }
        lgroupmod_idx = calls.index { |entry| entry == "lgroupmod -M shim-new adm" }
        lchage_idx.wont_be_nil
        lgroupmod_idx.wont_be_nil
        (lchage_idx.not_nil! < lgroupmod_idx.not_nil!).must_equal(true)
        calls.must_include("lgroupmod -M shim-new sudo")
      end
    end

    it "modifies via lusermod (including move_home's -m) and routes expiry through lchage -E" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, NO_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "local" => "true",
          "home" => new_home, "move_home" => "true",
          "expires" => "1893456000", "_environment" => env,
        })
        expect_ok(result)
        line = call_for(log, "lusermod")
        line.must_include("-d #{new_home} -m")
        line.wont_include("-e")
        # shadow's current expire field is 19000; 21915 differs -> lchage
        call_for(log, "lchage").must_include("-E 21915")
      end
    end

    it "adds and removes supplementary groups via lgroupmod -M/-m (one command per group)" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "local" => "true", "groups" => "docker,sudo",
          "_environment" => env,
        })
        expect_ok(result)
        calls = read_calls(log)
        calls.must_include("lgroupmod -M shim-user docker")
        calls.must_include("lgroupmod -m shim-user adm")
        # sudo already present -> untouched
        calls.any?(&.starts_with?("lgroupmod -m shim-user sudo")).must_equal(false)
      end
    end

    it "removes via luserdel" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, EXISTING_GROUP) do |env, log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "state" => "absent", "local" => "true",
          "remove" => "true", "_environment" => env,
        })
        expect_ok(result)
        call_for(log, "luserdel").must_include("-r")
      end
    end
  end

  # Issue #2579: the create path's argv and the module-result values that
  # surround it, live-verified against ansible-core 2.21.6's generic
  # User.create_user_useradd + main().
  describe "create argv, no_log and issue #2579 shapes" do
    it "emits expires/inactive/password before the create_home branch and censors the hash" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP, echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name"                            => "shim-new",
          "expires"                         => "1893456000",
          "password_expire_account_disable" => "30",
          "password"                        => "$6$salt$hash",
          "_environment"                    => env,
        })
        expect_ok(result)
        # real: useradd -e 2030-01-01 -f 30 -p <hash> -m <name>, and
        # exit_json's remove_values turns the hash into eight stars.
        result["stdout"].as_s.must_equal("useradd -e 2030-01-01 -f 30 -p ******** -m shim-new\n")
        result["stdout"].as_s.wont_include("$6$salt$hash")
        result["password"].as_s.must_equal("NOT_LOGGING_PASSWORD")
      end
    end

    it "keeps an empty-string password as a given value (`is not None`)" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP, echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "password" => "", "_environment" => env,
        })
        expect_ok(result)
        result["password"].as_s.must_equal("NOT_LOGGING_PASSWORD")
        result["stdout"].as_s.must_include("-p")
      end
    end

    it "appends uid_min/uid_max as -K flags after -r" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP, echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-svc", "uid_min" => "1000", "uid_max" => "2000",
          "system" => "true", "_environment" => env,
        })
        expect_ok(result)
        result["stdout"].as_s.must_equal("useradd -m -r -K UID_MIN=1000 -K UID_MAX=2000 shim-svc\n")
      end
    end

    it "turns a native boolean expires: into time.gmtime(true)'s 1970-01-01" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP, echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name"         => "shim-new",
          "expires"      => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(true).to_json,
          "_environment" => env,
        })
        expect_ok(result)
        result["stdout"].as_s.must_include("-e 1970-01-01")
      end
    end

    it "fails an expires: beyond the platform time_t with real's __init__ wording" do
      result = PluginSpecHelper.run("user", {
        "name"    => "shim-new",
        "expires" => Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(1.0e20).to_json,
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Invalid value for 'expires' None: timestamp out of range for platform time_t")
    end

    it "accumulates the local create tail's stdout (luseradd, lchage, lgroupmod)" do
      with_user_shims(NO_USER, NO_SHADOW, "root:x:0:\n", echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "local" => "true", "groups" => "root",
          "expires" => "1893456000", "_environment" => env,
        })
        expect_ok(result)
        result["stdout"].as_s.must_equal(
          "luseradd shim-new\nlchage -E 21915 shim-new\nlgroupmod -M shim-new root\n")
      end
    end

    it "keeps a whitespace-only groups: entry as the empty group (and fails it)" do
      result = PluginSpecHelper.run("user", {
        "name" => "shim-new", "groups" => " ",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Group  does not exist")
    end

    it "fails the multi-missing groups: member CPython's set order yields first" do
      # Issue #2946: real's get_groups_set builds the whole set before it
      # walks it, so the reported name is the set-slot order of the declared
      # list under PYTHONHASHSEED=0 - zzone3, not the declared zzone1.
      result = PluginSpecHelper.run("user", {
        "name" => "shim-new", "group" => "root",
        "groups" => "zzone1,zzone2,zzone3,zzone4",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Group zzone3 does not exist")

      # Not a first/last-member rule: "zzone2,zzone1" reports zzone1 even
      # though the declared order starts at zzone2.
      result = PluginSpecHelper.run("user", {
        "name" => "shim-new", "group" => "root",
        "groups" => "zzone2,zzone1",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Group zzone1 does not exist")
    end

    it "fails an empty-string group: like real's `is not None` check" do
      result = PluginSpecHelper.run("user", {
        "name" => "shim-new", "group" => "",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Group  does not exist")
    end

    it "resolves a numeric groups: gid to the group NAME for usermod" do
      with_user_shims(existing_passwd, EXISTING_SHADOW, "sudo:x:27:\n", echo: true) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name" => EXISTING_USER, "groups" => "27", "_environment" => env,
        })
        expect_ok(result)
        result["stdout"].as_s.must_equal("usermod -G sudo shim-user\n")
      end
    end

    it "fails home: '' in create_homedir with Python's ENOENT wording" do
      with_user_shims(NO_USER, NO_SHADOW, NO_GROUP) do |env, _log|
        result = PluginSpecHelper.run("user", {
          "name" => "shim-new", "home" => "", "_environment" => env,
        })
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("[Errno 2] No such file or directory: ''")
        result["msg"].as_s.empty?.must_equal(false)
      end
    end
  end
end
