# 2621 - firewalld_info's ignored-zone note order, and three result-shape gaps

- Issue: https://github.com/weirdbricks/krikri/issues/2621
- Playbooks: `000011-multi-firewalld_info-chaos.yml` and
  `000019-multi-firewalld_info-happy.yml` (krikri-playbook-generator round
  `kpg___1795622058`, classes `kpg:firewalld_info`, signatures
  `30acd238a278` / `c92c4bf5ac59`, previously filed as #1813 / #1814)
- Class: warning text ordering + registered result shape

## What the round saw

Both divergent rows carried ONE differing line, the module's ignored-zones
note:

```diff
-[WARNING]: Please note: zone:(gwzylc,kotoaj,mvlofi) have been ignored in the gathering process.
+[WARNING]: Please note: zone:(kotoaj,mvlofi,gwzylc) have been ignored in the gathering process.
```

`firewalld_info.py` builds that list with set algebra
(`list(set(specified_zones) - set(collected_zones))`, likewise
`collected_zones` from `list(set(specified_zones) & set(all_zones))`), so it
is CPython's set-table order. #1813 closed it as unmatchable on the evidence
that repeated real runs disagreed - true with a RANDOM hash secret, but the
benchmark harness exports `PYTHONHASHSEED=0` for both engines (see
`krikri-role-tester`'s cmd.cr), and then that order is stable and
reproducible.

The round's own transcripts prove the seed was pinned: CPython 3.13 with a
zeroed secret orders `{kotoaj, mvlofi, gwzylc}` as
`gwzylc, kotoaj, mvlofi` and `{lnzequ, sujcww}` as `sujcww, lnzequ` - exactly
what real printed in both rows. krikri kept the declared order, which is a
different one.

## Re-established on current main

Bytes differ from real in four places for this module, all fixed by this
case's commit:

1. **The ignored-zones / collected-zones order.** Under a pinned seed krikri
   now evaluates the module's own two expressions, so the note, the
   `undefined_zones` list and the `collected_zones` list (and, through it, the
   `firewalld_info.zones` key order) are byte-identical. With an unpinned seed
   krikri still keeps the declared order - see "Residual" below.
2. **Duplicates.** `zones: [public, public, internal]` collapses to
   `collected_zones: [public, internal]` in real (set semantics). krikri
   echoed the repeat.
3. **`warnings: []` on a run that ignored nothing.** `exit_json` pops the
   module's `warnings` kwarg and only re-adds the list when at least one
   warning was collected (`AnsibleModule._return_formatted`), so real
   registers NO `warnings` key. krikri registered an empty list - visible to
   `{{ result | to_json }}` (and to any later `result.warnings | length`).
4. **The `exit_json`-warnings deprecation's key order.** Real's
   `AnsibleModule.deprecate` entry is `msg, collection_name, version,
   deprecator`; krikri built `collection_name, deprecator, msg, version`
   (`mount.cr`'s copy of the same helper already had it right).

While re-establishing the failure paths, two more firewalld_info gaps were
fixed (pinned by `test/integration/firewalld_info_test.cr`, not by this
transcript):

5. **The missing-library message named the import, not the package.** Real's
   gate is `missing_required_lib('python-firewall')`; krikri printed
   `(firewall)`.
6. **The interpreter was always discovery's hit.** A task-level
   `ansible_python_interpreter` pin was ignored, so the gate, the probe and
   the `sys.executable` the message names were `/usr/bin/python3.13` where
   real (pinned to `/usr/bin/python3`) said `/usr/bin/python3`.

## Fixture

`playbook.yml` carries the round's two firewalld_info tasks (both named
`Firewalld_info #11.0` / `#19.0`: `active_zones: false` with three undefined
zones, and two undefined zones, with the `register:`/`ignore_errors:`/
`notify:` keywords), plus the register dumps and the set-algebra shapes the
round happened to miss (a duplicate zone, two defined zones, every zone,
`active_zones: true`). The round's `delegate_to: target2` /
`delegate_facts: true` keywords are dropped: a delegated task's result and
warning display order is a separate divergence (krikri prints the delegated
host's `ok:` line and the warning block in a different position), and this
case pins the module's own output.

No firewalld daemon is needed: `stub/` is a `dbus` + `firewall.client` +
`firewall.config` python package pair mimicking the D-Bus client the module
(and krikri's probe) calls - three real zones (`public`, `trusted`,
`internal`) with full settings, an active-zone map, and a `DBusException`
for an unknown zone. `pywrap` is the interpreter both engines run the module
under: it puts `stub/` on `PYTHONPATH` and execs `/usr/bin/python3`, so
real's module and krikri's probe import the same client. `inventory.ini`
pins it as `ansible_python_interpreter=./pywrap` - relative because the
corpus harness runs every engine from the case's own scratch copy, which
both engines resolve it against (a `{{ playbook_dir }}` form does NOT work
here: krikri leaves an inventory-level templated interpreter unrendered).
`env.txt` pins `PYTHONHASHSEED=0` (the order this case records is only
reproducible under it) and points `ANSIBLE_COLLECTIONS_PATH` at the pinned
ansible.posix install.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + ansible.posix 2.1.0.

## Residual

With a RANDOM hash secret (no `PYTHONHASHSEED`), two real runs disagree with
each other on that order - verified here: four unseeded runs of the same task
gave `[public, internal]`, `[internal, public]`, `[public, trusted]` and
`[trusted, public]`, while four seeded runs were byte-identical. krikri
covers that case by keeping the declared order (deduped), one of real's
possible outputs, and KNOWN_MISSING.md's firewalld_info entry now says so and
names this case plus the seed pin. The kpg generator does NOT export
`PYTHONHASHSEED`, so its own firewalld_info rows stay unfixable until it pins
the seed like the role-tester does.
