# #3600 - a list/dict holding an undefined value fails an expression that never reads it

- Issue: https://github.com/weirdbricks/krikri/issues/3600
- Task: `{{ }}` expressions and `when:` conditions over a container whose
  members include an undefined value
- Class: tier 1 behaviour (a task real succeeds on failed, or real fails on
  succeeded)

**What diverged.** The hand-rolled `{{ }}` evaluator and conditional probes
eagerly rendered every container member, so `l == []`, `l[1] == 'b'`,
`d.k is defined`, `l[1] ~ 'x'`, `l[1:] == ['b']` and `l == l` all failed
with `'nope' is undefined` although the expression never read that member.
`when:` also failed `l == l`, `d == d`, `l and true` and `not d`, and
answered `l < []` true instead of false. The lazy containers now reach the
Jinja engine with the same deferred undefined members the conditional path
uses, and container truthiness/comparison follow Python semantics.

**Fixture.** Localhost debug tasks for the issue expressions and the
matching `when:` forms, including membership, identity equality, ordering,
truthiness, `not`, slices, tildes, `is defined` and a ternary.
