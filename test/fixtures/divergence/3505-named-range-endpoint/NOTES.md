# #3505 - \N{NAME} class-range endpoints mis-validated

- Issue: https://github.com/weirdbricks/krikri/issues/3505
- Module: `ansible.builtin.replace`
- Class: behaviour (valid pattern rejected, and a wrong error for an invalid one)

## What diverged

`parse_class_item` had no `N` case, so `\N{NAME}` as a range endpoint fell
through to the generic escape arm and was read as the letter `N`:

```
 real 2.21.6:
 [a-\N{EM DASH}]      -> accepted (the range runs from 'a' to U+2014)
 [\N{EM DASH}-a]      -> fatal: bad character range \N-a at position 10
 krikri before:
 [a-\N{EM DASH}]      -> fatal: bad character range a-\N at position 1
 [\N{EM DASH}-a]      -> fatal: bad character range }-a at position 11
```

Real's error wording names the endpoint by its `\N` token alone, and its
position counts back from the end of the range token, so the name's own
characters are not part of the count. The fix resolves the name through
the same table the escape check already uses, and words the error the way
re does. (The issue text suggested the full `\N{NAME}` as the display; the
captured transcript shows re uses `\N`.)

## Fixture

A range closing on `\N{EM DASH}` that matches the file, and the two
reversed ranges that must still be rejected. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
