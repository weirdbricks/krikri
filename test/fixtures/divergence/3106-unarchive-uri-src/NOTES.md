# #3106 - unarchive refuses a URI src when remote_src is falsy, before its dest gate

- Issue: https://github.com/weirdbricks/krikri/issues/3106
- Class: tier-1 behaviour (task failure vs success), found in the issue's
  own kpg byte-comparison matrix (get_url / shared redirect handling,
  post-HTTP-308 axes)

## What diverged

Real's unarchive ACTION plugin gates `src:` itself when remote_src is
falsy: `'://' in source` raises
`Unsupported option, an URI src (<url>) is only supported when remote_src is
True` (the url through mask_url), and that check sits BEFORE the
dest-existence gate - a missing dest does not change which failure is
reported. This engine downloaded the URL (its fetch_file equivalent ran
regardless of remote_src) and reported `changed` where real failed the
task.

Verified against ansible-core 2.21.6 (the #3106 kpg matrix).

## Fixture

The dest directory is deliberately never created (pinning the gate order),
and the URL's port is dead by design: real never contacts it, and a
pre-fix engine that fetched the URL instead reported the connection
refusal.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
