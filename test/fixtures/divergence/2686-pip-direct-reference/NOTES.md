# #2686 - pip: direct references (name @ url) took the wrong path and rendered with spaces

- Issue: https://github.com/weirdbricks/krikri/issues/2686
- Found by: follow-up while fixing #2585, confirmed against ansible-core 2.21.6
  (localhost, local connection)

## What diverged

`packaging.requirements.Requirement` accepts a PEP 508 direct reference
(`name [extras] @ url [; marker]`), so pip.py's `Package.has_requirement` is
true for it: check mode does not call `_resolve_package_names` (and reports
ok when the named distribution is installed), and `str(Requirement)` renders
the argv element as `name@ url` - no space before the `@`. krikri rejected
any `@` in `parsable_requirement?`, so check mode took the dry-run resolver
path (changed) and the recorded `cmd` kept the role's own `name @ url`
spacing.

## Case

The check-mode task is read-only. The argv task points `executable:` at a
local fake pip that exits 1 with a fixed message, so the recorded `cmd`
array is compared without touching the network or installing anything.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2686-pip-direct-reference`,
never from krikri's own output.
