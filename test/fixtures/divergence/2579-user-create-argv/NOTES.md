# #2579 - ansible.builtin.user create path: useradd argv and no_log

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** 2.21.6's generic `User.create_user_useradd` appends
flags in a fixed order and censors the `-p` hash out of the module's own
stdout. krikri appended `-p` after the name and re-inserted `-e` by
popping the last argument, so `expires` + `password` produced
`useradd ... <name> -p -e 2030-01-01 <hash>` (useradd read `-e` as the
password value); it also emitted the flags in a different order, dropped
`uid_min`/`uid_max` (`-K UID_MIN=...`/`-K UID_MAX=...`), omitted the
`password: NOT_LOGGING_PASSWORD` echo for an empty-string password, and
never applied AnsibleModule's no_log redaction to the command output.

The case runs a stub `useradd` that echoes its argv to stdout, so the
registered result carries the exact command ansible executes without
touching the host's account database.
