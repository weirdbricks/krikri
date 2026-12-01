# #2161 - andrewrothstein.java-oracle: which illegal include attribute is named

- Issue: https://github.com/weirdbricks/krikri/issues/2161
- Role: `andrewrothstein.java-oracle` (ubuntu host, round `logs___1796138320`)
- Class: output gap (error text, load-time)

**What diverged.** The role's `andrewrothstein.alpine-glibc-shim` dependency
puts `become: yes` and `become_user: root` on an `include_tasks:` line, which
ansible-core refuses (`'X' is not a valid attribute for a TaskInclude`, exit 4,
before any play banner). Both engines refused, but named a different attribute:
real printed `'become_user'`, krikri printed `'become'`.

**Why.** Ansible raises on the first member of
`set(ds.keys()).difference(VALID_INCLUDE_KEYWORDS)` in Python set iteration
order, which is a hash-slot artifact of the key set - `become:` written first
does not make it the reported one. krikri walked the playbook's own key order
instead. `src/krikri/python_set_order.cr` now reproduces CPython's set order
(siphash13 with the seed PYTHONHASHSEED=0 pins, plus the table's probe/resize
rules), so the named key and its Origin block match.
