# #2764 - a relative file:// URL fails in the url lookup

- Issue: https://github.com/weirdbricks/krikri/issues/2764

**What diverged.** ansible.builtin.url hands every term to `open_url`, so
`file://body.txt` reaches urllib's file handler, which reads the authority as
a HOST: the path is empty and the open fails
(`<urlopen error [Errno 2] No such file or directory: ''>`). krikri
special-cased the scheme by stripping `file://` and reading the rest as a
path, so the relative form silently worked - a deliberate offline-testing
extension that real ansible does not have. The absolute `file:///abs/path`
form (and `file://localhost/abs/path`) works on both engines and is what
existing tests now use.

**Fixture.** The first task reads the body through
`'file://' + playbook_dir + '/body.txt'` (three slashes after rendering) and
succeeds; the second passes the same file as `file://body.txt` and fails with
urllib's chained error.

**Capture note.** `PYTHONWARNINGS=ignore` for the box's
`CryptographyDeprecationWarning`, as in the other Python-starting cases.
Everything else is real ansible-core 2.21.6's own transcript.
