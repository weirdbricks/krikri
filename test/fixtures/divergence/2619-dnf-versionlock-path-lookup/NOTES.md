# #2619 - dnf_versionlock resolves dnf on the module PATH

- Issue: https://github.com/weirdbricks/krikri/issues/2619
- Class: output gap (module preconditions / binary lookup)

**What diverged.** community.general.dnf_versionlock's `main()`
reassigns its `DNF_BIN` global from
`module.get_bin_path("dnf", required=True)`, so both the commands it
runs and the dnf-vs-dnf5 split use whatever `dnf` the MODULE
process's PATH resolves. krikri kept probing the hardcoded
`/usr/bin/dnf` instead. With a fake `dnf` earlier on the task's
`environment: PATH`, real ansible found it and failed at the next
gate, `plugin versionlock is required` (this host has no
`/etc/dnf/plugins/versionlock.conf`), while krikri reported
`Failed to find required executable "dnf" in paths: ...`. The fix
routes the lookup through the shared `get_bin_path` probe (the same
one yum_versionlock and ~40 other plugins use) and runs the resolved
path.

**Fixture.** Three localhost tasks, each with a fake `dnf` on the
task PATH: the plain present task (binary lookup, then the conf
gate), a `state: clean` task with a name (the conf gate precedes the
clean/name incompatibility check) and a `name: ""` task (the conf
gate also precedes check_type_list's empty-string-to-one-spec
handling). All three therefore stop at the same "plugin versionlock
is required" line, pinning where the lookup sits in the module's
order. `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.

**Limit.** The conf gate is `/etc/dnf/plugins/versionlock.conf`, so
this recording assumes the replay host does NOT have
dnf-plugin-versionlock installed (the same assumption the
2538-dnf-validation-probe case makes about python3-dnf). On a real
dnf4 host with the plugin installed, both engines instead run the
fake CLI and report an empty, unchanged locklist - the success shapes
are covered by `2619-dnf-versionlock-live/task.yml` (live/cases.txt)
and `test/unit/dnf_versionlock_test.cr`.
