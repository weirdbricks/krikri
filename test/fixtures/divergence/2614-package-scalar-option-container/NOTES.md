# #2614 - a container under a package scalar option is the backend's

- Issue: https://github.com/weirdbricks/krikri/issues/2614
- Class: package action backend argspec (apt), native YAML containers

`ansible.builtin.package` has no argument spec of its own: the action plugin
delegates to the manager module and THAT module's argspec validates the args,
so a container under a scalar option is converted (`type: str` ->
`check_type_str`'s Python repr) or rejected (`type: bool`) by apt's checker.

krikri resolved package options against no spec at all, so a YAML list kept
its comma-joined wire text (`state: [present]` read as the valid string
`present` and the task ran) and a dict kept its JSON text (`got:
{"a":"b"}` instead of Python's repr).

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri), under `--check`:

- `state: [present]` -> `value of state must be one of: ..., got: ['present']`
- `state: {a: b}` -> `..., got: {'a': 'b'}`
- `state: "{{ {'a': 'b'} }}"` -> the same repr
- `force: [true]` -> `argument 'force' is of type list and we were unable to
  convert to bool: <class 'list'> cannot be converted to a bool`
