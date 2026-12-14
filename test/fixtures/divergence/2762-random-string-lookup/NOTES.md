# #2762 - community.general.random_string renders null and its bare name resolves

- Issue: https://github.com/weirdbricks/krikri/issues/2762

**What diverged.** ansible's lookup loader resolves a BARE lookup name through
ansible.builtin's own lookups plus the `ansible_builtin_runtime.yml` lookup
redirect table only; it does not search every installed collection. Neither
`random_string` nor `merge_variables` has a redirect entry, so both fail in
real with `The lookup plugin 'random_string' was not found.` even with
community.general installed (`dig`/`onepassword` resolve because they do have
one). krikri stripped the `community.general.` prefix and ran its own arm for
the bare name, and the krikri-jinja engine had no arm at all, so the FQCN
rendered null there.

**Fixture.** Three debug tasks over an implicit localhost using the pinned
community.general 12.5.0 plugin shipped in `envcoll/` (`env.txt` puts it on
`ANSIBLE_COLLECTIONS_PATH`): the FQCN with keyword options, the FQCN with a
positional term (12.5.0 has no positional-term check, so real ignores it and
uses the default length 8), and the bare name, which must fail. `override_all`
pins the generated characters so the transcript compares exactly.
`expected.out` is real ansible-core 2.21.6, captured with
`PYTHONWARNINGS=ignore` (this box's ansible import chain prints an unrelated
CryptographyDeprecationWarning on stderr).
