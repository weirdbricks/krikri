# #3612 - for-loops over a mapping must iterate keys, not unpack key/value pairs

- Issue: https://github.com/weirdbricks/krikri/issues/3612
- Task: `{% for k, v in <mapping> %}` in task-arg templates, `.j2` files, and
  loops over a mapping's list-valued entries
- Class: tier 1 behaviour (wrong output where ansible-core 2.21.6 fails)

**What diverged.** `KrikriJinjaFilters.register` set
`default_engine.dict_pair_unpacking = true`, a deliberate leniency for roles
(jtyr.motd, jtyr.nsswitch) that contradicted 2.21.6 parity. Ansible-core
2.21.6 iterates a mapping's keys for the bare two-variable form, so a 1-char
key fails the template with Python's `not enough values to unpack (expected 2,
got 1)`, a 2-char key unpacks its two characters, and a 3-char key fails with
`too many values to unpack (expected 2)`. Krikri rendered `a=1;b=2;` instead.
The engine flag now stays at its default (off).

**Fixture.** Task-arg debug msg templates over a literal and a variable
mapping, a `.j2` template file over a mapping, 2-char/3-char key mappings, a
mapping whose values are 2-length and 3-length lists (`values()` loop), and
`loop: "{{ mapping }}"` (which ansible-core also rejects as a non-list).
