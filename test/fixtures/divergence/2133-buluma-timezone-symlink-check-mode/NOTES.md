# #2133 - buluma.timezone: `Symlink files` under --check reports ok, real changed

- Issue: https://github.com/weirdbricks/krikri/issues/2133
- Role: `buluma.timezone` (round round29934834, rocky, check phase)
- Class: check-mode behavioural bug - an already-correct symlink's task
  result is `ok` in krikri where ansible reports `changed` (the role's
  `/etc/localtime` symlink had already been created by the warm run).

**What diverged.** The role's `Symlink files` task links the selected
zoneinfo file to `/etc/localtime` with `mode: '0644'` and `follow: false`.
On the check phase the link already pointed at the right target, so the
link itself needed no change - but real file.py still ends
`ensure_symlink` in `set_fs_attributes_if_different`, whose
`set_mode_if_different` compares `mode:` against `os.lstat` of the path
`load_file_common_arguments` resolved. With `follow: false` that path stays
the link, whose own bits are always `0777`, so real reports changed under
`--check` (`if self.check_mode: return True` right after the
`prev_mode != mode` test) while krikri, which skipped `mode:` for every
`state: link` unconditionally, reported ok.

**Why only check mode.** A real run over a `follow: false` link chmods
through the link and then re-reads the link's unchanged `0777`, so it
reports ok and leaves the target's mode alone - which is exactly what
skipping the comparison leaves behind (the warm phase matched). With
`follow:` at its default (`true`) the resolved path is the link's target,
so a `mode:` difference is a real, applicable change in both modes; that
half is covered too now.

**Fix.** `existing_link_result` asks `skip_link_mode_compare?` instead of
skipping `mode:` outright: never skip when following, and skip only
outside check mode when not following.

**Fixture.** The role's failing task verbatim (same loop item shape,
`force`/`mode`/`state`/`follow` from the same defaults) with its
`/usr/share/zoneinfo/<tz>` + `/etc/localtime` paths adapted to the scratch
directory, which is why the pre-existing correct link is seeded by a
`check_mode: false` task - the divergence needs the warm run's end state
and the case must not touch the machine (`/etc/localtime`). `flags.txt`
carries `--check`; `inventory.ini` pins
`ansible_python_interpreter=/usr/bin/python3` so neither engine prints the
unmatchable interpreter-discovery warning.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
