# #2963 - `is` tests bind tighter than the operator around them

- Issue: https://github.com/weirdbricks/krikri/issues/2963
- Modules: `ansible.builtin.debug`
- Class: behaviour

**What diverged.** `'a' + 'b' is string`, `x in ['a'] is defined` and
`x == 'a' is string` tested the whole left side; Jinja binds the test to the
last operand only, so real fails the concatenation / membership on the bool.

**Fix.** Both hand-rolled evaluators detect a test that is itself an operand
and hand the expression to krikri-jinja.
