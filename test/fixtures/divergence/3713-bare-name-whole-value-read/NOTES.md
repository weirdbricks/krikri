# Issue #3713

https://github.com/weirdbricks/krikri/issues/3713

`ExpressionReadPaths#record` dropped a bare-name whole-value read (`outer == []`)
instead of storing the documented `nil` whole-value marker. A template holding
`{{ d.a }}` and then `{{ d }}` therefore stayed narrowed to `d.a`: krikri's lazy
scope kept the sibling member `b` as raw stored text instead of rendering its
whole-value read, leaking `{{ lookup('pipe', 'false') }}` into the output and
succeeding where real ansible-core 2.21.6 renders the whole dict and fails on
the lookup.
