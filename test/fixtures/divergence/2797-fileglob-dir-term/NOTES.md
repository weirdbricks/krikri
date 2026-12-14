# #2797 - fileglob fell through to a non-files path real never probes

- Issue: https://github.com/weirdbricks/krikri/issues/2797
- Class: behaviour (the lookup returned a path real never returns) plus a
  missing stderr warning

**What diverged.** `fileglob` treats a term that carries a directory
component differently from a bare filename, and both krikri evaluators
(the hand-rolled `ExpressionEvaluator#evaluate_lookup_fileglob` and the
krikri-jinja lookup arm) ignored that. They probed
`<root>/files/<pattern>` and then `<root>/<pattern>` for every root until
one of them yielded files. Real resolves only the term's DIRECTORY
through `DataLoader#path_dwim_relative_stack` over the task's
`ansible_search_path`, takes the FIRST EXISTING candidate (`<p>/files/<dir>`
before `<p>/<dir>`, task file dir, then the playbook basedir last), and
globs the basename inside that one directory. A `files/sub` directory
that exists but holds no `*.conf` therefore ends the term: real answers
`[]`. krikri kept probing and matched `<root>/sub/a.conf`.

The same `path_dwim_relative_stack` raises `AnsibleFileNotFound` when no
candidate exists, which `find_file_in_search_path` turns into
`[WARNING]: Unable to find '<dir>' in expected paths (use -vvvvv to see
paths)` on stderr. krikri emitted nothing, for either a relative term
(`nope/*.conf`) or an absolute one (`/nope/sub/*.conf`).

The bare-filename shape also had its roots hardcoded (role, role/tasks,
playbook dir) rather than walked from `ansible_search_path`, which drops
the dependency-role chain and the actual directory of the task file.

The issue's own minimal repro (only `sub/a.conf` beside the playbook)
does not actually diverge on 2.21.6: the basedir fallback probes
`<playbook>/sub` as well, so real returns that file too. The pinned
divergence needs the `files/sub` directory to exist without a matching
file, which is what the empty `files/sub/keep.txt` here creates, at both
playbook and role scope.

**Why.** Both evaluators were written before the term shape was
understood and shared one "probe every root" loop. The fix moves the
real rule into `Krikri::FileglobResolver` (`lookups/`), used by both, so
the dir-term and bare-name shapes, the first-existing-directory rule,
the `files` candidate skip when the dirname is already `files`, and the
missing-directory warning come from one place.

**Fixture.** Play-level `sub/*.conf` (real `[]`), a missing directory term
(real `[]` plus the [WARNING]), a bare `*.conf` control, an absolute
control, the same dir/bare pair inside a role, and a `.j2` template
rendering both shapes through the krikri-jinja engine.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
