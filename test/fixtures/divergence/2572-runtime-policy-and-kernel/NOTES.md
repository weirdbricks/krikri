# #2572 - selinux: runtime policy, messages, kernel param

- Issue: https://github.com/weirdbricks/krikri/issues/2572
- Class: wrong verdicts/messages in `ansible.posix.selinux`'s body

**What diverged.** The plugin implemented only the runtime-state half
of `selinux.py`'s `main()`, with invented message texts
(`state "x" -> y`, `Nothing to do`, `(check mode)` suffix) and no
result echoes. Against the real module (fake libselinux on
PYTHONPATH below; this host has neither `/etc/selinux/config` nor a
SELinux runtime, so real's own probes read the fake):

1. Real compares `policy` against the RUNTIME policy
   (`selinux_getpolicytype()[1]`) first: a difference appends
   `Running SELinux policy changed from '<rt>' to '<p>'` and, in
   check mode, exits bare `changed=True` with no echoes at all.
   Krikri never probed a runtime policy, so a disabled-runtime host
   reported `ok` where real reports `changed`.
2. Every message is real's own (`Config SELinux state changed from
   '<old>' to '<new>'`, `SELinux policy configuration in '<file>'
   changed from ...`), the setters append a missing `SELINUX=`/
   `SELINUXTYPE=` line instead of dropping the key, every duplicated
   line is rewritten, and quoted config values keep their quotes
   (the old extract unquoted them).
3. `exit_json` always echoes `configfile`/`policy`/`state`/
   `reboot_required` with an explicit (possibly empty) `msg`; the
   bare check-mode exits echo nothing.
4. `update_kernel_param` was ignored entirely: real probes `grubby
   --info=ALL` before the policy-required rule (missing grubby fails
   `'grubby' command not found on host`), then `--update-kernel=ALL
   --remove-args/--args selinux=0` with its `<inconsistent>` wording.
5. The libselinux gate now carries real's `exception=` detail to the
   [ERROR] block, and the respawn probe imports
   `selinux, ansible.module_utils.basic` together like core's probe.

The runtime policy krikri reads is the `SELINUXTYPE` of the real
`/etc/selinux/config` (`"default"` when absent, as libselinux's
fallback) with a `KRIKRI_SELINUX_RUNTIME_POLICY` spec seam beside the
existing enforce/config seams; on a real SELinux host the two agree.

**Fixture.** `fakelib/selinux.py` (runtime disabled, policy type
`default`) shadows the real bindings for real ansible via
`env.txt`'s PYTHONPATH; krikri's plugin reads the same values from
the play's `environment:` through its seams. `fakebin/grubby` is the
inconsistent-kernel stub both engines find first on PATH. A real
SELinux-enforcing host replay (runtime flips, real grubby against a
real `/boot`) is still owed - see `live/cases.txt` - because no fake
can prove `security_setenforce`'s kernel effect; the plugin's
flag-file write is the documented stand-in already pinned by
`test/unit/selinux_runtime_state_test.cr`.

`expected.out` was captured from real ansible-playbook 2.21.6 via
`bin/krikri-capture-case`.
