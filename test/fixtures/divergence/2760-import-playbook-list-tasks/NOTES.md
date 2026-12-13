# #2760 - import_playbook applies the entry's vars, tags and when: (--list-tasks)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** real shows the entry's tag on the imported play and on
every task in it (`TAGS: [importtag]`); krikri showed `TAGS: []` for both
because the entry's tags never reached the play's tag chain.

**Fixture.** One imported play with `tags: [importtag]`; `flags.txt`
passes `--list-tasks`. `expected.out` is real ansible-core 2.21.6.
