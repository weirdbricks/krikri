# apt package cache_updated after an all-Hit refresh

- issue: https://github.com/weirdbricks/krikri/issues/3192
- role: hifis.gitlab_base (confirm-ubuntu, round 1797921245)
- phase: cold and warm, `TASK [hifis.gitlab_base : Install or upgrade GitLab.]`

## What diverged

The role's `package: {name: gitlab-ee, state: present, update_cache: yes}`
task carries `cache_updated` from apt.py's comparison of the apt cache mtime
before and after its refresh: `updated_cache_time != post_cache_update_time`.
An all-Hit `apt-get update` leaves both the update-success stamp and
`/var/lib/apt/lists` untouched, so real ansible reports `cache_updated: false`.
krikri marked it true whenever the refresh ran.

## The case

The playbook reduces the task to a `NAME=VER` pin that misses after the
refresh, so the failure result carries both cache keys without installing
anything. The private aptroot (same shape as #2039) plus the copied
`sources.list` let both engines run a real apt cache refresh as the invoking
user; the source list names `{{ playbook_dir }}/repo`, so the local repository
travels with the scratch copy and apt's own state stays out of the host.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
