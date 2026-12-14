# #2840 - debug/include_vars leave no empty cacheable-fact entry

- Issue: https://github.com/weirdbricks/krikri/issues/2840
- Class: missing fact-cache end state (an entry real writes, this engine never did)

## What diverged

With `fact_caching=jsonfile` (and a real directory configured as
`fact_caching_connection`), real ansible-core 2.21.6's `debug` and
`include_vars` action plugins register an **empty** cacheable-fact layer
(`self.register_host_variables({}, VariableLayer.CACHEABLE_FACT)` in
`plugins/action/debug.py` and `plugins/action/include_vars.py`; a plain
`set_fact` does the same in `plugins/action/set_fact.py` so its value is
not stored in the fact cache). The strategy applies that layer through
`VariableManager.set_host_facts`, which does `host_cache |= facts` and
then `self._fact_cache.set(host, host_cache)` - an empty layer still
writes the entry, which is `{"__payload__": "{}"}` (21 bytes, no
trailing newline) when the host had no entry yet.

krikri only ever persisted facts from a gather, so a play with just
`debug:`/`include_vars:` left the cache directory empty where real left
that entry behind. The #2838 case deliberately read its seeded entry
through a `default()` fallback instead of depending on this end state.

## Confirmed end states (real 2.21.6, local connection, jsonfile cache)

Each row starts from a host with no cache entry and `gather_facts: false`:

| action | end state |
| --- | --- |
| `debug:` | 21-byte `{"__payload__": "{}"}` |
| `include_vars:` | same 21-byte entry |
| plain `set_fact:` (`cacheable: false`) | same 21-byte entry |
| `set_fact: {..., cacheable: true}` | non-empty payload with real's tagged values (`{"value": ..., "tags": [Origin...], "__ansible_type": ...}`) |
| `setup:` (explicit task) | non-empty payload of the module's facts |
| skipped task (`when: false`, verbosity skip) | no file |
| `command:` (returns no facts) | no file |

This fix reproduces the empty-layer group (the first three) and keeps
the no-file group untouched: only the actions whose plugin registers an
empty `CACHEABLE_FACT` layer cause a write here, so a `command:`/`assert:`/...
task still leaves the directory alone.

Still not reproduced, and deliberately out of this issue's shape (both
are non-empty layers, a separate gap): a `cacheable: true` set_fact and
an explicit `setup:` task persist nothing here yet. Real stores them
through the same interposer, but with its tagged-value encoding
(`Origin` etc.) for set_fact and the setup module's own fact ordering,
so byte-level parity for those needs its own work; this case pins only
the empty entry, whose whole content is the envelope.

The non-empty payload's own formatting also remains a pre-existing
difference: real's `json.dumps` writes `", "`/`": "` separators and the
gather's fact order, this engine writes compact JSON in its own fact
order (the same key set otherwise). The envelope's separator is spelled
out explicitly now, because for an empty entry it is the entire file.

One related shape is also still open: real applies a `run_once` task's
pending changes to EVERY host in the play (`get_task_hosts` returns the
whole host list for `run_once`), so a two-host play with one `run_once:
true` `debug:` leaves an entry for both hosts; this engine only writes
the executing host's. That is the per-host fan-out of `run_once`
pending changes, not the empty layer itself, so this case stays
single-host.

## Fixture

The case is the issue's own repro adapted to one inventory host
(`scenario`, local connection, interpreter pinned so both engines stay
silent about discovery): each action runs, the entry is read back with
`cat` (or `NO-FILE` when absent), then deleted again before the next
action, so each read shows exactly what that action left. The reads are
tasks, and the final `debug:` that prints all five states is itself an
empty-layer action - it runs after every read, so it cannot pollute what
the transcript asserts. `env.txt` points the cache plugin at `cache/`
inside the case's scratch tree (relative, so both engines resolve it
against the same cwd) with entry expiry disabled.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
`env.txt` pins `PYTHONWARNINGS=ignore` for this capture machine's
cryptography deprecation warning, as the other fact-cache cases do.
