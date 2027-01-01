# #3803 - krikri registers the nonexistent `list_mergeby` filter alias

Issue: https://github.com/weirdbricks/krikri/issues/3803

Pinned community.general 12.5.0's `plugins/filter/lists_mergeby.py` exports
only `lists_mergeby` from its `FilterModule`; `list_mergeby` is a Python
helper function there, not a registered filter. Real ansible-core 2.21.6
therefore rejects `| list_mergeby(...)` (and the `community.general.`
FQCN spelling) at template compile time with `Syntax error in template: No
filter named 'list_mergeby'.`, while krikri resolved it through the engine
registration, dispatch branch and known-name tables.

Fixed by dropping the alias from all three places so the existing
unknown-filter refusal handles both spellings.
