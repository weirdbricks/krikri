- issue: #2010 (https://github.com/weirdbricks/krikri/issues/2010)
- tasks: two `include_role:` of collection roles with `ANSIBLE_COLLECTIONS_PATH=envcoll`

## What diverged

With `ANSIBLE_COLLECTIONS_PATH` set, krikri still searched `~/.ansible/collections`
and `/usr/share/ansible/collections` after it, and searched the configured paths
AHEAD of the playbook-adjacent `collections/` dir. Real ansible-core 2.21.6 does
neither:

- `ns.co.r` ships in both `collections/` and `envcoll/`; real serves it from the
  playbook-adjacent `collections/` (krikri served `envcoll/`).
- `ns.only.r` ships only under the case HOME's `~/.ansible/collections`; real
  reports the role as not found, because the set variable replaces that default
  (krikri found and ran it).
