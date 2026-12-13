# #2760 - import_playbook applies the entry's vars, tags and when: (--skip-tags)

- Issue: https://github.com/weirdbricks/krikri/issues/2760

**What diverged.** The inverse of the `--tags` case: with the entry's
tag merged onto the play, `--skip-tags importtag` filters the whole
imported play out in real (PLAY banner, empty recap); krikri ran the
child task.

**Fixture.** One imported play with `tags: [importtag]`; `flags.txt`
passes `--skip-tags importtag`. `expected.out` is real ansible-core 2.21.6.
