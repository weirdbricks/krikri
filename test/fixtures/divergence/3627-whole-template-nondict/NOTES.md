# 3627 - whole-template string args resolving to a non-dict

- Issue: https://github.com/weirdbricks/krikri/issues/3627
- Class: module-arg finalization edge (whole-template free-form string args)

## What diverged

When a whole-template free-form arg string renders to a str (not a dict), real
ansible's TaskArgsFinalizer fails with `Task args must resolve to a 'dict' not
'str'.` under `Finalization of task args for 'ansible.builtin.debug' failed.`
krikri instead re-parsed the rendered text as k=v and reported an unsupported
raw-param action error.
