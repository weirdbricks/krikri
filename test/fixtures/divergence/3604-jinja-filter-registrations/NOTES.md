# #3604 - Jinja filter registration argument and type parity

- Issue: https://github.com/weirdbricks/krikri/issues/3604
- Task: human_readable, b64 filters, wordwrap/indent, subelements, path
  filters/tests, to_json/yaml options, combinations/shuffle, batch, comment,
  combine kwargs, abs test, type_debug, to_datetime, root, dict2items,
  filesizeformat
- Class: tier 1 behaviour (wrong value, wrong type or wrong plugin error)

**What diverged.** Registered filters read the piped value as a positional
argument (human_readable), dropped `encoding`/`urlsafe` (b64), ignored
positional indent/flow options (to_yaml/to_nice_json/to_nice_yaml), treated
`None` fill values as present (batch), rejected string width (indent),
only split one line and accepted bad widths (wordwrap), accepted unknown
styles/kwargs (comment/combine), stringified None in path filters/tests,
omitted TimeDelta from type_debug, and to_datetime accepted trailing text
while ignoring arity/kwargs and `%f`/`%z`. These now follow ansible-core
2.21.6 outputs and errors where pinned here; the subelements missing-key and
comment invalid-style cause-chain shapes are tracked in issue #3606, and
mixed-text datetime formatting in issue #3613.
