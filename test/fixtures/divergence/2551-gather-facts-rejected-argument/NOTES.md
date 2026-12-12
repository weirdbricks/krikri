# 2551 - gather_facts reports a failed fact module the way the action does

- Issue: https://github.com/weirdbricks/krikri/issues/2551
- Playbook: kpg-playbook-generator's gather_facts chaos rows (the recorded
  `0000NN-multi-gather_facts-chaos` playbooks are regenerated per round and
  no longer exist, so this is the minimal repro built from the schema axes
  they exercise: `gather_subset` and `gather_timeout` typed wrong).

## What diverged

`ansible.builtin.gather_facts` is an ACTION plugin that runs the
`ansible.legacy.setup` fact module. When that module fails - a gather_subset
token `get_collector_names` rejects, a gather_timeout the argument spec cannot
convert to int, any argument spec rejection - real books the module under
`failed_modules` and reports "The following modules failed to execute:
ansible.legacy.setup." with the module's own error as a sub-event:

    [ERROR]: Task failed: Action failed: The following modules failed to execute: ansible.legacy.setup.
    ...
    +--[ Sub-Event 1 of 1 ]---
    | <the module's message>
    +--[ End Sub-Event ]---
    fatal: [localhost]: FAILED! => {"ansible_facts": {}, "changed": false, "failed_modules": ...}

krikri failed the task as a plain module failure (`[ERROR]: Task failed:
Module failed: <message>` and `{"changed": false, "msg": ...}`), so both the
transcript and the registered result differed. The unsupported-parameter case
was already handled (issue #933); every other fact-module failure was not.

The fix routes every failure of the gather through the same wrap the action
plugin applies, and gives the failed result what real's discovery adds before
the module runs (the first gather's `discovered_interpreter_python`, the bare
discovery note in `warnings`, and the controller-side [WARNING] line with its
doclink).

## What this case pins

Both rejected-argument shapes in one play, against a localhost whose
interpreter is pinned in `inventory.ini` so no discovery warning (whose text
carries the discovered path, and so is host-dependent) enters the transcript.
The module fails before gathering anything, so the transcript and the two
registered results are host-independent. `expected.out` is real
ansible-playbook 2.21.6's, via `bin/krikri-capture-case`.
