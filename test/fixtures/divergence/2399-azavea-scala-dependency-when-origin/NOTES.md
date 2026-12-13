# #2399 - azavea.scala: a dependency `when:` that cannot compile took the task's own clause with it

- Issue: https://github.com/weirdbricks/krikri/issues/2399
- Role: `azavea.scala` (rocky), round `logs___1796538363`
- Evidence: `logs___1796538363/azavea_scala/compare_cold.diff`
- Class: output gap (wrong Origin, plus an extra INJECT_FACTS_AS_VARS block)

## What diverged

`meta/main.yml` gates both of its `azavea.java` dependencies on

```yaml
  - { role: "azavea.java",
      when:
        "{{ ansible_distribution_version | version_compare('16.04','<') }}" }
```

and ansible-core 2.21.6 has no `version_compare` FILTER, so the first task of
the dependency fails with "Syntax error in template: No filter named
'version_compare'." in both engines. Where they differ:

- The chain's caused-by Origin. Real names the entry that WROTE the clause,
  `meta/main.yml:17:9`; krikri named `azavea.java/tasks/openjdk.yml:4:9`, the
  task's own `when:` line. A role-level `when:` is merged onto every task the
  role expands to, so the failing clause exists nowhere in the task's own file
  and krikri's locator fell back to whichever `when:` that file does carry.
- krikri then printed an INJECT_FACTS_AS_VARS block Origin'd at
  `meta/main.yml:17:9` that real never prints. jinja2 resolves filter names
  while COMPILING the template, so the clause's `ansible_distribution_version`
  is never read - krikri's render read the fact lazily (reaching the filter
  after) and deprecated it on the way to the failure.

The second half is the shared root cause: the "does this clause compile at
all" gate existed only on the short-circuit pre-pass, so a read made by the
doomed render itself still printed. It is now one gate on the when-site every
consequence of a clause routes through, applied PER CLAUSE - which also means a
role entry's `when:` and the task's own `when:` are evaluated as the two
separate conditionals real treats them as, so the compiling first clause keeps
the block real prints for it.

## Case

`playbook.yml` runs the round's `roles: [azavea.scala]` (become dropped: no
module ever runs), with both roles copied verbatim under `roles/`. The gate
fails before any module executes, so the run is a pure output comparison and
touches nothing on the host. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
