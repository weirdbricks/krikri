# #2841 - non-empty cacheable layers, and run_once's fan-out

- Issue: https://github.com/weirdbricks/krikri/issues/2841
- Class: missing fact-cache end state (entries real writes, this engine never
  did) and a per-host fan-out of real's pending fact layers.

## What diverged

With `fact_caching=jsonfile` (a directory configured as
`fact_caching_connection`), real ansible-core 2.21.6 applies every action's
`CACHEABLE_FACT` layer through `VariableManager.set_host_facts` (its
strategy's `_process_pending_results`), so:

1. a **non-empty** cacheable layer is persisted: a `cacheable: true`
   `set_fact:` (its values serialized by the cache-persistence interposer),
   an explicit `setup:` task's facts and any other module's `ansible_facts`
   all merge into the host's entry. krikri only ever wrote the gather entry
   and, since #2840, the empty layer `debug:`/`include_vars:`/a plain
   `set_fact:` register - a `cacheable: true` write left the entry alone.

2. a `run_once:` task's pending layer is applied to **every host in the
   play**. The strategy's `get_task_hosts` returns `_hosts_cache` (the whole
   play) for `run_once`, and `set_host_facts` runs per target host, so one
   `run_once:` `debug:`/`include_vars:`/`set_fact:` on a two-host play
   leaves an entry for both hosts. krikri wrote only the executing host's.

## Confirmed end states (real 2.21.6, local connection, jsonfile cache)

Each row inspected on disk with a warm entry holding `{"seed": 1}`:

| action | end state |
| --- | --- |
| seeded entry, no cache-using task | `{"seed": 1}` unchanged |
| `set_fact: {x: 1, cacheable: true}` | seed + `"x": {"value": 1, "tags": [{"path": ..., "line_num": ..., "col_num": ..., "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"}` |
| cacheable loop `loop: [alpha, beta]` | last item wins: `"item_name": {"value": "beta", "tags": [<Origin at the `loop:` element>, {"__ansible_type": "TrustedAsTemplate"}], "__ansible_type": "_AnsibleTaggedStr"}` |
| explicit `setup:` (`gather_subset: ['!all', '!min']`) | seed + `"gather_subset": ["!all", "!min"], "module_setup": true` (plain values, the module's own key order) |
| implicit `Gathering Facts` (control) | a non-empty plain payload of the module's facts plus `_ansible_facts_gathered`; this engine already persisted it |
| `run_once: true` `debug:` on two hosts | `{"__payload__": "{}"}` for BOTH hosts |
| `run_once: true` `include_vars:` / plain `set_fact:` | both entries re-written unchanged (`{}` on a cold host) |
| `run_once: true` cacheable `set_fact:` | both entries carry the identical tagged value |

The tagged encoding is `json.dumps` of
`ansible/_internal/_json/_profiles/_cache_persistence.py`: `value` first,
then `tags`, then `__ansible_type`; `Origin` tags carry `path`, `line_num`,
`col_num` (the value token's 1-based position, quote included); a templated
str also carries `TrustedAsTemplate`; bools and `None` are not taggable and
stay bare. The keys a cacheable `set_fact:` writes are alphabetical (the
action plugin iterates its sorted args), and both the payload and its
`__payload__` envelope use `json.dumps`' default separators (`", "`/`": "`)
and `ensure_ascii` escaping.

Which Origin real keeps for a `set_fact:` value (all live-verified):

- a literal keeps its own value token, and a literal container keeps every
  node's own position (the `[`/`{` and each leaf);
- a whole-span `{{ name }}` keeps the variable's OWN defining position (a
  play/role/task var's value token, a `loop:` element for `{{ item }}`);
- any other template (a filter, a concatenation, a block tag, a fact read)
  builds a fresh value, which real retags with the `set_fact:` value token
  itself.

TrustedAsTemplate follows the same split: a literal str and a str rebuilt
from a whole-span `{{ name }}` carry it, while one built by a filter, a
concatenation, a block tag or a fact read does not (live-verified for
`{{ s | upper }}`, `pre-{{ s }}`, `{{ s }}-x`, `{{ 'lit' }}` and
`{% if %}`).

## What this fix reproduces

- Every applied result's cacheable layer is persisted (`setup:` and other
  modules' facts as plain JSON, a `cacheable: true` `set_fact:` as the
  serialized tagged objects above), merged over the entry as it sits on disk
  so a seeded value, a real ansible-written tagged value and its key order
  all survive.
- `run_once:` fans its layer out over every play host (`_hosts_cache`,
  serial batches included; unreachable hosts excluded), except a
  `delegate_facts: true` result, which belongs to the delegate alone.
- Every cache write merges over the entry's RAW payload, the way real's
  `host_cache |= facts` does, so a tagged value the entry already held
  keeps its tags when a gather or an empty layer re-writes the file.
- The jsonfile payload and envelope are `json.dumps`-shaped, and the read
  side decodes serialized tagged values back to the natives a play reads
  (a warm entry real wrote used to surface a `{"value": ...}` dict).

## Still not reproduced (deliberate limits, not part of this case)

- `Gathering Facts`' fact ORDER is pre-existing gap #2840's NOTES recorded:
  real's payload is the setup module's own insertion order (it even moves
  with `PYTHONHASHSEED`), this engine writes its facts plugin's order. The
  same applies to an explicit `setup:` with a real subset; the case pins
  the no-collector subset, whose two keys are deterministic in both.
- A `set_fact:` value read from a top-level fact keeps real's `Deprecated`
  tag; that tag is not modelled here (the value's Origin and the absent
  `TrustedAsTemplate` are).
- An unknown serialized type in a warm entry (a datetime, say) is left as
  real wrote it rather than decoded.
- A float that Python's `json.dumps` prints in exponent form (`1e+20`)
  renders Crystal's way (`1.0e+20`); ordinary decimals (`1.5`) match.
- The pickle backend stores native objects through this engine's own codec;
  the tagged text form only exists for jsonfile.

## Fixture

The `seed-cache` helper writes the warm entry before anything else runs (a
plain `command:` task returns no facts, so it leaves the cache alone). Each
cacheable layer action is followed by a `run_once:` read of BOTH hosts'
files and a debug of the result, so the two-host fan-out is asserted in a
single deterministic line instead of depending on per-host completion
order. `env.txt` points the cache plugin at `cache/` inside the case's
scratch tree with entry expiry disabled.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
`env.txt` pins `PYTHONWARNINGS=ignore` for this capture machine's
cryptography deprecation warning, as the other fact-cache cases do.
