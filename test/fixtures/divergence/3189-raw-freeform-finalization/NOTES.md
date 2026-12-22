# Issue #3189: raw free-form arg finalization error naming.
- Issue: https://github.com/weirdbricks/krikri/issues/3189
- Role: gzm55.ssh_pubkey_login (tasks/ssh-copy-id.yml)
- Class: check-mode output - krikri aliases raw internally onto shell, so the
  finalization failure named 'ansible.builtin.shell' / 'cmd' at the module key
  instead of ansible's 'ansible.builtin.raw' / '_raw_params' at the free-form
  value token.
