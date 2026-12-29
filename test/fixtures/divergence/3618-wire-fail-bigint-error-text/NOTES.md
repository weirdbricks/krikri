# 3618 - bigint fail msg error header sentinel

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: action error text / bigint sentinel decode

## What diverged

`fail: msg: 123456789012345678901234567890` kept the internal
`\uE000bigint:` sentinel in the `[ERROR]: Task failed: Action failed: ...`
header while the fatal JSON and registered `rf.msg` printed the bare digits.
The fail action now supplies the decoded digits as the block detail without
changing the stored JSON value.
