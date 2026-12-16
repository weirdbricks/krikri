# #2970 - no-log-undefined-gather

- Issue: https://github.com/weirdbricks/krikri/issues/2970

`no_log` is resolved up the parent chain (task, block, import line,
`roles:` entry, play); krikri only copied it from a block, so the other
levels printed secrets.
