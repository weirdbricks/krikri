# 3324 - file: timestamp format without a year used 2000 instead of Python's 1900 default

- Issue: https://github.com/weirdbricks/krikri/issues/3324
- Module: `ansible.builtin.file` (`plugins/file.cr`), found during the
  code-quality audit of the plugin

## What diverged

`file: state=touch modification_time="0130" modification_time_format="%m%d"`
asks Python's `time.strptime` to parse a value whose format carries no year.
Python's strptime fills an omitted year with 1900; krikri's
`assemble_touch_timestamp` passed an absent `%y` through the `%y` two-digit
mapping with a 0 sentinel, which maps `00` to 2000 - so the diff's
`after.mtime` was a century in the future.

The case seeds the file's mtime to 0 and runs the touch under `--diff` with
`access_time: preserve`, so the transcript pins the computed epoch value
(the read is in memory, avoiding filesystems that clamp pre-1901 mtimes)
without depending on the recording host's timezone (`TZ=UTC` in `env.txt`).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
