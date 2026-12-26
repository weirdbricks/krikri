# #3567 - undefined lookup term inside a block tag

- Issue: https://github.com/weirdbricks/krikri/issues/3567
- Task: a module argument with `{% %}` and a lookup whose term is undefined
- Class: tier 1 (structured failure output)

**What diverged.** The strict-undefined probe is skipped for text carrying a
lookup (it must not run it twice), so the engine's own error left task-arg
finalization unwrapped: `line 0: 'nope' is undefined` under "Action failed",
"Module failed" or a bare "Task failed", instead of ansible's finalization
chain.
