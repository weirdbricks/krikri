# #2594 - an import target that exists but cannot be read

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks: sub` where sub is a directory

**What diverged.** DataLoader.load_from_file turns the OSError into one
"[ERROR]: An error occurred while trying to read the file ..." line
(rc=4). krikri's generic per-task rescue degraded it into a
"Warning: Skipping task" and exited 0.
