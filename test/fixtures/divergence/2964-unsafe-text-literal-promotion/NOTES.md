# #2964 - an `!unsafe` string does not stop another variable with the same template from rendering

- Issue: https://github.com/weirdbricks/krikri/issues/2964
- Modules: `ansible.builtin.debug`
- Class: behaviour

**What diverged.** Rendering `lit` produced the same text as the `!unsafe`
scalar in `uns`, which promoted that text to tainted execution output, so
`cfg`'s own `{{ quote_var }}` template printed raw everywhere afterwards.

**Fix.** An output the expression spells as a literal is not promoted.
