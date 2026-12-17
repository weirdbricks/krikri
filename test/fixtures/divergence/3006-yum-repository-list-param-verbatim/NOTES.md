# #3006 - yum_repository list params trimmed instead of joined verbatim

- Issue: https://github.com/weirdbricks/krikri/issues/3006
- Role: redirectionio.apache_module (rocky), round round29958394
- Class: task result - warm rerun of `Install redirection.io repository`
  reports `ok` on krikri vs `changed` on ansible.

## What diverged

The role's `baseurl` is a folded YAML scalar (`>`), which ends in a newline.
Ansible's `check_type_list` is a bare `str.split(",")` with no trimming or
empty-element dropping, so `'\n'.join(v)` keeps that trailing newline, and
configparser writes it as a trailing blank continuation line. On the next
(warm) run configparser rstrips the value back on read, so the before/after
dump comparison differs and real ansible reports `changed` every time.

krikri stripped each split element and rejected empty ones, losing the
trailing newline: its file lacked the continuation line and the warm rerun
compared equal, reporting `ok`.

## The case

The issue's failing task YAML verbatim, with the role's defaults and two
identical tasks standing in for cold + warm; `reposdir` points into the
scratch tree so the run stays local and unprivileged. `expected.out` is real
ansible-playbook 2.21.6's transcript.
