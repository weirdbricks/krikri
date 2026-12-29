# 3627 - mixed string and non-string param keys in one args mapping

- Issue: https://github.com/weirdbricks/krikri/issues/3627
- Class: module-arg parsing edge (non-string YAML keys)

## What diverged

Real ansible's task-args finalization sorts the args keys; a string key mixed
with a non-string key raises `<` not supported between instances of
'_AnsibleTaggedStr' and '<type>' under Finalization of task args, before any
module or action validation. krikri stringified the keys and ran validation.
