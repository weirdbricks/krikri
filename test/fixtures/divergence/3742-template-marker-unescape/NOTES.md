# 3742: template unescaped sentinel-shaped variable bytes

Issue: https://github.com/weirdbricks/krikri/issues/3742

The template action escaped the template source before rendering but then
unescaped the entire rendered output, so variable values that contained the
internal escape-token shape (`U+E000 U+E000 N`) were rewritten into a NUL byte
(in deployed as `00`). Real ansible-core 2.21.6 preserves the variable's bytes
verbatim.
