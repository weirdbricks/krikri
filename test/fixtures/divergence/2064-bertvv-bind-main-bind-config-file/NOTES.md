# bertvv.bind: Main BIND config file

- issue: #2064 (https://github.com/weirdbricks/krikri/issues/2064)
- role: bertvv.bind v5.1.0 (rocky), round `logs___1796008593/bertvv_bind`
- task: Main BIND config file (verbatim, `roles/bertvv.bind/tasks/main.yml:99`)
- divergence: ansible failed `No filter named 'ipaddr'.`; krikri rendered the
  template (cold: krikri `changed`, warm: `ok`) and continued to the service
  and handler tasks.

## What diverged

`templates/etc_named.conf.j2:183` renders a reverse zone through the BARE
`ipaddr` filter:

```jinja
zone "{{ (network | ipaddr('revdns'))[-(9+(network|regex_replace('^.*/','')|int)//2):] }}" IN {
```

ansible-core's builtin runtime redirects the bare name to
`ansible.netcommon.ipaddr`. krikri pins ansible.netcommon **8.1.0**, which
ships no `ipaddr` filter and no `meta/runtime.yml` redirect onward to
ansible.utils, so under the pinned snapshot real ansible-core 2.21.6 fails
at template compile with `No filter named 'ipaddr'.` (issue #2032 had made
krikri resolve the bare spelling from the newer netcommon 8.7.1 found on an
unpinned controller, which the round shows is wrong).

## Corpus fit

`env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree,
which holds the ansible.netcommon **8.1.0** release: its MANIFEST.json,
meta/runtime.yml and the plugins/filter package, so it shadows the
controller's newer netcommon and reproduces the pinned snapshot's routing (a
bare, empty path would not: ansible-core's `COLLECTIONS_SCAN_SYS_PATH` then
falls back to the bundled 8.7.1 found on PYTHONPATH). The filter package is
part of the round's output, not just of its routing: ansible's loader imports
it while resolving the bare name, and the pinned 8.1.0 files print the three
`ansible.module_utils` deprecations krikri models since issue #2070 - hence
the bigger tree and the trailer in `expected.out`.

The play runs the real task as a trimmed `bertvv.bind` role (verbatim task
+ the real `etc_named.conf.j2` + the real handler), with only
`bind_config`/owner/group defined so the module's args finalize. Both
engines fail while compiling the template, before its other variables are
ever read.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2064-bertvv-bind-main-bind-config-file`,
never from krikri's own output.
