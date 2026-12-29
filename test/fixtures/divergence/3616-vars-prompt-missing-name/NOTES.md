# #3616 - vars_prompt entry missing name key rejected

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real `_load_vars_prompt` requires every entry to contain a `name` key, with Origin at the
vars_prompt value.
