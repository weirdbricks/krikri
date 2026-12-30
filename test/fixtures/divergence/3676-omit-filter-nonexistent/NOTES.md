# #3676 - krikri registers an omit filter ansible-core does not have

- Issue: https://github.com/weirdbricks/krikri/issues/3676

**What diverged.** ansible-core 2.21.6 has no `omit` filter, only the `omit`
magic variable, so `{{ {'a': 1, 'b': 2} | omit('a') }}` fails at template
compile time with `Syntax error in template: No filter named 'omit'.` krikri
registered an `omit` filter that silently dropped the named mapping keys.

**Fix.** Removed the `omit` filter registration; the `omit` global is kept.

**Fixture.** `expected.out` is real ansible-core 2.21.6, captured with
`bin/krikri-capture-case`.
