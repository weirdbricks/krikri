# #3599 - malformed expressions not reported as syntax errors

- Issue: https://github.com/weirdbricks/krikri/issues/3599
- Tasks: `when:`, `loop:`, `assert` and `debug: var=` with expressions Jinja
  cannot parse, and bare tuples (`{{ a, b }}`)
- Class: tier 1 behaviour (a failed task succeeded, or the reverse)

**What diverged.** ansible compiles an expression before evaluating any of it.
krikri reported many malformed ones as an undefined variable or a false
condition, let `loop: "{{ [1 2] }}"` run, and rejected the bare tuples a
template print statement accepts.
