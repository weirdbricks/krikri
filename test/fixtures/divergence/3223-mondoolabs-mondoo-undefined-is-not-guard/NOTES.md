# 3223 - mondoolabs.mondoo check-mode `is not undefined` guard

Issue: https://github.com/weirdbricks/krikri/issues/3223

Role: `mondoolabs.mondoo` (rocky, check mode).

`ensure Mondoo Client is managed` is gated on
`(ensure_managed_client is not undefined and ensure_managed_client == true) and
not ansible_check_mode`. krikri's hand-rolled `is not undefined` test returned
the negation of definedness, so an undefined `ensure_managed_client` read as
true and evaluation proceeded to `ensure_managed_client == true`, failing the
task with "'ensure_managed_client' is undefined" where ansible short-circuits
and skips the task (exit 2 vs 0).
