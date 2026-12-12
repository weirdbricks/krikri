# #2554 - ansible.builtin.file's state=hard / follow: result shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2554
- Module: `ansible.builtin.file`
- Class: behaviour + result shape (krikri reported success where real refuses;
  `state=hard` had no diff at all, and the failures echoed krikri's own
  wording instead of file.py's)

## Where this came from

The issue is the kpg-playbook coverage review: `file` came back divergent in
16 of 281 cases over five weeks. The recorded runs' result directories were no
longer on disk, and the newest recorded runs before this one were already clean
(`kpg___1796032280`/`kpg___1796201986`: 0 divergences), so the recorded shapes
were replayed by hand against ansible-core 2.21.6 at HEAD instead. The
divergences that still reproduced all sit in `file.py`'s `ensure_hardlink`, its
`follow:` handling for `state=directory`/`state=touch`, and the exit-time
`add_path_info` decoration krikri re-implements.

## What diverged

`ensure_hardlink` is not `ensure_symlink`: an existing dest is refused rather
than replaced, and each refusal is `fail_json(msg=..., dest=..., src=...)`, so
the dest's stat block rides the fatal line and the registered result.

- a regular file dest without `force:` failed with krikri's own
  `Path exists. Use force=yes to overwrite.` (file.py:
  `Cannot link, file exists at destination`), with no dest/src/stat block;
- a different hard link dest failed the same way (file.py:
  `Cannot link, different hard link exists at destination`);
- a symlink dest was refused without `force:` (real repoints it);
- check mode returned `changed: true` before those refusals (real runs them
  before its check-mode return);
- `state=hard` never built `--diff`'s `initial_diff` at all, so
  `{"before": {"state": "absent"}, "after": {"state": "hard"}}` (and a
  repointed symlink's before/after `src`) was missing;
- a directory dest whose `src:` names the same inode (a trailing slash keeps
  file.py's `os.path.basename` empty, so its rewrite is skipped) has to answer
  a bare `{"path": ..., "changed": false}` no-op.

Elsewhere in the same module:

- krikri echoed the resolved state into results whose path does not exist at
  exit time, so a settled dangling link (and a check-mode-created
  directory/file) carried an invented `"state": "link"`/`"directory"`. Real's
  `state` comes only from `add_path_info`, which stats through the link;
- `state=directory` through a followed symlink reported the LINK's path and
  its 0777 `state: link` stat block while the setters had already chmod'ed the
  target (real reassigns `path` to the target before anything else);
- the `src: option requires state to be 'link' or 'hard'` refusal dropped the
  `add_path_info` stat block its `path=` kwarg earns;
- an already-correct link's result dropped `initial_diff`'s `{"path": ...}`
  pair under `--diff`;
- `state=touch` branched on `os.path.exists` instead of `get_state`, so a
  dangling symlink was CREATED THROUGH instead of failing like real
  (`[Errno 2] No such file or directory` from the setters' stat, the module
  crash that is; or `Error while updating modification or access time` from
  the timestamp update);
- `state=touch` on a symlink whose target exists diffed the LINK's 0777 mode
  instead of the target's (execute_touch hands the setters
  `file_args['path']`);
- file.py's directory rewrite keyed on `os.path.basename`, which keeps a
  trailing slash significant; Crystal's `File.basename` strips it, so
  `path: <dir> src: <dir>/` was rewritten to `<dir>/<dir>` and failed where
  real answers the inode-equal no-op.

## Fixture

Every path is seeded under `{{ playbook_dir }}`, so all of it normalizes to
`<WORK>`; `umask.txt` pins 022 and the seeding tasks pin their own modes, so
neither the created file modes nor the directory-creation diff moves with the
runner's umask. `inventory.ini` pins the interpreter (the discovery warning
is not part of this case). The regular-file refusal embeds the recording
user's uid/gid/owner/group in its stat block, the same way case 2440 does.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
