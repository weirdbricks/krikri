# #2965 - a quoted `'{{ nope }}'` literal is not the unrendered member it spells

- Issue: https://github.com/weirdbricks/krikri/issues/2965
- Modules: `ansible.builtin.debug`
- Class: behaviour

**What diverged.** A literal `'{{ nope }}'` beside a read of a dict whose
member is `"{{ nope }}"` was taken for that unrendered member and failed with
`'nope' is undefined`.
