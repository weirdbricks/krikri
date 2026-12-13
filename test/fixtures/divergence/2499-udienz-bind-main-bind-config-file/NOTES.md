# #2499 - udienz.bind: Main BIND config file

- Issue: https://github.com/weirdbricks/krikri/issues/2499
- Role: `udienz.bind` (rocky, round29947389, `logs___1796838774/udienz_bind`)
- Task: Main BIND config file (verbatim, `roles/udienz.bind/tasks/main.yml:99`)
- Class: behavioural - ansible failed, krikri rendered and carried on

## What diverged

`templates/etc_named.conf.j2:208` names the ansible.netcommon FQCN spelling of
`ipaddr` while building a reverse IPv6 zone:

```jinja
zone "{{ (network | ansible.netcommon.ipaddr('revdns'))[-(9+(network|regex_replace('^.*/','')|int)//2):] }}" IN {
```

The loop and the `{% if bind_zone.ipv6_networks is defined %}` around it never
run (`bind_zones` is `[]`), but a for-loop's Jinja frame is not soft, so
ansible-core's compiler resolves the name anyway. Against the netcommon
release krikri pins (8.1.0), which ships no ipaddr plugin and no
`meta/runtime.yml` redirect onward to ansible.utils, that resolution fails the
template task: `No filter named 'ansible.netcommon.ipaddr'`. krikri answered
the FQCN from its own native ipaddr family (the KNOWN_MISSING.md note) and so
reported `changed`/`ok` and continued to the service task and the handler -
the round's exit code 0 against ansible's 2.

Issue #2064 fixed the BARE spelling (`| ipaddr`) for the same pin; this case is
the FQCN spelling of the same release gap, which the round shows is wrong too.

## Corpus fit

`env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree,
which holds the ansible.netcommon **8.1.0** release: its MANIFEST.json,
meta/runtime.yml and the plugins/filter package, so it shadows the
controller's newer netcommon and reproduces the pinned snapshot's routing (a
bare, empty path would not: ansible-core's `COLLECTIONS_SCAN_SYS_PATH` then
falls back to a netcommon release that does redirect the name on to
ansible.utils). The filter package is part of the round's output, not just of
its routing: ansible's loader imports it while resolving the name, and the
pinned 8.1.0 files print the three `ansible.module_utils` deprecations krikri
models since issue #2070.

The play runs the real task as a trimmed `udienz.bind` role (verbatim task +
the real `etc_named.conf.j2` + the real handler), with only
`bind_config`/owner/group defined so the module's args finalize. Both engines
fail while compiling the template, before its other variables are ever read.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2499-udienz-bind-main-bind-config-file`,
never from krikri's own output.
