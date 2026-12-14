# #2839 - a malformed `roles:` entry is RoleInclude.load's "Invalid role definition."

- Issue: https://github.com/weirdbricks/krikri/issues/2839
- Class: behaviour (playbook load, `roles:` entry parsing)

## What diverged

A `roles:` entry that is neither a string nor a mapping (`roles: [123]`) is
refused by real ansible-core 2.21.6 inside RoleInclude.load:

    [ERROR]: Invalid role definition.
    Origin: <playbook>:3:11
    ...excerpt + caret...
    (stderr, parser-error rc=4, no play banner)

krikri read every entry with `entry.as_h`, so Crystal's own cast exception
escaped through the per-play rescue, printed

    Warning: Failed to parse play 1: Cast from Int64 to Hash(K, V) failed
    Error parsing playbook:
      No valid plays found in playbook

on stdout (rc=4). Same for a bool, a list and a null entry.

Real's Origin block mirrors the offending VALUE's YAML tag:
- an int / list entry is tagged and points at its value token, with the
  excerpt-and-caret block;
- a bool carries no tag at all, so it renders `Origin: <unknown>` and the
  value's Python repr (`True` / `False`);
- a null entry is passed to the error as `None`, whose SourceContext is
  `None`, so real prints the `[ERROR]` line alone with no Origin block.

A mapping with no usable name (`roles: [{foo: bar}]`) takes the other
RoleDefinition._load_role_name path: real prints
`[ERROR]: role definitions must contain a role name` with the entry's Origin
on stderr and rc=1 (AnsibleError, not the parser-error 4 above). krikri
printed the generic "Failed to parse play" block and rc=4.

`playbook.yml` keeps one play per shape, but ansible loads every play before
running any and refuses the first bad entry it meets, so the recorded
transcript can only pin play 1's numeric entry (the issue's own repro). The
bool / list / null / mapping shapes and the valid string control are pinned
by `test/integration/roles_entry_invalid_test.cr`.

No module ever executes, so no task here can mutate the machine.
