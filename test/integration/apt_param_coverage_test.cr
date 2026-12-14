require "../minitest_helper"
require "file_utils"

# Proactive parameter-coverage pass for the apt module's remaining
# real-Ansible options: dpkg_options, default_release,
# install_recommends, only_upgrade, force, fail_on_autoremove,
# allow_unauthenticated, allow_downgrade, allow_change_held_packages,
# purge, policy_rc_d (plus the two documented no-ops force_apt_get and
# auto_install_module_deps).
#
# Everything here was verified live on this Debian machine against real
# apt 3.0.3 (`apt-get -s` simulate runs accepting every constructed
# flag combination, --force-yes included, deprecated-warning-only) and
# against the locally installed ansible-core 2.19.4's own apt.py module
# source for
# each param's command construction - per-example comments say which
# claim comes from where. The policy_rc_d file lifecycle runs against
# the REAL filesystem via the plugin's `_policy_rc_d_path` spec seam
# (underscore-prefixed internal param, same family as `_environment`;
# /usr/sbin/policy-rc.d itself is root-writable and the spec process
# is unprivileged), so the backup/write/restore behavior below is
# genuinely executed, not shape-matched.

# The dpkg Status-Abbrev the dpkg-query shim reports for the requested
# package: "ii" installed, "un" never installed, "rc" removed with
# config files still on disk.
private def with_apt_param_shims(dpkg_status : String, fail_apt : Bool = false, policy_path : String? = nil, op_stdout : String = "", bad_release : String = "", candidate : String = "1.0-1", release_sources : Array(String)? = nil, &)
  dir = File.join(Dir.tempdir, "krikri-apt-param-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)
  apt_shim = <<-'SHIM'
    #!/bin/sh
    echo "$@" >> "$KRIKRI_APT_CALLS"
    if [ -n "$KRIKRI_POLICY_PATH" ]; then
      if [ -f "$KRIKRI_POLICY_PATH" ]; then
        echo "POLICY-DURING-OP:" >> "$KRIKRI_APT_CALLS"
        cat "$KRIKRI_POLICY_PATH" >> "$KRIKRI_APT_CALLS"
      else
        echo "POLICY-DURING-OP:absent" >> "$KRIKRI_APT_CALLS"
      fi
    fi
    # Real apt.py builds `apt-get -y <options> <verb> <specs>`, so the
    # verb is NOT $1 any more - match it anywhere in the argument list.
    case " $* " in
      *" install "*|*" remove "*|*" upgrade "*|*" dist-upgrade "*|*" autoremove "*|*" autoclean "*|*" build-dep "*)
        if [ -n "$KRIKRI_APT_FAIL" ]; then
          echo "E: Krikri simulated apt failure." >&2
          exit 100
        fi
        if [ -n "$KRIKRI_APT_OP_STDOUT" ]; then
          printf '%s' "$KRIKRI_APT_OP_STDOUT"
          exit 0
        fi
        printf 'Reading package lists...\nBuilding dependency tree...\nReading state information...\n0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n'
        exit 0
        ;;
      *" -o APT::Default-Release="*)
        # apt.py pushes default_release into APT::Default-Release and
        # reopens the cache, which raises for a release the sources do
        # not carry - a real `apt-get -o APT::Default-Release=... check`
        # prints this same E: line and exits non-zero.
        if [ -n "$KRIKRI_APT_BAD_RELEASE" ]; then
          echo "E:The value '$KRIKRI_APT_BAD_RELEASE' is invalid for APT::Default-Release as such a release is not available in the sources" >&2
          exit 100
        fi
        exit 0
        ;;
      *)
        exit 0
        ;;
    esac
  SHIM
  File.write(File.join(dir, "apt-get"), apt_shim)
  File.write(File.join(dir, "dpkg-query"), "#!/bin/sh\necho \"$KRIKRI_DPKG_STATUS 1.0-1 $3\"\n")
  File.write(File.join(dir, "stat"), "#!/bin/sh\necho 100\n")
  # The candidate pre-flight probe (package_resolvable?) runs
  # `apt-cache policy <name>` - real-Ansible-style in-process cache
  # lookup, so the shim answers with a Candidate stanza for any
  # non-empty name (resolvable) and nothing for "" (the empty-name
  # failure cases below rely on). Not logged: $KRIKRI_APT_CALLS stays
  # an apt-get-only log so the install_call/remove_call/upgrade_call
  # finders keep their "first line starting with <verb>" semantics.
  File.write(File.join(dir, "apt-cache"), <<-'CACHE_SHIM')
    #!/bin/sh
    [ -n "$2" ] || exit 0
    printf '%s:\n  Installed: (none)\n  Candidate: %s\n  Version table:\n' "$2" "$KRIKRI_APT_CANDIDATE"
  CACHE_SHIM
  # apt.py's trailing apt-mark manual (mark_installed) must succeed like
  # on a real root host - a real apt-mark fails on these fabricated
  # names and that fail_json would preempt the shape under test.
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  File.chmod(File.join(dir, "apt-get"), 0o755)
  File.chmod(File.join(dir, "dpkg-query"), 0o755)
  File.chmod(File.join(dir, "stat"), 0o755)
  File.chmod(File.join(dir, "apt-cache"), 0o755)
  File.chmod(File.join(dir, "apt-mark"), 0o755)
  # The default_release verdict real apt.py reaches is python-apt reopening
  # the cache with APT::Default-Release set, which validates the name against
  # the HOST's own sources (apt_lock_retry.cr's APT_DEFAULT_RELEASE_SCRIPT).
  # A spec asserting a release resolves therefore depends on the box's
  # sources: "stable-backports" resolves where that suite is listed and dies
  # with "E:The value 'stable-backports' is invalid for APT::Default-Release"
  # where it is not (issue #2847 - this host's trixie list carries Suite:
  # stable, no backports). release_sources replaces that probe's interpreter
  # with a stub modelling a host whose list carries exactly these suites, and
  # yielding its path lets the spec pin it as ansible_python_interpreter. All
  # other python calls (the `import apt` probe, the cache open) succeed, as
  # they do on a host with the bindings and a readable list.
  verifier = nil
  if sources = release_sources
    verifier = File.join(dir, "python3")
    accepted = sources.map { |source| "'#{source}'" }.join(' ')
    File.write(verifier, <<-VERIFIER)
      #!/bin/sh
      for release in #{accepted}; do
        [ "$3" = "$release" ] && exit 0
      done
      case "$*" in
        *APT::Default-Release*)
          echo "SystemError: E:The value '$3' is invalid for APT::Default-Release as such a release is not available in the sources" >&2
          exit 1
          ;;
      esac
      exit 0
      VERIFIER
    File.chmod(verifier, 0o755)
  end
  env = {
    "PATH"                   => "#{dir}:/usr/bin:/bin",
    "KRIKRI_APT_CALLS"       => log,
    "KRIKRI_DPKG_STATUS"     => dpkg_status,
    "KRIKRI_POLICY_PATH"     => policy_path || "",
    "KRIKRI_APT_FAIL"        => (fail_apt ? "1" : ""),
    "KRIKRI_APT_OP_STDOUT"   => op_stdout,
    "KRIKRI_APT_BAD_RELEASE" => bad_release,
    "KRIKRI_APT_CANDIDATE"   => candidate,
  }.to_json
  yield env, log, verifier
