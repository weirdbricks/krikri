# #2312 - `\g<name>` references in a regex_replace replacement must expand

- Issue: https://github.com/weirdbricks/krikri/issues/2312
- Role: `ansible-lockdown.rhel9_stig` (rocky host, round `logs___1796375226`,
  round29939660)
- Class: behavioural - the play died where real's went on (537 blocks vs 317)

**What diverged.** `MEDIUM | RHEL-09-411035 | PATCH | RHEL 9 system accounts
must not have an interactive login shell.` gates on

```yaml
- item.uid < min_int_uid | int
```

over `prelim_captured_passwd_data`, which `tasks/parse_etc_passwd.yml` builds
by mapping `regex_replace` with a template made of `\g<...>` named references
and then `from_yaml` over the result:

```
uid: \g<uid>
```

Real substitutes each named reference (`uid: 3`), so `from_yaml` reads an int
and the comparison is int-vs-int. krikri's `regex_replace` only expanded
`\1`-style numeric references, so every parsed field stayed the literal
`\g<uid>` text, `from_yaml` read a string, and the task failed:

```
[ERROR]: Task failed: A 'when' expression failed: Error rendering expression: '<' not supported between instances of '_AnsibleTaggedStr' and 'int'
```

The loop is fatal, so krikri's transcript then went straight to `PLAY RECAP`
where real went on to `RHEL-09-411040` and the rest of the role.

**Why real is int vs int.** Ansible's `regex_replace` is a thin wrapper over
Python's `re.sub`, and `re.sub` expands its replacement as a template:
`\g<name>`/`\g<number>` named and indexed references, `\1`-`\99` indices
(two digits read greedily, so `\20` is group 20), and `\\` for a literal
backslash.

**Fixture.** The two passwd lines are fixed instead of the host's
`/etc/passwd` (its users and uids are the recording host's own), and the
mutating `user:` body is a `debug` printing the shell it would set - the
divergence is in the `when` expression, which is the role's own, verbatim,
with the role's `defaults/main/main.yml` gate and the `UID_MIN` from
`/etc/login.defs` supplied as play vars.

**Fix.** `FilterCore#regex_replace` now expands its replacement with Python's
`re.sub` template grammar (`expand_replacement`/`expand_replacement_escape`),
so both evaluators get the named-reference form for free - they share that
implementation. `test/unit/filter_core_test.cr` pins the grammar.

**Also in this round, not this case.** The same round's `RHEL-09-215045`
(`package: name=gssproxy state=absent` was `changed` on real, `ok` on krikri)
and the resulting shell/user differences in the warm phase's passwd split are
host package state on the two hosts, which no in-process case can reproduce.
