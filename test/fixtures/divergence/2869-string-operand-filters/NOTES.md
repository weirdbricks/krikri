# #2869 - wrong-type filesizeformat/dictsort/round report real's failure

- Issue: https://github.com/weirdbricks/krikri/issues/2869

`filesizeformat`, `dictsort` and `round` were registered only for their
natural operand type. A string operand of `filesizeformat` is valid in real
(Jinja's `do_filesizeformat` does `float(value)`), while a list operand of
`dictsort` and a string operand of `round` fail with real's plugin-level
error. krikri instead fell back to the hand-rolled chain and reported
`No filter named 'X'`.

The fix wraps each builtin: `filesizeformat` parses a float-convertible
string and formats it Jinja's way, while `dictsort`/`round` keep the builtin
for valid operands and raise the matching
`The filter plugin 'ansible.builtin.X' failed: ...` for the rest.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
