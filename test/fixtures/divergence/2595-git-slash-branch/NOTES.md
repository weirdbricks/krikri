# #2595 - git: a HEAD checkout on a slash-named branch

- Issue: https://github.com/weirdbricks/krikri/issues/2595
- Module: `ansible.builtin.git`
- Class: behaviour (krikri failed a clone real completes)

## What diverged

git.py's `head_splitter()` keeps the LAST of three parts
(`newref.split('/', 2)[-1]`), so every component after `refs/heads` survives:
a repository whose default branch is `release/1.x` answers `release/1.x`.
krikri split the ref on every slash and kept the last one, `1.x`, so
`version: HEAD`'s checkout asked for a branch that does not exist:

    fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to checkout branch 1.x HEAD", ...}

Every task that touches a repository whose HEAD is a slash-named branch failed
that way - the very first clone included - where real 2.21.6 clones and
checks out normally. The same value feeds `fetch()`'s depth refspec set
(`+refs/heads/<branch>:...`), so the shallow re-run is pinned here too.

Live-verified against ansible-core 2.21.6 with a local bare fixture; no
network or remote host is involved.

## Case

The fixture repository is rebuilt inside the case tree with pinned commit
metadata, so the transcript's shas are stable. `inventory.ini` pins the
interpreter, and `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
