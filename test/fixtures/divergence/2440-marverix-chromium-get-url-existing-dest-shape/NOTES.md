- issue: #2440
- role: marverix.chromium (v2.0.1, from galaxy)
- round: round29944316 (logs___1796653262)
- phase: warm (block 12)
- task: Download the file
- divergence: bytes differ (1316 B ansible, 1126 B krikri)
- round versions: krikri 0.9.3546 (debug), ansible-playbook [core 2.21.6]

The role's warm rerun reaches `Download the file` with
`/tmp/chromium.tar.xz` already on disk and its sha1 matching the role's
`chromium_archive_sha1`, so get_url short-circuits before any request with
`msg: file already exists`. The task registers the result and evaluates
`changed_when: "response.status_code != 200"`, which fails (the skip result
has no `status_code`) and makes ansible print the whole register:ed dict.

get_url.py reaches both `file already exists` exit_json calls by spreading its
module-level result dict (`**result`), so that dict also carries `elapsed`
(the initial 0 - no download ran) and the masked `url`. krikri built its skip
result from the stat block alone, so a task printing the dict emitted
`"uid": 0}` where ansible emitted `"elapsed": 0, ... "uid": 0, "url": ...`.

## Divergent block

```
ansible: ... "dest": "/tmp/chromium.tar.xz", "elapsed": "<TIME>", "gid": 0, "group": "root", "mode": "0644", "msg": "file already exists", "owner": "root", "size": 108503668, "state": "file", "uid": 0, "url": "https://github.com/.../chromium....tar.xz"}
krikri:  ... "dest": "/tmp/chromium.tar.xz", "gid": 0, "group": "root", "mode": "0644", "msg": "file already exists", "owner": "root", "size": 108503668, "state": "file", "uid": 0}
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The play is the role's own `tasks/download.yml` task with the role's
`vars/main.yml` values pinned inline, except `chromium_archive_tmp`, which
points into the case's scratch directory so nothing is written outside it. A
small file whose sha1 is pinned as `chromium_archive_sha1` stands in for the
108MB archive, so the matching-checksum skip needs no network and no real
host (the role's real default hash would never match a stand-in).

The stat block's `uid`/`owner`/`mode`/`size` are the staged file's, which both
engines read on the capture machine, so the case is only re-capturable on a
host where the suite can create that file as the same user - the same
constraint every corpus case that runs a module touching a scratch file has.
