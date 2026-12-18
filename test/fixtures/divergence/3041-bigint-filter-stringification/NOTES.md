# 3041 - bigint sentinel leaked into string filters

Issue: https://github.com/weirdbricks/krikri/issues/3041

## What diverged

A YAML/template integer wider than Int64 (`9999999999999999999999`) travels
through krikri's JSON model as the internal marker string
`BIGINT_SENTINEL_PREFIX + digits` (`src/krikri/param_sentinels.cr`). Real
ansible has a Python int, whose `str()` is the bare decimal digits, so its
string/hash filters hash, encode and quote those digits. krikri's `py_str`
returned the marker verbatim, so `to_uuid`, `md5`, `sha1`, `b64encode`,
`quote` and `human_to_bytes` saw the marker string (wrong values or a
parse failure), and `comment` accepted it as a string where real fails with
`'int' object has no attribute 'replace'`.

## Cause

`Krikri::KrikriJinjaFilters.py_str` did not unwrap
`Krikri.bigint_digits`, and `comment` accepted any JSON string without
checking for the sentinel. `py_str` now returns the bare digits,
`py_type_name` reports the sentinel as `int`, and `comment` rejects it the
way real rejects an int operand.
