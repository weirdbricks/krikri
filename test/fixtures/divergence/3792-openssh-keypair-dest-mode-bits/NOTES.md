# #3792 - openssh_keypair: the existing dest's special mode bits are dropped

- Issue: https://github.com/weirdbricks/krikri/issues/3792 (split from #3757)
- Module: `community.crypto.openssh_keypair` (community.crypto 3.1.1,
  ansible-core 2.21.6)
- Seen regenerating an existing keypair (`force: true`) whose `.pub`
  carried a setuid bit: real ends at `mode=4755 changed=True`, krikri at
  `mode=0755 changed=True`.

## What diverged and why

`plugins/openssh_keypair.cr#move_into_place` preserved an existing dest's
attrs with `File.chmod(source, info.permissions.value & 0o7777)` - but
Crystal's `File::Info#permissions` carries only the `0o777` bits
(`File::Permissions.new((@stat.st_mode & 0o777).to_i16)`), so the `& 0o7777`
was a no-op and the setuid bit was gone before the move. The
`BasePlugin#atomic_move` EXDEV fallback repeated the same mistake via
`File.info(src).permissions`, and never applied basic.py's `keep_dest_attrs`
(the `os.chown` + `shutil.copystat` block that copies the dest's FULL
`st_mode` onto the staged file before the rename) from the existing dest.

Real's chain: `AnsibleModule.atomic_move(keep_dest_attrs=True)` copystats
the dest's full `st_mode` (special bits included) onto the source - chown
first, then copystat, because Linux clears the setuid/setgid bits of a
group/other-executable file on ANY chown, even a no-op one - and the EXDEV
ladder's `shutil.move(copy_function=shutil.copy)` carries those full bits
onto the stage.

## The fix

- `BasePlugin#atomic_move` grew basic.py's `keep_dest_attrs` block: when
  dest exists (and is not a symlink - the final rename replaces the link
  itself, #3791, the same guard `staging_temp_mode` uses), the dest's
  owner/group and FULL lstat mode go onto src before the rename attempt,
  EPERM-only swallowed like basic.py. The EXDEV fallback chowns the stage
  BEFORE chmod-ing it (a chown after the chmod clears the setuid bit again)
  and carries src's FULL lstat mode, not the 0777-only
  `File::Info#permissions`.
- `move_into_place` lost its own 0777-only chmod/chown block: the
  preservation now lives in `atomic_move`, the way basic.py's
  `_safe_secure_move` delegates to `atomic_move`.

## Case notes

- The corpus case pins the same-filesystem path (the issue notes the same
  drop reproduces with staging on the destination's own filesystem, so
  `move_into_place` was the first loss point). The cross-device ladder's
  full-mode carry is pinned by
  `test/unit/base_plugin_atomic_move_test.cr` ("preserves an existing
  dest's full st_mode ..."), which asserts the raw lstat mode because
  `File::Info#permissions` cannot see the special bits.
- The keypair is seeded with copy + file tasks, not a fresh
  `openssh_keypair` generation: the issue's repro started from an EXISTING
  keypair, and on the capture scratch (tmpfs) the real module's fresh-
  generation `preserved_copy` -> `set_attributes_if_different` -> chattr
  path dies with ENOTSUP (lsattr flags on the staged source). Both
  destinations existing sends `_safe_secure_move` down the atomic_move
  branch the issue hit. The fixture keypair is the same throwaway
  `2639-openssh-keypair-result-and-verdicts` ships.
- `expected.out` was captured from real ansible-core 2.21.6 with
  community.crypto 3.1.1 (see `env.txt` for where the collection lives on
  the recording box and why `PYTHONWARNINGS=ignore` is set).
- The regenerated keypair's own bytes never reach the transcript: only
  `st.stat.mode` and `r.changed` are dumped, so the case is deterministic
  across runs.