# #2753 - `together`/`nested` collapsed a non-list term to nothing

- Issue: https://github.com/weirdbricks/krikri/issues/2753
- Class: behaviour (an empty result where real iterates the term)

**What diverged.** Real passes each term straight to
`itertools.zip_longest`/`product`, so a string term IS a sequence (one
element per character): `query('together', 'x', 'y')` is `[['x', 'y']]`
and `query('nested', 'x')` is `[['x']]`. krikri's
`as_a? || []` treated every non-list term as an empty list, so both
came back `[]`.

**Why.** The engine's `together`/`nested` arms called `list(term)`,
which returns `[]` for a non-array, and the hand-rolled arms called
`lookup_array`, which does the same. Python iterates any iterable, so
the fix adds an iterable-term helper on both sides: a list yields its
elements, a string one element per character, a dict its keys, and a
non-iterable term (an int, None) raises real's
`'<type>' object is not iterable` instead of contributing nothing.

**Fixture.** The issue's string terms as task arguments and inside a
template, covering `together`, `nested` and the per-character
single-term shape (`nested('xy')`). `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
