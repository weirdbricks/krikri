# #2642 - git_config's get_bin_path search list

- Issue: https://github.com/weirdbricks/krikri/issues/2642
- Module: `community.general.git_config` (12.5.0)
- Class: behavior gap (task succeeded where real fails)

## What diverged

`git_config` resolves git with `get_bin_path('git', required=True)`, and
ansible-core's `get_bin_path` searches `$PATH` plus `/sbin`, `/usr/sbin` and
`/usr/local/sbin` - it does NOT add `/bin` or `/usr/bin`. krikri handed its
shared probe `/sbin /usr/sbin /bin /usr/bin` instead, so on a host whose PATH
lacks `/usr/bin` real failed with
`Failed to find required executable "git" in paths: <PATH>:/sbin:/usr/sbin:/usr/local/sbin`
while krikri found `/usr/bin/git` and configured the file.

## Fixture

The failing task replaces PATH with a nonexistent directory through its own
`environment:` keyword (the shape both engines apply to the module process),
so the play's other tasks - and the interpreter pin in `inventory.ini` - are
unaffected. The asserted text is the searched list itself, which is what
distinguishes the two engines.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
