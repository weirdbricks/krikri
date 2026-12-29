# #3616 - lazy alias-chain resolution memoization

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: pure whole-span alias chains (`v9: "{{ v8 }}"` ...) resolve each
  variable level once per templating operation instead of exponentially.
- Class: performance regression (chain9 took minutes before)
