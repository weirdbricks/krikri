# ansistrano.deploy: synchronize's rsync argv under `become: true`

- issue: #2018 (https://github.com/weirdbricks/krikri/issues/2018)
- role: ansistrano.deploy (ubuntu)
- round: round29932121 (krikri 0.9.3250, commit b195ae51dfef)
- phase: cold and warm (blocks 19 and 21)
- task: ANSISTRANO | RSYNC | Rsync application files to remote shared copy
- divergence: the task fails on both engines (the round's host had no rsync),
  but the argv ansible.posix's action plugin built differs in two ways:

  ```
  ansible: --rsh='/usr/bin/ssh -S none ...' --rsync-path='sudo -u root rsync'
  krikri:  --rsh='ssh -S none ...'                       (no --rsync-path at all)
  ```

  The module resolves its ssh through `get_bin_path('ssh', required=True)`,
  so real reports `/usr/bin/ssh`; and the action plugin derives
  `--rsync-path` from the task's own escalation
  (`if self._play_context.become and not rsync_path:`), so a play-level
  `become: true` makes real escalate the REMOTE rsync even though its module
  runs unescalated on the controller. Without it the remote shell ran a bare
  `rsync`, so the round's transcript said `bash: line 1: rsync: command not
  found` where real said `sudo: rsync: command not found`; the same text
  difference repeated in the deployment's own `fail:` message.

- round versions: krikri 0.9.3250 (debug build), ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is a capture of `playbook.yml` from real ansible-core 2.21.6
over this directory with `bin/krikri-capture-case`. `<WORK>` stands in for the
case's scratch directory.

- the task runs inline instead of through the role, so the role defaults it
  reads are spelled out as play vars; `roles/ansistrano.deploy/` is the role
  tree the round ran, so the real YAML is in the case too.
- the round's ssh target is `127.0.0.1:1`, the repo's dead endpoint stand-in
  (1681/1688/1704): rsync's ssh dial is refused before any host state is
  touched, and the failed result still carries the complete `cmd` string,
  which is what diverged. `ansible_connection=ssh` in the inventory is what
  keeps the target remote, since the corpus harness passes `-c local`.
- `gather_facts: false`: the task needs no facts (krikri's own Gathering
  Facts block is a separate divergence).
- `collections/` + `env.txt` pin ansible.posix 2.1.0, the collection the round
  resolved the task from. Its synchronize module imports
  `to_text`/`to_bytes`/`to_native`/`_collections_compat` through
  `ansible.module_utils`, which is where the round's module-payload
  deprecation block comes from; the newer collection on this box imports the
  non-deprecated paths, so without the pin the capture would contain a
  transcript krikri cannot produce.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2018-ansistrano-deploy-rsync-become-rsync-path

The task body was lifted from
`roles/ansistrano.deploy/tasks/update-code/rsync.yml:6`.

## Divergent block

### ansible

```
fatal: [testhost]: FAILED! => {"changed": false, "cmd": "/usr/bin/rsync --delay-updates -F --compress --delete-after --archive --rsh='/usr/bin/ssh -S none -o Port=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null' --rsync-path='sudo -u root rsync' --out-format='<<CHANGED>>%i %n%L' <WORK>/ root@127.0.0.1:/var/www/my-app/shared/.shared-copy", ...}
```

### krikri (before the fix)

```
fatal: [testhost]: FAILED! => {"changed": false, "cmd": "/usr/bin/rsync --delay-updates -F --compress --delete-after --archive --rsh='ssh -S none -o Port=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null' --out-format='<<CHANGED>>%i %n%L' <WORK>/ root@127.0.0.1:/var/www/my-app/shared/.shared-copy", ...}
```
