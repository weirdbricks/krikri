# #2638 - docker_volume argued its options' PYTHON type when the task gave a
# native YAML literal

- Issue: https://github.com/weirdbricks/krikri/issues/2638
- Module: `community.docker.docker_volume` (community.docker 5.2.1)
- Class: output gap (module error message, wrong one reported)

**What diverged.** Ansible's argument-spec validator runs its type checks
over the value the module process received, so its wrapper names that
value's Python type - `int`, `bool`, `float`, `NoneType` - and each
checker's own detail follows the value's shape. krikri validated the
DEMOTED TEXT of every param, so each of these tasks reported `is of type
str` where real names the native type (or, for a malformed key=value
string, ran the transaction where real refuses it):

| task option | real | krikri (before) |
| --- | --- | --- |
| `labels: 5` | `is of type int ... <class 'int'> cannot be converted to a dict` | `is of type <class 'str'> ... dictionary requested, could not parse JSON or key=value` |
| `driver_options:` (null) | `is of type NoneType ... <class 'NoneType'> cannot be converted to a dict` | `is of type <class 'str'> ... dictionary requested ...` |
| `driver_options: true` | `is of type bool ... <class 'bool'> cannot be converted to a dict` | `is of type <class 'str'> ...` |
| `driver_options: 'type=none,device=/tmp,o'` | `unable to evaluate string in the "key=value" format as dictionary` | parsed `o` as a value and created the volume |
| `timeout: 1.5` | `is of type float ... "1.5" cannot be converted to an int` | `is of type str ... "'1.5'" cannot be converted to an int` |
| `debug:` (null) | `is of type NoneType ... <class 'NoneType'> cannot be converted to a bool` | `is of type str ... The value '' is not a valid boolean` |

**Why.** `DockerVolumePlugin#validate_types` only ever saw `@params`, whose
values are strings (a native YAML scalar is demoted to its text, a native
null to `""`). The fix reads the native value
(`BasePlugin#non_string_param`, plus the raw wire value for whole-span
templated containers), fills the wrapper's type slot the way
`parameters.py`'s `native_type_name()` does, models `parameters.py`'s
"skip a None whose option is not required and whose default is None"
rule (`labels`, `tls_hostname`, `ca_path`, `client_cert`, `client_key`
here - every other option's null fails its checker), and replaces the
comma-only key=value split with `validation.py`'s own field splitter
(comma OR space outside quotes, backslash escapes, every field must carry
its own `=`, and the quote characters themselves are dropped).

**Fixture.** Hand-written from the sweep described in NOTES of the
issue's other case - the shapes come from `kpg-playbook-generator`'s
`WrongType`/`Hallucinate` mutations of a docker_volume task, not from a
role. Every task fails inside AnsibleModule, before any connection, so
this case needs no daemon.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.

Deliberately NOT pinned here (krikri cannot reach parity without a
wire-format change; reported on the issue): a list VALUE for a dict
option (`labels: [a=b]`) - the parser comma-joins a scalar list into
`a=b` before it reaches the plugin, so the list shape is gone by then;
real fails it with `<class 'list'> cannot be converted to a dict`. Same
cause for `state: [present]` (`got: ['present']` on real).
