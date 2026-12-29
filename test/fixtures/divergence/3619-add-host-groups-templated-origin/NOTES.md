# #3619 - add_host templated groups Origin pointed at the task arg

- Issue: https://github.com/weirdbricks/krikri/issues/3619
- Class: error text / Origin lineage for action-plugin argument failures

**What diverged.** `add_host: {groups: "{{ var }}"}` with a non-list value
reported the caused-by Origin at the `groups:` task arg. Real 2.21.6 keeps
the YAML source tag through pure variable-access chains and points the Origin
at the variable definition (play var, nested mapping leaf, task var, mapping
first entry, or `-e` value). A derived expression (`| int`) or literal still
points at the task arg.

**Fixture.** Minimal localhost add_host failures with ignore_errors, covering
play var, nested chain, task var, mapping, CLI extra var, filtered expression,
and literal groups. `flags.txt` supplies the `-e` scalar for the extra-var case.
