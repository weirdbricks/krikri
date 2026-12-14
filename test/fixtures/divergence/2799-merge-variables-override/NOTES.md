# #2799 - community.general.merge_variables ignored the override semantics

- Issue: https://github.com/weirdbricks/krikri/issues/2799

**What diverged.** merge_variables' `override` option (default `error`) decides
what happens when two values define the same key. In 12.5.0's
`ObjectMerger.before_override`, a key counts as an override when the two
values have unrelated types (`not isinstance(old, type(new)) and not
isinstance(new, type(old))`) or when both are scalars with different values;
`error` raises `The key '<key>' with value '<old>' will be overwritten with
value '<new>' from '<path>'`, `warn` prints that text as a
`[WARNING]:` line, and `ignore` says nothing. The merge itself is unaffected:
nested dict keys are where the check bites, a dict replaced by a merged dict
is not an override, and lists concatenate (default `list_merge=append`)
without any override check. krikri merged every overlapping key silently,
returning `{"k": 2}` for the issue's repro where real fails the task.

Two details of the real implementation are pinned deliberately. The path
threaded through the merge is appended to and never popped, so a second
conflicting sibling reports the first sibling's key as well (`f_b.k.s`), and
the plugin's `override` option is declared with `choices: [error, warn,
ignore]`, so `override=keep` or `override=overwrite` (the values the issue
assumed) fail in ansible-core's config manager before the plugin runs. The
issue's mention of a `keep`/`overwrite` distinction does not match 12.5.0;
`keep`/`replace` exist on the `dict_merge`/`list_merge` options instead,
which this reimplementation still does not model.

**Fixture.** Seven debug tasks over an implicit localhost with the pinned
community.general 12.5.0 plugin shipped in `envcoll/` (`env.txt` puts it on
`ANSIBLE_COLLECTIONS_PATH`): the issue's repro (fatal by default), the same
merge under `override=ignore` and `override=warn` (warn also adds the
`[WARNING]:` line on stderr), a nested-key conflict, overlapping lists
(concatenated, no conflict), and the invalid `override=keep`/`overwrite`
values. `expected.out` is real ansible-core 2.21.6, captured with
`PYTHONWARNINGS=ignore` (this box's ansible import chain prints an unrelated
CryptographyDeprecationWarning on stderr).
