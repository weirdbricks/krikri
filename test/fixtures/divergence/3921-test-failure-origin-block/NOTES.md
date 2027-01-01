# #3921: test-plugin failure drops its Origin context record outside strict mode

Issue: https://github.com/weirdbricks/krikri/issues/3921

`raise_plugin_failure` built the SourceContext record for a test plugin's
offending argument (the `Origin: <unknown>` block carrying the rejected
`match_type`), then raised a bare `TemplateError` on the non-strict
template-file path and discarded it. The filter branch already preserved the
record through `FilterPluginTemplateError`; the test branch now carries it on
`TestPluginTemplateError` so the template action renders the same innermost
caused-by stanza as real ansible-core 2.21.6.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
