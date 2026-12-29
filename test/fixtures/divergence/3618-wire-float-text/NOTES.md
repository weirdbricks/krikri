# 3618 - Python float str() for non-string param coercion

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: task-param wire / float text formatting

## What diverged

A non-string float literal coerced to a str/path parameter used Crystal's
`Float64#to_s`, turning `1.0e-07` into `1.0e-7`. Real Python str(1e-07) is
`1e-07` (and `1e+20`, `1.0`). krikri now formats float demotion with Python's
str(float) spelling.
