# 2534 - async_status job-file shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2534
- Found by the kpg-playbook discovery stats (async_status divergent in
  19.9% of last-5-weeks cases); live-replayed here against
  ansible-core 2.21.6 with hand-seeded job files.

## What diverged

krikri's async_status answered a seeded job file the way its own
launch stub is shaped, not the way ansible's module + action plugin
read one: an unparsable (still-being-written) job file reported
"could not find job" instead of the still-running base dict; an
int `finished` warned a controller schema conversion that real
never prints (its action plugin coerces bool() first); a file with
`started` but no `finished` reported finished instead of
not-finished; cleanup reported a krikri-only msg and dropped the
seeded started/finished/stream keys; and a `delay: 0.1` until-retry
collapsed to the 5s default (delay parsed as int), burning every
retry in one tick against the classic async_status poll idiom.

## What this case pins

The playbook seeds the job files itself (an absolute
ANSIBLE_ASYNC_DIR pinned in env.txt, the same trick as
2271-async-no-log-jid), so the transcript is deterministic: the
unparsable poll, the int-finished poll (changed, no warning), the
unknown-jid failure in status mode, and the cleanup result - all
registered shapes via debug, captured from real
ansible-playbook 2.21.6 (`bin/krikri-capture-case`). The remaining
seeded shapes (scalar job files, rc-native failures, traversal and
empty jids, the warnings/deprecations conversion) are pinned at the
plugin level in test/unit/async_status_plugin_test.cr, where a
seeded file needs no playbook round-trip.
