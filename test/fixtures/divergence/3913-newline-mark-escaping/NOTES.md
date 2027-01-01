# 3913: template newline_sequence marker escaping

Issue: https://github.com/weirdbricks/krikri/issues/3913

Ansible's template action writes a literal U+F8FF marker verbatim, whether it
appears in a Jinja string literal, in literal template text, or in an included
template. krikri's newline-protection pass must escape the marker exactly once:
escaping the whole source before parsing double-escaped string-literal values
(a stray 'E' byte), while escaping only the top-level source left include
content unescaped so the restore pass decoded it into a newline.
