# 3444 - controller-side src: that cannot be read

- Issue: https://github.com/weirdbricks/krikri/issues/3444
- Class: real failure hidden by a fallback - krikri ran on past the read error

## What diverged

`copy:`, `unarchive:` and `script:` read their controller-side `src:` before
anything else (the vault check for copy/unarchive, the file read for script).
When that read is refused (EACCES), real ansible fails the task with the
loader's read error:

    Task failed: an error occurred while trying to read the file '<src>': [Errno 13] Permission denied: '<src>'

krikri swallowed the error with a bare `rescue`: `copy:` uploaded nothing and
passed the controller path on, and `script:` fell back to running the file in
place, which only failed later in the shell with a different message.

`script:` with a directory src (last task) is a controller lookup miss: real
names the absolute path under "Could not find or access", and krikri used to
run the directory in place.

## How the case makes the source unreadable

The first task `file`-chmods the three sources to 0000, so the case works
from a plain git checkout (git keeps no 000 modes). The case needs a non-root
user: root reads any file regardless of its mode. CI runs as uid 1000.
