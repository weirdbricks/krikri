# #2524 - dockpack.base_conda warns for win_shell's k=v-shaped command line

- Issue: https://github.com/weirdbricks/krikri/issues/2524
- Role: `dockpack.base_conda` (rocky), round `round29949106`, both phases
- Class: output gap - krikri printed an extra deprecation block

**What diverged.** krikri's PLAY RECAP-adjacent stderr carried one more
deprecation block than real ansible's:

```
[DEPRECATION WARNING]: Merging legacy k=v args ('/AddToPath', '/D',
'/InstallationType', '/RegisterPython') into task args. This feature will be
removed from ansible-core version 2.23.
Origin: <WORK>/roles/dockpack.base_conda/tasks/install.yml:151:18
```

for the role's `win_shell: '{{ win_download_dir }}\{{ win_installer }}
/InstallationType=AllUsers /RegisterPython=1 /AddToPath=1 /S
/D={{ miniconda_dir }}'` beside an `args:` mapping. Real ansible prints
nothing for that task: it is skipped on the round's rocky host.

**Why krikri had it wrong.** The legacy k=v merge deprecation (issue #792,
`playbook_parser.cr`'s `warn_legacy_kv_args_deprecation`) asks
`parse_kv`'s `check_raw` question through `RAW_COMMAND_MODULES`. That set
listed only the posix free-form modules (command/shell/script/raw), so a
`win_shell:` command line was read as `key=value` params and its own
`/InstallationType=AllUsers` tokens became k=v keys. ansible-core's
`FREEFORM_ACTIONS` (`constants.py`'s `MODULE_REQUIRE_ARGS` + `WIN_MOVED`) also
holds `win_command`/`win_shell`, bare and FQCN, so real's `parse_kv(
check_raw=True)` keeps those tokens in `_raw_params` and names no key.

**Fix.** `module_registry.cr`'s `RAW_COMMAND_MODULES` is now exactly
ansible-core's `FREEFORM_ACTIONS` (bare, `ansible.builtin.*`,
`ansible.legacy.*` and `ansible.windows.*` spellings of `win_command`/
`win_shell` added), which fixes the free-form parse (`cmd` rather than k=v
params) as well as the deprecation key set. A command special such as
`chdir=` in a `win_shell:` line still warns, exactly like real.

**Fixture.** The role's `tasks/install.yml:150-154` task verbatim. The
role's block-level `when: ansible_os_family == 'Windows'` is carried by the
task itself and `ansible_os_family` is pinned to `Debian`, the non-Windows
value that kept the block skipped on the round's host. The role's
Windows-only vars are left undefined: a skipped task never templates them,
every bit as in the role. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
