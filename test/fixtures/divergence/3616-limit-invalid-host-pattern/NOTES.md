# #3616 - invalid `~regex` `--limit` crashes instead of controlled error

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: `--limit` pattern validation

**What diverged.** An invalid `~(` limit exploded with a Crystal stack trace
instead of real's one-line `[ERROR]: Invalid host list pattern: ~(` on
stderr with exit 1. The limit resolution path now reports the same
controlled error before any play output, in the normal and listing modes.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
