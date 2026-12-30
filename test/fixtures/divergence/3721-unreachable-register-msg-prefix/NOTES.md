Issue: https://github.com/weirdbricks/krikri/issues/3721

The lazy dispatch path (reached here because the `port:` keyword skips the
eager pre-upload pass) built an unreachable result whose msg was just the
transport error with no "Task failed: " prefix. The console block recomposed
it from stderr and matched, but `register: r` stored the bare msg, so the
debug task diverged from ansible-core's AnsibleTaskError-wrapped message.
