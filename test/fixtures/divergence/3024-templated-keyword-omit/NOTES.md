# #3024 - templated task keywords resolving to omit

- Issue: https://github.com/weirdbricks/krikri/issues/3024
- Class: behaviour - templated task keywords resolving to `omit` treated as the internal sentinel string

**What diverged.** A task keyword templated as `ternary(..., omit)` left the
internal `__crystal_ansible_omit__` marker in place. Real ansible-core's
`Base.post_validate_attribute` catches `AnsibleValueOmittedError` and resets
the attribute to its inherited/default value (while early-templated strategy
keywords such as `run_once:`/`any_errors_fatal:` raise the Omit-scalar error
instead). Krikri failed `become:` with a bool conversion error; the same
sentinel leaked through `check_mode`, `diff`, `timeout`, `port`,
`ignore_errors`, `no_log` and `throttle`.

**Fix.** Treat a keyword render equal to `OMIT_SENTINEL` as ansible's Omit
scalar: bool/int/string keyword resolvers reset to the parser-recorded
inherited fallback or default, strategy keywords `run_once`/`any_errors_fatal`
raise the Omit-scalar fatal, and `throttle` reports the wrapped Omit-scalar
conversion failure.

`expected.out` is captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case`.
