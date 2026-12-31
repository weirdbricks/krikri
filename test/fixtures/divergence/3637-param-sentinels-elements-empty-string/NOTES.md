# 3637 - param_sentinels.cr documentation drift

- Issue: https://github.com/weirdbricks/krikri/issues/3637
- Class: comment/code drift (stale 2.19 claim refuted by #3635)

## What diverged

`NONE_SENTINEL`'s comment claimed an empty string "coerces to an empty list
just fine" on 2.19.11. Issue #3635 refuted that on ansible-core 2.21.6:
`check_type_list('')` splits to `['']`, and an `elements: dict` list rejects
that member with the element-conversion wording this case pins.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
