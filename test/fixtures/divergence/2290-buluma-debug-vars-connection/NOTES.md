# 2290 - buluma.debug: `debug: var: vars`, the connection magic vars

- Issue: https://github.com/weirdbricks/krikri/issues/2290
- Role: `buluma.debug` (rocky)
- Task: `buluma.debug : Show vars` - `ansible.builtin.debug: var: vars`
- Round: `krikri-role-tester/logs___1796313144/buluma_debug` (the round the
  issue's pasted diff came from; #2287 fixed the device facts it also shows)

## What diverged

The role dumps the whole variable scope, so every gap in the fact/var set
lands in one transcript. What was left after #2287's device-fact fix was an
EXTRA `"ansible_connection": "ssh"` key in krikri's dict (plus, in the same
dict, `ansible_ssh_host`/`ansible_ssh_port`/`ansible_ssh_user`).

ansible builds the `vars` snapshot at the end of
`VariableManager.get_vars()` and only afterwards lets
`PlayContext.update_vars()` copy the RESOLVED connection into the task's
variables. So a connection that came from a play/task `connection:` keyword,
the `-c` default or a `remote_user:` setting is in the task's own scope
(`{{ ansible_connection }}` answers) but NOT inside `vars`, and neither are
the legacy `ansible_ssh_*` aliases it synthesizes. A variable layer that
sets one of those spellings itself (inventory, play/task vars, facts,
extra vars) IS in the snapshot, before and after.

krikri filled all of them into the context before building its snapshot, so
`debug: var: vars` printed them and real did not.

The same transcript also printed every host's `vars.hostvars.<host>` entry,
and there krikri carried FIVE play-scoped magic vars real's entries do not
have: `ansible_play_name`, `ansible_play_hosts_all`, `ansible_play_hosts`,
`ansible_play_batch` and the deprecated `play_hosts` alias. ansible-core
2.21.6's `HostVars.raw_get()` builds each entry from
`get_vars(host=host, include_hostvars=False)` with no play, so
`_get_magic_variables()` never enters its `if play:` blocks - while the
play-INDEPENDENT ones (`ansible_forks`, `ansible_verbosity`,
`ansible_check_mode`, `ansible_diff_mode`, `ansible_inventory_sources`,
`ansible_playbook_python`, `ansible_config_file`) ARE in the entry.

## What the case asserts

`debug: var: vars` cannot be pinned verbatim: every value is the recording
host's own facts and environment. `roles/show_connection_vars` is that task
narrowed to the connection-magic membership answers, which are the same on
any host, plus the two values (`ansible_connection`, `ansible_ssh_host`)
that must keep resolving outside the dict. The play's `connection: local`
keyword and the inventory's `ansible_host`/`ansible_port` stand in for the
round's plain SSH target.

Its second task pins the hostvars half: `ansible_play_name` still answers
for the running host, but none of the five play-scoped names is IN
`hostvars[inventory_hostname]`, while `ansible_forks` is - the membership
answers, so the transcript stays host-independent.

`roles/buluma.debug` is the role the task came from, kept whole for
reference; the play runs only the narrowed role.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `inventory.ini` pins the interpreter on the
`[local]` host.
