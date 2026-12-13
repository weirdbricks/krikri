# #2760 - import_playbook applies the entry's vars, tags and when: (--tags)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** real unions the entry's `tags:` onto every imported
play, and its extend=True tag chain makes every task in that play inherit
them. `--tags importtag` therefore runs the untagged child task in real;
krikri printed the PLAY banner with no task and an empty recap.

**Fixture.** One imported play with `tags: [importtag]`; `flags.txt`
passes `--tags importtag`. `expected.out` is real ansible-core 2.21.6.
