# #2501 - aalaesar.manage-bind: a template its own template imports loses that import

- Issue: https://github.com/weirdbricks/krikri/issues/2501
- Role: `aalaesar.manage-bind` (ubuntu), round round29947320
- Evidence: `logs___1796838774/aalaesar_manage-bind/compare_check.diff`
- Class: check-mode behaviour - the task failed where real ansible reported it
  changed.

## What diverged

`tasks/configure_options.yml`'s "Generate Bind options" task renders
`templates/named.conf.options.j2`:

```jinja
// {{ ansible_managed}}
{% set final_options = (default_options|combine(options|default({}))) %}
{% import './templates/clauses.j2' as macro_clauses with context %}
{{ macro_clauses.options(final_options) }}
```

and `clauses.j2` opens with its own import:

```jinja
{% import './templates/statements.j2' as macro_statements %}
```

whose macros `clauses.j2`'s macros call as
`macro_statements[statement](...)` and `macro_statements.version(...)`.

krikri-jinja builds an imported template's module namespace from that file's
top-level `{% macro %}`/`{% set %}` nodes alone
(`Evaluator#collect_module_exports`), so the import on `clauses.j2`'s own top
line never bound: the render died with `'macro_statements' is undefined` while
real ansible-core, which executes the whole module body, produced the file and
reported `changed`. The whole check-phase diff follows from that: krikri
stopped at block 12 (`ok=8 changed=1`), real ran on to `configure_local.yml` and
only then failed on that file's own `'zones' is undefined` (`ok=10
changed=2`).

## Why

The fix is in krikri-jinja: `Evaluator#collect_module_exports` now also
processes a module body's top-level `{% import %}` / `{% from ... import %}`
nodes, in body order, binding the alias into the module context the module's
macros close over, which is what executing the whole module body (real
ansible/Jinja2) does. It previously handled only `{% macro %}` and
`{% set %}`, so the import on clauses.j2's own top line never bound. Cyclic
imports are guarded by an in-progress set so a cycle cannot recurse forever.

The rendered `named.conf.options` matches real ansible-core 2.21.6 byte for
byte on this header.

## Case

`playbook.yml` runs the role's own `tasks_from: configure_options.yml` through
`include_role`, so `role_path` and the role-root template search path resolve
`./templates/clauses.j2` the way they did in the round, with `flags.txt`
carrying `--check`. `roles/aalaesar.manage-bind`'s defaults, vars and the three
templates are the role's files verbatim; its `configure_options.yml` is verbatim
except for the `notify: reload bind` that task carried, dropped because the
handler restarts the bind9 service and no corpus replay host has it.
`bind_configs_dir` points into the case's own directory. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
