# #3148 - full byte-to-byte comparison of containers.podman.podman_container (validation)

- Issue: https://github.com/weirdbricks/krikri/issues/3148
- Module: `containers.podman.podman_container` (pinned release 1.17.0)
- Class: argument validation / failure wording - every AnsibleModule
  argument-spec failure shape for the 1.17.0 spec.

**What this case pins.** required `name`, invalid/falsy `state` choices
(including list/bool/null spellings), unsupported parameters and
`log_opt.bogus` suboption wording, mutually exclusive `no_hosts|etc_hosts`,
bool/int/dict/list type conversion errors (native YAML types, strings,
nulls, floats, underscores, bigint `cpu_shares` reaching the probe),
`attach` list-choices wording, `log_opt` bare check_type_dict errors and
key=value parsing, aliases with both spellings producing the
`Both option ... and its alias ... are set.` warning on a failing probe,
and the missing executable get_bin_path failure with the pinned PATH.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with the 1.17.0 collection tree in `envcoll`.
