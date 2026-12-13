# #2567 - wait_for_connection argument conversions and action-check ordering

- Issue: https://github.com/weirdbricks/krikri/issues/2567
- Class: krikri `wait_for_connection` action plugin + the executor's
  pre-action argument gate

**Verified against real ansible-playbook 2.21.6** (capture tool above).

`ansible/plugins/action/wait_for_connection.py` converts its four numeric
args with Python's `int()` in this order - `connect_timeout`, `delay`,
`sleep`, `timeout` - before anything else, then returns `dict(skipped=True)`
under check mode, and only then reaches `ActionBase.run`, which refuses
async and finally rejects options outside `_VALID_ARGS`. The conversions run
over the task's YAML-typed values: an unquoted `timeout: 5` is a native int
(no-op), `timeout: 1.9` truncates to 1, `timeout: true` becomes 1, an
explicit null is `int(None)`'s TypeError, and a string must satisfy Python's
`int(str)` grammar (surrounding whitespace, sign, single underscores between
digits).

krikri's pre-action gate probed the param wire's *demoted text* with
Crystal's `to_i?`. Native YAML scalars ride that wire under a marker prefix,
so every ordinary unquoted `timeout: 5` looked unconvertible and the gate
bailed out of **all** action-level validation. The consequence: a typo'd or
hallucinated option beside a normal unquoted numeric arg was silently
accepted, while real fails `Invalid options for ...` - the kpg chaos
playbooks' `Typo`/`Hallucinate` mutations on `connect_timeout`/`delay`/
`sleep`/`timeout` are exactly this shape.

Fixed by converting through the same Python `int()` semantics the plugin now
uses (`Krikri.python_int_arg`), and by mirroring the action plugin's order:
conversion error, then check-mode skip, then the async refusal, then the
option rejection.

Also pinned here, all live-verified against 2.21.6:

- `timeout: 0` / any negative timeout: `do_until_success_or_timeout` never
  runs an attempt, its `raise TimedOutException(... error ...)` reads the
  never-assigned `error`, and the task fails with Python 3.13's
  `cannot access local variable 'error' where it is not associated with a
  value` (after `delay:` has already slept).
- `delay: <negative>`: `time.sleep` raises `sleep length must be non-negative`
  and real lets it escape.
- explicit `timeout:` (null): `int(None)`'s TypeError.
- async: `This action (ansible.builtin.wait_for_connection) does not support
  async.` - a check-mode run still skips instead (check mode returns before
  `ActionBase.run`).

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6, never from krikri.

Related fixes with no stable corpus case (their trigger is timing, not
transcript shape):

- `elapsed` used Crystal's `Time::Span#seconds` (the 0..59 minute
  component), so a 61-second `delay:` reported `elapsed: 1` where real
  reports `elapsed: 61`. Now `timedelta.seconds` (whole seconds after whole
  days), unit-tested in
  `test/unit/wait_for_connection_argument_conversion_test.cr`.
- the retry loop now sleeps the full `sleep:` after a failed probe before
  re-checking the deadline (real's `timeout: 1, sleep: 5` takes five
  seconds), instead of clamping the sleep to the remaining budget.
- a timeout failure's `[ERROR]` chain is `Task failed: Action failed: ...`
  (the action plugin catches `TimedOutException` and returns a failed
  action result), not `Module failed.`, and an unreachable ssh transport
  keeps real's `...: Failed to connect to the host via ssh: <stderr>`
  detail.

Known residuals (confirmed against 2.21.6, not fixable without changing the
generic param wire):

- a literal list whose members are all plain strings (`timeout: ["5"]`) is
  comma-joined by the parser indistinguishably from one string, so krikri
  converts it where real raises
  `int() argument must be ... not '_AnsibleTaggedList'`; a non-string list
  (`timeout: [1]`) is marked and does match, and `timeout: []` keeps the
  empty text (real names `_AnsibleTaggedList`).
- a literal dict (`timeout: {a: 1}`) stringifies to JSON text, so krikri
  reports int()'s ValueError for that text where real names
  `_AnsibleTaggedDict`.
- Python's int() also accepts any Unicode decimal digit and Unicode
  whitespace; krikri's conversion is ASCII-only, so
  `timeout: "١٢"` succeeds in real and fails here.
