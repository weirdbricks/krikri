# 3754 - resolve_remote_tmp applies 0700 to every created component

Issue: https://github.com/weirdbricks/krikri/issues/3754

Python's `os.makedirs(path, mode=0o700)` applies the mode only to the leaf
`mkdir`; intermediate components are created with the default `0o777 & ~umask`.
With umask 002 real creates `~/.ansible` as 0775 and `~/.ansible/tmp` as 0700,
while krikri created both as 0700. A `get_url` task resolves remote tmp on a
cold home; `stat` then reports both directory modes.
