# #2809 - community.general.merge_variables ignored the merge strategies

- Issue: https://github.com/weirdbricks/krikri/issues/2809

**What diverged.** 12.5.0's merge_variables grew five options krikri accepted
but ignored, so every lookup resolved with the default strategies where real
either applies the chosen one or refuses the value. `set_options(direct=kwargs)`
validates the four choice options in DOCUMENTATION order (`override`,
`dict_merge`, `list_merge`, `type_conflict_merge`, `default_merge`) before the
plugin body runs, so an invalid value fails even with an empty term list:
`Invalid value 'bogus' for config '<option>' for
'ansible_collections.community.general.plugins.lookup.merge_variables' lookup
plugin.` plus the `Valid values are: ...` help text as the innermost stanza.
`list_transformations` is `type: list, elements: raw`, so a string is split on
commas, a container or number fails `ensure_type` (a single message that folds
the converter's own ValueError in: `Config 'list_transformations' ... from
'Direct' has an invalid value: Invalid value provided for 'list': ...`), and
the entries themselves are only built inside the per-term merge, after the
initial value's type check and before any variable is matched.

**The pipeline.** Real builds an ObjectMerger per term (a ShallowMerger when
`dict_merge=shallow`). A strategy is picked by type first (list always, dict
unless shallow), then by a type conflict, then by `default_merge`; every
strategy result then passes through `list_transformations` in declaration
order. Details the recording pins, all observable:

- `dict_merge=shallow` merges only the two top-level dicts; below them no dict
  strategy is registered, so a nested dict pair falls to `default_merge`.
  Nested lists still use the list strategy.
- `list_merge=merge` takes the index as key, recurses on each shared index and
  appends the rest; the index is appended to the shared path and never popped,
  so the second conflicting index reports `pa_b.0.1`.
- `type_conflict_merge=keep` and `default_merge=keep` replace nothing, so the
  override check sees equal values and stays silent even under the default
  `override=error` - the recording confirms no failure.
- `dedup`'s `keep` is validated when it first transforms a list, not when the
  option is parsed: a dict-only merge accepts `keep: bogus`.
- The seeding first match is never merged, so the transformations do not run
  on it (`[1, 1, 2]` stays as it is); an `initial_value` is transformed once
  another value is merged into it.

**Fixture.** Thirty-four debug tasks over an implicit localhost with the
pinned community.general 12.5.0 plugin shipped in `envcoll/` (`env.txt` puts it
on `ANSIBLE_COLLECTIONS_PATH`): each strategy and its invalid value, the
override/path oddities above, the transformation shapes (string, dict, chained,
nested, bad entry, bad `keep`, non-list value), the validation ordering against
an empty term list and an unmatched pattern, and the two combinations the
plugin's own documentation shows (`shallow` + `prepend` + `dedup`, and `deep` +
`merge` by index + `ignore` + `keep`/`replace`). `expected.out` is real
ansible-core 2.21.6, captured with `PYTHONWARNINGS=ignore` (this box's ansible
import chain prints an unrelated CryptographyDeprecationWarning on stderr).
