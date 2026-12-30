# 3689 - hash filter omits hashlib.new algorithms

- Issue: https://github.com/weirdbricks/krikri/issues/3689
- Class: native filter algorithm table

## What diverged

Ansible's `hash` filter delegates to Python's `hashlib.new(algorithm)`, so
OpenSSL-backed names and aliases such as `sha3-256`, `ripemd160`, `sm3`,
`md5-sha1` and `blake2b512` work. krikri mapped a short fixed case table and
rejected `sha3-256` with `unsupported hash type sha3-256`. FilterCore.hash now
delegates digest resolution to OpenSSL with hashlib's builtin alias fallbacks.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
