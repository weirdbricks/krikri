# #2760 - import_playbook applies the entry's vars, tags and when: (--list-tags)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** Same missing tag chain as the `--list-tasks` case, seen
through `--list-tags`: real lists `[importtag]` as both the play's and the
task's tag set, krikri listed none.

**Fixture.** One imported play with `tags: [importtag]`; `flags.txt`
passes `--list-tags`. `expected.out` is real ansible-core 2.21.6.
