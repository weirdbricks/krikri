# #3614 - result dump escapes JSON object keys

- Issue: https://github.com/weirdbricks/krikri/issues/3614

python_json_value interpolated object keys without JSON escaping, so a
module result key containing a quote or backslash produced invalid JSON
on the status-line dump. Keys now go through `.to_json` like every other
JSON string.
