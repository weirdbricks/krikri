# #2504 - rolehippie.storage: mount's "boot is moot" warning is missing

- Issue: https://github.com/weirdbricks/krikri/issues/2504
- Role: `rolehippie.storage` 2.3.0 (rocky, round `round29947365`)
- Task: "Mount storage volume" (verbatim from
  `roles/rolehippie.storage/tasks/main.yml`)
- Class: check-mode output - a warning line real ansible prints and krikri did not

## What diverged

The role mounts a cifs share with its default `storage_options`, whose first
entry is `noauto`:

```yaml
- name: Mount storage volume
  ansible.posix.mount:
    path: '{{ storage_path }}'
    src: '//{{ storage_server }}/{{ storage_share }}'
    fstype: cifs
    opts: '{{ storage_options | join(",") }}'
    state: mounted
```

`ansible.posix.mount`'s `boot` param defaults to true, and mount.py refuses to
let that silently conflict with an explicit `noauto`: on Linux it keeps the
fstab line's opts as given and calls `module.warn` instead of appending
anything. The round's check-phase recap therefore carried

```
[WARNING]: Ignore the 'boot' due to 'opts' contains 'noauto'.
```

ahead of the module's deprecation lines, and krikri printed no such line (its
mount plugin implemented the `boot: false` half of that branch only).

## Corpus fit

`playbook.yml` runs the role trimmed to that one task (the earlier
`package`/`file`/`template` tasks install cifs-utils, create `/var/lib/foobar`
and write `/etc/smbpasswd`, none of which this warning depends on) with the
role's own molecule-converge vars, under `--check` as in the round.

Two adaptations beyond localhost:

- the task's `fstab:` writes `./fstab` in the case's own scratch directory:
  the real task writes `/etc/fstab`, which a replay running as the developer
  cannot open;
- `env.txt` puts `collections/` on `ANSIBLE_COLLECTIONS_PATH`: the round resolved
  ansible.posix 2.1.x, whose mount.py imports `to_bytes`/`to_native` from the
  deprecated `ansible.module_utils._text` and passes its `warnings` list to
  `exit_json`, so the recording has to pin that release's module line (the
  box's own controller now holds a 2.2.x one that prints neither deprecation).
  `collections/` carries just that release's MANIFEST.json, meta/runtime.yml and
  the module plus the module_utils file it imports.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2504-rolehippie-storage-mount-noauto-boot-warning`,
never from krikri's own output.
