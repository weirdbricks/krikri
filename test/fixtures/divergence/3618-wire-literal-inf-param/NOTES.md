# 3618 - non-finite literal task parameters

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: task-param wire / YAML `.inf`/`.nan` literals

## What diverged

YAML `.inf`/`.nan` literals in module params were serialized through
`YAML::Any#to_json`, which raised `Infinity not allowed in JSON`, so tasks
(`fail: msg: .nan`, `ping: data: .inf`, `debug: msg: .inf`) were silently
skipped with "Warning: Skipping task". Real ansible runs them, formatting the
native floats as Python str() (`nan`) for the error header and `NaN`/`Infinity`
in JSON dumps. krikri now encodes non-finite literals through the native-wire
sentinel and decodes them in the plugin param path.
