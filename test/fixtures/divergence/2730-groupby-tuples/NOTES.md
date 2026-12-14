# #2730 - groupby renders pairs as lists instead of tuples and does not resolve dotted attributes

- Issue: https://github.com/weirdbricks/krikri/issues/2730

**What diverged.** `groupby` is Jinja2 3.1.6's `sync_do_groupby`
(`ansible.builtin.groupby`), whose result is a list of `_GroupTuple`
namedtuples: `item.0`/`item.1`, tuple unpacking and `.grouper`/`.list` all
work, and ansible's rendered-text (CONCAT) finalization leaves the namedtuple
alone, so a pair renders as a Python tuple, `('a', [...])`. krikri emitted
plain `[grouper, list]` lists, so template text rendered `[['a', ...]]`
instead. Separately, the attribute is a `make_attrgetter` path: each
dot-separated segment goes through `Environment.getitem`, so `groupby('n.x')`
groups by the nested key; krikri looked the attribute up literally and failed
the task with `'missing' is undefined`.

**Fixture.** One `.j2` with the issue's two shapes plus the grouping rules the
fix has to keep: case-insensitive grouping and group ordering by default (the
reported grouper keeps the case of the group's first member), the
`case_sensitive=true` keyword, `for k, v in ...` tuple unpacking, and
`.grouper`/`.list` namedtuple fields. Real's own `default=` keyword never
rescues a missing attribute here (ansible's lazy marker is not a jinja2
`Undefined`, so `make_attrgetter`'s default check misses it and consuming the
marker fails the task), so that shape is deliberately not in this fixture.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; every committed case
omits it, so the capture ran with `PYTHONWARNINGS=ignore`. Everything else is
real ansible-core 2.21.6's own transcript.
