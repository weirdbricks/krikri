# 2162 - l3d.ntp: fact deprecation from a first_found lookup's params variable

- Issue: https://github.com/weirdbricks/krikri/issues/2162
- Role: `l3d.ntp` (rocky), round `round29935671`
- Evidence: `logs___1796138320/l3d_ntp/compare_cold.diff`

## What diverged

The round's PLAY RECAP area differs by one whole
`INJECT_FACTS_AS_VARS` block: real prints one Origin'd at the role's
`vars/main.yml:7:7`, the candidate

```yaml
ntp__vars:
  files:
    - "{{ ansible_os_family }}.yml"
```

## Why

The role resolves its OS vars file through
`file: "{{ lookup('first_found', ntp__vars) }}"`. A task argument is a strict
templating span, so the `ntp__vars` container reaches the lookup with every
nested `{{ }}` still in place, and the lookup plugin renders each candidate
(and `paths:`) entry itself. Real tags those leaves with the container's own
declarations, so the read of `ansible_os_family` warns at the list item that
spells it - never at the task argument that merely holds the lookup. krikri
rendered the same leaf with nothing registering which value it belonged to, so
the read had no placeable Origin and no block printed at all.

## Case

`playbook.yml` runs the role with its own `tasks/main.yml` (the one
`include_vars:` task that hit the bug) and its `vars/main.yml` verbatim; the
role's later package/service tasks are left out. `vars/Debian.yml`,
`vars/RedHat.yml` and `vars/Ubuntu.yml` hold the tiny dict the lookup resolves
to, so the case works on the common controller families. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
