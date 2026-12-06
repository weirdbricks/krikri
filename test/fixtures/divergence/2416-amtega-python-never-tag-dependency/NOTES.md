# #2416 - amtega.python: a `tags: [never]` dependency did not cover its own dependencies

- Issue: https://github.com/weirdbricks/krikri/issues/2416
- Role: `amtega.python` (ubuntu), round `round29942835`
- Evidence: `logs___1796565585/amtega_python/compare_cold.diff` (gone from disk)
- Class: behavioural bug - a task ran on one side only.

## What diverged

`amtega.python/meta/main.yml` pulls in `amtega.proxy_client` with

```yaml
dependencies:
  - role: amtega.proxy_client
    tags:
      - never
```

and `amtega.proxy_client/meta/main.yml` has its own dependency, 
`amtega.check_platform`. Ansible inherits a role entry's tags down the WHOLE
dependency chain (`Block#_get_parent_attribute` extends the tags attribute
with every role in `Role#get_dep_chain`), so on a plain no-`--tags` run the
tagged dependency AND its dependency are filtered out - not even skip
banners are printed, since tag filtering removes the tasks before the play
starts. krikri applied an entry's tags to that one role's own tasks only, so
`amtega.check_platform`'s `Check platform` task ran, and its
`action_plugins/_check_platform.py` failed the play with
"ubuntu distribution is not supported" (ok=1, failed=1) where real answered
the dependency with nothing and ran on into `amtega.python`'s own tasks
(ok=7, failing much later in `gather.yml`).

## Case

`playbook.yml` runs the round's `roles: [amtega.python]` against localhost,
with the three roles copied verbatim under `roles/` - their `meta/main.yml`
files unmodified, and `amtega.check_platform`'s action plugin kept so the
pre-fix run fails exactly as the round did. The only edit is
`amtega.python/tasks/main.yml`, reduced to one debug task: the role's own
`gather.yml` diverges separately (its `version("7", "<")` on the empty
distribution version is the failure real lands on, which krikri handles in
its own case, and `gather.yml`'s `lookup('url', ...)` chain is not what this
issue is about). Nothing runs on the host: the dependency subtree is
tag-filtered and the remaining task is `debug`.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
