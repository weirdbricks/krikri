https://github.com/weirdbricks/krikri/issues/2962

Include statements are post-validated like any task: a templated `no_log:` or
`ignore_errors:` with an undefined name fails them before anything loads.
krikri checked only literal values there and ran the include.
