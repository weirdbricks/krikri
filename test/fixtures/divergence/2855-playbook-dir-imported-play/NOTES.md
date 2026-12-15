# #2855 - playbook_dir must follow the file that DEFINED an imported play

- Issue: https://github.com/weirdbricks/krikri/issues/2855

**What diverged.** The entry playbook imports `sub3/lookup.yml`, whose play
does `lookup('file', 'payload.txt')` against `sub3/payload.txt`. Real
ansible's PlaybookExecutor sets the loader basedir per play from the play's
own `_included_path` (the directory of the file the play was loaded from),
so `playbook_dir` is `<work>/sub3` and the lookup resolves beside the
imported play. krikri kept one run-wide `playbook_dir` (the entry
playbook's directory), so the same lookup failed with "Unable to access the
file 'payload.txt'".

The play prints `playbook_dir | basename` alongside the lookup so the
magic variable itself is pinned too, not just the path resolution.
