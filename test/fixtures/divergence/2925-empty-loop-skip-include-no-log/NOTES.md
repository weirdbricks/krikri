# #2925 - empty-loop skip dumps on include lines and under no_log

- Issue: https://github.com/weirdbricks/krikri/issues/2925
- Class: structured output (`-v` skip dump key set)

The include-family zero-item sites build their line themselves, so they need
both the module-keyed keys and the `no_log:` censoring.
