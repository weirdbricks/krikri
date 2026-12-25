# #3307 - escaped quote in a conditional's string literal

- Issue: https://github.com/weirdbricks/krikri/issues/3307
- Class: output gap (missing INJECT_FACTS_AS_VARS deprecation warning)

## What diverged

`VarSubstitutor.top_level_keyword_index` closed a quoted string at the `"`
inside `"don\"t if false"` because it did not skip backslash escapes. It
therefore took the `if` inside the string as the conditional's delimiter,
could not select the real `else` arm (`ansible_os_family`), and missed the
fact's tag. Real Jinja treats the escaped quote as string content, selects
the else arm, stores the tagged fact, and warns again when `picked` is read.
The scanner now uses the same `quoted_run_end` walk as the other
quote-aware scanners, which keeps escaped quotes inside the literal.

## Case

`playbook.yml` stores the conditional in `picked` and reads it back.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
