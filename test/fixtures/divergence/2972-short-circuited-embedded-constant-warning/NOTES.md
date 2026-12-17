# #2972 - short-circuited quoted template constant still warned

- Issue: https://github.com/weirdbricks/krikri/issues/2972
- Role: `idealista.solr_role` (round29957417)

**What diverged.** Real ansible emits the "Jinja constant strings should not
contain embedded templates" warning from Jinja's runtime `_access_const`
while the expression evaluates. In the role's multiline `when:` clause the
quoted template constant sits behind `service_solr_status.rc > 0 or ...` and
`service_solr_status is success and ...`, so the short-circuited operand is
never evaluated and no warning is printed. krikri scanned the clause
statically and warned for the dead constant on every task using it.

**Fixture.** The role's download task verbatim (only variables staged so the
short-circuit skips the task and no network is touched). `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
