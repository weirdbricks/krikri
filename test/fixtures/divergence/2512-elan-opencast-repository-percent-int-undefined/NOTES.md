# #2512 - elan.opencast_repository: an undefined variable inside a `%` expression reported as an operand TypeError

- Issue: https://github.com/weirdbricks/krikri/issues/2512
- Role: `elan.opencast_opensearch` 1.0.0 (via its `elan.opencast_repository`
  1.0.0 dependency, rocky), round round29948749
- Class: output gap - the task fails either way, but with a different error.

## What diverged

`roles/elan.opencast_repository/tasks/rhel.yml:12`:

```yaml
    repository_version: '{{ "%02d" % (opencast_version_major | int) }}'
```

`opencast_version_major` is defined nowhere in the role, and the task's
`baseurl` reads `repository_version`. ansible-playbook names the missing
variable - the innermost `<<< caused by >>>` link is
`'opencast_version_major' is undefined` - while krikri reported Python's
operand TypeError instead: "Error rendering template: unsupported operand
type(s) for %: 'str' and 'int'".

## Why

The `%` operator is the hand-rolled evaluator's `combine_mult_div`, which
first delegates the whole expression to krikri-jinja. The engine does
exactly what real Jinja2 does: its `int` filter raises the undefined error
for an `Undefined` input rather than answering the filter's `default=0`
(Jinja2's `do_int` only traps TypeError/ValueError, and `int(Undefined)`
raises UndefinedError), so the engine failed on the undefined read. The
`rescue` around that delegation then treated every engine failure as an
engine-capability gap and re-evaluated the expression on the lenient path,
which resolves a missing reference to nil - `int(None)` answered 0, and
`'%02d' % 0` failed inside the hand-rolled `%`, which only implements
numeric modulo.

An undefined read is real ansible's hard task failure, not a capability
gap, so the delegation now re-raises the engine's `ErrorKind::Undefined`
as this evaluator's own `UndefinedVariableError`. That is the error type
the task-arg finalization machinery already knows how to word, so it
produces ansible's four-link chain and points the innermost Origin at the
variable's own definition.

## Case

`playbook.yml` runs the role, pinning the two facts the role's entry tasks
branch on (`ansible_os_family: RedHat`, `ansible_architecture: x86_64`)
with `gather_facts: false`, so `tasks/rhel.yml` - the real failing file -
is the one that runs. The repository task fails at arg finalization before
any host state is touched. Only the role's `tasks/`, `defaults/main.yml`
and `meta/main.yml` are shipped.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
