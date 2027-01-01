# 3920 - redirect deprecation loses to a scoped native collection module

- Issue: https://github.com/weirdbricks/krikri/issues/3920
- Class: load-time plugin-routing deprecation, task `collections:` scope order

## What diverged

A bare `mysql_db:` under `collections: [ansible.mysql]` resolves natively
to `ansible.mysql.mysql_db`, so real ansible-core 2.21.6 prints no
deprecation warning. krikri checked the builtin-runtime redirect hop
(`community.mysql.mysql_db`) before the task's `collections:` scope, so it
printed a spurious `community.mysql.mysql_db has been deprecated` block.

## The case

The issue's failing task with `when: false` so the localhost replay does
not execute the module. `collections/` pins the ansible.mysql target
module and community.mysql's routing metadata, shared with the 3638 case.
`expected.out` is real ansible-playbook 2.21.6's transcript, captured with
bin/krikri-capture-case.
