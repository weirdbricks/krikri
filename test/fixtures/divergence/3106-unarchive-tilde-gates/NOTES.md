# #3106 - unarchive's `~` gates resolve the passwd home, the module re-resolves $HOME

- Issue: https://github.com/weirdbricks/krikri/issues/3106
- Class: tier-1 behaviour (task outcome and failure text), found in the
  issue's own kpg byte-comparison matrix (get_url / shared redirect handling,
  post-HTTP-308 axes)

## What diverged

Real's unarchive ACTION plugin expands `dest:`/`creates:` with
`ActionBase._remote_expand_user` (`echo ~<remote_user>` - the TARGET's passwd
entry of the remote/become user; `ShellBase.expand_user`: "We just ignore
$HOME"), while the module it then hands the RAW values to re-expands them
with `os.path.expanduser` ($HOME) through its `type: path` argspec. Two
homes for one param:

- `creates: "~/kpg-u-creates"` stops the run only when the marker sits in
  the PASSWD home - a marker under $HOME is invisible to the gate. This
  engine skipped where real ran (recap `skipped=1` vs `changed=1`).
- `dest: "~/kpg-u-dest"` passes the action's existence gate when the dir
  is in the passwd home, and the MODULE then fails
  `Destination '<HOME>/kpg-u-dest' is not a directory` (check_type_path's
  $HOME). This engine failed earlier and with the action's other message
  (`dest '<HOME>/kpg-u-dest' must be an existing dir`).

Verified against ansible-core 2.21.6 (the #3106 kpg matrix and a targeted
probe that created the dir in each home separately).

## Fixture

The case's HOME is its own scratch `home/` (capture and replay both point
HOME there), so the two expansions disagree without ever touching the
developer's real home: the passwd-home dir is created through `getent` in
the play and removed again by its last task, and every message the
transcript pins stays machine-independent (`<WORK>`-normalized).

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
