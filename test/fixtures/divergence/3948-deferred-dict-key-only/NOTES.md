# #3948: join/reverse over a dict resolve deferred values they never read

Issue: https://github.com/weirdbricks/krikri/issues/3948

Python/Jinja `join` and `reverse` over a dict iterate its keys only, so the
deferred value of `a` must never render. krikri's undefined-propagation hook
resolved the dict's values and failed the task on `undef_member`; it now hands
these key-only filters the dict's key list instead.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
