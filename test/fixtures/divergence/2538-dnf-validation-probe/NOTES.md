# #2538 - dnf validation order and bindings-probe failures

- Issue: https://github.com/weirdbricks/krikri/issues/2538
- Class: output gap (wrong/missing wording, wrong failure point)

**What diverged.** Live probes against ansible-core 2.21.6 on this
non-dnf (Debian) host showed krikri differing from real on: every
post-validation dnf4 task (real fail_jsons "Could not import the dnf
python module..." from DnfModule._probe_interpreters when no
candidate interpreter imports dnf, before list:/transactions; krikri
shelled a missing `dnf` binary and reported its own CLI failure); a
bogus/non-string `use_backend` (real's action plugin falls through
to the pkg_mgr fact fetch and fails with the detection tuple on a
non-dnf host; krikri reported module choices wording); `use:` +
`use_backend:` together (real raises the action-level conflict;
krikri reported `use` as unsupported); the dnf5 backend inside
`dnf:` (real runs dnf5.py's libdnf5 bootstrap - auto-install or the
could-not-import failure; krikri ran its transaction); a
non-integer/nul `lock_timeout` (real fails check_type_int at argspec;
krikri ignored it); a dict `name:` and non-string `state:` values
(null -> "None", list -> "['present']", bool/int -> Python str;
krikri demoted them to ""/JSON text); a space-separated `name:`
(yumdnf's sanity check fails it before the body; krikri ran the
transaction); and the name/pkg + update_cache/expire-cache alias
both-set warning (real's _handle_aliases warn() rides every result).

**Fixture.** Minimal localhost repros; every task registers and dumps
its result so the transcript pins both the [ERROR] chain and the
registered shape. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`. The dnf4
transaction paths themselves (install/remove/upgrade results on a
real dnf host) cannot run in-process here - this host has neither
dnf nor python3-dnf - so they stay covered by the existing
shim-driven specs, which now pin the `_dnf_probe`/`_libdnf5_probe`
seams to model a bindings-capable target.
