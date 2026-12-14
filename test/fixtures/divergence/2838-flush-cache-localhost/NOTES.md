# #2838 - --flush-cache leaves the implicit localhost entry and is ignored ad-hoc

- Issue: https://github.com/weirdbricks/krikri/issues/2838
- Class: wrong cache end state / an accepted flag with no effect

**What diverged.** Real's `CLI._flush_cache` runs in `_play_prereqs`, right
after the inventory is built, and clears the fact cache for the implicit
`localhost` FIRST (explicitly: `inventory.list_hosts()` never contains the
implicit localhost), then for every inventory host, whether or not the run
targets it. It runs before the playbook is loaded, so the listing modes
(`--list-hosts`, `--syntax-check`) flush too. krikri deleted only
`inventory.hosts`, so a warm `s1_localhost` entry survived a
`--flush-cache` run whose play named `localhost` with no inventory host of
that name (issue shape 1). The ad-hoc CLI accepted `--flush-cache` and did
nothing at all with it (issue shape 2), so `krikri localhost -m ping
--flush-cache` left a warm entry behind where real deletes it.

Because a debug task in real ansible registers an empty cacheable-fact
layer, a flustered run leaves a `{"__payload__": "{}"}` entry behind
instead of no file; this case reads the seeded entry through
`default('none')` so the transcript still shows whether the flush
happened ("none" after real's flush, the seeded value without it).

**Fixture.** No role produced this one (it came out of the fact-caching
KNOWN_MISSING rewrite), so the playbook is the issue's own repro: two
plays, one on an inventory host and one on the implicit localhost, each
printing a seeded cache fact. `cache/` holds `ansible_system: SeedOS`
entries for `localhost`, `web1` and `web2`; `web2` is deliberately
untargeted because real flushes every inventory host. `env.txt` points
the jsonfile cache at `cache/` inside the case's scratch tree (relative,
so both engines resolve it against the same cwd) and disables entry
expiry, so a seeded entry never ages out of a checkout.

The end state of the cache directory needs a process that runs the engine
and then inspects the directory, which a transcript cannot express: see
the `--flush-cache` specs in `test/integration/fact_cache_test.cr` and
`test/integration/adhoc_cli_test.cr`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. This host's cryptography 51 emits a
`CryptographyDeprecationWarning` on every ansible CLI import (an ssh-agent
module import), which the pinned reference capture environment
(cryptography 50) does not, so the capture ran with
`PYTHONWARNINGS=ignore::UserWarning` to record the reference transcript
rather than this box's packaging warning.
