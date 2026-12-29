# 3623 - generic flat list module args comma-joined wire

- Issue: https://github.com/weirdbricks/krikri/issues/3623
- Area: module parameter wire / kind=bug

The parser comma-joined generic flat scalar list params, marking only
non-string members. String members containing commas were split, string
members spelled like Python literals (`"true"`, `"5"`) were re-inferred,
all-string and single-member lists collapsed to plain strings, and templated
string members were retyped or split after substitution. Real ansible-core
2.21.6 passes the YAML list through with every member's type and boundaries
preserved. Literal flat lists now travel as a lossless JSON array behind
`LIST_PARAM_PREFIX` and are rendered leaf-by-leaf by the executor.
