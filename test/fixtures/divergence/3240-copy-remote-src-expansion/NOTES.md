# #3240 - copy: remote_src source paths are not expanded

- Issue: https://github.com/weirdbricks/krikri/issues/3240
- Class: tier-1 behaviour (copy fails where ansible succeeds) plus wrong error text
- Root of: https://github.com/weirdbricks/krikri/issues/3236

**What diverged.** `ansible.builtin.copy` declares `src` as `type='path'`, so
for `remote_src: yes` the module running on the target applies
`os.path.expandvars` then `os.path.expanduser` (`check_type_path`) before its
`Source <src> not found` check and its result echo. krikri's copy plugin
checked `File.exists?(src)` on the raw value, so `~/.bashrc` and
`$HOME/.bashrc` failed where real copied them, and a missing tilde path's
message echoed the literal `~` instead of the expanded home path.

**Fixture.** The issue's repro tasks against localhost, with the target's
`HOME` set by the corpus harness to the `home/` fixture directory (so
`~/.bashrc` and `$HOME/.bashrc` resolve to the existing `home/.bashrc`).
The local (`remote_src: no`) path stays literal, matching real.

**Fix.** `plugins/copy.cr` expands a truthy `remote_src` `src` through
`expand_tilde(expand_dollar_vars(...))` before the plugin's own checks, and
echoes the expanded path in the directory-copy result.
