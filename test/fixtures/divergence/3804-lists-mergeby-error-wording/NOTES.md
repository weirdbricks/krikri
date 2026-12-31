# 3804 - lists_mergeby's missing-merge-key wording diverges from upstream

- Issue: https://github.com/weirdbricks/krikri/issues/3804
- Class: filter behavior (split from the #3674 audit sweep, no role;
  sibling of the same family's #3803 alias registration and #3805
  kwarg handling, which are separate root causes in separate lanes)

## What diverged

Calling `community.general.lists_mergeby` with no merge-key argument
(the piped list alone is the filter's only term) gave krikri's own
wording instead of upstream's:

- real ansible: `The filter plugin 'community.general.lists_mergeby'
  failed: At least one list and index are needed.`
- krikri:      `The filter plugin 'community.general.lists_mergeby'
  failed: lists_mergeby: missing merge key argument`

Upstream (`community.general` 11.4.10,
`plugins/filter/lists_mergeby.py`) raises
`AnsibleFilterError("At least one list and index are needed.")` when
`len(terms) < 2` - the check predates the collection's type-checking
utility and is identical across releases. krikri's two raise sites (the
hand-rolled evaluator's dispatch in `filters/filter_dispatch.cr` and
the ONE native krikri-jinja registration in `krikri_jinja_filters.cr`)
both invented their own message instead of carrying upstream's.

## Fixture

The issue's minimal playbook verbatim. `env.txt` points
`ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree - community.general
is not installed on this box, so both engines resolve the filter name from
the vendored pinned 11.4.10 release's `plugins/filter/lists_mergeby.py`
(self-contained: it imports only ansible-core and stdlib names). krikri
answers the filter natively and never executes that Python file, but the
recording must come from real ansible resolving the real plugin.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's
CryptographyDeprecationWarning capture noise); the tool's `exit_code.txt`
pins real's rc=2 for the failed task, which the replay asserts alongside
the transcript.