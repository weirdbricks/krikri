# #2695 - an unconvertible `port:` fails the task it reaches

- Issue: https://github.com/weirdbricks/krikri/issues/2695
- Confirmed against ansible-core 2.21.6

## What diverged

`port:` is declared `isa='int'`, so Base._get_validated_value runs
Python's Decimal() over it and refuses a fractional or non-numeric value
with `The value <repr> could not be converted to 'int'.`. Unlike
`gather_facts:`/`force_handlers:` this is not `always_post_validate` on the
play, so the play's value is inherited into each task and the conversion
failure is a per-task FAILED (rc=2), not a whole-run load refusal. A task
skipped by `when:` never validates it.

krikri refused a task-level `port:` as a conflicting action key instead
and a block-level one as an invalid Block attribute.

## Case

Local connection (the conversion is independent of the connection
plugin). Play-level `abc`, a skipped task with a fractional value, and a
block-level `"22.5"` whose child fails (ignored) while the next task still
runs. `expected.out` is real ansible-core 2.21.6's transcript, captured
with `bin/krikri-capture-case test/fixtures/divergence/2695-port-invalid`.
