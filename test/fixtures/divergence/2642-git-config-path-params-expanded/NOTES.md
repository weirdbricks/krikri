# #2642 - git_config's `path`-typed parameters are expanded

- Issue: https://github.com/weirdbricks/krikri/issues/2642
- Module: `community.general.git_config` (12.5.0)
- Class: behavior gap (`repo`/`file` reached `git` verbatim)

## What diverged

`repo` and `file` are declared `type: path`, and AnsibleModule expands every
path-typed parameter during validation (`check_type_path` is
`os.path.expanduser(os.path.expandvars(value))`) before the module body runs.
Real therefore ran `git config -f <home>/tilde.conf`, `-f <home>/dollar.conf`
and `--local` inside `<home>/repo`, and echoed the expanded path in the
result's `diff` headers. krikri passed the raw text through, so `~/tilde.conf`
became a literal `-f '~/tilde.conf'` and the task failed with git's
`error: could not lock config file ~/tilde.conf: No such file or directory`,
and `repo: '~/repo'` failed on its own `cd ~/repo`.

## Fixture

`HOME` is the case's own scratch home (`<WORK>/home`), so `~`/`$HOME` never
reach a real home directory; the `git init` task seeds the repository that the
`repo: '~/repo'` task writes into. The read-back task prints the three files
the two engines had to produce, so a write that landed somewhere else fails
the case even if the result dict matched.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
