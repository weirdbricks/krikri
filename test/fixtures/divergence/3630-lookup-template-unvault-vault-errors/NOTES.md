# #3630 - template/unvault vault error wrapper chain

- Issue: https://github.com/weirdbricks/krikri/issues/3630
- Class: tier 1 behaviour (missing cause Origin)

**What diverged.** The template lookup (filtered path) and unvault lookup
did not expose the vault loader's decrypt failure as the innermost cause
stanza with the file Origin; unvault also skipped the loader's text
decoding path.

**Repro origin.** `/tmp/audit-lookups/file-vault` and template/unvault vault probes.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
