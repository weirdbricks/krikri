# #3589 - pause/add_host handlers run on every host; handler include_tasks not grouped

- Issue: https://github.com/weirdbricks/krikri/issues/3589
- Task: `pause:`/`add_host:`/`run_once:` handlers and an `include_tasks:` handler on two hosts
- Class: tier 1 behaviour (handler ran on every host instead of once; duplicate include lines)

**What diverged.** The linear strategy runs a handler once per play when its
action bypasses the host loop (`pause`, `add_host`) or sets `run_once:`, on
the first host that would actually execute it; the remaining hosts get no run
and no recap counts (an implied bypass does not copy `register:`, an explicit
`run_once:` does). krikri ran such handlers for every notified host. A handler
`include_tasks:` notified on several hosts is grouped by Ansible's IncludedFile
into one `included: <file> for h1, h2` line (hosts with a different file stay
separate lines) and its included tasks run in lockstep; krikri printed one
line per host and ran each host's included tasks separately. Skipped
non-loop handlers also never registered their skipped result.

**Fixture.** Three plays on `h1,h2`: every handler kind notified on both hosts
(pause, add_host, run_once, listen, loop, when:false, same/different/looped
include, register), a handler notified only by the second host, and
`force_handlers: true` after a failure on the first host (whose handler
include tasks still run under real ansible).
