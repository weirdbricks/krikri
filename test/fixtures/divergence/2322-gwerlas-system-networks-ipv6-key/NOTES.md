# #2322 - gwerlas.system: ansible.posix.sysctl's `key:` alias

- Issue: https://github.com/weirdbricks/krikri/issues/2322
- Role: `gwerlas.system` (round reported from the #2317 verification, cold phase)
- Class: `networks-ipv6-support|cold|changed` (task failure, then the rest of
  the role never ran)

**What diverged.** `tasks/networks.yml:41`, the role's "Networks - IPv6
support" task, spells the sysctl key the way `ansible.posix.sysctl`'s
argument_spec documents it: `key:` (sysctl.py:423 declares
`name=dict(aliases=['key'], required=True)`). Real ansible resolves that alias
and reports `ok`; krikri only ever read `name`, so the same task failed with
`[ERROR]: Task failed: Module failed: missing required argument: name` and the
role stopped there - the whole networks/storages/users tail of the role never
ran, so the transcripts diverge from that task onward.

**Fixture.** The role's failing task verbatim, with `become` and its
`notify:` handler dropped (a corpus case runs unprivileged and has no
handlers) and `sysctl_file:` pointed at a scratch path so neither engine reads
or writes the machine's own `/etc/sysctl.conf`. `system_networks_disable_ipv6`
is the role's default (`false`), so the task renders exactly as it did in the
round: `state: absent`, `value: omit`, which real reports as `ok`/unchanged
without touching the file.

`env.txt` turns deprecation warnings off for both engines: the task's only
warning is `ansible.posix.sysctl`'s own "Importing 'to_native' from
'ansible.module_utils._text'" one, which the 2.1.x module line raises and 2.2.x
does not. krikri pins `ansible.posix` 2.1.0 in its baked collection table, so
its answer does not depend on what a controller has installed - recording the
case without the pin would pin the CONTROLLER's collection release instead of
the alias bug this case is for.
