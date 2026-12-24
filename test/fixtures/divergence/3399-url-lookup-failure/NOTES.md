# 3399 - engine url lookup swallowed fetch failures

- Issue: https://github.com/weirdbricks/krikri/issues/3399

## What diverged

`LookupPlugins.fetch_url_lines` (the engine/`query()` arm of the `url`
lookup) wrapped its whole body in a bare `rescue nil`. A missing
`file://` target raised a `LookupError` whose message real ansible
fails the task with; the outer rescue swallowed it and the caller
returned a nil value instead. The same rescue turned every non-2xx
response into nil, where real fails the task with
`Received HTTP error for <url>: HTTP Error <code>: <reason>`
(verified live against ansible-core 2.21.6, the shape the hand-rolled
evaluator's `lookup_scalar.cr` already raises), and connection
failures into nil where real fails with
`Failed lookup url for <url>: <urlopen error [Errno 111] Connection refused>`
(likewise live-verified).

## What this case pins

The one failure shape that is host independent and needs no live
server: a `file://` URL naming a path that does not exist. Both
engines fail the debug task with urllib's ENOENT wording, and the
full transcript at the scratch `<WORK>` root is identical.

The HTTP-status shape is covered by the sibling hand-rolled arm and
is not replay-stable here (the reason phrase for a 404 differs by
server); this case pins the swallowed-raise mechanism itself through
the file: branch that already raised in the code before the fix.
