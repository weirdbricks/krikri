# #3979 - argument-binding validators omit CPython's Did you mean suffix

- Issue: https://github.com/weirdbricks/krikri/issues/3979
- Seen in: minimal localhost repro (no role)
- Class: error wording gap (CPython keyword suggestion)

**What diverged.** The Jinja filter/test argument-binding validators
reproduced CPython's call binding but emitted only
`got an unexpected keyword argument 'X'`, omitting CPython's
` Did you mean 'Y'?` suffix when a parameter name is close enough
(`issubset(a, b)` with `bb=` suggests `b`).

**Fix.** Added a shared CPython-compatible keyword-suggestion helper
(`Krikri::PythonKeywordSuggestion`) and used it at every argument-binding
validator.

**Fixture.** The issue's minimal playbook; `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
