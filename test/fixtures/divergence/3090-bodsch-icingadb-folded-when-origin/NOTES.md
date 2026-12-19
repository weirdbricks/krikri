# #3090 - bodsch.icingadb: a skipped block's folded when: list item Origin

- Issue: https://github.com/weirdbricks/krikri/issues/3090
- Role: `bodsch.icingadb` (rocky), round `round29961158`
- Evidence: `logs___1797669309/bodsch_icingadb/compare_cold.diff`
- Class: output gap (missing INJECT_FACTS_AS_VARS block)

## What diverged

`bodsch.icingadb`'s `tasks/prepare.yml` gates its `archlinux based` block on a
`when:` list whose item is a YAML plain scalar folded over two physical lines:

```yaml
  when:
    - ansible_os_family | lower == 'archlinux' or
      ansible_distribution | lower | replace(' ', '') == 'artixlinux'
```

Real ansible-core 2.21.6 evaluates that folded item on the skipped children
and reports the deprecation Origin at the item's own dash token (`:61:7`).
Krikri's skipped-block locator matched list items by their first physical line
only, so the folded clause matched no item, the Origin lookup returned nil,
and the whole block was dropped.

## Case

The failing block is kept with the same folded `when:` list and its child asks
`debug` instead of `ansible.builtin.package` (which needs an archlinux root
host; the divergence is the conditional's deprecation Origin only). The
role's remaining tasks mutate the machine and are left out. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
