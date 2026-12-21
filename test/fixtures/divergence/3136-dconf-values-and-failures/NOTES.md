# #3136 - community.general.dconf byte-for-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3136
- Class: compatibility audit (community.general 12.5.0, ansible-core 2.21.6)

## What diverged

- `value:` is type `raw`: a YAML boolean reaches dconf as lowercase
  `true`/`false` (krikri wrote `True`), and a YAML list/dict is written as
  Python's `str()` of the container (`['a', 'b']`, `{'a': 1}`); krikri's
  parser comma-joined all-string lists into `a,b`.
- `required_if` is a key-presence check, so an explicit `value: null`
  satisfies `state: present`; on an existing key GLib raises the uncaught
  `Argument 1 does not allow None as a value` TypeError (module crash) and on
  an unset key writes with no value argv element.
- The GVariant equality decision now matches GLib's Variant.parse: integer
  literals are int32-range-checked, leading zero is octal and `0x` hex,
  doubles accept `1.`, `.5`, exponents and integer tokens, strings accept
  both quote characters with C/`\u`/`\U` escapes, comments/annotations are
  ignored under the canonical type, array/tuple/dict common types are
  inferred, and any parse error falls back to raw string equality.
- A missing `dbus-send` with a session candidate now fails like
  `get_bin_path(required=True)`, the D-Bus session scan is done natively
  (no shell helper lookups on a restricted PATH), and the existing-session
  branch passes `DBUS_SESSION_BUS_ADDRESS` via the child environment
  instead of an `env` binary lookup.

## Fixture

`fakebin/` provides dconf, dbus-send and dbus-run-session; `state/` seeds
the canonical `dconf read` outputs and `empty/.keep` gives the missing-binary
task an empty PATH directory. `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6 + community.general 12.5.0
(captured with `ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections`).
