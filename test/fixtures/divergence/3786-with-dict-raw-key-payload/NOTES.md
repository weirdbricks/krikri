# #3786 - with_dict result payload renders the mapping key; ansible keeps it raw

- Issue: https://github.com/weirdbricks/krikri/issues/3786
- Role: adipriyantobpn.repo-pgdg (ubuntu), round round29978333
- Class: tier 2 structured output - the per-item result payload's `item`
  field differs (check-mode phase of the round; the task itself is not
  check-mode-specific)

## What diverged (live-verified against ansible-core 2.21.6)

`with_dict: "{{ pgdg_repo }}"` over a mapping whose key is a template
(`"pgdg{{ pgdg_version|replace(old='.', new='') }}"`). Real ansible never
templates the mapping key in the RESULT PAYLOAD: the dict lookup
(`plugins/lookup/dict.py` -> `LookupBase._flatten_hash_to_list`) yields
`{'key': <raw key>, 'value': ...}`, and the result export serializes that
bound object as-is (`utr.loop_item = self._item`,
`ansible/_internal/_task.py`), so the payload's `item` field carries the raw
key text. The templar-mediated reads - the `(item=...)` label (which resolves
the loop variable through the engine) and the module args - DO see the
rendered form, so both representations coexist in one run. krikri rendered
loop items up front and used the rendered item everywhere, so its payload
leaked `"key": "pgdg94"` where real emits the raw `"pgdg{{ ... }}"`.

## Fix

Two representations, per the issue's design note: the rendered item stays
the bound item (label, module args, when:, no_log - unchanged), and the
loop-item render pass builds a PARALLEL payload-form item whose
mapping-key-derived key field keeps the raw text. Provenance is registered
where the items are constructed (`LoopResolver.with_dict`, the `dict2items`
filter, the `dict` lookup - `LoopItemKeys`, scoped to one loop pipeline so
marks never leak across tasks) and consulted by `loop_item_payload_form`;
the result-payload binding sites (registered per-item results, display
dumps, skip/unreachable entries - `process_looped_item`,
`execute_handler_loop`) carry the payload-form item. The include-task and
skip-printer paths still bind the rendered item (no regression; the issue's
shape is a regular task).

## Case

The issue thread's minimal repro (verified against ansible-core 2.21.6 in
the issue's first comment), adapted to the corpus's localhost inventory;
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.

The case's `env.txt` pins `PYTHONWARNINGS=ignore`: the recording box's
`cryptography` package emits a `CryptographyDeprecationWarning` (DSA) at
ansible's import time on every run, which is library noise unrelated to
the case's shape - with it suppressed the transcript is byte-identical to
the unsuppressed one minus that stderr line (verified: stdout identical,
rc identical).