# 3618 - YAML !!binary parameters

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: YAML scalar conversion / binary params

## What diverged

A `!!binary aGk=` param became a Crystal Bytes value: scalar stringification
produced `Bytes[104, 105]` and container serialization raised
`Can't serialize Slice(UInt8) to JSON` (skipping the task). Real's PyYAML
loader keeps bytes that template to their text ("hi"), so scalar/dict/list
debug messages and set_fact containers all show "hi". krikri converts the
bytes to their string text in the YAML conversion helpers.
