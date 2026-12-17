# 2982 - a task name with YAML-escaped quotes lost its failure chain and warning Origin

- Issue: https://github.com/weirdbricks/krikri/issues/2982
- Role: `andock-ci.build` (ubuntu), round round29957740, krikri 0.9.3921.

## What diverged

The task name is a YAML double-quoted scalar containing an escaped quote
(`\"{{ git_target_repository_path }}\"`). The task fails when finalizing
its `command` args because `git_target_repository_path` is undefined.

Real ansible prints the three-level `[ERROR]` chain for a named task
(task level at the `name` key, finalization level at the module key,
innermost resolution error at the `_raw_params` value), and the
`[WARNING]: Encountered 1 template error.` block's Origin points at the
name value's opening quote.

krikri compared the raw source scalar (still carrying `\"`) with the
parsed `task.name` (literal `"`), failed to find the `- name:` line,
treated the task as nameless, collapsed the chain to two levels and
printed the warning with no Origin at all.

## Case

The failing task copied verbatim from the role's tasks/main.yml into a
standalone playbook, run under `--check`.
