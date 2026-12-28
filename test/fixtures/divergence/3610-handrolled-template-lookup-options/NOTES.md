# #3610 - hand-rolled lookup('template') ignores options, #jinja2 header and metadata vars

- Issue: https://github.com/weirdbricks/krikri/issues/3610
- Class: tier 1 behaviour (wrong rendered value)

**What diverged.** The literal-concatenated hand-rolled
`ExpressionEvaluator#lookup_template` only stripped a `#jinja2:` line and
rendered with hardcoded delimiters/trim_blocks. It ignored
`variable_start_string`/`variable_end_string`, comment delimiters and
`trim_blocks`, discarded the header's option payload, and injected none of
`generate_ansible_template_vars`'s metadata variables (`template_path`,
`template_fullpath`, `template_host`, `template_uid`, `template_mtime`,
`template_run_date`, `template_destpath`, `ansible_managed`). Each task puts
a literal `X` in front of the lookup so the expression evaluator's hand-rolled
lookup path runs instead of delegating the whole string to krikri-jinja.

The hand-rolled path now uses the shared LookupPlugins template helpers (the
same #jinja2 parser, LexerOptions overlay and metadata generator the engine
path uses) and passes the lexer options and real datetime host objects through
JinjaRenderer.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
