# 3622 - user strings equal to omit/none sentinels

- Issue: https://github.com/weirdbricks/krikri/issues/3622
- Class: omit/none sentinels colliding with literal or templated user text

## What diverged

A literal or templated string equal to `__crystal_ansible_omit__` was dropped
as Ansible's omit (and text containing it had the sentinel stripped), while
`__crystal_ansible_none__` became Python None in params/facts/copy content.
krikri's omit/none markers now live in the U+E000 namespace and user text is
escaped, so these plain-ASCII strings stay ordinary values everywhere.
