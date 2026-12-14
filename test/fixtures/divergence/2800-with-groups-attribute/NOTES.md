# #2800 - with_groups is not a loop keyword

- Issue: https://github.com/weirdbricks/krikri/issues/2800
- Task: `debug:` carrying `with_groups:`

**What diverged.** ansible-core 2.21.6 has no `groups` lookup plugin
(`groups`/`hostvars` are magic VARIABLES), so `Task.preprocess_data` does
not rewrite `with_groups:` into `loop:`; the key stays in the task data
and `Base._validate_attributes` refuses the playbook at LOAD time
(rc=4, Origin at the key, no play banner). krikri treated every
`with_*` key as a lookup loop and ran the play, failing the task at run
time with `The lookup plugin 'groups' was not found.` - a different
failure class and message.

The hand-kept loop-key lists krikri used also carried `csv` and `tar`,
which name no lookup plugin either; those and any typo'd `with_<name>`
were accepted the same way. Only names real's lookup loader resolves (the
builtin lookup plugins plus the builtin runtime's lookup redirects onto
installed collections) are loop keywords.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; every committed case
omits it, so the capture ran with `PYTHONWARNINGS=ignore`. Everything else is
real ansible-core 2.21.6's own transcript, exit status 4 included.
