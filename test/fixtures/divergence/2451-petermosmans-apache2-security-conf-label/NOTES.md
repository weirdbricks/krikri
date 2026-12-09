# #2451 - PeterMosmans.apache2 loses the skipped loop's item-label block

- Issue: https://github.com/weirdbricks/krikri/issues/2451
- Role: `PeterMosmans.apache2` (round round29944945, cold and warm, ubuntu)
- Class: output gap - one deprecation block krikri never printed

**What diverged.** `roles/PeterMosmans.apache2/tasks/main.yml`'s `Harden
Apache security configuration` loop runs inside a block whose `when:` is
false (`apache2_security` stays undefined, the role's own default), so the
whole block - the `stat` that registers `sec_conf` included - skips and
nothing but the per-item label ever renders those items. One default entry
is `value: "{{ ansible_fqdn }}"`, i.e. a template that reads a top-level
fact, and ansible keeps that tag on the value. Real therefore prints two
blocks where krikri printed one:

1. resolving the `with_items: "{{ apache2_security_conf }}"` source
   templates that member, Origin'd at the member's own value token - krikri
   already matched this one;
2. LABELING each skipped item - `_populate_item_label` resolves the loop
   variable's NAME as a bare, untagged template
   (`resolve_variable_expression`), and that render re-templates the tagged
   member - so the block carries the `While processing 'item':` headline
   over `Origin: <unknown>`. It lands between the first (untagged) and the
   second (tagged) item's `skipping:` lines. krikri dropped it.

**Fix.** Every label renderer already went through
`TaskExecutor#emit_loop_item_label_fact_deprecation` except the
skipped-block printer (`print_skipped_looped_task`). That helper now owns
the "does this item carry a tag at all" verdict that its three call sites
each duplicated (the same drift this message was fixed one call site at a
time for 80 issues), and the skipped-block printer passes the loop-source
render's fact-read probe in and asks it per item, after the item context is
aligned across `with_items`' one-level flatten - `flatten_with_aligned_item_tags`,
now the one place both the executed loop and this printer align through.
The message itself has one emitter again too:
`ResultDisplay.emit_top_level_fact_deprecation` builds both the placed and
the untagged (`While processing '<template>':` over `Origin: <unknown>`)
shape, so a call site cannot reach only one of them.

**Verified** byte-for-byte against ansible-core 2.21.6 on this playbook, on
the executed-loop and task-level-`when:` shapes the earlier fixes pinned
(unchanged), and on a skipped block with `loop_control.label` / `loop_var:`
(their blocks keep their own Origins). Also pinned by two specs in
`test/integration/inject_facts_deprecation_test.cr`, one of which requires
the untagged-item shape to stay silent, and by two unit tests in
`test/unit/result_display_warning_capture_test.cr` pinning each shape of the
shared emitter.
