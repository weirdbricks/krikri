# 2482 - a `validate:` command that never started reported a shell's 127

- Issue: https://github.com/weirdbricks/krikri/issues/2482
- Role: `aalaesar.manage-bind` (ubuntu), round round29947125, krikri 0.9.3582.

## What diverged

The role's `tasks/install_bind.yml:25` "Setup default zones" task copies BIND's
default zone files with

```yaml
    validate: "/usr/sbin/named-checkzone {{ item }} %s"
```

and on that host `/usr/sbin/named-checkzone` was not installed at all. Real
ansible's `AnsibleModule.run_command` takes the command STRING, shlex-splits it
and execve()s the argv directly (`shell = False`), so the missing binary is an
`OSError` raised inside run_command, which fail_jsons before copy.py's own
`if rc != 0` branch is ever reached:

    [ERROR]: Task failed: Module failed: Error executing command: [Errno 2] No such file or directory: b'/usr/sbin/named-checkzone'
    failed: [testhost] (item=db.root) => {"changed": false, "checksum": "029f89...", "cmd": "/usr/sbin/named-checkzone db.root <TMP>", "msg": "Error executing command.", "rc": 2, "stderr": "", "stderr_lines": [], "stdout": "", "stdout_lines": []}

krikri ran the same command through `/bin/sh -c`, so the validator became a
child that DID start and exited 127:

    failed: [testhost] (item=db.root) => {"changed": false, "checksum": "029f89...", "exit_status": 127, "msg": "failed to validate", "stderr": "/bin/sh: 1: /usr/sbin/named-checkzone: not found\n", ...}

The same shell wrapper also made `>`, `|`, `;`, `&&` and `!` shell syntax where
ansible hands them to the validator as ordinary arguments.

## Case

The role's failing task, kept verbatim apart from what a case cannot honour: the
loop is trimmed to `db.root` (that host already had BIND's other five zone files
in place, so only that item reached the validator), and `owner:`/`group:` are
dropped (their chown needs root and runs before the validation this pins). The
destination is the case's own scratch directory and the zone file is the role's
own `files/db.root`, so the `checksum` above is byte-for-byte the round's.
