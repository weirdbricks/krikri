# #3615 - nested suboption validation, unsupported names and no_log masking

- Issue: https://github.com/weirdbricks/krikri/issues/3615
- Class: tier 1 behaviour (validation results and secret censoring)

Covers nested sub-option type/choices validation (which must beat a typo'd
top-level parameter), recursive Unsupported-parameters names/supported
context, recursive no_log value masking, and copy's action dropping
`content` before the module's no_log set is collected.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
