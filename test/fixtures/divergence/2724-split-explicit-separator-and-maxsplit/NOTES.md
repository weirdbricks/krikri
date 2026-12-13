# #2724 - split treated an explicit space as a whitespace run and ignored maxsplit

- Issue: https://github.com/weirdbricks/krikri/issues/2724
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`ansible.builtin.split` is Python's `str.split` (`partial(unicode_wrap,
str.split)`), so an explicit separator is literal and the second positional
argument is `maxsplit`. krikri instead collapsed an explicit `' '` separator
into the no-argument whitespace split (`'a  b'` lost its empty field, `' x'`
lost its leading one), ignored `maxsplit` and its keyword spelling, passed an
explicit `none` through as separator text, never raised Python's `empty
separator`, and stringified a non-string operand instead of raising str.split's
descriptor TypeError.

## Case

One playbook covers the task-argument shape (`debug`/`set_fact`) and the `.j2`
template shape (`template:`), with the two failures ignored so every shape
appears in the single real transcript.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2724-split-explicit-separator-and-maxsplit`,
never from krikri's own output.
