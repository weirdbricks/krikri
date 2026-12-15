# #2889 - a stored else-less conditional variable stays Undefined

- Issue: https://github.com/weirdbricks/krikri/issues/2889
- Class: behaviour plus structured output (the variable's Jinja type at its
  use site)

**What diverged.** A variable whose stored value is a false else-less inline
conditional (`v: "{{ Missing_Enabled if Missing_Enabled|default('')|length > 0 }}"`)
is Jinja's base `Undefined` in real ansible: `v is defined` is False and
`v | type_debug` is `Undefined`. krikri re-rendered the stored template to the
empty string and handed consumers a defined `str`, so the task printed
`True|str`.

**Why.** The stored value's whole-span re-render now keeps the engine's
`CondExprUndefined` alongside its JSON form (`Rerender.whole_span_typed`), and
`JinjaVarResolver#convert` hands that boxed value to the engine. Its type name
is the base `Undefined`, its converting filters fail through the filter-plugin
wrapper, and rendering it through a filter that passes it through still hits
the variable-storage refusal.
