# #2935 - a raised controller-side action exception skips changed_when:

- Issue: https://github.com/weirdbricks/krikri/issues/2935
- Role: `boredomwontgetus.cmkclient` (ubuntu), round 29955616
- Modules: `ansible.builtin.copy`
- Class: output gap (fatal result shape)

**What diverged.** `copy:` with a controller-side `src:` the playbook never
shipped, plus `changed_when: False`, failed with real's

```
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Unexpected AnsibleActionFail error: Could not find or access '...' on the Ansible Controller."}
```

while krikri added `"changed_when_result": false` after `changed`.

**Why.** ansible's task executor evaluates `changed_when:`/`failed_when:` only
for a result the action handler RETURNED; it runs that evaluation after
`with UnifiedTaskResult.create_and_record(self._handler.run(...))`, and its own
comment there reads "FUTURE: exceptions raised anywhere here bypass
failed_when, `until` retries, intra-loop register/register-projections". copy's
missing src is an `AnsibleActionFail` raised on the controller, so it escapes
`_execute_internal` before the evaluation block and the fatal result carries
neither verdict. krikri routed its controller-side src-miss result through that
evaluation, which also let `failed_when: false` turn the failure into `ok`
(real still fails the play - live-verified vs 2.21.6).

The same rule now applies to every result krikri builds to mirror a raised
controller-side exception (copy/template/unarchive/script/assemble src misses,
action-plugin-level argument rejections, action-plugin crashes, add_host's
inventory raises, set_fact's invalid names, gather_facts' action-side
refusals): those results carry the private `_ansible_raised_action_exception`
marker and `apply_changed_failed_when` skips both clauses. RETURNED failed
results (group_by's missing key, raw's non-zero rc, include_vars' missing file,
debug's invalid option result) still get the verdict, exactly like real.

**Fixture.** The role's own failing task, adapted only to run against
localhost; `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
