# #2386 - Synehan.os_update: a parse refusal inside a runtime-loaded file

- Issue: https://github.com/weirdbricks/krikri/issues/2386
- Role: `Synehan.os_update` (rocky host, round `logs___1796521117`)
- Class: behavioural bug - exit code, recap and result line differ

**What diverged.** The role's `tasks/main.yml` dynamically includes
`update-{{ ansible_os_family | lower }}.yml`, and `tasks/update-redhat.yml`
ends with `command:` beside `warn: false` - a key ansible-core no longer
accepts, so its ModuleArgsParser takes it as a second action and refuses the
file with `conflicting action statements: command, warn`. Real's strategy
re-raises that AnsibleParserError out of `_load_included_file` instead of
building a host result from it (`linear.py`/`free.py`),
so the whole run ends with the `[ERROR]` + Origin block, no result line and no
PLAY RECAP, rc=4. krikri degraded it into a per-task
`Failed to load included tasks: ...` failure, printed a recap and exited 2.

**Fixture.** The role verbatim. `-e ansible_os_family=RedHat` reproduces the
Rocky shape on any capture box (a gathered fact would beat an inventory host
var of the same name, and a set_fact would show up as an extra task). The parse
refusal fires while the included file is loaded, so none of the role's own
dnf/yum/command tasks run - nothing here mutates the host.
