# #2862 - first_found ignores wantlist and returns a JSON string under query()

- Issue: https://github.com/weirdbricks/krikri/issues/2862
- Class: wrong result shape from a lookup.

## What diverged

first_found's plugin returns a one-element list of the path it found, and
ansible's `_invoke_lookup` only comma-joins an all-string sequence for a plain
`lookup()`; `wantlist=True` and `query()` keep it a real list. krikri returned
the path string in every form, and `query()` then serialized that scalar as a
JSON string (`"[\"/path\"]"`). The jinja-engine arm also accepted only the
`{files:, paths:, skip:}` dict term, so the issue's plain-list term found
nothing and failed the task outright.

## What this fix reproduces

Both lookup arms accept every first_found term shape (dict, list, string) and
hand the found path back as the plugin's one-element list through the shared
lookup-sequence convention: `wantlist=True`/`query()` produce a list,
a plain `lookup()` comma-joins it to the bare path. The ABSOLUTE path in the
transcript is the case's scratch directory, normalized to `<WORK>`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
