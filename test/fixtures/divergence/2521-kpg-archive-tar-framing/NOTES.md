# kpg:archive - tar/gzip framing of the archive it leaves behind

- issue: https://github.com/weirdbricks/krikri/issues/2521
- found by: `krikri-playbook-generator` (playbook `000029-multi-archive-chaos`)
- krikri 0.9.3608 (debug) at commit b5c5ffc54d1d
- signature: `kpg-state:1ba3727644bb`

## What diverged

The round's `community.general.archive` task (`force_archive: true`,
`format: gz`, one small source file) printed the same output on both engines
but left a differently sized archive at the destination:

```
-file	changed	f	0	0	400	28	/tmp/kpg-work/dest-0400.txt	f	0	0	400	189	/tmp/kpg-work/dest-0400.txt
+file	changed	f	0	0	400	28	/tmp/kpg-work/dest-0400.txt	f	0	0	400	106	/tmp/kpg-work/dest-0400.txt
```

Real ansible's archive was 189 bytes, krikri's 106. The same gap is visible in
the module's own result (`size:`), which the generator's playbook registers but
does not print.

## Root cause

`community.general.archive` hands its tar to Python's `tarfile` with no
`format:` argument, so `tarfile.DEFAULT_FORMAT` (PAX_FORMAT since Python 3.8)
applies, and hands a gz archive to `gzip.GzipFile`. Two of tarfile's PAX-only
choices and one gzip header field are part of the file's size:

- `TarInfo.mtime` comes from `os.stat`'s `st_mtime`, a FLOAT, and
  `create_pax_header` writes any float field at full precision into a
  preceding `././@PaxHeader` member. Every member therefore carries an
  `mtime=<repr of the float>` pax record (the ustar header keeps the same
  value rounded to a whole second) - an extra 512-byte header block plus a
  record block per member.
- `TarFile.close()` pads the archive with NULs up to `RECORDSIZE` (10240),
  not merely the two end-of-archive blocks.
- The gzip header's FNAME field holds the destination's basename (with a
  trailing `.gz` stripped), its XFL byte is 2 at level 9 and its OS byte 255.

krikri wrote a plain ustar tar (no pax records, ending at 2048 bytes) through
Crystal's `Compress::Gzip::Writer`, whose header carries no FNAME field.
Both compressions are zlib deflate at level 9, so once the payload and header
match the byte counts match exactly: `gzip -dc` of real's file and of krikri's
now agree byte for byte apart from gzip's own MTIME stamp, which is the wall
clock in both.

## The case

The playbook is the round's `Archive #29.0` task (dest Jinja-rendered,
`force_archive: true`, `format` Jinja-rendered) with `delegate_to`/
`delegate_facts` and the generator's `group: '{{ kpg_group }}'` extra var
dropped, and `dest:` pointed into the case's scratch tree. Two probes follow it
and print only what the module wrote, in a form no recording could pin to a
clock:

- the destination's gzip FLG byte (`od -An -tx1 -j 3 -N 1`), read as "does the
  header carry FNAME": `True` on real ansible, `False` before this fix;
- the length of the decompressed tar (`gzip -dc ... | wc -c`): 10240 on real
  ansible, 2048 before this fix.

`test/unit/archive_tar_framing_test.cr` pins the framing directly (PAX member,
pax record length/`mtime` value, rounded ustar mtime field, RECORDSIZE padding,
FNAME/XFL/OS header bytes, gzip trailer) plus the plugin's own end-to-end
output for the round's task shape.
