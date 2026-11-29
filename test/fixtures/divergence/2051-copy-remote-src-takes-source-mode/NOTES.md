# #2051 - copy: a remote_src overwrite keeps the destination's mode

- Issue: https://github.com/weirdbricks/krikri/issues/2051
- Playbook: krikri-playbook-generator `000001-multi-command-happy.yml`
  ("Copy #1.1", last loop iteration), kpg class `command: state, happy path`
- Class: host state - identical stdout, different destination mode

**What diverged.** The task copies a target-local 0644 file over the
generator's pre-seeded `/tmp/kpg-work/readonly/dest.txt` (0444, 19 bytes)
with `remote_src: true`. Both engines printed the same `changed` result,
but real ansible left the destination at 0644 while krikri left it at 0444
(the replaced file's own mode):

```
-file  changed  f 0 0 444 19 .../readonly/dest.txt  f 0 0 644 83 .../readonly/dest.txt
+file  changed  f 0 0 444 19 .../readonly/dest.txt  f 0 0 444 83 .../readonly/dest.txt
```

**Why krikri had it wrong.** `copy.py` hands `atomic_move`
`keep_dest_attrs=not remote_src`. For a `remote_src` copy that is False,
and the module stages its own temp (`mkstemp` + `shutil.copystat(src, tmp)`),
so the mode the rename carries across is the SOURCE file's, never the
existing destination's. Krikri's `atomic_write` settled its staging temp to
the existing dest's mode regardless of `keep_dest_attrs` (and chowned it to
the dest's owner, which `atomic_move` also skips in that branch).

**Fix.** `plugins/copy.cr`'s `handle_file_copy` passes the source file's
mode to `atomic_write`/`write_with_optional_validate` when
`keep_dest_attrs` is false, and `BasePlugin#staging_temp_mode` uses it in
place of the dest's mode; the temp's chown to the dest's owner is now gated
on `keep_dest_attrs` too.

**Fixture.** The failing task is copied verbatim except: `hosts:
kpg_targets` becomes localhost, the kpg-only `vars:` and the loop are
dropped, and `dest:`/`src:` point into the case's scratch directory; the
first task recreates the generator's pre-seeded 0444 destination. The
divergence is host state, not output, so the trailing `command`/`debug`
pair prints the destination's final mode into the transcript - that is what
pins 644 against krikri's 444.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
