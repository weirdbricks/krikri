# #2701 - copy: remote_src directory with checksum skips validation

- Issue: https://github.com/weirdbricks/krikri/issues/2701
- Playbook: hand-written repro against ansible-core 2.21.6 on this host

**What diverged.** `copy` with `remote_src: true`, a DIRECTORY `src` and
any truthy `checksum:` reported changed/ok in krikri. Real runs the copy
module and its checksum check hashes the source only `if os.path.isfile(src)`,
so for a directory `checksum_src` stays Python `None` and every supplied
value fails - even one matching a file inside the tree, and `"None"`
itself:

```
fatal: [localhost]: FAILED! => {"changed": false, "checksum": null,
 "expected_checksum": "<given>", "msg": "Copied file does not match the
 expected checksum. Transfer failed."}
```

The failure precedes every dest/extraction step, so nothing is created, and
it applies with or without a trailing `/` on `src` and in `--check` too (the
action plugin hands a remote_src task straight to the module). An empty or
null `checksum:` is Python-falsy and behaves as absent in both engines.

The LOCAL-src tree copy is different and was pinned too: its per-file module
call keeps the user's checksum, so a file that has to be written fails with
THAT file's sha1 under `checksum` (and `diff: []` from the action plugin);
files whose content already matches take the file-module path, which drops
the checksum, and `--check` returns before any transfer - all `ok`/changed
in real and now in krikri.

**Fix.** `plugins/copy.cr`: `checksum_mismatch_failure` takes a nilable
actual hash (nil renders as `checksum: null`); `handle_directory_copy`
validates a remote_src directory's checksum before creating anything, and
its local per-file write path validates each transferred file's hash.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
