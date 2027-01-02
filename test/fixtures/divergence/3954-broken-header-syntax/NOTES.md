# 3954 - template_directives: broken header syntax misreported as malformed node

Issue: https://github.com/weirdbricks/krikri/issues/3954

`#jinja2: trim_blocks: True+` is not valid Python, so real ansible-core
2.21.6's `ast.literal_eval` raises SyntaxError and the task fails with
`Syntax error in template: invalid syntax (<unknown>, line 1)`. krikri
collapsed every unparseable value into literal_eval's ValueError text
(`malformed node or string ...`). `TemplateDirectives` now validates the
value's Python expression syntax first and reports the SyntaxError text.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
