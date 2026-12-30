Issue: https://github.com/weirdbricks/krikri/issues/3762

The bundled Python module shim's `_apply_argument_spec` never validated
nested `options` on dict / list-of-dict arguments. Real `ArgumentSpecValidator`
walks sub-specs in `_validate_sub_spec`, so `x: ['b=1']` fails with
"Unsupported parameters for (probe_sub) module: x.b. Supported parameters
include: a." while krikri accepted it and succeeded. The shim now validates
sub-spec unsupported keys, required options, type/element coercion, choices
and deeper nesting like real basic.py.
