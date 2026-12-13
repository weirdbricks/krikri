# #2662 - a list value for a non-list module option is comma-joined before the plugin sees it

- Issue: https://github.com/weirdbricks/krikri/issues/2662
- Playbook: the issue's own repro shape, on modules whose argument specs
  krikri has (`ansible.builtin.file`, `ansible.builtin.uri`,
  `ansible.builtin.command`, `ansible.builtin.debug`)
- Class: output gap (argument validation: a container's own type/repr, and
  the converted text a plugin goes on to use)

**What the round showed.** `PlaybookParser#stringify_value` turned a YAML
list given to a scalar/str/dict option into one comma-joined string before
any plugin saw the value, so real ansible's own type error for that shape was
unreachable and krikri either ran the task or failed with different wording.
For `community.docker.docker_volume: {state: [present]}` real fails
`value of state must be one of: present, absent, got: ['present']`
(live-verified vs 2.21.6) while krikri comma-joined the list to `present`,
ran the task and reported `ok`.

**Why the wire was wrong.** ansible-core runs every provided option through
the checker its argument spec declares
(`module_utils/common/parameters.py`'s `_validate_argument_types`) BEFORE the
module body, so a container under a scalar option is never the container by
then:

- `str`/`path` keep Python's `str()` of it and carry on - `check_type_str`
  goes through `to_native`, whose nonstring strategy is `simplerepr` - so
  `file: state: [present]` fails its choices check with `got: ['present']`,
  `command: chdir: [/tmp]` fails `No such file or directory: b"['/tmp']"`
  and a str option with no choices at all runs on the repr text;
- `int`/`float`/`bool`/`dict` and the two callables AnsibleModule registers
  by name reject it, and the failure names the container's type and repr -
  `argument 'timeout' is of type list and we were unable to convert to int:
  "[30]" cannot be converted to an int`.

The parser now keeps the container for what the spec declares: the repr text
for the converting types, and the native container under
`NON_STRING_PARAM_PREFIX` (the seam `hostname`/`dnf`/`flatpak` and the
per-module branches already used) for the rejecting ones, which is also what
the argspec validator needs to render real's `type`/`repr` slots.

**Fixture.** `playbook.yml` covers the shape per spec type: a str option with
choices (`file: state:` as a list, and as a mapping), a bool option
(`file: force:`), an int option (`uri: timeout:`), a dict option
(`uri: headers:`), a path option whose conversion is what the command plugin
then trips over (`command: chdir:`), and `debug: var:` (the
`_check_type_str_no_conversion` callable). Every task is `ignore_errors: true`
so one run pins all of them, and the last task dumps the registered results.
`inventory.ini` pins the interpreter on the `[local]` host. `expected.out`
was captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.

**Deliberately not in this fixture** (all three are module/action-plugin
code, not the wire):

- `community.docker.docker_volume`, the issue's own spelling: krikri has no
  baked argument spec for it (issue #2661), so nothing can say what its
  checkers would do with the container and its wire is unchanged.
- copy/fetch/template `src:`/`dest:`: those ACTION plugins read the argument
  BEFORE any spec conversion, so real crashes on the native container
  (`'_AnsibleTaggedList' object has no attribute 'endswith'`, template's
  `Invalid value provided for 'string': [...]`) where krikri now converts it
  to the str text and fails later with a different message.
- `service: name: [cron]`: real's systemd module has its own glob guard
  (`This module does not currently support using glob patterns, found '[' in
  service name: ['cron']`) that krikri's plugin does not mirror yet.
