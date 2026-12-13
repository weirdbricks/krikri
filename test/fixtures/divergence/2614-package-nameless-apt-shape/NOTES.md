# #2614 - a nameless apt `package:` request is apt.py's own no-request exit

- Issue: https://github.com/weirdbricks/krikri/issues/2614
- Class: package action backend result shapes (apt, no package requested)

Ansible's `package:` action plugin forwards the args to the apt module on a
Debian host. With no `name:` (or an empty list) apt.py's `install()` answers
`changed: false` and `main()` appends `cache_updated`/`cache_update_time`; the
`state: absent` path exits inside `remove()` with nothing but `changed`.
krikri's own dispatch answered all of these with an invented
`msg: "Nothing to do"` (the RPM family's shape) and no cache keys.

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri), under `--check`:

- `package: {state: present}` -> `changed/cache_updated/cache_update_time`, no msg
- `package: {state: absent}` -> `changed` only
- `package: {name: [], state: latest}` -> the present-family cache-keyed shape
