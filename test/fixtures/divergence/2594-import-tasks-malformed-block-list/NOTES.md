# #2594 - a non-mapping entry inside an imported block

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` target with `- block:` whose body holds a scalar

**What diverged.** load_list_of_tasks asserts on the block's inner list;
Block._load wraps it as the malformed-block parser error naming the
ORIGINAL tagged list (class `..._AnsibleTaggedList`) and pointing the
Origin at the `block:` mapping (rc=4). krikri warned "Task must be a
YAML mapping" for the inner entry and exited 0.
