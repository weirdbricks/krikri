# 3638 - redirect deprecation lost for dotted spellings of collection-deprecated modules

- Issue: https://github.com/weirdbricks/krikri/issues/3638
- Class: load-time plugin-routing deprecation, dotted `ansible.builtin.`/`ansible.legacy.` spelling

## What diverged

`redirect_deprecation_lookup` only accepted the as-written spelling and a
bare `ansible.legacy.` table key (apt_repository/apt_key), so
`ansible.builtin.mysql_db:` and `ansible.legacy.postgresql_set:` fell through
with no warning. Real ansible-core 2.21.6 chases the redirect chain from the
dotted name and records the collection deprecation at the hop that carries it
(`community.mysql.mysql_db` here), printing the `[DEPRECATION WARNING]` block,
its `Origin: <unknown>` excerpt, and the per-result `deprecations` entry.

## The case

The issue's playbook task verbatim, with `when: false` added so the localhost
replay does not execute the module (matching 3009's postgresql_set case).
`collections/` pins community.mysql 5.0.2's routing/deprecation metadata and
a stub target module, because the capture box carries no installed
collections. `expected.out` is real ansible-playbook 2.21.6's transcript,
captured with bin/krikri-capture-case.
