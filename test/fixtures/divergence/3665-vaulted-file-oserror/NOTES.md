# 3665 - vaulted_file rescues only missing-file errors

- Issue: https://github.com/weirdbricks/krikri/issues/3665

Real's `vaulted_file` wraps `open(...)` in `except OSError` and re-raises any
failure as `Cannot test if the file ... is a vault: <OSError>`, so a
directory (or permission-denied) path fails the task with
`[Errno 21] Is a directory: b'/tmp'`. krikri caught only `File::NotFoundError`,
letting the read error escape unwrapped.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
