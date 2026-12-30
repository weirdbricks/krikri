# #3688 - expandvars leaves an unterminated `${...` token untouched

- Issue: https://github.com/weirdbricks/krikri/issues/3688
- Class: engine (FilterCore.expandvars), found by the filter_core.cr audit sweep

## What diverged

Python's `posixpath.expandvars` matches `\$(\w+|\{[^}]*\}?)`: an unterminated
`${...` with no closing `}` consumes through end of string as one malformed
token and is returned verbatim, so a `$NAME` inside it is never expanded.
krikri emitted the `$`, advanced one character, and kept scanning, expanding
the inner `$HOME`. `{{ '${$HOME' | expandvars }}` gave `"${<HOME>"` on krikri
and `"${$HOME"` on ansible-core 2.21.6.

## Fixture

The issue's failing task, run against localhost. Since the malformed token is
never expanded, the expected transcript is independent of HOME.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
