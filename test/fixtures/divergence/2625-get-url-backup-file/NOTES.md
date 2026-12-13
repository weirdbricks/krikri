# #2625 - get_url drops backup_file from its registered result

- Issue: https://github.com/weirdbricks/krikri/issues/2625
- Class: `kpg:get_url` review; found by an A/B sweep against real
  ansible-core 2.21.6, not by a stats row.
- Task: `ansible.builtin.get_url` with `backup: true` over an existing dest

**What diverged.** The engines printed the same task status and left the same
files behind (backup name aside - see `2254-kpg-get-url-backup-dest-mode`),
but the register:ed result differed in one key: real get_url exits with
`backup_file`, krikri's result never carried it at all.

get_url.py's tail only sets it when `backup_local` actually ran:

```
if backup:
    if os.path.exists(dest):
        backup_file = module.backup_local(dest)
...
if backup_file:
    result['backup_file'] = backup_file
```

krikri's `backup_dest_if_requested` made the copy and returned nothing, so
the key was absent from every result - including the `{{ r.backup_file }}`
an ansible playbook may read (undefined there, defined on real ansible).

## Corpus fit

`playbook.yml` is the shape the kpg `get_url` tasks use (a registered result
plus a `debug:` that dumps it). A `file://` source keeps the case offline and
deterministic.

The backup's own name embeds the module process's pid and the wall clock, so
the case cannot print the value: both tasks report the result's KEY LIST
(`backed_up.keys() | sort`), which is exactly what makes the key's presence
observable. The second fetch runs without `backup:`, so the transcript also
pins that the key stays absent when no backup was taken (real get_url's
`if backup_file:` guard).
