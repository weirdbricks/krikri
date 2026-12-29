# #3614 - looped assert failure registers evaluated_to before assertion

- Issue: https://github.com/weirdbricks/krikri/issues/3614

A looped per-item result strips the private _ansible_key_order marker
before ResultShape's restack, so the tail kept the action plugin's
assertion-before-evaluated_to insertion order. The action result now
inserts evaluated_to first, matching real's per-item key order while the
solo result keeps the same order.