ensure
  FileUtils.rm_rf(dir) if dir
end

# The first apt-get invocation in the log (the shim records one line
# per call, args only - the DEBIAN_FRONTEND= prefix, the _environment
# exports, and any shell quoting never reach the log).
private def read_log(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

# Real apt.py's command layout is `apt-get -y <options> <verb> <specs>`
# (apt.py's install()/remove()/upgrade() format strings), so the verb is
# the first ARGUMENT SLOT carrying that verb, not the start of the line.
private def call_with_verb(log : String, verb : String) : String?
  read_log(log).find { |line| line.split(' ').includes?(verb) }
end

private def install_call(log : String) : String?
  call_with_verb(log, "install")
end

private def remove_call(log : String) : String?
  call_with_verb(log, "remove")
end

private def upgrade_call(log : String) : String?
  call_with_verb(log, "dist-upgrade") || call_with_verb(log, "upgrade")
end

# Real apt.py's main() builds `dpkg_options = expand_dpkg_options(
# p['dpkg_options']) + " -o DPkg::Lock::Timeout=<lock_timeout>"` and
# passes THAT to install/remove/upgrade/cleanup (the shim logs args only,
# so Ansible's double quotes around the Dpkg::Options values never reach the
# log). Live-verified against ansible-core 2.19.11: `apt-get -y -o
# Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o
# DPkg::Lock::Timeout=60 install tree=2.0.2-1`.
DEFAULT_DPKG_OPTIONS = "-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o DPkg::Lock::Timeout=60"

# The upgrade-command specs below pin the apt-get backend - what a host
# WITHOUT aptitude gets - so any `upgrade: yes` run passes
# `_aptitude_paths` pointing at a path that never exists: real apt.py
# prefers aptitude for safe/yes/full whenever it is installed, and a
# dev/CI box that happens to have one would otherwise reroute the
# upgrade onto the real binary instead of this file's shimmed apt-get.
private NO_APTITUDE = "/nonexistent/krikri-spec-no-aptitude"

describe "apt plugin - name: parsing (empty names, repr-looking strings)" do
  # ansible-playbook 2.19.11, live-verified in check mode
  # (2026-09-13): `apt: {name: ""}` fails with "No package matching ''
  # is available" (an empty string is ONE invalid package name, exactly
  # like any other name missing from the cache) - for state present AND
  # latest, but NOT for state absent (remove just reports ok). The same
  # failure hits empty comma segments anywhere in the string
  # (",pkg", "pkg,,pkg" with pkg installed, "pkg,"). Found live
  # benchmarking inverse_inc.gitlab_buildpkg_tools, whose
  # `name: "{{ lookup('env', 'DEB_PACKAGES_NAME') }}"` renders to ""
  # when the env var is unset - this engine silently no-op'd
  # ("cache update only") where Ansible fails the task.
  it "hard-fails name: \"\" for state present with Ansible's exact error" do
    with_apt_param_shims("un") do |env, log|
      result = PluginSpecHelper.run("apt", {"name" => "", "state" => "present", "_environment" => env})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching '' is available")
      install_call(log).must_be_nil
    end
  end

  it "hard-fails name: \"\" for state latest too" do
    with_apt_param_shims("un") do |env, log|
      result = PluginSpecHelper.run("apt", {"name" => "", "state" => "latest", "_environment" => env})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching '' is available")
      install_call(log).must_be_nil
    end
  end

  it "hard-fails an empty comma segment for state present (live-verified: \"bash,,bash\" with bash installed)" do
    with_apt_param_shims("ii") do |env, log|
      result = PluginSpecHelper.run("apt", {"name" => "krikri-fake-pkg,,krikri-fake-pkg", "state" => "present", "_environment" => env})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching '' is available")
      install_call(log).must_be_nil
    end
  end

  # `apt: {name: []}` stays "no packages" (live-verified: Ansible
  # runs the cache update only and reports changed from that) - the
  # parser stringifies a literal empty list to "[]" precisely so the
  # plugin can tell it apart from the empty STRING (see
  # parse_module_params's empty-list branch), and a templated
  # `{{ list_var | default([]) }}` arrives as the same "[]" text.
  it "treats the empty-list wire text \"[]\" as no packages (cache update only)" do
    with_apt_param_shims("un") do |env, log|
      result = PluginSpecHelper.run("apt", {"name" => "[]", "state" => "present", "update_cache" => "true", "_environment" => env})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      install_call(log).must_be_nil
    end
  end

  # ansible-playbook 2.19.11, live-verified: `apt: name:
  # "['probe-pkg-one', 'probe-pkg-two']"` (a Python-repr STRING, not a
  # real YAML list) is a plain string - Ansible comma-splits it
  # and fails with "No package(s) matching '['probe-pkg-one''
  # available". Native typing requires the template's whole parsed AST
  # to be one output node wrapping one expression, so block-tag output
  # or a literal repr-looking string is never re-parsed; a whole-value
  # `{{ list_var }}` container arg instead arrives as double-quoted
  # JSON (see substitute_task_params's whole-single-span comment).
  it "treats a repr-looking name string as raw comma-split names, never re-parsing it into a list" do
    with_apt_param_shims("un") do |env, log|
      result = PluginSpecHelper.run("apt", {"name" => "['krikri-fake-pkg', 'krikri-fake-pkg2']", "state" => "present", "_environment" => env})
      # Each raw comma-split token still carries its bracket remnant, so
      # apt.py's fnmatch expansion (a `[` makes it a glob name) finds no
      # cache match and fails the task - live-verified vs
      # ansible-playbook 2.21.6. A re-parsed clean pair would have
      # reached apt-get and installed instead.
      truthy?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["msg"].as_s.must_equal("No package(s) matching '['krikri-fake-pkg'' available")
      install_call(log).must_be_nil
    end
  end
end

describe "apt plugin - parameter coverage" do
  describe "dpkg_options" do
    it "keeps the real-Ansible default (force-confdef,force-confold) when unset" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {"name" => "krikri-fake-pkg", "state" => "present", "_environment" => env})
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1")
      end
    end

    it "expands a custom dpkg_options list into one -o Dpkg::Options::= flag per option (apt.py expand_dpkg_options)" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "present",
          "dpkg_options" => "force-confnew,force-config",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y -o Dpkg::Options::=--force-confnew -o Dpkg::Options::=--force-config -o DPkg::Lock::Timeout=60 install krikri-fake-pkg=1.0-1")
      end
    end
  end

  describe "install flags (apt.py install() command construction)" do
    it "passes force as --force-yes and fail_on_autoremove as --no-remove before the package list" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"               => "krikri-fake-pkg",
          "state"              => "present",
          "force"              => "true",
          "fail_on_autoremove" => "true",
          "_environment"       => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} --force-yes --no-remove install krikri-fake-pkg=1.0-1")
      end
    end

    it "passes allow_unauthenticated/allow_downgrade/allow_change_held_packages as apt-get's --allow-* flags after the package list" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"                       => "krikri-fake-pkg",
          "state"                      => "present",
          "allow_unauthenticated"      => "true",
          "allow_downgrade"            => "true",
          "allow_change_held_packages" => "true",
          "_environment"               => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1 --allow-unauthenticated --allow-downgrades --allow-change-held-packages")
      end
    end

    it "maps default_release to -t <release> (apt-get's -t / pin-priority target)" do
      with_apt_param_shims("un", release_sources: ["stable-backports"]) do |env, log, python|
        result = PluginSpecHelper.run("apt", {
          "name"            => "krikri-fake-pkg",
          "state"           => "present",
          "default_release" => "stable-backports",
          "_environment"    => env,
        }, {"ansible_python_interpreter" => python.not_nil!})
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1 -t stable-backports")
      end
    end

    it "maps install_recommends: false to -o APT::Install-Recommends=no" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"               => "krikri-fake-pkg",
          "state"              => "present",
          "install_recommends" => "false",
          "_environment"       => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1 -o APT::Install-Recommends=no")
      end
    end

    it "maps install_recommends: true to -o APT::Install-Recommends=yes" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"               => "krikri-fake-pkg",
          "state"              => "present",
          "install_recommends" => "true",
          "_environment"       => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1 -o APT::Install-Recommends=yes")
      end
    end

    it "leaves apt's own recommend default alone when install_recommends is unset" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {"name" => "krikri-fake-pkg", "state" => "present", "_environment" => env})
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).not_nil!.wont_include("APT::Install-Recommends")
      end
    end

    it "skips never-installed packages entirely when only_upgrade is set (apt.py: not installed and only_upgrade -> continue)" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "present",
          "only_upgrade" => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        install_call(log).must_be_nil
      end
    end

    # The upgrade candidate has to be a DIFFERENT version: package_status()
    # leaves version_installable None for a package already at its
    # candidate, and install() then builds no command at all - with
    # --only-upgrade too (live-verified vs ansible-core 2.21.6: no
    # apt-get call, ok changed=false), so the flag can only be observed
    # on a package with something to upgrade to.
    it "passes --only-upgrade for state: latest on an installed package" do
      with_apt_param_shims("ii", candidate: "2.0-1") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "latest",
          "only_upgrade" => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        # Ansible's state=latest runs the SAME install() as state=present
        # (apt.py main(): state_upgrade=True), so --only-upgrade is a
        # leading flag in the same slot.
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} --only-upgrade install krikri-fake-pkg=2.0-1")
      end
    end
  end

  describe "state: absent flags (apt.py remove() command construction)" do
    it "passes purge as --purge and force as --force-yes" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "absent",
          "purge"        => "true",
          "force"        => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        remove_call(log).must_equal("-q -y #{DEFAULT_DPKG_OPTIONS} --purge --force-yes remove krikri-fake-pkg")
      end
    end

    it "passes allow_change_held_packages on remove too (apt.py remove() takes it; upgrade() does not)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"                       => "krikri-fake-pkg",
          "state"                      => "absent",
          "allow_change_held_packages" => "true",
          "_environment"               => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        remove_call(log).must_equal("-q -y #{DEFAULT_DPKG_OPTIONS} --allow-change-held-packages remove krikri-fake-pkg")
      end
    end

    it "treats a removed-with-config-files (rc) package as needing removal only when purge is set (apt.py: has_files and purge)" do
      with_apt_param_shims("rc") do |env, log|
        result = PluginSpecHelper.run("apt", {"name" => "krikri-fake-pkg", "state" => "absent", "_environment" => env})
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        remove_call(log).must_be_nil
      end
    end

    it "removes (purges) an rc-state package when purge: true" do
      with_apt_param_shims("rc") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "absent",
          "purge"        => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        remove_call(log).wont_be_nil
        result["changed"].as_bool.must_equal(true)
      end
    end
  end

  describe "upgrade flags (apt.py upgrade() command construction)" do
    it "passes force/fail_on_autoremove/allow_downgrade and -t default_release on upgrade" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "upgrade"            => "dist",
          "force"              => "true",
          "fail_on_autoremove" => "true",
          "allow_downgrade"    => "true",
          "default_release"    => "stable",
          "_environment"       => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        upgrade_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} --force-yes --no-remove --allow-downgrades dist-upgrade -t stable")
      end
    end

    it "does not pass only_upgrade or allow_change_held_packages on upgrade (upgrade() takes neither)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "_aptitude_paths"            => NO_APTITUDE,
          "upgrade"                    => "yes",
          "only_upgrade"               => "true",
          "allow_change_held_packages" => "true",
          "_environment"               => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        upgrade_call(log).not_nil!.wont_include("--only-upgrade")
        upgrade_call(log).not_nil!.wont_include("--allow-change-held-packages")
      end
    end
  end

  describe "cleanup flags (apt.py cleanup() command construction)" do
    # apt.py main(): the `if not packages: if autoclean:
    # cleanup(autoclean); if autoremove: cleanup(autoremove)` tail runs
    # at most ONE op because cleanup() calls exit_json() itself - so
    # with `autoclean: true` AND `autoremove: true` (buluma.os_updates'
    # "Debian | APT autoremove", rounds 952518 + 5460307) only the
    # autoclean op runs and its flag construction is what gets
    # exercised (found when a package that had merely become
    # autoremovable stayed installed under real Ansible while this
    # engine's standalone autoremove removed it and reported changed:).
    it "applies dpkg_options, purge and force to autoclean, the only cleanup op that runs when both are set (apt.py: apt-get -y <dpkg_options> <purge> <force_yes> <operation>)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "autoremove"   => "true",
          "autoclean"    => "true",
          "purge"        => "true",
          "force"        => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        lines = File.read_lines(log)
        lines.must_include("-y #{DEFAULT_DPKG_OPTIONS} --purge --force-yes autoclean")
        lines.each do |line|
          line.split(' ').wont_include("autoremove")
        end
      end
    end

    # Same early-exit rule from the other side: with `autoclean` unset,
    # autoremove IS the cleanup() call that runs (and exits).
    it "runs autoremove when only autoremove is set (no autoclean to exit early)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "autoremove"   => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        call_with_verb(log, "autoremove").wont_be_nil
        call_with_verb(log, "autoclean").must_be_nil
      end
    end

    # apt.py main(): the update_cache pass's own `not p['package'] and
    # not p['upgrade'] and not p['deb']` exit sits BEFORE the cleanup
    # tail, so `update_cache: yes` + `autoclean/autoremove` exits at the
    # cache pass and never runs the cleanup ops.
    it "never runs standalone autoclean/autoremove when the update_cache pass exits first (apt.py: cache exit precedes the cleanup tail)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "update_cache" => "true",
          "autoremove"   => "true",
          "autoclean"    => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        read_log(log).each do |line|
          line.split(' ').wont_include("autoremove")
          line.split(' ').wont_include("autoclean")
        end
      end
    end

    # apt.py's aptclean() early exit (`not p['package'] and
    # p['upgrade'] == 'no' and not p['deb']`) fires BEFORE the
    # autoclean/autoremove tail too, and its changed: is unconditional.
    it "exits after apt-get clean when clean is set with no packages - autoclean/autoremove never run" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "clean"        => "true",
          "autoremove"   => "true",
          "autoclean"    => "true",
          "_environment" => env,
        })
        result["changed"]?.try(&.as_bool).must_equal(true)
        lines = read_log(log)
        lines.size.must_equal(1)
        lines.first.must_equal("clean")
      end
    end

    # apt.py main() runs aptclean() - and the decision to exit there -
    # BEFORE get_cache() and before `default_release` is pushed into
    # APT::Default-Release, so a clean-only task never evaluates the
    # release at all. kpg 000034-multi-apt-chaos (check mode, `clean:
    # true` with `default_release: igmnjz`): real ansible reported
    # `changed` while this engine failed on the release probe.
    it "never evaluates an unknown default_release when the clean-only early exit fires" do
      with_apt_param_shims("ii", bad_release: "igmnjz") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "clean"               => "true",
          "default_release"     => "igmnjz",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"]?.try(&.as_bool).must_equal(true)
        read_log(log).each do |line|
          line.wont_include("APT::Default-Release")
        end
      end
    end

    # The opposite side of the same ordering: once the module keeps
    # running (the aptclean() exit does not fire), the release IS
    # evaluated and an unknown one fails the task exactly like apt.py's
    # cache reopen.
    it "fails on an unknown default_release when the module gets past the clean early exit" do
      with_apt_param_shims("un", release_sources: ["stable"]) do |env, _log, python|
        result = PluginSpecHelper.run("apt", {
          "name"            => "krikri-fake-pkg",
          "default_release" => "igmnjz",
          "_environment"    => env,
        }, {"ansible_python_interpreter" => python.not_nil!})
        result["failed"]?.try(&.as_bool).must_equal(true)
        result["msg"]?.try(&.as_s).not_nil!.must_include("is invalid for APT::Default-Release")
      end
    end

    # aptclean() is apt.py's FIRST branch, so it exits before the cache
    # is opened with APT::Default-Release and before the update_cache
    # pass - a clean-only task with an unknown default_release: succeeds
    # on real Ansible (live-verified 2.21.6, podman: `changed` with only
    # `apt-get clean` run) and never fails python-apt's
    # "is invalid for APT::Default-Release" (issue #1265).
    it "exits after apt-get clean before validating default_release or refreshing the cache" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "clean"           => "true",
          "default_release" => "igmnjz",
          "update_cache"    => "true",
          "autoclean"       => "false",
          "autoremove"      => "false",
          "force"           => "true",
          "force_apt_get"   => "true",
          "only_upgrade"    => "true",
          "_environment"    => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"]?.try(&.as_bool).must_equal(true)
        # Only aptclean ran: no update, no Default-Release probe.
        read_log(log).must_equal(["clean"])
      end
    end

    # The reorder above must not turn clean: into a no-op when the task
    # does carry a package list - apt.py still runs aptclean() before
    # the install.
    it "runs apt-get clean before installing when a package list is present" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "present",
          "clean"        => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        lines = read_log(log)
        lines.first.must_equal("clean")
        install_call(log).wont_be_nil
      end
    end

    # apt.py cleanup(): `changed = CLEAN_OP_CHANGED_STR[operation] in
    # out` - the exit_json shape is (changed, stdout, stderr, diff)
    # plus the controller-appended stdout_lines/stderr_lines pair and
    # failed: false, with NO msg and NO cache keys (live-verified
    # against ansible-core 2.19.11 with a registered result).
    it "reports changed from the op's stdout marker and emits cleanup()'s exit_json shape" do
      with_apt_param_shims("ii", op_stdout: "Del python3-q 2.4-1 [24 kB]\n") do |env, _log|
        result = PluginSpecHelper.run("apt", {
          "autoremove"   => "true",
          "autoclean"    => "true",
          "_environment" => env,
        })
        result["changed"]?.try(&.as_bool).must_equal(true)
        result.as_h.keys.must_equal(["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines", "failed"])
        result["stdout"]?.try(&.as_s).must_equal("Del python3-q 2.4-1 [24 kB]\n")
        result["msg"]?.must_be_nil
        result["cache_updated"]?.must_be_nil
      end
      with_apt_param_shims("ii") do |env, _log|
        result = PluginSpecHelper.run("apt", {
          "autoclean"    => "true",
          "_environment" => env,
        })
        result["changed"]?.try(&.as_bool).must_equal(false)
      end
    end

    # apt.py main(): the `if not packages: if autoclean/autoremove:
    # cleanup(...)` tail only fires on an EMPTY package list - with
    # packages present, state=absent folds autoremove into the remove
    # command itself and no standalone cleanup runs. Previously this
    # plugin ran `apt-get -y ... --purge autoclean` alongside the list,
    # which modern apt-get rejects ("Command line option --purge is not
    # understood in combination with the other options") -
    # andrelohmann.docker's "Apt | Remove distribution packages" task
    # (round 1300020).
    it "never runs standalone autoremove/autoclean when a package list is present (apt.py: cleanup only on `not packages`)" do
      with_apt_param_shims("ii") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"         => "krikri-fake-pkg",
          "state"        => "absent",
          "purge"        => "true",
          "autoremove"   => "true",
          "autoclean"    => "true",
          "_environment" => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        read_log(log).each do |line|
          line.split(' ').wont_include("autoremove")
          line.split(' ').wont_include("autoclean")
        end
        remove_call(log).must_equal("-q -y #{DEFAULT_DPKG_OPTIONS} --purge --auto-remove remove krikri-fake-pkg")
      end
    end
  end

  describe "documented no-ops" do
    # krikri's apt plugin has always been apt-get-only (no aptitude
    # anywhere in its code paths), so force_apt_get - which
    # Ansible uses to pick apt-get over aptitude - is already-true by
    # construction.
    it "force_apt_get is a no-op by construction (this plugin only ever runs apt-get)" do
      with_apt_param_shims("un") do |env, log|
        result = PluginSpecHelper.run("apt", {
          "name"          => "krikri-fake-pkg",
          "state"         => "present",
          "force_apt_get" => "true",
          "_environment"  => env,
        })
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        install_call(log).must_equal("-y #{DEFAULT_DPKG_OPTIONS} install krikri-fake-pkg=1.0-1")
      end
    end

    # auto_install_module_deps is a LIVE bool param in the local
    # reference ansible-core 2.19.11's apt argument_spec - live-verified:
    # a valid value passes argspec and reaches the package operation
    # ("No package matching ... is available" for a fake pkg), while an
    # INVALID value fails with the shared strict-bool wording (NOT the
    # unsupported-parameters rejection an earlier 0.9.1086 verification
    # against a different ansible-core pinned here). The engine matches
    # 2.19.11: apt.cr's argspec accepts it and the shared
    # BasePlugin#validate_bool_params! type-checks it.
    it "auto_install_module_deps is bool-validated like Ansible 2.19.11, not rejected" do
      result = PluginSpecHelper.run("apt", {
        "name"                     => "krikri-fake-pkg",
        "state"                    => "present",
        "auto_install_module_deps" => "false",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.wont_include("Unsupported parameters for (ansible.builtin.apt) module")
      result["msg"].as_s.wont_include("unable to convert to bool")
    end

    it "auto_install_module_deps rejects a non-boolean value with the shared bool wording" do
      result = PluginSpecHelper.run("apt", {
        "name"                     => "krikri-fake-pkg",
        "state"                    => "present",
        "auto_install_module_deps" => "krikri-not-a-bool",
      })
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("argument 'auto_install_module_deps' is of type str and we were unable to convert to bool")
    end
  end

  describe "policy_rc_d file lifecycle (real filesystem via the _policy_rc_d_path spec seam)" do
    it "installs a policy-rc.d forcing the exit code for the duration of the operation and removes it afterward when none existed" do
      policy_path = File.join(Dir.tempdir, "krikri-policy-rc.d-#{Random.rand(1_000_000)}")
      with_apt_param_shims("un", policy_path: policy_path) do |env, log|
        begin
          result = PluginSpecHelper.run("apt", {
            "name"              => "krikri-fake-pkg",
            "state"             => "present",
            "policy_rc_d"       => "101",
            "_policy_rc_d_path" => policy_path,
            "_environment"      => env,
          })
          falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

          # During the apt-get window the file existed with exactly the
          # content Ansible's __enter__ writes.
          File.read(log).must_include("POLICY-DURING-OP:\n#!/bin/sh\nexit 101\n")
          # After the operation it is gone again (no backup existed).
          File.exists?(policy_path).must_equal(false)
        ensure
          File.delete(policy_path) if File.exists?(policy_path)
        end
      end
    end

    it "restores a pre-existing policy-rc.d byte-for-byte after the operation" do
      policy_path = File.join(Dir.tempdir, "krikri-policy-rc.d-#{Random.rand(1_000_000)}")
      with_apt_param_shims("un", policy_path: policy_path) do |env, log|
        begin
          File.write(policy_path, "#!/bin/sh\nexit 0\n# original site policy\n")
          result = PluginSpecHelper.run("apt", {
            "name"              => "krikri-fake-pkg",
            "state"             => "present",
            "policy_rc_d"       => "101",
            "_policy_rc_d_path" => policy_path,
            "_environment"      => env,
          })
          falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

          File.read(log).must_include("POLICY-DURING-OP:\n#!/bin/sh\nexit 101\n")
          File.read(policy_path).must_equal("#!/bin/sh\nexit 0\n# original site policy\n")
        ensure
          File.delete(policy_path) if File.exists?(policy_path)
        end
      end
    end

    it "still restores the original policy-rc.d when the apt operation fails" do
      policy_path = File.join(Dir.tempdir, "krikri-policy-rc.d-#{Random.rand(1_000_000)}")
      with_apt_param_shims("un", fail_apt: true, policy_path: policy_path) do |env, log|
        begin
          File.write(policy_path, "ORIGINAL")
          result = PluginSpecHelper.run("apt", {
            "name"              => "krikri-fake-pkg",
            "state"             => "present",
            "policy_rc_d"       => "101",
            "_policy_rc_d_path" => policy_path,
            "_environment"      => env,
          })
          result["failed"].as_bool.must_equal(true)

          # The forced policy was live during the failed operation...
          File.read(log).must_include("POLICY-DURING-OP:\n#!/bin/sh\nexit 101\n")
          # ...and the original was still restored.
          File.read(policy_path).must_equal("ORIGINAL")
        ensure
          File.delete(policy_path) if File.exists?(policy_path)
        end
      end
    end

    it "never touches policy-rc.d when policy_rc_d is not given" do
      policy_path = File.join(Dir.tempdir, "krikri-policy-rc.d-#{Random.rand(1_000_000)}")
      with_apt_param_shims("un", policy_path: policy_path) do |env, log|
        begin
          result = PluginSpecHelper.run("apt", {
            "name"              => "krikri-fake-pkg",
            "state"             => "present",
            "_policy_rc_d_path" => policy_path,
            "_environment"      => env,
          })
          falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
          File.read(log).must_include("POLICY-DURING-OP:absent")
          File.exists?(policy_path).must_equal(false)
        ensure
          File.delete(policy_path) if File.exists?(policy_path)
        end
      end
    end
  end
end
