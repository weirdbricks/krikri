# #2579 - ansible.builtin.user: missing-homedir creation mode and chown

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What is verified here.** The in-process corpus cannot prove two halves of
the missing-home tail, because both need a root target:

1. `create_homedir()` copies `/etc/skel` and then chmods the new home to
   `/etc/login.defs`' HOME_MODE (or 0777 & ~UMASK, falling back to 0755).
   krikri used to hardcode 0700 - identical on this Debian dev box
   (HOME_MODE 0700) but 0755 apart on Ubuntu, and a later `stat` sees it.
2. `chown_homedir(info[2], info[3], user.home)` runs after the account
   exists and chowns the tree to the account's uid and PRIMARY GID;
   as root it succeeds, as the suite user it fails with `[Errno 1]
   Operation not permitted: '<path>'`.

The same tail is what #2280 needed for system accounts with no home
directory. In-process the mode derivation is pinned by
`test/unit/user_state_test.cr` (`.home_mode`) and the failure shape by
`2579-user-home-empty`, so the real-host replay only has to confirm the
two engines agree on the created home's mode/owner line above.

The other host-only half of this issue's fix is NSS-backed shadow data:
`getent shadow <name>` (what real's getspnam() walks) is exercised
in-process against a fake getent by
`test/integration/user_param_coverage_test.cr`; a real SSSD/LDAP account
would only exist on a directory-backed host.
