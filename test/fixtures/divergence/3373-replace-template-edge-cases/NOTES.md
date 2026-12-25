# #3373 - replacement-template parser edge cases

- Issue: https://github.com/weirdbricks/krikri/issues/3373
- Module: `ansible.builtin.replace`
- Class: behaviour + output gap

## What diverged

Three leftovers in replace's port of Python's re replacement-template parser:

- The third digit was accepted into an octal escape without checking it was
  octal, so `\778` raised Crystal's `to_i(8)` error instead of Python's
  `invalid group reference 77` re.error.
- Group names were validated with an ASCII-only approximation instead of
  Python's `str.isidentifier()`, so a leading Unicode decimal digit like
  `\g<٢>` took the unknown-group crash path instead of the bad-character
  re.error.
- `getuntil` kept only the first character of a backslash escape token, so
  `\g<\u0301a>` reported the wrong name and position.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
