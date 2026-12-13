# RedHatOfficial.rhel9_cis_server_l1: subelements loop item keeps the `files` key

- issue: https://github.com/weirdbricks/krikri/issues/2280
- role: RedHatOfficial.rhel9_cis_server_l1 (rocky)
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796302949/RedHatOfficial_rhel9_cis_server_l1
- phase: cold (block 713)
- task: Ensure All User Initialization Files Have Mode 0740 Or Less Permissive - Fix Init Files Permissions
- divergence: the loop item's parent dict keeps the registered find result's `files` key here and not under ansible-playbook

## What diverged

The role loops the file task over

```yaml
loop: '{{ q(''ansible.builtin.subelements'', found_init_files.results, ''files'', {''skip_missing'': True}) }}'
```

ansible's subelements lookup pops the subkey out of each parent it walks
(`lookup/subelements.py`: `sublist = subvalue.pop(subkey, [])`), so the parent
half of every yielded `[parent, child]` row arrives WITHOUT `files`:

```
changed: [testhost] => (item=[{'changed': False, ..., 'matched': 3, ...}, {'path': '/home/rocky/.bash_logout', ...}])
```

krikri kept the key, so its item carried the whole `files` list as well, and
the transcript differed on every row. The pop lands on a per-row copy: ansible
leaves the registered `found_init_files` variable itself intact, which is what
krikri now does too.

## Corpus fit

`expected.out` is real ansible-core 2.21.6's transcript for the role's task,
captured with `bin/krikri-capture-case`. Its only change from the round's YAML
is that the loop's source is pinned in the playbook's `vars:`: re-running
`find` on this machine would put the scratch tree's own inode/timestamp values
in the recording, and the divergence is in what subelements hands the loop, not
in the find result's contents. The `files` entry's `path` is
`{{ playbook_dir }}/files/.bash_logout`, a committed 0644 file the file module
then chmods, so the module has something real to act on and the printed path
normalizes to `<WORK>`.

The role's `when:` block references role variables (`low_complexity`,
`file_permission_user_init_files`, ...) that do not exist outside the role, so
it is dropped, exactly as in the other cases extracted from this role.

## The other divergence in this issue

The same round's cold diff also showed `ansible_mounts` entries printed with
krikri's invented `opts` key instead of ansible's `options`/`dump`/`passno`/`uuid`
columns. That one has no corpus case - a mount table is host state, so no
recording of it could replay anywhere else - and is pinned by
`test/unit/ansible_mounts_numeric_stats_test.cr` instead.
