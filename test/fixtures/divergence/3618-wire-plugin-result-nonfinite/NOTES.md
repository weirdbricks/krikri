# 3618 - non-finite library-module result values

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: module result wire / Python json non-finite floats

## What diverged

A library module returning `float("inf")` (or NaN) made krikri's plugin result
serializer raise `Infinity not allowed in JSON`, turning an ok task into a
failure. Real ansible's Python json.dumps writes bare `Infinity`/`-Infinity`/
`NaN` tokens and the debug action prints `"r.val": Infinity`. krikri now emits
those tokens on the plugin result wire and the controller's bigint-aware parser
restores them to Float64.
