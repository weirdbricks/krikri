# 3936 - looped unreachable register aggregate diverges from real's result

- Issue: https://github.com/weirdbricks/krikri/issues/3936
- Class: tier 2 structured output (registered result payload)

A looped task whose every item fails at the ssh transport level registers the
loop aggregate. Real ansible-core 2.21.6's UnifiedTaskResult sets the
aggregate's `unreachable` to any(item.unreachable), exporting `unreachable:
true` while `failed` stays false (unreachable items do not count as failed)
and `msg` is "All items completed". krikri's aggregate omitted `unreachable`.
