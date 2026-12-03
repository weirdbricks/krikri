# redhat_sap.sap_s4hana_deployment: Use SAPCAR to extract SWPM SAR file

- issue: https://github.com/weirdbricks/krikri/issues/2265
- role: redhat_sap.sap_s4hana_deployment (v1.1.0)
- round dir: `logs___1796285138/redhat_sap_sap_s4hana_deployment` (round 29938169, ubuntu, krikri 0.9.3414 at commit 28daaf04209d)
- phase: cold and warm, "block 4 TASK [redhat_sap.sap_s4hana_deployment : Use SAPCAR to extract SWPM SAR file]"

## What diverged

The role's defaults leave every SAP path blank, so this task's template resolves
to `/ -xvf / -manifest SIGNATURE.SMF` and its `chdir:` to the empty string.
Real ansible's command.py gates its `os.chdir` on Python truthiness:

```python
chdir = module.params['chdir']
if chdir:
    chdir = to_bytes(chdir, errors='surrogate_or_strict')
    try:
        os.chdir(chdir)
```

An empty string is falsy, so no chdir happens at all and the command runs in the
module's own cwd. Executing `/` (a directory) then fails with EACCES, and
`run_command`'s own OSError branch reports it as `rc: 13`, `cmd` the shlex-joined
argv string, empty stdout/stderr and the fixed "Error executing command." message.

krikri treated the empty string as a real chdir (every Crystal string is truthy),
so it failed earlier with "Unable to change directory before execution: [Errno 2]
No such file or directory: b''", reported `cmd` as the argv list and kept the
null start/end/delta keys. `BasePlugin#chdir_param` now folds an empty `chdir:`
to none, and command/shell/expect/script read the parameter through it.

## The case

The play runs the whole role, as the round did, and `roles/` carries that role's
`tasks/main.yml` and `defaults/main.yml` verbatim - the blank defaults are what
make `chdir:` render empty, so they are part of the trigger. Only `become: true`
and `gather_facts: true` are dropped from the round's play: the corpus never
escalates, and the divergent values are resolved before either matters.

The transcript is the task's own failure: `[ERROR]` block with the EACCES text,
`Origin:` pointing into the role, and the fatal result with the joined `cmd`
string, rc 13 and no start/end/delta keys. Before the fix krikri's transcript
instead carried the chdir-failure message, an argv-list `cmd` and null
start/end/delta; after it, the transcript is byte-identical to real
ansible-core 2.21.6, whose side `expected.out` was captured with
`bin/krikri-capture-case`.
