# #3353 - looped handler binds `item` under a custom `loop_control.loop_var`

- Issue: https://github.com/weirdbricks/krikri/issues/3353
- Class: output gap (loop variable binding in a looped handler)

**What diverged.** A looped handler with `loop_control.loop_var: myvar`
bound the item under BOTH `myvar` and `item`; real ansible binds it ONLY
under the custom name (`item` stays undefined - the regular-task loop path
already followed that rule). The handler's `debug:` therefore printed
`item=x` where real prints `item=MISSING`.

**Fixture.** Minimal repro of the binding rule; `expected.out` captured
from pinned ansible-core 2.21.6.
