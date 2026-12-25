# #3376 - PythonPattern quantifier bounds vs CPython

- Issue: https://github.com/weirdbricks/krikri/issues/3376
- Module: `ansible.builtin.replace`
- Class: output gap (wrong error wording / crashes instead of Python's
  errors) and behaviour (valid `{,n}` look-behind wrongly accepted)

## What diverged

CPython's `re._parser` raises `OverflowError: the repetition number is
too large` for any `{m}` / `{m,n}` / `{,n}` bound >= MAXREPEAT
(4294967295); krikri let PCRE2's `number too big in {} quantifier`
(>65535) leak through, and crashed with `ArgumentError: Invalid Int32`
on bounds past Int32 inside a look-behind width computation. A
look-behind whose fixed width exceeds MAXCODE is `looks too much
behind` in `re._compiler`; krikri had no such check. The `{,n}` form
(min 0) was treated as no quantifier by the width walker, so
`(?<=a{,5})x` was wrongly accepted instead of
`look-behind requires fixed-width pattern`.

Bounds between 65536 and MAXREPEAT-1 are valid in Python but refused
by PCRE2; those keep surfacing through the PCRE2-error mapping as
`the repetition number is too large` (the closest Python wording -
the scan itself accepts them).

## Fixture

MAXREPEAT-bound patterns in each brace form, an over-wide look-behind,
the `{,n}` look-behind rejection, and a valid `{,n}` outside a
look-behind. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
