# #2775 - import_playbook templates its path with -e extra vars

- Issue: https://github.com/weirdbricks/krikri/issues/2775

**What diverged.** Same root cause as the `vars:` case: real templates the
`import_playbook:` value against `variable_manager.get_vars()`, which
carries the `-e` extra vars. krikri ignored the value's template and
opened its literal text.

**Fixture.** `flags.txt` passes `-e which=child`; the entry names
`"{{ which }}.yml"`. `expected.out` is real ansible-core 2.21.6.
