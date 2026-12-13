# #2098 - robertdebock.php: template's empty dest under --check

- Issue: https://github.com/weirdbricks/krikri/issues/2098
- Role: `robertdebock.php` (round round29934026, ubuntu, check phase)
- Class: check-mode behavioural bug - the run's exit code differs
  (ansible fails, krikri succeeds).

**What diverged.** The role's `Configure php` task deploys
`templates/php.ini.j2` to
`dest: "{{ php_ini_location | default(php_found_ini_location.stdout) }}"`.
The `Find used php.ini` shell task that fills `php_found_ini_location` is
skipped under `--check` (command/shell do not run in check mode), so the
dest template resolves to the empty string. Real ansible's template action
plugin passes its own `source is None or dest is None` check (an empty
string is not None) and hands the args to the copy ACTION plugin, whose
required-param check is a Python truthiness one - so real fails the task
with `dest is required`. krikri's validator only applied that delegated
copy check to `ansible.builtin.copy`, so the empty dest reached the
template action plugin and the task reported `changed` (and notified the
httpd handler), leaving the run green.

**Fix.** `ArgspecValidator#template_action_failure` now applies the
delegated copy action's truthiness `dest` check after template's own
checks, and treats an explicitly null `src:`/`dest:` as absent like
template.py's `is None` test (`src and dest are required`).
`ResultDisplay.task_error_chain` renders this failure with copy's
"Action failed." middle segment, which is how real wraps a failed
action-plugin RESULT (the check returns, it does not raise).

**Fixture.** The role's two `tasks/main.yml` tasks (the skipped shell
finding the ini path, then `Configure php`) verbatim, with the role's
`php_ini_command` var and the php settings its template reads. Notes:

- `templates/php.ini.j2` is trimmed to the role template's own header
  (`comment('c')` filter) plus two settings: real's fatal happens after
  rendering and before any write, so the template body is not what is
  being pinned, and shipping the full 1673-line file would only slow the
  replay.
- The play declares a no-op handler named `Restart httpd` (the role
  notifies `robertdebock.httpd`'s service restart, a host-state task this
  in-process case cannot run): a regression that lets the template
  succeed in check mode would print the extra `RUNNING HANDLER` block.
- `flags.txt` carries `--check`; `inventory.ini` pins
  `ansible_python_interpreter=/usr/bin/python3` so neither engine prints
  the unmatchable interpreter-discovery warning. No host mutation: both
  engines fail before anything is written.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
