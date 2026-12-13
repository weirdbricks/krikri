# #2761 - an imported play's vars_files resolve against its own file

- Issue: https://github.com/weirdbricks/krikri/issues/2761

**What diverged.** real resolves a play's `vars_files:` against the directory
of the file the play was loaded from (`VariableManager` searches
`play.get_search_path()`, whose entry is the play's own Origin directory), so
a play imported from `sub/child.yml` reads `sub/extra.yml`. krikri handed
every per-play executor the TOP-LEVEL playbook's directory, so the same play
read the top-level `extra.yml` instead - or left the variable undefined when
no top-level copy existed. There is no fallback to the top-level directory
either: an imported play with a file that only exists beside the top-level
playbook sees it as missing.

**Fixture.** The issue's repro (an imported play's `extra.yml` beats the
top-level one), a play imported two levels deep (the grandchild's own
`deep/` copy wins), an `import_playbook:` entry `vars:` that the child's
`vars_files:` value overrides (#2760), and a missing-file play whose first
candidate exists only beside the top-level playbook - real skips both
candidates and leaves the variable undefined, rc=0. `expected.out` is real
ansible-core 2.21.6.
