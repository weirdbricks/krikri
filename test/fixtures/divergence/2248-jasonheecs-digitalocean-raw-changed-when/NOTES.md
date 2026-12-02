# #2248 - jasonheecs.digitalocean: a failing raw task's raising changed_when

- Issue: https://github.com/weirdbricks/krikri/issues/2248
- Role: `jasonheecs.digitalocean` (round `logs___1796247513`, cold and warm)
- Class: output gap (error text)

**What diverged.** `tasks/debian.yml`'s "Install Python 2.x" task is a `raw:`
command registered as `python_check` with `changed_when: not
python_check.stdout | search('/usr/bin/python')`. `search` is an Ansible
*test*, not a filter, so both engines fail the clause with "Syntax error in
expression: No filter named 'search'." - and on that node the raw command
itself had already failed (`rc: 100`, `msg: non-zero return code`). Real
reported the wrapper as `Task failed: Action failed: ...` / `Task failed:
Action failed.`; krikri said `Module failed`, because it keyed the segment on
"the result had already failed" rather than on "the result came from a module"
(a `raw:` task has no module side: ansible's `raw` action hands the command
straight to the connection and builds the result dict itself, so its
`UnifiedTaskResult` is not a module result and never gets the module error
class).

**Fixture.** The role's task YAML verbatim, with one adaptation: the role's
command is `which python || sudo apt-get update && sudo apt-get install -qq -y
python-simplejson`, and the divergence only appears once that command FAILS,
so the case runs an equally failing command instead of installing packages on
the capture machine. Everything else (the `raw:` action, the register, the
raising `changed_when`) is the role's own. The pinned transcript also covers
the fatal dump, where the suppressed module-side exception moved to
`changed_when_suppressed_exception` exactly as real does.
