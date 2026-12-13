# #2579 - ansible.builtin.user: groups/group value shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.**

1. `groups: " "` is a one-element list whose entry strips to the empty
   group name; real keeps it (`if x` tests the unstripped piece) and
   fails `Group  does not exist`. krikri's whitespace-aware `presence`
   dropped it and created the account.
2. `group: ""` is `is not None`, so real fails `Group  does not exist`;
   krikri skipped the check.
3. `groups: 0` on an existing account is resolved by
   `get_groups_set(names_only=True)` through `grp.getgrgid()` to the
   group NAME, so real runs `usermod -G root root`; krikri validated the
   text with `getent group 0` (no match) and failed.

The usermod stub absorbs the modify (gid 0 is root on every Linux) and
echoes the argv into the registered stdout.
