# #2710 - a `library/*.py` module's unknown parameter still fails under --check

- Issue: https://github.com/weirdbricks/krikri/issues/2710
- Class: behaviour - validation precedes the check-mode skip

## What diverged

Real `AnsibleModule.__init__` validates the argument spec and calls
`fail_json` BEFORE its `check_mode and not supports_check_mode` skip, so an
unknown parameter is a fatal task result under `--check`, not a skipped one.
Before the fix, krikri's target-side shim accepted the key and the module
reported `ok`.

## Fixture

Same `library/probelib.py` as the main case and `flags.txt` = `--check`.
`expected.out` is real ansible-playbook 2.21.6's transcript captured through
`bin/krikri-capture-case`.
