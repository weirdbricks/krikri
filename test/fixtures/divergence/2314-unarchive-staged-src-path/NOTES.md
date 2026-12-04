# #2314 - unarchive: the failing task names the path the play wrote, not the staged copy

- Issue: https://github.com/weirdbricks/krikri/issues/2314
- Role: `cloudalchemy.systemd_exporter` (rocky host, round `logs___1796375226`)
- Class: output gap (the failing task's `[ERROR]` chain and fatal result)

## What diverged

The role's "Unpack systemd_exporter binary" runs `unarchive` with
`delegate_to: localhost` on an archive an earlier `get_url` downloaded to
`/tmp`. Real ansible's unarchive action plugin hands the MODULE a copy of that
archive, staged as `join_path(shell.tmpdir, 'source')` - and it stages on a
local connection too, where the "transfer" is just a controller-side copy - so
the module's failure names the staged file:

```
failed to unpack /home/<user>/.ansible/tmp/ansible-tmp-<...>/source to /tmp
```

krikri kept the path the play wrote and printed it instead:

```
failed to unpack /tmp/systemd_exporter-0.4.0.linux-amd64.tar.gz to /tmp
```

The same path was wrong in two more places of the same result:
`extract_results.cmd`'s `-f` argument and the result's own `src`, both of which
real reports as the staged copy.

## What this case pins

The role's task, adapted as described in the playbook's own header
(`delegate_to: localhost`/`become: false` dropped - the replay is already a
local run and real stages either way - the get_url download replaced by a
base64 seed of the archive checked in here, and `dest:` a symlink to the unpack
directory so real's closing `add_path_info(dest)` lstat()s the link - its fixed
mode/size/state - instead of a scratch directory whose own `size` is the
recording filesystem's).

The archive's own contents are not what the round's host failed on: the round
failed because it is a container whose user namespace cannot `chown` to the
uid (3434) the real release tarball records, which no recording can reproduce.
This archive carries a hardlink member whose target is not in the archive,
which fails the same extraction step (`rc: 2`, the `failed to unpack` message,
the same `res_args`) for root and for an unprivileged user alike.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. `archive.b64` is the fixture archive, not a recording.
The per-task staging directory name and the home above it are normalized by
`Krikri::DivergenceTranscript` (see the corpus README): the name is drawn at
random on every run, and real resolves `~` for it from the passwd entry rather
than `$HOME`, which a replay's scratch HOME would otherwise move.
