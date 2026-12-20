# 3119 - yum argspec naming: the `yum:` spelling runs the dnf MODULE

- Issue: https://github.com/weirdbricks/krikri/issues/3119
- Modules: `yum`, `dnf` (ansible-core 2.21.6 routes both to
  `ansible.builtin.dnf`'s module code through the dnf ACTION plugin)
- Class: tier-1 behaviour (wrong failure for an accepted parameter, wrong
  module name in the argspec error)

## What diverged

ansible-core 2.21.6 ships no `modules/yum.py`: a `yum:` task resolves through
the `action: yum -> ansible.builtin.dnf` redirect and runs the SAME module
file a `dnf:` task does. Real's argspec errors for `yum:` therefore name
`(ansible.legacy.dnf)` (the action plugin rewrites the dispatch target to
`ansible.legacy.<backend>` before executing) and accept the dnf spec
whole - `allowerasing` included. krikri's yum plugin kept a 2.19-era
`modules/yum.py` picture: it printed `Unsupported parameters for
(ansible.builtin.yum) module:` with a yum-specific list that excluded
`allowerasing`, so `yum: {allowerasing: true}` failed here where real
proceeds to the python-dnf bindings gate.

## Why

`plugins/yum.cr` was a near-duplicate of `plugins/dnf.cr` written when yum
still had its own module; the action-plugin dispatch real performs for both
spellings (backend resolution, `use`/`use_backend` stripping, the
`(ansible.legacy.dnf)`/`(ansible.legacy.dnf5)` module-name rewrite) is now
shared code (PluginHelpers::RpmPackage), and yum and dnf resolve through it
identically.

## Fixture

Three tasks pinned through `register` + `to_json` so the transcript carries
both the [ERROR] line and the registered wire shape: a bogus parameter under
`use_backend: yum4` (names ansible.legacy.dnf and lists the dnf spec),
`allowerasing` under `use_backend: yum4` (accepted - the failure is the
python3-dnf bindings gate, same shape as 2538-dnf-validation-probe), and a
bogus parameter under `use: dnf5` (names ansible.legacy.dnf5 with dnf5's
list). `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The bindings-gate shape needs a host whose
interpreters cannot `import dnf` (this dev box and the CI container are both
Debian without python3-dnf, the same precondition 2538-dnf-validation-probe
records); the interpreter is pinned in inventory.ini so no
discovery-stamped `discovered_interpreter_python` can ride the results.
