# #2576 - ansible.builtin.fail: falsy msg and container leaves

- Issue: https://github.com/weirdbricks/krikri/issues/2576
- Module: `ansible.builtin.fail` (kpg discovery, 8/217 divergent rows)
- Class: output gap (the result msg and the `[ERROR]` chain)

## What diverged

Two independent fail-action divergences against ansible-core 2.21.6, both
of which only show up once the result reaches real's UnifiedTaskResult:

1. **A Python-falsy `msg` is refilled.** real builds the failed result's
   captured ErrorSummary with `str(msg or 'Unknown error.')`
   (`_internal/_task.py`), and `_create_from_exception` then refills the
   still-falsy `msg` with that event's brief. So `msg: ""`, `msg:` (null),
   `msg: false`, `msg: 0`, `msg: 0.0`, `msg: []` and `msg: {}` all fail
   with `"msg": "Task failed: Action failed: Unknown error."` and the
   block `[ERROR]: Task failed: Action failed: Unknown error.` - never the
   native falsy value. krikri kept the native value (`{"msg": ""}`,
   `{"msg": null}`, `{"msg": 0}`, ...) and printed `Action failed.` /
   `Action failed: None`, which is 2.19.11's behavior (that is what the
   pre-existing `fail` comments and integration test had pinned). The
   refill applies only to a result that is still failed AFTER
   `failed_when:` - a `failed_when: false` task registers the original
   `{"msg": "", "failed": false}` with
   `failed_when_suppressed_exception`.
2. **A list/dict `msg` is templated leaf by leaf.** Ansible templates a
   container task arg element by element, and a whole-span
   `{{ expr }}` element keeps the expression's native type. krikri's
   generic substitution rendered the whole marked JSON as one template,
   so `msg: ["x", "{{ 1 + 1 }}", "{{ false }}", "pre {{ 'v' }} post"]`
   came out `["x", "2", "False", "pre v post"]` where real fails with
   `["x", 2, false, "pre v post"]` (the block's Python repr:
   `['x', 2, False, 'pre v post']`). A block-tag-only element renders to
   zero output nodes and is `None` (`[null]`), the same zero-node rule
   debug's msg already follows.

## What this case pins

Every falsy `msg` shape, one registered result (to pin the dump's
`changed/exception/failed/msg` shape), the `failed_when: false` result
that must NOT be refilled, templated list and mapping leaves (native
int/bool, mixed text, and the block-tag `None`), plus a multiline msg, a
msg with tab/newline/quote/non-ASCII text, and the absent-msg default.
