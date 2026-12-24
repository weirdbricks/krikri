# #3440 - a braced tmpfs_options element that does not evaluate

- Issue: https://github.com/weirdbricks/krikri/issues/3440
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text (the module fails on both engines; the wording differs)

## What diverged

`mounts[].tmpfs_options` is a list of dicts. An element given as a string
goes through check_type_dict: a string starting with `{` is parsed as JSON,
then as a Python literal, and when neither works the error is
`unable to evaluate string as dictionary`.

krikri's mirror of that conversion treated the malformed braced element like
any other non-dict string and reported `dictionary requested, could not parse
JSON or key=value`, which is the wording for a string with neither braces nor
`=`. The bare rescue around the JSON parse hid the difference.

```
 real 2.21.6:  ... we were unable to convert to dict: unable to evaluate string as dictionary
 krikri before: ... we were unable to convert to dict: dictionary requested, could not parse JSON or key=value
```

The argument-validation failure happens before any daemon is contacted, so
this case needs no Docker daemon. `expected.out` (and `exit_code.txt`, real's
rc 2) were captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
