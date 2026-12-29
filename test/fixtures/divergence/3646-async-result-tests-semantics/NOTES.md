# #3646 - async/result status tests diverge from ansible test/core.py

Issue: https://github.com/weirdbricks/krikri/issues/3646

The `timedout`, `started`, `finished`, `unreachable` and `reachable` tests
must require a MutableMapping operand (raising "The '<name>' test expects a
dictionary" otherwise), require a truthy nested `period` for `timedout` (a
truthy non-mapping `timedout` crashes with "'<type>' object has no attribute
'get'"), and warn while returning True for `started`/`finished` when their key
is absent from a non-async result.
