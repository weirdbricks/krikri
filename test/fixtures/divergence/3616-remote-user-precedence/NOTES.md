# #3616 - remote_user keyword is fill-if-absent, variables win

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: real's remote_user: keyword supplies ansible_user only when no
  variable layer defines ansible_user or the legacy ansible_ssh_user alias;
  otherwise inventory/play/task/extra vars win (with alias synthesis
  copying the winning spelling to both).

**What diverged.** apply_connection_user_and_extra_vars unconditionally wrote
vars_context["ansible_user"] from task/play remote_user, clobbering variable
layers. It now fills only when neither user spelling is present, after extra
vars.
