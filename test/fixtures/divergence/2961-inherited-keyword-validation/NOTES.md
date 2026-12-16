https://github.com/weirdbricks/krikri/issues/2961

Keywords written on a play or block are validated on each task that reaches
them (include statements too); a nearer writer's own value shadows them.
krikri ran the play-level `ignore_errors:` and block-level `debugger:`
(and several more keyword/level pairs) as if they were fine.
