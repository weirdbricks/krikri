# #2763 - community.general.merge_variables merges mixed types and its bare name resolves

- Issue: https://github.com/weirdbricks/krikri/issues/2763

**What diverged.** community.general's merge_variables verifies the type of
every value it merges (`_verify_and_get_type`): anything that is not a list or
a dict raises `Not supported type detected, variable must be a list or a
dict: '<value>'`, and a sequence that mixes the two raises `Unable to merge,
not all variables are of the same type`. The same check covers `initial_value`
when it is given, so `initial_value=0` fails even with no matching variable.
krikri merged whatever it found. Separately, the BARE name `merge_variables`
is not resolvable at all (ansible's lookup loader searches ansible.builtin plus
the `ansible_builtin_runtime.yml` redirect table, which has no entry for it),
while krikri stripped the prefix and ran its own arm.

**Fixture.** Five debug tasks over an implicit localhost with two dict-valued
vars, using the pinned community.general 12.5.0 plugin shipped in `envcoll/`
(`env.txt` puts it on `ANSIBLE_COLLECTIONS_PATH`): a successful FQCN merge, a
list `initial_value` mixed with dict variables (fatal), `initial_value=0`
(fatal), the bare name (not found), and no-match-without-initial-value, which
returns `[null]`. `expected.out` is real ansible-core 2.21.6, captured with
`PYTHONWARNINGS=ignore` (this box's ansible import chain prints an unrelated
CryptographyDeprecationWarning on stderr).
