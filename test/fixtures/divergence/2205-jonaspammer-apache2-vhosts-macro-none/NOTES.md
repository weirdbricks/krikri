# jonaspammer.apache2: Run a Apache configuration files syntax check

`apache2ctl -t` rejected the role's generated virtualhost file, so the round's
play failed where real ansible's passed.

- issue: #2205
- role: jonaspammer.apache2 (ubuntu), round `logs___1796193418`
- phase: cold (block 33) and warm (block 32)
- task: Run a Apache configuration files syntax check
- divergence: `ok` (ansible) against `fatal` + "AH00526: Syntax error on line 16
  of /etc/apache2/sites-enabled/vhosts.conf: Invalid command 'None'"

## Root cause

The role's `templates/vhosts.conf.j2` renders a log directive through two
nested macros. `_MACRO_LOG("ErrorLog", vhost.errorlog)` has no `errorlog` in the
default vhost, so its body emits nothing, and ansible-core's
`AnsibleEnvironment.concat` returns `None` for the empty node list. Real ansible
renders that `None` output node as nothing (its environment carries the
`None -> ''` finalize for every `{{ }}` node, a macro body's included). krikri
built a macro body's evaluator without its host engine, so the `None` reached
`{{ }}` unfinalized and printed as Python's repr: the literal `None` line in the
generated file. apache parses it as a directive and the syntax check fails, and
the role's `fail` task after it fails the play (exit 2 instead of 0).

## Corpus fit

`playbook.yml` runs the role's own virtualhost template task with the role's own
`defaults/main.yml` and `vars/main.yml` (the round's files, shipped under
`roles/`), adapted only to run against localhost: owner/group dropped and the
destination moved into the playbook directory. The round's *next* task is the
`apache2ctl -t` check the file failed, which needs an apache install a replay
host does not have; the debug task after it shows exactly what that check read,
which is where the diverging line is visible.

`expected.out` is real ansible-playbook 2.21.6's transcript for `playbook.yml`,
captured with `bin/krikri-capture-case`.
