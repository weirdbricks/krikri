# #2924 - a non-string listen: item is refused at load time

- Issue: https://github.com/weirdbricks/krikri/issues/2924
- Class: behaviour (load-time refusal, rc 4)

`listen` is a list of strings on Handler, so another item type refuses the
playbook instead of skipping the handler with a warning.
