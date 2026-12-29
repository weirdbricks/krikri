require "../minitest_helper"
require "file_utils"

# The classic suite pre-created a shared spec/tmp/mount dir in
# before_suite; every test now gets its own tmp_path subtree.
private def fresh_fstab(name : String, seed : String = "") : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, seed)
  path
end

describe "mount plugin" do
  it "appends a new fstab entry with defaults for opts/dump/passno" do
    fstab = fresh_fstab("append.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("UUID=abc / ext4 errors=remount-ro 0 1\n/dev/sdb1 /mnt/data ext4 defaults 0 0\n")
  end

  it "accepts name: as a documented alias for path:" do
    # Real bug found benchmarking geerlingguy.swap's own "Manage swap
    # file entry in fstab." task: `mount: {name: none, src: ..., fstype:
    # swap, ...}` - `name:` is Ansible's own original param name
    # for the mount module (predating `path:`, still a documented and
    # commonly-used alias). Only `path:` was ever read, so this always
    # failed outright with "missing required argument: path and state
    # are both required" even though both were given, just as `name:`/
    # `state:`.
    fstab = fresh_fstab("name-alias.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")

    result = PluginSpecHelper.run("mount", {
      "name" => "none", "src" => "/swapfile", "fstype" => "swap", "opts" => "sw", "state" => "present", "fstab" => fstab,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("UUID=abc / ext4 errors=remount-ro 0 1\n/swapfile none swap sw 0 0\n")
  end

  it "reports changed: false on an idempotent rerun" do
    fstab = fresh_fstab("idempotent.fstab")
    params = {"path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab}
    PluginSpecHelper.run("mount", params)

    result = PluginSpecHelper.run("mount", params)

    result["changed"].as_bool.must_equal(false)
  end

  it "updates the existing line in place when a field differs, preserving other lines byte-for-byte" do
    fstab = fresh_fstab("update.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")
    PluginSpecHelper.run("mount", {"path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab})

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4", "opts" => "ro,noatime", "state" => "present", "fstab" => fstab,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("UUID=abc / ext4 errors=remount-ro 0 1\n/dev/sdb1 /mnt/data ext4 ro,noatime 0 0\n")
  end

  it "appends noauto to opts when boot: false" do
    fstab = fresh_fstab("boot-false.fstab")

    PluginSpecHelper.run("mount", {
      "path" => "/mnt/nfsdata", "src" => "192.168.1.1:/export", "fstype" => "nfs", "boot" => "false", "state" => "present", "fstab" => fstab,
    })

    File.read(fstab).must_include("defaults,noauto")
  end

  # mount.py warns instead of second-guessing when `opts` already disables
  # the boot mount: boot keeps its default true, so the module says so
  # through module.warn, which rides every exit_json - rolehippie.storage's
  # cifs mount (`opts` defaults start with noauto) is the round that hit it
  # (issue #2504). boot: false is the other side of that same branch and
  # warns nothing.
  it "warns that boot is ignored when opts contains noauto" do
    fstab = fresh_fstab("noauto-boot.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/cifs", "src" => "//server/backup", "fstype" => "cifs",
      "opts" => "noauto,nofail,vers=3.0", "state" => "present", "fstab" => fstab,
    })

    result["warnings"].as_a.map(&.as_s).must_equal(["Ignore the 'boot' due to 'opts' contains 'noauto'."])
  end

  it "does not warn about the ignored boot when boot is false" do
    fstab = fresh_fstab("noauto-boot-false.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/cifs-off", "src" => "//server/backup", "fstype" => "cifs",
      "opts" => "noauto,nofail", "boot" => "false", "state" => "present", "fstab" => fstab,
    })

    result["warnings"]?.try(&.as_a?).must_be_nil
  end

  it "removes only the matching entry with state: absent_from_fstab" do
    fstab = fresh_fstab("remove.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")
    PluginSpecHelper.run("mount", {"path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab})

    result = PluginSpecHelper.run("mount", {"path" => "/mnt/data", "state" => "absent_from_fstab", "fstab" => fstab})

    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("UUID=abc / ext4 errors=remount-ro 0 1\n")
  end

  it "reports changed: false removing an entry that isn't present" do
    fstab = fresh_fstab("remove-noop.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")

    result = PluginSpecHelper.run("mount", {"path" => "/mnt/never-there", "state" => "absent_from_fstab", "fstab" => fstab})

    result["changed"].as_bool.must_equal(false)
  end

  it "fails with a clear message when src/fstype are missing for state: present" do
    fstab = fresh_fstab("missing-src.fstab")

    result = PluginSpecHelper.run("mount", {"path" => "/mnt/x", "state" => "present", "fstab" => fstab},
      collection_version: "2.1.0")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("src")
  end

  it "fails with a clear message when path or state is missing" do
    result = PluginSpecHelper.run("mount", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("path")
  end

  # The executor marks EVERY remote dispatch with __krikri_remote_tty so the
  # spawn plugins can manufacture the ssh transport's controlling terminal
  # (issue #1728). It is engine bookkeeping, not a module argument: real
  # ansible.posix.mount never sees it, so a remote `state: absent` task must
  # run instead of failing "Unsupported parameters ... __krikri_remote_tty"
  # (issue #1771, thechip911.hardening's "Remove /tmp from fstab").
  it "does not reject the executor's __krikri_remote_tty remote-dispatch marker" do
    fstab = fresh_fstab("remote-tty.fstab", "tmpfs /mnt/x tmpfs rw 0 0\n")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/x", "state" => "absent", "fstab" => fstab, "__krikri_remote_tty" => "1",
    })

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("")
  end

  # ansible.posix 2.1.x's mount.py passes its `warnings` list to mount.py's
  # single exit_json success exit (args always carries warnings=[]), so
  # ansible-core's _return_formatted has a `warnings` kwarg to deprecate on
  # EVERY success - entry and [DEPRECATION WARNING] display line both
  # (issue #1027, live-verified vs 2.21.6 + ansible.posix 2.1.0).
  # ansible.posix 2.2.0 stopped passing the kwarg (warns through
  # AnsibleModule.warn instead) and prints no such line (issue #906's
  # 2.2.x env); this engine models the 2.1.x module line. The module's own
  # ansible.module_utils._text imports deprecate under ansible-core 2.21
  # while the installed mount.py still imports from that deprecated path
  # (2.1.x's mount.py:229 imports to_bytes and to_native there; 2.2.x
  # migrated the import to common.text.converters and the engine follows
  # the installed payload, issue #1061) - and real records them BEFORE the
  # exit_json one (issue #1000, live-verified vs 2.21.6).
  it "carries the exit_json warnings deprecation after the module's import deprecations on a successful result" do
    fstab = fresh_fstab("deprecation.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/dep", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab,
    }, collection_version: "2.1.0")

    result["changed"].as_bool.must_equal(true)
    result["deprecations"].as_a.map(&.["msg"].as_s).must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
      "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
    ])
    result["_ansible_core_deprecations"].as_a.size.must_equal(3)
  end

  # The warnings entry's exact registered shape: ansible-core's
  # _return_formatted builds it msg, collection_name, version, deprecator,
  # with the deprecation's own removal version 2.23 (live-captured vs
  # 2.21.6 + ansible.posix 2.1.0 through `register` and `{{ r | to_json }}`).
  it "serializes the exit_json warnings deprecation entry in _return_formatted's key order" do
    fstab = fresh_fstab("warnings-entry.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/dep-entry", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab,
    }, collection_version: "2.1.0")

    entry = result["deprecations"].as_a.last
    entry.as_h.keys.must_equal(["msg", "collection_name", "version", "deprecator"])
    entry["msg"].as_s.must_equal("Passing `warnings` to `exit_json` or `fail_json` is deprecated.")
    entry["collection_name"].as_s.must_equal("ansible.builtin")
    entry["version"].as_s.must_equal("2.23")
    entry["deprecator"].as_h.must_equal({"resolved_name" => JSON::Any.new("ansible.builtin"), "type" => JSON::Any.new(nil)})
  end

  # fail_json passes msg only - no `warnings` kwarg, so no exit_json-kwargs
  # deprecation either (live-verified vs 2.21.6 + ansible.posix 2.1.0) -
  # a failure carries the import pair alone.
  it "carries only the module's import deprecations on a failed result too" do
    fstab = fresh_fstab("deprecation-fail.fstab")

    result = PluginSpecHelper.run("mount", {"path" => "/mnt/x", "state" => "present", "fstab" => fstab},
      collection_version: "2.1.0")

    result["failed"].as_bool.must_equal(true)
    result["deprecations"].as_a.map(&.["msg"].as_s).must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
    ])
    result["_ansible_core_deprecations"].as_a.size.must_equal(2)
  end

  # The release the controller resolves decides which module line is
  # modeled (issue #1060): ansible.posix 2.2.0 dropped BOTH the
  # `warnings` kwarg and the `_text` imports (mount.py imports
  # to_bytes/to_native from `common.text.converters` there), so a 2.2.x
  # run has no deprecation at all and the result must carry neither the
  # exit_json entry nor the import pair - this engine printed the 2.1.x
  # set against a 2.2.x tree. The executor pins the release through the
  # wire config's `collection_version` field (build_plugin_config).
  it "carries no modeled deprecations when the resolved collection release is 2.2.x" do
    fstab = fresh_fstab("release-2.2.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/dep-22", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab,
    }, collection_version: "2.2.2")

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("deprecations").must_equal(false)
    result.as_h.has_key?("_ansible_core_deprecations").must_equal(false)
  end

  # And the 2.1.x set stays for a release pinned to that line - the same
  # shape the unpinned runs above assert, now keyed off an explicit
  # `collection_version` rather than the absence of one.
  it "carries the full 2.1.x deprecation set when the resolved collection release pins that line" do
    fstab = fresh_fstab("release-2.1.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/dep-21", "src" => "/dev/sdb1", "fstype" => "ext4", "state" => "present", "fstab" => fstab,
    }, collection_version: "2.1.0")

    result["changed"].as_bool.must_equal(true)
    result["deprecations"].as_a.map(&.["msg"].as_s).must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
      "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
    ])
    result["_ansible_core_deprecations"].as_a.size.must_equal(3)
  end

  it "omits src/fstype from the result when the task did not pass them (Ansible only copies non-None params)" do
    fstab = fresh_fstab("no-fstype-param.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/nofstype", "src" => "/dev/sdb1", "state" => "absent", "fstab" => fstab,
    })

    result["src"]?.must_equal("/dev/sdb1")
    result["fstype"]?.must_be_nil
  end

  it "reports it would mount (check mode, no real mount attempted) for a path that isn't currently mounted" do
    fstab = fresh_fstab("mounted-check.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/checkmode", "src" => "/dev/fake", "fstype" => "ext4", "state" => "mounted", "fstab" => fstab, "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
  end

  it "fails the task when the real mount command fails, instead of silently reporting changed: true (state: mounted)" do
    # Proactive audit fix (same "real command failure silently
    # discarded" shape found and fixed this pass in sysctl.cr/
    # unarchive.cr/apt_repository.cr): ensure_mounted used to discard
    # the mount command's own exit code entirely - a genuinely failed
    # mount (this spec sandbox has no CAP_SYS_ADMIN, so any real mount
    # attempt fails the same way an invalid fstype/src would on a
    # privileged host) still reported changed: true, failed: false as
    # if it had succeeded. Ansible.posix.mount fails the task with
    # the mount command's own stderr - verified against its actual
    # source, not assumed.
    fstab = fresh_fstab("mount-fail.fstab")
    mount_point = PluginSpecHelper.tmp_path("mount-fail-target")
    Dir.mkdir_p(mount_point)

    result = PluginSpecHelper.run("mount", {
      "path" => mount_point, "src" => "/dev/crystal_ansible_spec_fake_device",
      "fstype" => "ext4", "state" => "mounted", "fstab" => fstab,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("mounting")
    # Real mount.py's failures are bare fail_json(msg=...) - fail_json's
    # changed default is False, so a mount that fails AFTER the fstab entry
    # was successfully written still reports changed: false (live-verified
    # vs 2.19.11 with an unknown fstype).
    result["changed"].as_bool.must_equal(false)
  end

  it "remounts an already-mounted path whose fstab entry just changed (state: mounted)" do
    # Real mount.py's state: mounted branch
    # (`if ismount(name): if changed: remount()`) remounts a mount point
    # whenever its fstab line was rewritten, so the new options reach the
    # running mount instead of only the on-disk entry. Without it the task
    # reported changed: true while leaving the mount as it was, and
    # RedHatOfficial.rhel9_cis_server_l1's next task (`findmnt /dev/shm`)
    # printed the old option set (issue #2280).
    #
    # "/" is used because it is mounted on any host and this sandbox has no
    # privilege to remount or unmount it, so both halves of mount.py's
    # `remount()` (the remount itself, then the umount + mount fallback)
    # fail here exactly as they do under real ansible-playbook - the task
    # fails with the fallback's own message, which is how the divergence is
    # observable without changing the machine's mount table.
    fstab = fresh_fstab("mounted-remount.fstab")

    result = PluginSpecHelper.run("mount", {
      "path" => "/", "src" => "/dev/crystal_ansible_spec_fake_device", "fstype" => "xfs",
      "opts" => "rw,noexec", "state" => "mounted", "fstab" => fstab,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Error mounting /")
    result["changed"].as_bool.must_equal(false)
  end

  it "leaves an already-mounted path alone when its fstab entry is unchanged (state: mounted)" do
    # The other half of the same branch: `changed` (from the fstab edit)
    # gates the remount, so an idempotent rerun neither remounts nor fails.
    fstab = fresh_fstab("mounted-idempotent.fstab", "/dev/vda4 / xfs rw,noexec 0 0\n")

    result = PluginSpecHelper.run("mount", {
      "path" => "/", "src" => "/dev/vda4", "fstype" => "xfs",
      "opts" => "rw,noexec", "state" => "mounted", "fstab" => fstab,
    })

    result["failed"]?.try(&.as_bool?).must_be_nil
    result["changed"].as_bool.must_equal(false)
  end

  it "fails the task when the real umount command fails, instead of silently reporting changed: true (state: unmounted)" do
    # Same fix, the ensure_unmounted side: only reachable when
    # currently_mounted? is true, so this exercises it against a path
    # that's ACTUALLY mounted (the spec's own tmp dir's parent
    # filesystem root, "/" - already mounted by definition on any host)
    # with an unmount that will fail (no privilege in this sandbox).
    result = PluginSpecHelper.run("mount", {
      "path" => "/", "state" => "unmounted",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unmounting")
  end

  it "state: absent reports changed: false when the umount fails after an fstab edit" do
    # The state: absent twin of the changed:false fix above: Ansible's
    # fail_json never passes changed, so an unmount failure AFTER
    # remove_fstab_entry edited the file reports changed: false, not the
    # fstab edit's own changed: true (live-verified vs 2.19.11). The seed
    # line has to be a six-column entry for "/" itself: mount.py only
    # unmounts once unset_mount() actually dropped a line, so a seed the
    # remover doesn't match never reaches the umount at all (#2645).
    fstab = fresh_fstab("absent-umount-fail.fstab", "/dev/sda1 / ext4 defaults 0 1\n")

    result = PluginSpecHelper.run("mount", {
      "path" => "/", "state" => "absent", "fstab" => fstab,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unmounting")
    result["changed"].as_bool.must_equal(false)
  end

  it "does not actually write the fstab file in check mode (regression: check_mode only guarded the mount/umount step, not the fstab write)" do
    fstab = fresh_fstab("write-check.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/checkmode", "src" => "/dev/fake", "fstype" => "ext4", "state" => "present", "fstab" => fstab, "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(fstab).must_equal("UUID=abc / ext4 errors=remount-ro 0 1\n")
  end

  # state: remounted needs a genuinely already-mounted filesystem to
  # remount (verified for real separately - see git log - against a
  # real tmpfs mount inside a --privileged container, since the shared
  # CI/dev sandbox this spec suite runs in can't mount anything at all
  # without one), so only its check_mode path - which never touches a
  # real mount - is exercised here. Same convention state: mounted/
  # unmounted's own specs above already use.
  it "reports it would remount (check mode, no real remount attempted)" do
    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/checkmode", "state" => "remounted", "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "fails with Ansible's exact message when opts: is given and the remount command fails" do
    result = PluginSpecHelper.run("mount", {
      "path" => "/", "state" => "remounted", "opts" => "ro",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Options were specified with remounted")
  end

  it "falls back to a real umount+mount cycle when opts: is absent and the remount command fails, matching Ansible's own fallback" do
    # Real bug this closes: when opts: is absent/"defaults" and a bare
    # `mount -o remount` fails (the common case right after adding a
    # fstab entry in the same task/play, before the mount point is
    # "really" mounted from fstab's point of view),
    # ansible.posix.mount doesn't fail outright - it falls back to a
    # full `umount` + `mount <path>` cycle (the second `mount` consults
    # fstab for the matching line). This plugin used to have no fallback
    # at all and just reported changed: true regardless, matching
    # neither a real success nor a real failure. Exercised here against
    # "/" (this sandbox has no privilege to remount/umount/mount it, so
    # both the initial remount AND the umount+mount fallback genuinely
    # fail) - no real mount state is touched either way, and the plugin
    # should now report a REAL failure instead of silently reporting
    # changed: true. Ansible's remounted-branch failure text is
    # "Error remounting %s: %s" with the FALLBACK command's output -
    # main()'s remounted branch wraps whatever remount() returned, it
    # never re-words it as "Error unmounting"/"Error mounting"
    # (mount.py source, live-verified vs 2.19.11).
    result = PluginSpecHelper.run("mount", {
      "path" => "/", "state" => "remounted",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("remounting")
  end

  # Real mount.py fails every mount/umount/remount error with a bare
  # fail_json(msg=...) - no name echo (live-verified vs 2.19.11 in a
  # privileged container: fatal => {"changed": false, "msg": "Error
  # mounting ...: mount: ... unknown filesystem type ..."}).
  it "fails a failed ephemeral mount with msg only - no name echo" do
    path = PluginSpecHelper.tmp_path("ephemeral-fail-mount")
    result = PluginSpecHelper.run("mount", {
      "path" => path, "src" => "/opt/kpg-fixtures/template.j2",
      "fstype" => "krikri_nonexistent_fs", "state" => "ephemeral",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("Error mounting #{path}: ").must_equal(true)
    result.as_h.has_key?("name").must_equal(false)
  end

  # Real mount.py creates a missing fstab file before any state handling
  # (except ephemeral), even in check mode. A bare relative fstab
  # filename has os.path.dirname() == '' and os.makedirs('') raises
  # FileNotFoundError - an UNCAUGHT module exception Ansible 2.19.11
  # renders as "Task failed: Module failed: [Errno 2] No such file or
  # directory: ''" in both the [ERROR] block and the fatal msg
  # (live-verified). No fstab file may be left behind either.
  it "reproduces Ansible's uncaught os.makedirs('') crash for a bare relative fstab filename with state: remounted" do
    dir = PluginSpecHelper.tmp_path("remount-bare-fstab")
    FileUtils.mkdir_p(dir)

    result = PluginSpecHelper.run("mount", {
      "path" => File.join(dir, "sub"), "state" => "remounted", "fstab" => "uybxfa",
    }, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 2] No such file or directory: ''")
    result["_ansible_error_detail"].as_s.must_equal("[Errno 2] No such file or directory: ''")
    File.exists?(File.join(dir, "uybxfa")).must_equal(false)
  end

  # Real mount.py's write_fstab() opens the fstab with a bare open('w') -
  # no try/except - so an unwritable fstab ends the module with an
  # uncaught PermissionError, rendered as str(OSError), not the engine's
  # own File::OpenError sentence (live-verified vs 2.21.6 as non-root
  # against /etc/fstab).
  it "reports Ansible's uncaught-OSError shape when the fstab cannot be written" do
    # root ignores the mode bits, so there is nothing to observe there.
    skip "running as root: the mode bits do not deny the write" if PluginSpecHelper.running_as_root?

    fstab = fresh_fstab("write-denied.fstab", "UUID=abc / ext4 errors=remount-ro 0 1\n")
    File.chmod(fstab, 0o444)

    result = PluginSpecHelper.run("mount", {
      "path" => "/mnt/data", "src" => "/dev/sdb1", "fstype" => "ext4",
      "state" => "present", "fstab" => fstab,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: [Errno 13] Permission denied: '#{fstab}'")
    result["_ansible_error_detail"].as_s.must_equal(
      "[Errno 13] Permission denied: '#{fstab}'")
  ensure
    File.chmod(fstab, 0o600) if fstab && File.exists?(fstab)
  end

  # The same pre-state step's success side: a missing fstab under a
  # missing parent directory gets mkdir -p'd and touched before the
  # state handling runs - even in check mode (Ansible's creation block is
  # outside any check_mode guard).
  it "creates a missing fstab file and its parent directories before state handling, even in check mode" do
    fstab = PluginSpecHelper.tmp_path("nested", "dir", "created.fstab")
    FileUtils.rm_rf(PluginSpecHelper.tmp_path("nested", "dir"))

    result = PluginSpecHelper.run("mount", {
      "path" => PluginSpecHelper.tmp_path("nested-mount-point"), "state" => "remounted",
      "fstab" => fstab, "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?(fstab).must_equal(true)
  end

  # mount.py creates the missing fstab with `open(args['fstab'], 'a')`,
  # i.e. Python's 0666 opener, leaving the umask to decide the mode -
  # 0664 under umask 002, not Crystal's fixed 0644 default
  # (live-verified against ansible.posix 2.2.2 with ansible-core 2.21.5).
  it "creates a missing fstab file 0666 & ~umask, like mount.py's bare open()" do
    fstab = PluginSpecHelper.tmp_path("umask-002.fstab")

    PluginSpecHelper.run("mount", {
      "path" => PluginSpecHelper.tmp_path("umask-mount-point"), "state" => "remounted",
      "fstab" => fstab, "_ansible_check_mode" => "true",
    }, umask: 0o002)

    File.info(fstab).permissions.value.must_equal(0o664)

    fstab = PluginSpecHelper.tmp_path("umask-022.fstab")

    PluginSpecHelper.run("mount", {
      "path" => PluginSpecHelper.tmp_path("umask-mount-point"), "state" => "remounted",
      "fstab" => fstab, "_ansible_check_mode" => "true",
    }, umask: 0o022)

    File.info(fstab).permissions.value.must_equal(0o644)
  end
end
