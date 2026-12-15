# #2866 - realpath resolves a path that does not exist

- Issue: https://github.com/weirdbricks/krikri/issues/2866

Real's `realpath` is `os.path.realpath` (non-strict): it resolves the part
of the path that exists and appends the rest lexically, so `/tmp/../tmp/x`
is `/tmp/x` even when `x` does not exist. krikri called Crystal's
`File.realpath`, which fails with ENOENT. The fix resolves the longest
existing prefix and walks the remaining components normpath-style.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
