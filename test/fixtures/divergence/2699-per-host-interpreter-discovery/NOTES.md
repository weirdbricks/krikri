# #2699 - interpreter discovery was cached per connection, so a second local host never warned

- Issue: https://github.com/weirdbricks/krikri/issues/2699
- Class: output gap - the per-host interpreter-discovery warning disappeared for
  every inventory host after the first on a shared connection

## What diverged

With no `ansible_python_interpreter` pinned, each host's first module contact
makes ansible discover a Python interpreter. Real caches the discovery in that
host's own `task_vars['ansible_facts']`, so a two-host play warns once for
EACH host. krikri's `@interpreter_discovery_done` was keyed by the connection
alone (`"local"`), so the first host's discovery marked the shared connection
done and the second host skipped discovery and its warning. Serially the
first inventory host always won; under the parallel fan-out the two fibers
raced on the unsynchronized set, so one run emitted both warnings and another
only one (whichever host finished discovery first) - the flaky
`--forks 1`-vs-default CLI test (#2699).

## Root cause

`interpreter_discovery_key` in
`src/krikri/task_executor/executor_facts_register.cr` returned a bare `"local"`
(or the ssh endpoint) for a non-delegated task. Discovery is cached per host,
not per connection, so the key now carries the inventory host name.

## Fixture

Two local-connected inventory hosts, interpreter deliberately unpinned, two
`command:` tasks, run with `--forks 1` so both engines visit hosts in inventory
order. Real warns for both hosts on the first task and never again on the
second; krikri before the fix warned only for `web1`.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
