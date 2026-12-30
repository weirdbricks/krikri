Issue: https://github.com/weirdbricks/krikri/issues/3771

The eager pre-upload pass books a host UNREACHABLE before execute_task
runs. When the task has `ignore_unreachable: true`, krikri only removed
the host from the unreachable set and never registered the task result -
a later `debug: var: r` saw `r` undefined instead of ansible's
UnifiedTaskResult built from AnsibleConnectionFailure (changed: false,
exception: "(traceback unavailable)", failed: false, msg: "...",
unreachable: true).
