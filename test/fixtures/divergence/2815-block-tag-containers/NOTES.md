# #2815 - block-tag task args keep a container, and bare `undef` is a function

- Issue: https://github.com/weirdbricks/krikri/issues/2815
- Residual from #2808 (which fixed block-tag task args for SCALAR results)
- Diverged on krikri 0.9.3813 vs ansible-core 2.21.6

**What diverged.** #2808 made a task argument's block tags render (and fail)
like real for scalar results, but an argument whose block tag emitted a
CONTAINER was still stringified:

- `debug: msg: "{% set l = ['a', 'b'] %}{{ l }}"` reached debug as the
  Python-repr STRING `"['a', 'b']"` where real hands it the list.
- `set_fact: l_out: "{% set d = {'k': 1} %}{{ d }}"` is the issue's own
  repro. A top-level set_fact value already kept its type, but the
  `{% set %}` render path's native typing only ran for `native_containers`
  callers, so a generic task argument never asked for it.
- A block-tag value held in a role/play VARIABLE
  (`list_var: "{% set l = ['a', 'b'] %}{{ l }}"` used as `msg: "{{ list_var }}"`)
  was stringified when the variable's own leaf was re-rendered.
- A bool/int emitted by a block tag arrived as the strings `"True"`/`"5"`
  (and `None` happened to work through the empty-render/None rules).

The same audit found `undef`. Real's `undef` global is Jinja's `_undef`
FUNCTION, so `{% set x = undef %}{{ x }}` (and a direct `{{ undef }}`) fails
the argument finalization with:

```
Error while resolving value for 'msg': Error rendering template: Type 'function' is unsupported for variable storage.
```

followed by `<function _undef at 0x...>` as the innermost record. krikri's
strict block-tag scan treated `undef` as a missing variable and failed even
`{% set x = undef %}abc` with `'undef' is undefined`; `{{ undef | string }}`
likewise never printed Python's function repr.

**Confirmed against real (2.21.6).** A single `{{ }}` output node in a
block-tag template keeps that node's type (list, dict, bool, int, None), while
literal text sharing the render, a multi-node render, or a comment-only
template stays a string (the native typing rule #1686 already implemented for
set_fact). Mixed text around a container is Python's repr
(`"pre ['a', 'b'] post"`). The `undef` function is never stored, but
`{% set x = undef %}` with no output is fine, and `| string` prints the repr.

**Fix.** A task argument carrying block tags now asks the renderer for the
chunk-typed wire, and the executor converts it per param family (debug/assert
msg and set_stats keep the native marker; generic options ride the same
non-string marker a whole-span container does; str/path options repr it;
None becomes the argspec null flow). A variable whose stored value is a
block-tag template keeps the same native type when re-rendered at its use
site. `undef` is now an UndefFunction value registered as the shared engine's
global, so a render that finalizes it raises the storage refusal with Python's
repr, the strict scan no longer calls it an undefined name, and `| string`
prints that repr.

**Fixture.** The issue's repro verbatim plus every shape above. `debug` and
`set_fact` only, so nothing mutates the host; the two failing storage tasks
are `ignore_errors: true` so the transcript continues. Python's function repr
carries a per-process heap address, so `expected.out` masks only that address
(`<ADDR>`); the function name and the rest of the chain still compare.
