# tcharl.ansible_nameserver: Assert | debug network facts

- issue: https://github.com/weirdbricks/krikri/issues/2379
- role: tcharl.ansible_nameserver
- round dir: `logs___1796496870/tcharl_ansible_nameserver`
- phase: cold (block 5, identical in warm and check)
- task: Assert | debug network facts, which dumps the result of the
  preceding `Assert | Network facts` (`roles/tcharl.ansible_nameserver/
  tasks/assert.yml:3`, `setup: gather_subset: [network]`)
- divergence: bytes differ (8552 B ansible, 7834 B krikri)

## What diverged

The role gathers only the `network` subset and then prints the whole
`ansible_facts` dict of that gather. Three things differed:

1. `ansible_env.SSH_TTY` was missing, and `ansible_env._` named
   krikri's own plugin binary instead of the module interpreter. Real's
   setup task ran as a command of the target's shell over `ssh -tt`
   (issue #2302's fix), but only the IMPLICIT Gathering Facts call was
   marked with the session; an explicit `setup:` task's payload was not.
2. `ansible_ssh_host_key_{ecdsa,ed25519,rsa}_public(+_keytype)` were
   missing. Ansible's `SshPubKeyFactCollector` is part of setup.py's
   `minimal_gather_subset`, so every gather carries it; krikri only ran
   it when `ssh_pub_keys` was asked for by name, never as part of min.
3. `ansible_systemd` was present. Real's `SystemdFactCollector` is NOT
   in `minimal_gather_subset`, so a `gather_subset: [network]` or
   min-only gather has no such fact - only `all` (the default) and an
   explicit `gather_subset: systemd` do.

## Why the case asserts slices instead of dumping the dict

The dict is the round host's own facts (addresses, clock, sshd host
keys), so a transcript of it can never be replayed. The case keeps the
real setup task verbatim and asserts the two entries the subset decides:
whether `ansible_systemd` is in the gather at all, and which
`ansible_ssh_host_key_*` facts the min bundle contributed.

`ansible_systemd` is the one that reproduces on a machine without root:
the round host's `ssh_host_key_*` facts were only readable because the
role runs the setup with `become: true` (this box has no sshd host keys
at all), and the case cannot require root. On a systemd-managed host
real answers `false` here and the pre-fix engine answered `true`; on a
host with readable `/etc/ssh/ssh_host_*_key.pub` the ssh key list is
where the other half of the fix shows. The `ansible_ssh_host_key_*` half
is covered in-process by `test/unit/ssh_pub_keys_facts_test.cr`, which
pins that the collector belongs to the min bundle.

The role's `become: true` is dropped: it only decided whether `/etc/ssh`
was readable, not which collectors ran. The verbatim task YAML is
`Assert | Network facts` in `playbook.yml`, and `Assert | debug network
facts` keeps its `debug: var:` shape, only narrowed to the two keys above
(the same narrowing 1569/1584 needed for their whole-dict dumps).

The ssh key half is checked host-independently: the case asks the
filesystem which key algorithms the collector must have found (first of
`/etc/ssh`, `/etc/openssh`, `/etc` that holds any readable
`ssh_host_<algo>_key.pub`) and asserts the gathered `ansible_ssh_host_key_*_public`
facts are exactly those algorithms. Values and counts are never pinned, and
the transcript (a passing `assert`) is identical on every host. On a host with
no readable keys the assertion is vacuous; on a host with keys, a subset gather
that drops the collector fails it. (The normaliser's `ssh_host_keys` mask is
no longer needed by this case.)

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `inventory.ini` pins the interpreter on the
`[local]` host, which silences the discovery warning in both engines.
