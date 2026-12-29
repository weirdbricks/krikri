# #3616 - vars_prompt field template referencing undefined var refuses rc=1

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real templates the whole vars_prompt structure at play start; an undefined reference in
`default:` raises `'nope' is undefined` with Origin at the field value and rc=1.
