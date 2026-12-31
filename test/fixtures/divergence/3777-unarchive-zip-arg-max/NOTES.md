# #3777 - unarchive zip inspection blew ARG_MAX on a large archive

- Issue: https://github.com/weirdbricks/krikri/issues/3777
- Class: tier-1 behavioural bug (task fails where real succeeds) + tier-2 error text

## What diverged

For zip archives `plugins/unarchive.cr`'s `inspect_zip` batched every member's
stat, archive checksum and destination checksum into single shell commands.
An archive with enough members (4001 here) pushes one `stat -c ... -- <paths>`
command past Linux's `MAX_ARG_STRLEN` (131072 bytes), so spawning
`/bin/bash -c <command>` failed with E2BIG ("Argument list too long") and the
task failed. Real Ansible's `ZipArchive.is_unarchived` inspects each member
with per-member Python `os.lstat`/md5 calls and never builds a huge argv.

The fix chunks all three inspection helpers at `MEMBER_CHUNK_SIZE` (200), the
same size the post-extraction attribute pass already used.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
