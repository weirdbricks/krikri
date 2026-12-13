# 2746 - the password lookup ignored chars=, encrypt= and seed=

- Issue: https://github.com/weirdbricks/krikri/issues/2746

## What diverged

`ansible.builtin.password` accepts `chars=`, `encrypt=`/`ident=` and `seed=`
besides `length=`. krikri parsed only `length=` and drew from a fixed
alphabet, so `chars=digits` still produced letters, `chars=x` was random,
`encrypt=sha256_crypt` returned the plaintext instead of the crypt hash, and
`seed=` had no effect. The plugin's stored-file format (`plaintext salt=...`
with bcrypt's `ident=`), its `,,` chars escape, the `chars` name expansion
(`ascii_letters`, `digits`, ...) and reading an empty/trailing-whitespace
file were missing too.

## What this case pins

Every deterministic shape: seeded generation (`seed=` makes CPython's
`random.Random` draw reproducible, so the same value ansible prints is
asserted), the `chars` forms and char-class names, the kwargs spellings, and
pre-salted checked-in password files for `sha256_crypt`/`sha512_crypt`/
`bcrypt`/plaintext plus the stored-ident mismatch failure. A bare lookup is
random and is not asserted anywhere.

The last two tasks exercise the hand-rolled evaluator's arm (a `command:`
argument rather than a `| to_json` template).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
