# 3914: template newline_sequence protect_output_newlines shielded literal newlines

Issue: https://github.com/weirdbricks/krikri/issues/3914

Jinja's lexer normalizes raw newlines inside string literals to the
environment's newline_sequence before unescaping. krikri's protect_output_newlines
protected every rendered output value's newlines, including those normalized
literal newlines, so `{{ "a<LF>b" }}` with newline_sequence "\r\n" wrote LF
where real ansible-core 2.21.6 writes CRLF (`61 0d 0a 62 0d 0a`). Escaped `\n`
inside a literal stays LF in both.
