# #2559 - script: a passing gate under check mode carries no skipped key

- Issue: https://github.com/weirdbricks/krikri/issues/2559
- Class: krikri `script` action check-mode result shape

**Verified against real ansible-playbook 2.21.6.** With a `creates:`
(and symmetrically `removes:`) gate that passes, script.py's check-mode
branch returns `dict(changed=True)`. The executor backfills
`failed: false`, so the registered result is exactly
`{"changed": true, "failed": false}` - no `msg` and no `skipped` key.
Krikri's plugin emitted `"skipped": false` as well, which only shows in
the registered shape (the task line still reads `changed:`).

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6, never from krikri.
