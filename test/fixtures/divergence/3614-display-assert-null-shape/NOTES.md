# #3614 - assert null/empty conditional cause shape

- Issue: https://github.com/weirdbricks/krikri/issues/3614

A native null/None condition has no SourceContext in real: the cause line
folds the ALLOW_BROKEN_CONDITIONALS help onto itself and drops the cause
Origin block; an empty top-level `that:` still prints the full Task
failed error chain. The whole-template `{{ none }}` also must not emit a
templating-delimiters deprecation (real raises the empty-conditional
error before that warning).
