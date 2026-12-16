# #2967 - a `{{ }}` conditional over untrusted data is refused

- Issue: https://github.com/weirdbricks/krikri/issues/2967
- Modules: `ansible.builtin.debug`
- Class: behaviour

**What diverged.** `when: "{{ us }}"` with `us: !unsafe "qv"` (and the same
over a registered result) rendered the string and evaluated it. Real evaluates
a whole-template conditional's string result only when it is trusted.

**Limits.** A `set_fact:` copy, a `lookup('vars', ...)` read and a `!unsafe`
loop item are still evaluated: krikri tracks no provenance through them.
For `d.x`/`l[0]` sources and for `failed_when:`/`until:`/`that:` over a
`!unsafe` variable the refusal matches but its last `Origin:` points at the
clause where real points at the declaration.
