# 2441 - andrewrothstein.miniconda (check mode)

Issue: https://github.com/weirdbricks/krikri/issues/2441
Role: `andrewrothstein.miniconda` (ubuntu, round `logs___1796653262`)

## What diverged

In check mode the role's `Installed conda version` task
(`tasks/main.yml:42`) fails real ansible with a three-level task-arg
finalization chain ending in

    The filter plugin 'ansible.builtin.first' failed: 'NoneType' object is not iterable

krikri reported `ok: [testhost]`, carried on into the install block and
exited 0 where real ansible exited 2 after one failed task.

## Cause

Check mode skips the `command:` above it (`Installed conda version output`),
but a skipped command's registered result still carries `stdout: ""`, so the
guarding `when: installed_conda_version.stdout is defined` is TRUE and the
`set_fact` args really do get finalized. `"" | regex_search('conda (.+)',
'\1')` matches nothing and returns None (krikri already modelled that
correctly), and `| first` on None is Python's `list(None)`: a TypeError.

krikri's `first`/`last` took `as_array`, which coerces every non-array
operand to `[]`, and its non-array branch returned nil - so the miss
rendered as a passing task. The same coercion had already been replaced with
Python's TypeError wording for `join` (issue #1781, thechip911.hardening's
`ssh_version.stderr | regex_search(...) | join`); `first`/`last` now share
that one `python_iterable_items` helper, so a dict iterates its keys, a
string per character, and None/int/bool/float raise as Python does (bare
message, which `apply` wraps with "The filter plugin '<fqcn>' failed: ").

An empty sequence keeps its separate "No first item, sequence was empty."
wording (StopIteration, issue #548).

Verified in check mode against ansible-core 2.21.6.

## Fixture

`playbook.yml` is the role's `tasks/main.yml` tasks around the failure,
copied verbatim, with `miniconda_conda_bin` pinned to `/` so the stat above
reports exists (the round's host had miniconda the check run was about) and
the role's `become:` pinned off so nothing touches the real filesystem. The
`command:` never runs in check mode, so the case needs no conda, no network
and no root.
