# #2922 - an unconvertible no_log value warns, masks, and fails the task

- Issue: https://github.com/weirdbricks/krikri/issues/2922
- Modules: `ansible.builtin.debug`
- Class: behaviour (rc=2, failed=1; tier 2 for the warning/keyword chains)

**What diverged.** Real post-validates every task keyword before the module
runs. `no_log: maybe` is refused by boolean(strict=True); `update_result_no_log`
first prints `[WARNING]: Invalid no_log value for task, output will be masked`
with the keyword chain and masks the result, then the task fails with
`Error processing keyword 'no_log'` and a censored fatal line (rc=2, failed=1).
krikri read `maybe` as false and ran the task unmasked.

**Why.** The parser records the value's Python repr as an invalid bool
keyword, marks the task masked, and the executor raises ansible's keyword
conversion chain through the no_log display path so the warning, masked
result and `[ERROR]` block match real.

**Fixture.** The reporter's own `no_log: maybe` row, adapted only to run
against localhost; `expected.out` and `exit_code.txt` were captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
