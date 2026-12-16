# #2924 - listen: on a static import_tasks is refused as a TaskInclude attribute

- Issue: https://github.com/weirdbricks/krikri/issues/2924
- Class: behaviour (load-time refusal, rc 4)

`TaskInclude` carries no `listen` outside a handler, and the refusal comes
before the imported file is resolved, so a missing file does not win.
