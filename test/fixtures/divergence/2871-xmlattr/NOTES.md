# #2871 - xmlattr is registered and renders real's value

- Issue: https://github.com/weirdbricks/krikri/issues/2871

`xmlattr` was named in krikri's filter scan list but never registered on the
engine, so the engine's own builtin emitted `AnyValue` reprs as the attribute
values. The fix registers Jinja2's `do_xmlattr` behavior: values that are
neither None nor undefined become ` key="escaped"`, joined by spaces and
prefixed with one space unless `autospace` is false.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
