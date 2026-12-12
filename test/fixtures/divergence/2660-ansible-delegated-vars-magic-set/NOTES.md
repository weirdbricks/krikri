# #2660 - a delegated task's `ansible_delegated_vars` set was built from a hand-picked inventory subset

- Issue: https://github.com/weirdbricks/krikri/issues/2660
- Playbook: the `debug: var=ansible_delegated_vars` probe
  krikri-playbook-generator appends to every generated playbook (kpg
  signatures `b2a8ad720b16` check mode / `ad0f2d1292fe` real mode), adapted to
  a two-host local inventory
- Class: output gap - a delegated task's variable set

## What diverged

For `delegate_to:`, real answers `ansible_delegated_vars[<delegate>]` with
`VariableManager.get_vars(play, host=delegated_host, task,
include_hostvars=True)` (`vars/manager.py`
`get_delegated_vars_and_hostname`; `inventory_hostname` is then overwritten
with the ORIGIN's). So the delegate's set carries everything a task variable
scope has: the play-level magic vars (`ansible_play_hosts`,
`ansible_play_hosts_all`, `ansible_play_batch`, `ansible_play_name`,
`ansible_run_tags`, `ansible_skip_tags`, `ansible_check_mode`,
`ansible_diff_mode`, `ansible_verbosity`, `ansible_forks`,
`ansible_inventory_sources`, `ansible_version`, `ansible_config_file`,
`ansible_playbook_python`, `ansible_play_role_names`, `ansible_role_names`,
`ansible_dependent_role_names`, `role_names`, `play_hosts`, `environment`), the
play's own `vars:`/`vars_files:`, the task's role params/defaults/vars, extra
vars, the `vars` snapshot and a `hostvars` key.

krikri emitted only the delegate's inventory vars plus `group_names`,
`groups`, `ansible_facts`, `ansible-host/port/user/connection` and
`inventory_hostname[_short]` - 7 keys where real printed 30+ - so every
module-coverage round showed this diff and hid the module differences behind
it (it was misattributed to flatpak, stat, wait_for, openssl_csr and others
in the same rounds; see 2644/2646/2653/2654/2656).

The issue's claim that real puts no `hostvars` in the delegate's set is
wrong: it is there (`include_hostvars=True`). What the raw `var:` dump also
shows is `hostvars` for INVENTORY hosts only - real resolves the implicit
localhost lazily, so a machine whose inventory defines no localhost has no
such entry in the dump.

## What this case pins

Two local hosts (`kpgdv1`, `kpgdv2`, one group) and a play naming only
`kpgdv1`, with `delegate_to: kpgdv2`:

- the delegate's key set (`keys() | sort | join(' ')`) at play scope and from
  inside a role with defaults/vars/params, so a missing key fails as loudly
  as an extra one;
- the play-level magic VALUES (`ansible_play_name`, `ansible_play_hosts_all`,
  `ansible_play_batch`, `ansible_check_mode`/`ansible_diff_mode`,
  `ansible_verbosity`/`ansible_forks`, `ansible_run_tags`/`ansible_skip_tags`,
  `ansible_inventory_sources`, `ansible_version.string`, `environment`), the
  play's own `vars:`, the role's defaults/vars/params inside the role, plus
  `hostvars` listing only inventory hosts and the origin's
  `inventory_hostname` stamped over the delegate's (`short` stays the
  delegate's).

The readings go through `msg:` instead of dumping the whole dict with `var:`:
a whole-dict dump makes real print its two READ-deprecation blocks for the
tagged `vars` and `play_hosts` values inside it, a warning-tier gap krikri
does not model (the module rounds mask it; this case would otherwise be
pinned by it rather than by the set).

`expected.out` is real ansible-playbook 2.21.6's transcript for this playbook
and inventory (`bin/krikri-capture-case`), never krikri's own output.
