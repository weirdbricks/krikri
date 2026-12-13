# 2080 - mysql_info's missing-driver [ERROR] block is suppressed under no_log

- Issue: https://github.com/weirdbricks/krikri/issues/2080
- Role: robertdebock.mysql (rocky), round round29933822, `tasks/main.yml:79`
  "List databases" under `--check`
- Evidence: `logs___1796026179/robertdebock_mysql/compare_check.diff` (that
  round directory is gone; this case is the issue's own task)

## What diverged

The role's `List databases` task runs `ansible.mysql.mysql_info` with
`no_log: true`. In check mode the earlier `package:` task never installs the
driver packages, so the module's bootstrap import gate
(`module_utils/mysql.py`) fails before any connection attempt with a fixed
text. Real ansible prints the whole `[ERROR]: Task failed: Module failed: ...`
block - message plus the task's `Origin:` excerpt - above the censored fatal
line, exactly as it does for every failed no_log task; krikri's no_log gate
prints only the censored fatal line, so the block was missing (599 B real vs
239 B krikri).

The wording is ansible's own constant, built only from the driver names it
accepts and the `ansible_python_interpreter` advice, so it carries none of the
task's data - the gate now clears it for the mysql_* modules.

## Case

The issue's task verbatim (its `{{ mysql_socket }}`/`{{ mysql_root_password }}`
values are unused before the import gate, so they are kept as the role's own
literals' stand-ins). `flags.txt` carries `--check`, the round's invocation.

The gate probes whichever interpreter the task runs the module under for
PyMySQL/MySQLdb, so the case ships its own `python3` helper (the corpus
README's case-relative helper convention) that keeps site-packages off and
clears `PYTHONPATH`, making both engines see a driver-less Python regardless
of what the capturing box has installed. `inventory.ini` pins it with
`./python3`. `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
