# issue #3946 - to_uuid stringifies its namespace before parsing

Issue: https://github.com/weirdbricks/krikri/issues/3946

## What diverged

`to_uuid`'s namespace was stringified before parsing (both dispatch paths),
so `none`, `5`, `true`, `[1]` and `{'a': 1}` all became text and reported
`Invalid value 'None' for 'namespace': badly formed hexadecimal UUID string`.
Real passes the raw object to `uuid.UUID()`: `None` raises that function's
TypeError (staying inline on the wrapper), int/bool/lazy containers fail in
`hex.replace()` with `'<type>' object has no attribute 'replace'`, and only
malformed strings carry the `badly formed hexadecimal UUID string` ValueError.

## Cause

`Krikri::VariableSubstitutor::FilterCore.to_uuid` only accepted a `String`
namespace and both callers (`krikri_jinja_filters.cr` and
`filter_dispatch.cr`) converted the argument first. It now takes the raw
JSON value (plus the AnyValue tag for the jinja path) and reproduces those
three failure classes, including the caused-by stanza real's error chain
prints for the wrapped cases.
