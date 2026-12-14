# #2789 - an undefined dict-literal key prints krikri's NUL key marker

- Issue: https://github.com/weirdbricks/krikri/issues/2789

**What diverged.** `debug: var: "{a: b}"` with `b` defined and `a` not
is an undefined used as a dict literal KEY. real replaces the whole
result with the key's inline marker (the key has no entry to hold one)
and warns with the `var:` expression's Origin. krikri's engine encodes
an undefined key as its internal "\0u" marker, so it printed a dict
whose key was that NUL byte and emitted no warning.

**Fixture.** The issue's single task. `expected.out` is real
ansible-core 2.21.6.
