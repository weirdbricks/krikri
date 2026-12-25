# #3376 - PythonPattern brace-quantifier error positions and parse order

- Issue: https://github.com/weirdbricks/krikri/issues/3376
- Module: `ansible.builtin.replace`
- Class: output gap (wrong error positions/wording)

## What diverged

PCRE2 reports a repeated brace quantifier at its closing `}`, and the
translator read the char before that offset instead of normalizing to the
quantifier's own `{` token start, so `a{2}{3}` said `nothing to repeat at
position 6` where re says `multiple repeat at position 4`, and `{2}` said
position 2 where re says position 0. A reversed brace bound (`a{2,1}`) was
left to PCRE2's compile-time `numbers out of order` mapping, so inside a
look-behind the width validator returned `look-behind requires fixed-width
pattern` before re's parse-time `min repeat greater than max repeat`, and
the class-range validator's post-scan ordering could beat a reversed bound
that appears earlier in the pattern.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
