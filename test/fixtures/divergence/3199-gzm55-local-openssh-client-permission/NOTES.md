# #3199 - gzm55.local_openssh_client_permission: single-element non-string custom lookup result not unwrapped

- Issue: https://github.com/weirdbricks/krikri/issues/3199
- Role: `gzm55.local_openssh_client_permission` (ubuntu), round round29965766
- Class: behavioural bug - exit code differs: ansible=ok krikri=failed.

## What diverged

The role's `$HOME should be owned by the invoking user` task compares the
stat result's integer uid against `lookup('id', 'uid')`. The role-local
`id` lookup plugin returns a one-element list holding an integer
(`[os.getuid()]`). Ansible's `_invoke_lookup` cannot `",".join` a
non-string result and therefore unwraps a length-1 sequence to its element,
so `lookup('id', 'uid')` is the integer uid and `failed_when:` is False.

krikri's hand-rolled lookup dispatch kept that one-element result in
list form (`[1000]`) in its custom-python branch, so the comparison was
True and the task failed.

## Fix

The custom-python, aws_secret, onepassword and inventory_hostnames
branches now route their result shaping through the shared
`lookup_scalar_result` helper in `src/krikri/lookups/lookup_list.cr`,
which implements ansible's comma-join / single-non-string-element unwrap
convention.

## Case

`playbook.yml` runs the role's failing task verbatim through the role;
only the block's ssh-connection `when:` list and the two following
host-state file tasks are trimmed so the case runs read-only against
localhost. The role's `lookup_plugins/id.py` is shipped unchanged.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
