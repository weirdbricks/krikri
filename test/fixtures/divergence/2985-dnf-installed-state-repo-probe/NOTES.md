# #2985 - dnf installed-state probe asks the repos about a plain missing package

- Issue: https://github.com/weirdbricks/krikri/issues/2985
- Role: `amtega.apache` via `amtega.packages` (round `logs___1797481419`,
  Rocky 9)
- Task: `amtega.packages : Setup operating system packages with dnf`
  (`roles/amtega.packages/tasks/packages_os_dnf.yml:3`), the role's looped
  async `ansible.builtin.dnf` install (`async: 120, poll: 3`).

**What diverged.** Before installing an uninstalled package, krikri's
`installed_states` asked dnf whether the repos carry that exact name
(`dnf -q list --available <specs>`) even when the batched rpm probe already
said nothing installed Provides: the spec. With no Provides: hit both
classification arms answer "not installed", so the repo-row query is a full
dnf CLI startup (~1-3s) with no effect. Real ansible's dnf module resolves
the goal in one in-process depsolve and never pays it. On the role's async
install that extra startup pushed krikri's job past the first poll tick, so
krikri printed an `ASYNC POLL on target: jid=<JID> started=True
finished=False` line real ansible never emitted.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose `Base`
marks and resolves a plain install successfully, so real ansible's module
completes in-process. `fakebin/dnf` answers krikri's CLI path; its
`list --available` branch sleeps two seconds, which makes the extra probe
push krikri past the one-second poll tick deterministically (after the fix
that branch is never reached and the install finishes before the first
tick). `fakebin/rpm` reports the spec not installed until the fake install
runs, then names the installed NEVRA so both engines report the same
`Installed:` result. The task is the issue's async dnf loop item with
`no_log: true` to hide the random job id. `expected.out` was captured from
real ansible-core 2.21.6 via `bin/krikri-capture-case`.

**Fix.** `installed_states` only runs `repos_carrying` for specs that are
not installed but ARE satisfied by an installed package's `Provides:`, the
only case where the repo-row answer can change the verdict.
