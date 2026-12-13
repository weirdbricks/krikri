# #2656 - seport: check-mode verdict, `local:`, and the registered result shape

- Issue: https://github.com/weirdbricks/krikri/issues/2656
- Playbook: `000009-multi-seport-happy` (krikri-playbook-generator,
  round `kpg___1794833367-check`), task `Seport #1`
- Class: check mode / changed-vs-ok + result shape, happy path

**What diverged.** The round's check-mode row was seport's only divergence
in five weeks, and the round directory is pruned, so this was re-established
live against ansible-core 2.21.6 with the collection release the runs pin
(`community.general` 12.5.0) on a Rocky 10 SELinux host. Three differences,
all still present on current `main` before the fix:

1. A successful seport task registered only `changed`/`failed`. Real
   `seport.py` builds `result = {"ports", "proto", "setype", "state"}` and
   calls `exit_json(changed=..., **result)`, so its registered result (and
   any later `debug:`/`when:` reading `.ports`) carries all four echoes.
2. `local:` was ignored. Real passes it to
   `seobject.get_all_by_type(locallist=local)`, so `ports: 22,
   setype: ssh_port_t, local: true` is **changed** (this host has no local
   modification of 22) while the same task with `local: false` is ok
   (`semanage port -l`'s shipped `ssh_port_t tcp 22` entry).
3. The changed verdict used range containment. 12.5.0's
   `semanage_port_add`/`_del` compare the requested text VERBATIM
   (`if port in ports_by_type`), so `ports: 20-30, setype:
   reserved_port_t` is changed against that type's own `1-511` entry, and a
   non-numeric `ports:` entry is never parsed for `state: absent` (ok) and
   only parsed on `state: present`'s write path (a `--check` run reports
   changed instead of the `int()` ValueError). The plugin had been written
   against a newer upstream (`_port_is_covered`, 13.x), which the pinned
   release does not have.

**Fixture.** `task.yml` is the round's task shape (a happy-path seport task
with `register:`, plus the `local: true` and range spellings above and a
`debug:` dump of each result). It cannot run in-process: both halves need a
target where `import selinux` and `import seobject` succeed *and* SELinux is
enabled, which this suite's host has neither of (here real ansible fails
both tasks with the same `policycoreutils-python` import message krikri
prints, so a corpus transcript would pin the gate and never the module
body). It is therefore live-only (`live/cases.txt`), and the shapes are
pinned in-process by `test/unit/seport_check_mode_test.cr` against a fake
`semanage`/`getenforce`.

Live evidence (Rocky 10 microVM, check mode, `--diff`, ansible-core 2.21.6
+ community.general 12.5.0), before the fix:

    TASK [seport local true builtin port] ***
    -changed: [target]                      (real)
    +ok: [target]                           (krikri, `local:` ignored)

    TASK [dump seport local true] ***
    "kpg_local": {
    -    "changed": true, "failed": false, "ports": ["22"],
    -    "proto": "tcp", "setype": "ssh_port_t", "state": "present"
    +    "changed": false, "failed": false

    TASK [seport range covered by type] ***
    -changed: [target]                      (real: "20-30" is not the 1-511 entry)
    +ok: [target]

    TASK [seport absent junk port] ***
    -ok: [target]                           (real: text comparison only)
    +fatal: ... "ValueError: invalid literal for int() with base 10: 'ysvdyc'\n"

After the fix the same playbook is byte-identical (`0 divergent`, check mode
*and* a real-mode replay), including real's `ValueError: Port tcp/22 is
defined in policy, cannot be deleted\n` on a policy-defined delete, which
the plugin used to prefix with its own "Failed to remove port ..." text.
