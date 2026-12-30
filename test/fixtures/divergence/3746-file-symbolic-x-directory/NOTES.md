# #3746 - file: symbolic mode X ignores target-directory status

Issue: https://github.com/weirdbricks/krikri/issues/3746

Ansible's `_get_octal_mode_from_symbolic_perms` sets
`apply_X_permission = is_directory or has_x_permissions`, so symbolic `X`
sets execute bits on a directory even when its current mode has none.
krikri's `BasePlugin#symbolic_perms_to_bits` checked only the current
execute bits, leaving a `0400` directory at `0644` where ansible sets it to
`0755`.
