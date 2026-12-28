# #3611 - config lookup: plugin-scoped options beyond ssh_executable/remote_tmp unsupported

- Issue: https://github.com/weirdbricks/krikri/issues/3611
- Class: tier 1 behaviour (spurious "No config definition exists" failure)

**What diverged.** `lookup('config', ..., plugin_type=..., plugin_name=...)`
only knew shell `remote_tmp` and connection/ssh `ssh_executable`. Real's
config manager registers every option definition a plugin class declares, so
any builtin plugin option (become/sudo's `become_user`, connection/local's
`pipelining`, shell/sh's `system_tmpdirs`, callback/default's
`display_skipped_hosts`, lookup/template's options, ...) resolves through its
env/vars/default layers and casts to its declared type. The missing definitions
made krikri fail those lookups with "No config definition exists".

The full ansible-core 2.21.6 builtin plugin definition set is now baked by
`scripts/gen_ansible_config_definitions.py` into
`src/krikri/ansible_plugin_config_definitions_data.cr`; resolution shares the
global definition env/vars/default/type casting and reports real's origin
labels (`default`, `env: NAME`, `var: NAME`). `env.txt` pins safe sudo/ssh
options to exercise the env layer without changing task output.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
