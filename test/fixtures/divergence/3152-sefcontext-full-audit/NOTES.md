# #3152 - community.general.sefcontext full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3152
- Parity target: ansible-core 2.21.6 + community.general 12.5.0

## What diverged

Audited the native plugin against the real module's argument validation,
state changes, result fields/key order, diff blocks, idempotency and
failure shapes:

1. Result shapes were incomplete. Real `exit_json` always returns
   `target`, `ftype`, `setype`, `substitute` and `state` on both branches
   (plus `seuser`/`serange` effective values on state=present), including
   the unchanged exits and state=absent; krikri emitted only `changed`
   on unchanged/absent runs and omitted the null fields and defaults
   (`system_u`/`s0`) on add.
2. `state=absent` only deleted a file-context mapping. Real
   `semanage_fcontext_delete` also removes a path substitution when
   `substitute:` matches (or is omitted and `setype:` is omitted), and
   combines both deletion blocks into one prepared diff. A mapping
   delete with an explicit `setype:` leaves the substitution alone.
3. Path-substitution deletion used `semanage fcontext -d target`; semanage's
   documented deletion form for an equivalence is `-d -e SUBSTITUTE
   TARGET`, so the wrong object was targeted.
4. The CLI calls ignored `reload: false` (real's
   `seobject.set_reload(False)`); mutating commands now carry semanage's
   `-N` (`--noreload`).
5. A context carrying an MLS range such as `s0:c1` lost everything after
   the range's first colon when the existing record was parsed, making
   the modify diff and inherited `serange` wrong.
6. Caught seobject failures surfaced as krikri's generic
   `Plugin execution failed: ...`; real wraps them as
   `<ExceptionClass>: <message>\n` in `msg`.
7. Argument validation order and alias semantics: `path`/`equal`/`serange`
   aliases now overwrite the canonical value like `_handle_aliases`, the
   alias-pair warnings are emitted in argument-spec order, and the
   plugin's own setup validation follows the real order (mutually
   exclusive groups combined, missing required, bools in spec order
   `ignore_selinux_state` before `reload`, choices, required_if,
   unsupported last).

## Fixture

`fakelib/selinux.py` and `fakelib/seobject.py` stand in for the real
module's Python bindings and record the policy edits into
`semstate.json`. `fakebin/semanage` edits the same JSON store for
krikri's CLI path, and `fakebin/getenforce` reads the same
`FAKE_SELINUX_ENABLED` flag as the fake libselinux. `restorecon` and
`matchpathcon` stubs fail loudly if ever invoked (the module never
relabels files). The playbook covers add/modify/idempotency, ftype and
MLS user/range inheritance, absent mapping/substitution/both, check
mode, `--diff` prepared blocks, aliases, `reload: false`, disabled-host
failure and policy-store error text. `expected.out` is a real
ansible-core 2.21.6 capture via `bin/krikri-capture-case`.
