# #2236 - oatakan.rhn: inherited import `when:` read labeled at the child

- Issue: https://github.com/weirdbricks/krikri/issues/2236
- Role: `oatakan.rhn` v1.4.0 (ubuntu), round `round29937208`
- Evidence: `logs___1796226765/oatakan_rhn/compare_cold.diff`
- Class: output gap (extra, wrongly placed INJECT_FACTS_AS_VARS blocks)

## What diverged

`tasks/main.yml` gates both of its `import_tasks:` on the same `when:` list:

```yaml
- name: register
  ansible.builtin.import_tasks: register.yml
  when:
    - role_action == 'register'
    - ansible_distribution is defined
    - ansible_distribution == 'RedHat'
```

Every task the import brings in inherits those clauses as the front of its own
conditional list, and each clause is its own templating operation in real
ansible - so real prints one block per fact-reading clause, Origin'd at the
import line's own item (`tasks/main.yml:7:7` and `:8:7`), and never evaluates a
clause past the `False` one (`ansible_distribution == 'RedHat'` off a RedHat
host).

krikri printed two extra blocks instead:

- `tasks/register.yml:12:9` - the `when: not rhn_offline | bool` of the
  `include rhn subscription tasks` block. The block's chain is pre-evaluated
  once to decide whether the block runs at all, and the `is defined` clause's
  read is answered leniently (no render site), so the gap-filling scan labeled
  it at the block's own `when:` token - ahead of the first child's banner,
  where real never labels anything.
- `tasks/register.yml:22:9` - the `when: ansible_distribution_major_version|int
  < 8` of `include ntp tasks`. That task's own clause is past the inherited
  `False` one, so real never templates it; the same scan, run for the inherited
  `is defined` clause, fell back to whichever `when:` the task itself has and
  spent the block there.

Both are the same defect: a clause the task INHERITED (from an import line or
an enclosing block) has no text in the task's own file, so the scan that covers
the lenient `is defined` read fell back to the task's own `when:` position
rather than to the recorded position of the clause that wrote it.

## Case

`playbook.yml` runs the role as the round did, copied verbatim under `roles/`.
Off a RedHat host (`ansible_distribution == 'RedHat'` is the inherited `False`
clause) every task in the role skips, so the run is a pure output comparison
and touches nothing on the host. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6: exactly two blocks, at the import's own
clause items.
