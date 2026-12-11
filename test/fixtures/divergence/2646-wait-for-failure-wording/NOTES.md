# #2646 - wait_for: stop/absent wording, pre-flight validation, probe order

- Issue: https://github.com/weirdbricks/krikri/issues/2646
- Class: kpg `wait_for`, both rows the stats db attributed to it
- Rows: `000009-multi-wait_for-happy.yml` (run `kpg___1795023836`, signature
  `1188adc7f294`) and `000035-multi-wait_for-chaos.yml` (run
  `kpg___1795118137`, no signature)

**The two stats rows are not wait_for's.** The `000009` row's signature is the
one triage filed as #1534 (a wait_for happy-path diff, fixed 2026-11-18, five
days after the run). The `000035` row carries no signature at all, and its run
is the one whose triaged causes were `ansible.mysql.mysql_info` (#1620) and
`ansible.mysql.mysql_db` (#1621) - both fixed 2026-11-19; the same playbook
produced two comparison rows in that run with only one divergent, the mark of
the playbook's inherently nondeterministic content (the `command: /bin/false`
task's `delta`/`start`/`end`). kpg names a playbook after its FIRST module, so
a later task's mysql diff filed itself under `wait_for`.

**Replayed anyway, on current `main`.** The round directory is pruned, but its
playbooks regenerate by name: the module panel was
`user,wait_for,wait_for_connection,yum_repository,mysql_db,mysql_info` with
`--count 36 --chaos-percentage 25 --tasks-per-playbook 2 --play-shapes
split,role --seed 1795118137`, which reproduces all 36 file names and lead
modules of `kpg___1795118137`. A fresh 12-task wait_for-only chaos batch
(`generate --modules wait_for --count 12 --chaos-percentage 40`,
`run --modes both --tasks-per-playbook 2 --run-on-podman`) came back with
**25 comparisons, 1 divergent, 0 errored**, and that one divergence was
`ansible_delegated_vars` (#2660) plus the `command:` task's own clock -
`plugins/wait_for.cr` was not the diff.

**What the module actually got wrong.** Reviewed line by line against
`ansible/modules/wait_for.py` in ansible-core 2.21.6 and A/B'd live against
`ansible-playbook`, wait_for diverged in twelve ways, all fixed here:

1. **`state: stopped` timeout wording.** Real: `Timeout when waiting for
   HOST:PORT to stop.` (trailing period). krikri: `Timeout when waiting for
   HOST:PORT` - the started/present wording.
2. **`state: absent` timeout wording.** Real: `Timeout when waiting for PATH
   to be absent.` krikri: `Timeout when waiting for file PATH`.
3. **`search_regex` renamed those messages.** The stop/absent loop never looks
   at the pattern, so real never mentions it; krikri printed the
   search-string wording.
4. **`state: absent` + `search_regex` could never succeed.** Ansible ignores
   the pattern and reports absent as soon as the path is gone; krikri required
   a match, so it timed out on a path that was already absent.
5. **Deadline tested after the first probe.** Python's `while now < end`
   means `timeout: 0` never probes: an existing path or an open port still
   reports the timeout. krikri probed once first and succeeded.
6. **`search_regex` compiled lazily.** Real compiles before it checks a single
   option, so a bad pattern fails immediately with `Invalid regular
   expression: <re.error>` and no `elapsed` key, whatever else the task asked
   for (an unreachable port included). krikri crashed the plugin with a PCRE2
   message (`Plugin execution failed: missing terminating ] for character
   class at 1`) or, when the pattern was never evaluated, timed out.
7. **Stat failures other than ENOENT were polled instead of reported.** Real:
   `Failed to stat PATH, STRERROR` with `elapsed` 0 (a path whose parent is a
   regular file is the everyday case). krikri waited out the timeout.
8. **A path that stat's but cannot be READ crashed the plugin.** Real swallows
   the mmap/read `OSError` and keeps polling, so `path: <dir>` with a pattern
   times out with the search-string wording; krikri failed with
   `Plugin execution failed: read (...): Is a directory`.
9. **`match_groups` dropped non-participating captures** and
   **`match_groupdict` was always empty.** Python keeps a null for every
   unmatched group and reports every named group the pattern declares.
10. **`active_connection_states: []` was rejected.** A literal empty list rides
    the plugin wire as the text `[]`; krikri split it into one member named
    `[]` and failed `unknown active_connection_state ([])`. Ansible accepts an
    empty list (nothing counts as active).
11. **`state: drained` with no `port:`** invented a validation message. Real
    does not validate it: `"%0.4X" % int(None)` raises TypeError and the task
    fails as a module crash - `int() argument must be a string, a bytes-like
    object or a real number, not 'NoneType'`.
12. **`state: drained` resolved nothing.** Real runs `host:`/`exclude_hosts:`
    through getaddrinfo and reads `/proc/net/tcp` AND `/proc/net/tcp6`, so a
    hostname, an IPv6 literal and the IPv4-mapped form of every resolved v4
    address all match; an unusable name is an uncaught `socket.gaierror`
    (`[Errno -2] Name or service not known`). krikri accepted a literal IPv4
    address only. Also fixed while there: the wildcard local address only
    counts when `host:` is itself the wildcard (Ansible's `match_all_ips`
    test), and a socket `search_regex` hit opens ONE connection instead of a
    probe connection plus a read connection - and, like real, reports the
    empty `match_groups`/`match_groupdict` the file branch alone fills.

Also fixed: the check-mode skip text quoted the plugin's own name, while real
builds it from `self._task.action` - an `ansible.builtin.wait_for:` task says
`remote module (ansible.builtin.wait_for) does not support check mode` where a
bare `wait_for:` says the short name. The `path:` param now also expands
`$VAR` (`AnsibleModule`'s `type='path'` runs `expanduser(expandvars())`), which
is visible in the timeout message.

**Fixture.** Every task in `playbook.yml` is deterministic: the waits that
would spend real time use `timeout: 0` (which by item 5 cannot probe) or are
satisfied on their first check, and the registered results are printed by
field so `add_path_info`'s uid/gid/owner/group never enter the recording. The
one exception - the unstattable path - fails instantly and so still records
`elapsed: 0`. `expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6.

**Not covered by the case** (they need a live listener or a live connection,
so they live in `test/integration/wait_for_test.cr` instead): the
`... to stop.` wording, the drained IPv6/hostname matching, the gai error
text, and the socket-search result shape.
