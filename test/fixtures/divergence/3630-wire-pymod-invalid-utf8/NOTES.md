# #3630 - Python module result with invalid UTF-8/surrogate msg

- Issue: https://github.com/weirdbricks/krikri/issues/3630
- Class: tier 1 behaviour (hang/wrong error)

**What diverged.** A Python module result whose `msg` carried lone
surrogates made our py_module parser fail to parse the result JSON and
then spin forever looking for an earlier `{` at offset 0; real refuses
to deserialize the invalid UTF-8 string with its `MODULE_STRICT_UTF8_RESPONSE`
refusal.

**Repro origin.** `/tmp/audit-plugin-wire/pymod-invalid-utf8`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
