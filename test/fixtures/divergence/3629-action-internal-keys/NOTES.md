# 3629 - action-internal keys in set_fact / add_host

- Issue: https://github.com/weirdbricks/krikri/issues/3629
- Class: actions set_fact / add_host dropping user-supplied internal keys

## What diverged

krikri's `set_fact` and `add_host` actions dropped or overwrote user-supplied
internal-looking keys (`_verbosity`, `_krikri_setfact_source_file`) instead of
preserving them like real ansible. Real ansible keeps `_verbosity` as the
literal user value on the fact and in `hostvars` for a host added by
`add_host`, alongside the normal keys.
