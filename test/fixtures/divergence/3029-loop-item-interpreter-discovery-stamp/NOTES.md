# #3029 - looped failing task stamps discovered_interpreter_python on every item

- Issue: https://github.com/weirdbricks/krikri/issues/3029
- Class: output gap - a looped failing task stamps the interpreter-discovery
  fact on EVERY item where real stamps only the first

## What diverged

Real ansible shares the worker's task_vars across a loop's items: 2.21's
`TaskContext.start_loop` shallow-copies `_base_task_vars` per item ("isolate
changes to task vars between loop items" - the top-level keys isolate, the
nested `ansible_facts` dict stays shared), and the action plugin's
interpreter-discovery write (`action/__init__.py`'s `_configure_module`:
`task_vars['ansible_facts'][discovered_key] = self._discovered_interpreter`)
lands in that shared dict at discovery time. So the FIRST item of a looped
failing task carries `ansible_facts.discovered_interpreter_python` plus the
discovery warning, and every later item's `_get_shebang` gate
(`discovered_interpreter_python` absent from `task_vars['ansible_facts']` is
what raises `InterpreterDiscoveryRequiredError`) is already satisfied: plain
result, no fact, no warning.

Krikri computed each item's stamp against a per-item vars context that never
saw the earlier items' write - and since the items FAIL, discovery never
persists (#2684) so the done-flag never sets either - so EVERY item
re-stamped. Same for the module-failure shape and the module-argspec-failure
shape (#3027), on both the one-at-a-time and the batched loop paths.

Delegated loops re-stamp per item in real too (the gate reads the
per-iteration rebuilt `ansible_delegated_vars` namespace) - live-verified, and
krikri already matched there.

## Root cause

Both loop execution paths (`execute_looped_task`'s sequential branch and
`execute_looped_task_batched`) gave every item its own view of the task-vars
`ansible_facts` namespace, with nothing emulating the action plugin's
shared-dict discovery write. The paths now hand every item ONE shared
`ansible_facts` namespace (a copy of the base context's facts dict, never the
per-host cached one - a failed task's discovery must not persist into that,
#2684) for the duration of the pass, and `next_interpreter_discovery_stamp`
writes `discovered_interpreter_python` into it exactly where
`_configure_module` writes task_vars - only for a non-delegated run, matching
real's gate source. The existing `_get_shebang`-shaped gate then prints every
later item plain. Covers the deferred argspec-violation stamps of both batch
paths too (they walk the same `next_interpreter_discovery_stamp` in task/item
position).

## Fixture

The audit's repro verbatim (implicit-localhost-free like 3027: the harness
runs `-i localhost,`, which is where real discovers at all): a failing
`command: /nonexistent/x` over `loop: [a, b]`, then a looped module-argspec
rejection (`command: {chdir: /tmp}` - no _raw_params/cmd/argv) over
`loop: [a, b]` with its registered aggregate dumped - so the per-item result
shape, the stamp placement inside `results` and the fact that the failed items
persist nothing across tasks (#2684: the second loop re-discovers on ITS first
item) are all pinned. `expected.out` is real ansible-playbook 2.21.6's
transcript, captured through `bin/krikri-capture-case`, never krikri's output.
