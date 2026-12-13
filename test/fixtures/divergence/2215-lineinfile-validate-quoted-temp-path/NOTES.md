# 2215 - lineinfile shell-quoted the `validate:` temp path

- Issue: https://github.com/weirdbricks/krikri/issues/2215
- Role: `devoinc.sudo` (ubuntu), round round29936818, krikri 0.9.3377.

## What diverged

The role validates the edited sudoers with a validator that quotes the
staged path itself:

```yaml
    validate: 'visudo -cf "%s"'
```

Real ansible splices the staged temp path in RAW (`validate % tempfile` in
lineinfile.py, copy.py, template.py, blockinfile.py, replace.py and
assemble.py), leaving the quoting to the playbook command. krikri instead
shell-single-quoted the path before splicing it, so the quotes became part of
the file name visudo was handed - `visudo -cf "'/etc/.krikri-playbook-
lineinfile-<hex>.tmp'"` - and visudo reported it missing:

    [ERROR]: Task failed: Module failed: failed to validate: rc:1 error:visudo: unable to open '/etc/.krikri-playbook-lineinfile-bc4403c84813a360.tmp': No such file or directory

The task failed on both engines' cold and warm runs of the role (real ansible
reported `changed`), so the play stopped a task early and the recap fell from
`ok=5 changed=3 failed=1` to `ok=2 changed=0 failed=1`.

## Case

The role's failing task, copied verbatim apart from its destination: it edits
the case's own `sudoers` copy instead of `/etc/sudoers`, so no root and no
system state. Same quoted `validate:`, which is the whole trigger.
