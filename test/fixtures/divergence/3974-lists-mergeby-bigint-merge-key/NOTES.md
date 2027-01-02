# 3974 - lists_mergeby accepts a marked bigint merge key as a string

- Issue: https://github.com/weirdbricks/krikri/issues/3974
- Class: filter behavior (split from the audit sweep, no role)

## What diverged

Passing a Python int wider than Int64 (a marked bigint string on krikri's
JSON wire) as the merge key to `community.general.lists_mergeby`:

- real ansible: `First argument after the lists for
  community.general.lists_mergeby must be string.
  100000000000000000000 is <class 'int'>` (upstream
  `isinstance(index, str)` fails for a Python int).
- krikri: accepted the marked bigint digit string via `value.as_s?` and
  merged successfully.

`lists_mergeby_merge_key` now treats a marked bigint as the integer it
represents, matching `lists_mergeby_sequence?`; `combine_type_name`
reports it as `int` for the error wording.

## Fixture

The issue's minimal playbook verbatim. `env.txt` points
`ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree (the vendored
pinned 11.4.10 `plugins/filter/lists_mergeby.py`, shared with #3804), so
real ansible resolves the real plugin; krikri answers the filter natively.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6; `exit_code.txt` pins real's rc for the failed task.
