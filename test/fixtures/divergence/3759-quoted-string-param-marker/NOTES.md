# 3759-quoted-string-param-marker

- Issue: https://github.com/weirdbricks/krikri/issues/3759
- Class: Quoted YAML string param marker handling in BasePlugin

## What this pins

The quoted-string wire marker (`QUOTED_STRING_PARAM_PREFIX`) is demoted once in
BasePlugin#initialize and observed by plugins through `quoted_string_param?`.
A literal quoted JSON-looking `paths:` string must stay one literal path
(`find` warns it is not a directory) rather than decoding as a JSON array.
Removing the duplicate unreachable handling from `demote_wire_param` leaves
that exact real-ansible transcript unchanged.
