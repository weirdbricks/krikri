# 3748 - BasePlugin#true?/#false? do not strip whitespace like Ansible boolean()

Issue: https://github.com/weirdbricks/krikri/issues/3748

## What diverged

`file` with `recurse: " yes "` passed strict `type: bool` validation (which
already strips) but `BasePlugin#true?` checked `value.downcase` without
stripping, so the recurse was treated as false and `child.txt` kept mode 0644
instead of being chmodded to 0750.

## Cause

`BasePlugin#true?` and `#false?` now normalize with `downcase.strip`, matching
Ansible's `boolean()` (`lower().strip()`).
