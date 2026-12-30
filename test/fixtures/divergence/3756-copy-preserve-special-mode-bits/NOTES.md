# #3756 - copy: overwriting an existing dest preserves setuid/setgid/sticky bits

- Issue: https://github.com/weirdbricks/krikri/issues/3756
- Found by the audit sweep of `src/krikri/base_plugin.cr`
- Class: host state - identical stdout, different destination mode

**What diverged.** The task copies content over a pre-existing 4755
destination with no `mode:`. Real ansible leaves the destination at 4755
(`atomic_move`'s `shutil.copystat` preserves the full `st_mode`); krikri
left it at 755.

**Why krikri had it wrong.** `BasePlugin#staging_temp_mode` read the
existing destination's mode through Crystal's `File::Info#permissions`,
whose `value` only carries the `0o777` bits, dropping setuid, setgid and
sticky. It now uses `lstat_mode_bits` (full `st_mode & 0o7777`).

**Fixture.** The failing copy task adapted to localhost with a seed task
recreating the pre-seeded 4755 destination; the stat/debug pair prints the
destination's final mode into the transcript. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6.
