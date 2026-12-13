# #2596 - include_tasks:/include_role: register: result shape under 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/2596
- Class: dynamic include task results (register:), looped aggregate

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

ansible-core 2.21 rebuilds every registered result from the
UnifiedTaskResult dataclass, whose `include_file`/`include_args` fields carry
no export metadata (`ansible/_internal/_task.py`). A successful dynamic
include therefore registers only `changed`/`failed`, where krikri still
emitted the 2.19-era `include`/`include_args` keys:

- non-looped include_tasks: `{changed: false, failed: false}`
- include_role: `{changed: false, failed: false}` (rendered include_args gone)
- looped include aggregate: `{changed, failed, msg, results}` with no
  top-level `skipped` key unless every item skipped (`skipped` exports only
  when true), and each `results[]` entry is just the loop bindings plus
  changed/failed
- a zero-item loop include aggregate carries BOTH `skip_reason` and the
  deprecated `skipped_reason` (the latter tagged with deprecate_value);
  template reads that consume it print the deprecation block in
  `expected.out`

