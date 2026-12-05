# #2334 - a role task include's `../` source is normalised in real's `included:` line

- Issue: https://github.com/weirdbricks/krikri/issues/2334
- Role: `ansible-lockdown.rhel9_stig` (rocky host, round `logs___1796408493`,
  round29940141)
- Class: output differs - one path segment too many in an `included:` line

**What diverged.** `tasks/Cat2/RHEL-09-411xxx.yml`'s
"MEDIUM | RHEL-09-411095 | PATCH | ... | Re-parse passwd file" is

```yaml
    - name: "... | Re-parse passwd file"
      when: discovered_accounts_removed is changed  # noqa no-handler
      ansible.builtin.include_tasks:
        file: ../parse_etc_passwd.yml
```

and the two engines printed different targets for it:

```
-included: <WORK>/roles/ansible-lockdown.rhel9_stig/tasks/parse_etc_passwd.yml for testhost
+included: <WORK>/roles/ansible-lockdown.rhel9_stig/tasks/Cat2/../parse_etc_passwd.yml for testhost
```

**Why real is the normalised path.** Ansible's
`DataLoader.path_dwim_relative` never joins the source onto the including
file's own directory: for a role task file its raw first candidate is
`os.path.join(role_path, "tasks", source)`, i.e.
`<role>/tasks/../parse_etc_passwd.yml`, which does not exist. Every later
candidate goes through `unfrackpath` (`os.path.abspath`), so the ascent
collapses and real prints `<role>/tasks/parse_etc_passwd.yml`. A source that
does NOT climb out (`./sub.yml`, `setup/common//configure.yml`) keeps its raw
form, which is why krikri's raw-join display rule is right in every other
case the corpus already pins.

**Fixture.** The role's own include chain is kept verbatim - `tasks/main.yml`
-> `tasks/Cat2/main.yml` -> `tasks/Cat2/RHEL-09-411xxx.yml` ->
`../parse_etc_passwd.yml` - because the nested include is what puts the
resolution on the role's tasks root in the first place. Only the tail of
`parse_etc_passwd.yml` is trimmed to a `debug:` (the role's own first task
is a `cat /etc/passwd` shell, which the case does not need), so nothing is
mutated on the recording or replaying host.

**Fix.** `PlaybookParser.resolve_include_path` returns the normalised path
for a source that climbs out of a ROLE task file's own directory instead of
the raw `File.join(file_dir, file_rel)`; the raw form stays for every other
source. That change landed on main as #2335 (same role, same root cause,
found in the same round), so this case pins it rather than re-implementing
it: reverting #2335 reproduces exactly the `-`/`+` lines above.
`test/unit/playbook_parser_test.cr` and
`test/unit/path_info_key_order_test.cr` on main pin the two code paths, and
`test/unit/role_loader_test.cr` replays this role's own three-level chain
through the role loader, so a regression fails there without needing the
corpus binary.

**Same round, other divergences.** `RHEL-09-215045`'s gssproxy removal
(real `changed`, krikri `ok`) was #2323. A `file:` loop item's
`secontext`/`size` key order (real `state, secontext, size`) is this issue's
other root cause - `BasePlugin#add_path_info` inserts `secontext` before
`size` as of #2335. That one cannot be a corpus case: `secontext` only
exists on an SELinux-enabled host, so its transcript cannot be captured on
this non-SELinux one.
