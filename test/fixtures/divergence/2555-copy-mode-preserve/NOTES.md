# #2555 - `mode: preserve` takes the controller source's own mode

- Issue: https://github.com/weirdbricks/krikri/issues/2555
- Module: `ansible.builtin.copy`
- Class: file-attribute state (+ the result's `mode` field)

## What diverged

copy's action plugin replaces `mode: preserve` with the numeric bits of the
file it is about to send (`copy.py:250-254`): the local `src:` file's own
mode, or `0600` for a bare `content:` task (the controller-side
`tempfile.mkstemp`). krikri handed the literal string "preserve" to its own
mode parser, which matched neither the octal nor a usable symbolic form and
silently did nothing, so the dest kept its creation mode:

```
real  : pres_content.txt 0600   pres_src.txt 0640
krikri: pres_content.txt 0664   pres_src.txt 0600 (the existing dest's mode)
```

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
