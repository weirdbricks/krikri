# #3904: join/list/sort/map over a dict must not resolve deferred values

Issue: https://github.com/weirdbricks/krikri/issues/3904

Python/Jinja iterate a dict's keys only for join, list, sort and map, so the
deferred value under `a` must never render. krikri's undefined-propagation
hook and `list` wrapper resolved the dict's values and failed the tasks; the
key-iterating filters now receive the dict's key list instead. Reading the
values (`u.values()`) still fails on the deferred member.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
