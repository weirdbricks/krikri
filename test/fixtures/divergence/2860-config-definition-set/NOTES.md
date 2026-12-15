# #2860 - config lookup resolves only a fraction of real's config definitions

- Issue: https://github.com/weirdbricks/krikri/issues/2860
- Class: missing definition data behind a lookup.

## What diverged

Real's `config` lookup resolves any name `ansible-config list` knows (220
definitions in ansible-core 2.21.6), each cast through the type its definition
declares. krikri modeled only the handful of defaults a few roles had needed
(COLOR_*, DEFAULT_FORKS/TIMEOUT/ROLES_PATH, ...), so
`lookup('config', 'DEFAULT_REMOTE_USER')` failed the task with "No config
definition exists for 'DEFAULT_REMOTE_USER'" where real answers None (and
`DEFAULT_VAULT_IDENTITY` -> "default").

## What this fix reproduces

The whole definition table - every name, its declared type, the env vars it
reads and its resolved default - is baked from 2.21.6's `ansible/config/
base.yml` by `scripts/gen_ansible_config_definitions.py`
(`src/krikri/ansible_config_definitions_data.cr`); the env layer is still
resolved at run time and cast through the declared type. Unknown names keep
failing with real's own wording (issue #2755).

`DEFAULT_LOCAL_TMP` is asserted by `type_debug` rather than value: real
resolves it to a per-process `ansible-local-<pid><rnd>` mkdtemp directory, so
its text can never be pinned to a transcript. `DEFAULT_ROLES_PATH` expands
`~` against the case's scratch HOME, which the transcript normalizes to
`<WORK>`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
