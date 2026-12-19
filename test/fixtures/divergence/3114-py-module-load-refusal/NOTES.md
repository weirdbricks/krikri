# 3114 - `py_module:` must refuse the load; it is krikri's internal dispatch name

- Issue: https://github.com/weirdbricks/krikri/issues/3114
- Class: tier-1 behaviour (whole-run load refusal vs a task that runs)

**What diverged.** A `py_module:` task (even behind `when: false`) made
real ansible-core 2.21.6 refuse the whole run at playbook load - rc=4, no
PLAY output, the `[ERROR]: couldn't resolve module/action 'py_module'.`
line plus the task's Origin - while krikri resolved the name to its
internal Python-module runner and let the play run on.

**Why.** `ansible.builtin.py_module` is krikri's own INTERNAL dispatch
name: `PluginManager.execute_plugin("ansible.builtin.py_module", ...)`
runs a role-private `library/<name>.py` source on the target, and the name
is registered in AVAILABLE_PLUGINS only so that dispatch can map it to the
py_module binary. No ansible-core ships a module of that name, so a task
written with it (bare `py_module:` maps through MODULE_SEARCH_COLLECTIONS
too) is a name real's loader cannot place and takes the same
playbook-load refusal issue #2895 established. The fix keeps the
registration for the internal dispatch and refuses user-written
occurrences at parse time, keeping real's own escape: a role/playbook
`library/py_module.py` shadows the name (bare and `ansible.legacy.`) and
runs. `FACTS_MODULES: [py_module]` now answers real's "The module
py_module was not found in configured module paths" the same way.

**Fixture.** Minimal repro (no role involved); `expected.out` is
`bin/krikri-capture-case`'s capture from real ansible-core 2.21.6.
