# #3576 - `default()` / `is defined` could not rescue a lookup with an undefined term

- Issue: https://github.com/weirdbricks/krikri/issues/3576
- Task: `lookup()`/`query()` whose term (or lookup name) is an undefined name,
  consumed by `default()` / `is defined` or directly
- Class: tier 1 behaviour (task failed or returned wrong value)

**What diverged.** The lookup raised at its undefined term instead of returning
the undefined value, so `default()` and `is defined` never saw a miss. A real
lookup failure (missing file, non-zero pipe command) still fails the task.

**Consumer regression (same fix).** A lookup undefined term whose result is
consumed by `when:`, `in`, a filter/ternary, etc. must fail the task; only
 `default()`/`d()`, `is defined` and `is undefined` rescue it, and an
unevaluated short-circuited operand does not fail. The corpus playbook now
replays those consumer forms.
