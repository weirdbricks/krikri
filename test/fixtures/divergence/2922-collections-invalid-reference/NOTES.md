# #2922 - an invalid `collections:` reference warns but still runs

- Issue: https://github.com/weirdbricks/krikri/issues/2922
- Modules: `ansible.builtin.debug`
- Class: behaviour (stderr warning; exit code stays 0)

**What diverged.** Real resolves a bare task action through every collection
in the task's `collections:` scope, and a one-part entry produces the
malformed candidate `x.debug` that `AnsibleCollectionRef.from_fqcr` rejects
with `x.debug is not a valid collection reference`. The plugin loader turns
that ValueError into a `[WARNING]: Error loading plugin 'debug': ...` line and
still falls through to `ansible.legacy.debug`, so the task runs. krikri
silently skipped the unusable entry and printed no warning.

**Why.** The parser now walks the effective collection scope (appending
`ansible.legacy` the way `_ensure_default_collection` does) up to the first
collection that resolves the action, emitting real's warning for every
malformed candidate before it. `collections:` items are also type-checked at
load time (`Keyword 'collections' items must be of type 'str', not '<type>'.`,
rc=4) since the same keyword's scalar/list-of-string validation is what real
enforces before resolution.

**Fixture.** The reporter's own `collections: x` row, adapted only to run
against localhost; `expected.out` was captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`.
