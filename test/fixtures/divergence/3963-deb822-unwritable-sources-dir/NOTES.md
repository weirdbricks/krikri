# #3963 - atomic_move: unwritable destination uses raw error instead of basic.py wording

- Issue: https://github.com/weirdbricks/krikri/issues/3963
- Module: `ansible.builtin.deb822_repository`
- Real: stages the rendered `.sources` file in `module.tmpdir`, then
  `atomic_move`'s sibling-stage `mkstemp` in `/etc/apt/sources.list.d` fails
  EACCES and raises
  `The destination directory '<dir>' is not writable by the current user.`
  chained with the mkstemp OSError, which is what the module crash brief
  carries.
- krikri before the fix wrote the destination directly with `File.write`, so
  the raw Crystal `Error opening file with mode 'w': ... Permission denied`
  escaped as an engine crash.
