# #3694 - relpath mishandles relative inputs and empty paths

Issue: https://github.com/weirdbricks/krikri/issues/3694

Ansible's `relpath` filter wraps Python's `os.path.relpath`: an empty path
raises `no path specified`, and a relative path is resolved against the cwd
before being compared to an absolute `start` (so `'a' | relpath('/b')` from
`/tmp/audit_confirm` yields `../tmp/audit_confirm/a`). krikri delegated to
Crystal's `Path#relative_to`, which returns the relative `self` unchanged
against an absolute start and never rejects an empty path.
