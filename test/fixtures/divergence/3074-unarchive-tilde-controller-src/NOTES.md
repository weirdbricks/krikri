# #3074 - unarchive controller-side src with a leading ~

- Issue: https://github.com/weirdbricks/krikri/issues/3074
- Role: `alexanderjardim.tomcat` (`alexanderjardim.oracle_jdk`, ubuntu, round `round29960869`)
- Modules: `ansible.builtin.unarchive`
- Class: check-mode output gap / controller-side src resolution

**What diverged.** `alexanderjardim.oracle_jdk`'s `unpacks Jdk7` task uses
`src="{{ oracle_jdk_download_dir }}/{{ oracle_jdk_package }}"`, whose role
default is `~/Downloads/jdk-7u60-linux-x64.tar.gz`. Under `--check`, real
ansible-playbook's unarchive action plugin calls `os.path.expanduser(source)`
before `_find_needle` (unarchive.py:75), so its controller-side miss names
the expanded absolute path (`$HOME/Downloads/...`). krikri handed the literal
`~/Downloads/...` to its controller lookup and reported that literal in the
`[ERROR]` block, caused-by segment and fatal `msg`. An existing archive under
`~/Downloads` likewise failed instead of being extracted/staged.

**Why.** Controller-side src resolution was duplicated per action plugin and
`unarchive`'s action-specific `expanduser` step was missing. The shared
`Krikri::NeedleLookup.resolve` now takes an `expand_user` flag for unarchive,
and every "Could not find or access" emitter builds its wording through
`NeedleLookup.not_found_message`/`not_found_clause`.

**Fixture.** The role's failing task, adapted only to run against localhost
with HOME pointed at the scratch tree (as the corpus harness always does);
`flags.txt` carries `--check`. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
