# #2994 - dnf missing-package install failure runs a redundant transaction probe

- Issue: https://github.com/weirdbricks/krikri/issues/2994
- Role: `amtega.apache` via `amtega.packages` (round `logs___1797481419`,
  Rocky 9)
- Task: the role's looped async `ansible.builtin.dnf` install of
  `python3-virtualenv`, which is missing from the enabled repos.

**What diverged.** On an install failure ansible's dnf module marks every
missing plain spec into `failures` and still calls `base.resolve()` once.
When nothing was marked, the resolve carries no changes and the canned
"Failed to install some of the specified packages" failure has
`results: []`. Krikri called its target-side python-dnf transaction replay
(`DnfTransactionProbe`) unconditionally, launching a second interpreter that
ran a full fill_sack + mark + resolve just to answer `results: []`. On a
real host that redundant solve could push the async job past the first
`poll` tick and print an extra `ASYNC POLL on target: jid=<JID>` line real
never prints. The deterministic half is that second probe process.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose `Base`
marks any install spec missing, and writes `probe.marker` only when imported
by krikri's embedded probe program (`python -c "import base64;exec(...)"`),
never by real ansible's module (`-m ansible.module_utils._embed.dnf`) or
either engine's interpreter probe. `fakebin/dnf` and `fakebin/yum` give
krikri's CLI path the same missing-spec output. `env.txt` puts both on the
process environment and pins `ANSIBLE_ASYNC_DIR` absolutely, as issue #2271
does, because real's async_status resolves `~` from passwd while
async_wrapper uses `$HOME`. The task is the issue's async dnf task with
`use_backend: dnf4`, `no_log: true` to hide the random job id, and
`ignore_errors: true`; the following stat/debug tasks report whether the
redundant probe ran. `expected.out` was captured from real ansible-core
2.21.6 via `bin/krikri-capture-case`.

**Fix.** `dnf_install_failure_results` skips the transaction probe when every
requested spec is a plain package named in `failures` (provably empty
`results`, the install-failure twin of #2973's depsolve gate), keeping the
probe when any spec survives.
