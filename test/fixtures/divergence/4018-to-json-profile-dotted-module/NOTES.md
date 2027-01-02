# 4018 to_json profile= dotted module without Encoder

Issue: https://github.com/weirdbricks/krikri/issues/4018

Real ansible-core 2.21.6 imports a dotted `to_json(profile=...)` name as a
Python module and looks up `Encoder` on it. `os.path` resolves to `posixpath`,
which has no `Encoder`, so Python's `AttributeError: module 'posixpath' has no
attribute 'Encoder'` becomes the filter failure. krikri's fixed allowlist
rejected every dotted name with `Unknown profile name 'os.path'.`.
