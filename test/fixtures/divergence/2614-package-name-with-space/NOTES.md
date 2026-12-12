# #2614 - a `name:` string with a space is one package spec

- Issue: https://github.com/weirdbricks/krikri/issues/2614
- Class: package action backend request parsing (apt)

Ansible's list-typed `name:` option splits a STRING on commas only
(`check_type_list`), so `name: "bash coreutils"` is a single spec that apt's
cache cannot resolve: the task fails `No package matching 'bash coreutils' is
available` before apt-get runs. krikri split any space-containing string into
several names, so the same task installed both packages and reported ok.

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri), under `--check`: the failure
above, registered as `{"changed": false, "failed": true, "msg": ...}` with no
cache keys.
