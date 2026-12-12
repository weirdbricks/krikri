# #2557 - synchronize diff payload and module pre-run guards

- Issue: https://github.com/weirdbricks/krikri/issues/2557
- Class: krikri `ansible.posix.synchronize` action plugin / module binary

The kpg playbook corpus runs every playbook with `--diff` (the round
harness's default). In diff mode Ansible's synchronize module attaches the
rsync itemize output as `diff: {prepared: <out_clean>}` and the callback
prints that block ahead of the task status; krikri computed the same `msg`
and `stdout_lines` but never attached `diff`, so every changed (or even
idempotent) synchronize task diverged under `--diff`.

While reviewing the module against ansible.posix 2.1.0's
`synchronize.py`, other pre-run behaviours turned out to be missing:

- two `rsync://` endpoints fail with `either src or dest must be a
  localhost` and `rc: 1`, before any cmd is built;
- a `link_dest:` whose absolute path prefixes the destination's own
  directory fails with the recursion message (both the check and Python's
  `os.path.dirname`/`abspath` trailing-slash semantics differed);
- `ssh_connection_multiplexing: true` keeps ssh's control socket, i.e.
  omits the default `-S none` from `--rsh`;
- `ansible_rsync_path` reaches the module as `_local_rsync_path` and picks
  the binary that is resolved and reported in `cmd`;
- an `rsync_opts:` element that is the empty string is warned about,
  keeps the doubled space in the reported `cmd`, and is dropped from the
  actual exec (real passes the joined string through `shlex.split`);
- a negative `rsync_timeout` is a truthy int, so `--timeout=-5` is emitted;
- an `rsync://` URL on either end means no `--rsh` is needed.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 and the ansible.posix 2.1.0 collection, the version the
repo's baked argspec/deprecation tables target (the capture HOME hides
`~/.ansible/collections`, so `expected.out` was regenerated with
`ANSIBLE_COLLECTIONS_PATH` pointing at that 2.1.0 tree; an unrelated 2.2.2
copy in the developer's site-packages would otherwise be picked up and
would not emit the module's `to_bytes`/`to_native` import deprecations).

The first synchronize task suppresses its own diff (`diff: false`) so the
changed rsync output - whose byte counts and speedup are timing-dependent -
never reaches the transcript; the idempotent rerun then registers the empty
`prepared` diff this issue is about.
