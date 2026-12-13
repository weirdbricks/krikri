# #2563 - known_hosts result and computation shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2563
- Class: `kpg:known_hosts` coverage audit (kpg-playbook stats, 4.3% divergent share)
- Parity target: ansible-core 2.21.6

**What diverged.** The plugin's result echoed the params in the right
alphabetical order for supplied arguments but handled the DEFAULTED options
wrong, and several of the module's own computations had drifted:

- `state:` omitted put the echoed `state` after the whole stat block. Real's
  `results = copy.copy(module.params)` order is supplied-args sorted, then the
  defaults in argument-spec order (`path`, `hash_host`, `state`), so `state`
  belongs between `hash_host` and `changed` (and keeps that slot when
  add_path_info overwrites it with "file"). Live-verified with
  `{{ r | to_json }}`.
- The `host:` alias was dropped from the echo. `_handle_aliases` leaves the
  alias spelling in params and adds the canonical `name` after the supplied
  arguments; real registers both.
- An `absent` task without a key on a host that is NOT in the file reported
  `changed: true`: `ssh-keygen -F` prints nothing, but the plugin treated
  "no output" as found and ran a whole-host `-R` plus a rewrite. Real returns
  `(False, False, None)` for that no-output case and leaves the file alone
  (an unreadable/directory path then crashed in the pointless rewrite too).
- `diff.before`/the rewritten file kept CRLF. Real opens known_hosts in text
  mode (universal newlines), so CRLF becomes LF in both.
- `path: $HOME/kh` was used literally. `type: path` is
  `expanduser(expandvars(value))`, so the variable is expanded (and the
  result is the path real reports).
- `key: null` echoed `""` instead of JSON null.

**Fix.** `plugins/known_hosts.cr`: real's AnsibleModule param-order echo
(defaults in spec order, alias name, key=None), alias resolution with its
warning, empty `ssh-keygen -F` output means not-found, Python text-mode reads,
`expandvars` before `expanduser`, and null-key echo.

**Case layout.** One playbook, one task per shape, each followed by a
`to_json` debug so the registered order/value is pinned. `crlf` and
`other-host` are input files; `umask.txt` pins the mode of the files the
module creates.
