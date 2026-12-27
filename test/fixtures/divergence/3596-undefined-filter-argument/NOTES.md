# #3596 - filter argument holding a nested undefined value

- Issue: https://github.com/weirdbricks/krikri/issues/3596
- Task: filter calls whose argument is a variable holding a list or dict
  with an undefined value inside
- Class: tier 1 behaviour (an undefined leaf must fail the task, or reach a
  later `default()` as undefined instead of the variable's own text)

**What diverged.** The lazy container member reached the filter as its raw
template text (or as the variable name), so filters answered a wrong value
instead of the undefined failure ansible reports. Tolerant filters still
pass an unread argument through, `l is defined` and `l | length` do not read
members, and `regex_replace` rejects a lazy container operand as unhashable.

**Fixture.** Localhost debug tasks over list/dict variables holding
`{{ nope }}`, plus literal strings, keyword arguments and tests.
