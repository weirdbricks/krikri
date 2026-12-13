# 2131 - manala.php: `manala_php_version|string` reached the role's lookup as None

- Issue: https://github.com/weirdbricks/krikri/issues/2131
- Role: `manala.php` (ubuntu), round `round29934813`
- Evidence: `logs___1796086053/manala_php/compare_cold.diff`, block 4
- Class: output gap (the failing task's error chain)

**What diverged.** `tasks/install.yml:3-31` ("install > Packages presents")
templates its `name:` with the role's own `manala_php_packages` lookup:

```yaml
name: "{{ query(
  'manala_php_packages', (...),
  manala_php_version|string,
  ...) }}"
```

The role default is `manala_php_version: ~`, so `|string` turns None into the
text `"None"` - Ansible passes the plugin that STRING, and it builds
`phpNone-cli` / `phpNone-fpm`, which apt then rejects with
`No package matching 'phpNone-cli' is available`. krikri rendered the term to
text and then re-typed the rendered text by its own shape
(`parse_json_or_python_literal` reads `"None"` as Python's None), so the plugin
received a real None and crashed inside its own `'php' + version` with
`can only concatenate str (not "NoneType") to str`. The task's failure then
carried the whole "Finalization of task args ... Error while resolving value
for 'name'" chain instead of apt's own message.

**Fix.** A `query()`/`lookup()` term is the Jinja expression's VALUE, so
`ExpressionEvaluator#evaluate_lookup_term` now takes the engine's typed
evaluation whenever the term holds no side-effecting call (a `lookup()`/
`query()` in the term keeps the rendered-text path, which must not run twice).
Text that merely looks like a container, a bool or a number now stays a string
the way Ansible keeps it.

**Fixture.** `roles/manala.php/` is the round role's own tree - the same
`defaults/main.yml`, `vars/main.yml` and `lookup_plugins/*.py`, and
`tasks/install.yml`'s failing task with its expression verbatim. Only `apt:` is
swapped for a local `echo`: the divergence happens while the task's arguments
are templated, before any module runs, and apt mutates a real host (which the
corpus may not do). `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6.
