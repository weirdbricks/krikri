# #2873 - vaulted_file on a missing file raises real's error

- Issue: https://github.com/weirdbricks/krikri/issues/2873

Real's `vaulted_file` opens the path and re-raises any OSError as its own
failure, so `/nope` fails the task with
`The test plugin 'ansible.builtin.vaulted_file' failed: Cannot test if the
file '/nope' is a vault: [Errno 2] No such file or directory: b'/nope'`.
krikri read the file through `rescue nil` and returned `false`, silently
answering a different question. The fix raises for a missing file on both the
`{{ }}` test path (ConditionalEvaluator) and the engine test registration.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
