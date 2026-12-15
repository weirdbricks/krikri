# #2867 - path_join rejects the removed variadic form

- Issue: https://github.com/weirdbricks/krikri/issues/2867

2.21's `path_join` signature is `path_join(paths)` (the piped value is the
only argument). krikri kept accepting `'/a' | path_join('b')` and silently
ignored the extra argument; real fails with Python's own arity TypeError,
wrapped as `The filter plugin 'ansible.builtin.path_join' failed: path_join()
takes 1 positional argument but 2 were given`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
