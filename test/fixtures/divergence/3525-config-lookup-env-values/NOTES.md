# 3525 - config lookup answered the env var's name

- Issue: https://github.com/weirdbricks/krikri/issues/3525

## What diverged

`lookup('config', ...)` returned the NAME of the environment variable
whenever that variable was set (`ANSIBLE_FORKS=7` gave `ANSIBLE_FORKS`).
The env-layer lookup picked the matching name and then used it as the
value. Real ansible-core 2.21.6 answers the value, cast through the option's
declared type, and when an option has several env names the last one set
wins (EDITOR outranks ANSIBLE_EDITOR).

## What this case pins

One option of each type set through the environment: a string (EDITOR,
with both names set), an integer, a boolean, a float, a list (quotes and
spaces around the commas), a string holding quotes, commas and a `~`, a
pathspec with a relative entry, and a path with `~`. Both `~` and the
relative path resolve against the case's own scratch HOME and working
directory, so the transcript does not depend on the machine.
