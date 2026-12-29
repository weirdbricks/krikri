# #3615 - alias warnings for nested suboptions and successful modules

- Issue: https://github.com/weirdbricks/krikri/issues/3615
- Class: tier 1 behaviour (warnings/result shape)

Real emits `Both option <path> and its alias <path> are set.` for nested
sub-option alias collisions too (push_args.dest / push_args.destination),
and attaches top-level alias warnings to successful module results.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
