# #3449 leftover - strict block-tag scan ignored literal deciders

- Issue: https://github.com/weirdbricks/krikri/issues/3449
- Modules: `ansible.builtin.debug` (block-tag values only)
- Class: behaviour (strict-undefined scan false positive)

**What diverged.** The landed #3449 short-circuit scan only proved a
deciding operand from a defined-test guard or a bare defined variable's
stored truthiness. A literal decider (`0 and missing`, `'' and missing`,
`[] and missing`, `{} and missing`, `none and missing`, `false and
missing`, `1 or missing`, `'x' or missing`) therefore still raised
`'missing_var' is undefined` under strict, where real ansible-core
2.21.6 renders the decided branch without evaluating the operand.
The scan now also proves literal operands (numbers, quoted strings,
true/false/none, and list/dict literals with no reference inside),
reading string literals from the unstripped condition at the same
offsets. A container literal holding a reference (`[missing]`) proves
nothing, so a genuinely reached miss still fails.

**Fixture.** Eight literal-decider shapes. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
