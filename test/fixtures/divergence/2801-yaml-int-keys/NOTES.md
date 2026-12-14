# #2801 - YAML-loaded dicts stringify integer keys

- Issue: https://github.com/weirdbricks/krikri/issues/2801

**What diverged.** ansible's YAML loader keeps an unquoted scalar mapping key
as the Python object it resolves to, so `1: a` is the int key 1 and `true: t`
is True. `dict2items` therefore reports `{'key': 1, ...}`, and PyYAML dumps the
key back bare (`{1: a}`). krikri stringified every YAML mapping key on the way
into its string-keyed JSON model, so the filters saw `"1"`: `dict2items`
reported `{'key': '1', ...}` and `to_yaml` quoted the key. The earlier
all-integer-key workaround in `dict2items` recovered the all-int shape by
guessing, which failed for mixed keys and mis-typed a genuinely quoted `'1':`.

**Fix.** The variable-loading conversion now encodes a scalar YAML key with
the engine's existing non-string-key marker (the same encoding a template dict
literal uses), so `dict2items`, `to_yaml`, `to_json`/`to_nice_json`, the Python
repr display and the var dump all see the Python type. Module arguments keep
plain string keys: real ansible's JSON wire stringifies them exactly as before.
`from_yaml`, extra-vars files, inventory vars, play/role/task vars, role
defaults/vars and `set_fact` literals all go through the same typing; quoted
keys and string keys that merely look numeric stay strings.

**Fixture.** Pins `dict2items` over all-int, mixed int/string and quoted-numeric
dicts, a nested int key, `to_json`/`to_nice_json` (which stringify keys),
`to_yaml`/`to_nice_yaml` (which keep them bare, sorting all-int mappings
numerically and preserving written order once key types are mixed), and a plain
`debug: var=` dump. `expected.out` is real ansible-core 2.21.6.

**Known engine limit.** krikri-jinja decodes these markers when it looks up,
renders or JSON-dumps a dict, but an operation that iterates a mapping's keys
as plain values (`{% for k in d %}`, `d | list | join(',')`) still sees the
marker text; that predates this change for template dict literals and is an
engine-side fix, out of this corpus case's scope.
