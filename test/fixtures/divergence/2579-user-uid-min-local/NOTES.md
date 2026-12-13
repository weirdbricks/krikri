# #2579 - ansible.builtin.user: uid_min/uid_max with local: true

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** 2.21.6's `User.__init__` rejects `uid_min`/`uid_max`
together with `local: true` (`'uid_min' can not be used with 'local'`,
then uid_max). krikri never read either option.
