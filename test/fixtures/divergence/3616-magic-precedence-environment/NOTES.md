# #3616 - magic vars merge after extra vars; environment keyword magic

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: real merges _get_magic_variables after extra vars, so magic keys win
  over -e; inventory_hostname/inventory_hostname_short/group_names live at
  the host-vars tier so play/task/role/vars_files/extra vars override them.
  The environment magic var is always set unconditionally from the merged
  play/block/task environment: keyword (values rendered), overriding a
  user-defined environment var and defaulting to [] when unset.

**What diverged.** apply_host_magic_vars ran before @extra_vars and assigned
identity vars unconditionally; environment was only defaulted when absent.
Magic now re-applies after extra vars (identity fill-only, other keys
overwrite), identity is laid at host-vars tier, and environment is rendered
as the merged list of keyword layers unconditionally.
