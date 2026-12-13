# 2744 - list-producing lookups miss lookup()'s comma-join / query()'s list

- Issue: https://github.com/weirdbricks/krikri/issues/2744

## What diverged

`items`, `list`, `lines`, `varnames`, `url`, `sequence` and `fileglob` are lookup plugins
that return a list. ansible-core's `_invoke_lookup` comma-joins an all-string
list for a plain `lookup()` and keeps the list for `query()`/`wantlist=True`.
krikri returned the list from a plain `lookup()` (items/list/lines/varnames/
fileglob) and returned the joined string under `query()` for url.

## What this case pins

One task per broken arm: items (two terms and one), list, lines, varnames, sequence,
`query('url', ...)` over a `file://` body, and fileglob with a single-match
pattern (so readdir order cannot leak into the transcript).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
