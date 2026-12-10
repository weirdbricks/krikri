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
