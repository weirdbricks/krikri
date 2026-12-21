# #3135 - community.general.capabilities byte-for-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3135
- Class: compatibility audit (community.general 12.5.0, ansible-core 2.21.6)

## What diverged

- `getcap` failures (non-zero rc, stderr, parenthesized error output) dropped
  the `stdout`/`stderr` fields Ansible reports; a setcap failure also appended
  the stderr text to `msg` instead of keeping Ansible's fixed
  `Unable to set capabilities of <path>` wording.
- The newer `/path cap+ep cap2+eip` getcap form is parsed by real as only the
  second whitespace token (`stdout.split()[1]`); krikri kept every remaining
  token, so it considered the second capability already present. Extra spaces
  and an empty getcap stdout (real crashes with Python's `list index out of
  range`) are covered too.
- `_parse_cap` scans the operators in tuple order (`=`, `-`, `+`) and its
  getcap calls require an operator; krikri searched for the earliest operator
  and allowed operator-less getcap entries. An alias supplied alongside its
  canonical option overwrites the canonical value and emits Ansible's
  "Both option ..." warning on success and failure; krikri preferred the
  canonical spelling and emitted no warning.

## Fixture

`fakebin/getcap` and `fakebin/setcap` stand in for libcap so every parsing,
mutation and failure shape is deterministic and the host's capabilities are
never modified. `expected.out` was captured with `bin/krikri-capture-case`
from ansible-core 2.21.6 + community.general 12.5.0 (captured with
`ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections` so the scratch HOME
resolves the pinned collection).
