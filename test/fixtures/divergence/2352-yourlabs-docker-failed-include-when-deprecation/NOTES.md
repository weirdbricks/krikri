# #2352 - yourlabs.docker: a failed include_role's own when: deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/2352
- Role: `yourlabs.docker` (ubuntu, round `logs___1796434681`)
- Class: missing output (a deprecation block real prints before an include's
  error text)

## What diverged

The role's `tasks/main.yml` resolves `yourlabs.aptrepo` through an
`include_role:` whose `when:` reads the injected top-level fact
`ansible_distribution`:

```yaml
- name: add docker repository (apt)
  when: ansible_distribution != 'CentOS'
  include_role:
    name: yourlabs.aptrepo
```

That role was not installed, so the include statement itself failed. Real
ansible-core 2.21.6 captured the fact read into the include task's result and
displayed it with that result, ahead of the `[ERROR]: The role ... was not
found` block. krikri held the read (right - a loading include's `included:`
line never shows a result's warnings, issue #1187) but then dropped it when
the include FAILED, so its output was 431 bytes short.

## Why

`evaluate_include_when_items` flushed a passing clause's held readings only
for a SKIPPED include and discarded them for a running one; nothing connected
them to the statement's own failure display points, where real does show them.

## What this case pins

The role's failing statement verbatim (its leading `file:`/`shell:` tasks are
trimmed - they mutate `/etc`), the deprecation block Origin'd at the `when:`
value, the `[ERROR]` role-resolution block, the fatal line and the recap.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
