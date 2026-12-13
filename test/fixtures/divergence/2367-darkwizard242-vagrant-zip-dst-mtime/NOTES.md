# #2367 - darkwizard242.vagrant: the EL extract reruns a zip whose wall clock is a DST time

- Issue: https://github.com/weirdbricks/krikri/issues/2367
- Role: darkwizard242.vagrant 2.5.9 (rocky), round round29941466
- Class: behavioural bug - the warm rerun of an
  `unarchive: remote_src: true` zip reported `ok` on real ansible and
  `changed` on krikri, so the PLAY RECAP's `changed` counter and the block
  count diverged

**What diverged.** The role's `EL Family | Extract vagrant archive`
(`tasks/install_el.yml:15`) unpacks
`vagrant_<version>_linux_amd64.zip` into `/usr/local/bin`. The round's warm
phase re-ran it over the files its own cold phase had extracted:

```
TASK [darkwizard242.vagrant : EL Family | Extract vagrant archive]
ok: [testhost]          <- ansible
changed: [testhost]     <- krikri
```

**Why krikri had it wrong.** `ZipArchive#is_unarchived` compares every
member's `zipinfo -T -s` timestamp against the extracted file's mtime, and
that timestamp is a DST-less DOS wall clock. Ansible's
`_valid_time_stamp` turns it into an epoch with
`time.mktime(time.struct_time(match.groups() + (0, 0, -1)))` - the ninth
field is `tm_isdst = -1`, so libc resolves the wall clock with the host's
OWN DST rules. krikri passed `tm_isdst = 0` instead (its comment claimed
ansible filled in a 0), i.e. it read every timestamp as local STANDARD
time. Hashicorp's release zip records `2025-08-21 03:17:31`, a DST date, so
on a DST-zone host - the round's - krikri's epoch sat one hour away from
the mtime `unzip` had written and the rerun re-extracted a file real
ansible left alone.

**Fix.** `plugins/unarchive.cr#ansible_mktime` sets `tm_isdst = -1`, the
value ansible's own `_valid_time_stamp` builds, so the wall clock resolves
with the host's DST rules exactly as real's `mktime` call does. A wall
clock recorded in another zone still mismatches and still re-extracts, as
real does.

**Fixture.** The role's failing task is copied verbatim into the playbook
(the role's defaults supplied inline) and run against localhost twice, so
the second run is the round's warm rerun. The archive is a stand-in
carrying the role's two member names (`vagrant`, `LICENSE.txt`) and its
real release zip's DOS timestamps, kept beside the playbook;
`owner:`/`group:` are dropped because the round ran as root while a case
runs as the invoking user (real's ownership clause is not what diverged
here). `env.txt` pins `TZ=America/New_York`, the zone those timestamps
were recorded in: the DST resolution is the trigger, so the recording and
every replay must share the zone rather than inherit the runner's.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
