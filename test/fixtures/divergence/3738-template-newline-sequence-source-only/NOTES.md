# 3738: template newline_sequence rewrote variable-value newlines

Issue: https://github.com/weirdbricks/krikri/issues/3738

Ansible passes newline_sequence to Jinja's lexer, which normalizes only
template-source text and string literals; a substituted variable's own newlines
keep their original bytes. krikri post-processed the whole rendered output, so
`v: "a\nb"` became CRLF throughout. Real ansible-core 2.21.6 writes
`61 0a 62 0d 0a`: the variable's LF stays LF, the template's newline becomes CRLF.
