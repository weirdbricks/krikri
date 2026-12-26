# #3565 - lookup plugin that fails in its constructor or at import

- Issue: https://github.com/weirdbricks/krikri/issues/3565
- Task: `debug` whose value calls a role-local or collection python lookup
- Class: tier 1 behaviour (a failed task succeeded under `errors=`)

**What diverged.** ansible's plugin loader imports AND constructs a lookup
before `errors=` or the terms are looked at, so anything raised there is "failed
to load". krikri's wrapper only treated an `ImportError` that way: a raising
constructor, any other import-time exception and a file without `LookupModule`
could be swallowed by `errors='ignore'` (or succeed outright), and an undefined
term was reported in their place.

**Fixture.** The plugins sit next to the playbook; `env.txt` hides every
installed collection.
