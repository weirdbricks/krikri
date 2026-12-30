# #3751 - chdir error errno misreported ENOTDIR as ENOENT

- Issue: https://github.com/weirdbricks/krikri/issues/3751
- Class: `ansible.builtin.command` chdir failure detail

`BasePlugin#chdir_error_detail` decided the errno from `File.exists?`, so a
`chdir:` path with a regular-file component (`priv.pem/sub`) reported
`[Errno 2] No such file or directory` where real ansible's `os.chdir` raises
and reports `[Errno 20] Not a directory`. The detail now takes the errno from
the actual path lookup.

`expected.out` was captured from ansible-core 2.21.6, never from krikri.
