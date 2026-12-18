# #3027 - module-argspec failure on the first module task drops discovered_interpreter_python

- Issue: https://github.com/weirdbricks/krikri/issues/3027
- Class: output gap - a module-argspec failure never carries the
  discovered-interpreter fact real stamps on a first-module result

## What diverged

Real ansible validates a module's own arguments INSIDE the module binary, i.e.
after interpreter discovery has run for the connection (`module_common`'s
`_get_shebang` gates the payload build on it), so a required_one_of / mutually
exclusive / argument-spec rejection rides the exact same discovery stamp every
other first-module result carries: `ansible_facts.discovered_interpreter_python`
plus the discovery warning on the fatal JSON and the registered result, and -
discovery not persisting on a failure (#2684) - again on the next failing
module task. After a prior CLEAN module task (discovery persisted) the same
rejection is the plain `{"changed": false, "msg": ...}` shape.

krikri validates controller-side before the dispatch
(`ArgspecValidator`/`argspec_validation_result`) and returned the violation
without ever running `stamp_interpreter_discovery`, so every module-argspec
failure printed the plain shape.

## Root cause

The two `action_level_only: false` `argspec_validation_result` call sites
(`execute_task_once` and `prepare_batch_step` in
`src/krikri/task_executor/executor_run_loop.cr`) returned the violation result
bare. Both now stamp it through `stamp_interpreter_discovery`, whose
stamp-once/failure-doesn't-persist semantics decide the shape exactly as they
do for a dispatched module result. The batched call site defers the stamp to
the group's ordered result phase: batch-build computes the violation BEFORE the
group's earlier members have run, so a stamp decided there would fire even when
an earlier clean member has already persisted discovery.

## Fixture

The issue's repro verbatim (implicit-localhost-free: the harness runs
`-i localhost,`, which is where real discovers at all): a required_one_of
failure first, a mutually exclusive failure second (both re-stamp: the failed
first task persists nothing), a debug dump of the second registered result, a
clean `command: /bin/true` that persists discovery, and the same
required_one_of failure again - plain. `expected.out` is real
ansible-playbook 2.21.6's transcript, captured through `bin/krikri-capture-case`,
never krikri's output.
