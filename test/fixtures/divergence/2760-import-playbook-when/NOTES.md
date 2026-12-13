# #2760 - import_playbook applies the entry's vars, tags and when: (when)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** real prepends the entry's `when:` onto every imported
top-level block AND onto the implicit Gathering Facts task. Five imported
plays cover the verified shapes: a literal `when: false` (Gathering Facts
skipped too - `skipped=2`), a defaulted falsy flag
(`feature_enabled | default(false)`), entry-true + child-task-false,
entry-false + child-task-true, and a plain entry-true play that runs.
krikri ran every task because the entry's `when:` was never applied.

**Fixture.** Each imported child lives under `sub/`; the gathering child
keeps the default `gather_facts`, the rest disable it to isolate the
task-level skip. `expected.out` is real ansible-core 2.21.6.
