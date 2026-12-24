# #3449 - strict block-tag scan ignored and/or short-circuiting

- Issue: https://github.com/weirdbricks/krikri/issues/3449
- Modules: `ansible.builtin.debug` (block-tag values only)
- Class: behaviour (strict-undefined scan false positive)

**What diverged.** `scan_block_tag_refs` collected every bare reference
in a `{% if %}` condition and raised on the first undefined root,
without asking whether Jinja would ever evaluate that operand.
`{% if falsy_var and missing_var %}`, `{% if defined_var or
missing_var %}`, `{% if missing_var is defined and alsomissing %}` and
the parenthesized/`not` spellings all failed krikri with
`'missing_var' is undefined` where real ansible-core 2.21.6 renders the
decided branch. The scan now computes the operands a statically
decided `and`/`or` level (a defined-test guard, a bare defined
variable's truthiness, `not` around either, parens unwrapped) never
reaches and skips references inside them; undecided operands scan
exactly as before, so a genuinely reached miss still fails.

**Fixture.** Five decided shapes only. `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
