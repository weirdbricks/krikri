# #2247 - Lusitaniae.prometheus-exporter-installer: the null loop item's dump

- Issue: https://github.com/weirdbricks/krikri/issues/2247
- Role: `Lusitaniae.prometheus-exporter-installer` (rocky host, round
  `logs___1796247513`)
- Class: output gap (per-item result dump)

**What diverged.** The role's defaults declare
`prometheus_exporter_install_plugins:` with only comment lines under it, so
the value is null and each `with_items:` over it iterates once with a null
item. The second "Download exporter releases." task then fails while
finalizing its args. ansible printed

```
failed: [testhost] (item=None) => {"ansible_loop_var": "item", "changed": false, "msg": ...}
```

while krikri added `"item": null` to the same dict (cold and warm alike).

**Why.** ansible's `UnifiedTaskResult.as_result_dict` exports a field only
when its value is not None, so a null loop item contributes no item key at
all - `ansible_loop_var` (a name string) still does. That is also why the
label reads `(item=None)`: `_ansible_item_label` is dropped the same way and
the callback falls back to the absent `item`. krikri merged the item
unconditionally at every loop-binding site; it now skips the item key for a
null item there (`ResultDisplay.merge_loop_item_bindings`, plus the
registered per-item shape in `append_loop_item_bindings`).

**Keeping the case runnable.** The playbook keeps the role's failing task
verbatim and only drops the fact gathering and the role's first
`is defined` copy of the task: the arg templating fails before `get_url`
runs, so nothing touches the host.
