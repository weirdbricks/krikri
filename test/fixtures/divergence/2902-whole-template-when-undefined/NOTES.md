# #2902 - `when: '{{ undefined_name }}'` reports `'undefined'` is undefined

- Issue: https://github.com/weirdbricks/krikri/issues/2902
- Class: structured output (the error message names the wrong variable)

**What diverged.** A `when:` clause that is one whole `{{ }}` span holding a
name nothing defines ran the failing task with

    Error while evaluating conditional: 'undefined' is undefined

where ansible-core names the variable the playbook actually wrote:

    Error while evaluating conditional: 'nope' is undefined

Same exit code and identical Origin/caused-by chain - only the blamed name
(and therefore the byte count) differed.

**Why.** Real renders a whole-template conditional as a TEMPLATE under its
strict undefined environment, so the miss raises naming that name. krikri's
lenient span render instead hands back its internal `"undefined"` sentinel
string, and the expression evaluation that follows read that sentinel as a
variable literally called `undefined`. The when: path now re-probes the
span's inner expression strictly once the lenient render produced the
sentinel and reports the miss the strict render names; a span that merely
renders to the text `undefined` (a defined value, `default('undefined')`)
leaves the probe silent and keeps the re-evaluation real performs on the
rendered string.
