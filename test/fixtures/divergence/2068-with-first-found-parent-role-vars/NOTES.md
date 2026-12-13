# #2068 - a dependency role's with_first_found: searches the parent role's vars/

- Issue: https://github.com/weirdbricks/krikri/issues/2068
- Role: `sbaerlocher.qemu-guest-agent` (rocky), round round29933541
- Class: output gap (the resolved loop item differs)

**What diverged.** `arillso.repositories` is a `meta/main.yml` dependency of
`sbaerlocher.qemu-guest-agent`, and both ship the identical "add OS specific
variables" task (`include_vars: '{{ loop_vars }}'` over `with_first_found:`
with `paths: ['vars']`). On Rocky there is no `vars/RedHat.yml` in the
dependency, so the fallback chain continues:

```
-ok: [testhost] => (item=<WORK>/roles/sbaerlocher.qemu-guest-agent/vars/RedHat.yml)
+ok: [testhost] => (item=<WORK>/roles/arillso.repositories/vars/defaults.yml)
```

**Why.** Real's `ansible_search_path` for a dependency role's task is the
whole role chain, current role first and nearest parent next -
`[arillso.repositories, sbaerlocher.qemu-guest-agent, arillso.repositories/tasks,
<playbook_dir>]` (probed live against ansible-core 2.21.6 with a 3-level
dependency chain) - and `DataLoader#path_dwim_relative_stack` probes every
entry, so the parent's `vars/RedHat.yml` beats the dependency's
`vars/defaults.yml`. krikri's `with_first_found:` resolution only ever
anchored at the CURRENT role's dirs, so it fell through to `defaults.yml`.
`ExpressionEvaluator#first_found_context_dirs` now walks
`role_parent_paths` too (nearest first, both `<parent>/<subdir>` and the
parent root), matching the chain order the task's own `ansible_search_path`
already reported.

**Fixture.** The failing task verbatim under a trimmed
`arillso.repositories` role (its `vars/defaults.yml` alone), with
`sbaerlocher.qemu-guest-agent` reduced to the `meta/main.yml` dependency and
the `vars/RedHat.yml` that wins. The play pins RedHat facts so the local
localhost replay walks the same fallback chain the round's Rocky host did,
and `gather_facts: false` keeps the transcript to the two task lines that
diverged.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
