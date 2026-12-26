# Issue #3549

- Issue: https://github.com/weirdbricks/krikri/issues/3549
- What diverged: while verifying the role's non-version-string
  `version_compare` failure, ansible-core 2.21.6's `version_compare` operand
  handling differed from krikri's `when:` evaluator on several edge cases:
  - operand truthiness is checked before `to_text()`, so `false`, `0`, `0.0`,
    `[]`, `{}` and `""` raise `Input version value cannot be empty` (and the
    same on the compare target with `Version parameter to compare against
    cannot be empty`) rather than comparing `"false"`/`"0"`/`"[]"`/`"{}"`;
  - Python `to_text(true)` is `"True"` (not Crystal's lowercase `"true"`),
    which is observable when compared against `'True'`;
  - `version_compare()` missing its required `version` argument raises
    `version_compare() missing 1 required positional argument: 'version'`
    before the body's strict/version_type conflict and empty-operand checks;
  - a container compare target renders through Python repr, so a dict's
    `{'a': 1}` matches, not compact JSON.
- Fix: the conditional evaluator now resolves each operand as a JSON value,
  applies Python truthiness, and renders text through the shared
  `version_operand_text` helper (also used by the template-file path for
  container/bool/float targets); missing-version binding is checked before
  the body's validations.
- `expected.out` was captured with `bin/krikri-capture-case` from real
  ansible-core 2.21.6, with `PYTHONWARNINGS=ignore` in `env.txt` to silence
  the capture machine's CryptographyDeprecationWarning.
