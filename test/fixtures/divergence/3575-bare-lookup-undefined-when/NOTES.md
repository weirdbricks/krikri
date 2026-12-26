# #3575 - `when: lookup('env', nope)` skipped the task

- Issue: https://github.com/weirdbricks/krikri/issues/3575
- Task: a `lookup()`/`query()`/`q()` with an undefined name in its terms, as a
  `when:`, `failed_when:`, `changed_when:`, `until:` or `assert:` clause
- Class: tier 1 behaviour (silently skipped or passed instead of failing)

**What diverged.** A clause that was one call was rendered leniently, so the
lookup's failure became the text of the template, which is not `True`. Shapes
that only hid the undefined name inside the term (`'HOME' ~ nope`) or beside
the call also read as false, because the strict probe was off for any lookup.
A `{{ }}`-templated `when:` or `assert:` item left the run as an unhandled
exception.

**Fixture.** `pylk.py` is a lookup that returns its terms. The counters show a
`pipe` lookup in a passing clause runs once. `default()` and `is defined` over
such a lookup are #3576 and left out.
