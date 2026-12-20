# 3119 - yum/dnf `use_backend` and the python-binding machinery

- Issue: https://github.com/weirdbricks/krikri/issues/3119
- Modules: `yum`, `dnf` (ansible-core 2.21.6 routes both through the dnf
  ACTION plugin to `ansible.builtin.dnf`'s module code)
- Class: tier-1 behaviour (a task real fails, krikri answers ok; wrong
  failure shape on the action-level backend resolution)

## What diverged

Found by the #3114 kpg byte-comparison sweep's `yum.yml` repro on the Rocky
golden (python3-dnf present, no python3-libdnf5): `use_backend: dnf5` made
real FAIL the task in dnf5.py's libdnf5 bootstrap - check mode refuses the
auto-install outright ("python3-libdnf5 must be installed to use check
mode. ..."), a real run shells `dnf install -y python3-libdnf5` and dies
with the CLI's raw cmd/stdout/stderr shape - while krikri reported ok: its
yum plugin routed everything through the dnf4 CLI path and never modeled
the backend dispatch. The capture round for this issue (ansible-core
2.21.6, pinned) added three more deltas in the same action-plugin surface:

- `use_backend: yum` (or `use: yum`) whose `ansible_facts.pkg_mgr` lookup
  fails keeps 'yum' as the dispatch target and real fails
  "Could not find a dnf module backend for ansible.legacy.yum." - 2.21
  dropped modules/yum.py and the ansible.builtin.yum redirect does not
  cover the `ansible.legacy.` namespace. krikri probed the target and ran
  the dnf CLI.
- `use:` was ignored entirely (krikri read only `use_backend`): real's
  action plugin reads `use` PREFERRED over `use_backend` and strips both
  before dispatching, so `use: dnf5` selects the dnf5 module and `use:
  banana` falls through to the pkg_mgr fact fetch exactly like a garbage
  `use_backend` (and `use` + `use_backend` together raise the
  mutually-exclusive failure FIRST, even when both values are garbage).
- The `{"pkg_mgr": ...}` fact attach belongs to the action's setup-fallback
  branch alone (the addendum's axis): real attaches the fetched fact
  whenever the backend was NOT resolved from an explicit valid backend or
  an `ansible_facts.pkg_mgr` lookup - including garbage use_backend values,
  whose task then runs to completion with the fact riding the result. Only
  a task whose own payload ships `ansible_facts` (interpreter discovery)
  replaces it.

## Why

`plugins/yum.cr` was written when ansible-core still shipped
`modules/yum.py`; `plugins/dnf.cr` had gained the action-plugin model
(issues #2538, #768, #844, #1063, #3107) but yum never did, and both read
`use_backend` alone. Real's plugins/action/dnf.py is the whole dispatch for
BOTH spellings, so the resolution chain, the module-name rewrite
(`ansible.legacy.dnf`/`ansible.legacy.dnf5` in argspec errors) and the
per-backend shapes now live in the shared PluginHelpers::RpmPackage and yum
and dnf resolve through it identically.

## Fixture

The --check shapes of the whole dispatch surface, each task `register`ed
and dumped so the transcript pins the [ERROR] line and the registered wire
shape: the dnf5 check-mode refusal via `use_backend` and via `use`, the
ansible.legacy.yum not-found failure, the garbage-backend fact fetch (the
tuple failure carrying `{"pkg_mgr": "apt"}` on this apt-family box), and
the use+use_backend conflict. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`; the interpreter is
pinned in inventory.ini so no discovery fact can ride the results. The
tuple's `pkg_mgr` verdict and the libdnf5 refusal need a host that is
apt-family and lacks python3-libdnf5 (this dev box and the CI container,
the same preconditions 2538-dnf-validation-probe records); the real-mode
auto-install failure is a real host mutation and is scheduled in
live/cases.txt instead.
