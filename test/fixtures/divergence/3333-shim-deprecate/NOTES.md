# #3333 - shim AnsibleModule.deprecate fabricated a warning

- Issue: https://github.com/weirdbricks/krikri/issues/3333
- Class: behavioral bug found by the python_module_runner.cr code-quality
  audit (not a role round divergence)

**What diverged.** The BASIC_PY_SHIM's `AnsibleModule.deprecate` appended
`'DEPRECATED: %s' % message` to `self._warnings`. Real 2.21.6
`AnsibleModule.deprecate` records a structured deprecation in the global
warnings accumulator, which surfaces as `[DEPRECATION WARNING]` +
a `deprecations` entry on the result - never a bare `warnings` string.
A krikri-run role module calling `module.deprecate(...)` therefore
printed the wrong block shape and carried the wrong result field.

**Fix.** The shim's `deprecate` now routes through the
`ansible.module_utils.common.warnings` shim with real's signature
(msg, version, date, collection_name, *, deprecator, help_text, obj).
`exit_json`/`fail_json` also share one `_return_formatted` helper,
matching real's append order (kwargs, failed/msg, then
warnings/deprecations).

**Fixture.** A role-private `library/probe3333.py` (the only shape
this runner takes) that deprecates and exits with stdout/stderr set;
`expected.out` is real ansible-core 2.21.6's transcript.
