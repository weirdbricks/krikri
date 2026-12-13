# #2555 - copy's content-with-a-directory-dest failure is action-level

- Issue: https://github.com/weirdbricks/krikri/issues/2555
- Module: `ansible.builtin.copy`
- Class: output + result shape (the `[ERROR]` chain and the registered dict)

## What diverged

`copy: {content: ..., dest: <a directory>}` fails inside copy's
controller-side ACTION plugin (copy.py's `_run` arg validation for a
trailing "/", `_copy_file`'s exists-and-isdir branch otherwise), which
RETURNS a failed result instead of raising. ansible-core 2.21.6 renders
that as `[ERROR]: Task failed: Action failed: can not use content with a
dir as dest`; krikri printed `Module failed:` (the module-API wrapper) for
both routes and registered a `"diff": []` even on the trailing-slash route,
which in real fails before `_copy_file` ever seeds `diff`:

```
real  : "msg": "{\"changed\": false, \"failed\": true, ..., \"msg\": \"can not use content with a dir as dest\"}"
krikri: "msg": "{\"changed\": false, \"failed\": true, ..., \"msg\": \"can not use content with a dir as dest\", \"diff\": []}"
```

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
