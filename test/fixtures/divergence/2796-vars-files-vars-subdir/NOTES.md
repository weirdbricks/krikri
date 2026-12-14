# #2796 - vars_files searches the sibling vars/ directory

- Issue: https://github.com/weirdbricks/krikri/issues/2796

**What diverged.** real's `vars_files:` search is
`VariableManager` -> `DataLoader.path_dwim_relative_stack(play.get_search_path(),
"vars", entry)`. For each search path (the directory of the file the play was
loaded from, role paths first when the play lives in a role) it tries
`<dir>/vars/<entry>` **before** `<dir>/<entry>`, skipping the `vars/` form when
the entry's first path component already is `vars`; an absolute or `~` entry
bypasses the search. `VariableManager` then appends the loader basedir (the
play's own file directory for a top-level and an `import_playbook` play alike -
verified against the installed ansible-core 2.21.6 source and live). krikri only
ever looked beside the play's file, so `vars_files: [extra.yml]` with the file in
`vars/` left the variable undefined, and a copy sitting beside the playbook
silently won over the `vars/` one.

**Fixture.** Five plays, each pinning one part of the order: a top-level play
with both `extra.yml` and `vars/extra.yml` present (`vars/` must win), an entry
written as `vars/extra.yml` (the double-`vars/` skip), an imported play whose
`extra.yml` exists only beside the TOP-LEVEL playbook (real leaves `marker`
undefined - the basedir fallback is the imported file's own directory), a second
imported play whose file lives in `sub/vars/`, and a templated entry
(`"{{ vf }}"`) resolving into `vars/`.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; every committed case
omits it, so the capture ran with `PYTHONWARNINGS=ignore`. Everything else is
real ansible-core 2.21.6's own transcript.
