# #3504 - (?#...) comment text read as live pattern text

- Issue: https://github.com/weirdbricks/krikri/issues/3504
- Module: `ansible.builtin.replace`
- Class: behaviour (valid patterns rejected)

## What diverged

`scan_comment_group` already skipped a comment body, but the passes after
it did not: `split_alternation` split a look-behind body on a `|` inside
`(?#...)`, `regex_atom_width` could not measure a comment that opened the
body it was asked about, and `validate_class_ranges` read a `[` inside a
comment as the start of a class. Each rejected a pattern re accepts:

```
 real 2.21.6 and krikri-before:
 (?<=a(?#|x)|b)c  -> real: accepted      krikri: look-behind requires fixed-width pattern
 (?#[z-a])x       -> real: accepted      krikri: bad character range z-a at position 4
 (?#\))x          -> real: accepted      krikri: unbalanced parenthesis at position 5
```

The last one is the same class of bug: re's tokenizer reads a backslash
with the next character, so `\)` does not end a comment, but PCRE2 ends a
comment at the first `)`. The scan now blanks the comment body in the
PCRE2 text, so the comment never reaches PCRE2 as pattern text.

## Fixture

A look-behind, an escaped-paren comment and a range-looking comment that
all match (their replacements show in the file), plus the width mismatch
that must still be rejected. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
