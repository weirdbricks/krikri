# #3616 - ansible_group_priority ignored and leaked as a host var

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: inventory group ordering / `ansible_group_priority`

**What diverged.** Inline `[group:vars] ansible_group_priority` was stored as
an ordinary group var, so it leaked onto hosts as `ansible_group_priority`
and group ordering ignored it (krikri chose `group_vars/zgroup.yml` over
`group_vars/agroup.yml`, real chose `from_a`). Group priority is now consumed
by `HostGroup#set_variable` the way real's `Group.set_variable` does:
`ordered_group_names` sorts by (depth, priority, name) and the variable is
never copied onto hosts. Priority in a `group_vars/` file itself is still a
normal var in real, so that behavior is kept.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
