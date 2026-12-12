# kpg:archive - the archive destination's mode under the generator's umask axis

- issue: https://github.com/weirdbricks/krikri/issues/2545
- found by: `krikri-playbook-generator` (playbook `000015-multi-archive-happy`)
- krikri 0.9.3667 (debug) at commit 6efd8ad0e
- signature: `kpg-state:9b6901ec1080` (the same coarse first-line signature the
  oracle gives the tempfile random-name rows; here the differing line is the
  archive's `file` line and the field that differs is its mode)

## What diverged

The evidence round used the generator's default umask 022, where both engines
leave the archive at 0644 and only the file's mtime-dependent size can differ
(see the note below). Run the same playbook through the generator's other
supported umask axis (`--umask 002`) and the oracle reports a real, non-noise
state difference on the task's own `file` line:

```
-file	added	f	0	0	664	184	/tmp/kpg-work/out1.txt
+file	added	f	0	0	644	183	/tmp/kpg-work/out1.txt
```

Real ansible left the newly created archive 0664; krikri left 0644. The
`size` halves of those two lines are a separate harness artifact (below); the
`664` vs `644` is the module's own state.

## Root cause

`community.general.archive` opens the destination with Python's builtin
`open(..., "wb")` (tarfile's `bltn_open`, zipfile's `open`, gzip's
`GzipFile`), which creates a missing file at POSIX `0666 & ~umask` - 0664
under umask 002. `plugins/archive.cr`'s `replace_dest` also opens the dest in
place (so an existing dest keeps its inode and mode, which real does too), but
Crystal's `File.open(path, "w")` defaults the creation perm to 0644, which
silently drops the umask's group-write bit. A missing dest therefore came out
0644 whatever the umask, while every other new-file path in krikri
(copy/file/get_url, `test/integration/default_file_mode_umask_test.cr`) had
already been changed to an explicit 0o666.

The fix passes 0o666 explicitly. Verified against real ansible-playbook 2.21.6
for every format and the single-file-compression path:

```
umask 002: gz/tar/zip/bz2/xz -> real 664, krikri 664
umask 022: gz/tar/zip/bz2/xz -> real 644, krikri 644
umask 077: gz/tar/zip/bz2/xz -> real 600, krikri 600
single-file gz, umask 002  -> real 664, krikri 664
existing valid dest 0600   -> real 600, krikri 600 (inode preserved)
```

## The case

The playbook is the round's `Archive #15.0` task (dest Jinja-rendered,
`force_archive: true`, no explicit `format:` so gz is the module default,
`remove: true`) with `delegate_to`/`delegate_facts` and the generator's
`group: '{{ kpg_group }}'` extra var dropped, and `dest:`/`path:` pointed into
the case's scratch tree. `umask.txt` pins `002`; capture and replay both apply
it to the engine child, so the developer's shell umask cannot change the result.
The probe prints only the destination's mode (`0664` on real ansible, `0644`
before this fix) and never the archive's size, which embeds the source file's
mtime and can never match across two runs.

## Why the default umask 022 round still shows a one-byte size difference

The same evidence playbook at umask 022 leaves real's and krikri's archive one
byte apart in size. That is not this bug and not a krikri gap: the tar member
carries the source file's full-precision mtime, and the generator seeds
`/tmp/kpg-work/tree/a.txt` separately inside each engine's template container,
so the two files' mtimes differ by the second. A probe printing
`stat.mtime` and the dest size shows real `SRC=1796936706.0 DEST=185` against
krikri `SRC=1796936707.0 DEST=183`; run both engines on a source with the same
mtime and their archives are byte-identical apart from gzip's own wall-clock
MTIME header field. Pinning the source mtime on both hosts inside the generator
makes the state diff empty. The harness's `--control` run cannot see this
asymmetry because it starts both containers from the real image
(`podman_backend.cr` `start_from_image(@control ? real_image : krikri_image,
krikri)`), so it compares one image with itself.
