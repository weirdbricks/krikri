# #2921 - sibling `args:` on an include directive is validated

- Issue: https://github.com/weirdbricks/krikri/issues/2921
- Class: behaviour (tier 1: exit code; the real run aborts at parse)

**What diverged.** ansible's `TaskInclude.check_options` inspects
`task.args` AFTER `ModuleArgsParser` has folded the task's sibling `args:`
mapping into it, so an unsupported option written there is a load-time
refusal:

    [ERROR]: Invalid options for include_tasks: chdir

with the statement's Origin, rc=4 and no play output. krikri validated only
the directive's own mapping (`include_tasks: {file: ..., chdir: ...}`), never
read the sibling `args:` key, and ran the include (rc 0).

**Why.** krikri now mirrors real's merge: the sibling's keys seed the
directive's argument set and the directive's own keys win, so the same
checks see the same options. The merge also carries what real lets `args:`
supply, `file:` when the directive names none and a whole `apply:` mapping.
