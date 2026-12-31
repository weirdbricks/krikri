# #3807 - subelements validates the field argument before the obj type

- Issue: https://github.com/weirdbricks/krikri/issues/3807

**What diverged.** `{{ 'x' | subelements(5) }}` failed with
`subelements must be a list or a string` (the field-spec refusal). Real
ansible-core 2.21.6 validates the obj type first and reports
`obj must be a list of dicts or a nested dict`. Both refusals exist in the
real filter body; only their order differed.

**Fix.** The filter's obj-type case runs before `subelements_fields`,
matching the real order (the missing-positional-argument check stays first,
as Python's signature check precedes the body).

**Fixture.** The issue's minimal playbook; the failing task aborts the play.