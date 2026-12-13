# #2171 - RedHatOfficial.rhel7_stig's empty `when:` list item ran the task

- Issue: https://github.com/weirdbricks/krikri/issues/2171
- Role: `RedHatOfficial.rhel7_stig` 0.1.73 (rocky), round `round29935943`
- Class: behavioural - the task failed on real ansible and ran on krikri

**What diverged.** `tasks/main.yml`'s "Gather list of packages" task carries a
`when:` LIST whose last item is a bare empty string, a role-side typo:

```yaml
  when:
  - DISA_STIG_RHEL_07_021600 | bool
  ...
  - ansible_virtualization_type not in ["docker", "lxc", "openvz", "podman", "container"]
  - ''
```

ansible-core strips every conditional and rejects an empty one outright
(`_strip_conditional_handle_empty`), so the task failed with "Empty
conditional expressions are not allowed." and the run halted there. krikri
evaluated the empty clause as truthy, ran `package_facts:`, and continued into
the role's next tasks - `ok=20` in the recap against real's `ok=18`, plus the
`Get rules groups` task and its follow-on failures that real never reached.

**Fix.** `evaluate_when` rejects an empty (or whitespace-only) clause with
real's message before evaluating it, and re-checks after the render, because
real strips the all-template result too (`when: "{{ empty_var }}"` and a
`{# #}`-only clause render to nothing and fail the same way). The failure
prints real 2.21's three-record chain: the clause-label middle link plus this
detail as the third record, both pinned at the empty item's token, with the
`ALLOW_BROKEN_CONDITIONALS` hint.

**Fixture.** The role's failing task copied verbatim (only its tags list
dropped), plus the role defaults its clauses read and a trailing task that
proves the run halts. Since `when:` is evaluated before the module, the case
never executes `package_facts:` and needs no host. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6.
