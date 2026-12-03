# 2273 - metno.chrony: assert's folded `that:` Origin pointed at the next task

- Issue: https://github.com/weirdbricks/krikri/issues/2273
- Role: `metno.chrony` 5.0.0 (ubuntu), round round29938203, krikri 0.9.3420 at
  commit 68514b5186b1.

## What diverged

The role's `tasks/main.yml` opens with a preflight `ansible.builtin.assert`
whose `that:` is ONE folded plain scalar spanning three lines (no `- ` list
items). Real ansible pins the INJECT_FACTS_AS_VARS block of that evaluation on
the scalar's first line at its first character (`main.yml:9:7`); krikri
reported `main.yml:13:3`, the `- name:` line of the FOLLOWING task.

`ResultDisplay.assert_that_position` locates a `that:` item by scanning the
task's source lines after the bare `that:` key. The scalar's continuation
lines are deeper than the key but start with neither `- ` nor a dedent, so the
scan skipped them; the next line it accepted was the following task's
`- name:` entry, and that line/column became the Origin. The same scan fed the
`Origin:` block, so only that one line differed (8 bytes across the two
blocks, cold and warm).

## Fix

The item scan now ends at the `that:` value's block instead of crossing into
whatever follows it, and a `that:` with no `- ` item anywhere is treated as
the single folded condition it is: item 0 is placed on the scalar's first line
at its first non-space column, which is where real's caret lands
(live-verified against 2.21.6). The undented list form (`that:` with its `- `
entries at the key's own column) still indexes its items.

## Case

The role's `tasks/main.yml` first 18 lines verbatim, except that the first
`that:` arm spells `ansible_os_family|length > 0 and
ansible_distribution|length > 0` instead of the role's ubuntu-version check,
so the recorded transcript does not depend on the replay machine's
distribution. The trigger (a folded, item-less `that:` reading gathered facts,
followed by a second task) and the surrounding lines are the role's own.
