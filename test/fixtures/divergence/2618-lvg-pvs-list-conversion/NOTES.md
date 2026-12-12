# #2618 - lvg's pvs is Ansible's type=list/elements=str conversion

- Issue: https://github.com/weirdbricks/krikri/issues/2618
- Class: output gap (argument conversion)

**What diverged.** krikri split `pvs` on any run of whitespace or commas
and dropped empty members. Ansible's argspec runs `check_type_list`
first - a plain string splits on `,` with NO trimming, int/float become
one element, and a literal YAML list stays a list - then
`check_type_str` over each member (None -> `''`, bools/ints -> their
`str()`, containers -> Python `repr`). Live-verified differences:

| task value | real device list | krikri (before) |
| --- | --- | --- |
| `pvs: dev/a dev/b` | one device `dev/a dev/b` | two devices (task succeeded) |
| `pvs: dev/a, dev/b` | `dev/a`, `" dev/b"` | `dev/a`, `dev/b` (no space) |
| `pvs: []` | `[]` -> "No physical volumes given." | device `[]` |
| `pvs: ""` | `[""]` -> the cwd after realpath, so it creates | "No physical volumes given." |
| `pvs: [1]` | `["1"]` | `["1"]` (matched) |
| `pvs: [{a: b}]` | `["{'a': 'b'}"]` | the raw JSON text |
| `pvs: [~]` | `[""]` -> the cwd | `[]` |

**Fix.** `LvgPlugin#pvs_param` mirrors check_type_list/check_type_str:
the parser's native-list markers are consulted first (so a literal list
keeps its member types), a JSON-array wire (the parser's form for a
list carrying containers, and for `[]`) decodes to its members, and a
plain string splits on `,` without trimming - `""` included, since
Ansible's split of `""` is `[""]`.

**Fixture.** Five new-VG tasks (fake vgs/pvs/pvcreate/vgcreate) pinning
the one-device string, the untrimmed comma member, `[]`, `""` (creates
from the cwd) and `[1]`. `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6 + community.general
12.5.0 (see `2618-lvg-vgs-check-rc/NOTES.md` for the
`ANSIBLE_SITE_PACKAGES` pin).

**Limit.** The strings-only param wire makes a literal YAML list
containing a comma (`pvs: ["a,b"]`, one device for real) and the plain
string `"a,b"` (two devices) indistinguishable at the plugin boundary;
the plugin treats the wire as real's string form, like every other
list option on this wire.
