# #3616 - extra-vars k=v escapes and escaped equals

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Class: CLI extra-vars parsing

**What diverged.** `-e key=value` was split on a bare first `=`, did not
decode escapes, and dropped tokens without an unescaped `=`. Real
ansible-core 2.21.6 runs the occurrence through
`ansible.parsing.splitter.parse_kv`, which:

- decodes `_decode_escapes` escapes (`\xNN`, `\uNNNN`, `\N{name}`, `\t`, ...)
  before splitting the pair;
- splits on the first `=` not preceded by a backslash, so `a\=b=c` has key
  `a\=b` and value `c`;
- keeps a token with no unescaped `=` in `_raw_params` (with `\=` replaced
  by `=`) rather than silently discarding it (`-e novalue` yields
  `_raw_params: novalue`).

The playbook filters the `=` key out of the host vars for a compact,
deterministic transcript. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
