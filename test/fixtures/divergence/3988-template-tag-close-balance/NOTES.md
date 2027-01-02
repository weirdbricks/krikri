# 3988: template find_tag_close lacked Jinja brace balancing

Issue: https://github.com/weirdbricks/krikri/issues/3988

Jinja's lexer balances braces inside a `{{ ... }}` tag, so the inner `}}`
of a nested dict literal does not close the tag. krikri's
`find_tag_close` (used by `mark_literal_newlines`) closed at the first `}}`,
so literal-newline marking stopped early and the raw LF inside the string
literal bypassed `newline_sequence: '\r\n'`. Real ansible-core 2.21.6
writes `{'a': {'b': 1}}x\r\ny\r\n`.
