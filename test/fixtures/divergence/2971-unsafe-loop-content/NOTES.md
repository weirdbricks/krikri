# #2971 - `!unsafe` content is rendered when it passes through a loop

- Issue: https://github.com/weirdbricks/krikri/issues/2971
- Modules: `ansible.builtin.debug`, `ansible.builtin.include_tasks`, `ansible.builtin.set_fact`
- Class: behaviour (template injection)

**What diverged.** A `!unsafe` text was verbatim only under the key it was
declared below, so it rendered once it was bound to `item`, a `loop_var`, an
include's `vars:` or a task var. Conditionals followed a bare `{{ name }}`
value, registered output included. A `!unsafe` scalar written directly in a
loop keyword or `notify:` was evaluated as the loop's source.

**Limits.** The taint is text-keyed: an untagged value spelling the same text as
a `!unsafe` one renders only under a key that declared it untagged (#2918).

Text computed from untrusted data (`split`, a slice, a filter) and held in a
task, block or include `vars:` was rendered too, running module output on the
controller.
