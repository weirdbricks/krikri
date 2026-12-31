
- Issue: https://github.com/weirdbricks/krikri/issues/3822
- Diverged: `{{ [{'a':1}] | sum(attribute=none) }}` failed here with
  "object of type 'dict' has no attribute 'None'" because the explicit `none`
  was stringified into a bogus attribute name.
- Why: Jinja's `sync_do_sum` defaults `attribute` to `None`; an explicit
  `none` therefore means no attribute and the items must be reduced directly
  from the default start `0`. The dict operand then fails in CPython's own
  `sum()` with the unsupported-`+` wording shown by real ansible-core 2.21.6.
- Fix: the krikri-jinja `sum` override treats a `Nil` attribute as omitted and
  strips the consumed `attribute` kwarg before delegating, so the engine's own
  `sum` cannot bind or stringify it again. The hand-rolled FilterEngine's
  quoted-string kwarg parser already ignores unquoted `none`, so it already
  treats the attribute as omitted.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.