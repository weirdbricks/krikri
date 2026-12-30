# 3726 - Shell.shlex_split strips backslash before $ inside double quotes

Issue: https://github.com/weirdbricks/krikri/issues/3726

## What diverged

Python `shlex.split` in posix mode only treats a backslash inside double
quotes as an escape before `"` and `\`. A backslash before `$` (or a backtick)
stays in the token, so real ansible's script action looks for
`files/b\$c.sh`. `Krikri::Shell.shlex_split` honored `$` and `` ` `` as
escapes too and dropped the backslash, looking for `files/b$c.sh` instead.

## Cause

`consume_double_quoted` in `src/krikri/shell.cr` checked a four-character
escape set (`\`, `"`, `` ` ``, `$`) rather than POSIX shlex's `\` and `"`.
