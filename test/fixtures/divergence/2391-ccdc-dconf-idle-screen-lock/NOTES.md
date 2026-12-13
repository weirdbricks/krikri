# ccdc.build_machine_desktop_environment: Disable idle screen lock

- issue: https://github.com/weirdbricks/krikri/issues/2391
- role: ccdc.build_machine_desktop_environment
- round dir: `logs___1796521117/ccdc_build_machine_desktop_environment`
- phase: check (`--check`)
- task: Disable idle screen lock, `roles/ccdc.build_machine_desktop_environment/
  tasks/Linux.yml:65` - a `community.general.dconf` loop over three
  screensaver/idle keys
- divergence: exit code (ansible 0, krikri 4), and the task's three results
  (`ok` for each item vs `skipping`, plus a fourth bare `skipping:` line)

## What diverged

krikri had no `community.general.dconf` plugin, so the loop was dropped as
"uses unimplemented plugin": every item reported `skipping:` and the run
ended on the engine limit (exit 4) where real Ansible ran the module and
answered per dconf's own database - `changed` for each unset key, `ok` once
the values are there (the round's check phase ran after the role's own real
run had already written them, hence `ok` there).

## Why the case is `changed` and not the round's `ok`

`expected.out` is captured with `HOME` pointed at the case's own scratch
tree (`bin/krikri-capture-case`), so every key reads back unset and real
Ansible reports the `changed` the module gives a first, converged-from-empty
run - the same three `changed` lines the round's cold phase recorded. The
replay gives krikri the same empty home, so the comparison is deterministic
instead of depending on whatever dconf state the machine running the suite
happens to carry.

The task YAML is the role's own; only `hosts:`/`connection:` were adapted to
run against localhost, and `gather_facts: false` drops the role's unrelated
fact gathering. `variants_are_equal`'s GVariant comparison (a bare `0`
matching a schemad uint32 key, `value: 0` vs `'false'` types) is pinned
in-process by `test/unit/dconf_plugin_test.cr`, which also covers the
`ok`-for-already-set case this recording cannot reach.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `inventory.ini` pins the interpreter on the
`[local]` host, which silences the discovery warning in both engines.
