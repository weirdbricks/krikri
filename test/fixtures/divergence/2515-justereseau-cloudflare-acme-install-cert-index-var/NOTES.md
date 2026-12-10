# #2515 - justereseau.cloudflare_acme: a module result's per-item dump loses loop_control.index_var

- Issue: https://github.com/weirdbricks/krikri/issues/2515
- Role: `justereseau.cloudflare_acme` (ubuntu, round29948752,
  `logs___1796922416/justereseau_cloudflare_acme`)
- Task: `Install acme.sh certificate(s)`
- Class: output gap - a failed loop item's dump is missing two keys

## What diverged

The role's install task iterates `acme_sh_domains` under
`loop_control: { index_var: domains_index }`. Real ansible-core 2.21.6 exports
loop_control.index_var's bindings into every per-item result - the var's name
under `ansible_index_var` and that item's 0-based position under the var itself
- so the item line reads:

    "ansible_index_var": "domains_index", ..., "domains_index": 0, ...

krikri's per-item dump carried `ansible_loop_var` and the item only, so both
keys were missing (1710 B on real vs 1652 B on krikri) on the failed item, and
the same two keys were missing from an ok/changed item's dump at -v. The
registered aggregate already had them; only the console dump lost them.

## Corpus fit

The role's task, its item and the `issue_result:` the role's preceding task
hands it are verbatim. `acme_sh_ws` points at the case's own directory, where
`acme.sh` is a stub that fails the way the round's real one did (it was handed
a certificate DOMAIN where `--install-cert` wants a cert NAME), so the case
needs no network clone and writes nothing outside the scratch tree. The role's
`reload services` handler exists as a benign debug task because a passing item
would notify it.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2515-justereseau-cloudflare-acme-install-cert-index-var`,
never from krikri's own output.
