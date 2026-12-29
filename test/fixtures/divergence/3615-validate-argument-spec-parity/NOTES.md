# #3615 - validate_argument_spec conversion and context parity

- Issue: https://github.com/weirdbricks/krikri/issues/3615
- Class: tier 1 behaviour (validate_argument_spec result/errors)

Covers bytes/bits validators, path expansion, Python-jsonarg serialization,
falsy/truthy spec flags, aliases/null and non-list iterables, non-string
type matching, no_log list wording, arbitrary-precision ints, Infinity
action failure, explicit validate_args_context preservation, and
non-mapping option spec failure shape.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
