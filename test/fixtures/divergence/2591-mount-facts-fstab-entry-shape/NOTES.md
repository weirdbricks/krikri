# #2591 - mount_facts entry shape from an fstab-format source

- Issue: https://github.com/weirdbricks/krikri/issues/2591
- Class: ansible.builtin.mount_facts (core module), output parity

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

`ansible.builtin.mount_facts` reads whatever files `sources:` names, so the
case pins its own fstab-format file (`fstab.txt`, addressed as
`{{ playbook_dir }}/fstab.txt`) instead of the host's `/proc/mounts`. Every
mount point in it is nonexistent on any test host, so no size/inode stats
are collected and the recorded transcript stays host-neutral — real facts
like `size_available` move between two runs and could never be pinned.

Divergences this case closes in `plugins/mount_facts.cr`:

1. An empty list member is a real fnmatch pattern. `devices: ['']` matches
   no device in real (`module.params["devices"] or ["*"]` receives `['']`,
   which is truthy), while krikri dropped empty members and therefore
   matched EVERY mount. Same for `fstypes: ['']`. The module's own argument
   spec splits a scalar string with `str.split(',')`, which also keeps an
   empty field.
2. A repeated source file warns. Real checks the list AFTER expanding the
   `all`/`static`/`dynamic` aliases and warns
   `mount_facts option 'sources' contains duplicate entries, repeat sources
   will be ignored: [...]` (Python list repr, in expanded order). krikri
   emitted no such warning.
3. The `UUID=` device text: real resolves `UUID=<u>` through
   `blkid --uuid <u>` for the device FILTER (and only there), and copies
   the parsed field into the result unchanged, so the entry still says
   `device: UUID=<u>`. krikri overwrote the field with the resolved path.
   The `fstab.txt` here uses a UUID that cannot resolve on any host, so
   this case alone cannot pin that half; the unit test in
   `test/unit/mount_facts_test.cr` ("keeps the fstab UUID= device text
   while the device filter sees the resolved path") pins it with a fake
   `blkid` on PATH. `blkid`'s stdout carries a trailing newline
   (`subprocess.check_output` text mode), so real's exact-device pattern
   does not match a resolved UUID entry — krikri now reproduces that too.

Real behaviours NOT reproduced here, deliberately (documented so the next
reader does not assume they were reviewed and found equal):

- `gen_mounts_by_file` tries the Solaris `/etc/vfstab` (7 columns) and
  `/etc/mnttab` (5 columns with a 10-digit timestamp) parsers before the
  fstab parser, and drops a whole file's entries when any line raises
  (`IndexError`/`ValueError` from a line with fewer than 4 columns or a
  non-numeric dump field). krikri parses Linux fstab columns only and skips
  a malformed line. Both are outside this repo's Linux/posix scope (see the
  plugin's class comment) and cannot be triggered by a well-formed Linux
  `/etc/fstab`.
- `get_mount_size` reports `block_size` from `f_bsize` while `size_total`
  uses `f_frsize`; krikri's `stat -f` mirror uses `%S` (f_frsize) for both.
  Every mount on the capture host has `f_bsize == f_frsize`, so no
  transcript can pin the difference (NFS is where they diverge).
- `mount_binary: null` with `sources: [mount]` crashes real with a
  `TypeError` traceback in `get_bin_path(None)`; krikri cannot reproduce a
  Python traceback, and its resulting failure text is not compared here.
- `get_partition_uuid`'s `udevadm info` fallback for ancient lsblk is not
  implemented; `uuid` is null for both engines on every case here.
