# #3443 - strict-boolean ladder dedup + python_repr unification

- Issue: https://github.com/weirdbricks/krikri/issues/3443
- Modules: `set_fact` (`cacheable:`), `gather_facts` (`parallel:`), `dict` lookup (`with_dict:`)
- Class: code-quality dedup with visible-output confirmation

## What diverged

The strict-boolean conversion ladder (`strict_boolean_error` /
`boolean_value_error` / `python_value_text` / `python_scalar_repr`) was
byte-identical in `executor_task_exec.cr` and `set_fact_action_plugin.cr`,
and the executor's local `python_repr` duplicated
`ResultDisplay.python_repr` with drift: `raw.to_s` for Float64 (Crystal
`1.0e-5` vs Python `1e-05`), plain `'#{key}'` dict keys, plain single-quoted
strings inside containers (`'a'b'` vs Python `"a'b"`), and JSON `to_s` for
nested container members (no recursion: `[[1e-05], ...]` rendered the inner
list as JSON text).

Verified live vs ansible-core 2.21.6 before changing any visible output:
`cacheable: 1e-05` -> `The value '1e-05' ...`; `cacheable: [1e-05, "a'b", 1.0]`
-> `'['1e-05', "a'b", 1.0]'`; nested `[[1e-05], {"k": 1e-05}]` recurses;
a 30-digit bigint renders bare; `with_dict: [[1e-05, 1.0, <bigint>]]` renders
`'['1e-05', 1.0, 123...890]'` (the term is the inner list) through
`python_str`'s container branch. Also fixed in passing: a literal
`parallel:` list reached `parallel_arg_native` as comma-joined flat text
(`1e-05,a'b`), so it now recovers the native value through
`typed_plugin_param`/`LiteralParam` like every other typed param.

## Fix

One ladder in `PluginHelpers::BoolConversion` (`strict_value_error` /
`strict_value` / `strict_detail` / `strict_text` / `strict_repr`), leaf-level
so plugin binaries can still link it; both callers delegate. The executor's
local `python_repr` now delegates to `ResultDisplay.python_repr`, and
`python_str`'s Float64/String branches use `PyDump.py_float_str` /
`bigint_digits`. `include_role` bool-name path keeps the same `True` output
(covered by existing cases).

## Fixture

Minimal repro above; `expected.out` captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`. The `Valid booleans include:` enumeration
order is normalized by `DivergenceTranscript` (frozenset order).
