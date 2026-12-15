# #2946 - ansible.builtin.user: name the missing group in CPython set order

- Issue: https://github.com/weirdbricks/krikri/issues/2946

**What diverged.**

The user module's `get_groups_set` builds the whole membership set first
(`set(x.strip() for x in self.groups.split(',') if x)`) and only then walks
it calling `group_exists`, so when two or more requested groups are missing
the name it fails on is CPython's set-slot order of the declared list, not
the declared order. With `groups: [zzone1, zzone2, zzone3, zzone4]` real
ansible under `PYTHONHASHSEED=0` reports `Group zzone3 does not exist`;
krikri reported `zzone1`. `[zzone2, zzone1]` reports `zzone1` in real, so it
is not a first/last-member rule. The gate fails before `useradd`, so the
case needs no privileges.
