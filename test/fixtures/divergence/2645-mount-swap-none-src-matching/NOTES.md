# #2645 - mount matches `name: none` swap lines on the destination alone

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: the geerlingguy.swap shape, `mount: {name: none, src: /swapfileN, fstype: swap, opts: sw, state: present}`
  and `mount: {name: none, src: /swapfile1, state: absent_from_fstab}`, against
  a fstab holding two swap entries

## What diverged

Every swap entry shares the `none` destination, so mount.py's line matcher
(used by both `_set_mount_save_old` and `unset_mount`) also compares the src
for a `none`/`swap` line:

```python
if (ld['name'] != escaped_args['name'] or (
        'src' in args and ld['name'] == 'none' and
        ld['fstype'] == 'swap' and ld['src'] != args['src'])):
```

krikri matched on the destination alone, so:
- `state: present` for `/swapfile2` rewrote the `/swapfile1` line (two
  identical /swapfile2 entries, `changed: true` where ansible reports ok);
- `state: absent_from_fstab` for `/swapfile1` removed both swap lines.

Found in the mount review for this issue (a role with more than one swap file
hits it immediately).

## Corpus fit

Both states only edit the fstab, so the case replays in-process; `fstab:
./fstab` writes inside the case's own scratch directory. `collections/` +
`env.txt` pin ansible.posix 2.1.0 (the release the round resolved).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-swap-none-src-matching`.
