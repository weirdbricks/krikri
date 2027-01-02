# #3961 - copy: new remote_src dest keeps source mode instead of 0666 & ~umask

- Issue: https://github.com/weirdbricks/krikri/issues/3961
- Seen in: audit sweep of `src/krikri/base_plugin.cr`; reproduced with
  `ansible.builtin.copy`
- Class: host state - identical stdout, different destination mode

**What diverged.** Copying a target-local 0600 source to a NEW destination
with `remote_src: true` under umask 002 left the destination at 0600 in
krikri, while real ansible left it at 0664.

**Why krikri had it wrong.** `basic.py` atomic_move computes
`creating = not os.path.exists(b_dest)` and, after the rename, chmods a
newly created destination to `0o666 & ~umask`. With `remote_src: true`,
copy.py stages its temp with `mkstemp` + `shutil.copystat(src, tmp)`, so the
staging temp carries the source file's mode (0600); krikri's copy write path
renamed it into place and never ran atomic_move's post-rename creating chmod.

**Fix.** `plugins/copy.cr`'s atomic write and validate-move paths now apply
the post-rename `0666 & ~umask` chmod when the destination did not exist
before the move.

**Fixture.** The failing task is the issue's playbook, with a seed task
creating the 0600 source, a destination directory, and scratch paths under
`{{ playbook_dir }}`. `umask.txt` pins the issue's umask 002; the stat/debug
pair puts the destination's final mode into the transcript the corpus
compares. `expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
