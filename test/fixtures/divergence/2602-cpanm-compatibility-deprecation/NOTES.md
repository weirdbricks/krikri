# #2602 - cpanm: `mode=compatibility` deprecates, and says so in every result

- Issue: https://github.com/weirdbricks/krikri/issues/2602
- Class: structured output + console warnings (a whole missing block)

**What diverged.** community.general 12.5.0's cpanm calls
`module.deprecate("'mode=compatibility' is deprecated, use 'mode=new'
instead", version="13.0.0", collection_name="community.general")` in
`__init_module__`, right after its `name_check` check and before cpanm is
looked up. Two things follow, and krikri emitted neither:

- every result from that point carries the structured `deprecations`
  entry - the `changed` success, the `run_command` failure, and the
  missing-binary ValueError alike;
- the callback prints the once-per-run
  `[WARNING]: Deprecation warnings can be disabled ...` hint and the
  `[DEPRECATION WARNING]: 'mode=compatibility' is deprecated, ... This
  feature will be removed from collection 'community.general' version
  13.0.0.` line (this case's transcript shows both at the end of
  `expected.out`, the stdout-then-stderr ordering every corpus case uses).

**Why the case ships a collection.** 12.5.0 is the release krikri's
collection snapshot names (KNOWN_MISSING.md, "Module argument specs are a
captured collection snapshot"), and it is the LAST release with the
`compatibility` choice - community.general 13.0.0 deleted it, and the
package bundled on this box is 13.5.1, whose cpanm rejects the value
outright ("value of mode must be one of: new, got: compatibility").
`envcoll/` therefore carries the pinned release's `cpanm.py` and its
`module_utils` closure, pinned through `env.txt`'s
`ANSIBLE_COLLECTIONS_PATH=envcoll` - the same device case #2424 uses for
the same reason.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 plus that pinned 12.5.0 module; `inventory.ini` pins
the interpreter on a `[local]` host, and `pathbin/cpanm` is a stand-in
whose `--version` answers in the shape the module's regex expects.
