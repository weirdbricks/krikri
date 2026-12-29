# 3618 - Python module non-string msg shapes

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: python module result wire / fail_json vs exit_json msg

## What diverged

plugins/py_module.cr only accepted a string msg. For fail_json with a
list/dict/None/False msg, real stringifies through Python str() (`['a', 1]`,
`{'k': 1}`, `None`, `False`) in the error header and result; krikri lost the
native msg and printed "Module failed (see result)". For exit_json with a
non-string msg (list or 0), real preserves it natively in the registered
result; krikri stringified or dropped it. py_module now mirrors both behaviors
and preserves an explicit empty exit_json msg.
