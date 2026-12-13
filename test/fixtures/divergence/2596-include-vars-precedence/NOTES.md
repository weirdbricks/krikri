# #2596 - include_tasks: vars: use Ansible's include-params precedence tier

- Issue: https://github.com/weirdbricks/krikri/issues/2596
- Class: variable precedence of dynamic include vars

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

`vars/manager.py` merges `Task#get_include_params()` AFTER task vars,
include_vars and set_fact (and before extra vars). An include's `vars:`
therefore outranks a `set_fact:` and an `include_vars:` of the same name,
and also outranks the included task's own `vars:` - while a nested include's
tasks see the whole parent chain with the innermost value winning
(`Task#get_include_params` walks parents in order). krikri wrote the include
vars into `Task#vars`, where `set_fact` won, and the shared hash also let an
outer include's vars overwrite a nested include's own `vars:`.

The playbook pins all four shapes: set_fact/include_vars vs include params,
the included task's own `vars:` vs include params, a two-level nested include
where `a` resolves to the inner value inside the inner file and the outer
value in the outer file, and a handler's `include_tasks:` vars: (the handler
form registers the same IncludedFile, so it gets the include-params tier too).

