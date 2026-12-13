# 2509 - aalaesar.backup_nextcloud: `get nextcloud status`

Role: `aalaesar.backup_nextcloud` (ubuntu), round `1796922416`, cold and warm.

## What diverged

`tasks/nc_facts.yml`'s first task runs `php <webroot>/occ status --output=json`
with `become_method: su`, `become_user: www-data` and `become_flags: -s /bin/sh`.

krikri built sudo's command line for every become task, so the su flags became
sudo's own: `sudo -s /bin/sh -u www-data -- <plugin>`. sudo read that as "run
the shell /bin/sh with the arguments -u www-data", and the task failed in the
transport:

    fatal: [testhost]: FAILED! => {"_connection_failure": true, "changed": false,
      "msg": "Plugin execution failed on remote",
      "stderr": "/bin/sh: 0: cannot open www-data: No such file\n", "stdout": ""}

ansible-playbook escalated with su, ran the module as www-data, and reported
the module's own failure (the host had no `php`):

    fatal: [testhost]: FAILED! => {"changed": false, "changed_when_result": false,
      "cmd": "php /opt/nextcloud/occ status --output=json",
      "msg": "Error executing command.", "rc": 2, ...}

## This case

Replayed on a controller that is not root, where su can never escalate: it
sits at its password prompt, and ansible's local connection books the
expiring `become_success_timeout` as UNREACHABLE carrying the collected
prompt. That is the same transport verdict the round's host reached one step
later, and it is what pins the su command line krikri must build.

Captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.

## The second round of this same task

With su escalation in place the run still diverged, this time on the errno:
ansible reported `[Errno 2] No such file or directory: b'php'` with `rc: 2`,
krikri `[Errno 13] Permission denied: b'php'` with `rc: 13`.

The module runs as www-data but inherits the directory the transport left it
in - the SSH login user's home, `/root`, mode 700 - so it cannot even stat its
own working directory. krikri's exec probe resolved the bare `php` through
`Process.find_executable`, whose `Dir.current` default failed with EACCES on
that directory, and that errno was reported as the command's own failure.
Ansible's Popen only ever stats PATH candidates, so it reached ENOENT.
Resolution is now a plain PATH search (`RunCommandFailure.search_path`), which
never consults the working directory.

That trigger cannot be expressed in the corpus: it needs the module to really
run as another user, and the replay harness is the unprivileged suite user,
where `su` never escalates (the case above). It is pinned in-process instead by
`test/unit/command_shell_failure_shape_test.cr` ("command whose working
directory cannot be stat'd", which poisons `PWD` to reach the same libc call)
and by `test/unit/run_command_failure_test.cr`, and was verified end to end
against real ansible-core 2.21.6 by running this role's task as root in a
container whose `/root` is unreadable to www-data: ansible printed the ENOENT
transcript, krikri now prints it byte for byte.
