# #3177 - unarchive: relative-dest warning lost on a module-level missing-src failure

- Issue: https://github.com/weirdbricks/krikri/issues/3177
- Role: `hax0rbana_adam.djbdns` (ubuntu host, round `logs___1797898963`)
- Class: check-mode output gap (missing `[WARNING]` line)

## What diverged

The role's "Decompressing source code" task unarchives
`./djbdns-1.05.tar.gz` into `dest: .` with `remote_src: true`. In check
mode the archive was never downloaded, so the module's own src check fails
with "Source './djbdns-1.05.tar.gz' does not exist".

Real ansible's unarchive module `main()` warns about a relative destination
before that src check, so the failure result still carries:

```
[WARNING]: Relative destination path '.' was resolved to absolute path '<WORK>'.
```

krikri attached the warning only to results returned by the extraction body,
so the missing-src failure dropped it.

## What this case pins

The role's failing task copied verbatim, run against localhost, under
`--check` (flags.txt). `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
