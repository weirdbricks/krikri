# #3873 - directory X-bit symbolic resolution drops st_mode type bits in the apply_owner_group_mode path

- Issue: https://github.com/weirdbricks/krikri/issues/3873
- Module: `ansible.builtin.copy` (`directory_mode:` shared
  BasePlugin#apply_owner_group_mode)

## What diverged

`BasePlugin#apply_owner_group_mode_chmod` resolved a symbolic mode against
`lstat_mode_bits` (masked with 0o7777), so `resolve_symbolic_mode`'s
`(current & S_IFMT) == S_IFDIR` check could never fire. basic.py's
`_symbolic_mode_to_octal` keeps the raw `stat.st_mode` for the whole walk, so
`X` applies to a directory even after an earlier clause (`a-x`) removed its
execute bits. The copy task creates the dest directory and applies
`directory_mode: "a-x,u+X"`; real ansible sets owner execute (0744 under umask
022) and writes the file, while krikri left 0644 and then failed to write its
temp file inside the non-executable directory.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
