# 3915 - template_directives: line_statement_prefix and line_comment_prefix are validated but never applied

Issue: https://github.com/weirdbricks/krikri/issues/3915

The `#jinja2:` header parser accepted `line_statement_prefix` and
`line_comment_prefix` but never applied them, so `# for ...` / `# endfor`
lines stayed literal text (and undefined loop variables failed) while real
ansible-core 2.21.6 overlays both TemplateOverrides fields onto its Jinja
environment. `TemplateDirectives.apply_line_prefixes` rewrites the prefixed
lines into ordinary block/comment syntax before krikri-jinja parses.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
