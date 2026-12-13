# #2653 - flatpak: argument-type validation, container echoing, and a failed result's `*_lines`

- Issue: https://github.com/weirdbricks/krikri/issues/2653
- Playbook: `000009-multi-flatpak-happy` (task `Flatpak #9`) and
  `000011-multi-flatpak-chaos` (task `Flatpak #11`, chaos mutation
  `method: WrongType`) - krikri-playbook-generator
- Class: output gap (argument validation, echoed values, failed-result keys)

**What the round showed.** The stats DB has exactly one divergent row
attributed to flatpak (`kpg___1795703658`, `000010-multi-flatpak-happy.yml`,
signature `cd10a2dbfe75`), and its `triage_group` entry is filed as
`kpg:filesystem` #1855: the diff was `community.general.filesystem`'s
mkfs failure text in the same playbook, not flatpak's. That fix landed
2026-11-26. A fresh generator round on current `main` (12 playbooks x
check+real, podman backend, `--tasks-per-playbook 2`) produced no flatpak
divergence at all: every `flatpak:` task's output, command line, captured
stdout/stderr and registered keys matched real ansible exactly, including a
missing `executable:` (`Executable '/tmp/kpg-work/sub' was not found on the
system.`), chaos parameters and both modes. The two comparisons that did
diverge in that run were the generator's own `debug: var:
ansible_delegated_vars` probe (real fills the delegate's whole magic-var set,
krikri only its inventory vars) - a different root cause, not flatpak, and
not pinned here.

Reviewing the module against the pinned `community.general` 12.5.0
`flatpak.py` with the local `flatpak` CLI shimmed out (no installs: every
install/uninstall/update path only echoes the command) found four real
differences, all still present on `main` before this fix:

1. `name:` that is None or a dict. Real's `type: list` check runs during
   `AnsibleModule` construction, before the module body, so the task fails
   `<name>: argument 'name' is of type NoneType/dict and we were unable to
   convert to list: <class 'NoneType'/'dict'> cannot be converted to a
   list`. krikri had no list check and ran the module instead (here: the
   `flatpak list` probe, and with a failing CLI that error in preference to
   real's type error). The check also has to sit ahead of the
   `no_dependencies` bool check, which is the spec-declaration order
   (`name, remote, method, state, no_dependencies, executable`) real reports
   as `errors[0]`.
2. `method:`/`executable:` (and any str option) given a YAML dict/list.
   Real's `check_type_str` converts a container with Python's `str()`, so the
   choices message and the executed command echo the repr -
   `value of method must be one of: user, system, got: {'a': 'b'}` and
   `Executable '{'a': 'b'}' was not found on the system.` - where krikri
   echoed the JSON text (`{"a":"b"}`) or a Crystal hash inspect.
3. `name:` given a list of dicts/lists: `elements: str` converts each member
   with `str()`, so real installs the literal `{'a': 'b'}` / `['x', 'y']`;
   krikri rendered `{"a" => JSON::Any("b")}`.
4. A failed flatpak task's fatal dump omitted `stdout_lines`/`stderr_lines`.
   `_match_installed_flat_name`'s `fail_json(**result)` carries the last
   `flatpak list --app --columns=application` probe's rc/stdout/stderr, and
   real's `TaskResult.as_result_dict` derives the `*_lines` companions for
   every result before the callback dumps it - which krikri did for the
   registered copy but not for the display copy.

**Fixture.** `playbook.yml` is the generator's flatpak task shape (the
`Flatpak #9` happy task and the `Flatpak #11` chaos task) plus the argument
shapes above; `executable:` points at the case's own `fake-flatpak`, because
a corpus case may not install anything and the module's command line is what
is pinned. `inventory.ini` pins the interpreter on the `[local]` host.
`env.txt` pins `ANSIBLE_COLLECTIONS_PATH` at the 12.5.0 tree krikri's baked
collection pins model (the capture box's user site-packages carries
community.general 13.5.1, whose flatpak no longer sends `--app` on the
`--columns=application` probe, so it would record a command line this
release's module never runs). `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.

Not pinned here (found in the same review, left alone): `flatpak --version`
output without a second whitespace-separated word makes real's
`_flatpak_version` raise `IndexError: list index out of range` (module
crash), and a non-numeric version token makes its `LooseVersion` comparison
raise `'<' not supported between instances of 'str' and 'int'`; krikri
falls back to `--noninteractive` in both. Both need a fake CLI whose
`--version` is malformed, which no role or generated playbook produces.
