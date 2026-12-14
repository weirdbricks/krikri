# #2729 - `sort` ignores positional arguments, accepts unknown keywords and orders mixed-type lists

- Issue: https://github.com/weirdbricks/krikri/issues/2729

**What diverged.** Jinja2's `sort` is
`do_sort(value, reverse=False, case_sensitive=False, attribute=None)`, and
`ansible.builtin.sort` exposes that signature verbatim. krikri's builtin read
only the keyword forms (`reverse=`, `case_sensitive=`, `attribute=`) and
ignored every positional argument, so `sort(true)` and `sort(false)` both
behaved as a plain `sort`. Because the keyword names were also not validated,
an unknown keyword such as `sort(by='value')` was silently accepted where
CPython refuses the call before `do_sort`'s body runs. Finally, the hand-rolled
fallback stringified and sorted a mixed-type list instead of failing like
Python's `sorted()`, whose ordering raises when it compares a `str` with an
`int`.

**Fixture.** Five task-argument shapes and three `.j2` template shapes:
`sort(true)` (stable reverse, so `['b','A','a']` keeps `A` ahead of `a`),
`sort(true, true)` (also case-sensitive), `sort(false)`, `sort(by='value')`
(unknown keyword) and `[3,'a',1,'B'] | sort` (mixed types). The two failing
shapes are `ignore_errors:` so one transcript pins every outcome.

**Capture note.** Real ansible-core 2.21.6's transcript. The `.j2` failing
templates report the filter-plugin wrapper as the task failure with the
template file as the inner Origin, and the task-argument failures carry the
`Finalization of task args` wording, so both render surfaces are exercised.
