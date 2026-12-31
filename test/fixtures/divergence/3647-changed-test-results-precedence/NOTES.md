# 3647 - changed test scans results even when changed key is present

- Issue: https://github.com/weirdbricks/krikri/issues/3647
- Class: `changed` test ORing the loop `results` scan with an explicit `changed` key

## What diverged

ansible only scans `results` when the result has no `changed` key, and uses
the result's own `changed` value otherwise. krikri unconditionally ORed the
`results` scan with `hash["changed"]`, so a result with `changed: false` and a
changed loop item answered true. The test also gates the scan on the first
`results` item being a mapping and raises on an empty `results` list.
