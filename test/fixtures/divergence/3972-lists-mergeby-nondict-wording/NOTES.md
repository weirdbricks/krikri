# 3972 - lists_mergeby's non-dict element wording diverges from upstream

- Issue: https://github.com/weirdbricks/krikri/issues/3972
- Class: filter behavior (split from the audit sweep)

## What diverged

Merging lists containing a non-dict element produced krikri's invented
sentence instead of upstream's `AnsibleFilterError`:

- real ansible: `The filter plugin 'community.general.lists_mergeby'
  failed: Elements of list arguments for lists_mergeby must be
  dictionaries. 1 is <class 'int'>`
- krikri:      `The filter plugin 'community.general.lists_mergeby'
  failed: lists_mergeby: list item is not a dict: 1`

Upstream (`community.general`'s `plugins/filter/lists_mergeby.py`)
raises `AnsibleFilterError("Elements of list arguments for
lists_mergeby must be dictionaries. %s is %s" % (elem, type(elem)))`
in `list_mergeby`. krikri now renders the element with Python `str()` and
appends its Python type name, matching upstream.

## Fixture

The issue's minimal playbook verbatim. `env.txt` points
`ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree - community.general
is not installed on this box, so both engines resolve the filter name from
the vendored pinned release's `plugins/filter/lists_mergeby.py` (self-contained:
it imports only ansible-core and stdlib names). krikri answers the filter
natively and never executes that Python file, but the recording comes from
real ansible resolving the real plugin.
