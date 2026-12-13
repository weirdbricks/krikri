# #1989 - pierky.arouteserver: the deferred `when:` failure block is missing

- Issue: https://github.com/weirdbricks/krikri/issues/1989
- Role: `pierky.arouteserver` (rocky, round `logs___1795896306`)
- Class: output gap - a missing `[ERROR]: A 'when' expression failed` block
  on stderr

**What diverged.** The role's first task gates a `fail:` on
`when: hostvars[item[0]][item[1]] is not defined` and loops over
`groups['arouteserver_managed_routeservers']`, a group the test inventory
does not define. Both engines fail the task with the loop source's dict
miss, but real ansible ALSO prints the conditional's own failure: its
`_execute` re-evaluates the `when:` once with `item` unbound, that
evaluation raises, and because the loop-source error is already saved it
displays the conditional error and then re-raises the loop error
(`task_executor.py`). `item` is read as a SUBSCRIPT KEY there, which
ansible consumes strictly, so the definedness test's usual tolerance does
not apply:

```text
[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined
```

krikri printed only the loop error. Its skip heuristic treated any
item-rooted raise inside a conditional whose text carries `is defined` /
`default(` as a skip candidate, so the raise was swallowed; and its
`is defined`-family handling never raised for an unset subscript key at
all (only for a miss on a defined container).

**Fix.** A subscript key that is itself an unset name now raises the plain
root wording (`'item' is undefined`) from the defined-test path, matching
2.21.6 (live-verified on this case and on `hostvars[undef_key] is not
defined`). The loop-execution probe then treats any raising conditional as
non-skippable, so the deferred block is displayed ahead of the loop error
exactly as real does.

**Fixture.** The role's first task kept verbatim (its whole `tasks/main.yml`
plus `defaults/main.yml`); the run never gets past that task.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
