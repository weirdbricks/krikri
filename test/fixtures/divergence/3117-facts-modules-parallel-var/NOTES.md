# 3117 - ansible_facts_parallel on the implicit gather

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action
- Class: tier-1 behaviour (failure shape)

## What diverged

An `ansible_facts_parallel: gedqpg` play var makes real fail the implicit
Gathering Facts task before any module runs: the action pops the var
ahead of the `parallel:` task arg and runs it through
`convert_bool.boolean()`, whose strict conversion raises the plain
TypeError "The value 'gedqpg' is not a valid boolean. Valid booleans
include: ..." - one collapsed `Task failed:` segment and the standard
fatal line. krikri ignored the var on the implicit path and gathered ok.

## Why

The gather_facts action's `parallel` resolution (`task_vars.pop(
'ansible_facts_parallel', self._task.args.pop('parallel', None))`) feeds
both the implicit and the explicit call, and its default is True for more
than one FACTS_MODULES entry. The fix reads the var on the implicit path
with the same strict conversion the explicit `parallel:` pre-check uses
(issue #760) and books the conversion failure the same way.

## Fixture

Minimal repro (implicit gather + a bad parallel var). `expected.out`
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`;
`exit_code.txt` records rc=2.
