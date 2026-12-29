# #3651 - path tests use os.stat wording/int acceptance instead of per-test lstat

Issue: https://github.com/weirdbricks/krikri/issues/3651

Ansible's path tests in `plugins/test/files.py` map `link`/`link_exists`
through `os.path.islink`/`lexists` and `mount` through `ismount`, whose
`os.lstat` rejects integer operands with `lstat: path should be string,
bytes or os.PathLike, not <type>`. `exists`/`file`/`directory`/`same_file`
go through `os.stat`, which accepts integer file descriptors and reports the
`stat: ... or integer` wording. `same_file` also requires its `f2` argument
before validating the first operand, raising `samefile() missing 1 required
positional argument: 'f2'` when omitted.
