# #2939 - a stored else-less conditional consumed by a when filter

- Issue: https://github.com/weirdbricks/krikri/issues/2939
- Role: niall_byrne.ansible_role_osx_defaults
- Class: output gap (the bool filter's coercion deprecation)

**What diverged.** The role's `include_tasks` gates on
`when: Configure_ActivityMonitor|bool`, where the role var is
`"{{ ActivityMonitor_Enabled if ActivityMonitor_Enabled|default('') | length > 0 }}"`.
Real ansible hands the evaluating template's Undefined to `bool`, which warns
that the `bool` filter coerced invalid value Undefined (Undefined) to False
and skips the task. krikri first rendered the stored template text as a
whole-template storage read, so the #2916 storage refusal rejected it (and
before that, the text render turned the value into the empty string for the
warning).

**Why.** The chain-source strict probe in
`Krikri.raise_if_chain_source_value_undefined` re-renders a variable's own
stored template text only to detect a value bottoming out at a missing name.
Wrapping that render in `VarSubstitutor.with_stored_value_render` marks it as
a stored-value render, not a storage write, so the Undefined reaches the
consuming filter, which decides its own outcome.

The relaxation is limited to `UNDEFINED_CONSUMING_FILTERS`. Applied to every
first filter it let `mandatory`, `basename`, `split` or `combine` run over an
empty string where real fails the task.
