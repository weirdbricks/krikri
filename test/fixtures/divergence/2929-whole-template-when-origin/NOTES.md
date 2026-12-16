# #2929 - whole-template `when:` reports the tested value's defining origin

- Issue: https://github.com/weirdbricks/krikri/issues/2929
- Modules: `ansible.builtin.debug`
- Class: structured output (`Conditional result ... at '...'` lineage)

**What diverged.** A conditional spelled as one whole `{{ }}` template
(`when: "{{ n }}"`) with `n: 0` failed with the strict non-boolean wording,
but krikri labeled the error at the `when:` value token (`7:13`) while real
ansible-core labels the tested value's defining site (`4:8`, the `n: 0`
value token) in the `[ERROR]` line, the innermost caused-by node and the
`fatal:` message.

**Why.** Real templates a whole-span conditional before compiling the
rendered result as an expression, and a bare name keeps the value's data
lineage through that render. krikri's origin decoration matched only the
bare `when: n` operand shape, so the wrapper text missed every branch and
fell back to the clause token. Unwrapping the single whole-span template
before origin resolution lets the same bare-name (and pass-through filter)
branch run.

**Fixture.** The issue's own playbook; `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
