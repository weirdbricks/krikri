# #3618 - file/template lookups did not escape invalid UTF-8

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/deprecation)

**What diverged.** Invalid UTF-8 bytes in a file/template lookup were not decoded through the loader's surrogateescape path: `file` left raw bytes, `template` failed into the literal `undefined`, and no `File '...' could not be decoded as 'utf-8'... This file must be UTF-8 encoded.` deprecation was emitted.
**Repro origin.** `/tmp/audit-lookups/file-invalid-utf8`, `/tmp/audit-lookups/template-invalid-utf8`, `/tmp/audit-lookups/template-invalid-utf8-show`, `/tmp/audit-lookups/invalid-utf8-routes`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
