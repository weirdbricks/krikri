# #2737 - krikri resolves filter names real ansible-core does not have

- Issue: https://github.com/weirdbricks/krikri/issues/2737

**What diverged.** Two filters krikri resolved that real ansible-core 2.21.6
refuses at template compile time with `Syntax error in template: No filter
named '<name>'.`:

- `netmask_to_cidr`, bare and as `community.general.netmask_to_cidr`. krikri
  implemented it for kyl191.openvpn's own bare-spelling default, but the
  installed community.general release ships no such filter and no redirect,
  so the role fails on real.
- `strip`. Jinja2 has only `trim`; `strip` is a Python string method that the
  krikri-jinja engine also exposed as a filter name.

**Why it happened.** `netmask_to_cidr` was registered on the krikri-jinja
engine and dispatched by the hand-rolled `FilterEngine`, and listed in its
`KNOWN_FILTER_NAMES` pre-pass, which also gated the `community.general.`
FQCN strip. `strip` was a krikri-jinja builtin alias, plus a hand-rolled
dispatch branch.

**Fix.** The `netmask_to_cidr` registration, dispatch branch, `FilterCore`
implementation and known-name entry are gone, so both spellings fall through
to the existing unknown-filter refusal. `strip` is dropped from the shared
default engine's filter table at registration time (an engine instance's
`filters` hash is public, so krikri can remove the alias without an engine
change) and from the hand-rolled dispatch/known-name set.

**Fixture.** One play running all three spellings with `ignore_errors: true`
(real aborts the whole playbook after a play in which every host failed, which
would otherwise hide the second and third refusals), pinning the full
`[ERROR]`/`Origin:` transcript for each. `expected.out` is real ansible-core
2.21.6, captured with `bin/krikri-capture-case`. `env.txt` sets
`PYTHONWARNINGS=ignore`: this capture host's cryptography package prints a
DSA-deprecation warning from ansible's own `_ssh_agent` import on startup, a
library artifact no recording made with a newer cryptography carries.

**What remains.** Nothing; both halves are fixed repo-side.
